import CGTCalcCore
import Foundation
import XCTest

final class PublicAPIResultValidationTests: XCTestCase {
  private let day = try! DateParser.parse("01/05/2024")
  private let year = TaxYear(startYear: 2024)

  private func sale(date: Date? = nil, fee: Decimal = 5) -> Transaction {
    Transaction(type: .sell, date: date ?? self.day, asset: "A", quantity: 1, price: 100, expenses: fee)
  }

  private func match(buy: Transaction? = nil, units: Decimal = 1, buyUnits: Decimal = 1,
                     cost: Decimal = 80) -> BedAndBreakfastMatch
  {
    let purchase = buy ?? Transaction(type: .buy, date: self.day, asset: "A", quantity: 1, price: 80, expenses: 0)
    return BedAndBreakfastMatch(buyTransaction: purchase, quantity: units, buyDateQuantity: buyUnits,
                                eventAdjustment: 0, cost: cost)
  }

  private func disposal(id: UUID = UUID(), sale: Transaction? = nil, costs: Decimal = 85,
                        matches: [BedAndBreakfastMatch] = [], pool: [Section104Match] = []) -> Disposal
  {
    Disposal(id: id, sellTransaction: sale ?? self.sale(), taxYear: self.year, gain: 100 - costs,
             rawAllowableCosts: costs, section104Matches: pool, bedAndBreakfastMatches: matches)
  }

  /// The annual numbers balance in these examples, even for the contradictory disposals.
  private func assemble(_ disposals: [Disposal], transactions: [Transaction] = []) throws -> CalculationResult {
    let total = disposals.reduce(Decimal.zero) { $0 + $1.gain }
    let summary = TaxYearSummary(taxYear: self.year, disposals: disposals, totalGain: total, totalLoss: 0,
                                 netGain: total, exemption: 3000, taxableGain: 0, lossCarryForward: 0)
    return try CalculationResult(validating: [summary], roundingMode: .perDisposal,
                                 transactions: transactions, assetEvents: [])
  }

