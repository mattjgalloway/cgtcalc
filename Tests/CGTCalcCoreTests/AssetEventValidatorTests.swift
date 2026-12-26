@testable import CGTCalcCore
import XCTest

final class AssetEventValidatorTests: XCTestCase {
  func testNormalizesToleratedDividendAmountToEligibleHoldingQuantity() throws {
    let buy = TestSupport.buy("01/01/2020", "TEST", 100000, 1, 0)
    let event = TestSupport.dividend("01/02/2020", "TEST", 100001, 100)

    let normalized = try AssetEventValidator.plan(
      transactions: [buy],
      assetEvents: [event])

    XCTAssertEqual(normalized.events[0].distribution?.amount, 100000)
    XCTAssertEqual(normalized.events[0].distribution?.value, 100)
  }

  func testNormalizesToleratedCapitalReturnAmountToEligibleGroupTwoQuantity() throws {
    let buy = TestSupport.buy("01/01/2020", "TEST", 100000, 1, 0)
    let event = TestSupport.capReturn("01/02/2020", "TEST", 99999, 100)

    let normalized = try AssetEventValidator.plan(
      transactions: [buy],
      assetEvents: [event])

    XCTAssertEqual(normalized.events[0].distribution?.amount, 100000)
    XCTAssertEqual(normalized.events[0].distribution?.value, 100)
  }

