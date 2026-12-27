import Foundation

/// Price a day's acquisitions once. Both identification and pool replay use the
/// same cumulative amounts, so a partial match leaves the exact balance behind.
struct AcquisitionDay {
  struct Slice {
    let buy: Transaction
    let quantity: Decimal
    let cost: Decimal
  }

  let buys: [Transaction]
  let pricing: CostAllocation
  private(set) var used = UnitBalance()
  var remaining: UnitBalance { UnitBalance(self.pricing.quantity).subtracting(self.used) }

  /// Collect the acquisition costs, including expenses and spouse transfers.
  init(_ buys: [Transaction]) {
    self.buys = buys
    self.pricing = CostAllocation(
      cost: buys.reduce(0) { $0 + $1.totalCost },
      quantity: buys.reduce(0) { $0 + $1.quantity })
  }

  /// Both matching and replay see the original day price with the current debit.
  func using(_ used: UnitBalance) -> Self {
    var day = self
    day.used = used
    return day
  }

  /// Debit the same cumulative endpoints for identification and the unmatched deposit.
  func cost(taking units: UnitBalance) -> Decimal {
    self.pricing.share(from: self.used.value, to: self.used.adding(units).value)
  }

  /// Attribute the day-level quantities and costs to their original source rows.
  func slices(taking balance: UnitBalance) throws -> [Slice] {
    let units = balance.value
    guard units > 0 else { return [] }
    let end = self.used.adding(balance).value
    let cost = self.cost(taking: balance)
    let costs = CostAllocation(cost: cost, quantity: self.pricing.cost)
    let startUnits = CostAllocation(cost: self.used.value, quantity: self.pricing.quantity)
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
