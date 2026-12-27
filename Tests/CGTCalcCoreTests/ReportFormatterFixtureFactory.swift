@testable import CGTCalcCore
import Foundation

enum ReportFormatterFixtureFactory {
  static func subpennyDistributions() throws -> [InputData] {
    try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10 0
    BUY 01/01/2024 B 1 10 0
    DIVIDEND 01/02/2024 A 1 0.000001
    CAPRETURN 01/02/2024 B 1 0.123456
    SELL 01/03/2024 A 1 11 0
    """)
  }

  static func breakEvenAndSmallGain() throws -> [InputData] {
    try InputParser.parse(content: """
    BUY 01/01/2024 EVEN 1 10 0
    SELL 02/01/2024 EVEN 1 11 1
    BUY 01/01/2024 SMALL 1 10 0
    SELL 02/01/2024 SMALL 1 10.75 0
    """)
  }

  static func wholePoundBoundaries() throws -> [InputData] {
    try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10 0
    SELL 01/02/2024 A 1 10 0
    BUY 02/02/2024 A 10 10 0.01
    BUY 01/01/2024 B 1 10.000001 0
    SELL 01/02/2024 B 1 11 0
    """)
  }

  static func allocatedExpenses() throws -> [InputData] {
    try InputParser.parse(content: """
    BUY 01/01/2024 X 1 10 0
    SELL 01/02/2024 X 1 11.001 0
    BUY 02/02/2024 X 10 10.000001 0.01
    """)
  }

  static func fractionalHoldings() throws -> [InputData] {
    try InputParser.parse(content: """
    SPOUSEIN 01/01/2024 A 3 TOTALCOST 10.123456789
    BUY 02/01/2024 B 1000000 0.000001 0
    BUY 02/01/2024 C 0.1234567891 2 0
    BUY 02/01/2024 D 1 0.000001 0
    BUY 03/01/2024 SOLD 5 10 0
    SELL 04/01/2024 SOLD 5 11 0
    """)
  }

  static func rateChange() throws -> CalculationResult {
    let rows = try InputParser.parse(content: """
    BUY 29/10/2024 A 1 10 0
    SELL 29/10/2024 A 1 11.20 0
    BUY 29/10/2024 C 1 10 0
    SELL 29/10/2024 C 1 9.75 0
    BUY 30/10/2024 B 1 10 0
    SELL 30/10/2024 B 1 10.70 0
    """)
    return try CGTEngine.calculate(inputData: rows, roundingMode: .aggregate)
  }

  static func fractionalDisposal() throws -> CalculationResult {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 TEST 1 19 0
    SELL 01/02/2024 TEST 0.812345678901 12.3456789 0.123456789
    BUY 02/02/2024 TEST 0.412345678912 8.7654321 0.0123456789
    BUY 03/02/2024 TEST 0.3 6 0.0076543219
    """)
    return try CGTEngine.calculate(inputData: rows)
  }

  static func makeResult(transactionCount: Int = 2) -> CalculationResult {
    let taxYear = TaxYear(startYear: 2023)
    let buy = Transaction(type: .buy, date: self.date("01/05/2023"), asset: "FOO", quantity: 200, price: 8, expenses: 0)
    let sell = Transaction(
      type: .sell,
      date: self.date("01/06/2023"),
      asset: "FOO",
      quantity: 100,
      price: 12,
      expenses: 5)
    let disposal = Disposal(
      sellTransaction: sell,
      taxYear: taxYear,
      gain: 395,
      section104Matches: [
        Section104Match(
          transactionId: buy.id,
          quantity: 100,
          cost: 800,
          date: buy.date,
          poolQuantity: 200,
          poolCost: 1600)
      ],
      bedAndBreakfastMatches: [])
    let summary = TaxYearSummary(
      taxYear: taxYear,
      disposals: [disposal],
      totalGain: 395,
      totalLoss: 0,
      netGain: 395,
      exemption: 6000,
      taxableGain: 0,
      lossCarryForward: 0)

    let transactions: [Transaction] = if transactionCount <= 2 {
      [buy, sell]
    } else {
      (0 ..< transactionCount).map { index in
        let type: TransactionType = index.isMultiple(of: 2) ? .buy : .sell
        let day = 1 + (index % 28)
        return Transaction(
          type: type,
          date: self.date(String(format: "%02d/07/2023", day)),
          asset: "FOO",
          quantity: 1 + Decimal(index % 7),
          price: 10 + Decimal(index % 5),
          expenses: 1)
      }
    }

    return CalculationResult(
      taxYearSummaries: [summary],
      transactions: transactions,
      assetEvents: [],
      lossCarryForward: 0,
      holdings: [
        "FOO": Section104Holding(quantity: 100, costBasis: 800, pool: [])
      ])
  }

  private static func date(_ value: String) -> Date {
    try! DateParser.parse(value)
  }
}
