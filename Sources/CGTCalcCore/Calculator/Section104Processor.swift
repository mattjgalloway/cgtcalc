import Foundation

/// Price a pool draw and attribute it to sources independently of the replay schedule.
enum Section104Processor {
  /// Authoritative draw amounts are independent of the source rows used to explain them.
  struct Draw {
    let units: UnitBalance
    var quantity: Decimal { self.units.value }
    let cost: Decimal
    let matches: [Section104Match]
    let proportionalCost: AllocationRatio?
    let remainingProportion: AllocationRatio?

    static var empty: Draw { Draw(
      units: UnitBalance(),
      cost: 0,
      matches: [],
      proportionalCost: AllocationRatio(0),
      remainingProportion: nil) }
  }

  /// Price a single draw before attributing it to the original acquisitions.
  static func draw(quantityNeeded requested: UnitBalance, holding: Section104Pool) -> Draw {
    let quantityNeeded = requested.value
    let poolQuantity = holding.quantity
    guard quantityNeeded > 0, poolQuantity > 0 else { return .empty }

    let poolCostBasis = holding.costBasis
    let consumesEntirePool = holding.units.isFullDisposal(quantityNeeded)
    let target = consumesEntirePool || quantityNeeded <= poolQuantity ? requested : holding.units
    let targetQuantity = target.value
    // Re-dividing the remainder after every sale compounds rounding error. Price
    // successive draws on the same original ratio until a basis-changing action.
    let basis = holding.pricingBasis ?? CostAllocation(cost: poolCostBasis, quantity: poolQuantity)
    let original = holding.proportionalCost ?? AllocationRatio(poolCostBasis)
    let proportionalCost = consumesEntirePool ? original : original
      .flatMap { target.share(of: $0, outOf: holding.units) }
    let remainder = proportionalCost.flatMap { original?.adding($0.negated) }
    let hasFraction = holding.proportionalCost != nil || holding.units.fraction != nil || target.fraction != nil
    let targetCost: Decimal = if consumesEntirePool {
      poolCostBasis
    } else if hasFraction, let exact = proportionalCost?.exactValue, exact >= 0, exact <= poolCostBasis {
      exact
    } else if hasFraction, let balance = remainder?.exactValue, balance >= 0, balance <= poolCostBasis {
      // Settle division residue on this recurring draw when the remaining cost is exact.
      poolCostBasis - balance
    } else {
      basis.draw(targetQuantity, remainingQuantity: poolQuantity, remainingCost: poolCostBasis)
    }
    let pricing = CostAllocation(cost: targetCost, quantity: targetQuantity)
    var remainingQuantity = targetQuantity
    var cumulativeMatchedQuantity: Decimal = 0
    var matches: [Section104Match] = []

    let poolMatches = holding.pool.filter { $0.quantity > 0 }.sorted(by: self.matchSortsBefore)
    for (index, match) in poolMatches.enumerated() {
      guard remainingQuantity > 0 else { continue }

      let isFinalFullPoolMatch = consumesEntirePool && index == poolMatches.index(before: poolMatches.endIndex)
      let matchQty = isFinalFullPoolMatch ? remainingQuantity : min(remainingQuantity, match.quantity)
      let previous = cumulativeMatchedQuantity
      cumulativeMatchedQuantity = matchQty == remainingQuantity ? targetQuantity : previous + matchQty
      let matchCost = pricing.share(from: previous, to: cumulativeMatchedQuantity)
      matches.append(Section104Match(
        transactionId: match.transactionId,
        sourceOrder: match.sourceOrder,
        quantity: matchQty,
        cost: matchCost,
        date: match.date,
        poolQuantity: consumesEntirePool ? targetQuantity : poolQuantity,
        poolCost: poolCostBasis))
      remainingQuantity -= matchQty
    }

    return matches.isEmpty ? .empty : Draw(
      units: target,
      cost: targetCost,
      matches: matches,
      proportionalCost: proportionalCost, remainingProportion: remainder)
  }

