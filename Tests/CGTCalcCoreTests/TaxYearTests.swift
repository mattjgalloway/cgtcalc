@testable import CGTCalcCore
import XCTest

/// Tests for TaxYear
final class TaxYearTests: XCTestCase {
  private func date(_ value: String) throws -> Date {
    try DateParser.parse(value)
  }

  func testTaxYearBoundariesAreInclusiveUTCDays() throws {
    let year = TaxYear(startYear: 2019)
    XCTAssertEqual(year.label, "2019/2020")
    XCTAssertEqual(year.startDate, try self.date("06/04/2019"))
    XCTAssertEqual(year.endDate, try self.date("05/04/2020"))

    for (day, expectedStart) in [
      ("05/04/2019", 2018), ("06/04/2019", 2019), ("01/01/2020", 2019),
      ("05/04/2020", 2019), ("06/04/2020", 2020)
    ] {
      let midnight = try self.date(day)
      for instant in [midnight, midnight.addingTimeInterval(86399)] {
        XCTAssertEqual(TaxYear.from(date: instant).startYear, expectedStart, day)
        XCTAssertEqual(year.contains(instant), expectedStart == 2019, day)
      }
    }
  }

  func testTaxYearComparison() {
    let taxYear2019 = TaxYear(startYear: 2019)
    let taxYear2020 = TaxYear(startYear: 2020)

    XCTAssertTrue(taxYear2019 < taxYear2020)
    XCTAssertFalse(taxYear2020 < taxYear2019)
  }

  func testBuiltInExemptionsForEachSupportedYear() throws {
    // Annual exempt amounts for individuals.
    // https://www.gov.uk/guidance/capital-gains-tax-rates-and-allowances
    // https://www.legislation.gov.uk/ukpga/2014/26/part/1/chapter/1/crossheading/capital-gains-tax
    let amounts: [(Int, Decimal)] = [
      (2013, 10900), (2014, 11000), (2015, 11100), (2016, 11100), (2017, 11300),
      (2018, 11700), (2019, 12000), (2020, 12300), (2021, 12300), (2022, 12300),
      (2023, 6000), (2024, 3000), (2025, 3000), (2026, 3000)
    ]
    let provider = BuiltInTaxRateProvider()
    for (start, exemption) in amounts {
      let year = TaxYear(startYear: start)
      XCTAssertEqual(provider.rates(for: year)?.exemption, exemption, year.label)
      XCTAssertEqual(try TaxRateLookup.rates(for: year).exemption, exemption, year.label)
    }
    for day in ["05/04/2013", "06/04/2027"] {
      XCTAssertNil(try provider.rates(for: TaxYear.from(date: self.date(day))))
    }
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
