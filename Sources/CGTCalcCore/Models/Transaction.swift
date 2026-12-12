import Foundation

// MARK: - Transaction Types

public enum TransactionType: String {
  case buy = "BUY"
  case sell = "SELL"
  case spouseIn = "SPOUSEIN"
  case spouseOut = "SPOUSEOUT"

  public var isAcquisition: Bool {
    switch self {
    case .buy, .spouseIn:
      true
    case .sell, .spouseOut:
      false
    }
  }

  public var isTaxableDisposal: Bool {
    self == .sell
  }

  public var isSpouseTransferOut: Bool {
    self == .spouseOut
  }
}

// MARK: - Transaction

public struct Transaction: Identifiable {
  public let id: UUID
  /// Input rows represented by this transaction, in grouping order.
  public internal(set) var sourceIDs: [UUID]
  public internal(set) var sourceOrder: Int?
  public let type: TransactionType
  public internal(set) var date: Date
  public let asset: String
  public let quantity: Decimal
  public let price: Decimal
  public let expenses: Decimal
  /// Exact acquisition cost supplied independently of a per-unit price, used by lossless spouse handoffs.
  public let explicitTotalCost: Decimal?
  /// Exact total trade value retained when a synthetic transaction represents merged source rows.
  public let explicitTotalValue: Decimal?

  /// Creates a trade or spouse transfer row.
  /// - Parameters:
  ///   - id: Stable identifier for matching and encoding.
  ///   - sourceOrder: Zero-based parsed row order, if known.
  ///   - type: Purchase, sale, transfer in or transfer out.
  ///   - date: Trade date.
  ///   - asset: Asset identifier.
  ///   - quantity: Quantity traded.
  ///   - price: Per-unit trade price.
  ///   - expenses: Dealing costs for the trade.
  public init(
    id: UUID = UUID(),
    sourceOrder: Int? = nil,
    type: TransactionType,
    date: Date,
    asset: String,
    quantity: Decimal,
    price: Decimal,
    expenses: Decimal,
    explicitTotalCost: Decimal? = nil,
    explicitTotalValue: Decimal? = nil)
  {
    self.id = id
    self.sourceIDs = [id]
    self.sourceOrder = sourceOrder
    self.type = type
    self.date = date
    self.asset = asset
    self.quantity = quantity
    self.price = price
    self.expenses = expenses
    self.explicitTotalCost = explicitTotalCost
    self.explicitTotalValue = explicitTotalValue
  }

  /// Exact acquisition costs already include fees. Merged trade values exclude them.
  var reportPricing: (price: Decimal, value: Decimal, expenses: Decimal) {
    if self.type.isAcquisition, let cost = explicitTotalCost {
      return (self.quantity > 0 ? cost / self.quantity : 0, cost, 0)
    }
    if let value = explicitTotalValue {
      return (self.quantity > 0 ? value / self.quantity : 0, value, self.expenses)
    }
    return (self.price, self.totalValue, self.expenses)
  }

  public var totalValue: Decimal {
    self.explicitTotalValue ?? (self.quantity.scaled(by: self.price))
  }

  public var totalCost: Decimal {
    self.explicitTotalCost ?? (self.totalValue + self.expenses)
  }

  public var proceeds: Decimal {
    // Proceeds = full sale amount (quantity * price)
    // Expenses reduce the gain, not proceeds
    self.totalValue
  }
}

// MARK: - Input Data

public enum InputData {
  case transaction(Transaction)
  case assetEvent(AssetEvent)

  public var date: Date {
    switch self {
    case .transaction(let t): t.date
    case .assetEvent(let e): e.date
    }
  }

  public var asset: String {
    switch self {
    case .transaction(let t): t.asset
    case .assetEvent(let e): e.asset
    }
  }
}
