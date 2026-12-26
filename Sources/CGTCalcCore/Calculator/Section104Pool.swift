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
  /// A deposit resets the pricing basis but must not turn rounded thirds into exact inputs.
  var proportionalCost: AllocationRatio?

  /// A matched repurchase can keep the old pool open across a full physical exit.
  /// Adjust only the discrepancy. Earlier matches can leave other units in the pool.
  mutating func settleLegacyExit(correction: Decimal) {
    guard self.units.hasDecimalMultiplier, self.quantity + correction > 0,
          let largest = self.pool.indices.max(by: { self.pool[$0].quantity < self.pool[$1].quantity })
    else { return }
    self.pool[largest].units.add(correction)
    self.units = UnitBalance(self.quantity + correction)
    self.pricingBasis = nil
  }

  /// Unlike an ordinary distribution, ERI can introduce a recurring fraction
  /// from a restructured unit count, or cancel one left by a previous draw.
  mutating func creditIncome(_ amount: Decimal, proportion: AllocationRatio?) {
    let original = self.proportionalCost ?? AllocationRatio(self.costBasis)
    let combined = proportion.flatMap { original?.adding($0) }
    self.pricingBasis = nil
    if let exact = combined?.exactValue {
      self.costBasis = exact
      self.proportionalCost = nil
    } else {
      self.costBasis += amount
      self.proportionalCost = combined
    }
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
