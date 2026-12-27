@testable import CGTCalcCore
import Foundation
import XCTest

final class RestructuredMatchingTests: XCTestCase {
  func testSmallConvertedFillRetainsItsRealMultiplierInEitherOrder() throws {
    let input = """
    SELL 01/05/2024 A 1 2 0
    SPLIT 02/05/2024 A 2
    BUY 03/05/2024 A 0.0000000000000000000000001 1 0
    BUY 03/05/2024 A 1.9999999999999999999999999 1 0
    """
    for order in [input, input.split(separator: "\n").reversed().joined(separator: "\n")] {
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: InputParser.parse(content: order), roundingMode: mode)
        let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
        let matches = sale.bedAndBreakfastMatches
        XCTAssertEqual(matches.map(\.restructureMultiplier), [2, 2])
        XCTAssertEqual(matches.map(\.quantity).min(), Decimal(sign: .plus, exponent: -26, significand: 5))
        XCTAssertEqual(sale.rawGain, 0)
        XCTAssertEqual(result.lossCarryForward, 0)
      }
    }
  }

  func testRecurringConvertedFillsReconcileToLargeSalesOnBothDates() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/04/2024 X 2800000000 1 0
    SELL 02/04/2024 X 100000000 10 0
    SELL 03/04/2024 X 2700000000 10 0
    RESTRUCT 06/04/2024 X 7:1
    BUY 07/04/2024 X 100000000 1 0
    BUY 07/04/2024 X 300000000 1 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      for order in [rows, Array(rows.reversed())] {
        let result = try CGTEngine.calculate(inputData: order, roundingMode: mode)
        let sales = result.taxYearSummaries.flatMap(\.disposals)
        XCTAssertEqual(sales.count, 2)
        for sale in sales {
          let matches = sale.bedAndBreakfastMatches
          XCTAssertEqual(matches.count, 2)
          XCTAssertEqual(matches.reduce(0) { $0 + $1.quantity }, sale.sellTransaction.quantity)
        }
        XCTAssertEqual(sales.reduce(0) { $0 + $1.rawAllowableCosts }, 400000000)
        _ = try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                  transactions: result.transactions, assetEvents: result.assetEvents,
                                  holdings: result.holdings)
      }
    }
  }

  func testRepurchaseAfterConsolidationCancelsCommissionOnTheOriginalRatio() throws {
    let fee = Decimal(sign: .plus, exponent: -24, significand: 1)
    for (price, expense) in [(10, Decimal.zero), (10, fee), (11, fee), (11, 0)] {
      let rows = try InputParser.parse(content: """
      BUY 01/01/2024 F 1 8 0
      SELL 02/01/2024 F 1 \(price) \(expense)
      RESTRUCT 03/01/2024 F 3:1
      BUY 04/01/2024 F 1 30 1
      CAPRETURN 05/01/2024 F 1 1
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        let year = try XCTUnwrap(result.taxYearSummaries.first)
        let sale = try XCTUnwrap(year.disposals.first)
        // One third of (£30 + £1 fee - £1 return). The other two thirds join the original £8 pool.
        XCTAssertEqual(sale.rawAllowableCosts, 10 + expense)
        XCTAssertEqual(sale.rawGain, Decimal(price - 10) - expense)
        XCTAssertEqual(sale.bedAndBreakfastMatches.first?.cost, 10)
        XCTAssertEqual(year.totalGain, price == 11 && expense == 0 ? 1 : 0)
        XCTAssertEqual(year.totalLoss, price == 10 && expense > 0 ? 1 : 0)
        XCTAssertEqual(result.lossCarryForward, year.totalLoss)
        XCTAssertEqual(result.holdings["F"]?.quantity, 1)
        XCTAssertEqual(result.holdings["F"]?.costBasis, 28)
      }
    }
  }

  func testRepurchaseAfterSplitRestoresOnePooledUnitBeforeIncome() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 1 3 0
    SELL 02/02/2024 F 1 3 0
    SPLIT 03/02/2024 F 3
    BUY 04/02/2024 F 1 1 0
    ERI 05/02/2024 F 1
    SELL 15/04/2024 F 1 2 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let years = result.taxYearSummaries
      // The first sale draws two thirds from the pool. Its final third becomes one new unit.
      XCTAssertEqual(result.eriAdjustments.values.first?.eligibleUnits, 1)
      XCTAssertEqual(result.eriAdjustments.values.first?.amount, 1)
      XCTAssertEqual(years.flatMap(\.disposals).map(\.rawGain), [0, 0])
      XCTAssertEqual(years.map(\.reportedAllowableCosts), [3, 2])
      XCTAssertEqual(result.lossCarryForward, 0)
      XCTAssertEqual(result.holdings["F"]?.quantity, 0)
      XCTAssertEqual(result.holdings["F"]?.costBasis, 0)
    }
  }

  func testSharedRepurchaseLeavesTheReservedUnitsForTheirOwnDay() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 7 2 0
    SPOUSEOUT 02/01/2024 F 3
    SELL 03/01/2024 F 4 2 0
    RESTRUCT 04/01/2024 F 7:1
    BUY 05/01/2024 F 0.75 14 0
    BUY 05/01/2024 F 1.25 14 0
    SELL 05/01/2024 F 1 14 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      for input in [rows, Array(rows.reversed())] {
        let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
        XCTAssertEqual(result.taxYearSummaries.flatMap(\.disposals).map(\.rawGain), [0, 0])
        XCTAssertEqual(result.lossCarryForward, 0)
        XCTAssertEqual(result.holdings["F"]?.quantity, 1)
        XCTAssertEqual(result.holdings["F"]?.costBasis, 14)
        let transfer = try XCTUnwrap(result.spouseTransfersOut.first)
        XCTAssertEqual(transfer.costBasis, 6)
        let recipient = try InputParser.parse(content: transfer.recipientInput + "\nSELL 01/03/2024 F 3 2 0")
        let received = try CGTEngine.calculate(inputData: recipient, roundingMode: mode)
        XCTAssertEqual(received.taxYearSummaries.first?.disposals.first?.rawGain, 0)
        _ = try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                  transactions: result.transactions, assetEvents: result.assetEvents,
                                  holdings: result.holdings, spouseTransfersOut: result.spouseTransfersOut)
      }
    }
  }
}
