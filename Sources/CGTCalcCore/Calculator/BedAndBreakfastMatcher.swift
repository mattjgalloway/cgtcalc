import Foundation

// MARK: - Bed and Breakfast Matcher

enum BedAndBreakfastMatcher {
  struct Identification {
    var matches: [BedAndBreakfastMatch] = []
    var remaining: UnitBalance
    var proportionalCost = AllocationRatio(0)
  }

  /// Match purchase days in order. Only later purchases reserve their own outflows.
  static func findMatches(
    on date: Date, quantity: Decimal,
    schedule: AssetSchedule,
    usedByDay: inout [Date: UnitBalance],
    allocatedCapitalReturns: inout [UUID: CapitalReturnAllocation],
    distributions: DistributionPlan) throws
    -> Identification
  {
    var identification = Identification(remaining: UnitBalance(quantity))
    guard let end = UTC.calendar.date(byAdding: .day, value: 30, to: date) else { throw ArithmeticRangeError() }
    for purchase in schedule.candidates(from: date, through: end) {
      guard identification.remaining.value > 0 else { break }
      let day = purchase.day.using(usedByDay[purchase.date, default: UnitBalance()])
      let reserved = purchase.date == date ? 0 : purchase.reserved
      var available = day.remaining
      available.add(-reserved)
      guard available.value > 0 else { continue }

      let matched = try self.matchGroup(
        day, available: available, reserved: reserved,
        remaining: identification.remaining, sellDate: date, sortedEvents: schedule.events,
        nextOutbound: purchase.nextOutbound,
        previouslyAllocated: allocatedCapitalReturns, distributions: distributions)
      usedByDay[purchase.date] = day.used.adding(matched.buyUnits)
      identification.remaining = identification.remaining.subtracting(matched.saleUnits)
      identification.matches.append(contentsOf: matched.matches)
      identification.proportionalCost = matched.proportionalCost.flatMap { identification.proportionalCost?.adding($0) }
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
      case .capitalReturn:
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
    remaining: UnitBalance,
    sellDate: Date,
    sortedEvents: [AssetEvent],
    nextOutbound: Date?,
    previouslyAllocated: [UUID: CapitalReturnAllocation],
    distributions: DistributionPlan) throws -> (
    matches: [BedAndBreakfastMatch],
    saleUnits: UnitBalance,
    buyUnits: UnitBalance,
    proportionalCost: AllocationRatio?,
    allocatedCapitalReturns: [UUID: CapitalReturnAllocation])
  {
    let buy = day.buys[0]
    let adjusted = self.converted(available, from: buy.date, to: sellDate, sortedEvents: sortedEvents)
    guard adjusted.value.isFinite, adjusted.value > 0 else { throw ArithmeticRangeError() }
    let reconciled = QuantityMaths.isReconciledMatch(requested: remaining.value, matched: adjusted.value)
    let saleUnits = reconciled || remaining.value <= adjusted.value ? remaining : adjusted
    let buyUnits = reconciled || adjusted.value <= remaining.value ? available : self.converted(
      remaining, from: sellDate, to: buy.date, sortedEvents: sortedEvents)
    guard buyUnits.value.isFinite, buyUnits.value > 0 else { throw ArithmeticRangeError() }
    let sellUnits = CostAllocation(cost: saleUnits.value, quantity: buyUnits.value)
    let acquisitionCost = day.cost(taking: buyUnits)
    // Reserve physical depletion for the same-day match first, then earlier
    // disposals in chronological order. Only the surviving slice can earn a return.
    let key = CalculationTimeline.dayKey(asset: buy.asset, date: buy.date)
    var excluded = UnitBalance(distributions.unavailableAtClose[key, default: 0])
    if buy.date != sellDate {
      excluded.add(-reserved)
      excluded = excluded.subtracting(day.used)
    }
    let eligible = excluded.value > 0 ? buyUnits.subtracting(excluded) : buyUnits
    let eligibleCost = CostAllocation(cost: acquisitionCost, quantity: buyUnits.value).through(eligible.value)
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
    let adjustments = CostAllocation(cost: allocation.adjustment, quantity: acquisitionCost)
    var unitsThrough: Decimal = 0
    var costThrough: Decimal = 0
    let matches = try day.slices(taking: buyUnits).map { slice in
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
    let proportionalCost = allocation.adjustment == 0
      ? grossShare
      : AllocationRatio(acquisitionCost + allocation.adjustment)
    return (matches, saleUnits, buyUnits, proportionalCost, allocation.allocatedCapitalReturns)
  }
}
