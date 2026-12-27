@testable import CGTCalcCore
import XCTest

final class ExcessReportableIncomeTests: XCTestCase {
  func testUnrepresentableDistributionDateDoesNotScheduleIncome() {
    // A finite instant beyond the calendar range cannot advance by six months.
    let date = Date(timeIntervalSinceReferenceDate: 1e25)
    let event = AssetEvent(date: date, asset: "F", kind: .eri(perUnit: 1))
    var ledger = ERILedger()
    XCTAssertThrowsError(try ledger.record(event, perUnit: 1, units: UnitBalance(1))) {
      XCTAssertTrue($0 is ArithmeticRangeError)
    }
  }

  func testIncomeCannotBeSettledAgainstAnEmptyPool() throws {
    let event = AssetEvent(date: TestSupport.date("30/09/2024"), asset: "F", kind: .eri(perUnit: 2))
    var ledger = ERILedger()
    try ledger.record(event, perUnit: 2, units: UnitBalance(5))
    var pool = Section104Pool()
    XCTAssertThrowsError(try ledger.settle(through: nil, into: &pool)) {
      XCTAssertTrue($0 is ArithmeticRangeError)
    }
    XCTAssertNil(ledger.adjustments[event.id])
    XCTAssertEqual(pool.costBasis, 0)
  }

