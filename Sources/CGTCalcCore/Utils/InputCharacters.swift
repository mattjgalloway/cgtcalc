import Foundation

/// Shared character policy for identifier validation and diagnostic rendering.
enum InputCharacters {
  /// Identify control and format scalars, including those inside a composed character.
  static func controlOrFormatCode(_ scalar: Unicode.Scalar) -> String? {
    let category = scalar.properties.generalCategory
    guard category == .control || category == .format else { return nil }
    return String(format: "U+%04X", scalar.value)
  }

  /// Make hidden characters visible without changing the token stored in the error.
  static func escaped(_ token: String) -> String {
    var result = ""
    for scalar in token.unicodeScalars {
      if let code = self.controlOrFormatCode(scalar) {
        result += "<\(code)>"
      } else {
        result.unicodeScalars.append(scalar)
      }
    }
    return result
  }
}
