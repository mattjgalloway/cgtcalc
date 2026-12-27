@testable import CGTCalcCore
import XCTest

final class ReportDocumentTests: XCTestCase {
  func testDisplayedRateKeepsExtraDigitsAtHalfAPennyOfTotalError() throws {
    let rate = try XCTUnwrap(Decimal.parse("1.000001"))
    let precision = ReportPrecision(unitPrice: rate)
    XCTAssertEqual(precision.amount(rate, units: 4999), 1)
    XCTAssertEqual(precision.amount(rate, units: 5000), rate)
  }

  func testProjectsSharedDisposalEconomicsOnce() throws {
    let sell = TestSupport.sell("15/11/2024", "FOO", 10, 20, 1)
    let buy = try TestSupport.buy("15/11/2024", "FOO", 20, XCTUnwrap(Decimal.parse("12.34567")), 2)
    let acquisitionMatch = try BedAndBreakfastMatch(
      buyTransaction: buy,
      quantity: 4,
      buyDateQuantity: 8,
      eventAdjustment: XCTUnwrap(Decimal.parse("-1.25")),
      cost: 50)
    let sectionMatch = Section104Match(
      transactionId: UUID(),
      quantity: 6,
      cost: 60,
      date: TestSupport.date("01/01/2020"),
      poolQuantity: 30,
      poolCost: 300)
    let disposal = Disposal(
      sellTransaction: sell,
      taxYear: TaxYear(startYear: 2024),
      gain: 89,
      section104Matches: [sectionMatch],
      bedAndBreakfastMatches: [acquisitionMatch])

    let entry = DisposalReportEntry(disposal: disposal)
    let projectedMatch = try XCTUnwrap(entry.acquisitionMatches.first)
    let projectedSection104 = try XCTUnwrap(entry.section104)

    XCTAssertEqual(projectedMatch.kind, .sameDay)
    XCTAssertEqual(projectedMatch.quantity, 8)
    XCTAssertEqual(projectedMatch.purchasePrice, Decimal.parse("12.34567"))
    XCTAssertEqual(projectedMatch.purchaseExpenses, Decimal.parse("0.8"))
    XCTAssertEqual(projectedMatch.eventAdjustment, Decimal.parse("-1.25"))
    XCTAssertEqual(projectedSection104.poolQuantity, 30)
    XCTAssertEqual(projectedSection104.poolCost, 300)
    XCTAssertEqual(projectedSection104.averageCost, 10)
    XCTAssertEqual(projectedSection104.matchedQuantity, 6)
    XCTAssertEqual(projectedSection104.matchedCost, 60)
  }

  func testProjectsTaxYearCountsAndTotals() {
    let summary = TaxYearSummary(
      taxYear: TaxYear(startYear: 2024),
      disposals: [
        TestSupport.disposal(date: "01/06/2024", gain: 10),
        TestSupport.disposal(date: "02/06/2024", gain: 0),
        TestSupport.disposal(date: "03/06/2024", gain: -4)
      ],
      totalGain: 10,
      totalLoss: 4,
      netGain: 6,
      exemption: 3000,
      taxableGain: 0,
      lossCarryForward: 0)

    let section = TaxYearReportSection(summary: summary)

    XCTAssertEqual(section.gainsCount, 1)
    XCTAssertEqual(section.breakEvenCount, 1)
    XCTAssertEqual(section.lossesCount, 1)
    XCTAssertEqual(section.totalGains, 10)
    XCTAssertEqual(section.totalLosses, 4)
  }

  func testGroupsBuyMatchesByDayAndKeepsSpouseTransfersSeparate() throws {
    let sell = TestSupport.sell("01/06/2024", "FOO", 10, 20, 0)
    let firstBuy = TestSupport.buy("07/06/2024", "FOO", 8, 3, 2)
    let secondBuy = TestSupport.buy("07/06/2024", "FOO", 12, 5, 6)
    let spouseIn = TestSupport.spouseIn("07/06/2024", "FOO", 2, 8)
    let laterBuy = TestSupport.buy("10/06/2024", "FOO", 8, 7, 0)
    let disposal = Disposal(
      sellTransaction: sell,
      taxYear: TaxYear(startYear: 2024),
      gain: 81,
      section104Matches: [],
      bedAndBreakfastMatches: [
        BedAndBreakfastMatch(buyTransaction: firstBuy, quantity: 2, buyDateQuantity: 4, eventAdjustment: 2, cost: 15),
        BedAndBreakfastMatch(buyTransaction: spouseIn, quantity: 1, buyDateQuantity: 2, eventAdjustment: 0, cost: 16),
        BedAndBreakfastMatch(buyTransaction: secondBuy, quantity: 3, buyDateQuantity: 6, eventAdjustment: -1, cost: 32),
        BedAndBreakfastMatch(buyTransaction: laterBuy, quantity: 4, buyDateQuantity: 8, eventAdjustment: 0, cost: 56)
      ])

    let entry = DisposalReportEntry(disposal: disposal)
    let rows = entry.acquisitionMatches
    let grouped = try XCTUnwrap(rows.first)
    let averagePrice = try XCTUnwrap(Decimal.parse("4.2"))
    XCTAssertEqual(rows.map(\.quantity), [10, 2, 8])
    XCTAssertEqual(rows.map(\.date), [firstBuy.date, spouseIn.date, laterBuy.date])
    XCTAssertEqual(rows.map(\.purchasePrice), [averagePrice, 8, 7])
    XCTAssertEqual(grouped.kind, .bedAndBreakfast)
    XCTAssertEqual(grouped.purchaseExpenses, 4)
    XCTAssertEqual(grouped.restructureMultiplier, 2)
    XCTAssertEqual(grouped.eventAdjustment, 1)
    XCTAssertEqual(grouped.cost, 47)
  }

  func testGroupedMatchesRetainFractionalShares() throws {
    let input = try InputParser.parse(content: """
    BUY 01/06/2024 FOO 0.5 3 0
    BUY 01/06/2024 FOO 0.5 5 0
    SELL 01/06/2024 FOO 0.9999999999 20 0
    """)
    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    let entry = DisposalReportEntry(disposal: disposal)
    let fractionalQuantity = try XCTUnwrap(Decimal.parse("0.9999999999"))

    XCTAssertEqual(entry.acquisitionMatches.map(\.quantity), [fractionalQuantity])
  }

  func testSmallPartialPoolUsesItsActualAverageWithoutAbsoluteDustRounding() throws {
    let data = try InputParser.parse(content: """
    SPOUSEIN 01/01/2020 A 0.00000000000000000000000000002 TOTALCOST 10
    SELL 01/02/2020 A 0.00000000000000000000000000001 0 0
    """)
    let result = try CGTEngine.calculate(inputData: data)
    let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    let pool = try XCTUnwrap(DisposalReportEntry(disposal: sale).section104)
    XCTAssertEqual(pool.poolQuantity, 2 * pool.matchedQuantity)
    XCTAssertEqual(pool.matchedQuantity * pool.averageCost, 5)
    XCTAssertEqual(sale.rawGain, -5)
    XCTAssertEqual(result.holdings["A"]?.costBasis, 5)
  }
}
