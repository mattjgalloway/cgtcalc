import Foundation

// MARK: - Bed and Breakfast Matcher

enum BedAndBreakfastMatcher {
  struct Identification {
    var matches: [BedAndBreakfastMatch] = []
    var saleUnits: Decimal = 0
    var proportionalCost = AllocationRatio(0)
  }

  /// Match purchase days in order. Only later purchases reserve their own outflows.
  static func findMatches(
    on date: Date, quantity: Decimal,
    schedule: AssetSchedule,
    usedBuyQuantities: [UUID: Decimal],
    allocatedCapitalReturns: inout [UUID: CapitalReturnAllocation],
    distributions: DistributionPlan) throws
    -> Identification
  {
    var identification = Identification()
    var remaining = quantity
    guard let end = UTC.calendar.date(byAdding: .day, value: 30, to: date) else { throw ArithmeticRangeError() }
    for purchase in schedule.candidates(from: date, through: end) {
      guard remaining > 0 else { break }
      let result = try self.matchGroup(
        purchase.rows, remainingToMatch: remaining, usedBuyQuantities: usedBuyQuantities,
        reserved: purchase.date == date ? 0 : purchase.reserved,
        sellDate: date, sortedEvents: schedule.events, nextOutbound: purchase.nextOutbound,
        previouslyAllocated: allocatedCapitalReturns, distributions: distributions)
      identification.matches.append(contentsOf: result.matches)
      identification.proportionalCost = result.proportionalCost.flatMap { identification.proportionalCost?.adding($0) }
      allocatedCapitalReturns.merge(result.allocatedCapitalReturns, uniquingKeysWith: CapitalReturnAllocation.adding)
      identification.saleUnits += result.quantityMatched
      remaining -= result.quantityMatched
    }
    return identification
  }

  /// Converts a rebuy quantity back to the sell-date share basis after any splits or reverse splits.
  /// - Parameters:
  ///   - buy: The rebuy transaction being matched.
  ///   - buyDateQuantity: Remaining quantity on the rebuy's own date basis.
  ///   - sellDate: The earlier disposal date.
  ///   - sortedEvents: Asset events for the same asset in chronological order.
  /// - Returns: The rebuy quantity expressed on the sell-date basis.
  static func adjustedQuantity(
    for buy: Transaction,
    buyDateQuantity: Decimal? = nil,
    relativeTo sellDate: Date,
    sortedEvents: [AssetEvent]) -> Decimal
  {
    var adjustedQuantity = buyDateQuantity ?? buy.quantity

    for event in self.restructureEvents(in: sortedEvents, after: sellDate, through: buy.date) {
      if let ratio = UnitRatio(event) {
        adjustedQuantity = ratio.backward(adjustedQuantity)
      }
    }

    return adjustedQuantity
  }

  private static func eventAdjustmentAllocation(
    for buy: Transaction,
    through endDate: Date?,
    sortedEvents: [AssetEvent],
    matchedBuyQuantity: Decimal,
    acquisitionCost: Decimal,
    acquisitionShare: AllocationRatio?,
    groupIIUnits: [UUID: UnitBalance],
    previouslyAllocated: [UUID: CapitalReturnAllocation] = [:]) throws -> (
    adjustment: Decimal, allocatedCapitalReturns: [UUID: CapitalReturnAllocation])
  {
    guard matchedBuyQuantity > 0 else { return (0, [:]) }

    let relevantEvents = sortedEvents.filter { event in
      guard event.asset == buy.asset, event.date > buy.date else { return false }
      if let endDate, event.date > endDate {
        return false
      }
      return switch event.kind {
      case .capitalReturn, .dividend:
        true
      case .split, .unsplit, .restruct:
        false
      }
    }

    // Only the first distribution closes this purchase's Group II period.
    guard let distributionDate = relevantEvents.first?.date else { return (0, [:]) }
    var remainingMatchedCost = acquisitionCost
    var attributableCost = acquisitionCost
    var allocatedCapitalReturns: [UUID: CapitalReturnAllocation] = [:]
    for event in relevantEvents where event.date == distributionDate {
      let matchedQuantityOnEventDateBasis = self.quantityOnDateBasis(
        buyDateQuantity: matchedBuyQuantity,
        from: buy.date,
        at: event.date,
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
        attributableCost += EventAllocationMath.cumulativeValue(
          totalValue: value,
          allocatedQuantity: matchedQuantityOnEventDateBasis.value,
          totalQuantity: amount)
      case .split, .unsplit, .restruct:
        continue
      }
    }
    return (remainingMatchedCost - acquisitionCost, allocatedCapitalReturns)
  }

