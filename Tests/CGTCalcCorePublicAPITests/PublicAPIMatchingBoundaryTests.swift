import CGTCalcCore
import Foundation
import XCTest

final class PublicAPIMatchingBoundaryTests: XCTestCase {
  func testAprilSaleUsesOnlyTheUnreservedPartOfADayThirtyPurchase() throws {
    // The transfer takes 20 of the 100 new units first. On day 30 the sale
    // costs 80 × £90 + 20 × £10. On day 31 it costs 100 × £10.
    let cases: [(date: String, gain: Decimal, taxable: Decimal, closingCost: Decimal)] = [
      ("05/05/2025", 2600, 0, 800),
      ("06/05/2025", 9000, 6000, 7200)
    ]
    for example in cases {
      let rows = """
      BUY 01/01/2024 F 100 10 0
      SELL 05/04/2025 F 100 100 0
      BUY \(example.date) F 100 90 0
      SPOUSEOUT \(example.date) F 20
      """.split(separator: "\n")
      for lines in [rows, Array(rows.reversed())] {
        let input = try InputParser.parse(content: lines.joined(separator: "\n"))
        for mode: RoundingMode in [.perDisposal, .aggregate] {
          let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
          XCTAssertEqual(result.taxYearSummaries.map(\.taxYear.startYear), [2024])
          let year = try XCTUnwrap(result.taxYearSummaries.first)
          XCTAssertEqual(year.disposals.map(\.rawGain), [example.gain])
          XCTAssertEqual(year.taxableGain, example.taxable)
          XCTAssertEqual(result.spouseTransfersOut.map(\.costBasis), [1800])
          XCTAssertEqual(result.holdings["F"]?.quantity, 80)
          XCTAssertEqual(result.holdings["F"]?.costBasis, example.closingCost)
        }
      }
    }
  }

  func testAnExplicitFeeAtTheAllocationScaleIsStillARealLoss() throws {
    // An allocation fix must distinguish a genuine input from division residue
    // of the same size. Here no division is needed to establish the cost.
    let fee = Decimal(sign: .plus, exponent: -24, significand: 1)
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 1 10 0
    SELL 02/01/2024 F 1 10 0.000000000000000000000001
    """)
    for mode: RoundingMode in [.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let year = try XCTUnwrap(result.taxYearSummaries.first)
      XCTAssertEqual(year.disposals.map(\.rawGain), [-fee])
      XCTAssertEqual(year.totalLoss, 1)
      XCTAssertEqual(result.lossCarryForward, 1)
    }
  }
}
