import Foundation

enum CalculationTimeline {
  struct DayKey: Hashable {
    let asset: String
    let day: Date
  }

  private struct DistributionKey: Hashable {
    let dayKey: DayKey
    let category: AssetEvent.Distribution.Category
  }

  static func day(for date: Date) -> Date {
    UTC.calendar.startOfDay(for: date)
  }

  static func dayKey(asset: String, date: Date) -> DayKey {
    DayKey(asset: asset, day: self.day(for: date))
  }

  static func validateSameDateCombinations(
    transactions: [Transaction],
    assetEvents: [AssetEvent]) throws
  {
    var rowTypesByKey: [DayKey: [String]] = [:]
    var acquisitionCountByKey: [DayKey: Int] = [:]
    var outboundCountByKey: [DayKey: Int] = [:]
    var distributionCountByKey: [DayKey: Int] = [:]
    var restructureCountByKey: [DayKey: Int] = [:]

    for transaction in transactions {
      let key = self.dayKey(asset: transaction.asset, date: transaction.date)
      rowTypesByKey[key, default: []].append(transaction.type.rawValue)
      if transaction.type.isAcquisition {
        acquisitionCountByKey[key, default: 0] += 1
      } else {
        outboundCountByKey[key, default: 0] += 1
      }
    }
    for event in assetEvents {
      // ERI snapshots the close, after all transactions and other events for this day.
      if case .eri = event.kind { continue }
      let key = self.dayKey(asset: event.asset, date: event.date)
      rowTypesByKey[key, default: []].append(event.type.rawValue)
      if event.distribution == nil {
        restructureCountByKey[key, default: 0] += 1
      } else {
        distributionCountByKey[key, default: 0] += 1
      }
    }

    for key in rowTypesByKey.keys.sorted(by: self.dayKeySortsBefore) {
      let hasTransactions = acquisitionCountByKey[key, default: 0] + outboundCountByKey[key, default: 0] > 0
      let hasAcquisitions = acquisitionCountByKey[key, default: 0] > 0
      let hasDistributions = distributionCountByKey[key, default: 0] > 0
      let restructureCount = restructureCountByKey[key, default: 0]
      let ambiguousDistributionEntitlement = hasDistributions && (hasTransactions || restructureCount > 0)
      let ambiguousRestructureBasis = restructureCount > 1 || (restructureCount == 1 && hasAcquisitions)
      guard !ambiguousDistributionEntitlement, !ambiguousRestructureBasis else {
        throw CalculationError.unsupportedSameDateCombination(
          asset: key.asset,
          date: key.day,
          rowTypes: rowTypesByKey[key, default: []].sorted())
      }
    }
  }

  /// Individually representable inputs can overflow when combined into one voucher.
  /// Check the derived amounts before comparison, allocation or checked assembly.
  static func checkedGroupedDistributions(_ events: [AssetEvent]) throws -> [AssetEvent] {
    let grouped = self.groupDistributions(events)
    for event in grouped {
      if let distribution = event.distribution {
        try ArithmeticRangeError.check(distribution.amount, distribution.value)
      }
    }
    return grouped
  }

  /// Combine each day's components once, preserving all contributing source rows.
  static func groupDistributions(_ events: [AssetEvent]) -> [AssetEvent] {
    struct Group {
      let first: AssetEvent
      var total: AssetEvent.Distribution
      var sourceIDs: [UUID] = []

      mutating func append(_ distribution: AssetEvent.Distribution, from event: AssetEvent) {
        self.total.amount += distribution.amount
        self.total.value += distribution.value
        self.sourceIDs.append(contentsOf: event.sourceIDs)
      }
    }

    var result: [AssetEvent] = []
    var groups: [DistributionKey: Group] = [:]
    for event in events {
      guard let distribution = event.distribution else {
        result.append(event)
        continue
      }
      let key = DistributionKey(dayKey: self.dayKey(asset: event.asset, date: event.date),
                                category: distribution.category)
      groups[key, default: Group(first: event, total: .init(category: distribution.category, amount: 0, value: 0))]
        .append(distribution, from: event)
    }
    for group in groups.values {
      result.append(group.first.replacingDistribution(group.total, sourceIDs: group.sourceIDs))
    }
    return result.sorted(by: self.assetEventSortsBefore)
  }

  static func transactionSortsBefore(_ lhs: Transaction, _ rhs: Transaction) -> Bool {
    self.entrySortsBefore(
      lhsDate: lhs.date,
      lhsPriority: self.priority(for: lhs),
      lhsSourceOrder: lhs.sourceOrder,
      lhsID: lhs.id,
      rhsDate: rhs.date,
      rhsPriority: self.priority(for: rhs),
      rhsSourceOrder: rhs.sourceOrder,
      rhsID: rhs.id)
  }

  static func assetEventSortsBefore(_ lhs: AssetEvent, _ rhs: AssetEvent) -> Bool {
    if lhs.date != rhs.date { return lhs.date < rhs.date }
    if lhs.asset != rhs.asset { return lhs.asset < rhs.asset }
    return self.entrySortsBefore(
      lhsDate: lhs.date,
      lhsPriority: self.priority(for: lhs),
      lhsSourceOrder: lhs.sourceOrder,
      lhsID: lhs.id,
      rhsDate: rhs.date,
      rhsPriority: self.priority(for: rhs),
      rhsSourceOrder: rhs.sourceOrder,
      rhsID: rhs.id)
  }

  static func entrySortsBefore(
    lhsDate: Date,
    lhsPriority: Int,
    lhsSourceOrder: Int?,
    lhsID: UUID,
    rhsDate: Date,
    rhsPriority: Int,
    rhsSourceOrder: Int?,
    rhsID: UUID) -> Bool
  {
    if lhsDate != rhsDate { return lhsDate < rhsDate }
    if lhsPriority != rhsPriority { return lhsPriority < rhsPriority }
    if lhsSourceOrder != rhsSourceOrder { return (lhsSourceOrder ?? .max) < (rhsSourceOrder ?? .max) }
    return lhsID.uuidString < rhsID.uuidString
  }

  static func priority(for event: AssetEvent) -> Int {
    switch event.kind {
    case .eri:
      6
    case .dividend:
      2
    case .capitalReturn:
      3
    case .split, .unsplit, .restruct:
      4
    }
  }

  static func priority(for transaction: Transaction) -> Int {
    // Outbound quantities are already expressed in the post-restructure units.
    transaction.type.isAcquisition ? 0 : 5
  }

  static func dayKeySortsBefore(_ lhs: DayKey, _ rhs: DayKey) -> Bool {
    if lhs.day != rhs.day { return lhs.day < rhs.day }
    return lhs.asset < rhs.asset
  }
}
