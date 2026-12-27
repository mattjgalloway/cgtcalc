@testable import CGTCalcCore
import XCTest

/// Engine-level smoke tests. Detailed rule behavior lives in focused unit-test files.
final class GroupIIEntitlementTests: XCTestCase {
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

    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) { error in
      guard case CalculationError.unsupportedCapitalReturn(_, _, let value, let availableCost) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(value, 200)
      XCTAssertEqual(availableCost, 100)
    }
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
    let validInput = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 2 0
    SELL 01/10/2020 TEST 150 10 0
    CAPRETURN 31/12/2020 TEST 50 100
    """)
    let excessiveInput = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 10 0
    DIVIDEND 30/06/2020 TEST 100 0
    BUY 01/07/2020 TEST 100 2 0
    SELL 01/10/2020 TEST 150 10 0
    CAPRETURN 31/12/2020 TEST 50 100.01
    """)

    let result = try CGTEngine.calculate(inputData: validInput)

    XCTAssertEqual(result.holdings["TEST"]?.quantity, 50)
    XCTAssertEqual(result.holdings["TEST"]?.costBasis, 200)
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: excessiveInput))
  }

  func testGroupIICostSurvivesQuantityOnlyRestructures() throws {
    let inputs = [
      """
      BUY 01/01/2020 TEST 100 10 0
      DIVIDEND 30/06/2020 TEST 100 0
      BUY 01/07/2020 TEST 100 1 0
      SPLIT 01/10/2020 TEST 2
      CAPRETURN 31/12/2020 TEST 200 100
      """,
      """
      BUY 01/01/2020 TEST 100 10 0
      DIVIDEND 30/06/2020 TEST 100 0
      BUY 01/07/2020 TEST 100 1 0
      UNSPLIT 01/10/2020 TEST 2
      CAPRETURN 31/12/2020 TEST 50 100
      """,
      """
      BUY 01/01/2020 TEST 100 10 0
      DIVIDEND 30/06/2020 TEST 100 0
      BUY 01/07/2020 TEST 100 1 0
      RESTRUCT 01/10/2020 TEST 2:3
      CAPRETURN 31/12/2020 TEST 150 100
      """
    ]

    for input in inputs {
      let result = try CGTEngine.calculate(inputData: InputParser.parse(content: input))
      XCTAssertEqual(result.holdings["TEST"]?.costBasis, 1000)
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
      for mode in [RoundingMode.perDisposal, .aggregate] {
        XCTAssertThrowsError(try CGTEngine.calculate(inputData: input, roundingMode: mode)) { error in
          guard case CalculationError.unsupportedCapitalReturn("F", _, let value, let cost) = error else {
            return XCTFail("Unexpected error \(error)")
          }
          XCTAssertEqual(value, 1)
          XCTAssertEqual(cost, Decimal.parse("0.9998"))
        }
      }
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
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) { error in
      guard case CalculationError.unsupportedCapitalReturn(_, _, let value, let cost) = error else {
        return XCTFail("Expected a combined cost floor violation")
      }
      XCTAssertEqual(value, 1)
      XCTAssertEqual(cost, Decimal.parse("0.9998"))
    }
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

    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) { error in
      guard case CalculationError.unsupportedCapitalReturn(_, _, let value, let availableCost) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(value, 110)
      XCTAssertEqual(availableCost, 100)
    }
  }

  func testRejectsCapitalReturnExceedingRemainingAllowableCost() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 1 0
    CAPRETURN 01/02/2020 TEST 100 150
    SELL 01/03/2020 TEST 100 2 0
    """)

    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) { error in
      guard case CalculationError.unsupportedCapitalReturn(
        let asset,
        let date,
        let value,
        let availableCost) = error
      else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(asset, "TEST")
      XCTAssertEqual(date, TestSupport.date("01/02/2020"))
      XCTAssertEqual(value, 150)
      XCTAssertEqual(availableCost, 100)
    }
  }

  func testCapitalReturnToleranceAtTheRemainingAllowableCost() throws {
    func calculate(_ amount: String, mode: RoundingMode) throws -> CalculationResult {
      let input = try InputParser.parse(content: """
      BUY 01/01/2020 TEST 100 1 0
      CAPRETURN 01/02/2020 TEST 100 \(amount)
      """)
      return try CGTEngine.calculate(inputData: input, roundingMode: mode)
    }

    for mode in [RoundingMode.perDisposal, .aggregate] {
      for amount in ["100", "100.00005", "100.0001"] {
        let result = try calculate(amount, mode: mode)
        XCTAssertEqual(result.holdings["TEST"]?.costBasis, 0, "\(mode) \(amount)")
      }
      for amount in ["100.000101", "100.01"] {
        XCTAssertThrowsError(try calculate(amount, mode: mode), "\(mode) \(amount)") { error in
          guard case CalculationError.unsupportedCapitalReturn("TEST", _, let value, 100) = error else {
            return XCTFail("Unexpected error: \(error)")
          }
          XCTAssertEqual(value, Decimal.parse(amount))
        }
      }
    }
  }

  func testGroupIICostUsesTheWholePurchaseDayRegardlessOfRowOrder() throws {
    for prices in [[10, 1], [1, 10]] {
      let trades = """
      BUY 01/01/2020 TEST 100 \(prices[0]) 0
      BUY 01/01/2020 TEST 100 \(prices[1]) 0
      SELL 01/03/2020 TEST 100 8 0
      """
      let valid = try InputParser.parse(content: trades + "\nCAPRETURN 15/03/2020 TEST 100 300")
      XCTAssertEqual(try CGTEngine.calculate(inputData: valid).holdings["TEST"]?.costBasis, 250)
      let excess = try InputParser.parse(content: trades + "\nCAPRETURN 15/03/2020 TEST 100 551")
      XCTAssertThrowsError(try CGTEngine.calculate(inputData: excess)) { error in
        guard case CalculationError.unsupportedCapitalReturn(_, _, _, let cost) = error else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(cost, 550)
      }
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
      XCTAssertTrue(disposal.bedAndBreakfastMatches.allSatisfy { $0.cost >= 0 })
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

    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) { error in
      guard case CalculationError.unsupportedCapitalReturn(_, _, let value, let availableCost) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(value, 75)
      XCTAssertEqual(availableCost, 25)
    }
  }

  func testRejectsExcessCapitalReturnAgainstFullyMatchedRebuy() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2020 TEST 100 1 0
    SELL 01/06/2020 TEST 100 2 0
    BUY 10/06/2020 TEST 100 1 0
    CAPRETURN 15/06/2020 TEST 100 101
    """)

    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) { error in
      guard case CalculationError.unsupportedCapitalReturn(_, _, let value, let availableCost) = error else {
        return XCTFail("Unexpected error: \(error)")
      }
      XCTAssertEqual(value, 101)
      XCTAssertEqual(availableCost, 100)
    }
  }
}
