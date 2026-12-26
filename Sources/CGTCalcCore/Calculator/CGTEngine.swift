import Foundation

/// Both public input types carry the same two fields that need normalizing.
private protocol CalculationRow {
  var sourceOrder: Int? { get set }
  var date: Date { get set }
}

extension Transaction: CalculationRow {}
extension AssetEvent: CalculationRow {}

public enum CGTEngine {
  private static let defaultRoundingMode: RoundingMode = .perDisposal

  public static func calculate(inputData: [InputData]) throws -> CalculationResult {
    try self.calculate(inputData: inputData, roundingMode: self.defaultRoundingMode)
  }

  public static func calculate(
    inputData: [InputData],
    taxRateProvider: any TaxRateProvider) throws -> CalculationResult
  {
    try self.calculate(inputData: inputData, roundingMode: self.defaultRoundingMode, taxRateProvider: taxRateProvider)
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
      roundingMode: self.defaultRoundingMode)
  }

  public static func calculate(
    transactions: [Transaction],
    assetEvents: [AssetEvent],
    taxRateProvider: any TaxRateProvider) throws -> CalculationResult
  {
    try self.calculate(
      transactions: transactions,
      assetEvents: assetEvents,
      roundingMode: self.defaultRoundingMode,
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
    let normalizedTransactions = try self.preparedRows(transactions, kind: "transactions")
    let normalizedEvents = try self.preparedRows(assetEvents, kind: "asset events")
    let session = try CalculationSession(transactions: normalizedTransactions, calculationEvents: normalizedEvents)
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
      roundingMode: roundingMode,
      eriAdjustments: sessionOutput.eriAdjustments)
  }

  /// Normalize dates and fill missing row numbers on value copies. This preserves
  /// source IDs, explicit totals and any future fields without rebuilding either model.
  private static func preparedRows<Row: CalculationRow>(_ rows: [Row], kind: String) throws -> [Row] {
    let last = rows.compactMap(\.sourceOrder).max() ?? -1
    let missing = rows.count { $0.sourceOrder == nil }
    // Reserve the whole range before assigning any missing orders. Int.max is reserved.
    guard last < Int.max - missing else {
      throw CalculationError.sourceOrderOverflow(kind: kind)
    }
    var current = last
    return rows.map { row in
      var prepared = row
      prepared.date = CalculationTimeline.day(for: row.date)
      if row.sourceOrder == nil {
        current += 1
        prepared.sourceOrder = current
      }
      return prepared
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
