import Foundation

// MARK: - Bed and Breakfast Matcher

enum BedAndBreakfastMatcher {
  struct CapitalReturnAllocation {
    var quantity: Decimal = 0
    var attributedValue: Decimal = 0
    var attributableCost: Decimal = 0
    var matchedCostReduction: Decimal = 0

    static func adding(_ lhs: Self, _ rhs: Self) -> Self {
      Self(
        quantity: lhs.quantity + rhs.quantity,
        attributedValue: lhs.attributedValue + rhs.attributedValue,
        attributableCost: lhs.attributableCost + rhs.attributableCost,
        matchedCostReduction: lhs.matchedCostReduction + rhs.matchedCostReduction)
    }
  }

  /// Returns same-day and 30-day rebuy matches for a sell, plus the total sell-date quantity matched.
  /// - Parameters:
  ///   - sell: The disposal being matched.
  ///   - buys: Candidate buys for the same asset.
  ///   - usedBuyQuantities: Buy-date quantities already consumed by earlier matches.
  ///   - sortedEvents: Asset events for the same asset in chronological order.
  ///   - allOutbounds: All outbound transactions for the asset (taxable sells and spouse transfers out).
  /// - Returns: The matched rebuys and total quantity matched on the sell-date basis.
  static func findMatches(
    for sell: Transaction,
    from buys: [Transaction],
    usedBuyQuantities: [UUID: Decimal],
    sortedEvents: [AssetEvent],
    allOutbounds: [Transaction]) throws -> ([BedAndBreakfastMatch], Decimal)
  {
    var allocatedCapitalReturns: [UUID: CapitalReturnAllocation] = [:]
    return try self.findMatches(
      for: sell,
      from: buys,
      usedBuyQuantities: usedBuyQuantities,
      sortedEvents: sortedEvents,
      allOutbounds: allOutbounds,
      allocatedCapitalReturns: &allocatedCapitalReturns)
  }

