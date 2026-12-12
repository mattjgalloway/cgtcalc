#if os(macOS)
  import CoreGraphics
  import CoreText
  import Foundation

  struct PDFLayout {
    let context: CGContext
    let pageWidth: CGFloat
    let pageHeight: CGFloat
    let margin: CGFloat
    var y: CGFloat = 0

    mutating func beginPage() {
      self.context.beginPDFPage(nil)
      self.context.saveGState()
      self.context.translateBy(x: 0, y: self.pageHeight)
      self.context.scaleBy(x: 1, y: -1)
      self.context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
      self.context.setFillColor(CGColor(gray: 1, alpha: 1))
      self.context.fill(CGRect(x: 0, y: 0, width: self.pageWidth, height: self.pageHeight))
      self.y = self.margin
    }

    @discardableResult
    mutating func ensureSpace(_ requiredHeight: CGFloat) -> Bool {
      if PDFTextPlan.fits(at: self.y, height: requiredHeight, pageHeight: self.pageHeight, margin: self.margin) {
        return false
      }
      self.context.restoreGState()
      self.context.endPDFPage()
      self.beginPage()
      return true
    }

    mutating func endDocument() {
      self.context.restoreGState()
      self.context.endPDFPage()
      self.context.closePDF()
    }

    func drawText(_ text: String, x: CGFloat, y: CGFloat, font: CTFont, color: CGColor) {
      let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
      ]
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
      self.context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
      let baselineY = y + CTFontGetAscent(font)
      self.context.textPosition = CGPoint(x: x, y: baselineY)
      CTLineDraw(line, self.context)
    }

    @discardableResult
    func drawWrappedText(
      _ text: String,
      x: CGFloat,
      y: CGFloat,
      width: CGFloat,
      lineHeight: CGFloat,
      font: CTFont,
      color: CGColor) -> CGFloat
    {
      let lines = PDFTextPlan.preferredLines(text, width: width)
      var currentY = y
      for line in lines {
        self.drawText(line, x: x, y: currentY, font: font, color: color)
        currentY += lineHeight
      }
      return CGFloat(lines.count) * lineHeight
    }

    /// For unboxed disposals a single calculation may span several pages.
    /// Use the actual font to break lines, including long unbroken asset identifiers.
    mutating func flow(_ text: String, indent: CGFloat, lineHeight: CGFloat, font: CTFont, color: CGColor) {
      let x = self.margin + indent
      let width = self.pageWidth - self.margin - x
      for line in PDFTextPlan.lines(text, width: width, font: font) {
        self.ensureSpace(lineHeight)
        self.drawText(line, x: x, y: self.y, font: font, color: color)
        self.y += lineHeight
      }
    }

    func drawTruncatedText(_ text: String, in rect: CGRect, font: CTFont, color: CGColor) {
      var out = text
      while out.count > 1 {
        let attrs: [NSAttributedString.Key: Any] = [
          NSAttributedString.Key(kCTFontAttributeName as String): font
        ]
        let ns = NSAttributedString(string: out, attributes: attrs)
        let line = CTLineCreateWithAttributedString(ns)
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if lineWidth <= rect.width { break }
        out.removeLast()
      }
      if out.count < text.count, out.count > 1 {
        out.removeLast()
        out += "…"
      }
      self.drawText(out, x: rect.minX, y: rect.minY, font: font, color: color)
    }

    func drawRightAlignedText(_ text: String, maxX: CGFloat, y: CGFloat, font: CTFont, color: CGColor) {
      let attrs: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font
      ]
      let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
      let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
      let x = max(self.margin, maxX - width)
      self.drawText(text, x: x, y: y, font: font, color: color)
    }

    func measureWrappedTextHeight(_ text: String, width: CGFloat, lineHeight: CGFloat) -> CGFloat {
      let lines = PDFTextPlan.preferredLines(text, width: width)
      return CGFloat(lines.count) * lineHeight
    }
  }
#endif
