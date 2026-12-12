import Foundation

public enum CGTEngine {
  public static func calculate(inputData: [InputData]) throws -> CalculationResult {
    try self.calculate(inputData: inputData, taxRateProvider: BuiltInTaxRateProvider())
  }

  public static func calculate(
    inputData: [InputData],
    taxRateProvider: any TaxRateProvider) throws -> CalculationResult
  {
    try self.calculate(inputData: inputData, roundingMode: .perDisposal, taxRateProvider: taxRateProvider)
  }

  /// Calculates parsed input with the chosen annual reporting policy.
  public static func calculate(
    inputData: [InputData],
    roundingMode: RoundingMode,
    taxRateProvider: any TaxRateProvider = BuiltInTaxRateProvider()) throws -> CalculationResult
  {
    let transactions = inputData.compactMap { data -> Transaction? in
      if case .transaction(let transaction) = data {
        return transaction
      }
      return nil
    }
    let assetEvents = inputData.compactMap { data -> AssetEvent? in
      if case .assetEvent(let event) = data {
        return event
      }
      return nil
    }
    return try self.calculate(
      transactions: transactions,
      assetEvents: assetEvents,
      roundingMode: roundingMode,
      taxRateProvider: taxRateProvider)
  }

  public static func calculate(transactions: [Transaction], assetEvents: [AssetEvent]) throws -> CalculationResult {
    try self.calculate(
      transactions: transactions,
      assetEvents: assetEvents,
      taxRateProvider: BuiltInTaxRateProvider())
  }

  public static func calculate(
    transactions: [Transaction],
    assetEvents: [AssetEvent],
    taxRateProvider: any TaxRateProvider) throws -> CalculationResult
  {
    try self.calculate(
      transactions: transactions,
      assetEvents: assetEvents,
      roundingMode: .perDisposal,
      taxRateProvider: taxRateProvider)
  }

  /// Calculates structured input with the chosen annual reporting policy.
  public static func calculate(
    transactions: [Transaction],
    assetEvents: [AssetEvent],
    roundingMode: RoundingMode,
    taxRateProvider: any TaxRateProvider = BuiltInTaxRateProvider()) throws -> CalculationResult
  {
    try CalculationInputValidator.validate(transactions: transactions, assetEvents: assetEvents)
    try self.validateSupportedDateScope(transactions: transactions, assetEvents: assetEvents)
    try CalculationTimeline.validateSameDateCombinations(transactions: transactions, assetEvents: assetEvents)

    // The input model defines calendar days. Normalize once for matching, validation and pool replay.
    let normalizedTransactions = try self.normalizingSourceOrder(transactions)
    let normalizedEvents = try self.normalizingSourceOrder(assetEvents)
    let calculationEvents = try self.calculationEvents(
      transactions: normalizedTransactions,
      assetEvents: normalizedEvents)

    var session = CalculationSession(
      transactions: normalizedTransactions,
      calculationEvents: calculationEvents)
    let sessionOutput = try session.run()
    let summaryResult = try TaxYearSummarizer.summarize(
      disposals: sessionOutput.disposals,
      taxRateProvider: taxRateProvider,
      roundingMode: roundingMode)

    return CalculationResult(
      taxYearSummaries: summaryResult.summaries,
      transactions: normalizedTransactions,
      assetEvents: normalizedEvents,
      lossCarryForward: summaryResult.lossCarryForward,
      holdings: sessionOutput.holdings,
      spouseTransfersOut: sessionOutput.spouseTransfersOut,
      roundingMode: roundingMode)
  }

  private static func calculationEvents(
    transactions: [Transaction],
    assetEvents: [AssetEvent]) throws -> [AssetEvent]
  {
    let groupedEvents = CalculationTimeline.groupDistributions(
      assetEvents.sorted(by: CalculationTimeline.assetEventSortsBefore))
    let transactionsByAsset = Dictionary(grouping: transactions, by: \.asset)
    let eventsByAsset = Dictionary(grouping: groupedEvents, by: \.asset)
    var calculationEvents: [AssetEvent] = []
    for asset in Set(transactionsByAsset.keys).union(eventsByAsset.keys) {
      try calculationEvents.append(contentsOf: AssetEventValidator.normalizingGroupedDistributionAmounts(
        transactions: transactionsByAsset[asset, default: []],
        assetEvents: eventsByAsset[asset, default: []]))
    }
    return calculationEvents.sorted(by: CalculationTimeline.assetEventSortsBefore)
  }

  /// Reserve the whole range before assigning any missing row numbers. Int.max is reserved.
  private static func normalizedOrders(_ orders: [Int?], kind: String) throws -> [Int] {
    let last = orders.compactMap(\.self).max() ?? -1
    let missing = orders.count { $0 == nil }
    guard last < Int.max - missing else {
      throw CalculationError.sourceOrderOverflow(kind: kind)
    }
    var current = last
    return orders.map { order in
      if let order { return order }
      current += 1
      return current
    }
  }

  private static func normalizingSourceOrder(_ transactions: [Transaction]) throws -> [Transaction] {
    let orders = try self.normalizedOrders(transactions.map(\.sourceOrder), kind: "transactions")
    return zip(transactions, orders).map { transaction, order in
      Transaction(
        id: transaction.id,
        sourceOrder: order,
        type: transaction.type,
        date: CalculationTimeline.day(for: transaction.date),
        asset: transaction.asset,
        quantity: transaction.quantity,
        price: transaction.price,
        expenses: transaction.expenses,
        explicitTotalCost: transaction.explicitTotalCost,
        explicitTotalValue: transaction.explicitTotalValue)
    }
  }

  private static func normalizingSourceOrder(_ assetEvents: [AssetEvent]) throws -> [AssetEvent] {
    let orders = try self.normalizedOrders(assetEvents.map(\.sourceOrder), kind: "asset events")
    return zip(assetEvents, orders).map { event, order in
      AssetEvent(
        id: event.id,
        sourceOrder: order,
        date: CalculationTimeline.day(for: event.date),
        asset: event.asset,
        kind: event.kind)
    }
  }

  private static var minimumSupportedDate: Date {
    var components = DateComponents()
    components.year = 2008
    components.month = 4
    components.day = 6
    return UTC.calendar.date(from: components)!
  }

  private static func validateSupportedDateScope(
    transactions: [Transaction],
    assetEvents: [AssetEvent]) throws
  {
    let minimumDate = self.minimumSupportedDate
    if let date = transactions.map(\.date).filter({ $0 < minimumDate }).min() {
      throw CalculationError.unsupportedInputDate(date: date, minimumDate: minimumDate)
    }
    if let date = assetEvents.map(\.date).filter({ $0 < minimumDate }).min() {
      throw CalculationError.unsupportedInputDate(date: date, minimumDate: minimumDate)
    }
  }
}
