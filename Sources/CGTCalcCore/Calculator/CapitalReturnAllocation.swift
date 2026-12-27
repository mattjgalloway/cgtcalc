import Foundation

/// One event's allocation history bridges matched acquisitions and final pool settlement.
struct CapitalReturnAllocation {
  private var units = UnitBalance()
  var attributedValue: Decimal = 0
  var attributableCost: Decimal = 0
  var matchedCostReduction: Decimal = 0
  /// Carry the complement of a repeating matched reduction to the original pooled purchase.
  private var proportionalReduction = AllocationRatio(0)

  static func adding(_ lhs: Self, _ rhs: Self) -> Self {
    Self(
      units: lhs.units.adding(rhs.units),
      attributedValue: lhs.attributedValue + rhs.attributedValue,
      attributableCost: lhs.attributableCost + rhs.attributableCost,
      matchedCostReduction: lhs.matchedCostReduction + rhs.matchedCostReduction,
      proportionalReduction: rhs.proportionalReduction.flatMap { lhs.proportionalReduction?.adding($0) })
  }

  enum SettlementError: Error { case missingEntitlement, inconsistentAllocation }

  /// Consume only the remaining event value. The final eligible match receives any fractional residual.
  func allocate(_ event: AssetEvent, eventUnits: UnitBalance, eligibleUnits: UnitBalance? = nil,
                acquisitionShare: AllocationRatio? = nil,
                attributableCost: Decimal,
                remainingMatchedCost: Decimal) throws -> Self
  {
    guard case .capitalReturn(let amount, let value) = event.kind else { throw SettlementError.inconsistentAllocation }
    let remaining = max(0, value - self.attributedValue)
    let total = eligibleUnits ?? UnitBalance(amount)
    let portion = eventUnits.share(of: value, outOf: total)
    let share: Decimal
    var exactReduction: AllocationRatio?
    // Three converted thirds can consume the whole event even when their Decimal sum falls short.
    if self.units.adding(eventUnits).covers(total) {
      share = remaining
    } else if value > 0, let portion,
              let net = acquisitionShare?.adding(portion.negated)?.exactValue,
              net >= 0, net < remainingMatchedCost, remainingMatchedCost - net <= remaining
    {
      // A fee and equalisation can both repeat yet cancel exactly. Derive the
      // return from the actual cumulative debit so all destinations still reconcile.
      share = remainingMatchedCost - net
      exactReduction = portion
    } else {
      share = try min(remaining, EventAllocationMath.proportionalValue(
        eventValue: value, destinationQuantity: eventUnits.value, eligibleQuantity: amount))
    }
    try CapitalReturnValidator.validate(
      asset: event.asset,
      date: event.date,
      value: share,
      availableCost: attributableCost)
    let reduction = min(share, remainingMatchedCost)
    return Self(units: eventUnits, attributedValue: share, attributableCost: attributableCost,
                matchedCostReduction: reduction, proportionalReduction: exactReduction ?? AllocationRatio(reduction))
  }

  /// The pool receives the total return less the reduction already taken by matched units.
  func proportionalPoolAdjustment(for event: AssetEvent) -> AllocationRatio? {
    guard case .capitalReturn(_, let value) = event.kind else { return nil }
    return self.proportionalReduction?.adding(-value)
  }

  /// Only the residual uses the surviving Group II basis. Any dividend-funded part also reduces the pool.
  func poolReduction(for event: AssetEvent, groupIICost: Decimal, poolCost: Decimal) throws -> Decimal {
    guard case .capitalReturn(_, let value) = event.kind,
          self.matchedCostReduction <= self.attributedValue, self.attributedValue <= value
    else {
      throw SettlementError.inconsistentAllocation
    }
    let residual = value - self.attributedValue
    try CapitalReturnValidator.validate(asset: event.asset, date: event.date, value: residual,
                                        availableCost: max(0, groupIICost - self.attributableCost))
    // Preserve the more specific destination errors above, then enforce one tolerance for the whole voucher.
    try CapitalReturnValidator.validate(asset: event.asset, date: event.date, value: value, availableCost: groupIICost)
    let reduction = residual + (self.attributedValue - self.matchedCostReduction)
    try CapitalReturnValidator.validate(asset: event.asset, date: event.date, value: reduction, availableCost: poolCost)
    return reduction
  }
}
