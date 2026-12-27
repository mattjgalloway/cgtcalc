import Foundation

/// Entitlement follows physical trades, even when identification assigns their costs elsewhere.
struct DistributionPlan {
  var events: [AssetEvent] = []
  var groupIIUnits: [UUID: UnitBalance] = [:]
  var groupIICost: [UUID: Decimal] = [:]
  var exitCorrections: [CalculationTimeline.DayKey: Decimal] = [:]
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
    let grouped = try CalculationTimeline.checkedGroupedDistributions(assetEvents)
    guard grouped.contains(where: { $0.distribution != nil || UnitRatio($0)?.decimalMultiplier == true }) else {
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
        guard var distribution = event.distribution else {
          if let ratio = UnitRatio(event) { holding.rescale(by: ratio) }
          plan.events.append(event)
          continue
        }
        let eligible = holding.groupIIUnits
        let expected = distribution.category == .dividend ? max(0, holding.quantity) : eligible.value
        try self.validateDistributionAmount(
          asset: event.asset, date: event.date, type: event.type, expected: expected, actual: distribution.amount)
        switch distribution.category {
        case .dividend:
          uplift = try EventAllocationMath.cumulativeValue(
            totalValue: distribution.value, allocatedQuantity: eligible.value, totalQuantity: expected)
        case .capitalReturn:
          plan.groupIIUnits[event.id] = eligible
          let cost = holding.groupIICost + uplift
          try ArithmeticRangeError.check(cost)
          plan.groupIICost[event.id] = cost
        }
        distribution.amount = expected
        plan.events.append(event.replacingDistribution(distribution, sourceIDs: event.sourceIDs))
      }
      if dayEvents.contains(where: { $0.distribution != nil }) {
        holding.closePeriod()
      }
      if let rows = trades[key] {
        let day = holding.apply(rows)
        if day.unavailable > 0 { plan.unavailableAtClose[key] = day.unavailable }
        if let exit = day.exitCorrection { plan.exitCorrections[key] = exit }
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
    let relative = abs(lhs).scaled(by: self.relativeAmountTolerance)
    let tolerance = relative.isFinite ? max(self.absoluteAmountTolerance, relative) : self.absoluteAmountTolerance
    return abs(lhs - rhs) <= tolerance
  }
}
