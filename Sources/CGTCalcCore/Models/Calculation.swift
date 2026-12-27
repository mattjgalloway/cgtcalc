import Foundation

// MARK: - Section 104 Holding

public struct Section104Holding {
  public var quantity: Decimal
  public var costBasis: Decimal
  public var pool: [Section104Match]

  /// Creates a Section 104 holding state.
  /// - Parameters:
  ///   - quantity: Total pooled quantity.
  ///   - costBasis: Total pooled allowable cost.
  ///   - pool: Provenance entries used for explanation and pool depletion.
  public init(
    quantity: Decimal = 0,
    costBasis: Decimal = 0,
    pool: [Section104Match] = [])
  {
    self.quantity = quantity
    self.costBasis = costBasis
    self.pool = pool
  }

  public var averageCost: Decimal {
    guard self.quantity > 0 else { return 0 }
    return self.costBasis / self.quantity
  }
}

public struct Section104Match: Identifiable {
  public let id: UUID
  public let transactionId: UUID
  public let sourceOrder: Int?
  public let quantity: Decimal
  public let cost: Decimal
  public let date: Date
  // Pool at the time of pricing, either a disposal or the closing holding.
  public let poolQuantity: Decimal
  public let poolCost: Decimal

  /// Creates a Section 104 provenance or disposal match entry.
  /// - Parameters:
  ///   - id: Stable identifier for encoding.
  ///   - transactionId: Source buy transaction identifier.
  ///   - sourceOrder: Parsed source order of the source buy, if known.
  ///   - quantity: Quantity represented by this entry.
  ///   - cost: Allowable cost attributed to the quantity.
  ///   - date: Source buy date.
  ///   - poolQuantity: Total pool quantity at pricing time.
  ///   - poolCost: Total pool cost at pricing time.
  public init(
    id: UUID = UUID(),
    transactionId: UUID,
    sourceOrder: Int? = nil,
    quantity: Decimal,
    cost: Decimal,
    date: Date,
    poolQuantity: Decimal,
    poolCost: Decimal)
  {
    self.id = id
    self.transactionId = transactionId
    self.sourceOrder = sourceOrder
    self.quantity = quantity
    self.cost = cost
    self.date = date
    self.poolQuantity = poolQuantity
    self.poolCost = poolCost
  }

  public var unitCost: Decimal {
    guard self.quantity > 0 else { return 0 }
    return self.cost / self.quantity
  }

  public var poolUnitCost: Decimal {
    guard self.poolQuantity > 0 else { return 0 }
    return self.poolCost / self.poolQuantity
  }
}

// MARK: - Bed and Breakfast Match

public struct BedAndBreakfastMatch: Identifiable {
  public let id: UUID
  public let buyTransaction: Transaction
  public let quantity: Decimal
  public let buyDateQuantity: Decimal
  /// The original proportion, before distributing final digits between explanatory rows.
  var purchaseShare: PurchaseShare
  public let eventAdjustment: Decimal
  public let cost: Decimal

  /// Creates a same-day or 30-day rebuy match for a disposal.
  /// - Parameters:
  ///   - id: Stable identifier for encoding.
  ///   - buyTransaction: The matched rebuy transaction.
  ///   - quantity: Quantity matched on the sell-date basis.
  ///   - buyDateQuantity: Quantity on the rebuy's own basis after restructure adjustment.
  ///   - eventAdjustment: Post-buy equalisation adjustment to the matched acquisition cost.
  ///   - cost: Final allowable cost for the matched quantity.
  public init(
    id: UUID = UUID(),
    buyTransaction: Transaction,
    quantity: Decimal,
    buyDateQuantity: Decimal,
    eventAdjustment: Decimal,
    cost: Decimal)
  {
    self.id = id
    self.buyTransaction = buyTransaction
    self.quantity = quantity
    self.buyDateQuantity = buyDateQuantity
    self.purchaseShare = PurchaseShare(units: UnitBalance(buyDateQuantity), total: buyTransaction.quantity)
    self.eventAdjustment = eventAdjustment
    self.cost = cost
  }

