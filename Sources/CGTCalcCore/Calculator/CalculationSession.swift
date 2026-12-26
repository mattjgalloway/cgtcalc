import Foundation

struct CalculationSession {
  struct Output {
    let disposals: [Disposal]
    let holdings: [String: Section104Holding]
    let eriAdjustments: [UUID: ERIAdjustment]
    let spouseTransfersOut: [SpouseTransferOut]
  }

  struct AssetLedger {
    var holding = Section104Pool()
    var processor = Section104Processor()
    var usedBuyQuantities: [UUID: Decimal] = [:]
    var allocatedCapitalReturns: [UUID: CapitalReturnAllocation] = [:]
    var nextAction = 0
  }

  private let schedules: [String: AssetSchedule]
  private let distributions: DistributionPlan
  private struct OutboundDay {
    let first: Transaction
    let rows: [Transaction]
    var quantity: Decimal { self.rows.reduce(0) { $0 + $1.quantity }}
  }

  private let groups: [OutboundDay]
  private struct Execution {
    var ledgers: [String: AssetLedger] = [:]
    var disposals: [Disposal] = []
    var spouseTransfersOut: [SpouseTransferOut] = []
  }

  enum ConsistencyError: Error { case missingAllocation }

  init(transactions: [Transaction], calculationEvents: [AssetEvent]) throws {
    self.distributions = try AssetEventValidator.plan(transactions: transactions, assetEvents: calculationEvents)
    let sortedTransactions = transactions.sorted(by: CalculationTimeline.transactionSortsBefore)
    let buys = sortedTransactions.filter(\.type.isAcquisition)
    let sells = SameDayDisposalMerger.merge(sortedTransactions.filter(\.type.isTaxableDisposal))
    let spouseOuts = sortedTransactions.filter(\.type.isSpouseTransferOut)
    let outbounds = (sells + spouseOuts).sorted(by: CalculationTimeline.transactionSortsBefore)

    let buyRows = Dictionary(grouping: buys, by: \.asset)
    let outboundRows = Dictionary(grouping: outbounds, by: \.asset)
    let events = Dictionary(grouping: self.distributions.events, by: \.asset)
    let assets = Set(buyRows.keys).union(outboundRows.keys).union(events.keys)
    self.schedules = Dictionary(uniqueKeysWithValues: assets.map { asset in
      (
        asset,
        AssetSchedule(
          buys: buyRows[asset, default: []],
          outbounds: outboundRows[asset, default: []],
          events: events[asset, default: []]))
    })
    // Dictionary grouping retains each group's already canonical transaction order.
    self.groups = Dictionary(grouping: outbounds) {
      CalculationTimeline.dayKey(asset: $0.asset, date: $0.date)
    }.values.compactMap { rows in
      rows.first.map { OutboundDay(first: $0, rows: rows) }
    }.sorted { CalculationTimeline.transactionSortsBefore($0.first, $1.first) }
  }

  /// Advance the same cursor for disposal-day replay and final settlement.
  private func replay(_ schedule: AssetSchedule, through date: Date?, beforePurchases: Bool = false,
                      ledger: inout AssetLedger) throws
  {
    let start = ledger.nextAction
    while ledger.nextAction < schedule.actions.count {
      let action = schedule.actions[ledger.nextAction]
      if let date, action.date > date { break }
      // A period ending on this outbound day must see the balance after its draw.
      // Leave it on the cursor for the next replay, including the final settlement.
      if action.date == date, case .event(let event) = action, case .eri = event.kind { break }
      if beforePurchases, action.date == date, case .buy = action { break }
      ledger.nextAction += 1
    }
    guard start != ledger.nextAction else { return }
    ledger.holding = try ledger.processor.processActions(
      Array(schedule.actions[start ..< ledger.nextAction]), into: ledger.holding,
      usedBuyQuantities: ledger.usedBuyQuantities, allocatedCapitalReturns: ledger.allocatedCapitalReturns,
      groupIICost: self.distributions.groupIICost)
  }

