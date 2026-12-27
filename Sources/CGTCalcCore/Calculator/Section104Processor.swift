import Foundation

// MARK: - Section 104 Processor

struct Section104Processor {
  var income = ERILedger()

  /// Builds the chronological stream of buys and asset events to replay into a Section 104 holding.
  /// - Parameters:
  ///   - buys: Candidate buys for one asset.
  ///   - events: Candidate asset events for the same asset.
  ///   - startDate: Exclusive lower bound for included actions.
  ///   - endDate: Optional inclusive upper bound for included actions.
  /// - Returns: Sorted actions with buys before events on the same date.
  static func actions(
    buys: [Transaction],
    events: [AssetEvent],
    after startDate: Date,
    through endDate: Date?) -> [Action]
  {
    let relevantBuys = buys.filter { buy in
      guard buy.date > startDate else { return false }
      if let endDate, buy.date > endDate {
        return false
      }
      return true
    }

    let relevantEvents = events.filter { event in
      guard event.date > startDate else { return false }
      if let endDate, event.date > endDate {
        return false
      }
      return true
    }

    return (
      relevantBuys.map(Action.buy) +
        relevantEvents.map(Action.event))
      .sorted(by: self.actionSortsBefore)
  }

  /// Replays buys and asset events into a holding while skipping already-matched buys and same-day sell buys.
  /// - Parameters:
  ///   - actions: Chronological actions to apply.
  ///   - holding: The starting Section 104 holding state.
  ///   - usedByDay: Purchase-day balances already used by same-day or B&B matching.
  /// - Returns: The updated holding after all actions are applied.
  mutating func processActions(
    _ actions: [Action],
    into holding: Section104Pool,
    usedByDay: [Date: UnitBalance],
    allocatedCapitalReturns: [UUID: CapitalReturnAllocation],
    groupIICost: [UUID: Decimal]) throws -> Section104Pool
  {
    var updatedHolding = holding

    for (date, dayActions) in Dictionary(grouping: actions, by: \.date).sorted(by: { $0.key < $1.key }) {
      try self.income.settle(through: date, into: &updatedHolding)
      let actionsOnDate = dayActions.sorted(by: Self.actionSortsBefore)
      let buys = actionsOnDate.compactMap { action -> Transaction? in
        guard case .buy(let buy) = action else { return nil }
        return buy
      }
      let day = AcquisitionDay(buys, used: usedByDay[date, default: UnitBalance()])
      try ArithmeticRangeError.check(day.pricing.cost, day.pricing.quantity)
      try updatedHolding.deposit(day)
      for case .event(let event) in actionsOnDate {
        let unitsBefore = updatedHolding.quantity
        updatedHolding = try self.applyAssetEvent(
          event,
          to: updatedHolding,
          matchedCapitalReturn: allocatedCapitalReturns[event.id], groupIICost: groupIICost[event.id])
        guard unitsBefore == 0 || updatedHolding.quantity > 0 else { throw ArithmeticRangeError() }
      }
      try ArithmeticRangeError.check(updatedHolding.quantity, updatedHolding.costBasis)
    }

    return updatedHolding
  }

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

  /// Applies a single asset event to a Section 104 holding.
  /// - Parameters:
  ///   - event: The event to apply.
  ///   - holding: The holding to update.
  ///   - matchedCapitalReturn: Any portion of equalisation already attributed to matched acquisitions.
  /// - Returns: The adjusted holding.
  mutating func applyAssetEvent(
    _ event: AssetEvent,
    to holding: Section104Pool,
    matchedCapitalReturn: CapitalReturnAllocation? = nil,
    groupIICost: Decimal? = nil) throws -> Section104Pool
  {
    switch event.kind {
    case .eri(let perUnit):
      try self.income.record(event, perUnit: perUnit, units: holding.units)
      return holding
    case .split, .unsplit, .restruct:
      return Self.applyRestructureEvents([event], to: holding)
    case .capitalReturn:
      var adjustedHolding = holding
      guard let groupIICost else { throw CapitalReturnAllocation.SettlementError.missingEntitlement }
      let matchedReturn = matchedCapitalReturn ?? CapitalReturnAllocation()
      let poolReduction = try matchedReturn.poolReduction(
        for: event,
        groupIICost: groupIICost,
        poolCost: holding.costBasis)
      // Only the documented monetary tolerance can reach this floor.
      if poolReduction > 0 {
        adjustedHolding.adjustCost(by: -min(poolReduction, holding.costBasis),
                                   proportion: matchedReturn.proportionalPoolAdjustment(for: event))
      }
      return adjustedHolding
    case .dividend(let amount, let value):
      guard value > 0 else { return holding }
      guard holding.quantity > 0 else {
        throw CalculationError.invalidAssetEventAmount(
          asset: event.asset, date: event.date, type: .dividend, expected: 0, actual: amount)
      }
      var adjustedHolding = holding
      adjustedHolding.adjustCost(by: value)
      return adjustedHolding
    }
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

  enum Action {
    case buy(Transaction)
    case event(AssetEvent)

    var date: Date {
      switch self {
      case .buy(let buy):
        buy.date
      case .event(let event):
        event.date
      }
    }

    var id: UUID {
      switch self {
      case .buy(let buy): buy.id
      case .event(let event): event.id
      }
    }

    var sourceOrder: Int? {
      switch self {
      case .buy(let buy): buy.sourceOrder
      case .event(let event): event.sourceOrder
      }
    }

    var priority: Int {
      switch self {
      case .buy: 0
      case .event(let event): CalculationTimeline.priority(for: event)
      }
    }
  }

  private static func actionSortsBefore(_ lhs: Action, _ rhs: Action) -> Bool {
    CalculationTimeline.entrySortsBefore(
      lhsDate: lhs.date,
      lhsPriority: lhs.priority,
      lhsSourceOrder: lhs.sourceOrder,
      lhsID: lhs.id,
      rhsDate: rhs.date,
      rhsPriority: rhs.priority,
      rhsSourceOrder: rhs.sourceOrder,
      rhsID: rhs.id)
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