  static func findMatches(
    for sell: Transaction,
    from buys: [Transaction],
    usedBuyQuantities: [UUID: Decimal],
    sortedEvents: [AssetEvent],
    allOutbounds: [Transaction],
    allocatedCapitalReturns: inout [UUID: CapitalReturnAllocation],
    unavailableAtClose: [CalculationTimeline.DayKey: Decimal] = [:]) throws -> ([BedAndBreakfastMatch], Decimal)
  {
    var bnbMatches: [BedAndBreakfastMatch] = []
    var totalQuantityMatched: Decimal = 0
    var remainingToMatch = sell.quantity

    let asset = sell.asset
    let sellDate = sell.date

    let availableBuys = buys.filter { buy in
      buy.asset == asset &&
        buy.id != sell.id
    }

    let sameDayBuys = availableBuys.filter { buy in
      UTC.calendar.isDate(buy.date, inSameDayAs: sellDate)
    }.sorted { $0.date < $1.date }

    for buyGroup in self.groupedBuysByDay(sameDayBuys) {
      guard remainingToMatch > 0 else { break }
      let groupResult = try self.matchGroup(
        buyGroup,
        remainingToMatch: remainingToMatch,
        usedBuyQuantities: usedBuyQuantities,
        sellDate: sellDate,
        sortedEvents: sortedEvents,
        allOutbounds: allOutbounds,
        previouslyAllocated: allocatedCapitalReturns,
        unavailableAtClose: unavailableAtClose)
      guard groupResult.quantityMatched > 0 else { continue }
      bnbMatches.append(contentsOf: groupResult.matches)
      allocatedCapitalReturns.merge(
        groupResult.allocatedCapitalReturns,
        uniquingKeysWith: CapitalReturnAllocation.adding)
      totalQuantityMatched += groupResult.quantityMatched
      remainingToMatch -= groupResult.quantityMatched
    }

    let thirtyDaysAfter = UTC.calendar.date(byAdding: .day, value: 30, to: sellDate)!
    let windowBuys = availableBuys.filter { buy in
      buy.date > sellDate &&
        buy.date <= thirtyDaysAfter &&
        !UTC.calendar.isDate(buy.date, inSameDayAs: sellDate)
    }.sorted { $0.date < $1.date }

    let outboundsByDay = Dictionary(grouping: allOutbounds, by: { CalculationTimeline.day(for: $0.date) })

    for buyGroup in self.groupedBuysByDay(windowBuys) {
      guard remainingToMatch > 0 else { break }
      let buyDay = CalculationTimeline.day(for: buyGroup[0].date)
      let sameDaySellQuantity = outboundsByDay[buyDay, default: []]
        .reduce(Decimal(0)) { total, sameDaySell in
          total + sameDaySell.quantity
        }
      let groupResult = try self.matchGroup(
        buyGroup,
        remainingToMatch: remainingToMatch,
        usedBuyQuantities: usedBuyQuantities,
        reserved: sameDaySellQuantity,
        sellDate: sellDate,
        sortedEvents: sortedEvents,
        allOutbounds: allOutbounds,
        previouslyAllocated: allocatedCapitalReturns,
        unavailableAtClose: unavailableAtClose)
      guard groupResult.quantityMatched > 0 else { continue }
      bnbMatches.append(contentsOf: groupResult.matches)
      allocatedCapitalReturns.merge(
        groupResult.allocatedCapitalReturns,
        uniquingKeysWith: CapitalReturnAllocation.adding)
      totalQuantityMatched += groupResult.quantityMatched
      remainingToMatch -= groupResult.quantityMatched
    }

    return (bnbMatches, totalQuantityMatched)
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

  /// Calculates the equalisation adjustment to a matched rebuy's acquisition cost.
  /// - Parameters:
  ///   - buy: The rebuy transaction.
  ///   - endDate: Optional last date to include when scanning later events.
  ///   - sortedEvents: Asset events for the same asset in chronological order.
  ///   - matchedBuyQuantity: Quantity matched on the rebuy's own date basis.
  /// - Returns: The net cost-basis adjustment to add to the matched rebuy cost.
  static func eventAdjustment(
    for buy: Transaction,
    through endDate: Date?,
    sortedEvents: [AssetEvent],
    matchedBuyQuantity: Decimal) throws -> Decimal
  {
    try self.eventAdjustmentAllocation(
      for: buy,
      through: endDate,
      sortedEvents: sortedEvents,
      matchedBuyQuantity: matchedBuyQuantity,
      acquisitionCost: buy.totalCost * matchedBuyQuantity / buy.quantity).adjustment
  }

  private static func eventAdjustmentAllocation(
    for buy: Transaction,
    through endDate: Date?,
    sortedEvents: [AssetEvent],
    matchedBuyQuantity: Decimal,
    acquisitionCost: Decimal,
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
      case .capitalReturn(let amount, let value):
        let previous = previouslyAllocated[event.id, default: CapitalReturnAllocation()]
        let remainingEventValue = max(0, value - previous.attributedValue)
        let proportionalValue = EventAllocationMath.proportionalValue(
          eventValue: value,
          destinationQuantity: matchedQuantityOnEventDateBasis,
          eligibleQuantity: amount)
        let cumulativeQuantity = previous.quantity + matchedQuantityOnEventDateBasis
        let allocatedValue = cumulativeQuantity >= amount ? remainingEventValue : min(
          proportionalValue,
          remainingEventValue)
        try CapitalReturnValidator.validate(
          asset: event.asset,
          date: event.date,
          value: allocatedValue,
          availableCost: attributableCost)
        let matchedCostReduction = min(allocatedValue, remainingMatchedCost)
        remainingMatchedCost -= matchedCostReduction
        allocatedCapitalReturns[event.id] = CapitalReturnAllocation(
          quantity: matchedQuantityOnEventDateBasis,
          attributedValue: allocatedValue,
          attributableCost: attributableCost,
          matchedCostReduction: matchedCostReduction)
      case .dividend(let amount, let value):
        // This uplift belongs to the pool. It still supports equalisation cost-floor validation for these units.
        attributableCost += EventAllocationMath.cumulativeValue(
          totalValue: value,
          allocatedQuantity: matchedQuantityOnEventDateBasis,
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
    sortedEvents: [AssetEvent]) -> Decimal
  {
    guard buyDateQuantity > 0 else { return 0 }
    var adjustedQuantity = buyDateQuantity

    for event in self.restructureEvents(in: sortedEvents, after: startDate, through: date) {
      if let ratio = UnitRatio(event) {
        adjustedQuantity = ratio.forward(adjustedQuantity)
      }
    }

    return adjustedQuantity
  }

  private static func groupedBuysByDay(_ buys: [Transaction]) -> [[Transaction]] {
    Dictionary(grouping: buys, by: { CalculationTimeline.day(for: $0.date) })
      .sorted(by: { $0.key < $1.key })
      .map { _, buysOnDay in buysOnDay.sorted(by: CalculationTimeline.transactionSortsBefore) }
  }

  private static func matchGroup(
    _ buys: [Transaction],
    remainingToMatch: Decimal,
    usedBuyQuantities: [UUID: Decimal],
    reserved: Decimal = 0,
    sellDate: Date,
    sortedEvents: [AssetEvent],
    allOutbounds: [Transaction],
    previouslyAllocated: [UUID: CapitalReturnAllocation],
    unavailableAtClose: [CalculationTimeline.DayKey: Decimal]) throws -> (
    matches: [BedAndBreakfastMatch],
    quantityMatched: Decimal,
    allocatedCapitalReturns: [UUID: CapitalReturnAllocation])
  {
    let day = AcquisitionDay(buys, usedQuantities: usedBuyQuantities)
    let available = day.remaining - reserved
    guard let buy = buys.first, available > 0 else { return ([], 0, [:]) }
    let adjusted = self.adjustedQuantity(
      for: buy, buyDateQuantity: available, relativeTo: sellDate, sortedEvents: sortedEvents)
    guard adjusted.isFinite, adjusted > 0 else { throw ArithmeticRangeError() }
    let reconciled = QuantityMaths.isReconciledMatch(requested: remainingToMatch, matched: adjusted)
    let actualMatchQty = reconciled ? remainingToMatch : min(remainingToMatch, adjusted)
    let buyUnits = reconciled || adjusted <= remainingToMatch ? available : self.quantityOnDateBasis(
      buyDateQuantity: actualMatchQty, from: sellDate, at: buy.date, sortedEvents: sortedEvents)
    guard buyUnits.isFinite, buyUnits > 0 else { throw ArithmeticRangeError() }
    let sellUnits = CostAllocation(cost: actualMatchQty, quantity: buyUnits)
    // Equalisation belongs to the same acquisition day as the matched cost.
    // Validate once before attributing the reduction to individual source rows.
    let acquisitionCost = day.pricing.share(from: day.used, to: day.used + buyUnits)
    let nextOutbound = allOutbounds.filter { $0.asset == buy.asset && $0.date > buy.date }.map(\.date).min()
    // Reserve physical depletion for the same-day match first, then earlier
    // disposals in chronological order. Only the surviving slice can earn a return.
    let key = CalculationTimeline.dayKey(asset: buy.asset, date: buy.date)
    let offset = buy.date == sellDate ? 0 : reserved + day.used
    let excluded = max(0, unavailableAtClose[key, default: 0] - offset)
    let eligible = max(0, buyUnits - excluded)
    let eligibleCost = CostAllocation(cost: acquisitionCost, quantity: buyUnits).through(eligible)
    let allocation = try self.eventAdjustmentAllocation(
      for: buy,
      through: nextOutbound,
      sortedEvents: sortedEvents,
      matchedBuyQuantity: eligible,
      acquisitionCost: eligibleCost,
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

    return (matches, actualMatchQty, allocation.allocatedCapitalReturns)
  }
}