  public var restructureMultiplier: Decimal {
    guard self.quantity != 0 else { return 1 }
    return self.buyDateQuantity / self.quantity
  }
}

// MARK: - Disposal

public struct Disposal: Identifiable {
  public let id: UUID
  public let sellTransaction: Transaction
  public let taxYear: TaxYear
  public let gain: Decimal
  public let rawGain: Decimal
  public let rawProceeds: Decimal
  public let rawAllowableCosts: Decimal
  /// Only the engine has the original allocation ratios. Manual summaries retain their supplied decimals.
  var proportionalCost: AllocationRatio?
  /// Sale-date units left after identification when the pool supplied the exact remainder.
  var poolRemainder: Decimal?
  public let section104Matches: [Section104Match]
  public let bedAndBreakfastMatches: [BedAndBreakfastMatch]

  /// Creates a completed disposal record.
  /// - Parameters:
  ///   - id: Stable identifier for encoding.
  ///   - sellTransaction: The effective disposal transaction.
  ///   - taxYear: Tax year containing the disposal.
  ///   - gain: Rounded gain or loss.
  ///   - rawGain: Raw gain or loss before whole-pound rounding. If omitted, uses the raw costs when supplied or falls
  /// back to `gain`.
  ///   - rawProceeds: Raw disposal proceeds before whole-pound rounding.
  ///   - rawAllowableCosts: Raw allowable costs including sale expenses. If omitted, derived from gross proceeds and
  /// gain.
  ///   - section104Matches: Section 104 matches used for pricing.
  ///   - bedAndBreakfastMatches: Same-day and 30-day rebuy matches used for pricing.
  public init(
    id: UUID = UUID(),
    sellTransaction: Transaction,
    taxYear: TaxYear,
    gain: Decimal,
    rawGain: Decimal? = nil,
    rawProceeds: Decimal? = nil,
    rawAllowableCosts: Decimal? = nil,
    section104Matches: [Section104Match],
    bedAndBreakfastMatches: [BedAndBreakfastMatch])
  {
    self.id = id
    self.sellTransaction = sellTransaction
    self.taxYear = taxYear
    self.gain = gain
    let proceeds = rawProceeds ?? sellTransaction.proceeds
    self.rawGain = rawGain ?? rawAllowableCosts.map { proceeds - $0 } ?? gain
    self.rawProceeds = proceeds
    self.rawAllowableCosts = rawAllowableCosts ?? (proceeds - self.rawGain)
    self.section104Matches = section104Matches
    self.bedAndBreakfastMatches = bedAndBreakfastMatches
  }

  /// Signed amount used for the disposal workings in the requested reporting mode.
  public func gain(for mode: RoundingMode) -> Decimal {
    mode == .aggregate ? self.rawGain : TaxMethods.roundedGain(self.rawGain)
  }

  /// Classification of the legacy whole-pound gain. Use gain(for:) for aggregate workings.
  public var isLoss: Bool {
    self.gain < 0
  }

  /// Classification of the legacy whole-pound gain. Use gain(for:) for aggregate workings.
  public var isGain: Bool {
    self.gain > 0
  }
}

// MARK: - Tax Year Summary

public struct TaxYearSummary {
  struct LossRelief {
    let openingBalance: Decimal
    let used: Decimal
    let newlyAvailable: Decimal

    var closingBalance: Decimal {
      self.openingBalance - self.used + self.newlyAvailable
    }
  }

  public let taxYear: TaxYear
  public let disposals: [Disposal]
  public let totalGain: Decimal
  public let totalLoss: Decimal
  public let netGain: Decimal
  public let exemption: Decimal
  public let taxableGain: Decimal
  public let lossCarryForward: Decimal
  let taxReturnMath: TaxReturnMath
  let lossRelief: LossRelief?

  /// The policy used to calculate the year's return figures.
  public var roundingMode: RoundingMode {
    self.taxReturnMath.roundingMode
  }