  func testSaleMatchedAcrossPeriodEndPreservesAllEligibleUnits() throws {
    let input = try InputParser.parse(content: """
    BUY 01/04/2024 FUND 100 10 0
    SELL 20/09/2024 FUND 40 15 0
    ERI 30/09/2024 FUND 1.00
    BUY 05/10/2024 FUND 40 14 0
    SELL 15/05/2025 FUND 100 15 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
      let sales = result.taxYearSummaries.flatMap(\.disposals)
      XCTAssertEqual(sales.map(\.rawGain), [40, 400])
      XCTAssertEqual(sales.map(\.rawAllowableCosts), [560, 1100])
      XCTAssertEqual(result.holdings["FUND"]?.costBasis, 0)
    }
  }

  func testPeriodEndSaleIncludesOnlyTheUnitsActuallyMatchedAcrossTheBoundary() throws {
    // 60 remain physically. Only the day-30 replacement can add 15 deemed units.
    for (purchaseDate, units) in [("30/10/2024", 75), ("31/10/2024", 60)] {
      let rows = """
      ERI 30/09/2024 F 2
      BUY 01/04/2024 F 100 10 0
      SELL 30/09/2024 F 40 15 0
      BUY \(purchaseDate) F 15 14 0
      """
      for text in [rows, rows.split(separator: "\n").reversed().joined(separator: "\n")] {
        let result = try CGTEngine.calculate(inputData: InputParser.parse(content: text))
        let credit = try XCTUnwrap(result.eriAdjustments.values.first)
        XCTAssertEqual(credit.eligibleUnits, Decimal(units))
        XCTAssertEqual(credit.amount, 2 * Decimal(units))
        XCTAssertEqual(result.holdings["F"]?.quantity, 75)
        XCTAssertEqual(result.holdings["F"]?.costBasis, units == 75 ? 900 : 930)
      }
    }
  }

  func testSameDayPurchaseAndReservedRebuyAreCountedOnlyOnce() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 100 10 0
    SELL 30/09/2024 F 40 15 0
    BUY 30/09/2024 F 10 12 0
    ERI 30/09/2024 F 1
    BUY 01/10/2024 F 20 14 0
    SELL 01/10/2024 F 15 15 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    // 70 owned, 5 bought back after satisfying the later date's own 15-unit sale.
    XCTAssertEqual(result.eriAdjustments.values.first?.eligibleUnits, 75)
    XCTAssertEqual(result.holdings["F"]?.costBasis, 825)
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.map(\.rawAllowableCosts), [440, 210])
  }

  func testCloseIncludesSameDayBuysAndExcludesFollowingDayBuys() throws {
    let rows = try InputParser.parse(content: """
    ERI 31/12/2024 F £0.50
    BUY 31/12/2024 F 10 10 0
    BUY 01/01/2025 F 20 20 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let credit = try XCTUnwrap(result.eriAdjustments.values.first)
    XCTAssertEqual(credit.eligibleUnits, 10)
    XCTAssertEqual(credit.distributionDate, TestSupport.date("30/06/2025"))
    XCTAssertEqual(credit.appliedDate, credit.distributionDate)
    XCTAssertEqual(credit.amount, 5)
    XCTAssertEqual(result.holdings["F"]?.costBasis, 505)
  }

  func testInterimPartialDrawAndFullExitUseEachPoundExactlyOnce() throws {
    for end in ["31/03/2025", "30/06/2025", "01/07/2025"] {
      let rows = try InputParser.parse(content: """
      BUY 01/01/2024 F 100 10 0
      ERI 31/12/2024 F 1
      SELL 01/03/2025 F 20 15 0
      SELL \(end) F 80 15 0
      BUY 01/09/2025 F 5 8 0
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        let credit = try XCTUnwrap(result.eriAdjustments.values.first)
        XCTAssertEqual(credit.appliedDate, TestSupport.date("01/03/2025"))
        XCTAssertTrue(TextReportFormatter().format(result).contains(
          "added to pool on 01/03/2025 (fund distribution date 30/06/2025)"))
        XCTAssertEqual(credit.amount, 100)
        let sales = result.taxYearSummaries.flatMap(\.disposals)
        XCTAssertEqual(sales.map(\.rawAllowableCosts), [220, 880])
        XCTAssertEqual(sales.map(\.rawGain), [80, 320])
        XCTAssertEqual(result.holdings["F"]?.costBasis, 40)
      }
    }
  }

  func testNoCreditOnAMatchedRebuyAfterPeriodEnd() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 100 10 0
    ERI 31/12/2024 F 1
    SELL 02/01/2025 F 30 15 0
    BUY 03/01/2025 F 30 14 0
    SELL 30/06/2025 F 100 15 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let sales = result.taxYearSummaries.flatMap(\.disposals)
    XCTAssertEqual(sales.map(\.rawGain), [30, 400])
    XCTAssertEqual(result.eriAdjustments.values.first?.appliedDate, TestSupport.date("30/06/2025"))
    XCTAssertEqual(result.holdings["F"]?.costBasis, 0)
  }

  func testPeriodEndRestructureAndLaterSplitUseTheCorrectUnits() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 F 10 10 0
    ERI 31/12/2024 F 3
    RESTRUCT 31/12/2024 F 3:1
    RESTRUCT 01/01/2025 F 1:3
    SPOUSEOUT 01/02/2025 F 5
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    // 10/3 eligible units at £3 recovers exactly £10, unchanged by the later split.
    XCTAssertEqual(result.eriAdjustments.values.first?.amount, 10)
    XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 55)
    XCTAssertEqual(result.holdings["F"]?.costBasis, 55)
  }

  func testIncomeDoesNotEndTheEqualisationPeriodOrLoosenVoucherChecks() throws {
    let text = """
    BUY 01/12/2024 F 10 10 0
    ERI 31/12/2024 F 1
    BUY 01/01/2025 F 2 10 0
    CAPRETURN 01/02/2025 F 12 3
    """
    let result = try CGTEngine.calculate(inputData: InputParser.parse(content: text))
    XCTAssertEqual(result.holdings["F"]?.costBasis, 127)
    let wrong = text.replacingOccurrences(of: "F 12 3", with: "F 2 3")
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: InputParser.parse(content: wrong))) {
      guard case CalculationError.invalidAssetEventAmount(_, _, .capitalReturn, 12, 2) = $0 else {
        return XCTFail("Expected the full Group II tranche")
      }
    }
  }

  func testMultipleAssetsAndPeriodsRemainIndependentOnRepeatRuns() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2023 A 10 10 0
    BUY 01/01/2023 B 15 8 0
    ERI 31/12/2023 A 1
    ERI 31/12/2023 B 2
    ERI 31/12/2024 A 0.5
    ERI 31/12/2024 B 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let session = try CalculationSession(transactions: result.transactions, calculationEvents: result.assetEvents)
    for _ in 0 ..< 2 {
      let output = try session.run()
      XCTAssertEqual(output.eriAdjustments.count, 4)
      XCTAssertEqual(output.holdings["A"]?.costBasis, 115)
      XCTAssertEqual(output.holdings["B"]?.costBasis, 150)
    }
  }

  func testRepeatingIncomeCreditsResolveBeforeFullExitOrTransfer() throws {
    for sale in ["SELL 01/07/2023 F 1 2 0", "SPOUSEOUT 01/07/2023 F 1"] {
      let rows = try InputParser.parse(content: """
      BUY 01/01/2020 F 1 1 0
      RESTRUCT 02/01/2020 F 3:1
      ERI 30/09/2020 F 1
      ERI 30/09/2021 F 2
      RESTRUCT 01/01/2023 F 1:3
      \(sale)
      """)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        if sale.hasPrefix("SELL") {
          XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 0)
          XCTAssertEqual(result.taxYearSummaries.first?.reportedAllowableCosts, 2)
        } else {
          XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 2)
        }
      }
    }
  }

  func testIncomeCombinesWithTheRemainderOfAnEarlierPoolDraw() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2020 F 3 10 2
    SELL 03/02/2020 F 2 20 0
    RESTRUCT 04/02/2020 F 3:1
    ERI 30/09/2020 F 1
    RESTRUCT 01/01/2023 F 1:3
    SELL 01/07/2023 F 1 11 0
    """)
    // £32/3 remaining cost + £1/3 ERI.
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      XCTAssertEqual(result.taxYearSummaries.last?.disposals.first?.rawAllowableCosts, 11)
      XCTAssertEqual(result.taxYearSummaries.last?.disposals.first?.rawGain, 0)
      XCTAssertEqual(result.lossCarryForward, 0)
    }
  }

  func testFullPeriodEndExitWithAndWithoutReacquisition() throws {
    for (day, eligible) in [("30/10/2024", 10), ("31/10/2024", 0)] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2024 F 10 10 0
      SELL 30/09/2024 F 10 14 0
      ERI 30/09/2024 F 2
      BUY \(day) F 10 11 0
      """)
      let result = try CGTEngine.calculate(inputData: input)
      XCTAssertEqual(result.eriAdjustments.values.first?.eligibleUnits, Decimal(eligible))
      XCTAssertEqual(result.holdings["F"]?.costBasis, eligible > 0 ? 120 : 110)
    }
  }

  func testInterimPurchasesDoNotEarnPastIncome() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 100 10 0
    ERI 31/12/2024 F 1
    BUY 01/01/2025 F 100 12 0
    SELL 01/02/2025 F 50 14 0
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.eriAdjustments.values.first?.amount, 100)
    // £2300 pooled cost at the disposal. The sale consumes one quarter.
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawAllowableCosts, 575)
    XCTAssertEqual(result.holdings["F"]?.costBasis, 1725)
  }

  func testPartialDrawLeavesExactlyRepresentableIncomeInThePool() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 F 17 1 0
    RESTRUCT 04/02/2020 F 13:1
    ERI 30/09/2020 F 1
    RESTRUCT 01/01/2023 F 1:13
    SELL 01/07/2023 F 4 5 0
    SELL 01/07/2024 F 13 2 12
    """)
    // Each remaining unit costs £14/13. The last 13 cost £14 before the £12 fee.
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
      let last = try XCTUnwrap(result.taxYearSummaries.last?.disposals.first)
      XCTAssertEqual(last.rawAllowableCosts, 26)
      XCTAssertEqual(last.rawGain, 0)
      XCTAssertEqual(result.lossCarryForward, 0)
    }
  }

  func testMatchCannotSkipAnEntireReportingPeriod() throws {
    let rows = """
    BUY 01/01/2024 F 100 10 0
    SELL 30/06/2024 F 40 15 0
    ERI 30/06/2024 F 1
    BUY 01/07/2024 F 15 14 0
    ERI 10/07/2024 F 2
    BUY 11/07/2024 F 25 14 0
    """
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: InputParser.parse(content: rows))) {
      XCTAssertTrue($0.localizedDescription.contains("multiple reporting period ends"))
    }
    // The first 15 units qualify either way. The final 25 must also be
    // repurchased by the last day of the immediately following period.
    let within = rows.replacingOccurrences(of: "11/07", with: "10/07")
    let result = try CGTEngine.calculate(inputData: InputParser.parse(content: within))
    XCTAssertEqual(result.eriAdjustments.values.map(\.amount).sorted(), [100, 200])
    XCTAssertEqual(result.holdings["F"]?.costBasis, 1300)
  }

  func testPeriodEndDoesNotBlockEqualisationOnAMatchedPurchase() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 1 10 0
    SELL 01/02/2024 F 1 15 0
    BUY 02/02/2024 F 1 12 0
    ERI 29/02/2024 F 2
    CAPRETURN 01/03/2024 F 1 1
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawAllowableCosts, 11)
    XCTAssertEqual(result.holdings["F"]?.costBasis, 12)
    XCTAssertTrue(TextReportFormatter().format(result).contains("on 1 eligible unit, £2 added"))
  }

  func testRepeatingUnitsAndCreditUseWorkingPrecisionInReports() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 1 10 0
    RESTRUCT 01/02/2024 F 3:1
    ERI 30/06/2024 F 1
    """)
    let result = try CGTEngine.calculate(inputData: input)
    let report = TextReportFormatter().format(result)
    XCTAssertTrue(report.contains("£1 per unit on 0.33333333 eligible units, £0.33333 added"))
    XCTAssertGreaterThan(try XCTUnwrap(result.eriAdjustments.values.first?.amount), Decimal(33333) / 100000)
  }

  func testRateOutsideFractionRangeUsesDecimalAndRejectsOutOfRangeProducts() throws {
    let small = "0." + String(repeating: "0", count: 69) + "1"
    let large = "1" + String(repeating: "0", count: 80)
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 0.01 0 0
    ERI 31/12/2024 F \(small)
    """)
    let result = try CGTEngine.calculate(inputData: input)
    let expected = Decimal(sign: .plus, exponent: -72, significand: 1)
    XCTAssertEqual(result.eriAdjustments.values.first?.amount, expected)
    XCTAssertEqual(result.holdings["F"]?.costBasis, expected)

    for value in [small, large] {
      let outside = try InputParser.parse(content: """
      BUY 01/01/2024 F \(value) 0 0
      ERI 31/12/2024 F \(value)
      """)
      XCTAssertThrowsError(try CGTEngine.calculate(inputData: outside)) {
        XCTAssertTrue($0 is ArithmeticRangeError)
      }
    }
  }

  func testDuplicateRatesAndInvalidInputsFail() throws {
    for text in [
      "ERI 30/09/2024 F",
      "ERI 30/09/2024 F 100 1",
      "ERI 30/09/2024 F -1",
      "ERI 30/09/2024 F NaN",
      "ERI 31/09/2024 F 1",
      "ERI 30/09/2024 F 1e-4"
    ] {
      XCTAssertThrowsError(try InputParser.parse(content: text))
    }
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 10 5 0
    ERI 31/12/2024 F 1
    ERI 31/12/2024 F 2
    """)
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) {
      XCTAssertTrue($0.localizedDescription.contains("reporting period end must be unique"))
    }
  }
}
