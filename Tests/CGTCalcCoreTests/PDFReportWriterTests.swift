@testable import CGTCalcCore
import Foundation
import XCTest
#if os(macOS)
  import CoreText
  import PDFKit

  final class PDFReportWriterTests: XCTestCase {
    func testPDFCreationFailureHasAReadableDiagnostic() {
      XCTAssertEqual(String(describing: PDFReportFormatterError.failedToCreatePDFData), "Unable to create PDF data.")
    }

    func testTableHeaderMarksOnlyTruncatedTextWithAnEllipsis() throws {
      let data = try XCTUnwrap(CFDataCreateMutable(nil, 0))
      let consumer = try XCTUnwrap(CGDataConsumer(data: data))
      var page = CGRect(x: 0, y: 0, width: 150, height: 80)
      let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &page, nil))
      var layout = PDFLayout(context: context, pageWidth: page.width, pageHeight: page.height, margin: 10)
      let font = CTFontCreateWithName("Menlo-Regular" as CFString, 10, nil)
      let cell = CGRect(x: 10, y: 10, width: PDFTextPlan.width("Loss", font: font), height: 20)
      let color = CGColor(gray: 0, alpha: 1)
      layout.beginPage()
      layout.drawTruncatedText("Loss", in: cell, font: font, color: color)
      layout.drawTruncatedText("Losses", in: cell.offsetBy(dx: 0, dy: 25), font: font, color: color)
      layout.endDocument()

      let pdf = try XCTUnwrap(PDFDocument(data: data as Data))
      XCTAssertEqual(try self.visibleContent(pdf).split(whereSeparator: \.isWhitespace), ["Loss", "Los…"])
    }

    func testIncomingTransferRetainsSeparateExpensesInPDF() throws {
      let transfer = Transaction(type: .spouseIn, date: TestSupport.date("01/01/2024"), asset: "A",
                                 quantity: 2, price: 3, expenses: 0.000001)
      let result = try CGTEngine.calculate(transactions: [transfer], assetEvents: [])
      let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(report.contains("SPOUSEIN 2 of A at £3 per unit with £0.000001 expenses"))
    }

    func testERIRateAndEligibleUnitsAreVisibleInPDF() throws {
      let rows = try InputParser.parse(content: """
      BUY 01/01/2024 A 10 10 0
      ERI 31/12/2024 A 0.000001
      """)
      let result = try CGTEngine.calculate(inputData: rows)
      let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(report
        .contains("A ERI at £0.000001 per unit on 10 eligible units, £0.00001 added to pool on 30/06/2025"))
    }

    func testSourceDistributionsRetainSubpennyAmounts() throws {
      let rows = try ReportFormatterFixtureFactory.subpennyDistributions()
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        XCTAssertTrue(report.contains("A DIVIDEND on 1 for £0.000001"))
        XCTAssertTrue(report.contains("B CAPITAL RETURN on 1 for £0.123456"))
      }
    }

    func testOnlyExactZerosAreBreakEvenInBothModes() throws {
      let rows = try ReportFormatterFixtureFactory.breakEvenAndSmallGain()
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        XCTAssertTrue(report.contains("1 break-even disposal."))
        XCTAssertTrue(report.contains("EVEN on 02/01/2024 - BREAK-EVEN"))
        let gain = mode == .perDisposal ? "£0" : "£0.75"
        XCTAssertTrue(report.contains("SMALL on 02/01/2024 - GAIN \(gain)\n"))
        XCTAssertTrue(report.contains("1 gains with total"))
        XCTAssertTrue(report.contains("Disposals 2"))
      }
    }

    func testAllocatedFeeAndRoundedRateAtWholePoundBoundaries() throws {
      let rows = try ReportFormatterFixtureFactory.wholePoundBoundaries()
      let result = try CGTEngine.calculate(inputData: rows)
      let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(report.contains("(1 * 10 + 0.001) ) = -0.001 (rounded down to -1)"))
      XCTAssertTrue(report.contains("11 gross proceeds - 10.000001 allowable costs = 0.999999 (rounded down to 0)"))
    }

    func testAllocatedExpensesRemainVisibleWhenUsingTotals() throws {
      let rows = try ReportFormatterFixtureFactory.allocatedExpenses()
      for mode in [RoundingMode.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
          .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        XCTAssertTrue(report.contains("£0.001 allocated expenses"))
        XCTAssertTrue(report.contains("11.001 gross proceeds - 10.001001 allowable costs = 0.999999"))
      }
    }

    func testFractionalDisposalShowsShortFiguresAndOriginalSourceValues() throws {
      let result = try ReportFormatterFixtureFactory.fractionalDisposal()
      let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(report.contains("SOLD 0.81234568 TEST"))
      XCTAssertTrue(report.contains("Bed & breakfast: 0.41234568 at £8.76543 on 02/02/2024"))
      XCTAssertTrue(report.contains("Section 104: 0.1 of 1 units at average cost £19"))
      XCTAssertTrue(report.contains(
        "Calculation: (0.81234568 * 12.34568 - 0.12346) - ( (0.41234568 * 8.76543 + 0.01235) + (0.3 * 6 + 0.00765) + (0.1 * 19) ) = 2.57111 (rounded down to 2)"))
      XCTAssertTrue(report.contains("SOLD 0.812345678901 of TEST at £12.3456789 with £0.123456789 expenses"))
    }

    func testHoldingsRoundClosingCostIndependentlyOfRoundedRate() throws {
      let rows = try ReportFormatterFixtureFactory.fractionalHoldings()
      let result = try CGTEngine.calculate(inputData: rows)
      let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
      XCTAssertTrue(report.contains("Asset Quantity Average cost per unit Total allowable cost"))
      XCTAssertTrue(report.contains("A 3 £3.37449 £10.12346"))
      XCTAssertTrue(report.contains("B 1000000 <£0.00001 £1"))
      XCTAssertTrue(report.contains("C 0.12345679 £2 £0.24691"))
      XCTAssertTrue(report.contains("D 1 <£0.00001 <£0.00001"))
      XCTAssertTrue(report.contains("SPOUSEIN 3 of A with exact total cost £10.123456789"))
      XCTAssertFalse(report.contains("SOLD 5 £10 £50"))
    }

    func testPDFReportFormatterRendersPDFDataWithExpectedSections() throws {
      let result = ReportFormatterFixtureFactory.makeResult(transactionCount: 160)
      let rendered = try self.makePDFFormatter().render(result)

      switch rendered {
      case .binary(let data):
        XCTAssertTrue(data.starts(with: Data("%PDF".utf8)))
        XCTAssertGreaterThan(data.count, 1000)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertGreaterThan(document.pageCount, 1)
      case .text:
        XCTFail("Expected PDF binary output")
      }
    }

    func testPDFSnapshotSinglePageMatchesFixture() throws {
      let result = ReportFormatterFixtureFactory.makeResult()
      let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(result))
      try self.assertSnapshot(named: "single_page", actual: snapshot)
    }

    func testPDFSnapshotMultiPageMatchesFixture() throws {
      let result = ReportFormatterFixtureFactory.makeResult(transactionCount: 220)
      let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(result))
      try self.assertSnapshot(named: "multi_page", actual: snapshot)
      XCTAssertTrue(snapshot.contains("Transactions (cont.)"))
    }

    func testPDFTaxReturnEntryMatchesExpectedHMRCValues() throws {
      let result = ReportFormatterFixtureFactory.makeResult()
      let summary = try XCTUnwrap(result.taxYearSummaries.first)
      let entry = PDFReportFormatter().taxReturnEntry(for: summary)

      XCTAssertEqual(
        entry.rows.map(\.label),
        [
          "Disposals",
          "Proceeds",
          "Allowable costs",
          "Total gains",
          "Total losses",
          "Brought-forward losses used",
          "Losses to carry forward"
        ])
      XCTAssertEqual(entry.rows.map(\.value), ["1", "1200", "805", "395", "0", "0", "0"])
      XCTAssertNil(entry.specialLine)
    }

    func testPDFTaxReturnEntryUsesPerDisposalPenceRoundingForProceedsAndCosts() {
      let taxYear = TaxYear(startYear: 2020)
      let disposalA = TestSupport.disposal(
        asset: "A",
        date: "01/06/2020",
        gain: 0,
        rawGain: 0.01,
        rawProceeds: 1.99,
        rawAllowableCosts: 1.98,
        taxYear: taxYear)
      let disposalB = TestSupport.disposal(
        asset: "B",
        date: "01/06/2020",
        gain: 3,
        rawGain: 3.01,
        rawProceeds: 7.99,
        rawAllowableCosts: 4.98,
        taxYear: taxYear)
      let summary = TaxYearSummary(
        taxYear: taxYear,
        disposals: [disposalA, disposalB],
        totalGain: 3,
        totalLoss: 0,
        netGain: 3,
        exemption: 12300,
        taxableGain: 0,
        lossCarryForward: 0)

      let entry = PDFReportFormatter().taxReturnEntry(for: summary)
      XCTAssertEqual(entry.rows.map(\.value), ["2", "8", "5", "3", "0", "0", "0"])
    }

    func testAggregateRateChangeLabelsBothGainsBeforeReliefs() throws {
      let result = try ReportFormatterFixtureFactory.rateChange()
      let report = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
      XCTAssertTrue(report.contains("Same day: 1 at £10 on 29/10/2024"))
      XCTAssertTrue(report.contains(
        "Rate-adjustment workings (before losses and exemption): gains to 29th October = 1.2; gains after 29th October = 0.7."))
    }

    func testAggregatePDFShowsExactWorkingAndWholePoundFilingFigures() throws {
      let input = try InputParser.parse(content: """
      BUY 20/05/2024 A 1 10 0
      SELL 29/10/2024 A 1 5.90 0
      BUY 20/05/2025 A 1 1000 0
      SELL 10/07/2025 A 1 4001.40 0
      """)
      let result = try CGTEngine.calculate(inputData: input, roundingMode: .aggregate)
      let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(result))

      XCTAssertTrue(snapshot.contains("Rounding: aggregate"))
      XCTAssertTrue(snapshot.contains("Allowable costs"))
      XCTAssertTrue(snapshot.contains("LOSS £4.1"))
      XCTAssertTrue(snapshot.contains("Unrounded totals: proceeds 5.9, allowable costs 10, gains 0, losses 4.1."))
      XCTAssertTrue(snapshot.contains("Brought-forward losses used 1\nLosses to carry forward 4\n"))
      let lastYear = try XCTUnwrap(result.taxYearSummaries.last)
      let filingRows = PDFReportFormatter().taxReturnEntry(for: lastYear).rows
      XCTAssertEqual(filingRows.map(\.value), ["1", "4001", "1000", "3001", "0", "1", "4"])
    }

    func testPDFDetailedCalculationLineIncludesCostComponents() throws {
      let result = ReportFormatterFixtureFactory.makeResult()
      let disposal = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
      let line = DisposalReportEntry(disposal: disposal).working.line
      XCTAssertEqual(line, "Calculation: (100 * 12 - 5) - ( (100 * 8) ) = 395")
    }

    func testPDFDetailedCalculationLineIncludesBedAndBreakfastComponents() throws {
      let sell = Transaction(
        type: .sell,
        date: TestSupport.date("15/11/2024"),
        asset: "FOO",
        quantity: 10,
        price: 20,
        expenses: 1)
      let buy = Transaction(
        type: .buy,
        date: TestSupport.date("15/11/2024"),
        asset: "FOO",
        quantity: 20,
        price: 12.34567,
        expenses: 2)
      let match = try BedAndBreakfastMatch(
        buyTransaction: buy,
        quantity: 10,
        buyDateQuantity: 8,
        eventAdjustment: -1.25,
        cost: XCTUnwrap(Decimal(string: "98.31536")))
      let disposal = Disposal(
        sellTransaction: sell,
        taxYear: TaxYear(startYear: 2024),
        gain: 100,
        rawAllowableCosts: Decimal(string: "99.31536"),
        section104Matches: [],
        bedAndBreakfastMatches: [match])

      let line = DisposalReportEntry(disposal: disposal).working.line
      XCTAssertEqual(
        line,
        "Calculation: (10 * 20 - 1) - ( (8 * 12.34567 + 0.8 - 1.25) ) = 100.68464 (rounded down to 100)")
    }

    func testPDFUsesMatchedCostWhenTheDisplayedAverageWouldMisstateTheGain() throws {
      let input = try InputParser.parse(content: """
      BUY 01/01/2025 A 1000000 1 4
      SELL 01/02/2025 A 500000 2 0
      """)
      let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(CGTEngine.calculate(inputData: input)))
      XCTAssertTrue(snapshot.contains("500000 of 1000000 units at average cost £1.000004"))
      XCTAssertTrue(snapshot.contains("(500000 * 2 - 0) - ( (500000 * 1.000004) ) = 499998"))
    }

    func testPDFPreservesSourceAmountsAndFivePlaceRatesLikeText() throws {
      let rows = try InputParser.parse(content: """
      SPOUSEIN 01/01/2020 X 3 TOTALCOST 1.23456
      SPOUSEOUT 01/02/2020 X 1
      BUY 03/03/2020 Y 10 0.00444 0
      BUY 03/03/2020 Z 10 2.345678 0.00123
      SELL 01/05/2020 Z 10 3.456789 0.00234
      SPOUSEIN 02/05/2020 Q 1 0.00567
      """)
      for mode: RoundingMode in [.perDisposal, .aggregate] {
        let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
        let text = TextReportFormatter().format(result)
        let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(result))
        let pdf = snapshot.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for line in [
          "SPOUSEIN 3 of X with exact total cost £1.23456",
          "transferred cost basis £0.41 (£0.41152 per unit, informational)",
          "Recipient input: SPOUSEIN 01/02/2020 X 1 TOTALCOST 0.41152",
          "BOUGHT 10 of Y at £0.00444 with £0 expenses",
          "BOUGHT 10 of Z at £2.345678 with £0.00123 expenses",
          "SOLD 10 of Z at £3.456789 with £0.00234 expenses",
          "SPOUSEIN 1 of Q at £0.00567 per unit"
        ] {
          XCTAssertTrue(text.contains(line), line)
          XCTAssertTrue(pdf.contains(line), line)
        }
        XCTAssertTrue(text.contains("X: 2 units, average cost £0.41152 per unit, total allowable cost £0.82304"))
        XCTAssertTrue(pdf.contains("X 2 £0.41152"))
        XCTAssertTrue(pdf.contains("Y 10 £0.00444"))
      }
    }

    func testPDFSnapshotForEmptyResultShowsNoneSections() throws {
      let result = CalculationResult(
        taxYearSummaries: [],
        transactions: [],
        assetEvents: [],
        lossCarryForward: 0,
        holdings: [:])

      let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(result))

      XCTAssertTrue(snapshot.contains("No disposals."))
      XCTAssertTrue(snapshot.contains("Tax Return Information"))
      XCTAssertTrue(snapshot.contains("None."))
      XCTAssertTrue(snapshot.contains("Holdings"))
      XCTAssertTrue(snapshot.contains("Transactions"))
      XCTAssertTrue(snapshot.contains("Asset Events"))
      XCTAssertTrue(snapshot.contains("NONE"))
    }

    func testPDFSnapshotWithSpecialRateChangeAndAssetEventsCoversBranches() throws {
      let before = Transaction(
        type: .sell,
        date: TestSupport.date("28/10/2024"),
        asset: "EVENT-ASSET",
        quantity: 10,
        price: 20,
        expenses: 0)
      let after = Transaction(
        type: .sell,
        date: TestSupport.date("30/10/2024"),
        asset: "EVENT-ASSET",
        quantity: 5,
        price: 30,
        expenses: 0)
      let disposalBefore = Disposal(
        sellTransaction: before,
        taxYear: TaxYear(startYear: 2024),
        gain: 40,
        section104Matches: [],
        bedAndBreakfastMatches: [])
      let disposalAfter = Disposal(
        sellTransaction: after,
        taxYear: TaxYear(startYear: 2024),
        gain: 15,
        section104Matches: [],
        bedAndBreakfastMatches: [])
      let summary = TaxYearSummary(
        taxYear: TaxYear(startYear: 2024),
        disposals: [disposalBefore, disposalAfter],
        totalGain: 55,
        totalLoss: 0,
        netGain: 55,
        exemption: 3000,
        taxableGain: 0,
        lossCarryForward: 0)

      let asset = "EVENT-ASSET"
      let events: [AssetEvent] = try [
        AssetEvent(type: .split, date: TestSupport.date("01/01/2025"), asset: asset, multiplier: 2),
        AssetEvent(type: .unsplit, date: TestSupport.date("02/01/2025"), asset: asset, multiplier: 2),
        AssetEvent(
          type: .capitalReturn,
          date: TestSupport.date("03/01/2025"),
          asset: asset,
          distributionAmount: 10,
          distributionValue: 5),
        AssetEvent(
          type: .dividend,
          date: TestSupport.date("04/01/2025"),
          asset: asset,
          distributionAmount: 10,
          distributionValue: 6)
      ]

      let result = CalculationResult(
        taxYearSummaries: [summary],
        transactions: [],
        assetEvents: events,
        lossCarryForward: 0,
        holdings: [:])

      let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(result))
      XCTAssertTrue(snapshot.contains("Rate-change split: gains to 29th October = 40; gains after 29th October = 15."))
      XCTAssertTrue(snapshot.contains("SPLIT by 2"))
      XCTAssertTrue(snapshot.contains("UNSPLIT by 2"))
      XCTAssertTrue(snapshot.contains("CAPITAL RETURN on 10 for £5"))
      XCTAssertTrue(snapshot.contains("DIVIDEND on 10 for £6"))
    }

    func testHoldingsKeepDistinctIdentifierSuffixesBesideTheirTotals() throws {
      let prefix = String(repeating: "W", count: 16)
      let rows = try InputParser.parse(content: """
      BUY 01/01/2020 \(prefix)1 2 11 0
      BUY 01/01/2020 \(prefix)2 3 22 0
      """)
      let result = try CGTEngine.calculate(inputData: rows)
      let columns = try self.holdingColumns(result)
      XCTAssertEqual(columns, [prefix + "1" + prefix + "2", "23", "£11£22", "£22£66"])
    }

    func testWideHoldingAmountsRemainCompleteInsideTheTable() throws {
      let price = "123456789012345678901234567890123456"
      let units = "12345678901234567890123456789"
      let input = try InputParser.parse(content: """
      BUY 01/01/2020 A 1 \(price) 0
      BUY 01/01/2020 B \(units) 1 0
      """)
      let result = try CGTEngine.calculate(inputData: input)
      let columns = try self.holdingColumns(result)
      XCTAssertEqual(columns, ["AB", "1" + units, "£" + price + "£1", "£" + price + "£" + units])
    }

    func testTableWrapsWidePricesAcrossPagesWithoutDroppingDigits() throws {
      // A long asset leaves no spare column width. Prices must wrap within their row.
      let asset = String(repeating: "W", count: 32)
      let price = "123456789012345678901234567890123456"
      let input = (1 ... 40).map { "BUY 01/01/2020 \(asset)\($0) 2 \(price) 0" }.joined(separator: "\n")
      let result = try CGTEngine.calculate(inputData: InputParser.parse(content: input))
      let columns = try self.holdingColumns(result, minimumPages: 2)
      let averages = String(repeating: "£" + price, count: 40)
      let totals = String(repeating: "£246913578024691357802469135780246912", count: 40)
      XCTAssertEqual(Array(columns.suffix(2)), [averages, totals])
    }

    /// PDFKit can interleave digits from adjacent cells in full-page text.
    /// Select each column between its actual headings, excluding the source transactions.
    private func holdingColumns(_ result: CalculationResult, minimumPages: Int = 1) throws -> [String] {
      let pdf = try XCTUnwrap(PDFDocument(data: self.renderPDF(result)))
      let titles = ["Asset", "Quantity", "Average cost per unit", "Total allowable cost"]
      var columns = Array(repeating: "", count: titles.count)
      let pages = pdf.findString("Quantity", withOptions: []).compactMap(\.pages.first)
      XCTAssertGreaterThanOrEqual(pages.count, minimumPages)
      for page in pages {
        func heading(_ title: String) -> CGRect? {
          pdf.findString(title, withOptions: []).first { $0.pages.first === page }?.bounds(for: page)
        }
        let bottom = heading("Transactions")?.maxY ?? 0
        let headings = try titles.map { try XCTUnwrap(heading($0)) }
        let boundaries = headings.map { $0.minX - 3 } + [page.bounds(for: .mediaBox).maxX]
        for index in headings.indices {
          let rect = CGRect(x: boundaries[index], y: bottom, width: boundaries[index + 1] - boundaries[index],
                            height: headings[index].minY - bottom - 1)
          let contents = try XCTUnwrap(page.selection(for: rect)?.string).filter { !$0.isWhitespace }
          XCTAssertFalse(contents.isEmpty, "Each table heading should be followed by at least one row")
          columns[index] += contents
        }
      }
      return columns
    }

    func testLargeHoldingsTableRepeatsHeadersAndPreservesEveryAssetSuffix() throws {
      let prefix = String(repeating: "LONG-ASSET-NAME-", count: 15)
      let suffixes = (0 ..< 40).map { String(format: "%02d", $0) }
      // Put the holdings section near a page break so its first row must stay with its header.
      let sales = (1 ... 5).map { "SELL 0\($0)/02/2020 A 1 11 0" }
      let buys = suffixes.map { "BUY 01/01/2020 \(prefix)\($0) 10 10 0" }
      let input = (["BUY 01/01/2020 A 5 10 0"] + sales + buys).joined(separator: "\n")
      let result = try CGTEngine.calculate(inputData: InputParser.parse(content: input))
      let columns = try self.holdingColumns(result, minimumPages: 2)
      let assets = try XCTUnwrap(columns.first)
      XCTAssertEqual(assets.filter(\.isNumber), suffixes.joined())
      XCTAssertEqual(assets.filter { $0 == "…" }.count, suffixes.count)
      XCTAssertEqual(columns.last, String(repeating: "£100", count: suffixes.count))
    }

    func testRecipientRowsRoundTripDirectlyFromPDFKit() throws {
      for asset in ["GB00TEST0000", String(repeating: "A", count: 34)] {
        let rows = try InputParser.parse(content: """
        BUY 01/01/2024 \(asset) 700 10 1
        SPOUSEOUT 01/02/2024 \(asset) 123.456789
        """)
        let result = try CGTEngine.calculate(inputData: rows)
        let pdf = try XCTUnwrap(PDFDocument(data: self.renderPDF(result)))
        let lines = try XCTUnwrap(pdf.string).components(separatedBy: .newlines)
        let index = try XCTUnwrap(lines.firstIndex(where: { $0.hasPrefix("SPOUSEIN ") }))
        XCTAssertEqual(lines.prefix(index).last, "Recipient input:")
        let row = lines[index]
        XCTAssertEqual(row, "SPOUSEIN 01/02/2024 \(asset) 123.456789 TOTALCOST 1234.744256841428571428571429")
        let recipient = try CGTEngine.calculate(inputData: InputParser.parse(content: row))
        XCTAssertEqual(recipient.holdings[asset]?.costBasis, result.spouseTransfersOut.first?.costBasis)
      }
    }

    func testRecipientLabelsStayOnTheSamePageAsTheirRows() throws {
      let input = (0 ..< 30).map { "BUY 01/01/2024 Café\($0) 1 7 1\nSPOUSEOUT 01/02/2024 Café\($0) 1" }
      let result = try CGTEngine.calculate(inputData: InputParser.parse(content: input.joined(separator: "\n")))
      let pdf = try XCTUnwrap(PDFDocument(data: self.renderPDF(result)))
      var copied: [String] = []
      for page in 0 ..< pdf.pageCount {
        let lines = try XCTUnwrap(pdf.page(at: page)?.string).components(separatedBy: .newlines)
        for (index, line) in lines.enumerated() where line.hasPrefix("SPOUSEIN ") {
          XCTAssertEqual(lines.prefix(index).last, "Recipient input:")
          copied.append(line)
        }
      }
      XCTAssertEqual(copied.count, 30)
      let recipient = try CGTEngine.calculate(inputData: InputParser.parse(content: copied.joined(separator: "\n")))
      for index in 0 ..< 30 {
        XCTAssertEqual(recipient.holdings["Café\(index)"]?.costBasis, 8)
      }
    }

    func testOversizedRecipientRowPreservesEveryDigitWithCopyGuidance() throws {
      let asset = String(repeating: "LONG", count: 75)
      let rows = try InputParser.parse(content: """
      BUY 01/01/2024 \(asset) 700 10 1
      SPOUSEOUT 01/02/2024 \(asset) 123.456789
      """)
      let result = try CGTEngine.calculate(inputData: rows)
      let pdf = try XCTUnwrap(PDFDocument(data: self.renderPDF(result)))
      let text = try XCTUnwrap(pdf.string)
      XCTAssertTrue(text.contains("copy the complete row from the text report"))
      let compact = text.filter { !$0.isWhitespace }
      XCTAssertTrue(compact.contains("SPOUSEIN01/02/2024\(asset)123.456789TOTALCOST1234.744256841428571428571429"))
    }

    func testPDFSnapshotIncludesSpouseTransfersOutSectionWhenPresent() throws {
      let transferTx = TestSupport.spouseOut("01/02/2024", "FUND", 40)
      let transfer = SpouseTransferOut(transaction: transferTx, costBasis: 420.25)
      let result = CalculationResult(
        taxYearSummaries: [],
        transactions: [transferTx],
        assetEvents: [],
        lossCarryForward: 0,
        holdings: [:],
        spouseTransfersOut: [transfer])

      let snapshot = try self.extractPDFSnapshotText(from: self.renderPDF(result))

      XCTAssertTrue(snapshot.contains("Spouse Transfers Out"))
      XCTAssertTrue(snapshot.contains("01/02/2024 SPOUSEOUT 40 of FUND"))
      XCTAssertTrue(snapshot.contains("transferred cost basis £420.25"))
      XCTAssertTrue(snapshot.contains("informational"))
      XCTAssertTrue(snapshot.contains("Recipient input:\nSPOUSEIN 01/02/2024 FUND 40 TOTALCOST 420.25"))
    }

    func testLongAssetFitsTheDisposalTitleAndTheTransactionList() throws {
      let asset = String(repeating: "W", count: 120)
      let input = try InputParser.parse(content: """
      BUY 01/01/2020 \(asset) 1 10 0
      SELL 01/03/2020 \(asset) 1 12 0
      """)
      let result = try CGTEngine.calculate(inputData: input)
      let pdf = try XCTUnwrap(PDFDocument(data: self.renderPDF(result)))
      // The full PDF string can include glyphs outside the page. Read the visible region only.
      let visible = try self.visibleContent(pdf).filter { !$0.isWhitespace }
      XCTAssertTrue(visible.contains("SOLD1\(asset)on01/03/2020"))
      XCTAssertTrue(visible.contains("BOUGHT1of\(asset)at£10"))
      XCTAssertTrue(visible.contains("SOLD1of\(asset)at£12"))
    }

    func testOneOversizedTransactionContinuesAcrossPagesWithoutLosingText() throws {
      let asset = String(repeating: "W", count: 7600)
      let input = try InputParser.parse(content: "BUY 01/01/2020 \(asset) 1 10 0")
      let pdf = try XCTUnwrap(PDFDocument(data: self.renderPDF(CGTEngine.calculate(inputData: input))))
      let visible = try self.visibleContent(pdf)
      XCTAssertTrue(visible.contains("Transactions (cont.)"))
      let joined = visible.replacingOccurrences(of: "Transactions (cont.)", with: "").filter { !$0.isWhitespace }
      XCTAssertTrue(joined.contains("BOUGHT1of\(asset)at£10with£0expenses"))
      XCTAssertTrue(joined.contains("AssetEventsNONE"))
    }

    private func visibleContent(_ pdf: PDFDocument) throws -> String {
      try (0 ..< pdf.pageCount).map { i in
        let page = try XCTUnwrap(pdf.page(at: i))
        return try XCTUnwrap(page.selection(for: page.bounds(for: .mediaBox))?.string)
      }.joined(separator: "\n")
    }

    func testLargeDisposalPaginatesTheEntireCalculation() throws {
      // Ordinary same-day buys would collapse into one line. Spouse handoffs stay distinct.
      let purchases = String(repeating: "SPOUSEIN 01/07/2022 A 1 10\n", count: 500)
      let input = try InputParser.parse(content: purchases + "SELL 01/07/2022 A 500 12 0")
      let result = try CGTEngine.calculate(inputData: input)
      let data = try self.renderPDF(result)
      let pdf = try XCTUnwrap(PDFDocument(data: data))
      let contents = try XCTUnwrap(pdf.string).filter { !$0.isWhitespace }
      let expected = try XCTUnwrap(TextReportFormatter().format(result).components(separatedBy: "\n\n")
        .first { $0.contains("Calculation:") }?.components(separatedBy: "Calculation:").last)
      XCTAssertTrue(contents.contains(String(expected.filter { !$0.isWhitespace })))
      XCTAssertEqual(contents.components(separatedBy: "(1*10+0)").count - 1, 500)
      XCTAssertTrue(contents.contains("=1000TaxReturnInformation"))
    }

    private func makePDFFormatter() throws -> PDFReportFormatter {
      try PDFReportFormatter(generatedAt: DateParser.parse("08/03/2026"))
    }

    private func renderPDF(_ result: CalculationResult) throws -> Data {
      let rendered = try self.makePDFFormatter().render(result)
      switch rendered {
      case .binary(let data):
        return data
      case .text:
        XCTFail("Expected PDF binary output")
        return Data()
      }
    }

    private func extractPDFSnapshotText(from data: Data) throws -> String {
      let document = try XCTUnwrap(PDFDocument(data: data), "Unable to parse PDF data")
      let pages = (0 ..< document.pageCount).compactMap { pageIndex -> String? in
        guard let text = document.page(at: pageIndex)?.string else {
          return nil
        }
        return self.normalizeSnapshotText(text)
      }
      return pages.enumerated()
        .map { index, text in
          "--- PAGE \(index + 1) ---\n\(text)"
        }
        .joined(separator: "\n\n")
    }

    private func assertSnapshot(named name: String, actual: String) throws {
      let sourceRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      let sourceSnapshot = sourceRoot.appendingPathComponent("TestData/PDFSnapshots/\(name).txt")

      if ProcessInfo.processInfo.environment["CGTCALC_RECORD"] == "PDFSnapshots/\(name).txt" {
        try FileManager.default.createDirectory(
          at: sourceSnapshot.deletingLastPathComponent(),
          withIntermediateDirectories: true)
        try actual.write(to: sourceSnapshot, atomically: true, encoding: .utf8)
        return
      }

      let expected = try String(contentsOf: sourceSnapshot, encoding: .utf8)
      XCTAssertEqual(actual, expected, "PDF snapshot mismatch for \(name)")
    }

    private func normalizeSnapshotText(_ text: String) -> String {
      text
        .replacingOccurrences(of: "\r\n", with: "\n")
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { line in
          line.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        }
        .joined(separator: "\n")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }
#endif
