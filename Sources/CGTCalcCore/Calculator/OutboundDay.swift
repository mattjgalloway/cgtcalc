import Foundation

/// One effective sale and any transfers share identification for an asset and date.
struct OutboundDay {
  let first: Transaction
  private let rows: [Transaction]
  let quantity: Decimal

  /// The caller groups the already merged sales and transfers in chronological order.
  init?(_ rows: [Transaction]) {
    guard let first = rows.first else { return nil }
    self.first = first
    self.rows = rows
    self.quantity = rows.reduce(0) { $0 + $1.quantity }
  }

  /// Price destinations in a stable economic order. Transfers only need their
  /// total basis, so only the taxable sale receives a breakdown of the matches.
  func allocate(identification: BedAndBreakfastMatcher.Identification, draw: Section104Pool.Draw) throws
    -> (sale: Disposal?, transfers: [SpouseTransferOut])
  {
    let ordered = self.rows.sorted { lhs, rhs in
      if lhs.type != rhs.type { return lhs.type == .sell }
      return lhs.quantity < rhs.quantity
    }
    let total = identification.cost.adding(draw.cost)
    try ArithmeticRangeError.check(total.amount)
    let costs = try self.destinationCosts(total, for: ordered)
    var sale: Disposal?
    var transfers: [SpouseTransferOut] = []
    for (row, cost) in zip(ordered, costs) {
      if row.type.isTaxableDisposal {
        sale = try self.disposal(
          for: row,
          cost: cost,
          original: total.proportion,
          identification: identification,
          draw: draw)
      } else {
        transfers.append(SpouseTransferOut(transaction: row, costBasis: cost))
      }
    }
    return (sale, transfers)
  }

  /// Preserve cumulative prices whenever possible. If several tiny transfers
  /// cannot be reconciled at the sale's scale, price their combined handoff
  /// first and split that actual balance at its own precision.
  private func destinationCosts(_ total: MatchedCost, for rows: [Transaction]) throws -> [Decimal] {
    let pricing = CostAllocation(cost: total.amount, quantity: self.quantity)
    let quantities = rows.map(\.quantity)
    do {
      return try pricing.portions(for: quantities, original: total.proportion)
    } catch is ArithmeticRangeError where rows.count > 2 && rows[0].type.isTaxableDisposal {
      let transfers = Array(quantities.dropFirst())
      let units = transfers.reduce(0,+)
      let combined = try pricing.portions(for: [quantities[0], units], original: total.proportion)
      let handoff = CostAllocation(cost: combined[1], quantity: units)
      let costs = try handoff.portions(for: transfers, original: total.proportion?.share(units, of: self.quantity))
      return [combined[0]] + costs
    }
  }

  /// Deduct sale expenses once, after the shared basis has been allocated.
  private func disposal(for sale: Transaction, cost: Decimal, original: AllocationRatio?,
                        identification: BedAndBreakfastMatcher.Identification,
                        draw: Section104Pool.Draw) throws -> Disposal
  {
    let rawGain = sale.proceeds - cost - sale.expenses
    try ArithmeticRangeError.check(rawGain, cost + sale.expenses)
    var purchases = identification.matches
    var pool = draw.matches
    var proportion = original
    if self.rows.count > 1 {
      (purchases, pool) = try self.breakdown(for: sale, cost: cost, purchases: purchases, pool: pool)
      proportion = proportion?.share(sale.quantity, of: self.quantity)
    }
    var disposal = Disposal(
      sellTransaction: sale, taxYear: TaxYear.from(date: sale.date),
      gain: TaxMethods.roundedGain(rawGain), rawGain: rawGain,
      rawProceeds: sale.proceeds, rawAllowableCosts: cost + sale.expenses,
      section104Matches: pool, bedAndBreakfastMatches: purchases)
    disposal.proportionalCost = proportion?.adding(sale.expenses)
    // A shared draw includes transfers, so it cannot verify the sale's remainder.
    if self.rows.count == 1, !purchases.isEmpty, !pool.isEmpty, draw.quantity == identification.remaining.value {
      disposal.poolRemainder = draw.quantity
    }
    return disposal
  }

  /// Quantities and costs reconcile to the sale independently. Use the same units
  /// on both dates unless identification actually converted the purchase.
  private func breakdown(for sale: Transaction, cost: Decimal,
                         purchases: [BedAndBreakfastMatch], pool: [Section104Match]) throws
    -> ([BedAndBreakfastMatch], [Section104Match])
  {
    let quantities = try CostAllocation.attribute(sale.quantity, to: purchases.map(\.quantity) + pool.map(\.quantity))
    let costs = try CostAllocation.attribute(cost, to: purchases.map(\.cost) + pool.map(\.cost))
    let totalQuantity = self.quantity
    let returns = purchases.map { -$0.eventAdjustment }
    let reduction = returns.reduce(0,+)
    // Split the voucher once between sale and transfers before attributing
    // the sale's share. Rounding each source independently can lose it.
    let original = AllocationRatio(reduction)
    let saleReduction = try CostAllocation(cost: reduction, quantity: totalQuantity)
      .portions(for: [sale.quantity, totalQuantity - sale.quantity], original: original)[0]
    let reductions = try CostAllocation.attribute(
      saleReduction, to: returns, original: original?.share(sale.quantity, of: totalQuantity))
    let acquisitions = purchases.enumerated().map { index, match in
      let buyQuantity = match.quantity == match.buyDateQuantity ? quantities[index]
        : match.buyDateQuantity.prorated(sale.quantity, outOf: totalQuantity)
      var share = BedAndBreakfastMatch(
        buyTransaction: match.buyTransaction, quantity: quantities[index],
        buyDateQuantity: buyQuantity,
        eventAdjustment: -reductions[index],
        cost: costs[index])
      share.purchaseShare = match.purchaseShare.prorated(sale.quantity, outOf: totalQuantity)
      return share
    }
    let pooled = pool.enumerated().map { index, match in
      let offset = purchases.count + index
      return Section104Match(
        transactionId: match.transactionId, sourceOrder: match.sourceOrder,
        quantity: quantities[offset], cost: costs[offset],
        date: match.date, poolQuantity: match.poolQuantity, poolCost: match.poolCost)
    }
    return (acquisitions, pooled)
  }
}
