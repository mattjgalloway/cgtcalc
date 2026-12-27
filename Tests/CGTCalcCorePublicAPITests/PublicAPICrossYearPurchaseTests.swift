import CGTCalcCore
import Foundation
import XCTest

final class PublicAPICrossYearPurchaseTests: XCTestCase {
  private func calculate(_ trades: String, repurchase: Transaction, mode: RoundingMode) throws -> TaxYearSummary {
    let rows = try InputParser.parse(content: "BUY 01/03/2024 A 3 1 0\n" + trades)
    let result = try CGTEngine.calculate(inputData: rows + [.transaction(repurchase)], roundingMode: mode)
    let year = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertEqual(year.disposals.flatMap(\.bedAndBreakfastMatches).map(\.buyTransaction.id), [repurchase.id])
    return year
  }

  func testIndependentYearsCannotExceedOneSharedPurchaseByATinyAmount() throws {
    let buy = try Transaction(type: .buy, date: DateParser.parse("05/05/2024"), asset: "A",
                              quantity: 1, price: 3, expenses: 0)
    let tiny = Decimal(sign: .plus, exponent: -24, significand: 1)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let first = try self.calculate("SELL 05/04/2024 A 0.5 10 0", repurchase: buy, mode: mode)
      for sold in [0.5 - tiny, 0.5, 0.5 + tiny] {
        let second = try self.calculate("SELL 06/04/2024 A \(sold) 10 0", repurchase: buy, mode: mode)
        let sale = try XCTUnwrap(second.disposals.first)
        XCTAssertEqual(sale.bedAndBreakfastMatches.first?.buyDateQuantity, sold)
        if sold > 0.5 {
          XCTAssertThrowsError(try CalculationResult(validating: [first, second], roundingMode: mode,
                                                     transactions: [], assetEvents: []))
          {
            XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentDisposal(sale.id))
          }
        } else {
          XCTAssertNoThrow(try CalculationResult(validating: [first, second], roundingMode: mode,
                                                 transactions: [], assetEvents: []))
        }
      }
    }
  }

  func testOverlappingPurchaseDaysOnlyShareTheCommonFill() throws {
    let date = try DateParser.parse("05/05/2024")
    let shared = Transaction(type: .buy, date: date, asset: "A", quantity: 2, price: 1, expenses: 0)
    func summary(_ sale: String, other: Decimal, mode: RoundingMode) throws -> TaxYearSummary {
      let rows = try InputParser.parse(content: "BUY 01/03/2024 A 10 1 0\n" + sale)
      let extra = Transaction(type: .buy, date: date, asset: "A", quantity: other, price: 1, expenses: 0)
      let result = try CGTEngine.calculate(inputData: rows + [.transaction(shared), .transaction(extra)],
                                           roundingMode: mode)
      return try XCTUnwrap(result.taxYearSummaries.first)
    }
    for mode in [RoundingMode.perDisposal, .aggregate] {
      // One third of a three-unit day and two thirds of a six-unit day
      // exactly use the shared two-unit purchase.
      let first = try summary("SELL 05/04/2024 A 1 10 0", other: 1, mode: mode)
      let second = try summary("SELL 06/04/2024 A 4 10 0", other: 4, mode: mode)
      XCTAssertNoThrow(try CalculationResult(validating: [first, second], roundingMode: mode,
                                             transactions: [shared], assetEvents: []))
      let excess = try summary("SELL 06/04/2024 A 5 10 0", other: 4, mode: mode)
      let sale = try XCTUnwrap(excess.disposals.first)
      XCTAssertThrowsError(try CalculationResult(validating: [first, excess], roundingMode: mode,
                                                 transactions: [shared], assetEvents: []))
      {
        XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentDisposal(sale.id))
      }
    }
  }

  func testConvertedDayCanCloseExactlyBeyondTheCheckedFractionRange() throws {
    // The two purchases sum to 20 billion units. A third of a unit is
    // identified first. Pricing that third separately per fill loses digits.
    let rows = try InputParser.parse(content: """
    BUY 01/03/2024 A 60000000000 1 0
    SELL 05/04/2024 A 1 5 0
    SELL 06/04/2024 A 59999999999 5 0
    UNSPLIT 07/04/2024 A 3
    BUY 05/05/2024 A 10000000000.0000000000000000000000001 1 0
    BUY 05/05/2024 A 9999999999.9999999999999999999999999 1 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let years = result.taxYearSummaries
      XCTAssertEqual(years.flatMap(\.disposals).map(\.bedAndBreakfastMatches.count), [2, 2])
      XCTAssertNoThrow(try CalculationResult(validating: years, roundingMode: mode, transactions: [], assetEvents: []))
    }
  }

  func testEngineThirdAndManualRemainderKeepTheirFinalDigit() throws {
    let buy = try Transaction(type: .buy, date: DateParser.parse("05/05/2024"), asset: "A",
                              quantity: 10000000, price: 0, expenses: 0)
    let first = try self.calculate("""
    SELL 05/04/2024 A 1 10 0
    RESTRUCT 06/04/2024 A 3:1
    """, repurchase: buy, mode: .perDisposal)
    // The first sale claims exactly one third. The two hand-built amounts
    // straddle the remaining balance even though Decimal addition loses the difference.
    for digit in [6, 7] {
      let amount = try XCTUnwrap(Decimal(string: "9999999.66666666666666666666666666\(digit)"))
      let sale = try Transaction(type: .sell, date: DateParser.parse("06/04/2024"), asset: "A",
                                 quantity: amount, price: 0, expenses: 0)
      let match = BedAndBreakfastMatch(buyTransaction: buy, quantity: amount, buyDateQuantity: amount,
                                       eventAdjustment: 0, cost: 0)
      let year = TaxYear(startYear: 2024)
      let disposal = Disposal(sellTransaction: sale, taxYear: year, gain: 0, section104Matches: [],
                              bedAndBreakfastMatches: [match])
      let second = TaxYearSummary(taxYear: year, disposals: [disposal], totalGain: 0, totalLoss: 0,
                                  netGain: 0, exemption: 3000, taxableGain: 0, lossCarryForward: 0)
      func assemble() throws -> CalculationResult {
        try CalculationResult(validating: [first, second], roundingMode: .perDisposal,
                              transactions: [buy], assetEvents: [])
      }
      if digit == 6 {
        XCTAssertNoThrow(try assemble())
      } else {
        XCTAssertThrowsError(try assemble()) {
          XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentDisposal(disposal.id))
        }
      }
    }
  }

  func testSharedConvertedPurchaseAndPoolReconcileAtTheOriginalDraw() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/03/2024 A 300000000 1 0
    SELL 05/04/2024 A 0.000000000001 15 0.000000000001
    SELL 06/04/2024 A 150000000 12.34 0.05
    RESTRUCT 07/04/2024 A 123:113
    BUY 13/04/2024 A 0.000123456789 7.32 0.03
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let sales = result.taxYearSummaries.flatMap(\.disposals)
      let purchase = try XCTUnwrap(result.transactions.last)
      XCTAssertEqual(sales.flatMap(\.bedAndBreakfastMatches).map(\.buyTransaction.id), [purchase.id, purchase.id])
      let last = try XCTUnwrap(sales.last)
      let rebuy = try XCTUnwrap(last.bedAndBreakfastMatches.first)
      let pool = try XCTUnwrap(last.section104Matches.first)
      // Identification subtracts the recurring conversion first. Reversing
      // that operation with the two Decimal rows can add a spurious tail.
      XCTAssertEqual(pool.quantity, 150000000 - rebuy.quantity)
      let checked = try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                          transactions: [], assetEvents: [])
      XCTAssertEqual(checked.taxYearSummaries.map(\.netGain), result.taxYearSummaries.map(\.netGain))
      XCTAssertEqual(checked.lossCarryForward, result.lossCarryForward)
    }
  }

  func testIndependentYearsCountOnlyTheSaleShareAfterConsolidation() throws {
    let buy = try Transaction(type: .buy, date: DateParser.parse("05/05/2024"), asset: "A",
                              quantity: 1, price: 3, expenses: 0)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let first = try self.calculate("""
      SELL 05/04/2024 A 1 10 0
      SPOUSEOUT 05/04/2024 A 2
      UNSPLIT 07/04/2024 A 3
      """, repurchase: buy, mode: mode)
      let second = try self.calculate("""
      SELL 06/04/2024 A 2 10 0
      UNSPLIT 07/04/2024 A 3
      """, repurchase: buy, mode: mode)
      // The taxable sales claim one third and two thirds of the £3 purchase.
      XCTAssertEqual(first.disposals.first?.rawAllowableCosts, 1)
      XCTAssertEqual(second.disposals.first?.rawAllowableCosts, 2)
      XCTAssertNoThrow(try CalculationResult(validating: [first, second], roundingMode: mode,
                                             transactions: [], assetEvents: []))
    }
  }
}
