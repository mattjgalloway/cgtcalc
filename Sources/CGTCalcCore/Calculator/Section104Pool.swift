import Foundation

/// Live pool accounting. A source records provenance and units only. Prices belong to snapshots.
struct Section104Pool {
  struct Source {
    let transactionId: UUID
    var sourceOrder: Int?
    var quantity: Decimal
    let date: Date
  }

  var quantity: Decimal = 0
  var costBasis: Decimal = 0
  var pool: [Source] = []
  // A sale preserves the pool average. Keep the pre-sale ratio until another action changes it.
  var pricingBasis: CostAllocation?
  var hasDecimalMultiplier = false

  /// Fractional legacy multipliers can approximate an exact restructure ratio.
  /// Limit their extra tolerance to whole-unit closures and at most a trillionth of a unit.
  func isFullDisposal(_ requested: Decimal) -> Bool {
    if QuantityMaths.isNearFullPoolConsumption(requested: requested, available: self.quantity) { return true }
    guard self.hasDecimalMultiplier, requested > 0, requested == requested.rounded(to: 0) else { return false }
    let relative = Decimal(sign: .plus, exponent: -15, significand: 1)
    let cap = Decimal(sign: .plus, exponent: -12, significand: 1)
    return abs(self.quantity - requested) <= min(cap, requested * relative)
  }

  /// A new acquisition resets the ratio used for successive partial sales.
  mutating func deposit(_ slice: AcquisitionDay.Slice) {
    let buy = slice.buy
    self.quantity += slice.quantity
    self.costBasis += slice.cost
    self.pricingBasis = nil
    self.pool.append(Source(
      transactionId: buy.id,
      sourceOrder: buy.sourceOrder,
      quantity: slice.quantity,
      date: buy.date))
  }
}
