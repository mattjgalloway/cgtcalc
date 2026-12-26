import Foundation

public enum CalculationError: Error, LocalizedError {
  case insufficientShares(asset: String, date: Date, requested: Decimal, matched: Decimal)
  case unsupportedInputDate(date: Date, minimumDate: Date)
  case sourceOrderOverflow(kind: String)
  case unsupportedLaterAcquisitionIdentification(
    asset: String,
    date: Date,
    requested: Decimal,
    matched: Decimal,
    firstLaterAcquisitionDate: Date)
  case invalidAssetEventAmount(asset: String, date: Date, type: AssetEventType, expected: Decimal, actual: Decimal)
  case unsupportedCapitalReturn(asset: String, date: Date, value: Decimal, availableCost: Decimal)
  case unsupportedSameDateCombination(asset: String, date: Date, rowTypes: [String])

  /// An omitted period end can leave older units in the eligible quantity.
  private static func distributionHint(type: AssetEventType, expected: Decimal, actual: Decimal) -> String {
    guard type == .capitalReturn, actual < expected else { return "" }
    return ". CAPRETURN counts units bought since the previous distribution and still held. Check for a missing earlier distribution, including an income-only payment."
  }

  /// Human-readable explanation for a calculation failure.
  public var errorDescription: String? {
    switch self {
    case .insufficientShares(let asset, let date, let requested, let matched):
      "Insufficient shares for \(asset) on \(DateParser.format(date)): tried to sell \(requested), but only \(matched) could be matched"
    case .unsupportedInputDate(let date, let minimumDate):
      "Unsupported input date \(DateParser.format(date)): dates before \(DateParser.format(minimumDate)) are not supported"
    case .sourceOrderOverflow(let kind):
      "Source-order overflow while normalizing \(kind): sourceOrder values must be less than Int.max"
    case .unsupportedLaterAcquisitionIdentification(
      let asset,
      let date,
      let requested,
      let matched,
      let firstLaterAcquisitionDate):
      "Unsupported share-identification case for \(asset) on \(DateParser.format(date)): matched \(matched) of \(requested) using same-day/30-day/Section 104 rules, and found later acquisitions from \(DateParser.format(firstLaterAcquisitionDate)). HMRC's later-acquisition fallback stage is not currently implemented."
    case .invalidAssetEventAmount(let asset, let date, let type, let expected, let actual):
      "Invalid \(type.rawValue) amount for \(asset) on \(DateParser.format(date)): expected \(expected), got \(actual)"
        + Self.distributionHint(type: type, expected: expected, actual: actual)
    case .unsupportedCapitalReturn(let asset, let date, let value, let availableCost):
      "Unsupported CAPRETURN for \(asset) on \(DateParser.format(date)): value £\(value) exceeds the £\(availableCost) remaining allowable cost attributable to the event. CAPRETURN supports fund equalisation cost reductions and cannot reduce allowable cost below zero."
    case .unsupportedSameDateCombination(let asset, let date, let rowTypes):
      "Unsupported same-date combination for \(asset) on \(DateParser.format(date)): \(rowTypes.joined(separator: ", ")). Date-only input cannot establish the event entitlement or restructure quantity basis."
    }
  }
}
