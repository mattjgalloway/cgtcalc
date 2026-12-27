import Foundation

// MARK: - Asset Event

public enum AssetEventType: String, CaseIterable, Sendable {
  case capitalReturn = "CAPRETURN"
  case eri = "ERI"
  case dividend = "DIVIDEND"
  case split = "SPLIT"
  case unsplit = "UNSPLIT"
  case restruct = "RESTRUCT"
}

public struct AssetEvent {
  public enum InitializationError: Error, LocalizedError, Equatable {
    case invalidRestructureType(AssetEventType)
    case invalidDistributionType(AssetEventType)

    public var errorDescription: String? {
      switch self {
      case .invalidRestructureType(let type):
        "Invalid restructure initializer type: \(type.rawValue). Expected SPLIT or UNSPLIT."
      case .invalidDistributionType(let type):
        "Invalid distribution initializer type: \(type.rawValue). Expected CAPRETURN or DIVIDEND."
      }
    }
  }

  public enum Kind {
    /// Excess reportable income in GBP per unit. The event date is the reporting period end.
    case eri(perUnit: Decimal)
    case capitalReturn(amount: Decimal, value: Decimal)
    case dividend(amount: Decimal, value: Decimal)
    case split(multiplier: Decimal)
    case unsplit(multiplier: Decimal)
    case restruct(oldUnits: Decimal, newUnits: Decimal)
  }

  public let id: UUID
  /// Input rows represented by this event, in grouping order.
  public internal(set) var sourceIDs: [UUID]
  public internal(set) var sourceOrder: Int?
  public internal(set) var date: Date
  public let asset: String
  public let kind: Kind

  /// Creates an asset event from shared metadata plus specific kind payload.
  public init(
    id: UUID = UUID(),
    sourceOrder: Int? = nil,
    date: Date,
    asset: String,
    kind: Kind)
  {
    self.id = id
    self.sourceIDs = [id]
    self.sourceOrder = sourceOrder
    self.date = date
    self.asset = asset
    self.kind = kind
  }

  /// Convenience initializer for split and reverse-split events.
  /// - Parameters:
  ///   - id: Stable identifier for matching and encoding.
  ///   - sourceOrder: Zero-based parsed row order, if known.
  ///   - type: `SPLIT` or `UNSPLIT`.
  ///   - date: Effective date of the restructure.
  ///   - asset: Asset identifier.
  ///   - multiplier: Share-count multiplier for the restructure.
  public init(
    id: UUID = UUID(),
    sourceOrder: Int? = nil,
    type: AssetEventType,
    date: Date,
    asset: String,
    multiplier: Decimal) throws
  {
    switch type {
    case .split:
      self.init(id: id, sourceOrder: sourceOrder, date: date, asset: asset, kind: .split(multiplier: multiplier))
    case .unsplit:
      self.init(id: id, sourceOrder: sourceOrder, date: date, asset: asset, kind: .unsplit(multiplier: multiplier))
    case .capitalReturn, .dividend, .eri, .restruct:
      throw InitializationError.invalidRestructureType(type)
    }
  }

  /// Convenience initializer for exact-ratio restructures.
  /// - Parameters:
  ///   - id: Stable identifier for matching and encoding.
  ///   - sourceOrder: Zero-based parsed row order, if known.
  ///   - date: Effective date of the restructure.
  ///   - asset: Asset identifier.
  ///   - oldUnits: Existing units in the ratio.
  ///   - newUnits: Replacement units in the ratio.
  public init(
    id: UUID = UUID(),
    sourceOrder: Int? = nil,
    date: Date,
    asset: String,
    oldUnits: Decimal,
    newUnits: Decimal)
  {
    self.init(
      id: id,
      sourceOrder: sourceOrder,
      date: date,
      asset: asset,
      kind: .restruct(oldUnits: oldUnits, newUnits: newUnits))
  }

  /// Convenience initializer for CAPRETURN and DIVIDEND events.
  public init(
    id: UUID = UUID(),
    sourceOrder: Int? = nil,
    type: AssetEventType,
    date: Date,
    asset: String,
    distributionAmount: Decimal,
    distributionValue: Decimal) throws
  {
    switch type {
    case .capitalReturn:
      self.init(
        id: id,
        sourceOrder: sourceOrder,
        date: date,
        asset: asset,
        kind: .capitalReturn(amount: distributionAmount, value: distributionValue))
    case .dividend:
      self.init(
        id: id,
        sourceOrder: sourceOrder,
        date: date,
        asset: asset,
        kind: .dividend(amount: distributionAmount, value: distributionValue))
    case .split, .unsplit, .restruct, .eri:
      throw InitializationError.invalidDistributionType(type)
    }
  }
}

extension AssetEvent {
  var type: AssetEventType {
    switch self.kind {
    case .eri:
      .eri
    case .capitalReturn:
      .capitalReturn
    case .dividend:
      .dividend
    case .split:
      .split
    case .unsplit:
      .unsplit
    case .restruct:
      .restruct
    }
  }

  /// A distribution always has both quantities. Restructures have neither.
  struct Distribution {
    enum Category { case dividend, capitalReturn }

    let category: Category
    var amount: Decimal
    var value: Decimal

    var kind: Kind {
      switch self.category {
      case .dividend: .dividend(amount: self.amount, value: self.value)
      case .capitalReturn: .capitalReturn(amount: self.amount, value: self.value)
      }
    }
  }

  var distribution: Distribution? {
    switch self.kind {
    case .capitalReturn(let amount, let value):
      Distribution(category: .capitalReturn, amount: amount, value: value)
    case .dividend(let amount, let value):
      Distribution(category: .dividend, amount: amount, value: value)
    case .split, .unsplit, .restruct, .eri:
      nil
    }
  }

  /// Preserve the first row's metadata as the distribution is grouped or normalized.
  func replacingDistribution(_ distribution: Distribution, sourceIDs: [UUID]) -> Self {
    var result = Self(id: self.id, sourceOrder: self.sourceOrder, date: self.date, asset: self.asset,
                      kind: distribution.kind)
    result.sourceIDs = sourceIDs
    return result
  }
}

/// The same unit conversion applies to physical holdings, pooled units and later purchases.
struct UnitRatio {
  let oldUnits: Decimal
  let newUnits: Decimal
  let decimalMultiplier: Bool

  init?(_ event: AssetEvent) {
    switch event.kind {
    case .split(let factor):
      self.oldUnits = 1
      self.newUnits = factor
      self.decimalMultiplier = factor.exponent < 0
    case .unsplit(let factor):
      self.oldUnits = factor
      self.newUnits = 1
      self.decimalMultiplier = factor.exponent < 0
    case .restruct(let old, let new):
      self.oldUnits = old
      self.newUnits = new
      self.decimalMultiplier = false
    case .dividend, .capitalReturn, .eri:
      return nil
    }
  }

  func forward(_ quantity: Decimal) -> Decimal {
    quantity.scaled(by: self.newUnits) / self.oldUnits
  }

  /// Express later purchases on the earlier sale's unit basis.
  var inverse: Self {
    Self(oldUnits: self.newUnits, newUnits: self.oldUnits, decimalMultiplier: self.decimalMultiplier)
  }

  private init(oldUnits: Decimal, newUnits: Decimal, decimalMultiplier: Bool) {
    self.oldUnits = oldUnits
    self.newUnits = newUnits
    self.decimalMultiplier = decimalMultiplier
  }
}
