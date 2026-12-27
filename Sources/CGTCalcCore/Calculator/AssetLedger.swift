import Foundation

/// Mutable state for one asset and one calculation attempt. The schedule is reusable.
struct AssetLedger {
  private let schedule: AssetSchedule
  private let distributions: DistributionPlan
  private var holding = Section104Pool()
  private var income = ERILedger()
  private var usedByDay: [Date: UnitBalance] = [:]
  private var allocatedCapitalReturns: [UUID: CapitalReturnAllocation] = [:]
  private var nextAction = 0

  /// Start at the beginning of the asset's timeline with no prior matches.
  init(schedule: AssetSchedule, distributions: DistributionPlan) {
    self.schedule = schedule
    self.distributions = distributions
  }

  /// Identify all outbounds on the day together. Only the unmatched balance draws on the pool.
  mutating func identify(asset: String, on date: Date, quantity: Decimal) throws
    -> (BedAndBreakfastMatcher.Identification, Section104Processor.Draw)
  {
    let identification = try BedAndBreakfastMatcher.findMatches(
      on: date, quantity: quantity, schedule: self.schedule,
      usedByDay: &self.usedByDay, allocatedCapitalReturns: &self.allocatedCapitalReturns,
      distributions: self.distributions)
    // Purchases arrive in date order. Only the furthest match needs checking.
    if let last = identification.matches.last {
      try ERILedger.validateMatch(from: date, to: last.buyTransaction.date, events: self.schedule.events)
    }

    let key = CalculationTimeline.dayKey(asset: asset, date: date)
    try self.replay(through: date, exitCorrection: self.distributions.exitCorrections[key])
    let needed = identification.remaining
    try self.income.settle(through: date, beforeDraw: needed.value > 0, into: &self.holding)
    let draw = Section104Processor.draw(quantityNeeded: needed, holding: self.holding)
    let matched = quantity - needed.value + draw.quantity
    guard QuantityMaths.isReconciledMatch(requested: quantity, matched: matched) else {
      if let day30 = UTC.calendar.date(byAdding: .day, value: 30, to: date),
         let later = self.schedule.purchases.first(where: { $0.date > day30 })
      {
        throw CalculationError.unsupportedLaterAcquisitionIdentification(
          asset: asset, date: date, requested: quantity, matched: matched,
          firstLaterAcquisitionDate: later.date)
      }
      throw CalculationError.insufficientShares(asset: asset, date: date, requested: quantity, matched: matched)
    }
    self.holding = Section104Processor.applying(draw, to: self.holding)
    return (identification, draw)
  }

  /// Settle every outstanding credit, including any due after the last input day.
  mutating func finish() throws -> (holding: Section104Holding, adjustments: [UUID: ERIAdjustment]) {
    try self.replay(through: nil)
    try self.income.settle(through: nil, into: &self.holding)
    return (Section104Processor.closingHolding(self.holding), self.income.adjustments)
  }

  /// A sale-day restructure precedes the draw. A sale-day ERI stays on the cursor
  /// to capture the closing balance on the next replay, including final settlement.
  private mutating func replay(through date: Date?, exitCorrection: Decimal? = nil) throws {
    var correction = exitCorrection
    while self.nextAction < self.schedule.actions.count {
      let action = self.schedule.actions[self.nextAction]
      if let date, action.date > date { break }
      if action.date == date, case .event(let event) = action, case .eri = event.kind { break }
      try self.income.settle(through: action.date, into: &self.holding)
      switch action {
      case .purchase(let purchase):
        // A legacy closure applies to the old balance, before any new purchases.
        if purchase.date == date, let amount = correction {
          self.holding.settleLegacyExit(correction: amount)
          correction = nil
        }
        let used = self.usedByDay.removeValue(forKey: purchase.date) ?? UnitBalance()
        try ArithmeticRangeError.check(purchase.day.pricing.cost, purchase.day.pricing.quantity)
        try self.holding.deposit(purchase.day.using(used))
      case .event(let event):
        let before = self.holding.quantity
        try self.apply(event)
        guard before == 0 || self.holding.quantity > 0 else { throw ArithmeticRangeError() }
      }
      try ArithmeticRangeError.check(self.holding.quantity, self.holding.costBasis)
      self.nextAction += 1
    }
    if let correction { self.holding.settleLegacyExit(correction: correction) }
  }

  /// Apply a scheduled event to the live pool with its validated physical entitlement.
  private mutating func apply(_ event: AssetEvent) throws {
    switch event.kind {
    case .eri(let perUnit):
      try self.income.record(event, perUnit: perUnit, units: self.holding.units)
    case .split, .unsplit, .restruct:
      self.holding = Section104Processor.applyRestructureEvents([event], to: self.holding)
    case .capitalReturn:
      guard let cost = self.distributions.groupIICost[event.id] else {
        throw CapitalReturnAllocation.SettlementError.missingEntitlement
      }
      let matched = self.allocatedCapitalReturns.removeValue(forKey: event.id) ?? CapitalReturnAllocation()
      let reduction = try matched.poolReduction(for: event, groupIICost: cost, poolCost: self.holding.costBasis)
      // Only the documented monetary tolerance can reach this floor.
      if reduction > 0 {
        self.holding.adjustCost(by: -min(reduction, self.holding.costBasis),
                                proportion: matched.proportionalPoolAdjustment(for: event))
      }
    case .dividend(let amount, let value):
      guard value > 0 else { return }
      guard self.holding.quantity > 0 else {
        throw CalculationError.invalidAssetEventAmount(
          asset: event.asset, date: event.date, type: .dividend, expected: 0, actual: amount)
      }
      self.holding.adjustCost(by: value)
    }
  }
}
