import Foundation

/// Checks independently supplied summaries without replaying the original ledger.
enum CalculationResultValidator {
  /// Verify identities across years and derive each closing balance from the previous one.
  static func validate(_ years: [TaxYearSummary], roundingMode: RoundingMode,
                       transactions: [Transaction]) throws -> TaxYearSummaryResult
  {
    var disposalIDs = Set<UUID>()
    var sources = DisposalSources(transactions: transactions)
    var checked: [TaxYearSummary] = []
    var carry: Decimal = 0
    for year in years {
      let failure = CalculationResult.AssemblyError.inconsistentYear(year.taxYear.startYear)
      guard year.taxYear.startYear < Int.max, year.roundingMode == roundingMode, year.exemption.isFinite,
            year.exemption >= 0,
            checked.last.map({ $0.taxYear < year.taxYear }) ?? true else { throw failure }
      for disposal in year.disposals {
        guard disposalIDs.insert(disposal.id).inserted, self.isConsistent(disposal, in: year.taxYear),
              sources.record(disposal)
        else {
          throw CalculationResult.AssemblyError.inconsistentDisposal(disposal.id)
        }
      }
      let expected = try TaxYearSummarizer.makeYear(year.taxYear, disposals: year.disposals,
                                                    rates: TaxRates(exemption: year.exemption), openingLoss: carry,
                                                    roundingMode: roundingMode)
      guard year.totalGain == expected.totalGain, year.totalLoss == expected.totalLoss,
            year.netGain == expected.netGain, year.taxableGain == expected.taxableGain,
            year.lossCarryForward == expected.lossCarryForward else { throw failure }
      checked.append(expected)
      carry = expected.lossCarryForward
    }
    return TaxYearSummaryResult(summaries: checked, lossCarryForward: carry)
  }

  /// Guard the optional report rows independently of the supplied trading history.
  static func validate(holdings: [String: Section104Holding], transfers: [SpouseTransferOut]) throws {
    for (asset, holding) in holdings {
      guard CalculationInputValidator.assetValidationReason(for: asset) == nil,
            holding.quantity.isFinite, holding.quantity >= 0,
            holding.costBasis.isFinite, holding.costBasis >= 0,
            holding.pool.allSatisfy({ self.isValid($0, in: holding.pool) })
      else {
        throw CalculationResult.AssemblyError.inconsistentHolding(asset)
      }
    }
    var ids = Set<UUID>()
    var sources = SourceIdentities()
    for transfer in transfers {
      let row = transfer.transaction
      guard row.type == .spouseOut, self.isValid(row),
            ids.insert(transfer.id).inserted, sources.insert(row.id, sources: row.sourceIDs),
            transfer.costBasis.isFinite, transfer.costBasis >= 0
      else {
        throw CalculationResult.AssemblyError.inconsistentTransfer(transfer.id)
      }
    }
  }

  /// Validate the sale before using its date or doing arithmetic with caller-supplied amounts.
  private static func isConsistent(_ disposal: Disposal, in year: TaxYear) -> Bool {
    let sale = disposal.sellTransaction
    guard sale.type == .sell, self.isValid(sale), disposal.taxYear == year, TaxYear.from(date: sale.date) == year,
          disposal.rawGain.isFinite, disposal.gain.isFinite, disposal.gain == disposal.gain(for: .perDisposal),
          disposal.rawProceeds.isFinite, disposal.rawProceeds == sale.proceeds,
          disposal.rawAllowableCosts.isFinite, disposal.rawAllowableCosts >= sale.expenses else { return false }

    let reconciles = disposal.rawGain == disposal.rawProceeds - disposal.rawAllowableCosts
    let acquisitions = disposal.bedAndBreakfastMatches
    let pool = disposal.section104Matches
    if acquisitions.isEmpty, pool.isEmpty { return reconciles }

    // A split changes the buy-date quantity. Only sale-date units reconcile with the disposal.
    guard let window = try? IdentificationWindow(startingOn: sale.date),
          acquisitions.allSatisfy({ self.isValid($0, for: sale) && window.contains($0.buyTransaction.date) }),
          pool.allSatisfy({ self.isValid($0, in: pool) && CalculationTimeline.day(for: $0.date) <= window.start })
    else { return false }
    let poolUnits = pool.reduce(Decimal.zero) { $0 + $1.quantity }
    if let first = pool.first, !QuantityMaths.fits(poolUnits, within: first.poolQuantity) { return false }
    let purchaseUnits = acquisitions.reduce(Decimal.zero) { $0 + $1.quantity }
    let cost = acquisitions.reduce(Decimal.zero) { $0 + $1.cost } + pool.reduce(Decimal.zero) { $0 + $1.cost }
    guard self.coversSale(disposal, purchases: purchaseUnits, pool: poolUnits),
          cost.isFinite, disposal.rawAllowableCosts == cost + sale.expenses else { return false }
    // The engine deducts expenses last, which can differ at the limit of Decimal precision.
    return reconciles || disposal.rawGain == disposal.rawProceeds - cost - sale.expenses
  }

  /// Adding a recurring conversion back to a large pool draw can lose a final digit.
  /// Only an engine draw can corroborate the exact subtraction used during identification.
  private static func coversSale(_ disposal: Disposal, purchases: Decimal, pool: Decimal) -> Bool {
    let sold = disposal.sellTransaction.quantity
    let combined = purchases + pool
    guard combined.isFinite else { return false }
    if QuantityMaths.isReconciledMatch(requested: sold, matched: combined) { return true }
    return disposal.poolRemainder == pool && pool > 0 && pool < sold
      && purchases > 0 && purchases < sold && sold - purchases == pool
  }

  /// Reuse structured input checks while identifying failures by the enclosing disposal.
  private static func isValid(_ trade: Transaction) -> Bool {
    (try? CalculationInputValidator.validate(transactions: [trade], assetEvents: [])) != nil
  }

  /// Allocation across outbounds may leave a zero-sized slice of a purchase.
  private static func isValid(_ match: BedAndBreakfastMatch, for sale: Transaction) -> Bool {
    let buy = match.buyTransaction
    return buy.type.isAcquisition && buy.asset == sale.asset && self.isValid(buy)
      && match.quantity.isFinite && match.quantity >= 0
      && match.buyDateQuantity.isFinite && match.buyDateQuantity >= 0
      && match.quantity.isZero == match.buyDateQuantity.isZero
      && (!match.quantity.isZero || (match.cost == 0 && match.eventAdjustment == 0))
      && match.eventAdjustment.isFinite && match.cost.isFinite && match.cost >= 0
  }

  /// All provenance entries for one disposal refer to the same pool at pricing time.
  private static func isValid(_ match: Section104Match, in pool: [Section104Match]) -> Bool {
    match.date.timeIntervalSinceReferenceDate.isFinite && match.quantity.isFinite && match.quantity >= 0
      && match.cost.isFinite && match.cost >= 0
      && match.poolQuantity.isFinite && match.poolQuantity > 0 && match.poolQuantity == pool.first?.poolQuantity
      && match.poolCost.isFinite && match.poolCost >= 0 && match.poolCost == pool.first?.poolCost
  }
}
