import Foundation
import Synchronization

// MARK: - Date Formatter

public enum DateParser {
  private static let formatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "dd/MM/yyyy"
    formatter.locale = Locale(identifier: "en_GB")
    formatter.calendar = UTC.calendar
    formatter.timeZone = UTC.timeZone
    return formatter
  }()

  private static let formatterMutex = Mutex<Void>(())

  /// Parses a `dd/MM/yyyy` date string into a `Date`.
  /// - Parameter string: The raw date string from input.
  /// - Returns: The parsed date.
  public static func parse(_ string: String) throws -> Date {
    try self.formatterMutex.withLock { _ in
      try self.parseLocked(string)
    }
  }

  private static func parseLocked(_ string: String) throws -> Date {
    guard let date = self.formatter.date(from: string), self.formatter.string(from: date) == string else {
      throw ParserError.invalidDate(string)
    }
    return date
  }

  /// Formats a `Date` using the project input/output date format.
  /// - Parameter date: The date to render.
  /// - Returns: A `dd/MM/yyyy` string.
  public static func format(_ date: Date) -> String {
    self.formatterMutex.withLock { _ in
      self.formatter.string(from: date)
    }
  }
}

// MARK: - Parser Error

public enum ParserError: Error, LocalizedError {
  case invalidDate(String)
  case invalidNumber(String)
  case invalidField(line: Int, field: String, reason: String)
  case insufficientFields(line: Int, expected: Int, got: Int)
  case unknownLineType(line: Int)

  public var errorDescription: String? {
    switch self {
    case .invalidDate(let string):
      "Invalid date: \(string)"
    case .invalidNumber(let string):
      "Invalid number: \(string)"
    case .invalidField(let line, let field, let reason):
      "Line \(line): Invalid \(field): \(reason)"
    case .insufficientFields(let line, let expected, let got):
      "Line \(line): Expected \(expected) fields, got \(got)"
    case .unknownLineType(let line):
      "Line \(line): Unknown line type"
    }
  }
}

// MARK: - Input Parser

public enum InputParser {
  private static let decimalTokenPattern =
    #"^[+-]?£?(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.[0-9]+)?$"#

  /// Loads and parses calculator input rows from a UTF-8 file.
  /// - Parameter fileURL: File location for the input text.
  /// - Returns: Parsed transactions and asset events in input order.
  public static func parse(fileURL: URL) throws -> [InputData] {
    let content = try String(contentsOf: fileURL, encoding: .utf8)
    return try self.parse(content: content)
  }

  /// Parses calculator input text into transactions and asset events.
  /// - Parameter content: Raw input file contents.
  /// - Returns: Parsed rows in source order, excluding comments and blank lines.
  public static func parse(content: String) throws -> [InputData] {
    var results: [InputData] = []
    let lines = content.components(separatedBy: .newlines)
    var sourceOrder = 0

    for (index, line) in lines.enumerated() {
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      // Skip empty lines and comments
      if trimmed.isEmpty || trimmed.hasPrefix("#") {
        continue
      }

      let fields = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
      guard !fields.isEmpty else { continue }

      let data = try parseLine(fields: fields, lineNumber: index + 1, sourceOrder: sourceOrder)
      results.append(data)
      sourceOrder += 1
    }

    return results
  }

  /// Parses one tokenized input line into a typed row.
  /// - Parameters:
  ///   - fields: Whitespace-split input fields.
  ///   - lineNumber: Source line number for diagnostics.
  ///   - sourceOrder: Zero-based order among parsed rows.
  /// - Returns: A transaction or asset event.
  private static func parseLine(fields: [String], lineNumber: Int, sourceOrder: Int) throws -> InputData {
    let type = fields[0]

    switch type {
    case "BUY", "SELL":
      guard fields.count == 6 else {
        throw ParserError.insufficientFields(line: lineNumber, expected: 6, got: fields.count)
      }
      let transaction = try parseTransaction(fields: fields, lineNumber: lineNumber, sourceOrder: sourceOrder)
      return .transaction(transaction)

    case "SPOUSEIN":
      guard fields.count == 5 || fields.count == 6 else {
        throw ParserError.insufficientFields(line: lineNumber, expected: 5, got: fields.count)
      }
      if fields.count == 6, fields[4] != "TOTALCOST" {
        throw ParserError.invalidField(
          line: lineNumber,
          field: "spouse transfer basis",
          reason: "expected TOTALCOST before the exact transferred cost")
      }
      let transaction = try parseTransaction(fields: fields, lineNumber: lineNumber, sourceOrder: sourceOrder)
      return .transaction(transaction)

    case "SPOUSEOUT":
      guard fields.count == 4 else {
        throw ParserError.insufficientFields(line: lineNumber, expected: 4, got: fields.count)
      }
      let transaction = try parseTransaction(fields: fields, lineNumber: lineNumber, sourceOrder: sourceOrder)
      return .transaction(transaction)

    case "CAPRETURN", "DIVIDEND":
      guard fields.count == 5 else {
        throw ParserError.insufficientFields(line: lineNumber, expected: 5, got: fields.count)
      }
      let event = try parseAssetEvent(fields: fields, lineNumber: lineNumber, sourceOrder: sourceOrder)
      return .assetEvent(event)

    case "SPLIT", "UNSPLIT", "RESTRUCT":
      guard fields.count == 4 else {
        throw ParserError.insufficientFields(line: lineNumber, expected: 4, got: fields.count)
      }
      let event = try parseAssetEvent(fields: fields, lineNumber: lineNumber, sourceOrder: sourceOrder)
      return .assetEvent(event)

    default:
      throw ParserError.unknownLineType(line: lineNumber)
    }
  }