  /// Price the remaining provenance once at the reporting boundary. Interim
  /// entries track units only, as later distributions can change the whole basis.
  static func closingHolding(_ holding: Section104Pool) -> Section104Holding {
    var closing = Section104Holding(quantity: holding.quantity, costBasis: holding.costBasis)
    let pricing = CostAllocation(cost: holding.costBasis, quantity: holding.quantity)
    var through: Decimal = 0
    closing.pool = holding.pool.map { entry in
      let start = through
      through += entry.quantity
      return Section104Match(
        transactionId: entry.transactionId,
        sourceOrder: entry.sourceOrder,
        quantity: entry.quantity,
        cost: pricing.share(from: start, to: through),
        date: entry.date,
        poolQuantity: holding.quantity,
        poolCost: holding.costBasis)
    }
    return closing
  }

  /// Debit the priced draw once. Source quantities are only used to update provenance.
  static func applying(_ draw: Draw, to holding: Section104Pool) -> Section104Pool {
    guard draw.quantity > 0 else { return holding }
    if holding.units.isFullDisposal(draw.quantity) { return Section104Pool() }
    var updatedHolding = holding
    updatedHolding.pricingBasis = holding.pricingBasis ?? CostAllocation(
      cost: holding.costBasis,
      quantity: holding.quantity)
    updatedHolding.units = holding.units.subtracting(draw.units)
    updatedHolding.costBasis -= draw.cost
    let remainder = draw.remainingProportion
    updatedHolding.proportionalCost = remainder?.exactValue == updatedHolding.costBasis ? nil : remainder
    updatedHolding.pool = self.applyingMatches(draw.matches, to: updatedHolding.pool)
    return updatedHolding
  }

  /// Applies one or more restructure events to a Section 104 holding and its pool provenance.
  /// - Parameters:
  ///   - events: Restructure events to apply in order.
  ///   - holding: The holding to update.
  /// - Returns: The adjusted holding with quantity-rescaled pool entries.
  static func applyRestructureEvents(_ events: [AssetEvent], to holding: Section104Pool) -> Section104Pool {
    var adjustedHolding = holding

    for event in events {
      guard let ratio = UnitRatio(event) else { continue }
      adjustedHolding.units.rescale(by: ratio)
      // A pre-sale balance can repeat on the new basis even when the live balance is exact.
      // In that case the live cost and units already encode the original average price.
      if adjustedHolding.units.fraction == nil, adjustedHolding.proportionalCost == nil {
        adjustedHolding.pricingBasis = nil
      } else if let basis = adjustedHolding.pricingBasis {
        adjustedHolding.pricingBasis = CostAllocation(cost: basis.cost, quantity: ratio.forward(basis.quantity))
      }
      for i in adjustedHolding.pool.indices {
        adjustedHolding.pool[i].units.rescale(by: ratio)
      }
    }

    return adjustedHolding
  }

  private static func matchSortsBefore(_ lhs: Section104Pool.Source, _ rhs: Section104Pool.Source) -> Bool {
    if lhs.date != rhs.date {
      return lhs.date < rhs.date
    }
    if lhs.sourceOrder != rhs.sourceOrder {
      return (lhs.sourceOrder ?? .max) < (rhs.sourceOrder ?? .max)
    }
    return lhs.transactionId.uuidString < rhs.transactionId.uuidString
  }

  private static func applyingMatches(_ matches: [Section104Match],
                                      to pool: [Section104Pool.Source]) -> [Section104Pool.Source]
  {
    let matchedQuantities = matches.reduce(into: [UUID: Decimal]()) { result, match in
      result[match.transactionId, default: 0] += match.quantity
    }

    return pool.map { poolMatch in
      let matchedQuantity = matchedQuantities[poolMatch.transactionId, default: 0]
      guard matchedQuantity > 0 else { return poolMatch }

      var remaining = poolMatch
      if matchedQuantity >= poolMatch.quantity {
        remaining.units = UnitBalance()
      } else {
        remaining.units.add(-matchedQuantity)
      }
      return remaining
    }
  }
}
