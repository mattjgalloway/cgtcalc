import Foundation

/// Entitlement follows physical trades, even when identification assigns their costs elsewhere.
struct DistributionPlan {
  var events: [AssetEvent] = []
  var groupIICost: [UUID: Decimal] = [:]
  var unavailableAtClose: [CalculationTimeline.DayKey: Decimal] = [:]
}

enum AssetEventValidator {
  private static let absoluteAmountTolerance = Decimal.parse("0.0001") ?? Decimal(0)
  private static let relativeAmountTolerance = Decimal.parse("0.00001") ?? Decimal(0)

  /// Check the amounts using the same replay as calculation.
  static func validate(transactions: [Transaction], assetEvents: [AssetEvent]) throws {
    _ = try self.plan(transactions: transactions, assetEvents: assetEvents)
  }

  /// Normalize accepted broker quantities and retain the physical cost floor for pool replay.
  static func plan(transactions: [Transaction], assetEvents: [AssetEvent]) throws -> DistributionPlan {
    let grouped = CalculationTimeline.groupDistributions(assetEvents)
    guard grouped.contains(where: { $0.distributionType != nil }) else {
      return DistributionPlan(events: grouped)
    }
    let trades = Dictionary(grouping: transactions) { CalculationTimeline.dayKey(asset: $0.asset, date: $0.date) }
    let events = Dictionary(grouping: grouped) { CalculationTimeline.dayKey(asset: $0.asset, date: $0.date) }
    let keys = Set(trades.keys).union(events.keys).sorted(by: CalculationTimeline.dayKeySortsBefore)
    var holdings: [String: PhysicalHolding] = [:]
    var plan = DistributionPlan()
    for key in keys {
      var holding = holdings.removeValue(forKey: key.asset) ?? PhysicalHolding()
      let dayEvents = events[key, default: []]
      var uplift: Decimal = 0
      for event in dayEvents {
        if let ratio = UnitRatio(event) {
          holding.rescale(by: ratio)
          plan.events.append(event)
          continue
        }
        let expected = event.type == .dividend ? max(0, holding.quantity) : holding.groupIIQuantity
        try self.validateDistributionAmount(
          asset: event.asset, date: event.date, type: event.type, expected: expected, actual: event.distributionAmount)
        if event.type == .dividend {
          uplift = EventAllocationMath.cumulativeValue(
            totalValue: event.distributionValue, allocatedQuantity: holding.groupIIQuantity, totalQuantity: expected)
        } else {
          plan.groupIICost[event.id] = holding.groupIICost + uplift
        }
        var normalized = try AssetEvent(
          id: event.id, sourceOrder: event.sourceOrder, type: event.type, date: event.date, asset: event.asset,
          distributionAmount: expected, distributionValue: event.distributionValue)
        normalized.sourceIDs = event.sourceIDs
        plan.events.append(normalized)
      }
      if dayEvents.contains(where: { $0.distributionType != nil }) {
        holding.closePeriod()
      }
      if let rows = trades[key] {
        let excluded = holding.apply(rows)
        if excluded > 0 { plan.unavailableAtClose[key] = excluded }
      }
      holdings[key.asset] = holding
    }
    return plan
  }

  private static func validateDistributionAmount(
    asset: String,
    date: Date,
    type: AssetEventType,
    expected: Decimal,
    actual: Decimal) throws
  {
    guard expected > 0, self.amountsMatch(expected, actual) else {
      throw CalculationError.invalidAssetEventAmount(
        asset: asset,
        date: date,
        type: type,
        expected: expected,
        actual: actual)
    }
  }

  private static func amountsMatch(_ lhs: Decimal, _ rhs: Decimal) -> Bool {
    let tolerance = max(self.absoluteAmountTolerance, abs(lhs) * self.relativeAmountTolerance)
    return abs(lhs - rhs) <= tolerance
  }
}
