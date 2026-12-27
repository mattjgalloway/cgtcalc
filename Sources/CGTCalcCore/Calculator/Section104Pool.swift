import Foundation

/// Live pool accounting. A source records provenance and units only. Prices belong to snapshots.
struct Section104Pool {
  struct Source {
    let transactionId: UUID
    let sourceOrder: Int?
    var units: UnitBalance
    var quantity: Decimal { self.units.value }
    let date: Date
  }

  private(set) var units = UnitBalance()
  var quantity: Decimal { self.units.value }
  private(set) var costBasis: Decimal = 0
  private(set) var pool: [Source] = []
  /// Purchases arrive in schedule order. Keep depleted entries for closing reports.
  private var firstLiveSource = 0
  /// A sale preserves the pool average. Keep the pre-sale ratio until another action changes it.
  private var pricingBasis: CostAllocation?
  /// A deposit resets the pricing basis but must not turn rounded thirds into exact inputs.
  private var proportionalCost: AllocationRatio?

  /// A matched repurchase can keep the old pool open across a full physical exit.
  /// Adjust only the discrepancy. Earlier matches can leave other units in the pool.
  mutating func settleLegacyExit(correction: Decimal) {
    guard self.units.hasDecimalMultiplier, self.quantity + correction > 0,
          let largest = (self.firstLiveSource ..< self.pool.endIndex)
            .max(by: { self.pool[$0].quantity < self.pool[$1].quantity })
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
    let remaining = day.remaining
    guard remaining.value > 0 else { return }
    let deposit = day.debit(taking: remaining)
    let slices = try day.slices(for: deposit)
    let previous = self.proportionalCost ?? AllocationRatio(self.costBasis)
    self.units = self.units.adding(remaining)
    self.adjustCost(by: deposit.cost)
    if day.used.units.value > 0 {
      self.proportionalCost = day.pricing.proportion(remaining).flatMap { previous?.adding($0) }
    }

    // Each validated day is replayed once. Attribution cannot redefine the deposit.
    for slice in slices {
      self.pool.append(Source(
        transactionId: slice.buy.id,
        sourceOrder: slice.buy.sourceOrder,
        units: slices.count == 1 ? remaining : UnitBalance(slice.quantity),
        date: slice.buy.date))
    }
  }

  /// Rescale live units while preserving each original cost proportion.
  mutating func rescale(by ratio: UnitRatio) {
    self.units.rescale(by: ratio)
    // A pre-sale balance can repeat on the new basis even when the live balance is exact.
    // In that case the live cost and units already encode the original average price.
    if self.units.fraction == nil, self.proportionalCost == nil {
      self.pricingBasis = nil
    } else if let basis = self.pricingBasis {
      self.pricingBasis = CostAllocation(cost: basis.cost, quantity: ratio.forward(basis.quantity))
    }
    for index in self.firstLiveSource ..< self.pool.endIndex {
      self.pool[index].units.rescale(by: ratio)
    }
  }
}

extension Section104Pool {
  /// Snapshot of one debit. Source rows explain its price and never define the balance.
  struct Draw {
    let quantity: Decimal
    let cost: MatchedCost
    let matches: [Section104Match]

    static var empty: Draw { Draw(quantity: 0, cost: .zero, matches: []) }
  }

