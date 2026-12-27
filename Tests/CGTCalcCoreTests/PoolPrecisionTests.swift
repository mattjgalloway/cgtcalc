@testable import CGTCalcCore
import XCTest

final class PoolPrecisionTests: XCTestCase {
  func testConsolidationDoesNotCreateALossOrChangeTransferCost() throws {
    for last in ["SELL 03/01/2024 F 2 30000 0", "SPOUSEOUT 03/01/2024 F 2"] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2024 F 10 10000 0
      RESTRUCT 02/01/2024 F 3:1
      \(last)
      RESTRUCT 04/01/2024 F 1:3
      SELL 05/01/2024 F 4 10000 0
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
        let year = try XCTUnwrap(result.taxYearSummaries.first)
        XCTAssertEqual(year.disposals.first?.rawAllowableCosts ?? 0, last.hasPrefix("SELL") ? 60000 : 40000)
        if last.hasPrefix("SPOUSEOUT") { XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 60000) }
        XCTAssertEqual(year.disposals.last?.rawAllowableCosts, 40000)
        XCTAssertTrue(year.disposals.allSatisfy { $0.rawGain == 0 })
        XCTAssertEqual(year.totalLoss, 0)
        XCTAssertEqual(year.totalGain, 0)
        XCTAssertEqual(result.holdings["F"]?.quantity, 0)
      }
    }
  }

  func testDrawBeforeConsolidationDoesNotDistortTheNextPrice() throws {
    for last in ["SELL 04/01/2024 F 2 30000 0", "SPOUSEOUT 04/01/2024 F 2"] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2024 F 10 10000 0
      SELL 02/01/2024 F 1 10000 0
      RESTRUCT 03/01/2024 F 3:1
      \(last)
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
        let year = try XCTUnwrap(result.taxYearSummaries.first)
        XCTAssertTrue(year.disposals.allSatisfy { $0.rawGain == 0 })
        XCTAssertEqual(year.totalLoss, 0)
        if last.hasPrefix("SPOUSEOUT") { XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 60000) }
        XCTAssertEqual(result.holdings["F"]?.quantity, 1)
        XCTAssertEqual(result.holdings["F"]?.costBasis, 30000)
      }
    }
  }

  func testReciprocalRestructuresRestoreLargeQuantityWithoutRelaxingOversells() throws {
    let text = """
    BUY 01/01/2024 F 4000000001 0.01 0
    RESTRUCT 02/01/2024 F 21:9
    RESTRUCT 03/01/2024 F 9:21
    """
    let holding = try CGTEngine.calculate(inputData: InputParser.parse(content: text))
    XCTAssertEqual(holding.holdings["F"]?.quantity, 4000000001)
    let sale = try InputParser.parse(content: text + "\nSELL 04/01/2024 F 4000000001 0.01 0")
    let result = try CGTEngine.calculate(inputData: sale)
    XCTAssertEqual(result.holdings["F"]?.quantity, 0)
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 0)
    let excess = try InputParser.parse(content: text + "\nSELL 04/01/2024 F 4000000001.00000001 0.01 0")
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: excess)) { error in
      guard case CalculationError.insufficientShares("F", _, let requested, let matched) = error else {
        return XCTFail("Expected an oversale after the inverse restructure, got \(error)")
      }
      XCTAssertEqual(requested, Decimal.parse("4000000001.00000001"))
      XCTAssertEqual(matched, 4000000001)
    }
  }

  func testToleratedReturnCannotMakeTheNextDrawNegative() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 3 1 1
    SELL 01/02/2024 F 1 2 0
    SELL 02/02/2024 F 1 2 0
    CAPRETURN 01/03/2024 F 1 1.3333333333333333333333335
    SELL 01/04/2024 F 0.6 1 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.last)
    XCTAssertGreaterThanOrEqual(sale.rawAllowableCosts, 0)
    _ = try CalculationResult(validating: result.taxYearSummaries, roundingMode: .perDisposal,
                              transactions: result.transactions, assetEvents: result.assetEvents)
  }

  func testDistributionPreservesProportionsAndGenuineTinyExpense() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 3 1 1
    SELL 01/02/2024 F 1 2 0
    SELL 02/02/2024 F 1 2 0
    DIVIDEND 01/03/2024 F 1 12
    SELL 01/04/2024 F 0.75 16 0.000000000000000000000001
    """)
    let sale = try XCTUnwrap(CGTEngine.calculate(inputData: rows).taxYearSummaries.first?.disposals.last)
    XCTAssertEqual(sale.rawAllowableCosts, Decimal.parse("10.000000000000000000000001"))
    XCTAssertEqual(sale.gain, 1)
  }

  func testNewDepositPreservesTheExactCostOfEarlierPartialDraws() throws {
    for february in ["SELL 01/02/2024 F 2 2 0", "SELL 01/02/2024 F 1 2 0\nSELL 02/02/2024 F 1 2 0"] {
      for march in ["SELL 20/03/2024 F 3 4 0", "SPOUSEOUT 20/03/2024 F 3"] {
        let input = try InputParser.parse(content: """
        BUY 01/01/2024 F 3 1 1
        \(february)
        BUY 15/03/2024 F 3 4 0
        \(march)
        """)
        for mode in [RoundingMode.perDisposal, .aggregate] {
          let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
          let year = try XCTUnwrap(result.taxYearSummaries.first)
          if march.hasPrefix("SELL") {
            let sale = try XCTUnwrap(year.disposals.last)
            // (4/3 + 12) × 3/4 = 10 regardless of how February was split.
            XCTAssertEqual(sale.rawAllowableCosts, 10)
            XCTAssertEqual(sale.rawGain, 2)
            XCTAssertEqual(sale.gain, 2)
          } else {
            XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 10)
          }
          let remaining = try XCTUnwrap(result.holdings["F"])
          let total = year.disposals.reduce(remaining.costBasis) { $0 + $1.rawAllowableCosts }
          XCTAssertEqual(total + (result.spouseTransfersOut.first?.costBasis ?? 0), 16)
        }
      }
    }
  }

  func testRestructureRetainsTinySources() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 0.0000000000000000000000001 10 0
    BUY 02/01/2024 A 0.9999999999999999999999999 10 0
    SPLIT 03/01/2024 A 2
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let holding = try XCTUnwrap(result.holdings["A"])
    let tiny = Decimal(sign: .plus, exponent: -25, significand: 2)
    XCTAssertEqual(holding.pool.map(\.quantity), [tiny, 2 - tiny])
    XCTAssertEqual(holding.quantity, 2)
  }

  func testConsolidatedPoolDrawIsIndependentOfSourceOrder() throws {
    for purchases in [[92, 44], [44, 92], [136]] {
      let buys = purchases.map { "BUY 01/01/2024 F \($0) 63 0" }.joined(separator: "\n")
      for last in [
        "SELL 03/03/2024 F 30 1071 0",
        "SPOUSEOUT 03/03/2024 F 30",
        "SELL 03/03/2024 F 10 1071 0\nSPOUSEOUT 03/03/2024 F 20"
      ] {
        let rows = try InputParser.parse(content: """
        \(buys)
        RESTRUCT 02/01/2024 F 17:1
        SELL 03/01/2024 F 6 1071 0
        BUY 02/03/2024 F 30 1071 0
        \(last)
        """)
        for mode in [RoundingMode.perDisposal, .aggregate] {
          let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
          let year = try XCTUnwrap(result.taxYearSummaries.first)
          XCTAssertEqual(year.totalGain, 0)
          XCTAssertEqual(year.totalLoss, 0)
          XCTAssertEqual(result.lossCarryForward, 0)
          let closing = try XCTUnwrap(result.holdings["F"])
          XCTAssertEqual(closing.quantity, 2)
          XCTAssertEqual(closing.costBasis, 2142)
          // Repeating source fractions need only reconcile. The live totals above must be exact.
          XCTAssertTrue(QuantityMaths.isReconciledMatch(
            requested: 2,
            matched: closing.pool.reduce(0) { $0 + $1.quantity }))
          XCTAssertEqual(closing.pool.reduce(0) { $0 + $1.cost }, 2142)
          for sale in year.disposals {
            XCTAssertEqual(sale.rawGain, 0)
            let units = sale.section104Matches.reduce(Decimal.zero) { $0 + $1.quantity }
            XCTAssertTrue(QuantityMaths.isReconciledMatch(requested: sale.sellTransaction.quantity, matched: units))
            XCTAssertEqual(sale.section104Matches.reduce(0) { $0 + $1.cost }, sale.rawProceeds)
          }
          _ = try CalculationResult(
            validating: result.taxYearSummaries,
            roundingMode: mode,
            transactions: result.transactions,
            assetEvents: result.assetEvents)
          if last.contains("SPOUSEOUT") {
            let transfer = try XCTUnwrap(result.spouseTransfersOut.first)
            let transferred = transfer.transaction.quantity
            XCTAssertEqual(transfer.costBasis, transferred * 1071)
            let recipient = try InputParser
              .parse(content: transfer.recipientInput + "\nSELL 05/03/2024 F \(transferred) 1071 0")
            let received = try CGTEngine.calculate(inputData: recipient, roundingMode: mode)
            XCTAssertEqual(received.lossCarryForward, 0)
          }
        }
      }
    }
  }
}
