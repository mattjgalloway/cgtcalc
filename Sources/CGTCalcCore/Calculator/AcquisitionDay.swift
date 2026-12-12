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
  let used: Decimal
  var remaining: Decimal { max(0, self.pricing.quantity - self.used) }

  /// Collect the acquisition costs, including expenses and spouse transfers.
  init(_ buys: [Transaction], usedQuantities: [UUID: Decimal]) {
    self.buys = buys
    self.pricing = CostAllocation(
      cost: buys.reduce(0) { $0 + $1.totalCost },
      quantity: buys.reduce(0) { $0 + $1.quantity })
    self.used = buys.reduce(0) { $0 + usedQuantities[$1.id, default: 0] }
  }

  /// Attribute the day-level quantities and costs to their original source rows.
  func slices(taking units: Decimal) -> [Slice] {
    guard units > 0 else { return [] }
    let end = self.used + units
    let cost = self.pricing.share(from: self.used, to: end)
    let costs = CostAllocation(cost: cost, quantity: self.pricing.cost)
    let startUnits = CostAllocation(cost: self.used, quantity: self.pricing.quantity)
    let endUnits = CostAllocation(cost: end, quantity: self.pricing.quantity)
    var quantityThrough: Decimal = 0
    var costThrough: Decimal = 0
    return self.buys.compactMap { buy in
      let startQuantity = quantityThrough
      let startCost = costThrough
      quantityThrough += buy.quantity
      costThrough += buy.totalCost
      let quantity = endUnits.share(from: startQuantity, to: quantityThrough)
        - startUnits.share(from: startQuantity, to: quantityThrough)
      guard quantity > 0 else { return nil }
      return Slice(buy: buy, quantity: quantity, cost: costs.share(from: startCost, to: costThrough))
    }
  }
}
