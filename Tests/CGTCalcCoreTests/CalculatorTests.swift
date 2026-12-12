@testable import CGTCalcCore
import XCTest

/// Engine-level smoke tests. Detailed rule behavior lives in focused unit-test files.
final class CalculatorTests: XCTestCase {
  func testSameDateDividendUpliftPrecedesCapitalReturnRegardlessOfInputOrder() throws {
    let prefix = """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 1 0
    """
    let eventRows = [
      "DIVIDEND 31/12/2020 TEST 200 100",
      "CAPRETURN 31/12/2020 TEST 100 150"
    ]

    for rows in [eventRows, Array(eventRows.reversed())] {
      let input = try InputParser.parse(content: prefix + "\n" + rows.joined(separator: "\n"))
      let result = try CGTEngine.calculate(inputData: input)

      XCTAssertEqual(result.holdings["TEST"]?.quantity, 200)
      XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1050)
    }
  }

  func testSameDateDividendUpliftPrecedesCapitalReturnForMatchedRebuyRegardlessOfInputOrder() throws {
    let prefix = """
    BUY 01/01/2020 TEST 100 10 0
    SELL 01/06/2020 TEST 100 20 0
    BUY 10/06/2020 TEST 100 1 0
    """
    let eventRows = [
      "DIVIDEND 31/12/2020 TEST 100 100",
      "CAPRETURN 31/12/2020 TEST 100 150"
    ]

    for rows in [eventRows, Array(eventRows.reversed())] {
      let input = try InputParser.parse(content: prefix + "\n" + rows.joined(separator: "\n"))
      let result = try CGTEngine.calculate(inputData: input)
      let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

      XCTAssertEqual(disposal.rawAllowableCosts, 0)
      XCTAssertEqual(disposal.rawGain, 2000)
      XCTAssertEqual(result.holdings["TEST"]?.quantity, 100)
      XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1050)
    }
  }

  func testSameDateTransactionPermutationsProduceIdenticalEconomics() throws {
    let rows = [
      "BUY 01/06/2020 TEST 30 2 3",
      "BUY 01/06/2020 TEST 70 4 7",
      "SELL 01/06/2020 TEST 50 10 0",
      "SPOUSEOUT 01/06/2020 TEST 10"
    ]

    for permutation in self.permutations(of: rows) {
      let input = try InputParser.parse(content: permutation.joined(separator: "\n"))
      let result = try CGTEngine.calculate(inputData: input)
      let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      let spouseTransfer = try XCTUnwrap(result.spouseTransfersOut.first)

      XCTAssertEqual(disposal.rawProceeds, 500)
      XCTAssertEqual(disposal.rawAllowableCosts, 175)
      XCTAssertEqual(disposal.rawGain, 325)
      XCTAssertEqual(spouseTransfer.costBasis, 35)
      XCTAssertEqual(result.holdings["TEST"]?.quantity, 40)
      XCTAssertEqual(result.holdings["TEST"]?.costBasis, 140)
      XCTAssertEqual(disposal.bedAndBreakfastMatches.reduce(0) { $0 + $1.quantity }, 50)
      XCTAssertEqual(disposal.bedAndBreakfastMatches.reduce(0) { $0 + $1.cost }, 175)
    }
  }

  func testSameDateSpouseInAndSellAreOrderIndependentWithoutSourceOrder() throws {
    for transactions in [
      [TestSupport.spouseIn("01/06/2020", "TEST", 10, 3), TestSupport.sell("01/06/2020", "TEST", 10, 5, 0)],
      [TestSupport.sell("01/06/2020", "TEST", 10, 5, 0), TestSupport.spouseIn("01/06/2020", "TEST", 10, 3)]
    ] {
      let result = try CGTEngine.calculate(transactions: transactions, assetEvents: [])
      let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

      XCTAssertEqual(disposal.rawAllowableCosts, 30)
      XCTAssertEqual(disposal.rawGain, 20)
      XCTAssertEqual(result.holdings["TEST"]?.quantity, 0)
    }
  }

  func testSameDateDistributionOrderIsIndependentOfPublicAPIArrayOrderAndUUIDs() throws {
    let transactions = [
      TestSupport.buy("01/01/2020", "TEST", 100, 10, 0),
      TestSupport.buy("01/07/2020", "TEST", 100, 1, 0)
    ]

    for capitalReturnFirst in [false, true] {
      let dividend = TestSupport.dividend("31/12/2020", "TEST", 200, 100)
      let capitalReturn = TestSupport.capReturn("31/12/2020", "TEST", 100, 150)
      let reset = TestSupport.dividend("30/06/2020", "TEST", 100, 0)
      let events = capitalReturnFirst ? [capitalReturn, reset, dividend] : [reset, dividend, capitalReturn]
      let result = try CGTEngine.calculate(transactions: transactions, assetEvents: events)

      XCTAssertEqual(result.holdings["TEST"]?.quantity, 200)
      XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1050)
    }
  }

  func testSameDateRestructureAndOutboundUsePostRestructureBasisRegardlessOfInputOrder() throws {
    let rows = [
      "UNSPLIT 01/06/2020 TEST 2",
      "SELL 01/06/2020 TEST 20 30 0"
    ]

    for sameDateRows in [rows, Array(rows.reversed())] {
      let content = (["BUY 01/01/2020 TEST 100 10 0"] + sameDateRows).joined(separator: "\n")
      let result = try CGTEngine.calculate(inputData: InputParser.parse(content: content))
      let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

      XCTAssertEqual(disposal.rawAllowableCosts, 400)
      XCTAssertEqual(disposal.rawGain, 200)
      XCTAssertEqual(result.holdings["TEST"]?.quantity, 30)
      XCTAssertEqual(result.holdings["TEST"]?.costBasis, 600)
    }
  }

  func testSplitDistributionRowsHaveSameEconomicsAsAggregatedRows() throws {
    let transactions = [
      TestSupport.buy("01/01/2020", "TEST", 100, 10, 0),
      TestSupport.buy("01/07/2020", "TEST", 100, 1, 0)
    ]
    let reset = TestSupport.dividend("30/06/2020", "TEST", 100, 0)
    let splitEvents = [
      reset,
      TestSupport.dividend("31/12/2020", "TEST", 50, 25),
      TestSupport.capReturn("31/12/2020", "TEST", 40, 60),
      TestSupport.dividend("31/12/2020", "TEST", 150, 75),
      TestSupport.capReturn("31/12/2020", "TEST", 60, 90)
    ]
    let aggregatedEvents = [
      reset,
      TestSupport.capReturn("31/12/2020", "TEST", 100, 150),
      TestSupport.dividend("31/12/2020", "TEST", 200, 100)
    ]

    let splitResult = try CGTEngine.calculate(transactions: transactions, assetEvents: splitEvents)
    let aggregatedResult = try CGTEngine.calculate(transactions: transactions, assetEvents: aggregatedEvents)

    XCTAssertEqual(splitResult.holdings["TEST"]?.quantity, aggregatedResult.holdings["TEST"]?.quantity)
    XCTAssertEqual(splitResult.holdings["TEST"]?.costBasis, aggregatedResult.holdings["TEST"]?.costBasis)
  }

  private func permutations<T>(of values: [T]) -> [[T]] {
    guard values.count > 1 else { return [values] }
    return values.indices.flatMap { index in
      var remainder = values
      let value = remainder.remove(at: index)
      return self.permutations(of: remainder).map { [value] + $0 }
    }
  }

  func testSharedRebuyCostIncludingExpensesIsConservedAcrossDisposals() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 3 1 0
    SELL 01/06/2020 TEST 1 100 0
    SELL 02/06/2020 TEST 1 100 0
    SELL 03/06/2020 TEST 1 100 0
    BUY 10/06/2020 TEST 3 30 10
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let matchedCosts = result.taxYearSummaries
      .flatMap(\.disposals)
      .flatMap(\.bedAndBreakfastMatches)
      .reduce(Decimal(0)) { $0 + $1.cost }

    XCTAssertEqual(matchedCosts, 100)
  }

  func testExactTotalCostSpouseHandoffPreservesRecipientBasis() throws {
    let transferorInput = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100000000 0.123456789 0
    SPOUSEOUT 01/06/2020 TEST 100000000
    """)
    let transferorResult = try CGTEngine.calculate(inputData: transferorInput)
    let transfer = try XCTUnwrap(transferorResult.spouseTransfersOut.first)

    XCTAssertEqual(transfer.costBasis, Decimal.parse("12345678.9"))
    XCTAssertTrue(TextReportFormatter().format(transferorResult).contains(
      "Recipient input: SPOUSEIN 01/06/2020 TEST 100000000 TOTALCOST 12345678.9"))

    let recipientInput = try InputParser.parse(content: """
    SPOUSEIN 01/06/2020 TEST 100000000 TOTALCOST 12345678.9
    SELL 01/07/2020 TEST 100000000 0.2 0
    """)
    let recipientResult = try CGTEngine.calculate(inputData: recipientInput)
    let disposal = try XCTUnwrap(recipientResult.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(disposal.rawAllowableCosts, transfer.costBasis)
    XCTAssertEqual(disposal.rawGain, Decimal.parse("7654321.1"))
    XCTAssertEqual(disposal.gain, 7654321)
  }

  func testMultipleExactTotalCostSpouseInsEnterSection104WithoutRateConversion() throws {
    let input = try InputParser.parse(content: """
    SPOUSEIN 01/01/2020 TEST 3 TOTALCOST 10
    SPOUSEIN 01/02/2020 TEST 7 TOTALCOST 20
    """)

    let result = try CGTEngine.calculate(inputData: input)

    XCTAssertEqual(result.holdings["TEST"]?.quantity, 10)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 30)
  }

  func testTransactionTotalCost() {
    let transaction = Transaction(
      type: .buy,
      date: Date(),
      asset: "TEST",
      quantity: 100,
      price: 10.0,
      expenses: 5.0)

    XCTAssertEqual(transaction.totalValue, 1000.0)
    XCTAssertEqual(transaction.totalCost, 1005.0)
    XCTAssertEqual(transaction.proceeds, 1000.0)
  }

  func testEngineOutputIsDeterministicWhenSourceOrderIsOmitted() throws {
    func makeTransactions() -> [Transaction] {
      [
        Transaction(
          type: .buy,
          date: TestSupport.date("01/01/2020"),
          asset: "TEST",
          quantity: 10,
          price: 1,
          expenses: 0),
        Transaction(
          type: .buy,
          date: TestSupport.date("01/01/2020"),
          asset: "TEST",
          quantity: 10,
          price: 2,
          expenses: 0),
        Transaction(
          type: .sell,
          date: TestSupport.date("01/01/2020"),
          asset: "TEST",
          quantity: 10,
          price: 3,
          expenses: 0)
      ]
    }

    let firstResult = try CGTEngine.calculate(transactions: makeTransactions(), assetEvents: [])
    let baseline = TextReportFormatter().format(firstResult)

    for _ in 0 ..< 20 {
      let result = try CGTEngine.calculate(transactions: makeTransactions(), assetEvents: [])
      XCTAssertEqual(TextReportFormatter().format(result), baseline)
    }
  }

  func testEqualisationStopsAtFirstDistributionPeriod() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 1000 10 0
    SELL 01/04/2024 A 1000 20 0
    BUY 07/04/2024 A 1000 13 0
    CAPRETURN 01/05/2024 A 1000 10
    BUY 01/06/2024 A 1000 14 0
    CAPRETURN 01/07/2024 A 1000 50
    SELL 01/08/2024 A 2000 13 0
    """)
    let years = try CGTEngine.calculate(inputData: input).taxYearSummaries
    XCTAssertEqual(years.map(\.netGain), [7010, 2050])
    XCTAssertEqual(years.first?.taxableGain, 1010)
  }

  func testLaterEqualisationCannotRewriteSpouseHandoff() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 1000 10 0
    SPOUSEOUT 01/04/2024 A 1000
    BUY 07/04/2024 A 1000 13 0
    CAPRETURN 01/05/2024 A 1000 10
    BUY 01/06/2024 A 1000 14 0
    CAPRETURN 01/07/2024 A 1000 50
    SELL 01/08/2024 A 2000 13 0
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.spouseTransfersOut.first?.costBasis, 12990)
  }

  func testRejectsEqualisationThatWouldSilentlyExhaustTheRemainingPool() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 990 1 0
    DIVIDEND 01/03/2025 A 990 0
    BUY 01/04/2025 A 10 201 0
    SELL 04/04/2025 A 990 200 0
    CAPRETURN 05/05/2025 A 10 40
    SELL 01/06/2025 A 10 201 0
    """)
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) {
      guard case CalculationError.unsupportedCapitalReturn(_, _, let value, let available) = $0 else {
        return XCTFail("Unexpected error: \($0)")
      }
      XCTAssertEqual(value, 40)
      XCTAssertEqual(available, 30)
    }
  }

  func testPartialMatchAndPoolReconcileExpensesBeforeCarry() throws {
    let input = try InputParser.parse(content: """
    BUY 01/05/2025 A 3 10 2
    SELL 01/05/2025 A 1 10 0
    SELL 01/06/2025 A 2 11 0
    BUY 01/05/2026 B 1 100 0
    SELL 01/06/2026 B 1 3101 0
    """)
    let result = try CGTEngine.calculate(inputData: input, roundingMode: .aggregate)
    let first = try XCTUnwrap(result.taxYearSummaries.first)
    XCTAssertEqual(first.reportedAllowableCosts, 32)
    XCTAssertEqual(first.lossCarryForward, 0)
    XCTAssertEqual(result.taxYearSummaries.last?.taxableGain, 1)
  }

  func testRepeatingSourceSharesKeepTheSameAcquisitionDayCost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 1 11 0
    BUY 01/01/2025 A 1 11 0
    BUY 01/01/2025 A 1 11 0
    SELL 01/01/2025 A 1 20 0
    SELL 01/03/2025 A 2 20 0
    """)
    let year = try XCTUnwrap(CGTEngine.calculate(inputData: input).taxYearSummaries.first)
    XCTAssertEqual(year.disposals.map(\.rawAllowableCosts), [11, 22])
    XCTAssertEqual(year.totalGain, 27)
  }

  func testInterveningSalePreservesPhysicalEqualisationCost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 100 10 0
    SELL 01/04/2024 A 100 20 0
    BUY 07/04/2024 A 100 11 0
    SELL 19/04/2024 A 10 12 0
    CAPRETURN 01/07/2024 A 90 9
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.taxYearSummaries.flatMap(\.disposals).map(\.rawGain), [900, 20])
    XCTAssertEqual(result.holdings["A"]?.quantity, 90)
    XCTAssertEqual(result.holdings["A"]?.costBasis, 891)
  }

  func testSameDayUnitsAlreadySoldReceiveNoLaterReturn() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 100 10 0
    SELL 01/01/2024 A 20 12 0
    CAPRETURN 01/05/2024 A 80 8
    SELL 01/06/2024 A 80 15 0
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.taxYearSummaries.flatMap(\.disposals).map(\.rawGain), [40, 408])
  }

  func testOnlySurvivingSameDayReplacementsReceiveEqualisation() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 10 9 0
    BUY 01/03/2024 A 100 10 0
    SELL 01/03/2024 A 20 12 0
    RESTRUCT 03/03/2024 A 1:2
    CAPRETURN 01/05/2024 A 180 18
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, 42)
    XCTAssertEqual(result.holdings["A"]?.costBasis, 874)
  }
}
