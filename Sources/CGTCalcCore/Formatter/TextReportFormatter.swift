import Foundation

// MARK: - Output Formatter

public struct TextReportFormatter {
  public init() {}

  /// Renders a full text report for a calculation result.
  /// - Parameter result: The engine output to render.
  /// - Returns: A human-readable report string.
  public func format(_ result: CalculationResult) -> String {
    let document = ReportDocument(result: result)
    var output = ""

    // Summary section
    output += self.formatSummary(document.summaryRows)

    // Tax year details
    output += "\n\n# TAX YEAR DETAILS\n\n"
    output += self.formatTaxYearDetails(document.taxYears)

    // Tax return information
    output += "\n# TAX RETURN INFORMATION\n\n"
    output += "\(document.taxReturnNote)\n\n"
    output += self.formatTaxReturnInfo(document.taxYears.map(\.summary))

    // Holdings
    output += "\n\n# HOLDINGS\n\n"
    output += self.formatLines(document.holdingRows.map {
      "\($0.asset): \($0.quantity) units acquired at \($0.averageCost) cost basis"
    })

    // Spouse transfers out
    if !result.spouseTransfersOut.isEmpty {
      output += "\n\n# SPOUSE TRANSFERS OUT\n\n"
      output += self.formatLines(document.spouseTransferRows.flatMap {
        [$0.description, "Recipient input: \($0.recipientInput)"]
      })
    }

    // Transactions
    output += "\n\n# TRANSACTIONS\n\n"
    output += self.formatLines(document.transactionLines)

    // Asset events
    output += "\n\n# ASSET EVENTS\n\n"
    output += self.formatLines(document.assetEventLines)

    return output
  }

  // MARK: - Summary

  /// Fit each column to its longest value or heading.
  private func formatSummary(_ rows: [[String]]) -> String {
    var output = "# SUMMARY\n\n"
    let headerRow = ReportDocument.summaryHeader
    let initialMaxWidths = headerRow.map(\.count)
    let maxWidths = rows.reduce(into: initialMaxWidths) { result, row in
      for i in 0 ..< result.count {
        result[i] = max(result[i], row[i].count)
      }
    }

    let builder = { (input: [String]) -> String in
      let leadingColumns = input.dropLast().enumerated().map { index, column in
        column.padding(toLength: maxWidths[index], withPad: " ", startingAt: 0)
      }
      return (leadingColumns + [input.last ?? ""]).joined(separator: "   ")
    }

    let header = builder(headerRow)
    output += header + "\n"
    let tableWidth = maxWidths.reduce(0, +) + (headerRow.count - 1) * 3
    output += String(repeating: "=", count: tableWidth) + "\n"
    for row in rows {
      output += builder(row) + "\n"
    }
    return output
  }

  // MARK: - Tax Year Details

  /// Builds the per-tax-year disposal breakdown.
  /// - Parameter summaries: Tax-year summaries to render.
  /// - Returns: The rendered tax-year details section body.
  private func formatTaxYearDetails(_ sections: [TaxYearReportSection]) -> String {
    guard !sections.isEmpty else {
      return ""
    }

    var output = ""

    for section in sections {
      let summary = section.summary
      output += "## TAX YEAR \(summary.taxYear.label)\n\n"

      output += "\(section.gainsCount) gains with total of \(section.totalGains.string).\n"
      output += "\(section.lossesCount) losses with total of \(section.totalLosses.string).\n"
      if section.breakEvenCount > 0 { output += section.breakEvenSummary + "\n" }
      output += "\n"

      for (index, entry) in section.disposals.enumerated() {
        let disposal = entry.disposal
        let gainStr = abs(entry.gain).string
        let gainLabel = entry.gain >= 0 ? "GAIN" : "LOSS"
        let outcome = entry.isBreakEven ? "at BREAK-EVEN" : "for \(gainLabel) of £\(gainStr)"

        output += "\(index + 1)) SOLD \(disposal.sellTransaction.quantity.string) of \(disposal.sellTransaction.asset) on \(DateParser.format(disposal.sellTransaction.date)) \(outcome)\n"

        output += "Matches with:\n"

        if !entry.acquisitionMatches.isEmpty {
          for match in entry.acquisitionMatches {
            let matchDate = DateParser.format(match.date)
            let restructureMultiplier = match.restructureMultiplier
            let hasRestructure = restructureMultiplier != 1
            let restructureSuffix = hasRestructure ?
              " with restructure multiplier \(restructureMultiplier.rounded(to: 5).string)" : ""
            let eventOffsetSuffix = match
              .eventAdjustment != 0 ?
              " with offset of £\(entry.displayed(abs(match.eventAdjustment), places: 2).string)" : ""
            let suffix = restructureSuffix + eventOffsetSuffix
            let label = match.kind == .sameDay ? "SAME DAY" : "BED & BREAKFAST"
            output += "  - \(label): \(match.quantity.string) bought on \(matchDate) at £\(entry.displayed(match.purchasePrice, units: match.quantity).string)\(suffix)\n"
          }
        }

        if let detail = entry.section104Detail {
          output += "  - SECTION 104: \(detail)\n"
        }

        output += "\(entry.calculationLine)\n\n"
      }
    }

    return output
  }

  // MARK: - Tax Return Info

  /// Builds the tax-return-information section for each tax year.
  /// - Parameter summaries: Tax-year summaries to render.
  /// - Returns: The rendered tax return information section body.
  private func formatTaxReturnInfo(_ summaries: [TaxYearSummary]) -> String {
    var output = ""

    for summary in summaries.sorted(by: { $0.taxYear < $1.taxYear }) {
      let taxReturn = summary.taxReturnMath
      output += "\(summary.taxYear.label): Disposals = \(taxReturn.disposalsCount), proceeds = \(taxReturn.proceeds.string), allowable costs = \(taxReturn.allowableCosts.string), total gains = \(taxReturn.totalGains.string), total losses = \(taxReturn.totalLosses.string)\n"
      output += "    > Brought-forward losses used = \(summary.broughtForwardLossesUsed.string), losses to carry forward = \(summary.lossCarryForward.string)\n"

      if let exactTotals = taxReturn.exactTotalsLine {
        output += "    > \(exactTotals)\n"
      }

      if let split = taxReturn.specialRateSplit {
        let label = summary
          .roundingMode == .aggregate ? "Rate-adjustment workings (before losses and exemption): gains" : "Gains"
        output += "    > \(label) to (and inc.) \(split.label) = \(split.gainsToAndIncludingLabelDate.string), gains after \(split.label) = \(split.gainsAfterLabelDate.string)\n"
      }
    }

    return output
  }

  /// Keep the trailing newline on source listings and empty sections.
  private func formatLines(_ lines: [String]) -> String {
    lines.isEmpty ? "NONE\n" : lines.joined(separator: "\n") + "\n"
  }
}
