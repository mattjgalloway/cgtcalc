import CGTCalcCore
import Foundation
import XCTest

final class PublicAPIResultValidationTests: XCTestCase {
  private let day = try! DateParser.parse("01/05/2024")
  private let year = TaxYear(startYear: 2024)

  private func sale(date: Date? = nil, fee: Decimal = 5) -> Transaction {
    Transaction(type: .sell, date: date ?? self.day, asset: "A", quantity: 1, price: 100, expenses: fee)
  }

  private func match(units: Decimal = 1, cost: Decimal = 80) -> BedAndBreakfastMatch {
    let buy = Transaction(type: .buy, date: self.day, asset: "A", quantity: 1, price: 80, expenses: 0)
    return BedAndBreakfastMatch(buyTransaction: buy, quantity: units, buyDateQuantity: 1,
                                eventAdjustment: 0, cost: cost)
  }

  private func disposal(id: UUID = UUID(), sale: Transaction? = nil, costs: Decimal = 85,
                        matches: [BedAndBreakfastMatch] = [], pool: [Section104Match] = []) -> Disposal
  {
    Disposal(id: id, sellTransaction: sale ?? self.sale(), taxYear: self.year, gain: 100 - costs,
             rawAllowableCosts: costs, section104Matches: pool, bedAndBreakfastMatches: matches)
  }

  /// The annual numbers balance in these examples, even for the contradictory disposals.
  private func assemble(_ disposals: [Disposal]) throws -> CalculationResult {
    let total = disposals.reduce(Decimal.zero) { $0 + $1.gain }
    let summary = TaxYearSummary(taxYear: self.year, disposals: disposals, totalGain: total, totalLoss: 0,
                                 netGain: total, exemption: 3000, taxableGain: 0, lossCarryForward: 0)
    return try CalculationResult(validating: [summary], roundingMode: .perDisposal, transactions: [], assetEvents: [])
  }

  private func reject(_ disposal: Disposal, after previous: [Disposal] = [],
                      file: StaticString = #filePath, line: UInt = #line)
  {
    XCTAssertThrowsError(try self.assemble(previous + [disposal]), file: file, line: line) {
      XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentDisposal(disposal.id), file: file, line: line)
    }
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
    self.reject(self.disposal(matches: [self.match(units: 0.5)]))
    self.reject(self.disposal(matches: [self.match(cost: .nan)]))
    self.reject(self.disposal(matches: [self.match(units: 0.5, cost: -1), self.match(units: 0.5, cost: 81)]))
    let pool = Section104Match(transactionId: UUID(), quantity: 1, cost: 80, date: self.day.addingTimeInterval(-86400),
                               poolQuantity: 5, poolCost: 400)
    XCTAssertNoThrow(try self.assemble([self.disposal(pool: [pool])]))
    self.reject(self.disposal(costs: 80, pool: [pool]))
    let tooSmall = Section104Match(transactionId: UUID(), quantity: 1, cost: 80, date: pool.date,
                                   poolQuantity: 0.5, poolCost: 40)
    self.reject(self.disposal(pool: [tooSmall]))
    self.reject(self.disposal(matches: [self.match(cost: 0)], pool: [pool]))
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
    let original = result.transactions[1]
    let replay = Disposal(sellTransaction: original, taxYear: self.year, gain: 8, rawAllowableCosts: 42,
                          section104Matches: [], bedAndBreakfastMatches: [])
    XCTAssertNoThrow(try self.assemble([merged]))
    self.reject(replay, after: [merged])
  }

  func testAuxiliaryReportRowsRejectUnsafeValues() throws {
    for amount in [Decimal.nan, -1] {
      XCTAssertThrowsError(try CalculationResult(validating: [], roundingMode: .perDisposal, transactions: [],
                                                 assetEvents: [], holdings: ["A": Section104Holding(
                                                   quantity: 1,
                                                   costBasis: amount)]))
    }
    let invalid = Transaction(type: .spouseOut, date: Date(timeIntervalSince1970: .nan), asset: "A",
                              quantity: 1, price: 0, expenses: 0)
    let valid = Transaction(type: .spouseOut, date: self.day, asset: "A", quantity: 1, price: 0, expenses: 0)
    for transfer in [
      SpouseTransferOut(transaction: invalid, costBasis: 1),
      SpouseTransferOut(transaction: valid, costBasis: -1)
    ] {
      XCTAssertThrowsError(try CalculationResult(validating: [], roundingMode: .perDisposal,
                                                 transactions: [], assetEvents: [], spouseTransfersOut: [transfer]))
      {
        XCTAssertEqual($0 as? CalculationResult.AssemblyError, .inconsistentTransfer(transfer.id))
      }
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
