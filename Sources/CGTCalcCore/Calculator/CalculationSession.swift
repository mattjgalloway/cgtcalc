import Foundation

struct CalculationSession {
  struct Output {
    let disposals: [Disposal]
    let holdings: [String: Section104Holding]
    let eriAdjustments: [UUID: ERIAdjustment]
    let spouseTransfersOut: [SpouseTransferOut]
  }

  private let schedules: [String: AssetSchedule]
  private let distributions: DistributionPlan
  private let groups: [OutboundDay]

  enum ConsistencyError: Error { case missingLedger }

  /// Prepare reusable schedules and group outbounds without touching any live balances.
  init(transactions: [Transaction], calculationEvents: [AssetEvent]) throws {
    self.distributions = try AssetEventValidator.plan(transactions: transactions, assetEvents: calculationEvents)
    let sortedTransactions = transactions.sorted(by: CalculationTimeline.transactionSortsBefore)
    let buys = sortedTransactions.filter(\.type.isAcquisition)
    let sells = SameDayDisposalMerger.merge(sortedTransactions.filter(\.type.isTaxableDisposal))
    let spouseOuts = sortedTransactions.filter(\.type.isSpouseTransferOut)
    let outbounds = (sells + spouseOuts).sorted(by: CalculationTimeline.transactionSortsBefore)

    let buyRows = Dictionary(grouping: buys, by: \.asset)
    let outboundRows = Dictionary(grouping: outbounds, by: \.asset)
    let events = Dictionary(grouping: self.distributions.events, by: \.asset)
    let assets = Set(buyRows.keys).union(outboundRows.keys).union(events.keys)
    self.schedules = Dictionary(uniqueKeysWithValues: assets.map { asset in
      (
        asset,
        AssetSchedule(
          buys: buyRows[asset, default: []],
          outbounds: outboundRows[asset, default: []],
          events: events[asset, default: []]))
    })
    // Dictionary grouping retains each group's already canonical transaction order.
    self.groups = Dictionary(grouping: outbounds) {
      CalculationTimeline.dayKey(asset: $0.asset, date: $0.date)
    }.values.compactMap(OutboundDay.init)
      .sorted { CalculationTimeline.transactionSortsBefore($0.first, $1.first) }
  }

  /// Each attempt gets fresh ledgers. Process outbounds chronologically across assets,
  /// then finish any remaining actions in asset order for deterministic diagnostics.
  func run() throws -> Output {
    var ledgers = self.schedules.mapValues { AssetLedger(schedule: $0, distributions: self.distributions) }
    var disposals: [Disposal] = []
    var transfers: [SpouseTransferOut] = []
    for group in self.groups {
      guard let (identification, draw) = try ledgers[group.first.asset]?.identify(
        asset: group.first.asset, on: group.first.date, quantity: group.quantity)
      else { throw ConsistencyError.missingLedger }
      let result = try group.allocate(identification: identification, draw: draw)
      if let sale = result.sale { disposals.append(sale) }
      transfers.append(contentsOf: result.transfers)
    }

    var holdings: [String: Section104Holding] = [:]
    var adjustments: [UUID: ERIAdjustment] = [:]
    for asset in ledgers.keys.sorted() {
      guard let closing = try ledgers[asset]?.finish() else { throw ConsistencyError.missingLedger }
      holdings[asset] = closing.holding
      adjustments.merge(closing.adjustments, uniquingKeysWith: { first, _ in first })
    }
    return Output(
      disposals: disposals, holdings: holdings, eriAdjustments: adjustments,
      spouseTransfersOut: transfers
        .sorted { CalculationTimeline.transactionSortsBefore($0.transaction, $1.transaction) })
  }
}