  /// The input is reusable. All mutations belong to a single attempt.
  func run() throws -> Output {
    var state = Execution()
    for outboundGroup in self.groups {
      try self.process(outboundGroup, state: &state)
    }

    var finalHoldings: [String: Section104Holding] = [:]
    var adjustments: [UUID: ERIAdjustment] = [:]
    // Closing errors follow asset order, then event date within the asset.
    for (asset, schedule) in self.schedules.sorted(by: { $0.key < $1.key }) {
      var ledger = state.ledgers[asset, default: AssetLedger()]
      try self.replay(schedule, through: nil, ledger: &ledger)
      try ledger.processor.income.settle(through: nil, into: &ledger.holding)
      adjustments.merge(ledger.processor.income.adjustments, uniquingKeysWith: { first, _ in first })
      finalHoldings[asset] = Section104Processor.closingHolding(ledger.holding)
    }

    return Output(
      disposals: state.disposals,
      holdings: finalHoldings,
      eriAdjustments: adjustments,
      spouseTransfersOut: state.spouseTransfersOut.sorted {
        CalculationTimeline.transactionSortsBefore($0.transaction, $1.transaction)
      })
  }

  private func process(_ outboundGroup: OutboundDay, state: inout Execution) throws {
    let asset = outboundGroup.first.asset
    guard let schedule = self.schedules[asset] else { throw ConsistencyError.missingAllocation }
    let result = try self.processOutboundGroup(
      outboundGroup,
      schedule: schedule,
      ledger: state.ledgers[asset, default: AssetLedger()])
    for outbound in outboundGroup.rows {
      guard let allocation = result.allocationByOutbound[outbound.id] else {
        throw ConsistencyError.missingAllocation
      }
      let totalCost = allocation.totalCost
      if outbound.type.isTaxableDisposal {
        let rawGain = outbound.proceeds - totalCost - outbound.expenses
        try ArithmeticRangeError.check(rawGain, totalCost + outbound.expenses)
        var disposal = Disposal(
          sellTransaction: outbound,
          taxYear: TaxYear.from(date: outbound.date),
          gain: TaxMethods.roundedGain(rawGain),
          rawGain: rawGain,
          rawProceeds: outbound.proceeds,
          rawAllowableCosts: totalCost + outbound.expenses,
          section104Matches: allocation.section104Matches,
          bedAndBreakfastMatches: allocation.bedAndBreakfastMatches)
        disposal.proportionalCost = allocation.proportionalCost?.adding(outbound.expenses)
        state.disposals.append(disposal)
      } else {
        try ArithmeticRangeError.check(totalCost)
        state.spouseTransfersOut.append(SpouseTransferOut(transaction: outbound, costBasis: totalCost))
      }
    }
    state.ledgers[asset] = result.updatedLedger
  }

  private struct OutboundGroupProcessResult {
    let updatedLedger: AssetLedger
    let allocationByOutbound: [UUID: MatchAllocation]
  }

  private func processOutboundGroup(
    _ outboundGroup: OutboundDay,
    schedule: AssetSchedule,
    ledger: AssetLedger) throws -> OutboundGroupProcessResult
  {
    var ledger = ledger
    let asset = outboundGroup.first.asset
    let outboundDate = outboundGroup.first.date
    let groupedQuantity = outboundGroup.quantity
    let identification = try BedAndBreakfastMatcher.findMatches(
      on: outboundDate, quantity: groupedQuantity,
      schedule: schedule,
      usedBuyQuantities: ledger.usedBuyQuantities,
      allocatedCapitalReturns: &ledger.allocatedCapitalReturns,
      distributions: self.distributions)

    // Purchases arrive in date order. Only the furthest match needs checking.
    if let last = identification.matches.last {
      try ERILedger.validateMatch(from: outboundDate, to: last.buyTransaction.date, events: schedule.events)
    }
    for match in identification.matches {
      ledger.usedBuyQuantities[match.buyTransaction.id, default: 0] += match.buyDateQuantity
    }

    let key = CalculationTimeline.dayKey(asset: asset, date: outboundDate)
    if let correction = self.distributions.exitCorrections[key] {
      try self.replay(schedule, through: outboundDate, beforePurchases: true, ledger: &ledger)
      ledger.holding.settleLegacyExit(correction: correction)
    }
    try self.replay(schedule, through: outboundDate, ledger: &ledger)
    let poolUnits = groupedQuantity - identification.saleUnits
    try ledger.processor.income.settle(through: outboundDate, beforeDraw: poolUnits > 0, into: &ledger.holding)
    let processedHolding = ledger.holding
    let draw = Section104Processor.draw(quantityNeeded: poolUnits, holding: processedHolding)
    let matchedQuantity = identification.saleUnits + draw.quantity
    guard QuantityMaths.isReconciledMatch(requested: groupedQuantity, matched: matchedQuantity) else {
      if let laterDate = self.firstLaterAcquisitionDate(
        outboundDate: outboundDate,
        purchases: schedule.purchases)
      {
        throw CalculationError.unsupportedLaterAcquisitionIdentification(
          asset: asset,
          date: outboundDate,
          requested: groupedQuantity,
          matched: matchedQuantity,
          firstLaterAcquisitionDate: laterDate)
      }
      throw CalculationError.insufficientShares(
        asset: asset,
        date: outboundDate,
        requested: groupedQuantity,
        matched: matchedQuantity)
    }

    let allocationByOutbound = self.allocateMatchBreakdown(
      outbounds: outboundGroup.rows,
      identification: identification,
      draw: draw)
    ledger.holding = Section104Processor.applying(draw, to: processedHolding)
    return OutboundGroupProcessResult(
      updatedLedger: ledger,
      allocationByOutbound: allocationByOutbound)
  }

