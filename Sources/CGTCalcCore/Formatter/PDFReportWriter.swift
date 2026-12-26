#if os(macOS)
  import CoreGraphics
  import CoreText
  import Foundation

  enum PDFReportFormatterError: Error, CustomStringConvertible {
    case failedToCreatePDFData

    var description: String {
      switch self {
      case .failedToCreatePDFData:
        "Unable to create PDF data."
      }
    }
  }

  public struct PDFReportFormatter: ReportFormatter {
    struct TaxReturnEntry {
      let rows: [(label: String, value: String)]
      let exactTotalsLine: String?
      let specialLine: String?
    }

    private let pageWidth: CGFloat = 595
    private let pageHeight: CGFloat = 842
    private let margin: CGFloat = 36
    private let contentWidth: CGFloat = 523
    private let rowHeight: CGFloat = 20
    private let sectionSpacing: CGFloat = 18
    private let sectionHeaderHeight: CGFloat = 24

    private let colorPrimary = CGColor(red: 0.08, green: 0.23, blue: 0.43, alpha: 1)
    private let colorHeaderFill = CGColor(red: 0.93, green: 0.96, blue: 1.0, alpha: 1)
    private let colorAltRowFill = CGColor(red: 0.98, green: 0.99, blue: 1.0, alpha: 1)
    private let colorBorder = CGColor(gray: 0.82, alpha: 1)
    private let colorText = CGColor(gray: 0.1, alpha: 1)
    private let colorMuted = CGColor(gray: 0.45, alpha: 1)

    private let titleFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 20, nil)
    private let sectionFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 12, nil)
    private let bodyFont = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
    private let bodyBoldFont = CTFontCreateWithName("Helvetica-Bold" as CFString, 10, nil)
    private let smallFont = CTFontCreateWithName("Helvetica" as CFString, 9, nil)
    private let monoFont = CTFontCreateWithName("Menlo-Regular" as CFString, 9.5, nil)
    private let compactMonoFont = CTFontCreateWithName("Menlo-Regular" as CFString, 9, nil)
    private let generatedAt: Date
    public init(generatedAt: Date = Date()) {
      self.generatedAt = generatedAt
    }

    public func render(_ result: CalculationResult) throws -> FormattedReport {
      let document = ReportDocument(result: result)
      guard let data = CFDataCreateMutable(nil, 0),
            let consumer = CGDataConsumer(data: data)
      else {
        throw PDFReportFormatterError.failedToCreatePDFData
      }

      var mediaBox = CGRect(x: 0, y: 0, width: self.pageWidth, height: self.pageHeight)
      guard let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
        throw PDFReportFormatterError.failedToCreatePDFData
      }

      var layout = PDFLayout(
        context: context,
        pageWidth: self.pageWidth,
        pageHeight: self.pageHeight,
        margin: self.margin)
      layout.beginPage()

      self.drawTitle(&layout)
      self.drawSummary(document.summaryRows, layout: &layout)
      self.drawTaxYearDetails(document.taxYears, layout: &layout)
      self.drawTaxReturnInformation(document, layout: &layout)
      self.drawHoldings(document.holdingRows, layout: &layout)
      if !result.spouseTransfersOut.isEmpty {
        let title = "Spouse Transfers Out"
        self.drawSectionHeader(title, layout: &layout)
        let plans = document.spouseTransferRows.flatMap { row in
          [
            self.listingPlan(row.description),
            PDFTextPlan(recipientInput: row.recipientInput, width: self.contentWidth, font: self.monoFont)
          ]
        }
        self.drawMonospaceLines(plans, sectionTitle: title, layout: &layout)
      }
      self.drawListing(document.transactionLines, title: "Transactions", layout: &layout)
      self.drawListing(document.assetEventLines, title: "Asset Events", layout: &layout)

      layout.endDocument()
      return .binary(data as Data)
    }

    private func drawTitle(_ layout: inout PDFLayout) {
      layout.ensureSpace(70)
      let bandRect = CGRect(x: 0, y: 0, width: self.pageWidth, height: 56)
      layout.context.setFillColor(self.colorPrimary)
      layout.context.fill(bandRect)
      layout.drawText(
        "Capital Gains Tax Report",
        x: self.margin,
        y: 18,
        font: self.titleFont,
        color: CGColor(gray: 1, alpha: 1))
      let generatedLine = "Generated \(DateParser.format(self.generatedAt))"
      layout.drawText(generatedLine, x: self.margin, y: 42, font: self.smallFont, color: CGColor(gray: 1, alpha: 0.85))
      layout.y = 72
    }

    private func drawSummary(_ rows: [[String]], layout: inout PDFLayout) {
      let header = ReportDocument.summaryHeader
      let widths: [CGFloat] = [0.14, 0.13, 0.14, 0.17, 0.13, 0.13, 0.16]
      let values = rows.isEmpty ? [Array(repeating: "-", count: header.count)] : rows
      self.drawTable(title: "Summary", header: header, rows: values, widthRatios: widths, layout: &layout)
    }

    private func drawTaxYearDetails(_ sections: [TaxYearReportSection], layout: inout PDFLayout) {
      self.drawSectionHeader("Tax Year Details", layout: &layout)
      if sections.isEmpty {
        layout.drawText("No disposals.", x: self.margin, y: layout.y, font: self.bodyFont, color: self.colorMuted)
        layout.y += self.sectionSpacing
        return
      }

      for section in sections {
        let summary = section.summary
        let aggregate = summary.roundingMode == .aggregate
        let gainsTotal = aggregate ? "£\(section.totalGains.string)" : ReportDocument.currency(section.totalGains)
        let lossesTotal = aggregate ? "£\(section.totalLosses.string)" : ReportDocument.currency(section.totalLosses)
        let extra = section.breakEvenCount > 0 ? " " + section.breakEvenSummary : ""
        let summaryPlan = PDFTextPlan(
          "\(section.gainsCount) gains with total \(gainsTotal); \(section.lossesCount) losses with total \(lossesTotal).\(extra)",
          width: self.contentWidth, lineHeight: 12, font: self.bodyFont)
        layout.ensureSpace(max(56, summaryPlan.height + 21))
        layout.drawText(
          "Tax Year \(summary.taxYear.label)",
          x: self.margin,
          y: layout.y,
          font: self.bodyBoldFont,
          color: self.colorPrimary)
        layout.y += 15

        layout.draw(summaryPlan, x: self.margin, y: layout.y, color: self.colorText)
        layout.y += summaryPlan.height + 6

        for (index, entry) in section.disposals.enumerated() {
          let disposal = entry.disposal
          let prefix = entry.gain >= 0 ? "GAIN" : "LOSS"
          let amount = aggregate ? "£\(abs(entry.gain).string)" : ReportDocument.currency(abs(entry.gain))
          let outcome = entry.isBreakEven ? "BREAK-EVEN" : "\(prefix) \(amount)"
          let title = "\(index + 1). SOLD \(disposal.sellTransaction.quantity) \(disposal.sellTransaction.asset) on \(DateParser.format(disposal.sellTransaction.date)) - \(outcome)"
          var detailLines: [String] = []
          for match in entry.acquisitionMatches {
            let label = match.kind == .sameDay ? "Same day" : "Bed & breakfast"
            let restructureSuffix = match.restructureMultiplier != 1 ?
              " with restructure multiplier \(match.restructureMultiplier.rounded(to: 5).string)" :
              ""
            let offsetSuffix = match.eventAdjustment != 0 ?
              " with offset of £\(entry.displayed(abs(match.eventAdjustment), places: 2).string)" : ""
            detailLines.append(
              "\(label): \(match.quantity) at £\(entry.displayed(match.purchasePrice, units: match.quantity).string) on \(DateParser.format(match.date))\(restructureSuffix)\(offsetSuffix)")
          }

          if let detail = entry.section104Detail {
            detailLines.append("Section 104: \(detail)")
          }

          let calculationLine = self.detailedCalculationLine(for: entry)
          let titlePlan = PDFTextPlan(title, width: self.contentWidth - 16, lineHeight: 12, font: self.bodyBoldFont)
          let details = detailLines.map {
            PDFTextPlan($0, width: self.contentWidth - 24, lineHeight: 11, font: self.bodyFont)
          }
          let calculation = PDFTextPlan(calculationLine, width: self.contentWidth - 24,
                                        lineHeight: 11, font: self.bodyFont)
          let detailsHeight = details.reduce(CGFloat.zero) { $0 + $1.height + 2 }
          let contentHeight = titlePlan.height + 4 + detailsHeight + calculation.height
          let measuredCardHeight = 8 + contentHeight + 8 + 8 // Top and bottom padding, then the gap between cards.
          let maxCardHeight = layout.pageHeight - (layout.margin * 2)

          if measuredCardHeight > maxCardHeight {
            layout.ensureSpace(30)
            self.drawUnboxedDisposal(
              title: title,
              detailLines: detailLines,
              calculationLine: calculationLine,
              layout: &layout)
            layout.y += 8
            continue
          }

          layout.ensureSpace(measuredCardHeight + 2)
          let cardStart = layout.y
          layout.draw(titlePlan, x: self.margin + 8, y: layout.y + 8, color: self.colorText)
          layout.y += titlePlan.height + 12
          for detail in details {
            layout.draw(detail, x: self.margin + 16, y: layout.y, color: self.colorText)
            layout.y += detail.height + 2
          }
          layout.draw(calculation, x: self.margin + 16, y: layout.y, color: self.colorMuted)
          layout.y += calculation.height + 8

          let cardHeight = layout.y - cardStart
          layout.context.setStrokeColor(self.colorBorder)
          layout.context.stroke(CGRect(x: self.margin, y: cardStart, width: self.contentWidth, height: cardHeight))
          layout.y += 8
        }

        layout.y += 4
      }
    }

    private func drawTaxReturnInformation(_ document: ReportDocument, layout: inout PDFLayout) {
      self.drawSectionHeader("Tax Return Information", layout: &layout)
      let intro = PDFTextPlan(document.taxReturnNote, width: self.contentWidth, lineHeight: 11, font: self.smallFont)
      layout.draw(intro, x: self.margin, y: layout.y, color: self.colorMuted)
      layout.y += intro.height + 8

      if document.taxYears.isEmpty {
        layout.drawText("None.", x: self.margin, y: layout.y, font: self.bodyFont, color: self.colorMuted)
        layout.y += self.sectionSpacing
        return
      }

      for year in document.taxYears {
        let summary = year.summary
        let entry = self.taxReturnEntry(for: summary)
        let rows = entry.rows
        let notes = [entry.exactTotalsLine, entry.specialLine].compactMap(\.self).map {
          PDFTextPlan($0, width: self.contentWidth - 20, lineHeight: 11, font: self.smallFont)
        }
        let rowHeight: CGFloat = 18
        let headerHeight: CGFloat = 20
        let notesHeight = notes.reduce(CGFloat.zero) { $0 + $1.height + 8 }
        let cardHeight = headerHeight + (CGFloat(rows.count) * rowHeight) + notesHeight + 8
        layout.ensureSpace(cardHeight + 8)

        let cardX = self.margin
        let cardY = layout.y
        let cardRect = CGRect(x: cardX, y: cardY, width: self.contentWidth, height: cardHeight)
        layout.context.setFillColor(CGColor(gray: 1, alpha: 1))
        layout.context.fill(cardRect)
        layout.context.setStrokeColor(self.colorBorder)
        layout.context.stroke(cardRect)

        let headRect = CGRect(x: cardX, y: cardY, width: self.contentWidth, height: headerHeight)
        layout.context.setFillColor(self.colorHeaderFill)
        layout.context.fill(headRect)
        layout.context.setStrokeColor(self.colorBorder)
        layout.context.stroke(headRect)
        layout.drawText(
          "Tax Year \(summary.taxYear.label)",
          x: cardX + 8,
          y: cardY + 4,
          font: self.bodyBoldFont,
          color: self.colorPrimary)

        var rowY = cardY + headerHeight
        for (index, row) in rows.enumerated() {
          let rowRect = CGRect(x: cardX, y: rowY, width: self.contentWidth, height: rowHeight)
          if index.isMultiple(of: 2) {
            layout.context.setFillColor(self.colorAltRowFill)
            layout.context.fill(rowRect)
          }
          layout.context.setStrokeColor(self.colorBorder)
          layout.context.stroke(rowRect)

          layout.drawText(row.label, x: cardX + 8, y: rowY + 3, font: self.bodyFont, color: self.colorText)
          layout.drawRightAlignedText(
            row.value,
            maxX: cardX + self.contentWidth - 8,
            y: rowY + 3,
            font: self.bodyBoldFont,
            color: self.colorText)
          rowY += rowHeight
        }

        for note in notes {
          layout.draw(note, x: cardX + 10, y: rowY + 4, color: self.colorMuted)
          rowY += note.height + 8
        }

        layout.y = max(layout.y + cardHeight, rowY) + 8
      }
      layout.y += 4
    }

    private func drawHoldings(_ holdings: [ReportDocument.HoldingRow], layout: inout PDFLayout) {
      if holdings.isEmpty {
        self.drawSectionHeader("Holdings", layout: &layout)
        layout.drawText("None.", x: self.margin, y: layout.y, font: self.bodyFont, color: self.colorMuted)
        layout.y += self.sectionSpacing
        return
      }

      let header = ["Asset", "Quantity", "Average cost basis"]
      let widths: [CGFloat] = [0.46, 0.24, 0.30]
      let rows = holdings.map { [$0.asset, $0.quantity, $0.averageCost] }
      self.drawTable(title: "Holdings", header: header, rows: rows, widthRatios: widths, layout: &layout)
    }

    private func drawListing(_ lines: [String], title: String, layout: inout PDFLayout) {
      self.drawSectionHeader(title, layout: &layout)
      if lines.isEmpty {
        layout.drawText("NONE", x: self.margin, y: layout.y, font: self.monoFont, color: self.colorMuted)
        layout.y += self.sectionSpacing
        return
      }
      self.drawMonospaceLines(lines.lazy.map(self.listingPlan), sectionTitle: title, layout: &layout)
    }

    private func drawSectionHeader(_ title: String, layout: inout PDFLayout) {
      layout.ensureSpace(26)
      layout.context.setFillColor(self.colorHeaderFill)
      layout.context.fill(CGRect(x: self.margin, y: layout.y, width: self.contentWidth, height: 20))
      layout.drawText(title, x: self.margin + 8, y: layout.y + 5, font: self.sectionFont, color: self.colorPrimary)
      layout.y += self.sectionHeaderHeight
    }

    private func drawTable(
      title: String,
      header: [String],
      rows: [[String]],
      widthRatios: [CGFloat],
      layout: inout PDFLayout)
    {
      let plan = PDFTablePlan(header: header, rows: rows, widths: widthRatios.map { self.contentWidth * $0 },
                              font: self.bodyFont, headerFont: self.bodyBoldFont)
      // A multi-page table only needs room for its headings and first row to get started.
      let tableHeight = plan.rows.reduce(self.rowHeight + 6) { $0 + $1.height }
      let fitsOnPage = tableHeight + self.sectionHeaderHeight <= layout.pageHeight - 2 * layout.margin
      if !fitsOnPage {
        layout.ensureSpace(self.sectionHeaderHeight + self.rowHeight + (plan.rows.first?.height ?? 0) + 2)
      }
      self.drawSectionHeader(title, layout: &layout)
      if fitsOnPage { layout.ensureSpace(tableHeight) }
      self.drawTableHeader(header: header, widths: plan.widths, layout: &layout)

      for (rowIndex, row) in plan.rows.enumerated() {
        if layout.ensureSpace(row.height + 2) {
          self.drawTableHeader(header: header, widths: plan.widths, layout: &layout)
        }
        var x = self.margin
        if rowIndex.isMultiple(of: 2) {
          layout.context.setFillColor(self.colorAltRowFill)
          layout.context.fill(CGRect(x: self.margin, y: layout.y, width: self.contentWidth, height: row.height))
        }
        for (columnIndex, lines) in row.cells.enumerated() {
          let rect = CGRect(x: x, y: layout.y, width: plan.widths[columnIndex], height: row.height)
          layout.context.setStrokeColor(self.colorBorder)
          layout.context.stroke(rect)
          let cell = rect.insetBy(dx: PDFTablePlan.insetX, dy: PDFTablePlan.insetY)
          if columnIndex == 0, let label = lines.first {
            layout.drawTruncatedText(label, in: cell, font: self.bodyFont, color: self.colorText)
          } else {
            for (index, line) in lines.enumerated() {
              layout.drawText(line, x: cell.minX, y: cell.minY + CGFloat(index) * PDFTablePlan.lineHeight,
                              font: self.bodyFont, color: self.colorText)
            }
          }
          x += rect.width
        }
        layout.y += row.height
      }

      layout.y += self.sectionSpacing - 4
    }

    private func drawTableHeader(header: [String], widths: [CGFloat], layout: inout PDFLayout) {
      var x = self.margin
      for (index, column) in header.enumerated() {
        let rect = CGRect(x: x, y: layout.y, width: widths[index], height: self.rowHeight)
        layout.context.setFillColor(self.colorHeaderFill)
        layout.context.fill(rect)
        layout.context.setStrokeColor(self.colorBorder)
        layout.context.stroke(rect)
        layout.drawTruncatedText(
          column,
          in: rect.insetBy(dx: PDFTablePlan.insetX, dy: PDFTablePlan.insetY),
          font: self.bodyBoldFont,
          color: self.colorText)
        x += widths[index]
      }
      layout.y += self.rowHeight
    }

    private func drawUnboxedDisposal(
      title: String,
      detailLines: [String],
      calculationLine: String,
      layout: inout PDFLayout)
    {
      layout.flow(title, indent: 0, lineHeight: 12, font: self.bodyBoldFont, color: self.colorText)
      layout.y += 4
      for line in detailLines {
        layout.flow(line, indent: 8, lineHeight: 11, font: self.bodyFont, color: self.colorText)
        layout.y += 2
      }
      layout.flow(calculationLine, indent: 8, lineHeight: 11, font: self.bodyFont, color: self.colorMuted)
      layout.y += 4
      layout.context.setStrokeColor(self.colorBorder)
      layout.context.strokeLineSegments(
        between: [
          CGPoint(x: self.margin, y: layout.y),
          CGPoint(x: self.margin + self.contentWidth, y: layout.y)
        ])
    }

    func detailedCalculationLine(for entry: DisposalReportEntry) -> String {
      entry.calculationLine
    }

    func taxReturnEntry(for summary: TaxYearSummary) -> TaxReturnEntry {
      let taxReturn = summary.taxReturnMath

      let rows: [(label: String, value: String)] = [
        ("Disposals", String(taxReturn.disposalsCount)),
        ("Proceeds", taxReturn.proceeds.string),
        ("Allowable costs", taxReturn.allowableCosts.string),
        ("Total gains", taxReturn.totalGains.string),
        ("Total losses", taxReturn.totalLosses.string),
        ("Brought-forward losses used", summary.broughtForwardLossesUsed.string),
        ("Losses to carry forward", summary.lossCarryForward.string)
      ]

      let splitLabel = summary.roundingMode == .aggregate ? "Rate-adjustment workings (before losses and exemption)" : "Rate-change split"
      let specialLine = taxReturn.specialRateSplit.map { split in
        "\(splitLabel): gains to \(split.label) = \(split.gainsToAndIncludingLabelDate.string); gains after \(split.label) = \(split.gainsAfterLabelDate.string)."
      }

      return TaxReturnEntry(rows: rows, exactTotalsLine: taxReturn.exactTotalsLine, specialLine: specialLine)
    }

    /// Plan each source line using the same fonts as the PDF drawing pass.
    private func listingPlan(_ line: String) -> PDFTextPlan {
      PDFTextPlan(line, width: self.contentWidth, lineHeight: 11.5,
                  font: self.monoFont, compactFont: self.compactMonoFont)
    }

    /// Keep a measured row together on one page whenever possible.
    private func drawMonospaceLines(_ plans: some Sequence<PDFTextPlan>, sectionTitle: String,
                                    layout: inout PDFLayout)
    {
      let available = layout.pageHeight - 2 * layout.margin - self.sectionHeaderHeight
      let continuation = "\(sectionTitle) (cont.)"
      for plan in plans {
        // Keep a normal row together. A single long transaction may need several pages.
        if plan.height + 2 <= available, layout.ensureSpace(plan.height + 2) {
          self.drawSectionHeader(continuation, layout: &layout)
        }
        for fragment in plan.lines {
          if layout.ensureSpace(plan.lineHeight) {
            self.drawSectionHeader(continuation, layout: &layout)
          }
          layout.drawText(fragment, x: self.margin, y: layout.y, font: plan.font, color: self.colorText)
          layout.y += plan.lineHeight
        }
        layout.y += 2
      }
      layout.y += self.sectionSpacing - 6
    }
  }
#endif