  /// Filters restructure events between two dates for quantity-basis adjustment.
  /// - Parameters:
  ///   - events: Asset events to scan.
  ///   - startDate: Exclusive lower bound for event dates.
  ///   - endDate: Optional inclusive upper bound for event dates.
  /// - Returns: Relevant restructure events in their existing order.
  static func restructureEvents(
    in events: [AssetEvent],
    after startDate: Date,
    through endDate: Date?) -> [AssetEvent]
  {
    events.filter { event in
      guard event.date > startDate else { return false }
      if let endDate, event.date > endDate {
        return false
      }
      return switch event.kind {
      case .split, .unsplit, .restruct:
        true
      case .capitalReturn, .dividend:
        false
      }
    }
  }

  /// Converts a quantity on the rebuy-date basis onto the basis at a later date by replaying intervening
  /// SPLIT/UNSPLIT/RESTRUCT events.
  private static func quantityOnDateBasis(
    buyDateQuantity: Decimal,
    from startDate: Date,
    at date: Date,
    sortedEvents: [AssetEvent]) -> UnitBalance
  {
    guard buyDateQuantity > 0 else { return UnitBalance() }
    var adjustedQuantity = UnitBalance(buyDateQuantity)

    for event in self.restructureEvents(in: sortedEvents, after: startDate, through: date) {
      if let ratio = UnitRatio(event) {
        adjustedQuantity.rescale(by: ratio)
      }
    }

    return adjustedQuantity
  }

  private static func matchGroup(
    _ buys: [Transaction],
    remainingToMatch: Decimal,
    usedBuyQuantities: [UUID: Decimal],
    reserved: Decimal = 0,
    sellDate: Date,
    sortedEvents: [AssetEvent],
    nextOutbound: Date?,
    previouslyAllocated: [UUID: CapitalReturnAllocation],
    distributions: DistributionPlan) throws -> (
    matches: [BedAndBreakfastMatch],
    quantityMatched: Decimal,
    proportionalCost: AllocationRatio?,
    allocatedCapitalReturns: [UUID: CapitalReturnAllocation])
  {
    let day = AcquisitionDay(buys, usedQuantities: usedBuyQuantities)
    let available = day.remaining - reserved
    guard let buy = buys.first, available > 0 else { return ([], 0, AllocationRatio(0), [:]) }
    let adjusted = self.adjustedQuantity(
      for: buy, buyDateQuantity: available, relativeTo: sellDate, sortedEvents: sortedEvents)
    guard adjusted.isFinite, adjusted > 0 else { throw ArithmeticRangeError() }
    let reconciled = QuantityMaths.isReconciledMatch(requested: remainingToMatch, matched: adjusted)
    let actualMatchQty = reconciled ? remainingToMatch : min(remainingToMatch, adjusted)
    let buyUnits = reconciled || adjusted <= remainingToMatch ? available : self.quantityOnDateBasis(
      buyDateQuantity: actualMatchQty, from: sellDate, at: buy.date, sortedEvents: sortedEvents).value
    guard buyUnits.isFinite, buyUnits > 0 else { throw ArithmeticRangeError() }
    let sellUnits = CostAllocation(cost: actualMatchQty, quantity: buyUnits)
    // Equalisation belongs to the same acquisition day as the matched cost.
    // Validate once before attributing the reduction to individual source rows.
    let acquisitionCost = day.pricing.share(from: day.used, to: day.used + buyUnits)
    // Reserve physical depletion for the same-day match first, then earlier
    // disposals in chronological order. Only the surviving slice can earn a return.
    let key = CalculationTimeline.dayKey(asset: buy.asset, date: buy.date)
    let offset = buy.date == sellDate ? 0 : reserved + day.used
    let excluded = max(0, distributions.unavailableAtClose[key, default: 0] - offset)
    let eligible = max(0, buyUnits - excluded)
    let eligibleCost = CostAllocation(cost: acquisitionCost, quantity: buyUnits).through(eligible)
    let grossShare = day.pricing.proportion(buyUnits)
    let allocation = try self.eventAdjustmentAllocation(
      for: buy,
      through: nextOutbound,
      sortedEvents: sortedEvents,
      matchedBuyQuantity: eligible,
      acquisitionCost: eligibleCost,
      acquisitionShare: eligible == buyUnits ? grossShare : nil,
      groupIIUnits: distributions.groupIIUnits,
      previouslyAllocated: previouslyAllocated)
    let adjustments = CostAllocation(cost: allocation.adjustment, quantity: acquisitionCost)
    var unitsThrough: Decimal = 0
    var costThrough: Decimal = 0
    let matches = try day.slices(taking: buyUnits).map { slice in
      let matchQuantity = actualMatchQty == buyUnits ? slice.quantity : sellUnits.share(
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
    return (matches, actualMatchQty, proportionalCost, allocation.allocatedCapitalReturns)
  }
}