  /// Gross proceeds reported for this tax year under the selected rounding mode.
  public var reportedProceeds: Decimal {
    self.taxReturnMath.proceeds
  }

  /// Allowable costs reported for this tax year under the selected rounding mode.
  public var reportedAllowableCosts: Decimal {
    self.taxReturnMath.allowableCosts
  }

  /// Brought-forward losses used against gains above this year's exemption.
  public var broughtForwardLossesUsed: Decimal {
    self.lossRelief?.used ?? max(0, max(0, self.netGain - self.exemption) - self.taxableGain)
  }

  /// Creates a tax-year summary from completed disposals.
  /// - Parameters:
  ///   - taxYear: Tax year being summarized.
  ///   - disposals: Disposals in that tax year.
  ///   - totalGain: Sum of positive disposal gains.
  ///   - totalLoss: Sum of absolute disposal losses.
  ///   - netGain: Gains less losses before exemption and carried losses.
  ///   - exemption: Annual exempt amount for the year.
  ///   - taxableGain: Gain remaining after exemption and loss carry.
  ///   - lossCarryForward: Remaining carried loss after the year is processed.
  public init(
    taxYear: TaxYear,
    disposals: [Disposal],
    totalGain: Decimal,
    totalLoss: Decimal,
    netGain: Decimal,
    exemption: Decimal,
    taxableGain: Decimal,
    lossCarryForward: Decimal)
  {
    self.init(
      taxYear: taxYear,
      disposals: disposals,
      totalGain: totalGain,
      totalLoss: totalLoss,
      netGain: netGain,
      exemption: exemption,
      taxableGain: taxableGain,
      lossCarryForward: lossCarryForward,
      taxReturnMath: TaxReturnMath(taxYear: taxYear, disposals: disposals, roundingMode: .perDisposal),
      lossRelief: nil)
  }

  /// Creates an annual summary with the filing figures calculated by the engine.
  init(
    taxYear: TaxYear,
    disposals: [Disposal],
    totalGain: Decimal,
    totalLoss: Decimal,
    netGain: Decimal,
    exemption: Decimal,
    taxableGain: Decimal,
    lossCarryForward: Decimal,
    taxReturnMath: TaxReturnMath,
    lossRelief: LossRelief?)
  {
    self.taxYear = taxYear
    self.disposals = disposals
    self.totalGain = totalGain
    self.totalLoss = totalLoss
    self.netGain = netGain
    self.exemption = exemption
    self.taxableGain = taxableGain
    self.lossCarryForward = lossCarryForward
    self.taxReturnMath = taxReturnMath
    self.lossRelief = lossRelief
  }
}

// MARK: - Spouse Transfer

public struct SpouseTransferOut: Identifiable {
  public let id: UUID
  public let transaction: Transaction
  public let costBasis: Decimal

  /// Creates a spouse/civil-partner transfer-out record costed using disposal identification rules.
  /// - Parameters:
  ///   - id: Stable identifier for encoding.
  ///   - transaction: The source `SPOUSEOUT` transaction.
  ///   - costBasis: Total transferred allowable cost.
  public init(
    id: UUID = UUID(),
    transaction: Transaction,
    costBasis: Decimal)
  {
    self.id = id
    self.transaction = transaction
    self.costBasis = costBasis
  }

  public var averageCost: Decimal {
    guard self.transaction.quantity > 0 else { return 0 }
    return self.costBasis / self.transaction.quantity
  }
}

/// Cost adjustment for a reporting fund, keyed by the source ERI event in the calculation result.
public struct ERIAdjustment {
  public let eligibleUnits: Decimal
  public let amount: Decimal
  public let distributionDate: Date
  public let appliedDate: Date
}

// MARK: - Calculation Result

public struct CalculationResult {
  public let taxYearSummaries: [TaxYearSummary]
  /// Engine results retain input order, with dates normalized to UTC days and missing orders assigned.
  public let transactions: [Transaction]
  public let assetEvents: [AssetEvent]
  /// Computed by the engine. Independently assembled results do not replay the input.
  public let eriAdjustments: [UUID: ERIAdjustment]
  public let lossCarryForward: Decimal
  public let holdings: [String: Section104Holding]
  public let spouseTransfersOut: [SpouseTransferOut]
  public let roundingMode: RoundingMode

