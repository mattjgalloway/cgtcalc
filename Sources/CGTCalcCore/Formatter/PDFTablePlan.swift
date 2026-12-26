#if os(macOS)
  import CoreText
  import Foundation

  /// Summary and holdings tables have one label column followed by numeric values.
  /// Use spare label space first. If a number still cannot fit, keep its lines in one row.
  struct PDFTablePlan {
    static let insetX: CGFloat = 6
    static let insetY: CGFloat = 4
    static let lineHeight: CGFloat = 12

    struct Row {
      let cells: [[String]]
      let height: CGFloat
    }

    let widths: [CGFloat]
    let rows: [Row]

    init(header: [String], rows: [[String]], widths: [CGFloat], font: CTFont, headerFont: CTFont) {
      precondition(!header.isEmpty && header.count == widths.count)
      let padding = 2 * Self.insetX
      var required = widths
      required[0] = PDFTextPlan.width(header[0], font: headerFont) + padding
      for row in rows {
        precondition(row.count == widths.count)
        for (index, value) in row.enumerated() {
          let width = PDFTextPlan.width(value, font: font).rounded(.up) + padding
          required[index] = max(required[index], width)
        }
      }

      let spare = widths.reduce(0, +) - required.reduce(0, +)
      if spare >= 0 {
        required[0] += spare
      } else {
        required = widths
      }
      self.widths = required
      self.rows = rows.map { row in
        let cells = row.enumerated().map { index, value in
          let lines = PDFTextPlan.lines(value, width: required[index] - padding, font: font)
          // Keep both ends of unusually long identifiers, including distinguishing suffixes.
          if index == 0, lines.count > 3 { return [lines[0], "…", lines[lines.count - 1]] }
          return lines
        }
        let lineCount = cells.map(\.count).max() ?? 1
        let height = CGFloat(lineCount) * Self.lineHeight + 2 * Self.insetY
        return Row(cells: cells, height: height)
      }
    }
  }
#endif