  /// Parses a transaction row into a transaction model.
  /// Supported forms:
  /// - BUY/SELL: `<DATE> <ASSET> <AMOUNT> <PRICE> <EXPENSES>`
  /// - SPOUSEIN: `<DATE> <ASSET> <AMOUNT> <PRICE>`
  /// - SPOUSEIN exact handoff: `<DATE> <ASSET> <AMOUNT> TOTALCOST <EXACT_TOTAL_COST>`
  /// - SPOUSEOUT: `<DATE> <ASSET> <AMOUNT>`
  /// - Parameters:
  ///   - fields: Tokenized input fields.
  ///   - lineNumber: Source line number for diagnostics.
  ///   - sourceOrder: Zero-based order among parsed rows.
  /// - Returns: A populated transaction.
  private static func parseTransaction(fields: [String], lineNumber: Int, sourceOrder: Int) throws -> Transaction {
    let transactionType: TransactionType = switch fields[0] {
    case "BUY":
      .buy
    case "SELL":
      .sell
    case "SPOUSEIN":
      .spouseIn
    default:
      .spouseOut
    }

    let date = try DateParser.parse(fields[1])
    let asset = fields[2]
    let quantity = try parseDecimal(fields[3], lineNumber: lineNumber)
    try self.validatePositive(quantity, field: "quantity", lineNumber: lineNumber)
    let price: Decimal
    let expenses: Decimal
    let explicitTotalCost: Decimal?

    switch transactionType {
    case .buy, .sell:
      price = try self.parseDecimal(fields[4], lineNumber: lineNumber)
      expenses = try self.parseDecimal(fields[5], lineNumber: lineNumber)
      explicitTotalCost = nil
    case .spouseIn:
      if fields.count == 6 {
        let totalCost = try self.parseDecimal(fields[5], lineNumber: lineNumber)
        try self.validateNonNegative(totalCost, field: "total cost", lineNumber: lineNumber)
        explicitTotalCost = totalCost
        price = totalCost / quantity
      } else {
        price = try self.parseDecimal(fields[4], lineNumber: lineNumber)
        explicitTotalCost = nil
      }
      expenses = 0
    case .spouseOut:
      price = 0
      expenses = 0
      explicitTotalCost = nil
    }

    try self.validateNonNegative(price, field: "price", lineNumber: lineNumber)
    try self.validateNonNegative(expenses, field: "expenses", lineNumber: lineNumber)

    return Transaction(
      sourceOrder: sourceOrder,
      type: transactionType,
      date: date,
      asset: asset,
      quantity: quantity,
      price: price,
      expenses: expenses,
      explicitTotalCost: explicitTotalCost)
  }

