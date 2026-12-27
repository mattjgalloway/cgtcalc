import Foundation

struct CalculationSession {
  struct Output {
    let disposals: [Disposal]
    let holdings: [String: Section104Holding]
    let eriAdjustments: [UUID: ERIAdjustment]
    let spouseTransfersOut: [SpouseTransferOut]
  }

  private let schedules: [String: AssetSchedule]
  private let distributions: DistributionPlan
  private struct OutboundDay {
    let first: Transaction
    let rows: [Transaction]
    var quantity: Decimal { self.rows.reduce(0) { $0 + $1.quantity }}
  }

  private let groups: [OutboundDay]

  enum ConsistencyError: Error { case missingAllocation }

  /// Prepare reusable schedules and group outbounds without touching any live balances.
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

  /// Each attempt gets fresh ledgers. Process outbounds chronologically across assets,
  /// then finish any remaining actions in asset order for deterministic diagnostics.
  func run() throws -> Output {
    var ledgers = self.schedules.mapValues { AssetLedger(schedule: $0, distributions: self.distributions) }
    var disposals: [Disposal] = []
    var transfers: [SpouseTransferOut] = []
    for group in self.groups {
      guard let (identification, draw) = try ledgers[group.first.asset]?.identify(
        asset: group.first.asset, on: group.first.date, quantity: group.quantity)
      else { throw ConsistencyError.missingAllocation }
      let allocations = self.allocateMatchBreakdown(
        outbounds: group.rows, identification: identification, draw: draw)
      for outbound in group.rows {
        guard let allocation = allocations[outbound.id] else { throw ConsistencyError.missingAllocation }
        if outbound.type.isTaxableDisposal {
          try disposals.append(allocation.disposal(for: outbound))
        } else {
          try ArithmeticRangeError.check(allocation.totalCost)
          transfers.append(SpouseTransferOut(transaction: outbound, costBasis: allocation.totalCost))
        }
      }
    }

    var holdings: [String: Section104Holding] = [:]
    var adjustments: [UUID: ERIAdjustment] = [:]
    for asset in ledgers.keys.sorted() {
      guard let closing = try ledgers[asset]?.finish() else { throw ConsistencyError.missingAllocation }
      holdings[asset] = closing.holding
      adjustments.merge(closing.adjustments, uniquingKeysWith: { first, _ in first })
    }
    return Output(
      disposals: disposals, holdings: holdings, eriAdjustments: adjustments,
      spouseTransfersOut: transfers
        .sorted { CalculationTimeline.transactionSortsBefore($0.transaction, $1.transaction) })
  }

  private struct MatchAllocation {
    let bedAndBreakfastMatches: [BedAndBreakfastMatch]
    let section104Matches: [Section104Match]
    let totalCost: Decimal
    let proportionalCost: AllocationRatio?

    /// Deduct sale expenses exactly once, after the acquisition cost is shared.
    func disposal(for sale: Transaction) throws -> Disposal {
      let rawGain = sale.proceeds - self.totalCost - sale.expenses
      try ArithmeticRangeError.check(rawGain, self.totalCost + sale.expenses)
      var disposal = Disposal(
        sellTransaction: sale,
        taxYear: TaxYear.from(date: sale.date),
        gain: TaxMethods.roundedGain(rawGain),
        rawGain: rawGain,
        rawProceeds: sale.proceeds,
        rawAllowableCosts: self.totalCost + sale.expenses,
        section104Matches: self.section104Matches,
        bedAndBreakfastMatches: self.bedAndBreakfastMatches)
      disposal.proportionalCost = self.proportionalCost?.adding(sale.expenses)
      return disposal
    }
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
