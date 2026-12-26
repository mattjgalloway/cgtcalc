import Foundation

/// Distinct asset keys that may be alternate spellings of one security.
public struct AssetCaseWarning: Equatable, Sendable {
  public let identifiers: [String]
  /// First physical line of each spelling when parsed from text. Empty for structured input.
  public let firstLines: [String: Int]
}

public extension CalculationInputValidator {
  /// Check already parsed rows without changing pool identifiers.
  static func assetCaseWarnings(in rows: [InputData]) -> [AssetCaseWarning] {
    self.assetCaseWarnings(identifiers: Set(rows.lazy.map(\.asset)))
  }

  /// Include trades and events in the same advisory check for direct Swift callers.
  static func assetCaseWarnings(transactions: [Transaction], assetEvents: [AssetEvent]) -> [AssetCaseWarning] {
    var identifiers = Set(transactions.lazy.map(\.asset))
    identifiers.formUnion(assetEvents.lazy.map(\.asset))
    return self.assetCaseWarnings(identifiers: identifiers)
  }

  /// Case folding is only a comparison key. Keep accents, punctuation and the original spellings.
  internal static func assetCaseWarnings(identifiers: Set<String>,
                                         firstLines: [String: Int] = [:]) -> [AssetCaseWarning]
  {
    let locale = Locale(identifier: "en_US_POSIX")
    let groups = Dictionary(grouping: identifiers) { $0.folding(options: .caseInsensitive, locale: locale) }
    return groups.values.filter { $0.count > 1 }.map { group in
      var lines: [String: Int] = [:]
      for asset in group { lines[asset] = firstLines[asset] }
      return AssetCaseWarning(identifiers: group.sorted(), firstLines: lines)
    }.sorted { $0.identifiers.lexicographicallyPrecedes($1.identifiers) }
  }
}
