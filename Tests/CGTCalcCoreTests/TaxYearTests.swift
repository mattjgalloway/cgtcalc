@testable import CGTCalcCore
import XCTest

/// Tests for TaxYear
final class TaxYearTests: XCTestCase {
  private func date(_ value: String) throws -> Date {
    try DateParser.parse(value)
  }

  func testTaxYearFromDate_BeforeApril6() throws {
    // April 5, 2020 should be tax year 2019/2020
    let parsedDate = try self.date("05/04/2020")
    let taxYear = TaxYear.from(date: parsedDate)
    XCTAssertEqual(taxYear.startYear, 2019)
    XCTAssertEqual(taxYear.label, "2019/2020")
  }

  func testTaxYearFromDate_AfterApril6() throws {
    // April 6, 2020 should be tax year 2020/2021
    let parsedDate = try self.date("06/04/2020")
    let taxYear = TaxYear.from(date: parsedDate)
    XCTAssertEqual(taxYear.startYear, 2020)
    XCTAssertEqual(taxYear.label, "2020/2021")
  }

  func testTaxYearFromDate_MidYear() throws {
    // Mid-year should be in the correct tax year
    // January 2020 is in tax year 2019/2020
    let parsedDate = try self.date("15/01/2020")
    let taxYear = TaxYear.from(date: parsedDate)
    XCTAssertEqual(taxYear.startYear, 2019)
    XCTAssertEqual(taxYear.label, "2019/2020")
  }

  func testTaxYearFromDate_April5Boundary() throws {
    // Test exact boundary: April 5
    let parsedDate = try self.date("05/04/2021")
    let taxYear = TaxYear.from(date: parsedDate)
    XCTAssertEqual(taxYear.startYear, 2020)
  }

  func testTaxYearFromDate_April6Boundary() throws {
    // Test exact boundary: April 6
    let parsedDate = try self.date("06/04/2021")
    let taxYear = TaxYear.from(date: parsedDate)
    XCTAssertEqual(taxYear.startYear, 2021)
  }

  func testTaxYearContains() throws {
    let taxYear = TaxYear(startYear: 2019)

    // Start date (April 6) should be included
    let startDate = try self.date("06/04/2019")
    XCTAssertTrue(taxYear.contains(startDate))

    // End date (April 5) should be included
    let endDate = try self.date("05/04/2020")
    XCTAssertTrue(taxYear.contains(endDate))

    // Mid-year should be included
    let midDate = try self.date("01/01/2020")
    XCTAssertTrue(taxYear.contains(midDate))

    // Before tax year should not be included
    let beforeDate = try self.date("05/04/2019")
    XCTAssertFalse(taxYear.contains(beforeDate))

    // After tax year should not be included
    let afterDate = try self.date("06/04/2020")
    XCTAssertFalse(taxYear.contains(afterDate))
  }

  func testTaxYearComparison() {
    let taxYear2019 = TaxYear(startYear: 2019)
    let taxYear2020 = TaxYear(startYear: 2020)

    XCTAssertTrue(taxYear2019 < taxYear2020)
    XCTAssertFalse(taxYear2020 < taxYear2019)
  }

  func testTaxYearLabel() {
    let taxYear = TaxYear(startYear: 2019)
    XCTAssertEqual(taxYear.label, "2019/2020")
  }

  func testTaxYearStartDate() throws {
    let taxYear = TaxYear(startYear: 2019)
    let expected = try self.date("06/04/2019")
    XCTAssertEqual(taxYear.startDate, expected)
  }

  func testTaxYearEndDate() throws {
    let taxYear = TaxYear(startYear: 2019)
    let expected = try self.date("05/04/2020")
    XCTAssertEqual(taxYear.endDate, expected)
  }

  func testBuiltInCoverageMatchesDocumentedDisposalYears() throws {
    let provider = BuiltInTaxRateProvider()
    for year in 2013 ... 2026 {
      XCTAssertNotNil(provider.rates(for: TaxYear(startYear: year)))
    }
    for day in ["05/04/2013", "06/04/2027"] {
      XCTAssertNil(try provider.rates(for: TaxYear.from(date: self.date(day))))
    }
  }

  func testTaxRatesInclude2026_2027() throws {
    let rates = try TaxRateLookup.rates(for: TaxYear(startYear: 2026))
    XCTAssertEqual(rates.exemption, 3000)
  }

  func testLastDayIncludesTimesAfterMidnight() throws {
    let instant = try self.date("05/04/2024").addingTimeInterval(86399)
    XCTAssertTrue(TaxYear.from(date: instant).contains(instant))
    XCTAssertFalse(TaxYear.from(date: instant).contains(instant.addingTimeInterval(1)))
  }

  func testMissingLegacyRatesIdentifyTheBuiltInTable() {
    XCTAssertThrowsError(try TaxRateLookup.rates(for: TaxYear(startYear: 2000))) { error in
      guard case TaxRateLookup.LookupError.missingTaxRates(let year) = error else {
        return XCTFail("Unexpected lookup error")
      }
      XCTAssertEqual(year, 2000)
      XCTAssertTrue(error.localizedDescription.contains("BuiltInTaxRateProvider"))
    }
  }

  func testRateChangeWordingUsesTheCutoffInUTC() throws {
    let year = TaxYear(startYear: 2024)
    let cutoff = try XCTUnwrap(year.specialCapitalGainsRateChangeLastOldRateDate)
    XCTAssertEqual(year.specialCapitalGainsRateChangeLabel, DateParser.dayAndMonth(cutoff))
    XCTAssertEqual(year.specialCapitalGainsRateChangeLabel, "29th October")
    XCTAssertNil(TaxYear(startYear: 2025).specialCapitalGainsRateChangeLabel)
    for (date, label) in [
      ("01/01/2024", "1st January"),
      ("02/02/2024", "2nd February"),
      ("03/03/2024", "3rd March"),
      ("11/04/2024", "11th April"),
      ("12/05/2024", "12th May"),
      ("13/06/2024", "13th June"),
      ("21/07/2024", "21st July"),
      ("22/08/2024", "22nd August"),
      ("23/09/2024", "23rd September"),
      ("31/12/2024", "31st December")
    ] {
      let midnight = try self.date(date)
      XCTAssertEqual(DateParser.dayAndMonth(midnight), label)
      XCTAssertEqual(DateParser.dayAndMonth(midnight.addingTimeInterval(86399)), label)
    }
  }
}
