import CGTCalcCore
import Foundation
import XCTest

final class PublicAPIOutboundAllocationTests: XCTestCase {
  private func checkReassembly(_ result: CalculationResult, mode: RoundingMode,
                               file: StaticString = #filePath, line: UInt = #line) throws
  {
    XCTAssertEqual(result.roundingMode, mode, file: file, line: line)
    let checked = try CalculationResult(
      validating: result.taxYearSummaries, roundingMode: mode,
      transactions: result.transactions, assetEvents: result.assetEvents,
      holdings: result.holdings, spouseTransfersOut: result.spouseTransfersOut)
    XCTAssertEqual(checked.lossCarryForward, result.lossCarryForward, file: file, line: line)
    XCTAssertEqual(checked.spouseTransfersOut.map(\.id), result.spouseTransfersOut.map(\.id), file: file, line: line)
  }

  func testMixedDayRetainsAnExactCumulativeTransferEndpoint() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 6 0 1
    SELL 01/05/2024 A 1 1 0
    SPOUSEOUT 01/05/2024 A 2
    SPOUSEOUT 01/05/2024 A 3
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      let transfer = try XCTUnwrap(result.spouseTransfersOut.first { $0.transaction.quantity == 2 })
      XCTAssertEqual(sale.rawAllowableCosts + transfer.costBasis, 0.5)
      XCTAssertEqual(result.spouseTransfersOut.first { $0.transaction.quantity == 3 }?.costBasis, 0.5)
    }
  }

  func testSplittingATinyTransferPreservesSaleAndRecipientBasis() throws {
    let tiny = Decimal(sign: .plus, exponent: -25, significand: 1)
    let input = """
    BUY 01/01/2024 A 3 1 2
    SELL 01/05/2024 A \(3 - tiny) 1 0
    """
    for mode in [RoundingMode.perDisposal, .aggregate] {
      func calculate(_ amounts: [Decimal]) throws -> CalculationResult {
        let rows = input + amounts.map { "\nSPOUSEOUT 01/05/2024 A \($0)" }.joined()
        return try CGTEngine.calculate(inputData: InputParser.parse(content: rows), roundingMode: mode)
      }
      let single = try calculate([tiny])
      let basis = try XCTUnwrap(single.spouseTransfersOut.first?.costBasis)
      let split = try calculate([tiny / 2, tiny / 2])
      let sale = try XCTUnwrap(split.taxYearSummaries.first?.disposals.first)
      XCTAssertEqual(sale.rawGain, single.taxYearSummaries.first?.disposals.first?.rawGain)
      XCTAssertEqual(split.lossCarryForward, single.lossCarryForward)
      XCTAssertEqual(sale.rawAllowableCosts + basis, 5)
      XCTAssertEqual(split.spouseTransfersOut.count, 2)
      XCTAssertTrue(split.spouseTransfersOut.allSatisfy { $0.costBasis > 0 })
      XCTAssertEqual(split.spouseTransfersOut.reduce(0) { $0 + $1.costBasis }, basis)

      let marker = "Recipient input: "
      let lines = TextReportFormatter().format(split).split(separator: "\n")
        .filter { $0.contains(marker) }.compactMap { $0.components(separatedBy: marker).last }
      XCTAssertEqual(lines.count, 2)
      let rows = try InputParser.parse(content: lines.joined(separator: "\n"))
      let received = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      XCTAssertEqual(received.holdings["A"]?.quantity, tiny)
      XCTAssertEqual(received.holdings["A"]?.costBasis, basis)
    }
  }

  func testRecurringMixedSalePreservesAnExactReductionOnAnotherPurchaseDay() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 3 1 0
    SELL 01/05/2024 A 1 2 0
    SPOUSEOUT 01/05/2024 A 2
    BUY 02/05/2024 A 2 2 0
    CAPRETURN 03/05/2024 A 2 1
    BUY 04/05/2024 A 1 2 0
    CAPRETURN 05/05/2024 A 1 1.5
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      let matches = sale.bedAndBreakfastMatches
      XCTAssertEqual(matches.last?.eventAdjustment, -0.5)
      let transfer = try XCTUnwrap(result.spouseTransfersOut.first)
      XCTAssertEqual(sale.rawAllowableCosts + transfer.costBasis, 3.5)
      XCTAssertEqual(sale.rawAllowableCosts, matches.reduce(0) { $0 + $1.cost })
    }
  }

  func testEqualisationReconcilesNetCostsAndReductionsAcrossTinyFills() throws {
    let tiny = Decimal(sign: .plus, exponent: -25, significand: 1)
    // A tiny return, a tiny remaining basis and a tiny source within an exact £1 total.
    let cases: [(first: Decimal, second: Decimal, voucher: Decimal, net: Decimal)] = [
      (tiny * 100000, 1, tiny * 100000, 1),
      // The inverse case needs an independent voucher split after the net cost reconciles.
      (tiny * 100000, 1, 1, tiny * 100000),
      (tiny * 9, 1 - tiny * 8, 1, tiny),
      (tiny, 1 - tiny, 0.5, 0.5)
    ]
    for item in cases {
      for mixed in [false, true] {
        let sold: Decimal = mixed ? 1 : 2
        let input = """
        BUY 01/01/2024 A 2 1 0
        SELL 01/05/2024 A \(sold) \(item.net / 2) 0
        \(mixed ? "SPOUSEOUT 01/05/2024 A 1" : "")
        BUY 02/05/2024 A 1 \(item.first) 0
        BUY 02/05/2024 A 1 \(item.second) 0
        CAPRETURN 03/05/2024 A 2 \(item.voucher)
        """
        for mode in [RoundingMode.perDisposal, .aggregate] {
          for order in [input, input.split(separator: "\n").reversed().joined(separator: "\n")] {
            let result = try CGTEngine.calculate(inputData: InputParser.parse(content: order), roundingMode: mode)
            let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
            let matches = sale.bedAndBreakfastMatches
            XCTAssertTrue(matches.allSatisfy { $0.cost > 0 && $0.eventAdjustment <= 0 })
            XCTAssertTrue(matches.allSatisfy { -$0.eventAdjustment <= $0.buyTransaction.totalCost })
            XCTAssertEqual(matches.reduce(0) { $0 + $1.cost }, sold * item.net / 2)
            XCTAssertEqual(matches.reduce(0) { $0 + $1.eventAdjustment }, -sold * item.voucher / 2)
            XCTAssertEqual(sale.rawAllowableCosts + (result.spouseTransfersOut.first?.costBasis ?? 0), item.net)
            XCTAssertEqual(result.holdings["A"]?.costBasis, 2)
            XCTAssertEqual(sale.rawGain, 0)
            XCTAssertEqual(result.lossCarryForward, 0)
            try self.checkReassembly(result, mode: mode)
          }
        }
      }
    }
  }

  func testOneSaleCombinesThreeRecurringPurchaseSharesWithoutCreatingALoss() throws {
    let tiny = Decimal(sign: .plus, exponent: -24, significand: 1)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      for closing in [true, false] {
        for expense in [Decimal.zero, 1, 1 + tiny, 1 - tiny] {
          // Each acquisition day costs £32. Two units are reserved or deposited.
          let input = """
          BUY 01/01/2024 A 3 2 0
          SELL 01/05/2024 A 3 11 \(expense)
          BUY 02/05/2024 A 3 10 2
          SPOUSEOUT 02/05/2024 A 2
          BUY 03/05/2024 A 3 10 2
          SPOUSEOUT 03/05/2024 A 2
          BUY 04/05/2024 A 1 10 0
          BUY 04/05/2024 A 2 10 2
          \(closing ? "SPOUSEOUT 04/05/2024 A 2" : "")
          """
          let rows = try InputParser.parse(content: input)
          let zeroReturn = try InputParser.parse(content: "CAPRETURN 05/05/2024 A \(closing ? 3 : 5) 0")
          for order in [rows, Array(rows.reversed()), rows + zeroReturn] {
            let result = try CGTEngine.calculate(inputData: order, roundingMode: mode)
            let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
            XCTAssertEqual(sale.rawGain, 1 - expense)
            XCTAssertEqual(sale.gain, expense == 0 ? 1 : expense > 1 ? -1 : 0)
            XCTAssertEqual(sale.rawAllowableCosts, 32 + expense)
            XCTAssertEqual(result.lossCarryForward, expense > 1 ? 1 : 0)
            let matches = sale.bedAndBreakfastMatches
            XCTAssertEqual(matches.reduce(0) { $0 + $1.cost }, 32)
            for transfer in result.spouseTransfersOut {
              let sameDate = matches.filter { $0.buyTransaction.date == transfer.transaction.date }
              XCTAssertEqual(sameDate.reduce(transfer.costBasis) { $0 + $1.cost }, 32)
            }
            let holding = try XCTUnwrap(result.holdings["A"])
            XCTAssertEqual(holding.quantity, closing ? 3 : 5)
            let transfers = result.spouseTransfersOut.reduce(Decimal.zero) { $0 + $1.costBasis }
            XCTAssertEqual(transfers + holding.costBasis, 70)
            try self.checkReassembly(result, mode: mode)
          }
        }
      }
    }
  }

  func testMixedOutboundsPreserveRealSmallMatchesWithoutInventingARestructure() throws {
    for (first, second, last) in [
      ("1", "1", "1"),
      ("0.9999999999999999999999999", "0.0000000000000000000000001", "2")
    ] {
      for date in ["01/05/2024", "01/01/2024"] {
        let text = """
        BUY \(date) A \(first) 1 0
        BUY 02/05/2024 A \(second) 1 0
        BUY 03/05/2024 A \(last) 1 0
        SELL 01/05/2024 A 1 1 0
        SPOUSEOUT 01/05/2024 A 2
        """
        for order in [text, text.split(separator: "\n").reversed().joined(separator: "\n")] {
          for mode in [RoundingMode.perDisposal, .aggregate] {
            let result = try CGTEngine.calculate(inputData: InputParser.parse(content: order), roundingMode: mode)
            let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
            let matches = sale.bedAndBreakfastMatches
            let expectedDates = date == "01/05/2024"
              ? ["01/05/2024", "02/05/2024", "03/05/2024"]
              : ["02/05/2024", "03/05/2024"]
            XCTAssertEqual(matches.map { DateParser.format($0.buyTransaction.date) }, expectedDates)
            XCTAssertTrue(matches.allSatisfy { $0.quantity == $0.buyDateQuantity && $0.quantity > 0 })
            XCTAssertTrue(matches.allSatisfy { $0.cost > 0 })
            XCTAssertFalse(TextReportFormatter().format(result).contains("restructure multiplier"))
            XCTAssertEqual(sale.rawGain, 0)
            XCTAssertEqual(result.lossCarryForward, 0)
            XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 2)
            XCTAssertEqual(result.holdings["A"]?.quantity, 0)
            try self.checkReassembly(result, mode: mode)
          }
        }
      }
    }
  }

  func testSaleDoesNotExceedCapacityOfASmallPurchase() throws {
    let rows = try InputParser.parse(content: """
    SELL 01/05/2024 A 1.7 1 0
    SPOUSEOUT 01/05/2024 A 0.3
    BUY 02/05/2024 A 0.0000000000000000000000006 1 0
    BUY 03/05/2024 A 1.9999999999999999999999994 1 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      let tiny = Decimal(sign: .plus, exponent: -26, significand: 51)
      XCTAssertEqual(sale.bedAndBreakfastMatches.first?.buyDateQuantity, tiny)
      XCTAssertEqual(sale.bedAndBreakfastMatches.first?.cost, tiny)
      XCTAssertEqual(sale.rawGain, 0)
      try self.checkReassembly(result, mode: mode)
    }
  }

  func testSmallTransferRetainsItsCostAndRoundTripsThroughTheRecipientInput() throws {
    for coefficient in [1, 14, 16] {
      let tiny = Decimal(sign: .plus, exponent: -25, significand: Decimal(coefficient))
      let rows = try InputParser.parse(content: """
      BUY 01/01/2024 A 1 1 0
      SELL 01/05/2024 A \(1 - tiny) 1 0
      SPOUSEOUT 01/05/2024 A \(tiny)
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 0)
        XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, tiny)
        let report = TextReportFormatter().format(result)
        let marker = "Recipient input: "
        let line = try XCTUnwrap(report.split(separator: "\n").first { $0.contains(marker) })
        let input = try XCTUnwrap(line.components(separatedBy: marker).last)
        let recipientRows = try InputParser.parse(content: input + "\nSELL 03/05/2024 A \(tiny) 1 0")
        let received = try CGTEngine.calculate(inputData: recipientRows, roundingMode: mode)
        XCTAssertEqual(received.taxYearSummaries.first?.disposals.first?.rawGain, 0)
      }
    }
  }

  func testRecurringDrawIsDividedOnTheOriginalPoolRatio() throws {
    for transfers in [
      "SPOUSEOUT 01/05/2024 A 1",
      "SPOUSEOUT 01/05/2024 A 0.00000000000000000000000001\nSPOUSEOUT 01/05/2024 A 0.99999999999999999999999999"
    ] {
      let rows = try InputParser.parse(content: """
      BUY 01/01/2024 A 6 1 4
      SELL 01/05/2024 A 3 2 1
      \(transfers)
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
        // The pool debit is £20/3. The sale receives £5 and pays £1 expenses.
        XCTAssertEqual(sale.rawGain, 0)
        XCTAssertEqual(sale.section104Matches.first?.cost, 5)
        XCTAssertEqual(result.lossCarryForward, 0)
        let remaining = try XCTUnwrap(result.holdings["A"]?.costBasis)
        XCTAssertTrue(result.spouseTransfersOut.allSatisfy { $0.costBasis > 0 })
        let transferred = result.spouseTransfersOut.reduce(Decimal.zero) { $0 + $1.costBasis }
        XCTAssertEqual(remaining + transferred + 5, 10)
      }
    }
  }

  func testSmallRestructuredPurchaseRetainsItsConversionRatio() throws {
    let rows = try InputParser.parse(content: """
    SELL 01/05/2024 A 1.7 1 0
    SPOUSEOUT 01/05/2024 A 0.3
    SPLIT 02/05/2024 A 2
    BUY 03/05/2024 A 0.0000000000000000000000028 1 0
    BUY 04/05/2024 A 3.9999999999999999999999972 1 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let sale = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    XCTAssertEqual(sale.bedAndBreakfastMatches.map(\.restructureMultiplier), [2, 2])
  }

  func testFullyEqualisedSourceStaysFreeWhenDividingSaleAndTransfer() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 2 3 0
    SELL 01/05/2024 A 1 0 0
    SPOUSEOUT 01/05/2024 A 1
    BUY 02/05/2024 A 2 10 0
    CAPRETURN 03/05/2024 A 2 20
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let match = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first?.bedAndBreakfastMatches.first)
    XCTAssertEqual(match.eventAdjustment, -10)
    XCTAssertEqual(match.cost, 0)
    XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 0)
    XCTAssertEqual(result.holdings["A"]?.costBasis, 6)
  }

  func testRealRestructureAndExpenseSurviveMixedAllocation() throws {
    let rows = try InputParser.parse(content: """
    SELL 01/05/2024 A 1 10 0.000000000000000000000001
    SPOUSEOUT 01/05/2024 A 2
    SPLIT 02/05/2024 A 3
    BUY 03/05/2024 A 9 3 3
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let year = try XCTUnwrap(result.taxYearSummaries.first)
      let sale = try XCTUnwrap(year.disposals.first)
      XCTAssertEqual(sale.bedAndBreakfastMatches.first?.quantity, 1)
      XCTAssertEqual(sale.bedAndBreakfastMatches.first?.buyDateQuantity, 3)
      XCTAssertEqual(sale.rawGain, Decimal(sign: .minus, exponent: -24, significand: 1))
      XCTAssertEqual(year.totalLoss, 1)
      XCTAssertEqual(result.lossCarryForward, 1)
      XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 20)
      XCTAssertTrue(TextReportFormatter().format(result).contains("restructure multiplier 3"))
    }
  }
}