  /// Price and debit together so a draw cannot be applied twice or to a different pool.
  mutating func draw(_ requested: UnitBalance, after purchases: MatchedCost = .zero) -> Draw {
    let quantityNeeded = requested.value
    let poolQuantity = self.quantity
    guard quantityNeeded > 0, poolQuantity > 0 else { return .empty }

    let poolCostBasis = self.costBasis
    let consumesEntirePool = self.units.isFullDisposal(quantityNeeded)
    let target = consumesEntirePool || quantityNeeded <= poolQuantity ? requested : self.units
    let targetQuantity = target.value
    // Re-dividing the remainder after every sale compounds rounding error. Price
    // successive draws on the same original ratio until a basis-changing action.
    let basis = self.pricingBasis ?? CostAllocation(cost: poolCostBasis, quantity: poolQuantity)
    let original = self.proportionalCost ?? AllocationRatio(poolCostBasis)
    let proportionalCost = consumesEntirePool ? original : original
      .flatMap { target.share(of: $0, outOf: self.units) }
    let remainder = proportionalCost.flatMap { original?.adding($0.negated) }
    let hasFraction = self.proportionalCost != nil || self.units.fraction != nil || target.fraction != nil
    let debit: Decimal = if consumesEntirePool {
      poolCostBasis
    } else if hasFraction, let exact = proportionalCost?.exactValue, exact >= 0, exact <= poolCostBasis {
      exact
    } else if hasFraction, let balance = remainder?.exactValue, balance >= 0, balance <= poolCostBasis {
      // Settle division residue on this recurring draw when the remaining cost is exact.
      poolCostBasis - balance
    } else if let settled = purchases.settlement(for: proportionalCost, within: poolCostBasis),
              remainder?.exactValue == nil
    {
      settled
    } else {
      basis.draw(targetQuantity, remainingQuantity: poolQuantity, remainingCost: poolCostBasis)
    }
    let available = CostAllocation(cost: poolCostBasis, quantity: poolQuantity)
    let targetCost = consumesEntirePool ? debit : available.preservingRemainder(of: debit, taking: targetQuantity)
    let matches = self.takeSources(
      pricing: CostAllocation(cost: targetCost, quantity: targetQuantity),
      full: consumesEntirePool)
    guard !matches.isEmpty else { return .empty }
    if consumesEntirePool || targetQuantity == poolQuantity {
      self = Self()
    } else {
      self.pricingBasis = basis
      self.units = self.units.subtracting(target)
      self.costBasis -= targetCost
      self.proportionalCost = remainder?.exactValue == self.costBasis ? nil : remainder
    }
    return Draw(
      quantity: targetQuantity,
      cost: MatchedCost(amount: targetCost, proportion: proportionalCost),
      matches: matches)
  }

  /// Visit only the sources touched by this draw. Snapshot their pre-draw pool price
  /// before advancing past exhausted rows, leaving a partial source at the cursor.
  private mutating func takeSources(pricing: CostAllocation, full: Bool) -> [Section104Match] {
    var remaining = pricing.quantity
    var through: Decimal = 0
    var matches: [Section104Match] = []
    let finalSource = full ? self.pool.lastIndex { $0.quantity > 0 } : nil
    while remaining > 0, self.firstLiveSource < self.pool.endIndex {
      let index = self.firstLiveSource
      let source = self.pool[index]
      guard source.quantity > 0 else {
        self.firstLiveSource += 1
        continue
      }
      let quantity = index == finalSource ? remaining : min(remaining, source.quantity)
      let start = through
      through = quantity == remaining ? pricing.quantity : start + quantity
      matches.append(Section104Match(
        transactionId: source.transactionId,
        sourceOrder: source.sourceOrder,
        quantity: quantity,
        cost: pricing.share(from: start, to: through),
        date: source.date,
        poolQuantity: full ? pricing.quantity : self.quantity,
        poolCost: self.costBasis))
      if quantity >= source.quantity {
        self.pool[index].units = UnitBalance()
        self.firstLiveSource += 1
      } else {
        self.pool[index].units.add(-quantity)
      }
      remaining -= quantity
    }
    return matches
  }

  /// Price the remaining provenance once at the reporting boundary. Interim
  /// entries track units only, as later distributions can change the whole basis.
  func closingHolding() -> Section104Holding {
    var closing = Section104Holding(quantity: self.quantity, costBasis: self.costBasis)
    let pricing = CostAllocation(cost: self.costBasis, quantity: self.quantity)
    var through: Decimal = 0
    closing.pool = self.pool.map { entry in
      let start = through
      through += entry.quantity
      return Section104Match(
        transactionId: entry.transactionId,
        sourceOrder: entry.sourceOrder,
        quantity: entry.quantity,
        cost: pricing.share(from: start, to: through),
        date: entry.date,
        poolQuantity: self.quantity,
        poolCost: self.costBasis)
    }
    return closing
  }
}
