import Foundation

public enum CalculationInputError: Error, LocalizedError, Equatable {
  case invalidValue(rowType: String, asset: String, date: Date, field: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .invalidValue(let rowType, let asset, let date, let field, let reason):
      let name = asset.isEmpty ? "<empty asset>" : InputCharacters.escaped(asset)
      let when = date.timeIntervalSinceReferenceDate.isFinite ? " on \(DateParser.format(date))" : ""
      return "Invalid \(rowType) input for \(name)\(when): \(field) \(reason)"
    }
  }
}

/// Each grouped row claims its contributing input IDs as well as its own ID.
struct SourceIdentities {
  private var seen = Set<UUID>()

  /// A distribution group retains its first source ID. A merged sale has a new one.
  mutating func insert(_ id: UUID, sources: [UUID]) -> Bool {
    if sources.count == 1, sources.first == id { return self.seen.insert(id).inserted }
    let group = Set(sources)
    guard group.count == sources.count, !self.seen.contains(id), self.seen.isDisjoint(with: group) else {
      return false
    }
    self.seen.formUnion(group)
    self.seen.insert(id)
    return true
  }
}

public enum CalculationInputValidator {
  /// Check individual scalars so a hidden character cannot create a second, visually identical pool.
  static func assetValidationReason(for asset: String) -> String? {
    guard !asset.isEmpty, !asset.unicodeScalars.contains(where: \.properties.isWhitespace) else {
      return "must be a single non-empty token without whitespace"
    }
    for scalar in asset.unicodeScalars {
      if let code = InputCharacters.controlOrFormatCode(scalar) {
        return "contains an invisible or control character (\(code))"
      }
    }
    return nil
  }

  /// Field semantics are identical for text input and direct Swift callers.
  enum NumericField: String {
    case quantity, price, expenses, amount, value, multiplier
    case eriRate = "ERI per unit"
    case totalCost = "explicit total cost"
    case totalValue = "explicit total value"
    case oldUnits = "ratio old units"
    case newUnits = "ratio new units"

    func validationReason(for value: Decimal) -> String? {
      guard value.isFinite else { return "must be finite" }
      switch self {
      case .quantity, .amount, .multiplier, .oldUnits, .newUnits:
        return value > 0 ? nil : "must be greater than zero"
      case .price, .expenses, .totalCost, .totalValue, .value, .eriRate:
        return value >= 0 ? nil : "must not be negative"
      }
    }
  }

  public static func validate(transactions: [Transaction], assetEvents: [AssetEvent]) throws {
    var transactionIDs = SourceIdentities()
    for transaction in transactions {
      guard transactionIDs.insert(transaction.id, sources: transaction.sourceIDs) else {
        throw CalculationInputError.invalidValue(
          rowType: transaction.type.rawValue, asset: transaction.asset, date: transaction.date,
          field: "id", reason: "must be unique among transactions")
      }
      let row = try Row(type: transaction.type.rawValue, asset: transaction.asset, date: transaction.date)
      try row.validate(transaction.quantity, as: .quantity)
      try row.validate(transaction.price, as: .price)
      try row.validate(transaction.expenses, as: .expenses)
      if transaction.type == .spouseOut {
        try row.validateTransferOutPricing(transaction)
        continue
      }
      if let cost = transaction.explicitTotalCost {
        try row.validate(cost, as: .totalCost)
      }
      if transaction.explicitTotalValue == nil, transaction.explicitTotalCost == nil {
        let value = transaction.totalValue
        guard value.isFinite, transaction.totalCost.isFinite, value > 0 || transaction.price == 0 else {
          throw ArithmeticRangeError()
        }
      }
      if let value = transaction.explicitTotalValue {
        try row.validate(value, as: .totalValue)
      }
    }

    var eventIDs = SourceIdentities()
    var reportingPeriods = Set<CalculationTimeline.DayKey>()
    for event in assetEvents {
      guard eventIDs.insert(event.id, sources: event.sourceIDs) else {
        throw CalculationInputError.invalidValue(
          rowType: event.type.rawValue, asset: event.asset, date: event.date,
          field: "id", reason: "must be unique among asset events")
      }
      let row = try Row(type: event.type.rawValue, asset: event.asset, date: event.date)
      switch event.kind {
      case .eri(let perUnit):
        try row.validate(perUnit, as: .eriRate)
        let period = CalculationTimeline.dayKey(asset: event.asset, date: event.date)
        guard reportingPeriods.insert(period).inserted else {
          throw CalculationInputError.invalidValue(
            rowType: event.type.rawValue, asset: event.asset, date: event.date,
            field: "reporting period end", reason: "must be unique for this asset")
        }
      case .capitalReturn(let amount, let value), .dividend(let amount, let value):
        try row.validate(amount, as: .amount)
        try row.validate(value, as: .value)
      case .split(let multiplier), .unsplit(let multiplier):
        try row.validate(multiplier, as: .multiplier)
      case .restruct(let oldUnits, let newUnits):
        try row.validate(oldUnits, as: .oldUnits)
        try row.validate(newUnits, as: .newUnits)
      }
    }
  }

  /// Attach the structured caller's context to a field failure.
  private struct Row {
    let type: String
    let asset: String
    let date: Date

    init(type: String, asset: String, date: Date) throws {
      guard date.timeIntervalSinceReferenceDate.isFinite else {
        throw CalculationInputError.invalidValue(
          rowType: type, asset: asset, date: date, field: "date", reason: "must be finite")
      }
      if let reason = CalculationInputValidator.assetValidationReason(for: asset) {
        throw CalculationInputError.invalidValue(
          rowType: type,
          asset: asset,
          date: date,
          field: "asset",
          reason: reason)
      }
      self.type = type
      self.asset = asset
      self.date = date
    }

    /// Outgoing transfers take their basis entirely from matching, including when the basis is zero.
    func validateTransferOutPricing(_ transaction: Transaction) throws {
      let field: NumericField
      if transaction.price != 0 {
        field = .price
      } else if transaction.expenses != 0 {
        field = .expenses
      } else if transaction.explicitTotalCost != nil {
        field = .totalCost
      } else if transaction.explicitTotalValue != nil {
        field = .totalValue
      } else {
        return
      }
      let requirement = field == .price || field == .expenses ? "must be zero" : "must be omitted"
      throw CalculationInputError.invalidValue(
        rowType: self.type, asset: self.asset, date: self.date, field: field.rawValue,
        reason: requirement + " because matching determines the transferred cost")
    }

    func validate(_ value: Decimal, as field: NumericField) throws {
      if let reason = field.validationReason(for: value) {
        throw CalculationInputError.invalidValue(rowType: self.type, asset: self.asset, date: self.date,
                                                 field: field.rawValue, reason: reason)
      }
    }
  }
}