  /// Parses a CAPRETURN, DIVIDEND, SPLIT, UNSPLIT, or RESTRUCT row into an asset-event model.
  /// - Parameters:
  ///   - fields: Tokenized input fields.
  ///   - lineNumber: Source line number for diagnostics.
  ///   - sourceOrder: Zero-based order among parsed rows.
  /// - Returns: A populated asset event.
  private static func parseAssetEvent(fields: [String], lineNumber: Int, sourceOrder: Int) throws -> AssetEvent {
    let type: AssetEventType = switch fields[0] {
    case "CAPRETURN":
      .capitalReturn
    case "DIVIDEND":
      .dividend
    case "SPLIT":
      .split
    case "RESTRUCT":
      .restruct
    default:
      .unsplit
    }

    let date = try DateParser.parse(fields[1])
    let asset = fields[2]

    switch type {
    case .capitalReturn, .dividend:
      let amount = try parseDecimal(fields[3], lineNumber: lineNumber)
      let value = try parseDecimal(fields[4], lineNumber: lineNumber)
      try self.validatePositive(amount, field: "amount", lineNumber: lineNumber)
      try self.validateNonNegative(value, field: "value", lineNumber: lineNumber)
      return try AssetEvent(
        sourceOrder: sourceOrder,
        type: type,
        date: date,
        asset: asset,
        distributionAmount: amount,
        distributionValue: value)

    case .split, .unsplit:
      let multiplier = try parseDecimal(fields[3], lineNumber: lineNumber)
      try self.validatePositive(multiplier, field: "multiplier", lineNumber: lineNumber)
      return try AssetEvent(sourceOrder: sourceOrder, type: type, date: date, asset: asset, multiplier: multiplier)

    case .restruct:
      let (oldUnits, newUnits) = try self.parseRestructureRatio(fields[3], lineNumber: lineNumber)
      return AssetEvent(sourceOrder: sourceOrder, date: date, asset: asset, oldUnits: oldUnits, newUnits: newUnits)
    }
  }

  /// Parses an exact ratio in `<OLD>:<NEW>` form for RESTRUCT.
  private static func parseRestructureRatio(_ ratio: String,
                                            lineNumber: Int) throws -> (oldUnits: Decimal, newUnits: Decimal)
  {
    let components = ratio.split(separator: ":", omittingEmptySubsequences: false)
    guard components.count == 2 else {
      throw ParserError.invalidField(line: lineNumber, field: "ratio", reason: "must be in OLD:NEW format")
    }
    let oldUnits = try self.parseDecimal(String(components[0]), lineNumber: lineNumber)
    let newUnits = try self.parseDecimal(String(components[1]), lineNumber: lineNumber)
    try self.validatePositive(oldUnits, field: "ratio old units", lineNumber: lineNumber)
    try self.validatePositive(newUnits, field: "ratio new units", lineNumber: lineNumber)
    return (oldUnits, newUnits)
  }

  /// Parses a decimal field using strict token grammar and optional currency/thousands formatting.
  /// - Parameters:
  ///   - string: Raw numeric field text.
  ///   - lineNumber: Source line number for diagnostics.
  /// - Returns: The parsed decimal value.
  private static func parseDecimal(_ string: String, lineNumber: Int) throws -> Decimal {
    guard string.range(of: self.decimalTokenPattern, options: .regularExpression) != nil else {
      throw ParserError.invalidNumber(string)
    }

    let cleaned = string
      .replacingOccurrences(of: "£", with: "")
      .replacingOccurrences(of: ",", with: "")

    guard let decimal = Decimal.parse(cleaned), decimal.isFinite,
          self.canonicalNumber(cleaned) == self.canonicalNumber(decimal.string)
    else {
      throw ParserError.invalidNumber(string)
    }
    return decimal
  }

  /// Validates that a parsed field is strictly positive.
  /// - Parameters:
  ///   - value: Parsed decimal value.
  ///   - field: Field name for diagnostics.
  ///   - lineNumber: Source line number for diagnostics.
  private static func validatePositive(_ value: Decimal, field: String, lineNumber: Int) throws {
    if let reason = CalculationInputValidator.validationReason(for: value, requirement: .positive) {
      throw ParserError.invalidField(line: lineNumber, field: field, reason: reason)
    }
  }

  /// Validates that a parsed field is not negative.
  /// - Parameters:
  ///   - value: Parsed decimal value.
  ///   - field: Field name for diagnostics.
  ///   - lineNumber: Source line number for diagnostics.
  private static func validateNonNegative(_ value: Decimal, field: String, lineNumber: Int) throws {
    if let reason = CalculationInputValidator.validationReason(for: value, requirement: .nonNegative) {
      throw ParserError.invalidField(line: lineNumber, field: field, reason: reason)
    }
  }

  /// Compare decimal digits after removing only insignificant signs and zeros.
  private static func canonicalNumber(_ token: String) -> String {
    let unsigned = token.drop(while: { $0 == "+" || $0 == "-" })
    let parts = unsigned.split(separator: ".", omittingEmptySubsequences: false)
    let integer = parts[0].drop(while: { $0 == "0" })
    let fraction = parts.count == 2 ? String(parts[1].reversed().drop(while: { $0 == "0" }).reversed()) : ""
    let sign = token.hasPrefix("-") && (!integer.isEmpty || !fraction.isEmpty) ? "-" : ""
    return "\(sign)\(integer).\(fraction)"
  }
}
