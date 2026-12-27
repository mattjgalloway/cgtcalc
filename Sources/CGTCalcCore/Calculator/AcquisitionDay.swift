import Foundation

/// Price a day's acquisitions once. Both identification and pool replay use the
/// same cumulative amounts, so a partial match leaves the exact balance behind.
struct AcquisitionDay {
  /// Units and gross cost must move together. Equalisation affects the sale,
  /// never the amount of the original purchase left to deposit.
  struct Debit {
    let units: UnitBalance
    let cost: Decimal

    static let zero = Debit(units: UnitBalance(), cost: 0)

    func adding(_ other: Self) -> Self {
      Self(units: self.units.adding(other.units), cost: self.cost + other.cost)
    }
  }

  struct Slice {
    let buy: Transaction
    let quantity: Decimal
    let cost: Decimal
  }

  let buys: [Transaction]
  let pricing: CostAllocation
  private(set) var used = Debit.zero
  var remainingCost: Decimal { self.pricing.cost - self.used.cost }
  var remaining: UnitBalance { UnitBalance(self.pricing.quantity).subtracting(self.used.units) }

  /// Collect the acquisition costs, including expenses and spouse transfers.
  init(_ buys: [Transaction]) {
    self.buys = buys
    self.pricing = CostAllocation(
      cost: buys.reduce(0) { $0 + $1.totalCost },
      quantity: buys.reduce(0) { $0 + $1.quantity })
  }

  /// Both matching and replay see the original day price with the current debit.
  func using(_ used: Debit) -> Self {
    var day = self
    day.used = used
    return day
  }

  /// An exact total across purchase days can settle a recurring share. Only a
  /// partial draw with a representable complement can absorb that difference.
  /// A final draw or deposit always receives the actual remaining cost.
  func debit(taking units: UnitBalance) -> Debit {
    let balance = self.remainingCost
    let end = self.used.units.adding(units)
    if units.value == self.remaining.value || end.value >= self.pricing.quantity {
      return Debit(units: units, cost: balance)
    }
    let startCost = self.pricing.through(self.used.units.value)
    // A previous settlement can change the cost of the first third. When
    // the cumulative price next becomes exact, leave the deposit exact too.
    if startCost != self.used.cost, let cumulative = self.pricing.proportion(end)?.exactValue,
       MatchedCost.fits(cumulative - self.used.cost, within: balance)
    {
      return Debit(units: units, cost: cumulative - self.used.cost)
    }
    let cost = self.pricing.through(end.value) - startCost
    let available = CostAllocation(cost: balance, quantity: self.remaining.value)
    return Debit(units: units, cost: available.preservingRemainder(of: cost, taking: units.value))
  }

  /// Attribute the day-level quantities and costs to their original source rows.
  func slices(for debit: Debit) throws -> [Slice] {
    let units = debit.units.value
    guard units > 0 else { return [] }
    let end = self.used.units.adding(debit.units).value
    let costs = CostAllocation(cost: debit.cost, quantity: self.pricing.cost)
    let startUnits = CostAllocation(cost: self.used.units.value, quantity: self.pricing.quantity)
    let endUnits = CostAllocation(cost: end, quantity: self.pricing.quantity)
    var quantityThrough: Decimal = 0
    var costThrough: Decimal = 0
    let slices = self.buys.map { buy in
      let startQuantity = quantityThrough
      let startCost = costThrough
      quantityThrough += buy.quantity
      costThrough += buy.totalCost
      let quantity = endUnits.share(from: startQuantity, to: quantityThrough)
        - startUnits.share(from: startQuantity, to: quantityThrough)
      return Slice(buy: buy, quantity: quantity, cost: costs.share(from: startCost, to: costThrough))
    }
    guard slices.contains(where: { $0.quantity <= 0 }) else { return slices }

    // Rounded cumulative endpoints can coincide on a tiny source that still has a cost.
    // Recompute this draw at full precision and settle any residual on the largest weight.
    guard let largest = slices.indices.max(by: { slices[$0].buy.quantity < slices[$1].buy.quantity }) else {
      throw AllocationError.unrepresentableSlice
    }
    var quantities = self.buys.map { units.prorated($0.quantity, outOf: self.pricing.quantity) }
    quantities[largest] += units - quantities.reduce(0,+)
    guard quantities.allSatisfy({ $0.isFinite && $0 > 0 }),
          QuantityMaths.isReconciledMatch(requested: units, matched: quantities.reduce(0,+))
    else {
      throw AllocationError.unrepresentableSlice
    }
    return zip(slices, quantities).map { Slice(buy: $0.buy, quantity: $1, cost: $0.cost) }
  }

  enum AllocationError: Error, LocalizedError {
    case unrepresentableSlice
    var errorDescription: String? { "Acquisition quantities cannot be allocated at the available decimal precision." }
  }
}