  private func firstLaterAcquisitionDate(outboundDate: Date, purchases: [AssetSchedule.Purchase]) -> Date? {
    guard let day30 = UTC.calendar.date(byAdding: .day, value: 30, to: outboundDate) else { return nil }
    return purchases.first { $0.date > day30 }?.date
  }

  private struct MatchAllocation {
    let bedAndBreakfastMatches: [BedAndBreakfastMatch]
    let section104Matches: [Section104Match]
    let totalCost: Decimal
    let proportionalCost: AllocationRatio?
  }

  private func allocateMatchBreakdown(
    outbounds: [Transaction],
    identification: BedAndBreakfastMatcher.Identification,
    draw: Section104Processor.Draw) -> [UUID: MatchAllocation]
  {
    let totalQuantity = outbounds.reduce(Decimal(0)) { $0 + $1.quantity }
    guard totalQuantity > 0 else { return [:] }
    let proportionalCost = draw.proportionalCost.flatMap { identification.proportionalCost?.adding($0) }
    let bnbMatches = identification.matches
    let totalCost = bnbMatches.reduce(Decimal.zero) { $0 + $1.cost } + draw.cost
    var allocations: [UUID: MatchAllocation] = [:]
    var through: Decimal = 0
    for outbound in outbounds.sorted(by: self.outboundAllocationSortsBefore) {
      let start = through
      through += outbound.quantity

      // Use the same endpoints across source rows and destinations. In particular,
      // the sum passed to a sale must equal its share of the combined cost.
      func share(_ total: Decimal) -> Decimal {
        CostAllocation(cost: total, quantity: totalQuantity).share(from: start, to: through)
      }
      var costThrough: Decimal = 0
      var unitsThrough: Decimal = 0
      func portion(_ amount: Decimal, cumulative: inout Decimal) -> Decimal {
        let previous = cumulative
        cumulative += amount
        return share(cumulative) - share(previous)
      }

      allocations[outbound.id] = MatchAllocation(
        bedAndBreakfastMatches: bnbMatches.map { match in
          BedAndBreakfastMatch(
            buyTransaction: match.buyTransaction,
            quantity: portion(match.quantity, cumulative: &unitsThrough),
            buyDateQuantity: share(match.buyDateQuantity),
            eventAdjustment: share(match.eventAdjustment),
            cost: portion(match.cost, cumulative: &costThrough))
        },
        section104Matches: draw.matches.map { match in
          Section104Match(
            transactionId: match.transactionId,
            sourceOrder: match.sourceOrder,
            quantity: portion(match.quantity, cumulative: &unitsThrough),
            cost: portion(match.cost, cumulative: &costThrough),
            date: match.date,
            poolQuantity: match.poolQuantity,
            poolCost: match.poolCost)
        }, totalCost: share(totalCost), proportionalCost: proportionalCost?.share(outbound.quantity, of: totalQuantity))
    }
    return allocations
  }

  private func outboundAllocationSortsBefore(_ lhs: Transaction, _ rhs: Transaction) -> Bool {
    if lhs.type != rhs.type { return lhs.type == .sell }
    if lhs.quantity != rhs.quantity { return lhs.quantity < rhs.quantity }
    if lhs.totalValue != rhs.totalValue { return lhs.totalValue < rhs.totalValue }
    if lhs.expenses != rhs.expenses { return lhs.expenses < rhs.expenses }
    return lhs.asset < rhs.asset
  }
}
