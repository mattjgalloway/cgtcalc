@testable import CGTCalcCore
import XCTest

final class GroupIIEntitlementTests: XCTestCase {
  private func assertExcessReturn(_ input: [InputData], asset: String = "TEST", on date: String,
                                  value: Decimal, availableCost: Decimal,
                                  file: StaticString = #filePath, line: UInt = #line)
  {
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let context = "\(asset) on \(date) in \(mode)"
      XCTAssertThrowsError(try CGTEngine.calculate(inputData: input, roundingMode: mode),
                           context, file: file, line: line)
      { error in
        guard case CalculationError.unsupportedCapitalReturn(
          let rejectedAsset, let day, let rejectedValue, let cost) = error
        else {
          return XCTFail("Unexpected error for \(context): \(error)", file: file, line: line)
        }
        XCTAssertEqual(rejectedAsset, asset, context, file: file, line: line)
        XCTAssertEqual(day, TestSupport.date(date), context, file: file, line: line)
        XCTAssertEqual(rejectedValue, value, context, file: file, line: line)
        XCTAssertEqual(cost, availableCost, context, file: file, line: line)
      }
    }
  }

  func testCapitalReturnUsesHighCostGroupIITrancheInsteadOfPoolAverage() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 1 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 100 0
    CAPRETURN 31/12/2020 TEST 100 6000
    """)

    let result = try CGTEngine.calculate(inputData: input)

    XCTAssertEqual(result.holdings["TEST"]?.quantity, 200)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 4100)
  }

  func testCapitalReturnRejectsValueAboveLowCostGroupIITranche() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 100 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 1 0
    CAPRETURN 31/12/2020 TEST 100 200
    """)

    self.assertExcessReturn(input, on: "31/12/2020", value: 200, availableCost: 100)
  }

  func testGroupIICostIncludesAcquisitionExpenses() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 1 25
    CAPRETURN 31/12/2020 TEST 100 125
    """)

    let result = try CGTEngine.calculate(inputData: input)

    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1000)
  }

  func testCapitalReturnUsesCombinedCostOfMultipleGroupIIAcquisitions() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 50 1 0
    BUY 02/07/2020 TEST 50 3 0
    CAPRETURN 31/12/2020 TEST 100 200
    """)

    let result = try CGTEngine.calculate(inputData: input)

    XCTAssertEqual(result.holdings["TEST"]?.quantity, 200)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1000)
  }

  func testPartialPoolDisposalDepletesGroupIBeforeGroupIICost() throws {
    let trades = """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 2 0
    SELL 01/10/2020 TEST 150 10 0
    """
    let valid = try InputParser.parse(content: trades + "\nCAPRETURN 31/12/2020 TEST 50 100")
    let result = try CGTEngine.calculate(inputData: valid)
    XCTAssertEqual(result.holdings["TEST"]?.quantity, 50)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 200)
    let excess = try InputParser.parse(content: trades + "\nCAPRETURN 31/12/2020 TEST 50 100.01")
    self.assertExcessReturn(excess, on: "31/12/2020", value: Decimal(10001) / 100, availableCost: 100)
  }

  func testGroupIICostSurvivesQuantityOnlyRestructures() throws {
    for (action, factor, units) in [("SPLIT", "2", 200), ("UNSPLIT", "2", 50), ("RESTRUCT", "2:3", 150)] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2020 TEST 100 10 0
      DIVIDEND 30/06/2020 TEST 100 0
      BUY 01/07/2020 TEST 100 1 0
      \(action) 01/10/2020 TEST \(factor)
      CAPRETURN 31/12/2020 TEST \(units) 100
      """)
      let result = try CGTEngine.calculate(inputData: input)
      XCTAssertEqual(result.holdings["TEST"]?.quantity, Decimal(2 * units), action)
      XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1000, action)
    }
  }

  func testSubsequentDisposalStillUsesSection104AverageAfterGroupIICapitalReturn() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 1 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 100 0
    CAPRETURN 31/12/2020 TEST 100 6000
    SELL 01/01/2021 TEST 200 50 0
    """)

    let result = try CGTEngine.calculate(inputData: input)
    let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)

    XCTAssertEqual(disposal.section104Matches.reduce(Decimal(0)) { $0 + $1.cost }, 4100)
    XCTAssertEqual(disposal.rawGain, 5900)
  }

  func testSameDayDividendIncreasesGroupIICostAvailableToCapitalReturn() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 1 0
    DIVIDEND 31/12/2020 TEST 200 100
    CAPRETURN 31/12/2020 TEST 100 150
    """)

    let result = try CGTEngine.calculate(inputData: input)

    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1050)
  }

  func testMatchedAndPooledUnitsCannotEachClaimTheFullReturnTolerance() throws {
    let trades = """
    BUY 01/01/2024 F 1 8 0
    SELL 02/01/2024 F 1 20 0
    BUY 03/01/2024 F 2 0.4999 0
    """
    for returns in [
      "CAPRETURN 04/01/2024 F 2 1",
      "CAPRETURN 04/01/2024 F 1 0.5\nCAPRETURN 04/01/2024 F 1 0.5"
    ] {
      let input = try InputParser.parse(content: trades + "\n" + returns)
      self.assertExcessReturn(input, asset: "F", on: "04/01/2024", value: 1, availableCost: Decimal(9998) / 10000)
    }
  }

  func testTwoMatchedDestinationsCannotStackTheReturnTolerance() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 F 2 8 0
    SELL 02/01/2024 F 1 20 0
    SELL 03/01/2024 F 1 20 0
    BUY 04/01/2024 F 2 0.4999 0
    CAPRETURN 05/01/2024 F 2 1
    """)
    self.assertExcessReturn(input, asset: "F", on: "05/01/2024", value: 1, availableCost: Decimal(9998) / 10000)
  }

  func testCombinedCostFloorIncludesEligibleUpliftAndAllowsTheToleranceBoundary() throws {
    for (uplift, expected) in [("0.0001", "7.9999"), ("0.0002", "8")] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2024 F 1 8 0
      SELL 02/01/2024 F 1 20 0
      BUY 03/01/2024 F 2 0.4999 0
      CAPRETURN 04/01/2024 F 2 1
      DIVIDEND 04/01/2024 F 2 \(uplift)
      """)
      let result = try CGTEngine.calculate(inputData: input)
      XCTAssertEqual(result.holdings["F"]?.costBasis, Decimal.parse(expected))
      XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawAllowableCosts, 0)
    }
  }

  func testGroupedCapitalReturnValuesCannotExceedGroupIICost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 1 0
    CAPRETURN 31/12/2020 TEST 50 60
    CAPRETURN 31/12/2020 TEST 50 50
    """)

    self.assertExcessReturn(input, on: "31/12/2020", value: 110, availableCost: 100)
  }

  func testRejectsCapitalReturnExceedingRemainingAllowableCost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 1 0
    CAPRETURN 01/02/2020 TEST 100 150
    SELL 01/03/2020 TEST 100 2 0
    """)

    self.assertExcessReturn(input, on: "01/02/2020", value: 150, availableCost: 100)
  }

  func testCapitalReturnToleranceAtTheRemainingAllowableCost() throws {
    func input(_ amount: String) throws -> [InputData] {
      try InputParser.parse(content: """
      BUY 01/01/2020 TEST 100 1 0
      CAPRETURN 01/02/2020 TEST 100 \(amount)
      """)
    }

    for amount in ["100", "100.00005", "100.0001"] {
      let rows = try input(amount)
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        XCTAssertEqual(result.holdings["TEST"]?.costBasis, 0, "\(mode) \(amount)")
      }
    }
    for amount in ["100.000101", "100.01"] {
      let expected = try XCTUnwrap(Decimal.parse(amount))
      try self.assertExcessReturn(input(amount), on: "01/02/2020", value: expected, availableCost: 100)
    }
  }

  func testGroupIICostUsesTheWholePurchaseDayRegardlessOfRowOrder() throws {
    for (first, second) in [(10, 1), (1, 10)] {
      let trades = """
      BUY 01/01/2020 TEST 100 \(first) 0
      BUY 01/01/2020 TEST 100 \(second) 0
      SELL 01/03/2020 TEST 100 8 0
      """
      let valid = try InputParser.parse(content: trades + "\nCAPRETURN 15/03/2020 TEST 100 300")
      XCTAssertEqual(try CGTEngine.calculate(inputData: valid).holdings["TEST"]?.costBasis, 250)
      let excess = try InputParser.parse(content: trades + "\nCAPRETURN 15/03/2020 TEST 100 551")
      self.assertExcessReturn(excess, on: "15/03/2020", value: 551, availableCost: 550)
    }
  }

  func testMatchedEqualisationUsesCombinedRebuyCost() throws {
    for rows in [
      "50 10 0\nBUY 02/02/2024 A 50 1 0",
      "50 1 0\nBUY 02/02/2024 A 50 10 0",
      "100 5.5 0"
    ] {
      let input = try InputParser.parse(content: """
      BUY 01/01/2024 A 100 10 0
      SELL 01/02/2024 A 100 20 0
      BUY 02/02/2024 A \(rows)
      CAPRETURN 03/02/2024 A 100 150
      """)
      let result = try CGTEngine.calculate(inputData: input)
      let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      XCTAssertEqual(disposal.rawGain, 1600)
      let matches = disposal.bedAndBreakfastMatches
      XCTAssertEqual(matches.reduce(Decimal.zero) { $0 + $1.cost }, 400)
      XCTAssertEqual(matches.reduce(Decimal.zero) { $0 + $1.eventAdjustment }, -150)
      XCTAssertTrue(matches.allSatisfy { $0.cost >= 0 })
      XCTAssertEqual(result.holdings["A"]?.costBasis, 1000)
    }
  }

  func testRejectsExcessResidualCapitalReturnAfterPartialThirtyDayAllocation() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 0.5 0
    SELL 01/06/2020 TEST 50 1 0
    BUY 10/06/2020 TEST 50 2 0
    CAPRETURN 15/06/2020 TEST 100 150
    """)

    self.assertExcessReturn(input, on: "15/06/2020", value: 75, availableCost: 25)
  }

  func testRejectsExcessCapitalReturnAgainstFullyMatchedRebuy() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 1 0
    SELL 01/06/2020 TEST 100 2 0
    BUY 10/06/2020 TEST 100 1 0
    CAPRETURN 15/06/2020 TEST 100 101
    """)

    self.assertExcessReturn(input, on: "15/06/2020", value: 101, availableCost: 100)
  }
}
