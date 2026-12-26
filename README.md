# cgtcalc: UK capital gains tax calculator

![Build status](https://github.com/mattjgalloway/cgtcalc/actions/workflows/swift.yml/badge.svg)
[![codecov](https://codecov.io/gh/mattjgalloway/cgtcalc/branch/master/graph/badge.svg)](https://codecov.io/gh/mattjgalloway/cgtcalc)

> Note: This project was fully rewritten (AI natively) for the `0.2.0` release.

**DISCLAIMER: I am not a financial professional and cannot give tax advice. This calculator is intended for sample purposes only. Always do your own calculations for your self assessment. I accept no responsibility for any errors this calculator produces.**

`cgtcalc` is a command line application written in Swift which calculates UK capital gains tax based on a set of transactions. You feed it an input list of transactions and it outputs a summary of each tax year's gain (or loss) and the details for the disposal events that make up the gain (or loss).

## Why?

I developed this because I needed something that would take my transactions and calculate capitals gains tax. I wanted something which would check my manual working. I developed it in Swift because I wanted to see how building a console app in Swift was.

There are other excellent calculators out there, such as [CGTCalculator](http://www.cgtcalculator.com/), however I couldn't find one which did everything that I need. The missing piece seemed to be handling of fund equalisation payments and dividends that need to be accounted for in accumulation funds.

## What does it support?

Currently the calculator supports the following acquisition-to-disposal matching rules, in this order:

1. Same day trades.
2. Bed & breakfast trades where you purchase an asset within 30 days of selling the same asset.
3. Section 104 holding.

Important assumption:

- 30-day matching currently assumes the disposer is UK resident at the time of the later acquisition.

The calculator accepts acquisitions and asset events from 6 April 2008. The built-in annual exempt amounts cover disposals from **6 April 2013 to 5 April 2027 inclusive** (tax years `2013/2014` through `2026/2027`). For other disposal years within the supported input period, the CLI reports missing rates. Swift callers can supply a `TaxRateProvider` for those years.

For [fund distributions](#accounting-for-dividends), equalisation paid back to you reduces allowable cost. Taxable income retained in accumulation units increases allowable cost. Use [`ERI` for reporting offshore funds](#excess-reportable-income-eri-on-reporting-offshore-funds) to enter excess reportable income per unit.

For interpretation choices and implementation policies that affect tax outcomes, see [TAX_DECISIONS.md](TAX_DECISIONS.md).

## What does it not support?

Currently there is no support for:

1. Transactions before 6th April 2008.
2. Disposals outside `2013/2014` through `2026/2027` when using the built-in rates.
3. The additional HMRC identification fallback where, if same-day + 30-day + Section 104 still do not fully identify a disposal, the remainder is matched with later acquisitions beyond the 30-day window.
4. Anything not represented by the supported input row types documented below.

### Unsupported Same-Date Combinations

Input rows carry dates, not legally meaningful intraday timestamps. To avoid making tax results depend on file order, the calculator rejects these same-asset combinations on one date:

- `DIVIDEND` or `CAPRETURN` with any transaction or restructure
- `SPLIT`, `UNSPLIT`, or `RESTRUCT` with `BUY` or `SPOUSEIN`
- more than one `SPLIT`, `UNSPLIT`, or `RESTRUCT`

One restructure may share a date with `SELL` and/or `SPOUSEOUT`. The restructure is treated as effective first, so outbound quantities must be entered on the post-restructure basis. Ambiguous combinations raise `unsupportedSameDateCombination`; move a row to its correct legal effective/entitlement date rather than using file order to imply timing.

### Unsupported Identification Cases

If an input requires share identification beyond:

1. same-day acquisitions
2. acquisitions in the following 30 days
3. Section 104 pooling

the calculator currently does not implement HMRC's further "later acquisitions" fallback stage. In those cases the engine raises an `unsupportedLaterAcquisitionIdentification` calculation error.

## Platforms

The library and console app both run on macOS and Linux.
Minimum macOS deployment target is macOS 15.
Text output works on both platforms. PDF output is currently available on macOS only.

## Usage

Using `cgtcalc` is simple. All you need to do is the following:

  1. Clone the repository.
  2. Put your transactions into a file, such as `data.txt`.
  3. Run `swift run cgtcalc data.txt`.

That's pretty much it. You'll then see output on your console showing the calculations and a summary for all tax years that have tax events in them.
By default the output format is text. You can select another formatter using `--format`.
For PDF output, use `--format pdf --output-file report.pdf` (available on macOS only).

Full usage can be found by running with `-h`:
```
USAGE: cgtcalc <filename> [--output-file <output-file>] [--format <format>] [--rounding <rounding>]

ARGUMENTS:
  <filename>              The input data filename (use '-' for stdin)

OPTIONS:
  -o, --output-file <output-file>
                          Output file
  -f, --format <format>   Output format (text or pdf on macOS, text only on Linux)
  --rounding <rounding>   Rounding policy: per-disposal or aggregate (default: per-disposal)
  --version               Show the version.
  -h, --help              Show help information.
```

### Calculation precision

Both rounding modes use the same trades, matching rules and pooled costs. A change of units should preserve the total cost. For example, after buying ten units for £100,000 and consolidating three old units into one, selling two new units for £60,000 with no fees should break even. For asset `F` on 2 January 2024, enter `RESTRUCT 02/01/2024 F 3:1` to preserve the ratio. A decimal multiplier such as `0.33333333` describes a different quantity.

The calculator keeps amounts and quantities as decimals. For divisions that repeat, it also tracks fractions where possible. Three independent costs of £302/3 can then add to exactly £302 in aggregate mode, even though the individual workings end in repeating digits. A real expense still counts, even when it is too small to show at the usual display precision.

The arithmetic has finite range. If a fraction grows too large to track, or the result still repeats, the calculator uses the decimal allocation. A last digit can matter at a whole-pound boundary. The [precision guarantees and limits](TAX_DECISIONS.md#precision-guarantees-and-limits) explain the safeguards and remaining limits. For spouse transfers, copy the full `SPOUSEIN` row containing `TOTALCOST` from the text report.

### Rounding for tax returns

`per-disposal` keeps the existing whole-pound calculation for each disposal and remains the default. Use `swift run cgtcalc data.txt --rounding aggregate` to combine amounts for each tax year before whole-pound rounding. With the library, call `CGTEngine.calculate(inputData: data, roundingMode: .aggregate)` and pass that result to either formatter.

Aggregate mode rounds gross proceeds and gains down and rounds allowable costs and loss magnitudes up. Allowable costs include eligible dealing fees once. Text and PDF show those costs in the summary, along with unrounded workings and rounded return figures. The four boxes are rounded independently and can differ by £1 when both sides reconcile exactly for a single asset category. A mixed report covers all supplied disposals. Use figures for the relevant category on the SA108 for that tax year.

The annual calculation uses current-year losses first, then the annual exemption, then eligible brought-forward losses. The new loss available to carry is the exact unused current-year loss rounded up once under this project's aggregate policy. The resulting whole-pound closing balance feeds the next year within the run. When switching rounding modes, reconcile the opening balance with the prior balance already reported or agreed with HMRC. The report derives its opening balance from the history supplied to the calculator. See the [rounding and reporting decisions](TAX_DECISIONS.md#rounding-and-reporting).

The 2024/25 rate-period subtotals in aggregate mode are unrounded workings for the [HMRC rate adjustment](https://www.gov.uk/guidance/work-out-your-capital-gains-tax-adjustment-for-the-2024-to-2025-tax-year).

### Input data

Write dates as `DD/MM/YYYY` with ASCII digits, including leading zeros. For example, `29/02/2024` is valid.

Asset identifiers are case-sensitive. Use one non-empty token in both text and Swift inputs. Letters from different scripts, accents and punctuation are supported. Whitespace, Unicode control characters and format characters such as zero-width spaces and embedded byte-order marks are rejected. If the error names a code point such as `U+200B`, check the identifier against the original trade and retype it. The calculator never strips hidden characters to merge holdings.

If identifiers such as `VWRL` and `vwrl` appear together, the CLI warns on stderr and lists the first line of each spelling. Check the identifiers against your records. Each spelling keeps its own holding. Swift callers can use `InputParser.parseWithWarnings(content:)` or `CalculationInputValidator.assetCaseWarnings(transactions:assetEvents:)` to inspect the spellings.

Each row of the input file starts with the kind of data followed by details. For example a buy transaction, for 200 shares of LON:FOOBAR on 01/01/2020 at £1.50 with £20 expenses would be as follows:

```
BUY 01/01/2020 LON:FOOBAR 200 1.5 20
```

The full list of kinds of data are as follows:

| **Kind**    | **Category** | **Description** | **Fields** |
|-------------|--------------|-----------------|------------|
| `BUY`       | Transaction  | Buy transaction | `<DATE> <ASSET> <AMOUNT> <PRICE> <EXPENSES>` |
| `SELL`      | Transaction  | Sell transaction | `<DATE> <ASSET> <AMOUNT> <PRICE> <EXPENSES>` |
| `SPOUSEIN`  | Transaction  | No-gain/no-loss transfer in from spouse/civil partner | `<DATE> <ASSET> <AMOUNT> TOTALCOST <EXACT_TOTAL_COST>` |
| `SPOUSEOUT` | Transaction  | No-gain/no-loss transfer out to spouse/civil partner (costed using normal share-identification ordering) | `<DATE> <ASSET> <AMOUNT>` |
| `CAPRETURN` | Asset event  | Deduct equalisation paid back to you from allowable cost | `<DATE> <ASSET> <AMOUNT> <VALUE>` |
| `DIVIDEND`  | Asset event  | Add retained taxable income (excluding equalisation) to allowable cost | `<DATE> <ASSET> <AMOUNT> <VALUE>` |
| `ERI`       | Asset event  | Add excess reportable income for a reporting offshore fund | `<PERIOD_END> <ASSET> <GBP_PER_UNIT>` |
| `SPLIT`     | Asset event  | Stock split     | `<DATE> <ASSET> <MULTIPLIER>` |
| `UNSPLIT`   | Asset event  | Stock un-split  | `<DATE> <ASSET> <MULTIPLIER>` |
| `RESTRUCT`  | Asset event  | Exact-ratio share restructure using old:new units | `<DATE> <ASSET> <OLD>:<NEW>` |

Rows must contain exactly the fields shown above; extra trailing fields are rejected.
Numeric tokens accept ASCII decimal digits with optional `£` and valid thousands separators (for example `1234.56`, `1,234.56`, `£1,234.56`). Scientific notation is rejected.

Notes for spouse transfers:

- `SPOUSEOUT` does not take price or expenses. In Swift, set `price` and `expenses` to zero and leave `explicitTotalCost` and `explicitTotalValue` unset. The calculator derives transferred allowable cost using normal share-identification ordering (same day, then following 30 days, then Section 104 fallback) and reports it in a dedicated `SPOUSE TRANSFERS OUT` section.
- The `SPOUSEOUT` report emits a machine-copyable `SPOUSEIN ... TOTALCOST ...` row. This exact total transferred cost is the authoritative handoff to the recipient's calculation. Copy the complete row starting at `SPOUSEIN`. If it wraps in the PDF, copy it from the text report.
- Legacy `SPOUSEIN <DATE> <ASSET> <AMOUNT> <PRICE>` rows remain supported as user-supplied per-unit basis. The displayed rounded average cost is informational and should not be transcribed when an exact `TOTALCOST` handoff is available.
- This tool calculates one person at a time; use separate input files/runs for each spouse/civil partner.

## Example

Given the following input in a file called `data.txt`:
```
BUY 05/12/2019 GB00B41YBW71 500 4.7012 2
SELL 28/11/2019 GB00B41YBW71 2000 4.6702 12.5
BUY 28/08/2018 GB00B41YBW71 1000 4.1565 12.5
BUY 01/03/2018 GB00B41YBW71 1000 3.6093 2
```

The tool can be invoked like so:
```
swift run cgtcalc data.txt
```

The default report shows how each disposal was calculated. Quantities normally use up to eight decimal places. Prices, expenses, adjustments and the gain before whole-pound rounding normally use up to five. Extra digits keep small amounts visible and limit rounding differences on large trades. Long calculations with three or more matched costs put each cost on a separate line.

The calculator works from the original inputs. If the displayed calculation would differ from the underlying gain by half a penny or more, change the whole-pound result or misstate a break-even sale, the report shows the recorded gross proceeds less allowable costs instead. Aggregate mode always shows those totals. The transaction and asset event listings retain the original precision.

Holdings normally show up to eight decimal places for quantities and five for costs. Use the closing total allowable cost to check the holding. The report rounds it independently of the average unit cost. Multiplying the displayed average by the quantity can give a different total, especially on large holdings. A positive cost that would round to zero appears as `<£0.00001`.

```
# SUMMARY

Tax year    Gain    Proceeds   Allowable costs   Exemption   Loss carry   Taxable gain
======================================================================================
2019/2020   £1140   £9340      £8200             £12000      £0           £0


# TAX YEAR DETAILS

## TAX YEAR 2019/2020

1 gains with total of 1140.
0 losses with total of 0.

1) SOLD 2000 of GB00B41YBW71 on 28/11/2019 for GAIN of £1140
Matches with:
  - BED & BREAKFAST: 500 bought on 05/12/2019 at £4.7012
  - SECTION 104: 1500 of 2000 units at average cost £3.89015
Calculation: (2000 * 4.6702 - 12.5) - ( (500 * 4.7012 + 2) + (1500 * 3.89015) ) = 1140.075 (rounded down to 1140)


# TAX RETURN INFORMATION

Rounding: per-disposal. These totals cover all supplied disposals. Use figures for the relevant asset category when completing an SA108 section.

2019/2020: Disposals = 1, proceeds = 9340, allowable costs = 8200, total gains = 1140, total losses = 0
    > Brought-forward losses used = 0, losses to carry forward = 0


# HOLDINGS

GB00B41YBW71: 500 units, average cost £3.89015 per unit, total allowable cost £1945.075


# TRANSACTIONS

05/12/2019 BOUGHT 500 of GB00B41YBW71 at £4.7012 with £2 expenses
28/11/2019 SOLD 2000 of GB00B41YBW71 at £4.6702 with £12.5 expenses
28/08/2018 BOUGHT 1000 of GB00B41YBW71 at £4.1565 with £12.5 expenses
01/03/2018 BOUGHT 1000 of GB00B41YBW71 at £3.6093 with £2 expenses


# ASSET EVENTS

NONE
```

## Accounting for dividends

**NOTE: The information in this section is my own interpretation. See disclaimer at the top of this README.**

The first distribution after you buy fund units may include equalisation. Check the share class and the voucher to see whether the fund paid that capital back to you or retained it.

- **Income units (Inc)** — enter the equalisation paid back to you as `CAPRETURN`. Leave ordinary cash income out of this CGT calculation. An income-only payment does not change the cost basis, but the calculator may need its distribution date to identify which units qualify for later equalisation.
- **Accumulation units (Acc)** — enter the taxable income retained by the fund as `DIVIDEND`. If the voucher shows a total that includes retained equalisation, subtract the equalisation once to get the income figure. If it already shows taxable income separately, use that figure directly. **Omit `CAPRETURN` for retained equalisation.**

For example, suppose you buy 100 units of each class for £1,000 each. Both vouchers show £30 taxable income and £10 equalisation. The accumulation class retains all £40 and the income class pays out £40.

```text
BUY 01/01/2024 FUND-ACC 100 10 0
BUY 01/01/2024 FUND-INC 100 10 0
DIVIDEND 01/04/2024 FUND-ACC 100 30
CAPRETURN 01/04/2024 FUND-INC 100 10
```

The allowable cost becomes **£1,030 for FUND-ACC** and **£990 for FUND-INC**. Each `CAPRETURN` row instructs the calculator to deduct capital. Adding one for the £10 retained by FUND-ACC would leave its cost £10 too low.

See HMRC's guidance on [equalisation paid back to investors](https://www.gov.uk/hmrc-internal-manuals/capital-gains-manual/cg57705) and [accumulation units](https://www.gov.uk/hmrc-internal-manuals/capital-gains-manual/cg57707). [Fundsmith's prospectus, section 34.4](https://www.fundsmith.co.uk/media/xynh0gzl/fundsmith-equity-fund-prospectus-2024.pdf#page=67) explains how the two share classes handle equalisation.

### Income-only distribution periods

If a `CAPRETURN` lists fewer units than the calculator expects, check the earlier vouchers for a missing distribution. For a confirmed income-only distribution with no cost adjustment, use a zero-value `DIVIDEND` row with the full holding on its entitlement date. This closes the period without adding income to the pool.

```text
BUY 01/01/2024 INC 100 10 0
DIVIDEND 01/03/2024 INC 100 0
BUY 01/04/2024 INC 20 12 0
CAPRETURN 01/06/2024 INC 20 5
```

The March row closes the period for the first 100 units. Only the 20 bought in April count towards the June return. Without the March row the calculator expects 120. Only record a period end that appears in your fund records.

### Distribution dates and quantities

`AMOUNT` is the number of eligible units. `VALUE` is the total in pounds for those units.

- `CAPRETURN` and `DIVIDEND` should be dated using the effective / entitlement date for the holding, not merely the later cash reporting date.
- `DIVIDEND` adds allowable cost to the Section 104 pool on its effective date. Same-day and 30-day matches use the acquisition cost, including any applicable `CAPRETURN` adjustment.
- `CAPRETURN` supports fund equalisation cost reductions, not general company capital distributions. A return exceeding the remaining allowable cost attributable to its units is rejected rather than treated as a part disposal.
- The calculator groups `DIVIDEND` and `CAPRETURN` rows separately by asset and date. It sums amounts and values before validation and cost allocation.
- When both event types occur for one asset/date, `DIVIDEND` is applied before `CAPRETURN` cost-floor validation regardless of input row order.
- A distribution cannot share its entitlement date with a transaction or restructure for the same asset; date-only input cannot determine which units participate.
- The summed `DIVIDEND` amount must match the holding quantity on that date.
- The summed `CAPRETURN` amount must match the Group II tranche for that distribution period, i.e. the units bought since the last distribution date and still held at the event date.
- The first distribution closes the period for a purchase. Only units still held qualify. If a sale or transfer out intervenes between a matched purchase and the distribution, the pool receives any remaining adjustment on the distribution date.
- Asset-event amount validation allows a small tolerance for broker/fund rounding dust: the summed amount must match the expected units within `max(0.0001, expected units * 0.00001)`.
- When a mismatch is accepted within that tolerance, cost-basis adjustments are apportioned using the calculator's eligible holding quantity, not the broker-rounded reported amount.
- Proportional event values normally round to the nearest 10 decimal places. If a fully eligible matched purchase has an exact net cost after equalisation, the calculator uses that cost so a return and an equal fee cancel exactly. Whole-pound reporting uses the selected rounding mode later.
- Same-day same-asset sells are merged into one effective disposal for calculation and rounding.

### Excess Reportable Income (ERI) on reporting offshore funds

Use one `ERI` row per share class and reporting period. Enter the **last day of the fund’s reporting period** and the **qualifying excess in pounds per unit**. For example, if the fund reports 2.5p per unit for the period ending 30 September 2024, enter `ERI 30/09/2024 FUND 0.025`. Convert foreign currency to GBP before entry. The calculator works out the number of eligible units and the total.

If you used `DIVIDEND` to model this same income, **replace that row**. Keeping both would count it twice. Leave ordinary accumulation distributions as `DIVIDEND`. An `ERI` row leaves the equalisation period and voucher checks unchanged.

#### A sale and repurchase across the reporting period end

```text
BUY 01/04/2024 FUND 100 10 0
SELL 20/09/2024 FUND 40 15 0
ERI 30/09/2024 FUND 1.00
BUY 05/10/2024 FUND 40 14 0
SELL 15/05/2025 FUND 100 15 0
```

On 30 September you hold 60 units. The October purchase matches the 40 sold in September, so **100 units qualify** for ERI under the [cross-period rule](https://www.gov.uk/hmrc-internal-manuals/investment-funds/ifm13326). The first sale gains £40. The £100 ERI increases the pooled cost to £1,100, leaving a £400 gain on the final sale. See the [full report](Tests/CGTCalcCoreTests/TestData/Examples/Outputs/ERIAcrossReportingPeriods.txt).

- Include all trades through the full 30-day matching window, even across tax years. The calculation uses the closing balance after trades and any unit change on the period end. A zero rate or zero eligible units gives a zero adjustment.
- The [usual cost adjustment date](https://www.gov.uk/hmrc-internal-manuals/investment-funds/ifm13372) is six months after period end. For an earlier disposal that draws on the pool, the calculator adds the credit just before that draw. A partial draw consumes its share and leaves the rest in the pool. Closing holdings include all scheduled credits from the rows supplied, even if the last trade predates the distribution.
- Use this for ordinary UK reporting-fund holdings with a uniform qualifying rate and consecutive reporting periods. A match spanning two supplied period ends is rejected. The calculator cannot detect omitted periods, determine reporting status or calculate income tax. See the [assumptions for interim trades](TAX_DECISIONS.md#excess-reportable-income-on-reporting-offshore-funds).

## Extending

`cgtcalc` is broken into two parts:
  1. A library called `CGTCalcCore` which contains all of the calculation logic.
  2. A simple console app called `cgtcalc` which uses `CGTCalcCore`.

## Tests

See the [project commands](TEAM.md#engineering-rules) and [testing strategy](ARCHITECTURE.md#testing-strategy) for the library, public API and executable suites.

### Input/output tests

[ExamplesTests](Tests/CGTCalcCoreTests/ExamplesTests.swift) checks the rendered output against the examples. Follow the [reference data rules](docs/shared/common/testing.md#protect-reference-data) when updating expectations.

First the test looks for all the [input data files](Tests/CGTCalcCoreTests/TestData/Examples/Inputs). Then it iterates over each of them and calls the parser, engine and text formatter directly. It finds the corresponding file in the [output files](Tests/CGTCalcCoreTests/TestData/Examples/Outputs) and checks that the output is identical. Differences fail the test. Invalid examples run through the executable and verify its exit status, stdout and stderr.

For private comparisons, create `Tests/CGTCalcCoreTests/TestData/PrivateExamples/` locally. Git ignores this directory. Keep personal inputs and reports there and out of public examples.

Verification is read-only. Run `CGTCALC_RECORD=Examples/Simple.txt swift test --filter ExamplesTests.testAllExamples` to refresh one reviewed public example. For a PDF text snapshot use `CGTCALC_RECORD=PDFSnapshots/single_page.txt swift test --filter PDFReportWriterTests`. Private reports are never automatically replaced.

The private suite also computes both rounding modes. To save a numerical reference before a change, set `CGTCALC_EXPORT_NUMBERS` to a new file in a private, access-controlled directory when running `swift test --filter ExamplesTests.testAllPrivateExamples`. The export contains sensitive values and refuses to overwrite an existing file. On later runs set `CGTCALC_COMPARE_NUMBERS` to that file, or keep it as `PrivateExamples/NumericalBaseline.json` for automatic comparison. Reports identify differing fields by sorted example and source order. Check the inputs too if reordering rows or adding files.

There is also a CLI-level formatter test target at [Tests/cgtcalcTests/](Tests/cgtcalcTests/) which covers report-formatting behavior (including PDF formatting on macOS).

## Donate

If you like this and you'd like to buy me a coffee or a beer then I would say thank you and ask you to [send to my PayPal](https://paypal.me/mattjgalloway?locale.x=en_GB).
