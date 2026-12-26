#if os(macOS)
  import CoreGraphics
  import CoreText
  import Foundation

  /// Text measurements and page limits can be checked without drawing into a PDF.
  struct PDFTextPlan {
    let lines: [String]
    let font: CTFont
    let lineHeight: CGFloat
    var height: CGFloat { CGFloat(self.lines.count) * self.lineHeight }

    /// Use the preferred breaks where they fit. Listings may use a compact font
    /// for a slightly wide row. Longer tokens always wrap at measured boundaries.
    init(_ text: String, width: CGFloat, lineHeight: CGFloat, font: CTFont, compactFont: CTFont? = nil) {
      let preferred = text.components(separatedBy: "\n").flatMap { Self.preferredLines($0, width: width) }
      let widths = preferred.map { Self.width($0, font: font) }
      self.lineHeight = lineHeight
      if let compactFont, widths.contains(where: { $0 > width }),
         preferred.allSatisfy({ Self.width($0, font: compactFont) <= width })
      {
        self.font = compactFont
        self.lines = preferred
      } else {
        self.font = font
        self.lines = zip(preferred, widths).flatMap { line, measured in
          measured <= width ? [line] : Self.lines(line, width: width, font: font)
        }
      }
    }

    /// Keep the label and the complete, parseable input together. Only wrap as a last resort.
    init(recipientInput: String, width: CGFloat, font: CTFont) {
      self.lineHeight = 11.5
      let compact = CTFontCreateCopyWithAttributes(font, 8, nil, nil)
      if let fitting = [font, compact].first(where: { Self.width(recipientInput, font: $0) <= width }) {
        self.font = fitting
        self.lines = ["Recipient input:", recipientInput]
      } else {
        self.font = font
        self.lines = ["Recipient input (copy the complete row from the text report):"]
          + Self.lines(recipientInput, width: width, font: font)
      }
    }

    static func fits(at y: CGFloat, height: CGFloat, pageHeight: CGFloat, margin: CGFloat) -> Bool {
      y + height <= pageHeight - margin
    }

    /// Measure using the same typeface and size as the rendered line.
    static func width(_ text: String, font: CTFont) -> CGFloat {
      let string = NSAttributedString(
        string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
      let line = CTLineCreateWithAttributedString(string)
      return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// Break long tokens at a cluster boundary. The typesetter returns UTF-16 offsets.
    static func lines(_ text: String, width: CGFloat, font: CTFont) -> [String] {
      let string = NSAttributedString(
        string: text,
        attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
      let typesetter = CTTypesetterCreateWithAttributedString(string)
      var lines: [String] = []
      var index = 0
      while index < string.length {
        let length = CTTypesetterSuggestLineBreak(typesetter, index, Double(width))
        let count = length > 0 ? length : (text as NSString).rangeOfComposedCharacterSequence(at: index).length
        let line = string.attributedSubstring(from: NSRange(location: index, length: count)).string
        lines.append(line)
        index += count
      }
      return lines
    }

    /// Keep the established line breaks for ordinary cards and source listings.
    private static func preferredLines(_ text: String, width: CGFloat) -> [String] {
      let maxChars = max(24, Int(width / 5.4))
      if text.count <= maxChars { return [text] }
      var lines: [String] = []
      var current = ""
      for word in text.split(separator: " ") {
        let candidate = current.isEmpty ? String(word) : current + " " + word
        if candidate.count <= maxChars {
          current = candidate
        } else {
          if !current.isEmpty { lines.append(current) }
          current = String(word)
        }
      }
      if !current.isEmpty { lines.append(current) }
      return lines
    }
  }
#endif
