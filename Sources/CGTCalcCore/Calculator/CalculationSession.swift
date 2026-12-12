import Foundation

struct CalculationSession {
  struct Output {
    let disposals: [Disposal]
    let holdings: [String: Section104Holding]
    let spouseTransfersOut: [SpouseTransferOut]
  }

  struct AssetLedger {
    var holding = Section104Holding()
    var usedBuyQuantities: [UUID: Decimal] = [:]
    var allocatedCapitalReturns: [UUID: BedAndBreakfastMatcher.CapitalReturnAllocation] = [:]
    var previousOutboundDate = Date.distantPast
  }

  private let buysByAsset: [String: [Transaction]]
  private let sellsByAsset: [String: [Transaction]]
  private let spouseOutsByAsset: [String: [Transaction]]
  private let outboundsByAsset: [String: [Transaction]]
  private let eventsByAsset: [String: [AssetEvent]]
  private let distributions: DistributionPlan
  private let allOutbounds: [Transaction]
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

    self.buysByAsset = Dictionary(grouping: buys, by: \.asset)
    self.sellsByAsset = Dictionary(grouping: sells, by: \.asset)
    self.spouseOutsByAsset = Dictionary(grouping: spouseOuts, by: \.asset)
    self.outboundsByAsset = Dictionary(grouping: outbounds, by: \.asset)
    self.eventsByAsset = Dictionary(
      grouping: self.distributions.events,
      by: \.asset)
    self.allOutbounds = outbounds
  }

  /// The input is reusable. All mutations belong to a single attempt.
  func run() throws -> Output {
    var state = Execution()
    for outboundGroup in self.groupedOutboundsByAssetAndDay() {
      try self.process(outboundGroup, state: &state)
    }

    let assets = Set(self.buysByAsset.keys)
      .union(self.sellsByAsset.keys)
      .union(self.spouseOutsByAsset.keys)
      .union(self.eventsByAsset.keys)
    var finalHoldings: [String: Section104Holding] = [:]
    // Closing errors follow asset order, then event date within the asset.
    for asset in assets.sorted() {
      var ledger = state.ledgers[asset, default: AssetLedger()]
      let actions = Section104Processor.actions(
        buys: self.buysByAsset[asset, default: []],
        events: self.eventsByAsset[asset, default: []],
        after: ledger.previousOutboundDate,
        through: nil)
      ledger.holding = try Section104Processor.processActions(
        actions,
        into: ledger.holding,
        usedBuyQuantities: ledger.usedBuyQuantities,
        allocatedCapitalReturns: ledger.allocatedCapitalReturns, groupIICost: self.distributions.groupIICost)
      finalHoldings[asset] = Section104Processor.closingHolding(ledger.holding)
    }

    return Output(
      disposals: state.disposals,
      holdings: finalHoldings,
      spouseTransfersOut: state.spouseTransfersOut.sorted {
        CalculationTimeline.transactionSortsBefore($0.transaction, $1.transaction)
      })
  }

  private func process(_ outboundGroup: [Transaction], state: inout Execution) throws {
    let asset = outboundGroup[0].asset
    let outboundDate = outboundGroup[0].date
    var ledger = state.ledgers[asset, default: AssetLedger()]
    let result = try self.processOutboundGroup(
      outboundGroup,
      assetBuys: self.buysByAsset[asset, default: []],
      assetEvents: self.eventsByAsset[asset, default: []],
      assetOutbounds: self.outboundsByAsset[asset, default: []],
      ledger: ledger)
    ledger = result.updatedLedger

    for outbound in outboundGroup {
      guard let allocation = result.allocationByOutbound[outbound.id] else {
        throw ConsistencyError.missingAllocation
      }
      let totalCost = allocation.totalCost
      if outbound.type.isTaxableDisposal {
        let rawGain = outbound.proceeds - totalCost - outbound.expenses
        try ArithmeticRangeError.check(rawGain, totalCost + outbound.expenses)
        state.disposals.append(Disposal(
          sellTransaction: outbound,
          taxYear: TaxYear.from(date: outbound.date),
          gain: TaxMethods.roundedGain(rawGain),
          rawGain: rawGain,
          rawProceeds: outbound.proceeds,
          rawAllowableCosts: totalCost + outbound.expenses,
          section104Matches: allocation.section104Matches,
          bedAndBreakfastMatches: allocation.bedAndBreakfastMatches))
      } else {
        try ArithmeticRangeError.check(totalCost)
        state.spouseTransfersOut.append(SpouseTransferOut(transaction: outbound, costBasis: totalCost))
      }
    }
    ledger.previousOutboundDate = outboundDate
    state.ledgers[asset] = ledger
  }

  private struct OutboundGroupKey: Hashable {
    let asset: String
    let day: Date
  }

  private func groupedOutboundsByAssetAndDay() -> [[Transaction]] {
    Dictionary(grouping: self.allOutbounds) { outbound in
      OutboundGroupKey(asset: outbound.asset, day: CalculationTimeline.day(for: outbound.date))
    }.values
      .map { $0.sorted(by: CalculationTimeline.transactionSortsBefore) }
      .sorted { CalculationTimeline.transactionSortsBefore($0[0], $1[0]) }
  }

  private struct OutboundGroupProcessResult {
    let updatedLedger: AssetLedger
    let allocationByOutbound: [UUID: MatchAllocation]
  }

  private func processOutboundGroup(
    _ outboundGroup: [Transaction],
    assetBuys: [Transaction],
    assetEvents: [AssetEvent],
    assetOutbounds: [Transaction],
    ledger: AssetLedger) throws -> OutboundGroupProcessResult
  {
    var ledger = ledger
    let asset = outboundGroup[0].asset
    let outboundDate = outboundGroup[0].date
    let groupedQuantity = outboundGroup.reduce(Decimal(0)) { $0 + $1.quantity }
    let groupedOutbound = Transaction(
      sourceOrder: outboundGroup[0].sourceOrder,
      type: .sell,
      date: outboundDate,
      asset: asset,
      quantity: groupedQuantity,
      price: 0,
      expenses: 0)

    let (bnbMatches, bnbQuantityUsed) = try BedAndBreakfastMatcher.findMatches(
      for: groupedOutbound,
      from: assetBuys,
      usedBuyQuantities: ledger.usedBuyQuantities,
      sortedEvents: assetEvents,
      allOutbounds: assetOutbounds,
      allocatedCapitalReturns: &ledger.allocatedCapitalReturns,
      unavailableAtClose: self.distributions.unavailableAtClose)

    for match in bnbMatches {
      ledger.usedBuyQuantities[match.buyTransaction.id, default: 0] += match.buyDateQuantity
    }

    let actions = Section104Processor.actions(
      buys: assetBuys,
      events: assetEvents,
      after: ledger.previousOutboundDate,
      through: outboundDate)
    let processedHolding = try Section104Processor.processActions(
      actions,
      into: ledger.holding,
      usedBuyQuantities: ledger.usedBuyQuantities,
      allocatedCapitalReturns: ledger.allocatedCapitalReturns, groupIICost: self.distributions.groupIICost)
    let section104QuantityNeeded = groupedQuantity - bnbQuantityUsed
    let section104Matches = section104QuantityNeeded > 0
      ? Section104Processor.makeMatches(quantityNeeded: section104QuantityNeeded, holding: processedHolding)
      : []

    let matchedQuantity = bnbQuantityUsed + section104Matches.reduce(0) { $0 + $1.quantity }
    guard QuantityMaths.isReconciledMatch(requested: groupedQuantity, matched: matchedQuantity) else {
      if let laterDate = self.firstLaterAcquisitionDate(
        outboundDate: outboundDate,
        buys: assetBuys)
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
      outbounds: outboundGroup,
      bnbMatches: bnbMatches,
      section104Matches: section104Matches)
    ledger.holding = Section104Processor.applyMatches(section104Matches, to: processedHolding)
    return OutboundGroupProcessResult(
      updatedLedger: ledger,
      allocationByOutbound: allocationByOutbound)
  }

  private func firstLaterAcquisitionDate(outboundDate: Date, buys: [Transaction]) -> Date? {
    guard let day30 = UTC.calendar.date(byAdding: .day, value: 30, to: outboundDate) else { return nil }
    return buys.map(\.date).filter { $0 > day30 }.min()
  }

  private struct MatchAllocation {
    var bedAndBreakfastMatches: [BedAndBreakfastMatch] = []
    var section104Matches: [Section104Match] = []

    var totalCost: Decimal {
      self.bedAndBreakfastMatches.reduce(0) { $0 + $1.cost } +
        self.section104Matches.reduce(0) { $0 + $1.cost }
    }
  }

  private func allocateMatchBreakdown(
    outbounds: [Transaction],
    bnbMatches: [BedAndBreakfastMatch],
    section104Matches: [Section104Match]) -> [UUID: MatchAllocation]
  {
    let totalQuantity = outbounds.reduce(Decimal(0)) { $0 + $1.quantity }
    guard totalQuantity > 0 else { return [:] }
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
        section104Matches: section104Matches.map { match in
          Section104Match(
            transactionId: match.transactionId,
            sourceOrder: match.sourceOrder,
            quantity: portion(match.quantity, cumulative: &unitsThrough),
            cost: portion(match.cost, cumulative: &costThrough),
            date: match.date,
            poolQuantity: match.poolQuantity,
            poolCost: match.poolCost)
        })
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
