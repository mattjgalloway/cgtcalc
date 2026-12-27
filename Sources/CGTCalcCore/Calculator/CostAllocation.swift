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

  /// A rounded endpoint must not exhaust or overdraw an open balance. Price
  /// the small remainder directly when the usual debit would consume it.
  func preservingRemainder(of debit: Decimal, taking units: Decimal) -> Decimal {
    guard debit.isFinite, self.cost > 0, debit >= self.cost, units < self.quantity else { return debit }
    let remainder = self.cost.prorated(self.quantity - units, outOf: self.quantity)
    return self.cost - remainder
  }

  func share(from start: Decimal, to end: Decimal) -> Decimal {
    self.through(end) - self.through(start)
  }

  /// Attribute one ledger total to source rows without overdrawing any of them.
  static func attribute(_ total: Decimal, to sources: [Decimal], original: AllocationRatio? = nil) throws -> [Decimal] {
    let available = sources.reduce(0,+)
    guard total.isFinite, available.isFinite, total <= available, sources.allSatisfy({ $0 >= 0 })
    else { throw ArithmeticRangeError() }
    if total == available { return sources }
    return try Self(cost: total, quantity: available)
      .portions(for: sources, original: original ?? AllocationRatio(total), limitedBySource: true)
  }

  /// Prefer exact cumulative endpoints from the original price. Multiplying a
  /// rounded draw by another fraction can change a break-even disposal.
  func portions(for weights: [Decimal], original: AllocationRatio?, limitedBySource: Bool = false) throws -> [Decimal] {
    guard self.cost.isFinite, self.cost >= 0 else { throw ArithmeticRangeError() }
    if weights.count == 1 { return [self.cost] }
    guard self.cost > 0 else { return weights.map { _ in 0 } }
    var through: Decimal = 0
    var previous: Decimal = 0
    let amounts = weights.map { weight in
      through += weight
      let endpoint = through >= self.quantity ? self.cost
        : original?.share(through, of: self.quantity)?.exactValue ?? self.through(through)
      let amount = endpoint - previous
      previous = endpoint
      return amount
    }

    func valid(_ parts: [Decimal]) -> Bool {
      zip(parts, weights).allSatisfy { part, weight in
        part.isFinite && (weight == 0 ? part == 0 : part > 0)
          && (!limitedBySource || part <= weight)
      }
    }
    if valid(amounts), amounts.reduce(0,+) == self.cost { return amounts }

    // Coincident endpoints can hide a real source. Price small amounts directly.
    // The largest transfer comes last, so it can absorb residue without changing
    // an exact sale. For explanatory rows use the largest source instead.
    guard let largest = weights.indices.max(by: { weights[$0] < weights[$1] }) else {
      throw ArithmeticRangeError()
    }
    let residual = limitedBySource ? largest : weights.count - 1
    var precise = amounts
    var balance = self.cost
    for index in weights.indices where index != residual {
      let exact = original?.share(weights[index], of: self.quantity)?.exactValue
      let part = exact ?? self.cost.prorated(weights[index], outOf: self.quantity)
      let next = balance - part
      // For a recurring share, record the debit that actually reduced the balance.
      precise[index] = exact ?? (next < balance ? balance - next : part)
      balance = next
    }
    precise[residual] = balance
    guard valid(precise), precise.reduce(0,+) == self.cost else { throw ArithmeticRangeError() }
    return precise
  }
}
