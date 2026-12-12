@testable import CGTCalcCore
import XCTest

final class AcquisitionDayTests: XCTestCase {
  func testSmallSourceRetainsItsShareOfExpenseAndCostAcrossDraws() throws {
    let tiny = try XCTUnwrap(Decimal.parse("0.000000000001"))
    let first = TestSupport.buy("01/01/2020", "A", tiny, 1, 1)
    let second = TestSupport.buy("01/01/2020", "A", 10, 1, 0)
    for rows in [[first, second], [second, first]] {
      let day = AcquisitionDay(rows, usedQuantities: [:])
      let slices = try day.slices(taking: tiny)
      XCTAssertEqual(slices.count, 2)
      XCTAssertEqual(slices.reduce(0) { $0 + $1.quantity }, tiny)
      XCTAssertEqual(slices.reduce(0) { $0 + $1.cost }, day.pricing.through(tiny))
    }
  }

  func testSplittingAHighPrecisionAcquisitionPreservesGainCarryAndFinalBalance() throws {
    let cases = [
      ("BUY 01/01/2020 A 0.000000000001 1 1", "BUY 01/01/2020 A 10 1 0",
       "BUY 01/01/2020 A 10.000000000001 1 1", "SELL 01/01/2020 A 0.000000000001 1 0", "10"),
      ("SPOUSEIN 01/01/2020 A 0.0000000000000000000000001 TOTALCOST 10", "BUY 01/01/2020 A 1 10 0",
       "SPOUSEIN 01/01/2020 A 1.0000000000000000000000001 TOTALCOST 20", "SELL 01/01/2020 A 1 20 0",
       "0.0000000000000000000000001")
    ]
    for (a, b, merged, sale, balance) in cases {
      for mode: RoundingMode in [.perDisposal, .aggregate] {
        for suffix in ["", "\nSELL 02/05/2020 A \(balance) 0 0"] {
          func result(_ purchases: String) throws -> CalculationResult {
            try CGTEngine.calculate(
              inputData: InputParser.parse(content: purchases + "\n" + sale + suffix),
              roundingMode: mode)
          }
          let expected = try result(merged)
          for rows in [a + "\n" + b, b + "\n" + a] {
            let actual = try result(rows)
            XCTAssertEqual(actual.taxYearSummaries.map(\.netGain), expected.taxYearSummaries.map(\.netGain))
            XCTAssertEqual(
              actual.taxYearSummaries.flatMap(\.disposals).map(\.rawAllowableCosts),
              expected.taxYearSummaries.flatMap(\.disposals).map(\.rawAllowableCosts))
            XCTAssertEqual(actual.lossCarryForward, expected.lossCarryForward)
            XCTAssertEqual(actual.holdings["A"]?.costBasis, expected.holdings["A"]?.costBasis)
            let costs = actual.taxYearSummaries.flatMap(\.disposals).reduce(Decimal.zero) { $0 + $1.rawAllowableCosts }
            let paid = actual.transactions.filter(\.type.isAcquisition).reduce(Decimal.zero) { $0 + $1.totalCost }
            XCTAssertEqual(costs + (actual.holdings["A"]?.costBasis ?? 0), paid)
          }
        }
      }
    }
  }
}
