import Foundation

// MARK: - Bed and Breakfast Matcher

enum BedAndBreakfastMatcher {
  struct Identification {
    var matches: [BedAndBreakfastMatch] = []
    var remaining: UnitBalance
    var cost = MatchedCost.zero
  }

  /// Retain both the gross debit from this purchase and its net contribution
  /// to the sale. Source rows explain the match but do not price the next one.
  private struct PurchaseMatch {
    let matches: [BedAndBreakfastMatch]
    let saleUnits: UnitBalance
    let debit: AcquisitionDay.Debit
    let cost: MatchedCost
    let allocatedCapitalReturns: [UUID: CapitalReturnAllocation]
  }

  /// Match purchase days in order. Only later purchases reserve their own outflows.
  static func findMatches(
    on date: Date, quantity: Decimal,
    schedule: AssetSchedule,
    usedByDay: inout [Date: AcquisitionDay.Debit],
    allocatedCapitalReturns: inout [UUID: CapitalReturnAllocation],
    distributions: DistributionPlan) throws
    -> Identification
  {
    var identification = Identification(remaining: UnitBalance(quantity))
    guard let end = UTC.calendar.date(byAdding: .day, value: 30, to: date) else { throw ArithmeticRangeError() }
    for purchase in schedule.candidates(from: date, through: end) {
      guard identification.remaining.value > 0 else { break }
      let day = purchase.day.using(usedByDay[purchase.date, default: .zero])
      let reserved = purchase.date == date ? 0 : purchase.reserved
      var available = day.remaining
      available.add(-reserved)
      guard available.value > 0 else { continue }

      let matched = try self.matchGroup(
        day, available: available, reserved: reserved,
        identification: identification, sellDate: date, sortedEvents: schedule.events,
        nextOutbound: purchase.nextOutbound,
        previouslyAllocated: allocatedCapitalReturns, distributions: distributions)
      usedByDay[purchase.date] = day.used.adding(matched.debit)
      identification.remaining = identification.remaining.subtracting(matched.saleUnits)
      identification.matches.append(contentsOf: matched.matches)
      identification.cost = identification.cost.adding(matched.cost)
      try ArithmeticRangeError.check(identification.cost.amount)
      allocatedCapitalReturns.merge(matched.allocatedCapitalReturns, uniquingKeysWith: CapitalReturnAllocation.adding)
    }
    return identification
  }

  /// Replay the same unit changes in either direction. Purchases use the sale basis
  /// for identification and their own basis for cost, reservations and pool replay.
  static func converted(_ units: UnitBalance, from start: Date, to end: Date,
                        sortedEvents: [AssetEvent]) -> UnitBalance
  {
    guard start != end else { return units }
    var result = units
    if start < end {
      for event in sortedEvents where event.date > start && event.date <= end {
        if let ratio = UnitRatio(event) { result.rescale(by: ratio) }
      }
    } else {
      for event in sortedEvents.reversed() where event.date > end && event.date <= start {
        if let ratio = UnitRatio(event) { result.rescale(by: ratio.inverse) }
      }
    }
    return result
  }

  private static func eventAdjustmentAllocation(
    for buy: Transaction,
    through endDate: Date?,
    sortedEvents: [AssetEvent],
    matchedBuyQuantity: UnitBalance,
    acquisitionCost: Decimal,
    acquisitionShare: AllocationRatio?,
    groupIIUnits: [UUID: UnitBalance],
    previouslyAllocated: [UUID: CapitalReturnAllocation] = [:]) throws -> (
    adjustment: Decimal, allocatedCapitalReturns: [UUID: CapitalReturnAllocation])
  {
    guard matchedBuyQuantity.value > 0 else { return (0, [:]) }

    let relevantEvents = sortedEvents.filter { event in
      guard event.asset == buy.asset, event.date > buy.date else { return false }
      if let endDate, event.date > endDate {
        return false
      }
      return event.distribution != nil
    }

    // Only the first distribution closes this purchase's Group II period.
    guard let distributionDate = relevantEvents.first?.date else { return (0, [:]) }
    var remainingMatchedCost = acquisitionCost
    var attributableCost = acquisitionCost
    var allocatedCapitalReturns: [UUID: CapitalReturnAllocation] = [:]
    for event in relevantEvents where event.date == distributionDate {
      let matchedQuantityOnEventDateBasis = self.converted(
        matchedBuyQuantity, from: buy.date, to: event.date,
        sortedEvents: sortedEvents)
      switch event.kind {
      case .capitalReturn(_, let value):
        // A zero voucher still closes the period but has no cost to allocate.
        guard value > 0 else { continue }
        let previous = previouslyAllocated[event.id, default: CapitalReturnAllocation()]
        let share = try previous.allocate(event, eventUnits: matchedQuantityOnEventDateBasis,
                                          eligibleUnits: groupIIUnits[event.id], acquisitionShare: acquisitionShare,
                                          attributableCost: attributableCost,
                                          remainingMatchedCost: remainingMatchedCost)
        remainingMatchedCost -= share.matchedCostReduction
        allocatedCapitalReturns[event.id] = share
      case .dividend(let amount, let value):
        // This uplift belongs to the pool. It still supports equalisation cost-floor validation for these units.
        attributableCost += try EventAllocationMath.cumulativeValue(
          totalValue: value,
          allocatedQuantity: matchedQuantityOnEventDateBasis.value,
          totalQuantity: amount)
        try ArithmeticRangeError.check(attributableCost)
      case .split, .unsplit, .restruct, .eri:
        continue
      }
    }
    return (remainingMatchedCost - acquisitionCost, allocatedCapitalReturns)
  }

