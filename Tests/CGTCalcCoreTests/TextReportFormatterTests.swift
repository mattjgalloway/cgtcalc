@testable import CGTCalcCore
import XCTest

final class TextReportFormatterTests: XCTestCase {
  func testIncomingTransferShowsOnlyExpensesAddedToBasis() throws {
    let day = TestSupport.date("01/01/2024")
    let fee = Decimal(sign: .plus, exponent: -6, significand: 1)
    let rows = [
      Transaction(type: .spouseIn, date: day, asset: "A", quantity: 2, price: 3, expenses: fee),
      Transaction(type: .spouseIn, date: day, asset: "B", quantity: 2, price: 3, expenses: fee, explicitTotalCost: 7),
      Transaction(type: .spouseIn, date: day, asset: "C", quantity: 2, price: 3, expenses: 0)
    ]
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(transactions: rows, assetEvents: [], roundingMode: mode)
      let lines = TextReportFormatter().format(result).split(separator: "\n")
      XCTAssertEqual(result.holdings["A"]?.costBasis, 6 + fee)
      XCTAssertTrue(lines.contains("01/01/2024 SPOUSEIN 2 of A at £3 per unit with £0.000001 expenses"))
      XCTAssertEqual(result.holdings["B"]?.costBasis, 7)
      XCTAssertTrue(lines.contains("01/01/2024 SPOUSEIN 2 of B with exact total cost £7"))
      XCTAssertTrue(lines.contains("01/01/2024 SPOUSEIN 2 of C at £3 per unit"))
    }
  }

  func testSourceDistributionsRetainSubpennyAmounts() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10 0
    BUY 01/01/2024 B 1 10 0
    DIVIDEND 01/02/2024 A 1 0.000001
    CAPRETURN 01/02/2024 B 1 0.123456
    SELL 01/03/2024 A 1 11 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let report = TextReportFormatter().format(result)
      XCTAssertTrue(report.contains("A DIVIDEND on 1 for £0.000001"))
      XCTAssertTrue(report.contains("B CAPITAL RETURN on 1 for £0.123456"))
      XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, Decimal(string: "0.999999"))
    }
  }

  func testOnlyExactZerosAreBreakEvenInBothModes() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 EVEN 1 10 0
    SELL 02/01/2024 EVEN 1 11 1
    BUY 01/01/2024 SMALL 1 10 0
    SELL 02/01/2024 SMALL 1 10.75 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let report = TextReportFormatter().format(result)
      XCTAssertTrue(report.contains("1 break-even disposal."))
      XCTAssertTrue(report.contains("EVEN on 02/01/2024 at BREAK-EVEN"))
      XCTAssertTrue(report.contains(mode == .perDisposal ? "for GAIN of £0" : "for GAIN of £0.75"))
      XCTAssertTrue(report.contains("1 gains with total"))
      XCTAssertTrue(report.contains("Disposals = 2"))
    }
  }

  func testAllocatedFeeAndRoundedRateAtWholePoundBoundaries() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10 0
    SELL 01/02/2024 A 1 10 0
    BUY 02/02/2024 A 10 10 0.01
    BUY 01/01/2024 B 1 10.000001 0
    SELL 01/02/2024 B 1 11 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let report = TextReportFormatter().format(result)
    XCTAssertTrue(report.contains("(1 * 10 + 0.001) ) = -0.001 (rounded down to -1)"))
    XCTAssertTrue(report.contains("11 gross proceeds - 10.000001 allowable costs = 0.999999 (rounded down to 0)"))
  }

  func testAllocatedExpensesRemainVisibleWhenUsingTotals() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 X 1 10 0
    SELL 01/02/2024 X 1 11.001 0
    BUY 02/02/2024 X 10 10.000001 0.01
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let report = TextReportFormatter().format(result)
      XCTAssertTrue(report.contains("£0.001 allocated expenses"))
      XCTAssertTrue(report.contains("11.001 gross proceeds - 10.001001 allowable costs = 0.999999"))
    }
  }

  func testFractionalDisposalUsesShortFiguresOnlyInWorkings() throws {
    let result = try ReportFormatterFixtureFactory.fractionalDisposal()
    let report = TextReportFormatter().format(result)
    XCTAssertTrue(report.contains("SOLD 0.81234568 of TEST on 01/02/2024 for GAIN of £2"))
    XCTAssertTrue(report.contains("0.41234568 bought on 02/02/2024 at £8.76543"))
    XCTAssertTrue(report.contains("SECTION 104: 0.1 of 1 units at average cost £19"))
    XCTAssertTrue(report.contains("""
    Calculation: (0.81234568 * 12.34568 - 0.12346)
      - ( (0.41234568 * 8.76543 + 0.01235)
        + (0.3 * 6 + 0.00765)
        + (0.1 * 19) )
      = 2.57111 (rounded down to 2)
    """))
    XCTAssertTrue(report.contains("SOLD 0.812345678901 of TEST at £12.3456789 with £0.123456789 expenses"))
    XCTAssertEqual(result.taxYearSummaries.first?.disposals.first?.rawGain, Decimal.parse("2.5711140676917130137"))
  }

  func testRecurringAllocationsUseConsistentExpensesAndOffsets() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10 0
    SELL 01/02/2024 A 1 12.5 0
    BUY 03/02/2024 A 3 10 0.01
    CAPRETURN 01/03/2024 A 3 1
    """)
    let report = try TextReportFormatter().format(CGTEngine.calculate(inputData: rows))
    XCTAssertTrue(report.contains("with offset of £0.33333\n"))
    XCTAssertTrue(report.contains("(1 * 10 + 0.00333 - 0.33333) ) = 2.83 (rounded down to 2)"))
    XCTAssertTrue(report.contains("total allowable cost £29.34\n"))
    let aggregate = try TextReportFormatter().format(CGTEngine.calculate(inputData: rows, roundingMode: .aggregate))
    XCTAssertTrue(aggregate.contains("with offset of £0.33333 with £0.00333 allocated expenses"))
    XCTAssertTrue(aggregate.contains("12.5 gross proceeds - 9.67 allowable costs"))
  }

  func testTinyExpensesAndWholePoundBoundariesRemainVisible() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10 0.0000001
    SELL 01/01/2024 A 1 10 0
    BUY 01/01/2024 B 1 10 0.100001
    SELL 01/01/2024 B 1 11.1 0
    BUY 01/01/2024 C 1 10 0
    SELL 01/01/2024 C 1 10.100001 0.1
    """)
    let report = try TextReportFormatter().format(CGTEngine.calculate(inputData: rows))
    XCTAssertTrue(report.contains("(1 * 10 + 0.0000001) ) = -0.0000001 (rounded down to -1)"))
    XCTAssertTrue(report.contains("11.1 gross proceeds - 10.100001 allowable costs = 0.999999 (rounded down to 0)"))
    XCTAssertTrue(report.contains("10.100001 gross proceeds - 10.1 allowable costs = 0.000001 (rounded down to 0)"))
  }

  func testQuantitiesKeepExtraDigitsForExpensiveUnitsAndNearlyFullSales() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 1 10000000 0
    SELL 02/01/2024 A 0.123456789 10000000 0
    BUY 01/01/2024 B 1 10 0
    SELL 02/01/2024 B 0.999999999 12 0
    BUY 01/01/2024 C 1 2 0
    SELL 02/01/2024 C 0.123456789 10000000 0
    """)
    let report = try TextReportFormatter().format(CGTEngine.calculate(inputData: rows))
    XCTAssertTrue(report.contains("(0.123456789 * 10000000 - 0) - ( (0.123456789 * 10000000) ) = 0"))
    XCTAssertTrue(report.contains("A: 0.876543211 units"))
    XCTAssertTrue(report.contains("SECTION 104: 0.999999999 of 1 units"))
    XCTAssertFalse(report.contains("1 of 1 units"))
    XCTAssertTrue(report.contains("B: 0.000000001 units"))
    XCTAssertTrue(report.contains("(0.123456789 * 10000000 - 0) - ( (0.123456789 * 2) )"))
  }

  func testCombinedRoundingErrorCanExceedHalfAPennyWithoutChangingWholePounds() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 500.0000000049 1.0000051 0
    SELL 02/01/2024 A 500.0000000049 500000.0000049 0.25
    """)
    // The rounded operands imply 249999499.745, over half a penny below the actual gain.
    let report = try TextReportFormatter().format(CGTEngine.calculate(inputData: rows))
    XCTAssertTrue(report.contains(
      "Calculation: 250000000.00490000000002401 gross proceeds - 500.25255000490002499 allowable costs"))
    XCTAssertTrue(report.contains("(rounded down to 249999499)"))
  }

  func testHoldingsRoundClosingCostIndependentlyOfRoundedRate() throws {
    let rows = try InputParser.parse(content: """
    SPOUSEIN 01/01/2024 A 3 TOTALCOST 10.123456789
    BUY 02/01/2024 B 1000000 0.000001 0
    BUY 02/01/2024 C 0.1234567891 2 0
    BUY 02/01/2024 D 1 0.000001 0
    BUY 03/01/2024 SOLD 5 10 0
    SELL 04/01/2024 SOLD 5 11 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let report = TextReportFormatter().format(result)
    XCTAssertTrue(report.contains("A: 3 units, average cost £3.37449 per unit, total allowable cost £10.12346\n"))
    XCTAssertTrue(report.contains("B: 1000000 units, average cost <£0.00001 per unit, total allowable cost £1"))
    XCTAssertTrue(report.contains("C: 0.12345679 units, average cost £2 per unit, total allowable cost £0.24691\n"))
    XCTAssertTrue(report.contains("D: 1 units, average cost <£0.00001 per unit, total allowable cost <£0.00001"))
    XCTAssertTrue(report.contains("SPOUSEIN 3 of A with exact total cost £10.123456789"))
    XCTAssertEqual(result.holdings["C"]?.costBasis, Decimal.parse("0.2469135782"))
    XCTAssertFalse(report.contains("SOLD: 5 units"))
  }

  func testFormats2024_2025SpecialRateChangeLine() {
    let firstDisposal = TestSupport.disposal(
      asset: "TEST",
      date: "29/10/2024",
      quantity: 10,
      price: 20,
      gain: 100,
      taxYear: TaxYear(startYear: 2024))
    let secondDisposal = TestSupport.disposal(
      asset: "TEST",
      date: "30/10/2024",
      quantity: 10,
      price: 20,
      gain: 200,
      taxYear: TaxYear(startYear: 2024))

    let summary = TaxYearSummary(
      taxYear: TaxYear(startYear: 2024),
      disposals: [firstDisposal, secondDisposal],
      totalGain: 300,
      totalLoss: 0,
      netGain: 300,
      exemption: 3000,
      taxableGain: 0,
      lossCarryForward: 0)

    let result = CalculationResult(
      taxYearSummaries: [summary],
      transactions: [firstDisposal.sellTransaction, secondDisposal.sellTransaction],
      assetEvents: [],
      lossCarryForward: 0)

    let output = TextReportFormatter().format(result)

    XCTAssertTrue(output.contains(
      "    > Gains to (and inc.) 29th October = 100, gains after 29th October = 200"))
  }

  func testFormatsTransactionsAndAssetEventsInInputOrder() throws {
    let summary = TaxYearSummary(
      taxYear: TaxYear(startYear: 2023),
      disposals: [],
      totalGain: 0,
      totalLoss: 0,
      netGain: 0,
      exemption: 6000,
      taxableGain: 0,
      lossCarryForward: 0)
    let transactions = [
      TestSupport.sell("03/01/2024", "BBB", 2, 12, 1),
      TestSupport.buy("01/01/2024", "AAA", 1, 10, 0),
      TestSupport.buy("02/01/2024", "CCC", 3, 11, 0)
    ]
    let assetEvents = try [
      TestSupport.dividend("03/03/2024", "BBB", 2, 5),
      AssetEvent(date: TestSupport.date("31/03/2024"), asset: "CCC", kind: .eri(perUnit: 0.125)),
      AssetEvent(type: .split, date: TestSupport.date("01/03/2024"), asset: "AAA", multiplier: 2),
      TestSupport.capReturn("02/03/2024", "CCC", 3, 4)
    ]

    let result = CalculationResult(
      taxYearSummaries: [summary],
      transactions: transactions,
      assetEvents: assetEvents,
      lossCarryForward: 0)

    let output = TextReportFormatter().format(result)

    let transactionsSection = output.components(separatedBy: "# TRANSACTIONS\n\n")[1]
      .components(separatedBy: "\n\n# ASSET EVENTS")[0]
    XCTAssertTrue(transactionsSection.hasPrefix(
      """
      03/01/2024 SOLD 2 of BBB at £12 with £1 expenses
      01/01/2024 BOUGHT 1 of AAA at £10 with £0 expenses
      02/01/2024 BOUGHT 3 of CCC at £11 with £0 expenses
      """))

    let eventsSection = output.components(separatedBy: "# ASSET EVENTS\n\n")[1]
    XCTAssertTrue(eventsSection.hasPrefix(
      """
      03/03/2024 BBB DIVIDEND on 2 for £5
      31/03/2024 CCC ERI at £0.125 per unit
      01/03/2024 AAA SPLIT by 2
      02/03/2024 CCC CAPITAL RETURN on 3 for £4
      """))
  }

  func testFormatsBedAndBreakfastRestructureAndOffsetSuffixes() {
    let buy = TestSupport.buy("10/11/2019", "FUND", 20, 96.6255, 2)
    let sell = TestSupport.sell("05/11/2019", "FUND", 10, 194.22, 12.5)
    let match = BedAndBreakfastMatch(
      buyTransaction: buy,
      quantity: 10,
      buyDateQuantity: 20,
      eventAdjustment: -15.81,
      cost: 1918.70)
    let disposal = Disposal(
      sellTransaction: sell,
      taxYear: TaxYear.from(date: sell.date),
      gain: 11,
      section104Matches: [],
      bedAndBreakfastMatches: [match])
    let summary = TaxYearSummary(
      taxYear: disposal.taxYear,
      disposals: [disposal],
      totalGain: 11,
      totalLoss: 0,
      netGain: 11,
      exemption: 12000,
      taxableGain: 0,
      lossCarryForward: 0)

    let result = CalculationResult(
      taxYearSummaries: [summary],
      transactions: [sell, buy],
      assetEvents: [],
      lossCarryForward: 0)

    let output = TextReportFormatter().format(result)

    XCTAssertTrue(output.contains(
      "  - BED & BREAKFAST: 20 bought on 10/11/2019 at £96.6255 with restructure multiplier 2 with offset of £15.81"))
    XCTAssertTrue(output.contains(
      "Calculation: (10 * 194.22 - 12.5) - ( (20 * 96.6255 + 2 - 15.81) ) = 11"))
  }

  func testFormatsSameDayMatchesWithSameDayLabel() {
    let date = TestSupport.date("01/06/2020")
    let buy = Transaction(type: .buy, date: date, asset: "FUND", quantity: 10, price: 12, expenses: 1)
    let sell = Transaction(type: .sell, date: date, asset: "FUND", quantity: 10, price: 15, expenses: 0)
    let match = BedAndBreakfastMatch(
      buyTransaction: buy,
      quantity: 10,
      buyDateQuantity: 10,
      eventAdjustment: 0,
      cost: 121)
    let disposal = Disposal(
      sellTransaction: sell,
      taxYear: TaxYear.from(date: date),
      gain: 29,
      section104Matches: [],
      bedAndBreakfastMatches: [match])
    let summary = TaxYearSummary(
      taxYear: disposal.taxYear,
      disposals: [disposal],
      totalGain: 29,
      totalLoss: 0,
      netGain: 29,
      exemption: 12300,
      taxableGain: 0,
      lossCarryForward: 0)

    let result = CalculationResult(
      taxYearSummaries: [summary],
      transactions: [buy, sell],
      assetEvents: [],
      lossCarryForward: 0)

    let output = TextReportFormatter().format(result)

    XCTAssertTrue(output.contains("  - SAME DAY: 10 bought on 01/06/2020 at £12\n"))
  }

  func testFormatsMixedBedAndBreakfastAndSection104CalculationWithResidualPoolQuantity() {
    let sell = TestSupport.sell("01/02/2024", "FUND", 100, 20, 0)
    let rebuy = TestSupport.buy("10/02/2024", "FUND", 30, 12, 0)
    let pooledBuy = TestSupport.buy("01/01/2024", "FUND", 100, 10, 0)
    let bedAndBreakfastMatch = BedAndBreakfastMatch(
      buyTransaction: rebuy,
      quantity: 30,
      buyDateQuantity: 30,
      eventAdjustment: 0,
      cost: 360)
    let section104Match = Section104Match(
      transactionId: pooledBuy.id,
      quantity: 70,
      cost: 700,
      date: pooledBuy.date,
      poolQuantity: 100,
      poolCost: 1000)
    let disposal = Disposal(
      sellTransaction: sell,
      taxYear: TaxYear.from(date: sell.date),
      gain: 940,
      section104Matches: [section104Match],
      bedAndBreakfastMatches: [bedAndBreakfastMatch])
    let summary = TaxYearSummary(
      taxYear: disposal.taxYear,
      disposals: [disposal],
      totalGain: 940,
      totalLoss: 0,
      netGain: 940,
      exemption: 6000,
      taxableGain: 0,
      lossCarryForward: 0)

    let result = CalculationResult(
      taxYearSummaries: [summary],
      transactions: [sell, rebuy],
      assetEvents: [],
      lossCarryForward: 0)

    let output = TextReportFormatter().format(result)

    XCTAssertTrue(output.contains(
      "Calculation: (100 * 20 - 0) - ( (30 * 12 + 0) + (70 * 10) ) = 940"))
    XCTAssertFalse(output.contains(
      "Calculation: (100 * 20 - 0) - ( (30 * 12 + 0) + (100 * 10) ) = 940"))
  }

  func testSeparatesBreakEvenDisposalsFromGainsAndLosses() {
    let zeroGain = TestSupport.disposal(
      asset: "ZERO",
      date: "01/06/2020",
      quantity: 10,
      price: 10,
      gain: 0)
    let loss = TestSupport.disposal(
      asset: "LOSS",
      date: "02/06/2020",
      quantity: 10,
      price: 9,
      gain: -5)
    let summary = TaxYearSummary(
      taxYear: TaxYear(startYear: 2020),
      disposals: [zeroGain, loss],
      totalGain: 0,
      totalLoss: 5,
      netGain: -5,
      exemption: 12300,
      taxableGain: 0,
      lossCarryForward: 5)

    let result = CalculationResult(
      taxYearSummaries: [summary],
      transactions: [zeroGain.sellTransaction, loss.sellTransaction],
      assetEvents: [],
      lossCarryForward: 5)

    let output = TextReportFormatter().format(result)

    XCTAssertTrue(output.contains("0 gains with total of 0."))
    XCTAssertTrue(output.contains("1 losses with total of 5."))
    XCTAssertTrue(output.contains("1 break-even disposal."))
    XCTAssertTrue(output.contains("at BREAK-EVEN"))
    XCTAssertFalse(output.contains("for GAIN of £0"))
  }

  func testFormatsSpouseTransfersOutSectionWhenPresent() {
    let transferTx = TestSupport.spouseOut("01/02/2024", "FUND", 40)
    let transfer = SpouseTransferOut(transaction: transferTx, costBasis: 420.25)
    let result = CalculationResult(
      taxYearSummaries: [],
      transactions: [transferTx, TestSupport.spouseIn("03/02/2024", "FUND", 10, 10.5)],
      assetEvents: [],
      lossCarryForward: 0,
      spouseTransfersOut: [transfer])

    let output = TextReportFormatter().format(result)

    XCTAssertTrue(output.contains("# SPOUSE TRANSFERS OUT"))
    XCTAssertTrue(output.contains(
      "01/02/2024 SPOUSEOUT 40 of FUND at transferred cost basis £420.25 (£10.50625 per unit, informational)"))
    XCTAssertTrue(output.contains(
      "Recipient input: SPOUSEIN 01/02/2024 FUND 40 TOTALCOST 420.25"))
    XCTAssertTrue(output.contains("01/02/2024 SPOUSEOUT 40 of FUND"))
    XCTAssertTrue(output.contains("03/02/2024 SPOUSEIN 10 of FUND at £10.5 per unit"))
  }

  func testPartialPoolCalculationUsesActualCostWhenAverageLosesPrecision() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 1000000 1 4
    SELL 01/02/2025 A 500000 2 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: input, roundingMode: mode)
      let output = TextReportFormatter().format(result)
      XCTAssertTrue(output.contains("SECTION 104: 500000 of 1000000 units at average cost £1.000004"))
      if mode == .aggregate {
        XCTAssertTrue(output.contains("1000000 gross proceeds - 500002 allowable costs = 499998"))
      } else {
        XCTAssertTrue(output.contains("(500000 * 2 - 0) - ( (500000 * 1.000004) ) = 499998"))
      }
    }
  }

  func testRepeatingAndExactAveragesKeepTheSameDetailedFormat() throws {
    let input = try InputParser.parse(content: """
    BUY 01/01/2025 A 3 10 1
    BUY 01/01/2025 B 2 15 0
    SELL 01/03/2025 A 3 20 0
    SELL 02/03/2025 B 2 20 0
    """)
    let report = try TextReportFormatter().format(CGTEngine.calculate(inputData: input))
    XCTAssertTrue(report.contains("SECTION 104: 3 units at average cost £10.33333"))
    XCTAssertTrue(report.contains("Calculation: (3 * 20 - 0) - ( (3 * 10.33333) ) = 29"))
    XCTAssertTrue(report.contains("Calculation: (2 * 20 - 0) - ( (2 * 15) ) = 10"))
    XCTAssertFalse(report.contains("gross proceeds -"))
  }
}