  /// Distribution rows before entitlement normalization, grouped with their original input IDs.
  /// Restructures and ERI rates remain individual events.
  public var groupedAssetEvents: [AssetEvent] {
    CalculationTimeline.groupDistributions(self.assetEvents)
  }

  public enum AssemblyError: Error, Equatable {
    case inconsistentYear(Int)
    case inconsistentDisposal(UUID)
    case inconsistentHolding(String)
    case inconsistentTransfer(UUID)
  }

  /// Check independently supplied summaries and derive the final carry. Supply years chronologically.
  /// A supplied breakdown must cover the sale and account for all costs including sale expenses.
  /// Purchase dates must fall on the sale day or the next 30 UTC days. Pool sources cannot be later
  /// than the sale day. Each purchase ID has one quantity to share across all supplied years.
  /// Purchase terms must agree with the original transaction if present, or with the first match.
  /// This does not replay pool history. Without matches, the caller supplies the cost basis.
  public init(validating years: [TaxYearSummary], roundingMode: RoundingMode,
              transactions: [Transaction], assetEvents: [AssetEvent], holdings: [String: Section104Holding] = [:],
              spouseTransfersOut: [SpouseTransferOut] = []) throws
  {
    try CalculationInputValidator.validate(transactions: transactions, assetEvents: assetEvents)
    _ = try CalculationTimeline.checkedGroupedDistributions(assetEvents)
    try CalculationResultValidator.validate(holdings: holdings, transfers: spouseTransfersOut)
    let checked = try CalculationResultValidator.validate(years, roundingMode: roundingMode, transactions: transactions)
    self.init(taxYearSummaries: checked.summaries, transactions: transactions, assetEvents: assetEvents,
              lossCarryForward: checked.lossCarryForward,
              holdings: holdings, spouseTransfersOut: spouseTransfersOut, roundingMode: roundingMode)
  }

  /// Creates the full calculator output model without checking supplied totals.
  /// Prefer init(validating:...) when composing results from multiple calculations.
  /// - Parameters:
  ///   - taxYearSummaries: Per-year disposal summaries.
  ///   - transactions: Input transactions. The engine supplies UTC days and resolved source orders.
  ///   - assetEvents: Input events. The engine supplies UTC days and resolved source orders.
  ///   - lossCarryForward: Remaining carried loss after all years.
  ///   - holdings: Final Section 104 holdings by asset.
  public init(
    taxYearSummaries: [TaxYearSummary],
    transactions: [Transaction],
    assetEvents: [AssetEvent],
    lossCarryForward: Decimal,
    holdings: [String: Section104Holding] = [:],
    spouseTransfersOut: [SpouseTransferOut] = [])
  {
    self.init(
      taxYearSummaries: taxYearSummaries,
      transactions: transactions,
      assetEvents: assetEvents,
      lossCarryForward: lossCarryForward,
      holdings: holdings,
      spouseTransfersOut: spouseTransfersOut,
      roundingMode: taxYearSummaries.first?.roundingMode ?? .perDisposal)
  }

  /// Creates the calculator output with the policy used to calculate it.
  init(
    taxYearSummaries: [TaxYearSummary],
    transactions: [Transaction],
    assetEvents: [AssetEvent],
    lossCarryForward: Decimal,
    holdings: [String: Section104Holding],
    spouseTransfersOut: [SpouseTransferOut],
    roundingMode: RoundingMode,
    eriAdjustments: [UUID: ERIAdjustment] = [:])
  {
    self.eriAdjustments = eriAdjustments
    self.taxYearSummaries = taxYearSummaries
    self.transactions = transactions
    self.assetEvents = assetEvents
    self.lossCarryForward = lossCarryForward
    self.holdings = holdings
    self.spouseTransfersOut = spouseTransfersOut
    self.roundingMode = roundingMode
  }
}