  /// Price a purchase day once before attributing its economics to the original buys.
  private static func matchGroup(
    _ day: AcquisitionDay,
    available: UnitBalance,
    reserved: Decimal,
    identification: Identification,
    sellDate: Date,
    sortedEvents: [AssetEvent],
    nextOutbound: Date?,
    previouslyAllocated: [UUID: CapitalReturnAllocation],
    distributions: DistributionPlan) throws -> PurchaseMatch
  {
    let remaining = identification.remaining
    let buy = day.buys[0]
    let adjusted = self.converted(available, from: buy.date, to: sellDate, sortedEvents: sortedEvents)
    guard adjusted.value.isFinite, adjusted.value > 0 else { throw ArithmeticRangeError() }
    let reconciled = QuantityMaths.isReconciledMatch(requested: remaining.value, matched: adjusted.value)
    let saleUnits = reconciled || remaining.value <= adjusted.value ? remaining : adjusted
    let buyUnits = reconciled || adjusted.value <= remaining.value ? available : self.converted(
      remaining, from: sellDate, to: buy.date, sortedEvents: sortedEvents)
    guard buyUnits.value.isFinite, buyUnits.value > 0 else { throw ArithmeticRangeError() }
    let sellUnits = CostAllocation(cost: saleUnits.value, quantity: buyUnits.value)
    var debit = day.debit(taking: buyUnits)
    // Reserve physical depletion for the same-day match first, then earlier
    // disposals in chronological order. Only the surviving slice can earn a return.
    let key = CalculationTimeline.dayKey(asset: buy.asset, date: buy.date)
    var excluded = UnitBalance(distributions.unavailableAtClose[key, default: 0])
    if buy.date != sellDate {
      excluded.add(-reserved)
      excluded = excluded.subtracting(day.used.units)
    }
    let eligible = excluded.value > 0 ? buyUnits.subtracting(excluded) : buyUnits
    let eligibleCost = CostAllocation(cost: debit.cost, quantity: buyUnits.value).through(eligible.value)
    let grossShare = day.pricing.proportion(buyUnits)
    let allocation = try self.eventAdjustmentAllocation(
      for: buy,
      through: nextOutbound,
      sortedEvents: sortedEvents,
      matchedBuyQuantity: eligible,
      acquisitionCost: eligibleCost,
      acquisitionShare: excluded.value > 0 ? nil : grossShare,
      groupIIUnits: distributions.groupIIUnits,
      previouslyAllocated: previouslyAllocated)
    // A return has already consumed its share of this debit. Otherwise we can
    // recover an exact sum of recurring fractions from different purchase days.
    if allocation.allocatedCapitalReturns.isEmpty, buyUnits.value < day.remaining.value,
       let settled = identification.cost.settlement(for: grossShare, within: day.remainingCost)
    {
      debit = AcquisitionDay.Debit(units: buyUnits, cost: settled)
    }
    let adjustments = CostAllocation(cost: allocation.adjustment, quantity: debit.cost)
    var unitsThrough: Decimal = 0
    var costThrough: Decimal = 0
    let matches = try day.slices(for: debit).map { slice in
      let matchQuantity = saleUnits.value == buyUnits.value ? slice.quantity : sellUnits.share(
        from: unitsThrough,
        to: unitsThrough + slice.quantity)
      let adjustment = adjustments.share(from: costThrough, to: costThrough + slice.cost)
      unitsThrough += slice.quantity
      costThrough += slice.cost
      return BedAndBreakfastMatch(
        buyTransaction: slice.buy,
        quantity: matchQuantity,
        buyDateQuantity: slice.quantity,
        eventAdjustment: adjustment,
        cost: slice.cost + adjustment)
    }

    // An adjusted purchase has already settled against the return, possibly to zero.
    // Do not mix that Decimal reduction with an unresolved gross share.
    let net = debit.cost + allocation.adjustment
    let cost = MatchedCost(amount: net, proportion: allocation.adjustment == 0 ? grossShare : AllocationRatio(net))
    return PurchaseMatch(
      matches: matches, saleUnits: saleUnits, debit: debit, cost: cost,
      allocatedCapitalReturns: allocation.allocatedCapitalReturns)
  }
}
