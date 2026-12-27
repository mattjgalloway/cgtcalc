import Foundation

/// Allocate costs by cumulative quantity. Subtracting successive endpoints gives
/// each destination its share and sends the exact remainder to the final one.
struct CostAllocation {
  let cost: Decimal
  let quantity: Decimal

  /// Keep the original proportion for annual sums of independently rounded shares.
  func proportion(_ units: UnitBalance) -> AllocationRatio? {
    // Reduce the unit ratio before introducing the cost's decimal scale.
    AllocationRatio(self.cost).flatMap { units.share(of: $0, outOf: UnitBalance(self.quantity)) }
  }

  /// Retain full totals and leave the final recipient the remainder. Leave guard digits for summing
  /// repeating ratios in Foundation Decimal before whole-pound reporting.
  func through(_ units: Decimal) -> Decimal {
    guard units > 0, self.quantity > 0 else { return 0 }
    guard units < self.quantity else { return self.cost }
    let part = self.cost.prorated(units, outOf: self.quantity)
    let scale = max(24, -self.cost.exponent)
    return part.exponent < -scale ? part.rounded(to: scale) : part
  }

  /// Use the unchanged purchase ratio across successive pool draws. Whenever
  /// the balance is exactly representable, settle any prior division remainder
  /// on this draw so it cannot drift into the price of a later full disposal.
  func draw(_ units: Decimal, remainingQuantity: Decimal, remainingCost: Decimal) -> Decimal {
    let balance = remainingQuantity - units
    guard balance > 0 else { return remainingCost }
    let balanceCost = self.through(balance)
    let crossProduct = balanceCost.scaled(by: self.quantity)
    if crossProduct.isFinite, crossProduct == self.cost.scaled(by: balance) {
      return remainingCost - balanceCost
    }
    return self.through(units)
  }

  func share(from start: Decimal, to end: Decimal) -> Decimal {
    self.through(end) - self.through(start)
  }
}
