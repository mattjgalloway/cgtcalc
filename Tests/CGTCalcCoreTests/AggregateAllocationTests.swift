@testable import CGTCalcCore
import XCTest

final class AggregateAllocationTests: XCTestCase {
  private func year(_ prices: [Int], fee: String = "0", pool: Bool = false,
                    month: String = "07") throws -> TaxYearSummary
  {
    let text = prices.enumerated().map { index, price in
      let day = "0\(index + 1)/\(month)/2024"
      let purchase = pool ? "01/06/2024" : day
      return """
      BUY \(purchase) F\(index) 3 100 2
      SELL \(day) F\(index) 1 \(price) \(fee)
      """
    }.joined(separator: "\n")
    let rows = try InputParser.parse(content: text)
    let result = try CGTEngine.calculate(inputData: rows, roundingMode: .aggregate)
    _ = try CalculationResult(validating: result.taxYearSummaries, roundingMode: .aggregate,
                              transactions: result.transactions, assetEvents: result.assetEvents)
    return try XCTUnwrap(result.taxYearSummaries.first)
  }

  func testIndependentThirdsRecoverAnExactAnnualCostAndGain() throws {
    for pool in [false, true] {
      for month in ["07", "11"] {
        let year = try self.year([1101, 1101, 1101], pool: pool, month: month)
        // Three independent sales each cost £302/3. The gain is £3303 less £302.
        XCTAssertEqual(year.taxReturnMath.exact.allowableCosts, 302)
        XCTAssertEqual(year.reportedAllowableCosts, 302)
        XCTAssertEqual(year.totalGain, 3001)
        XCTAssertEqual(year.taxableGain, 1)
        let split = try XCTUnwrap(year.taxReturnMath.specialRateSplit)
        XCTAssertEqual(split.gainsToAndIncludingLabelDate, month == "07" ? 3001 : 0)
        XCTAssertEqual(split.gainsAfterLabelDate, month == "11" ? 3001 : 0)
      }
    }
  }

  func testIndependentGainsAndLossesOffsetBeforeCarry() throws {
    for prices in [[100, 101, 101], [101, 100, 101], [101, 101, 100]] {
      let year = try self.year(prices)
      XCTAssertEqual(year.totalGain, 0)
      XCTAssertEqual(year.totalLoss, 1)
      XCTAssertEqual(year.lossCarryForward, 0)
    }
    let losses = try self.year([100, 100, 100])
    XCTAssertEqual(losses.totalLoss, 2)
    XCTAssertEqual(losses.lossCarryForward, 2)
  }

  func testExhaustedAcquisitionCostsStayZeroAfterEqualisation() throws {
    let text = ["A", "B", "C"].map { asset in
      """
      BUY 01/01/2024 \(asset) 1 10 0
      SELL 01/02/2024 \(asset) 1 0 0
      BUY 02/02/2024 \(asset) 3 0 1
      CAPRETURN 03/02/2024 \(asset) 3 1.00001
      """
    }.joined(separator: "\n")
    let rows = try InputParser.parse(content: text)
    let result = try CGTEngine.calculate(inputData: rows, roundingMode: .aggregate)
    let year = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertTrue(year.disposals.allSatisfy { $0.rawGain == 0 })
    XCTAssertEqual(year.taxReturnMath.exact.allowableCosts, 0)
    XCTAssertEqual(year.totalLoss, 0)
    XCTAssertEqual(year.lossCarryForward, 0)
  }

  func testReportExplainsAReconciliationBelowTheIndividualDisplayPrecision() throws {
    let text = ["A", "B", "C"].map { asset in
      """
      BUY 01/07/2024 \(asset) 3 0 1
      SELL 01/07/2024 \(asset) 1 0.333333333333333333333333 0
      """
    }.joined(separator: "\n")
    let rows = try InputParser.parse(content: text)
    let result = try CGTEngine.calculate(inputData: rows, roundingMode: .aggregate)
    let report = TextReportFormatter().format(result)
    XCTAssertTrue(report.contains("0 losses with total of 0.\n"))
    XCTAssertTrue(report.contains("Annual totals combine repeating fractions before rounding."))
    XCTAssertEqual(result.lossCarryForward, 1)
  }

  func testRealFeesSurviveRecoveryOfThirds() throws {
    let fee = "0.000000000000000000000001"
    let year = try self.year([1101, 1101, 1101], fee: fee)
    XCTAssertEqual(year.reportedAllowableCosts, 303)
    XCTAssertEqual(year.taxableGain, 0)
    XCTAssertEqual(try self.year([100, 101, 101], fee: fee).lossCarryForward, 1)
  }
}