  private func assertAssemblyError(_ expected: CalculationResult.AssemblyError,
                                   _ result: @autoclosure () throws -> CalculationResult,
                                   file: StaticString = #filePath, line: UInt = #line)
  {
    XCTAssertThrowsError(try result(), file: file, line: line) { error in
      XCTAssertEqual(error as? CalculationResult.AssemblyError, expected, "\(error)", file: file, line: line)
    }
  }

  private func reject(_ disposal: Disposal, after previous: [Disposal] = [],
                      file: StaticString = #filePath, line: UInt = #line)
  {
    self.assertAssemblyError(.inconsistentDisposal(disposal.id), try self.assemble(previous + [disposal]),
                             file: file, line: line)
  }

  func testCheckedYearsMustBeDistinctAndChronological() throws {
    func year(_ start: Int) throws -> TaxYearSummary {
      let rows = try InputParser.parse(content: """
      BUY 01/05/\(start) A 1 10 0
      SELL 01/06/\(start) A 1 11 0
      """)
      return try XCTUnwrap(CGTEngine.calculate(inputData: rows).taxYearSummaries.first)
    }
    let earlier = try year(2023)
    let later = try year(2024)
    XCTAssertNoThrow(try CalculationResult(validating: [earlier, later], roundingMode: .perDisposal,
                                           transactions: [], assetEvents: []))
    // Separate trades in the repeated year rule out a duplicate transaction error.
    for second in try [earlier, year(2024)] {
      XCTAssertThrowsError(try CalculationResult(validating: [later, second], roundingMode: .perDisposal,
                                                 transactions: [], assetEvents: []))
      {
        XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentYear(second.taxYear.startYear))
      }
    }
  }

  func testEachAnnualFigureMustReconcileIndependently() throws {
    // £15 gain less £4 loss and a supplied £6 exemption leaves £5 taxable.
    let trades = [self.disposal(costs: 85), self.disposal(costs: 104)]
    func checked(gain: Decimal = 15, loss: Decimal = 4, net: Decimal = 11,
                 taxable: Decimal = 5, carry: Decimal = 0) throws -> CalculationResult
    {
      let year = TaxYearSummary(taxYear: self.year, disposals: trades, totalGain: gain, totalLoss: loss,
                                netGain: net, exemption: 6, taxableGain: taxable, lossCarryForward: carry)
      return try CalculationResult(validating: [year], roundingMode: .perDisposal, transactions: [], assetEvents: [])
    }
    let valid = try checked()
    XCTAssertEqual(valid.taxYearSummaries.first?.taxableGain, 5)
    XCTAssertEqual(valid.lossCarryForward, 0)

    let mismatch = CalculationResult.AssemblyError.inconsistentYear(2024)
    self.assertAssemblyError(mismatch, try checked(gain: 16))
    self.assertAssemblyError(mismatch, try checked(loss: 5))
    self.assertAssemblyError(mismatch, try checked(net: 12))
    self.assertAssemblyError(mismatch, try checked(taxable: 6))
    self.assertAssemblyError(mismatch, try checked(carry: 1))
  }

  func testBalancedDisposalMustUseTheActualSaleDateAndProceeds() throws {
    let priorYear = try self.sale(date: DateParser.parse("05/04/2024"))
    self.reject(self.disposal(sale: priorYear))
    // Internally consistent £99 - £84 = £15, but the source trade paid £100.
    self.reject(Disposal(sellTransaction: self.sale(), taxYear: self.year, gain: 15, rawProceeds: 99,
                         rawAllowableCosts: 84, section104Matches: [], bedAndBreakfastMatches: []))
  }

  func testCostsMustIncludeFeesAndAllSuppliedMatches() throws {
    let valid = self.disposal(matches: [self.match()])
    XCTAssertEqual(try self.assemble([valid]).taxYearSummaries.first?.netGain, 15)
    XCTAssertNoThrow(try self.assemble([self.disposal()]))
    XCTAssertNoThrow(try self.assemble([self.disposal(costs: 5)]))
    self.reject(self.disposal(costs: 5, matches: [self.match()]))
    self.reject(self.disposal(costs: -20))
    self.reject(self.disposal(costs: 4))
    self.reject(self.disposal(sale: self.sale(fee: -1)))
    self.reject(self.disposal(matches: [self.match(units: 0.5, buyUnits: 0.5)]))
    self.reject(self.disposal(matches: [self.match(cost: .nan)]))
    // Both unit totals and the £80 combined cost reconcile despite the negative slice.
    self.reject(self.disposal(matches: [
      self.match(units: 0.5, buyUnits: 0.5, cost: -1),
      self.match(units: 0.5, buyUnits: 0.5, cost: 81)
    ]))
    let pool = Section104Match(transactionId: UUID(), quantity: 1, cost: 80, date: self.day.addingTimeInterval(-86400),
                               poolQuantity: 5, poolCost: 400)
    XCTAssertNoThrow(try self.assemble([self.disposal(pool: [pool])]))
    self.reject(self.disposal(costs: 80, pool: [pool]))
    let tooSmall = Section104Match(transactionId: UUID(), quantity: 1, cost: 80, date: pool.date,
                                   poolQuantity: 0.5, poolCost: 40)
    self.reject(self.disposal(pool: [tooSmall]))
    self.reject(self.disposal(matches: [self.match(cost: 0)], pool: [pool]))
    let huge = Decimal.greatestFiniteMagnitude
    let overflowing = Section104Match(transactionId: UUID(), quantity: huge, cost: 0, date: pool.date,
                                      poolQuantity: huge, poolCost: 0)
    self.reject(self.disposal(matches: [self.match(units: huge)], pool: [overflowing]))
  }

  func testRebuyWindowIncludesTheEntireSaleDayAndDayThirtyInUTC() throws {
    let sale = self.sale(date: self.day.addingTimeInterval(43200))
    func matched(at date: Date) -> Disposal {
      let buy = Transaction(type: .buy, date: date, asset: "A", quantity: 1, price: 80, expenses: 0)
      return self.disposal(sale: sale, matches: [self.match(buy: buy)])
    }
    let day31 = try DateParser.parse("01/06/2024")
    self.reject(matched(at: self.day.addingTimeInterval(-1)))
    XCTAssertNoThrow(try self.assemble([matched(at: self.day)]))
    XCTAssertNoThrow(try self.assemble([matched(at: day31.addingTimeInterval(-1))]))
    self.reject(matched(at: day31))
  }

  func testManualBreakdownCannotAssumeAConvertedPoolRemainder() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/03/2024 A 2000000 1 0
    SELL 06/04/2024 A 1000000 12.34 0
    RESTRUCT 07/04/2024 A 1:0.333333333333
    BUY 13/04/2024 A 0.000123456789 7 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let year = try XCTUnwrap(result.taxYearSummaries.first)
    let sale = try XCTUnwrap(year.disposals.first)
    let pool = try XCTUnwrap(sale.section104Matches.first)
    let rebuy = try XCTUnwrap(sale.bedAndBreakfastMatches.first)
    XCTAssertEqual(pool.quantity, sale.sellTransaction.quantity - rebuy.quantity)
    XCTAssertNoThrow(try CalculationResult(validating: [year], roundingMode: .perDisposal,
                                           transactions: result.transactions, assetEvents: result.assetEvents))

    // Foundation versions may differ in the last digit of the sum. Without
    // the engine draw, the rows themselves must meet the published tolerance.
    let tolerance = Decimal(sign: .plus, exponent: -28, significand: 1)
    let drift = abs(rebuy.quantity + pool.quantity - sale.sellTransaction.quantity)
    let altered = Section104Match(transactionId: pool.transactionId, quantity: pool.quantity + 0.01,
                                  cost: pool.cost, date: pool.date,
                                  poolQuantity: pool.poolQuantity, poolCost: pool.poolCost)
    for (source, valid) in [(pool, drift <= tolerance), (altered, false)] {
      let manual = Disposal(sellTransaction: sale.sellTransaction, taxYear: year.taxYear, gain: sale.gain,
                            rawGain: sale.rawGain, rawAllowableCosts: sale.rawAllowableCosts,
                            section104Matches: [source], bedAndBreakfastMatches: [rebuy])
      let supplied = TaxYearSummary(taxYear: year.taxYear, disposals: [manual], totalGain: year.totalGain,
                                    totalLoss: year.totalLoss, netGain: year.netGain, exemption: year.exemption,
                                    taxableGain: year.taxableGain, lossCarryForward: year.lossCarryForward)
      func assemble() throws -> CalculationResult {
        try CalculationResult(validating: [supplied], roundingMode: .perDisposal,
                              transactions: result.transactions, assetEvents: result.assetEvents)
      }
      if valid {
        XCTAssertNoThrow(try assemble())
      } else {
        XCTAssertThrowsError(try assemble()) {
          XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentDisposal(manual.id))
        }
      }
    }
  }

  func testPoolCannotUseAProvenanceDateAfterTheSaleDay() throws {
    func pooled(at date: Date) -> Disposal {
      let source = Section104Match(transactionId: UUID(), quantity: 1, cost: 80, date: date,
                                   poolQuantity: 5, poolCost: 400)
      return self.disposal(pool: [source])
    }
    let tomorrow = try DateParser.parse("02/05/2024")
    XCTAssertNoThrow(try self.assemble([pooled(at: tomorrow.addingTimeInterval(-1))]))
    self.reject(pooled(at: tomorrow))
  }

  func testRepeatedPurchaseContributesItsCapacityOnlyOnceWithinADisposal() throws {
    let id = UUID()
    func slice(on date: Date, quantity: Decimal = 1, claimed: Decimal = 0.5,
               price: Decimal = 80) -> BedAndBreakfastMatch
    {
      let buy = Transaction(id: id, type: .buy, date: date, asset: "A", quantity: quantity, price: price, expenses: 0)
      return self.match(buy: buy, units: 0.5, buyUnits: claimed, cost: 40)
    }
    let first = slice(on: self.day)
    let second = slice(on: self.day.addingTimeInterval(3600))
    XCTAssertNoThrow(try self.assemble([self.disposal(matches: [first, second])]))
    self.reject(self.disposal(matches: [first, slice(on: self.day, claimed: 1)]))
    self.reject(self.disposal(matches: [first, slice(on: self.day, quantity: 2)]))
    self.reject(self.disposal(matches: [first, slice(on: self.day, price: 90)]))
    self.reject(self.disposal(matches: [first, slice(on: self.day.addingTimeInterval(86400))]))
  }

  func testTwoFillsShareOneQuantityToleranceForThePurchaseDay() throws {
    let tolerance = Decimal(sign: .plus, exponent: -28, significand: 1)
    func disposal(extraPerFill: Decimal) -> Disposal {
      let purchases = (1 ... 2).map { _ in
        Transaction(type: .buy, date: self.day.addingTimeInterval(86400), asset: "A",
                    quantity: 1, price: 40, expenses: 0)
      }
      return self.disposal(matches: purchases.map {
        self.match(buy: $0, units: 0.5, buyUnits: 1 + extraPerFill, cost: 40)
      })
    }

    // Each fill is individually within tolerance. Only the combined claim is excessive.
    XCTAssertNoThrow(try self.assemble([disposal(extraPerFill: tolerance / 2)]))
    self.reject(disposal(extraPerFill: tolerance))
  }

  func testEachPurchaseHasOneBalanceAcrossSales() throws {
    let tomorrow = self.day.addingTimeInterval(86400)
    let buy = Transaction(type: .buy, date: tomorrow, asset: "A", quantity: 1, price: 80, expenses: 0)
    let other = Transaction(type: .buy, date: tomorrow, asset: "A", quantity: 1, price: 80, expenses: 0)
    let first = self.disposal(matches: [self.match(buy: buy)])
    let sale = self.sale(date: tomorrow)
    let second = self.disposal(sale: sale, matches: [self.match(buy: buy)])
    self.reject(second, after: [first])
    XCTAssertNoThrow(try self.assemble([second]))
    XCTAssertNoThrow(try self.assemble([first, self.disposal(sale: sale, matches: [self.match(buy: other)])]))

    // There is room across the two fills together, but the first purchase is exhausted.
    let mixed = self.disposal(sale: sale, matches: [
      self.match(buy: other, units: 0.75, buyUnits: 0.75, cost: 60),
      self.match(buy: buy, units: 0.25, buyUnits: 0.25, cost: 20)
    ])
    self.reject(mixed, after: [first])
    self.reject(first, after: [mixed])
  }

  func testSameDaySaleCannotInventAConversionToFitTheRemainingPurchase() throws {
    let tomorrow = self.day.addingTimeInterval(86400)
    let purchase = Transaction(type: .buy, date: tomorrow, asset: "A", quantity: 1, price: 80, expenses: 0)
    let half = self.match(buy: purchase, units: 0.5, buyUnits: 0.5, cost: 40)
    let first = self.disposal(matches: [half, self.match(units: 0.5, buyUnits: 0.5, cost: 40)])
    let sameDay = self.sale(date: tomorrow.addingTimeInterval(3600))
    self.reject(self.disposal(sale: sameDay, matches: [self.match(buy: purchase, buyUnits: 0.5)]), after: [first])
    let other = Transaction(type: .buy, date: tomorrow, asset: "A", quantity: 1, price: 80, expenses: 0)
    let second = self.disposal(
      sale: sameDay,
      matches: [half, self.match(buy: other, units: 0.5, buyUnits: 0.5, cost: 40)])
    XCTAssertNoThrow(try self.assemble([first, second]))
  }

  func testOnlyEmptyMatchesCanHaveZeroSaleOrPurchaseUnits() throws {
    // A later purchase avoids a second rejection from the same-day quantity check.
    let buy = Transaction(type: .buy, date: self.day.addingTimeInterval(86400),
                          asset: "A", quantity: 1, price: 80, expenses: 0)
    let first = self.disposal(matches: [self.match(buy: buy)])
    self.reject(self.disposal(matches: [self.match(buy: buy, buyUnits: 0)]), after: [first])
    self.reject(self.disposal(matches: [self.match(buy: buy, units: 0, buyUnits: 1, cost: 0), self.match()]))
    let surcharge = self.match(buy: buy, units: 0, buyUnits: 0, cost: 1)
    self.reject(self.disposal(matches: [surcharge, self.match(cost: 79)]), after: [first])
    let adjustment = BedAndBreakfastMatch(buyTransaction: buy, quantity: 0, buyDateQuantity: 0,
                                          eventAdjustment: -1, cost: 0)
    self.reject(self.disposal(matches: [adjustment, self.match()]), after: [first])
    let empty = self.match(buy: buy, units: 0, buyUnits: 0, cost: 0)
    let padded = self.disposal(matches: [empty, self.match()])
    XCTAssertNoThrow(try self.assemble([first, padded]))
    XCTAssertNoThrow(try self.assemble([padded, first]))
  }

  func testTinyAdditionalClaimCannotDisappearIntoAnExhaustedLargePurchase() {
    let large = Decimal(sign: .plus, exponent: 20, significand: 1)
    let tiny = Decimal(sign: .plus, exponent: -20, significand: 1)
    let buy = Transaction(type: .buy, date: self.day.addingTimeInterval(86400),
                          asset: "A", quantity: large, price: 0, expenses: 0)
    let full = self.disposal(matches: [self.match(buy: buy, buyUnits: large)])
    let extra = self.disposal(matches: [self.match(buy: buy, buyUnits: tiny)])
    self.reject(extra, after: [full])
    self.reject(full, after: [extra])
  }

  func testRoundedSumCannotHideAnOverclaimAgainstATinyRemainder() throws {
    let total = Decimal(sign: .plus, exponent: 12, significand: 1)
    let tiny = Decimal(sign: .plus, exponent: -27, significand: 1)
    let buy = Transaction(type: .buy, date: self.day.addingTimeInterval(86400),
                          asset: "A", quantity: total, price: 0, expenses: 0)
    let almost = self.disposal(matches: [self.match(buy: buy, buyUnits: total - 10 * tiny)])
    let remaining = self.disposal(matches: [self.match(buy: buy, buyUnits: 10 * tiny)])
    XCTAssertNoThrow(try self.assemble([almost, remaining]))
    XCTAssertNoThrow(try self.assemble([remaining, almost]))
    let excess = self.disposal(matches: [self.match(buy: buy, buyUnits: 11 * tiny)])
    self.reject(excess, after: [almost])
    self.reject(almost, after: [excess])
  }

  func testOnePurchaseIDMustKeepTheSameTermsAcrossSales() throws {
    let id = UUID()
    func claim(at date: Date, asset: String = "A", quantity: Decimal = 2, price: Decimal = 80,
               expenses: Decimal = 0, cost: Decimal? = nil, value: Decimal? = nil) -> Disposal
    {
      let buy = Transaction(id: id, type: .buy, date: date, asset: asset, quantity: quantity, price: price,
                            expenses: expenses, explicitTotalCost: cost, explicitTotalValue: value)
      let sale = Transaction(type: .sell, date: self.day, asset: asset, quantity: 1, price: 100, expenses: 5)
      return self.disposal(sale: sale, matches: [self.match(buy: buy)])
    }
    let first = claim(at: self.day)
    XCTAssertNoThrow(try self.assemble([first, claim(at: self.day.addingTimeInterval(86399))]))
    self.reject(claim(at: self.day.addingTimeInterval(86400)), after: [first])
    self.reject(claim(at: self.day, asset: "B"), after: [first])
    self.reject(claim(at: self.day, quantity: 3), after: [first])
    self.reject(claim(at: self.day, price: 81), after: [first])
    self.reject(claim(at: self.day, expenses: 1), after: [first])
    self.reject(claim(at: self.day, cost: 161), after: [first])
    self.reject(claim(at: self.day, value: 161), after: [first])
  }

  func testSuppliedPurchaseCannotBeInflatedByBothDisposals() throws {
    let id = UUID()
    func purchase(_ units: Decimal) -> Transaction {
      Transaction(id: id, type: .buy, date: self.day, asset: "A", quantity: units, price: 80, expenses: 0)
    }
    let claims = [
      self.disposal(matches: [self.match(buy: purchase(2))]),
      self.disposal(matches: [self.match(buy: purchase(2))])
    ]
    XCTAssertNoThrow(try self.assemble(claims, transactions: [purchase(2)]))
    XCTAssertThrowsError(try self.assemble(claims, transactions: [purchase(1)])) {
      XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentDisposal(claims[0].id))
    }
  }

  func testTransactionCannotBeBothASaleAndAPurchase() {
    let first = self.disposal()
    let buy = Transaction(id: first.sellTransaction.id, type: .buy, date: self.day,
                          asset: "A", quantity: 1, price: 80, expenses: 0)
    let second = self.disposal(matches: [self.match(buy: buy)])
    self.reject(second, after: [first])
    self.reject(first, after: [second])
    self.assertAssemblyError(.inconsistentDisposal(first.id), try self.assemble([first], transactions: [buy]))
    self.assertAssemblyError(.inconsistentDisposal(second.id),
                             try self.assemble([second], transactions: [first.sellTransaction]))
  }

  func testConvertedClaimsUseTheOriginalPurchaseProportions() throws {
    // The sales total 4,774,000,000 old units, exactly 434,000,000 new units.
    // Adding the four allocated rows as Decimals can exceed that total.
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 4874000000 10 0
    SELL 01/04/2024 A 896000000 13.53 0
    SELL 10/04/2024 A 3878000000 14.84 0.03
    RESTRUCT 20/04/2024 A 11:1
    BUY 21/04/2024 A 43000000 5.16 0
    BUY 21/04/2024 A 391000000 14.75 0.02
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let years = result.taxYearSummaries
      XCTAssertEqual(years.flatMap(\.disposals).map(\.bedAndBreakfastMatches.count), [2, 2])
      let checked = try CalculationResult(validating: years, roundingMode: mode, transactions: [], assetEvents: [])
      XCTAssertEqual(checked.taxYearSummaries.map(\.netGain), years.map(\.netGain))
    }
  }

  func testOneRepurchaseCanServeDisposalsAcrossTaxYears() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/03/2024 A 2 40 0
    SELL 05/04/2024 A 1 100 0
    SELL 06/04/2024 A 1 100 0
    BUY 05/05/2024 A 2 80 0
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let matches = result.taxYearSummaries.flatMap(\.disposals).flatMap(\.bedAndBreakfastMatches)
      let repurchase = try XCTUnwrap(result.transactions.last)
      XCTAssertEqual(matches.map(\.buyTransaction.id), [repurchase.id, repurchase.id])
      XCTAssertEqual(matches.map(\.buyDateQuantity), [1, 1])
      XCTAssertNoThrow(try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                             transactions: [], assetEvents: []))
    }
  }

  func testInvalidDatesAndReusedDisposalOrSaleIDs() throws {
    for value in [Double.nan, .infinity, -.infinity] {
      self.reject(self.disposal(sale: self.sale(date: Date(timeIntervalSince1970: value))))
    }
    let first = self.disposal()
    self.reject(first, after: [first])
    self.reject(self.disposal(id: first.id), after: [first])
    self.reject(self.disposal(sale: first.sellTransaction), after: [first])
    XCTAssertNoThrow(try self.assemble([first, self.disposal()]))

    let rows = try InputParser.parse(content: """
    BUY 01/05/2024 A 2 80 0
    SELL 01/05/2024 A 0.5 100 2
    SELL 01/05/2024 A 0.5 100 3
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    let merged = try XCTUnwrap(result.taxYearSummaries.first?.disposals.first)
    let original = try XCTUnwrap(result.transactions.first { $0.type == .sell && $0.expenses == 2 })
    let replay = Disposal(sellTransaction: original, taxYear: self.year, gain: 8, rawAllowableCosts: 42,
                          section104Matches: [], bedAndBreakfastMatches: [])
    XCTAssertNoThrow(try self.assemble([merged]))
    XCTAssertNoThrow(try self.assemble([replay]))
    self.reject(replay, after: [merged])

    let purchase = Transaction(id: original.id, type: .buy, date: self.day,
                               asset: "A", quantity: 1, price: 80, expenses: 0)
    let conflicting = self.disposal(matches: [self.match(buy: purchase)])
    self.assertAssemblyError(.inconsistentDisposal(conflicting.id),
                             try self.assemble([conflicting], transactions: [merged.sellTransaction]))
    self.assertAssemblyError(.inconsistentDisposal(merged.id), try self.assemble([merged], transactions: [purchase]))
    XCTAssertNoThrow(try self.assemble([merged], transactions: result.transactions))
  }

  func testClosingHoldingsRequireValidAmountsAndConsistentPoolSnapshots() throws {
    func source(units: Decimal = 2, cost: Decimal = 80) -> Section104Match {
      Section104Match(transactionId: UUID(), quantity: 1, cost: 40, date: self.day,
                      poolQuantity: units, poolCost: cost)
    }
    func checked(asset: String = "A", units: Decimal = 2, cost: Decimal = 80,
                 pool: [Section104Match] = []) throws -> CalculationResult
    {
      let holding = Section104Holding(quantity: units, costBasis: cost, pool: pool)
      return try CalculationResult(validating: [], roundingMode: .perDisposal, transactions: [],
                                   assetEvents: [], holdings: [asset: holding])
    }
    let sources = [source(), source()]
    let valid = try checked(pool: sources)
    XCTAssertEqual(valid.holdings["A"]?.pool.map(\.transactionId), sources.map(\.transactionId))
    self.assertAssemblyError(.inconsistentHolding("A B"), try checked(asset: "A B"))
    for invalid in [Decimal.nan, -1] {
      self.assertAssemblyError(.inconsistentHolding("A"), try checked(units: invalid))
      self.assertAssemblyError(.inconsistentHolding("A"), try checked(cost: invalid))
    }
    for other in [source(units: 3), source(cost: 90)] {
      self.assertAssemblyError(.inconsistentHolding("A"), try checked(pool: [source(), other]))
    }
  }

  func testTransfersRequireSafeValuesAndUniqueTransferAndSourceIDs() throws {
    func checked(_ transfers: [SpouseTransferOut]) throws -> CalculationResult {
      try CalculationResult(validating: [], roundingMode: .perDisposal, transactions: [],
                            assetEvents: [], spouseTransfersOut: transfers)
    }
    let invalid = Transaction(type: .spouseOut, date: Date(timeIntervalSince1970: .nan), asset: "A",
                              quantity: 1, price: 0, expenses: 0)
    let source = Transaction(type: .spouseOut, date: self.day, asset: "A", quantity: 1, price: 0, expenses: 0)
    let other = Transaction(type: .spouseOut, date: self.day, asset: "A", quantity: 2, price: 0, expenses: 0)
    let first = SpouseTransferOut(transaction: source, costBasis: 10)
    let second = SpouseTransferOut(transaction: other, costBasis: 20)
    XCTAssertEqual(try checked([first, second]).spouseTransfersOut.map(\.id), [first.id, second.id])
    for transfer in [
      SpouseTransferOut(transaction: invalid, costBasis: 1),
      SpouseTransferOut(transaction: self.sale(), costBasis: 1),
      SpouseTransferOut(transaction: other, costBasis: -1),
      SpouseTransferOut(transaction: other, costBasis: .nan),
      SpouseTransferOut(id: first.id, transaction: other, costBasis: 20),
      SpouseTransferOut(transaction: source, costBasis: 10)
    ] {
      self.assertAssemblyError(.inconsistentTransfer(transfer.id), try checked([first, transfer]))
    }
  }

  func testReassemblyPreservesFractionalAllocationsAcrossSameDayFills() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/05/2024 A 1.0000000000000000000000004 10 0
    BUY 01/05/2024 A 1.0000000000000000000000006 10 0
    SELL 01/05/2024 A 2.000000000000000000000001 15 0
    """)
    let result = try CGTEngine.calculate(inputData: rows)
    XCTAssertNoThrow(try CalculationResult(validating: result.taxYearSummaries, roundingMode: .perDisposal,
                                           transactions: result.transactions, assetEvents: []))
  }

  func testEngineMatchesReassembleAcrossUnitChangesAndSpouseAllocations() throws {
    let rows = try InputParser.parse(content: """
    BUY 01/01/2024 A 10 10 0
    SELL 01/03/2024 A 1 5 0
    SELL 01/05/2024 A 3 100 1
    SPOUSEOUT 01/05/2024 A 1
    SPLIT 02/05/2024 A 2
    BUY 03/05/2024 A 4 11 0.01
    """)
    for mode in [RoundingMode.perDisposal, .aggregate] {
      let result = try CGTEngine.calculate(inputData: rows, roundingMode: mode)
      let checked = try CalculationResult(validating: result.taxYearSummaries, roundingMode: mode,
                                          transactions: result.transactions, assetEvents: result.assetEvents)
      XCTAssertEqual(checked.taxYearSummaries.count, 2)
      XCTAssertEqual(checked.lossCarryForward, result.lossCarryForward)
    }
  }
}
