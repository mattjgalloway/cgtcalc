import Foundation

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
      "Invalid date: \(InputCharacters.escaped(string))"
    case .invalidNumber(let string):
      "Invalid number: \(InputCharacters.escaped(string))"
    case .invalidField(let line, let field, let reason):
      "Line \(line): Invalid \(field): \(InputCharacters.escaped(reason))"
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
    try self.parse(content: content, includeLineNumbers: false)
  }

  /// Opt into located date and number failures while preserving the original parser error API.
  public static func parse(content: String, includeLineNumbers: Bool) throws -> [InputData] {
    try self.parse(content: content, includeLineNumbers: includeLineNumbers) { _, _ in }
  }

  /// Locate case variants on their first physical lines, including comments and blanks in the numbering.
  public static func parseWithWarnings(content: String, includeLineNumbers: Bool = false) throws
    -> (rows: [InputData], warnings: [AssetCaseWarning])
  {
    var firstLines: [String: Int] = [:]
    let rows = try self.parse(content: content, includeLineNumbers: includeLineNumbers) { asset, line in
      if firstLines[asset] == nil { firstLines[asset] = line }
    }
    let warnings = CalculationInputValidator.assetCaseWarnings(
      identifiers: Set(firstLines.keys),
      firstLines: firstLines)
    return (rows, warnings)
  }

  /// Share the same tokenization, physical line numbers and error handling across parser entry points.
  private static func parse(content: String, includeLineNumbers: Bool, recordAsset: (String, Int) -> Void) throws
    -> [InputData]
  {
    var results: [InputData] = []
    let lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    var sourceOrder = 0

    for (index, line) in lines.enumerated() {
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      // Skip empty lines and comments
      if trimmed.isEmpty || trimmed.hasPrefix("#") {
        continue
      }

      // A leading joiner can form one Character with the preceding space. Keep it in the token for validation.
      let fields = trimmed.unicodeScalars.split(whereSeparator: \.properties.isWhitespace).map(String.init)
      guard !fields.isEmpty else { continue }

      do {
        let row = try self.parseLine(fields: fields, lineNumber: index + 1, sourceOrder: sourceOrder)
        recordAsset(row.asset, index + 1)
        results.append(row)
      } catch let error as ParserError where includeLineNumbers {
        switch error {
        case .invalidDate(let date):
          throw ParserError.invalidField(line: index + 1, field: "date", reason: "\(date). Expected DD/MM/YYYY.")
        case .invalidNumber(let number):
          throw ParserError.invalidField(line: index + 1, field: "number", reason: number)
        default: throw error
        }
      }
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
    if let type = TransactionType(rawValue: fields[0]) {
      let count = switch type {
      case .buy, .sell: 6
      case .spouseIn: 5
      case .spouseOut: 4
      }
      if type == .spouseIn, fields.count == 5, fields[4] == "TOTALCOST" {
        throw ParserError.invalidField(line: lineNumber, field: "total cost", reason: "missing amount after TOTALCOST")
      }
      if type == .spouseIn, fields.count == 6 {
        guard fields[4] == "TOTALCOST" else {
          throw ParserError.invalidField(
            line: lineNumber,
            field: "spouse transfer basis",
            reason: "expected TOTALCOST before the exact transferred cost")
        }
      } else if fields.count != count {
        throw ParserError.insufficientFields(line: lineNumber, expected: count, got: fields.count)
      }
      return try .transaction(self.parseTransaction(
        type,
        fields: fields,
        lineNumber: lineNumber,
        sourceOrder: sourceOrder))
    }
    guard let type = AssetEventType(rawValue: fields[0]) else { throw ParserError.unknownLineType(line: lineNumber) }
    let count = switch type {
    case .dividend, .capitalReturn: 5
    case .split, .unsplit, .restruct, .eri: 4
    }
    guard fields.count == count else { throw ParserError.insufficientFields(
      line: lineNumber,
      expected: count,
      got: fields.count) }
    return try .assetEvent(self.parseAssetEvent(type, fields: fields, lineNumber: lineNumber, sourceOrder: sourceOrder))
  }

  /// Add the physical line number to the shared identifier check without modifying the token.
  private static func parseAsset(_ token: String, lineNumber: Int) throws -> String {
    if let reason = CalculationInputValidator.assetValidationReason(for: token) {
      throw ParserError.invalidField(line: lineNumber, field: "asset", reason: reason)
    }
    return token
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
  private static func parseTransaction(
    _ transactionType: TransactionType,
    fields: [String],
    lineNumber: Int,
    sourceOrder: Int) throws -> Transaction
  {
    let date = try DateParser.parse(fields[1])
    let asset = try self.parseAsset(fields[2], lineNumber: lineNumber)
    let quantity = try parseDecimal(fields[3])
    try self.validate(quantity, as: .quantity, lineNumber: lineNumber)
    let price: Decimal
    let expenses: Decimal
    let explicitTotalCost: Decimal?

    switch transactionType {
    case .buy, .sell:
      price = try self.parseDecimal(fields[4])
      expenses = try self.parseDecimal(fields[5])
      explicitTotalCost = nil
    case .spouseIn:
      if fields.count == 6 {
        let totalCost = try self.parseDecimal(fields[5])
        try self.validate(totalCost, as: .totalCost, lineNumber: lineNumber)
        explicitTotalCost = totalCost
        price = totalCost / quantity
      } else {
        price = try self.parseDecimal(fields[4])
        explicitTotalCost = nil
      }
      expenses = 0
    case .spouseOut:
      price = 0
      expenses = 0
      explicitTotalCost = nil
    }

    try self.validate(price, as: .price, lineNumber: lineNumber)
    try self.validate(expenses, as: .expenses, lineNumber: lineNumber)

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

  /// Parses an asset event. ERI carries a single GBP rate per unit at period end.
  /// - Parameters:
  ///   - fields: Tokenized input fields.
  ///   - lineNumber: Source line number for diagnostics.
  ///   - sourceOrder: Zero-based order among parsed rows.
  /// - Returns: A populated asset event.
  private static func parseAssetEvent(_ type: AssetEventType, fields: [String], lineNumber: Int,
                                      sourceOrder: Int) throws -> AssetEvent
  {
    let date = try DateParser.parse(fields[1])
    let asset = try self.parseAsset(fields[2], lineNumber: lineNumber)

    switch type {
    case .eri:
      let rate = try parseDecimal(fields[3])
      try self.validate(rate, as: .eriRate, lineNumber: lineNumber)
      return AssetEvent(sourceOrder: sourceOrder, date: date, asset: asset, kind: .eri(perUnit: rate))

    case .capitalReturn, .dividend:
      let amount = try parseDecimal(fields[3])
      let value = try parseDecimal(fields[4])
      try self.validate(amount, as: .amount, lineNumber: lineNumber)
      try self.validate(value, as: .value, lineNumber: lineNumber)
      return try AssetEvent(
        sourceOrder: sourceOrder,
        type: type,
        date: date,
        asset: asset,
        distributionAmount: amount,
        distributionValue: value)

    case .split, .unsplit:
      let multiplier = try parseDecimal(fields[3])
      try self.validate(multiplier, as: .multiplier, lineNumber: lineNumber)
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
    let oldUnits = try self.parseDecimal(String(components[0]))
    let newUnits = try self.parseDecimal(String(components[1]))
    try self.validate(oldUnits, as: .oldUnits, lineNumber: lineNumber)
    try self.validate(newUnits, as: .newUnits, lineNumber: lineNumber)
    return (oldUnits, newUnits)
  }

  /// Parses a decimal field using strict token grammar and optional currency/thousands formatting.
  /// - Parameters:
  ///   - string: Raw numeric field text.
  /// - Returns: The parsed decimal value.
  private static func parseDecimal(_ string: String) throws -> Decimal {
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

  /// Keep physical line numbers and the text format's TOTALCOST field name.
  private static func validate(_ value: Decimal, as field: CalculationInputValidator.NumericField,
                               lineNumber: Int) throws
  {
    if let reason = field.validationReason(for: value) {
      let name = field == .totalCost ? "total cost" : field.rawValue
      throw ParserError.invalidField(line: lineNumber, field: name, reason: reason)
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
