import Foundation

/// Live pool accounting. A source records provenance and units only. Prices belong to snapshots.
struct Section104Pool {
  struct Source {
    let transactionId: UUID
    var sourceOrder: Int?
    var units: UnitBalance
    var quantity: Decimal { self.units.value }
    let date: Date
  }

  var units = UnitBalance()
  var quantity: Decimal { self.units.value }
  var costBasis: Decimal = 0
  var pool: [Source] = []
  /// A sale preserves the pool average. Keep the pre-sale ratio until another action changes it.
  var pricingBasis: CostAllocation?
  // A deposit resets the pricing basis but must not turn rounded thirds into exact inputs.
  var proportionalCost: AllocationRatio?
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

  /// Carry unresolved cost through any change to the basis, including distributions.
  mutating func adjustCost(by amount: Decimal, proportion: AllocationRatio? = nil) {
    self.pricingBasis = nil
    self.costBasis += amount
    if let prior = self.proportionalCost {
      // An accepted return within the cost-floor tolerance can exhaust the
      // fraction even if the Decimal balance still has a final digit.
      let adjusted = (proportion ?? AllocationRatio(amount)).flatMap { prior.adding($0) }
      self.proportionalCost = self.costBasis > 0 && adjusted?.isNegative == false ? adjusted : nil
    }
  }

  /// The unmatched balance is the complement of the identified purchase share.
  mutating func deposit(_ day: AcquisitionDay) throws {
    guard day.remaining > 0 else { return }
    let slices = try day.slices(taking: day.remaining)
    let previous = self.proportionalCost ?? AllocationRatio(self.costBasis)
    let initialCount = self.pool.count
    for slice in slices where !self.pool.contains(where: { $0.transactionId == slice.buy.id }) {
      self.deposit(slice)
    }
    if day.used > 0, self.pool.count - initialCount == slices.count {
      self.proportionalCost = day.pricing.proportion(day.remaining).flatMap { previous?.adding($0) }
    }
  }

  /// Retain the original source for the matched quantity breakdown.
  private mutating func deposit(_ slice: AcquisitionDay.Slice) {
    let buy = slice.buy
    self.units.add(slice.quantity)
    self.adjustCost(by: slice.cost)
    self.pool.append(Source(
      transactionId: buy.id,
      sourceOrder: buy.sourceOrder,
      units: UnitBalance(slice.quantity),
      date: buy.date))
  }
}
