import Foundation

/// One event's allocation history bridges matched acquisitions and final pool settlement.
struct CapitalReturnAllocation {
  var quantity: Decimal = 0
  var attributedValue: Decimal = 0
  var attributableCost: Decimal = 0
  var matchedCostReduction: Decimal = 0

  static func adding(_ lhs: Self, _ rhs: Self) -> Self {
    Self(
      quantity: lhs.quantity + rhs.quantity,
      attributedValue: lhs.attributedValue + rhs.attributedValue,
      attributableCost: lhs.attributableCost + rhs.attributableCost,
      matchedCostReduction: lhs.matchedCostReduction + rhs.matchedCostReduction)
  }

  enum SettlementError: Error { case missingEntitlement, inconsistentAllocation }

  /// Consume only the remaining event value. The final eligible match receives any fractional residual.
  func allocate(_ event: AssetEvent, eventUnits: Decimal, attributableCost: Decimal,
                remainingMatchedCost: Decimal) throws -> Self
  {
    guard case .capitalReturn(let amount, let value) = event.kind else { throw SettlementError.inconsistentAllocation }
    let remaining = max(0, value - self.attributedValue)
    let proportional = EventAllocationMath.proportionalValue(
      eventValue: value,
      destinationQuantity: eventUnits,
      eligibleQuantity: amount)
    let share = self.quantity + eventUnits >= amount ? remaining : min(proportional, remaining)
    try CapitalReturnValidator.validate(
      asset: event.asset,
      date: event.date,
      value: share,
      availableCost: attributableCost)
    return Self(quantity: eventUnits, attributedValue: share, attributableCost: attributableCost,
                matchedCostReduction: min(share, remainingMatchedCost))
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
    let reduction = residual + (self.attributedValue - self.matchedCostReduction)
    try CapitalReturnValidator.validate(asset: event.asset, date: event.date, value: reduction, availableCost: poolCost)
    return reduction
  }
}
