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

  /// Validate the new debit against the same purchase as any reserved same-day outbounds.
  func applying(_ debit: Debit, reserved: Decimal) throws -> Debit {
    let total = self.pricing.quantity
    guard let units = self.used.units.adding(debit.units, within: total),
          reserved == 0 || units.adding(UnitBalance(reserved), within: total) != nil
    else { throw ArithmeticRangeError() }
    return Debit(units: units, cost: self.used.cost + debit.cost)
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

  /// Explain a priced debit without changing either the sale quantity or the
  /// voucher. Each reduction is limited by its source's gross acquisition cost.
  func matches(for debit: Debit, saleQuantity: Decimal, reduction: Decimal) throws -> [BedAndBreakfastMatch] {
    let slices = try self.slices(for: debit)
    let saleUnits = try Self.saleQuantities(
      saleQuantity, bought: debit.units.value, fills: slices.map(\.quantity))
    // Subtracting the voucher separately on each row can change the sale
    // total. Partition the net directly and keep the original reduction intact.
    let gross = slices.map(\.cost)
    let costs = reduction == 0 ? gross : try CostAllocation.attribute(debit.cost - reduction, to: gross)
    var reductions = zip(gross, costs).map(-)
    if reductions.reduce(0,+) != reduction {
      reductions = try CostAllocation.attribute(reduction, to: gross)
    }
    return slices.enumerated().map { index, slice in
      var match = BedAndBreakfastMatch(
        buyTransaction: slice.buy, quantity: saleUnits[index], buyDateQuantity: slice.quantity,
        eventAdjustment: -reductions[index], cost: costs[index])
      match.purchaseShare = PurchaseShare(units: debit.units, total: self.pricing.quantity)
      return match
    }
  }

  /// Converted fills must end at the identified quantity, even when the
  /// purchase units recur. Reprice at full precision if a small fill disappears.
  private static func saleQuantities(_ sold: Decimal, bought: Decimal, fills: [Decimal]) throws -> [Decimal] {
    guard sold != bought else { return fills }
    let conversion = CostAllocation(cost: sold, quantity: bought)
    var through: Decimal = 0
    let quantities = fills.enumerated().map { index, quantity in
      let start = through
      through = index == fills.count - 1 ? bought : through + quantity
      return conversion.share(from: start, to: through)
    }
    if quantities.allSatisfy({ $0.isFinite && $0 > 0 }) { return quantities }
    return try conversion.portions(for: fills, original: AllocationRatio(sold))
  }

  /// Attribute the day-level quantities and costs to their original source rows.
  func slices(for debit: Debit) throws -> [Slice] {
    let units = debit.units.value
    guard units > 0 else { return [] }
    let end = self.used.units.adding(debit.units).value
    // A settled debit can include a final digit from another purchase day.
    // Its total is authoritative, but its share of each fill still uses the original ratio.
    let original = self.buys.count > 1 ? self.pricing.proportion(debit.units) : nil
    let costs = try CostAllocation.attribute(debit.cost, to: self.buys.map(\.totalCost), original: original)
    let startUnits = CostAllocation(cost: self.used.units.value, quantity: self.pricing.quantity)
    let endUnits = CostAllocation(cost: end, quantity: self.pricing.quantity)
    var quantityThrough: Decimal = 0
    let slices = zip(self.buys, costs).map { buy, cost in
      let startQuantity = quantityThrough
      quantityThrough += buy.quantity
      let quantity = endUnits.share(from: startQuantity, to: quantityThrough)
        - startUnits.share(from: startQuantity, to: quantityThrough)
      return Slice(buy: buy, quantity: quantity, cost: cost)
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