  func testRejectsDividendWithWrongAmount() {
    XCTAssertThrowsError(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 100, 10, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", 99, 50)
      ])) { error in
        guard case CalculationError
          .invalidAssetEventAmount(let asset, let date, let type, let expected, let actual) = error
        else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(asset, "TEST")
        XCTAssertEqual(DateParser.format(date), "01/03/2019")
        XCTAssertEqual(type, .dividend)
        XCTAssertEqual(expected, 100)
        XCTAssertEqual(actual, 99)
      }
  }

  func testValidatesCapitalReturnAgainstPostDistributionTranche() {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 100, 10, 0),
        TestSupport.buy("01/04/2019", "TEST", 20, 12, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", 100, 50),
        TestSupport.capReturn("01/05/2019", "TEST", 20, 10)
      ]))
  }

  func testRejectsCapitalReturnWhenAmountDoesNotMatchGroupTwoTranche() {
    XCTAssertThrowsError(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 100, 10, 0),
        TestSupport.buy("01/04/2019", "TEST", 20, 12, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", 100, 50),
        TestSupport.capReturn("01/05/2019", "TEST", 120, 10)
      ])) { error in
        guard case CalculationError
          .invalidAssetEventAmount(let asset, let date, let type, let expected, let actual) = error
        else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(asset, "TEST")
        XCTAssertEqual(DateParser.format(date), "01/05/2019")
        XCTAssertEqual(type, .capitalReturn)
        XCTAssertEqual(expected, 20)
        XCTAssertEqual(actual, 120)
      }
  }

  func testTreatsEarlierSellsAsReducingOlderPoolBeforeGroupTwoTranche() {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/08/2019", "FOOBAR", 10, 100, 0),
        TestSupport.sell("01/09/2019", "FOOBAR", 5, 105, 0),
        TestSupport.buy("01/01/2020", "FOOBAR", 10, 90, 0),
        TestSupport.buy("01/06/2020", "FOOBAR", 10, 80, 0),
        TestSupport.sell("01/07/2020", "FOOBAR", 5, 100, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/04/2020", "FOOBAR", 15, 50),
        TestSupport.dividend("01/04/2020", "FOOBAR", 15, 30),
        TestSupport.capReturn("01/04/2021", "FOOBAR", 10, 10),
        TestSupport.dividend("01/04/2021", "FOOBAR", 20, 40)
      ]))
  }

  func testAllowsSameDayCapitalReturnRowsToSplitTheGroupTwoTranche() {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("04/12/2020", "TEST", 54.1692, 184.57, 2),
        TestSupport.buy("15/12/2020", "TEST", 6.501, 185.51, 0),
        TestSupport.buy("30/12/2020", "TEST", 6.4686, 186.44, 0),
        TestSupport.buy("10/02/2021", "TEST", 6.4081, 188.2, 0),
        TestSupport.buy("11/03/2021", "TEST", 6.4526, 186.9, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/04/2021", "TEST", 54.1692, 63.24),
        TestSupport.capReturn("01/04/2021", "TEST", 25.8303, 30.15)
      ]))
  }

  func testAllowsSameDayDividendRowsToSplitTheHeldQuantity() {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 40, 10, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", 15, 20),
        TestSupport.dividend("01/03/2019", "TEST", 25, 30)
      ]))
  }

  func testAllowsTinySameDayCapitalReturnRoundingNoise() throws {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("04/12/2020", "TEST", 54.1692, 184.57, 2),
        TestSupport.buy("15/12/2020", "TEST", 6.501, 185.51, 0),
        TestSupport.buy("30/12/2020", "TEST", 6.4686, 186.44, 0),
        TestSupport.buy("10/02/2021", "TEST", 6.4081, 188.2, 0),
        TestSupport.buy("11/03/2021", "TEST", 6.4526, 186.9, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/04/2021", "TEST", 54.1692, 63.24),
        TestSupport.capReturn("01/04/2021", "TEST", XCTUnwrap(Decimal(string: "25.830300001")), 30.15)
      ]))
  }

  func testAllowsDividendAmountAboveExpectedWithinCombinedTolerance() throws {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 250, 10, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", XCTUnwrap(Decimal(string: "250.00001")), 50)
      ]))
  }

  func testAllowsDividendAmountBelowExpectedWithinCombinedTolerance() throws {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 250, 10, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", XCTUnwrap(Decimal(string: "249.99999")), 50)
      ]))
  }

  func testAllowsCapitalReturnAmountAboveExpectedWithinCombinedTolerance() throws {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 250, 10, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/03/2019", "TEST", XCTUnwrap(Decimal(string: "250.00001")), 50)
      ]))
  }

  func testAllowsCapitalReturnAmountBelowExpectedWithinCombinedTolerance() throws {
    XCTAssertNoThrow(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 250, 10, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/03/2019", "TEST", XCTUnwrap(Decimal(string: "249.99999")), 50)
      ]))
  }

  func testRejectsDividendAmountWithMeaningfulMismatch() throws {
    XCTAssertThrowsError(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 250, 10, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", 249, 50)
      ])) { error in
        guard case CalculationError
          .invalidAssetEventAmount(_, _, let type, let expected, let actual) = error
        else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(type, .dividend)
        XCTAssertEqual(expected, 250)
        XCTAssertEqual(actual, 249)
      }
  }

  func testRejectsCapitalReturnAmountWithMeaningfulMismatch() throws {
    XCTAssertThrowsError(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 250, 10, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/03/2019", "TEST", 249, 50)
      ])) { error in
        guard case CalculationError
          .invalidAssetEventAmount(_, _, let type, let expected, let actual) = error
        else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(type, .capitalReturn)
        XCTAssertEqual(expected, 250)
        XCTAssertEqual(actual, 249)
      }
  }

  func testRejectsTinyHoldingMismatchOutsideAbsoluteTolerance() throws {
    XCTAssertThrowsError(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 0.02, 10, 0)
      ],
      assetEvents: [
        TestSupport.dividend("01/03/2019", "TEST", 0.03, 50)
      ])) { error in
        guard case CalculationError
          .invalidAssetEventAmount(_, _, let type, let expected, let actual) = error
        else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(type, .dividend)
        XCTAssertEqual(expected, Decimal(string: "0.02"))
        XCTAssertEqual(actual, Decimal(string: "0.03"))
      }
  }

  func testRejectsCapitalReturnOutsideTolerance() throws {
    XCTAssertThrowsError(try AssetEventValidator.validate(
      transactions: [
        TestSupport.buy("01/01/2019", "TEST", 100, 10, 0)
      ],
      assetEvents: [
        TestSupport.capReturn("01/03/2019", "TEST", XCTUnwrap(Decimal(string: "100.002")), 10)
      ])) { error in
        guard case CalculationError
          .invalidAssetEventAmount(let asset, let date, let type, let expected, let actual) = error
        else {
          return XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(asset, "TEST")
        XCTAssertEqual(DateParser.format(date), "01/03/2019")
        XCTAssertEqual(type, .capitalReturn)
        XCTAssertEqual(expected, 100)
        XCTAssertEqual(actual, Decimal(string: "100.002"))
      }
  }

  func testSameDayRestructurePrecedesPhysicalDisposalAndDistributionChecks() throws {
    for (change, remaining) in [
      ("SPLIT 01/02/2024 A 2", 150),
      ("UNSPLIT 01/02/2024 A 2", 0),
      ("RESTRUCT 01/02/2024 A 2:3", 100)
    ] {
      for outbound in ["SELL 01/02/2024 A 50 8 0", "SPOUSEOUT 01/02/2024 A 50"] {
        let rows = [
          "BUY 01/01/2024 A 100 10 0",
          outbound,
          change,
          "BUY 15/03/2024 A 10 1 0",
          "DIVIDEND 20/03/2024 A \(remaining + 10) 1",
          "CAPRETURN 20/03/2024 A \(remaining + 10) 1"
        ]
        let result = try CGTEngine.calculate(inputData: InputParser.parse(content: rows.joined(separator: "\n")))
        XCTAssertEqual(result.holdings["A"]?.quantity, Decimal(remaining + 10))
      }
    }
  }

  func testLaterBuyDoesNotCreatePhantomDividendUnits() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 20 10 0
    SELL 01/04/2024 A 100 20 0
    BUY 02/04/2024 A 100 18 0
    DIVIDEND 01/07/2024 A 100 200
    SELL 01/08/2024 A 20 30 0
    """)
    XCTAssertThrowsError(try CGTEngine.calculate(inputData: input)) {
      guard case CalculationError.invalidAssetEventAmount(_, _, _, let expected, _) = $0 else {
        return XCTFail("Unexpected error: \($0)")
      }
      XCTAssertEqual(expected, 20)
    }
  }

  func testRebuyRestoresOnlyNetPhysicalUnits() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2024 A 20 10 0
    SELL 01/04/2024 A 100 20 0
    BUY 02/04/2024 A 100 18 0
    DIVIDEND 01/07/2024 A 20 40
    SELL 01/08/2024 A 20 30 0
    """)
    let result = try CGTEngine.calculate(inputData: input)
    XCTAssertEqual(result.taxYearSummaries.last?.disposals.first?.rawGain, 360)
  }

  func testReturnSettlementChecksResidualAndDividendFundedAmountSeparately() throws {
    let event = TestSupport.capReturn("01/05/2021", "A", 10, 100)
    let start = CapitalReturnAllocation()
    XCTAssertEqual(try start.poolReduction(for: event, groupIICost: 100, poolCost: 200), 100)
    let partial = try start.allocate(event, eventUnits: UnitBalance(4), attributableCost: 50, remainingMatchedCost: 30)
    XCTAssertEqual(partial.attributedValue, 40)
    XCTAssertEqual(partial.matchedCostReduction, 30)
    XCTAssertEqual(try partial.poolReduction(for: event, groupIICost: 110, poolCost: 70), 70)
    XCTAssertThrowsError(try partial.poolReduction(for: event, groupIICost: 109, poolCost: 1000))
    XCTAssertThrowsError(try partial.poolReduction(for: event, groupIICost: 110, poolCost: 69))
    let last = try partial.allocate(event, eventUnits: UnitBalance(6), attributableCost: 60, remainingMatchedCost: 60)
    let completed = CapitalReturnAllocation.adding(partial, last)
    XCTAssertEqual(completed.matchedCostReduction, 90)
    XCTAssertEqual(try completed.poolReduction(for: event, groupIICost: 110, poolCost: 10), 10)
  }
}
