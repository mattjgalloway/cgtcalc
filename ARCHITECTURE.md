# cgtcalc Architecture

## Overview

`cgtcalc` is a Swift command-line calculator for UK capital gains on shares/funds.

The CLI handles I/O. Calculation, input validation and report rendering live in the core library so callers can use them without launching a process.

```text
cgtcalc-swift/
├── Sources/
│   ├── CGTCalcCore/
│   └── cgtcalc/
└── Tests/
    ├── CGTCalcCorePublicAPITests/
    ├── CGTCalcCoreTests/
    └── cgtcalcTests/
```

## Core Components

### Input and validation

`InputParser` parses rows, checks field counts, rejects precision loss in decimal tokens and records source order. The CLI requests physical line numbers for diagnostics. `DateParser` checks the exact ASCII date shape before validating the calendar day with the shared, synchronized UTC formatter. Both the parser and structured input validation use `CalculationInputValidator` for asset identifier rules. The parser adds the physical line number to any identifier error.

`InputParser.parseWithWarnings` records the first physical line of each asset and uses the same case comparison as `CalculationInputValidator.assetCaseWarnings` for Swift inputs. The CLI prints advisory warnings to stderr before calculation. Case folding never affects asset keys or matching.

All six public `CGTEngine.calculate` entry points converge on the structured calculation. `CalculationInputValidator` checks finite dates, values, single-token asset identifiers and distinct row and source IDs within each input type. Supplying a merged sale or grouped distribution alongside a contributing row would count the same input twice and is rejected. The engine checks the supported dates and same-day combinations. It prepares copies with UTC days and resolved source orders, retaining exact totals and source IDs. `CalculationResult.transactions` and `assetEvents` preserve input order. Grouped distributions and merged sales expose their contributing IDs in `sourceIDs`.

### Calculation

- `CalculationTimeline` defines day grouping and ordering. Both the engine and checked result assembly verify grouped distribution quantities and values because adding individually valid rows can overflow. `AssetEventValidator` builds a `DistributionPlan` by replaying physical holdings before tax identification.
- `CalculationSession` prepares immutable per-asset schedules and outbound groups. Every call to `run()` creates fresh ledgers and outputs, so retrying after a failure cannot reuse a partial match. It visits outbound groups chronologically across assets and closes the ledgers in asset order.
- [AssetLedger](Sources/CGTCalcCore/Calculator/AssetLedger.swift) owns the replay cursor and balances for one asset. `identify` reserves purchases, advances to the draw and checks the matched quantity. `finish` replays the remaining actions and settles income. Both use the same ordered stream of purchase days and events.
- `SameDayDisposalMerger` combines taxable sales, preserving proceeds and expenses. [OutboundDay](Sources/CGTCalcCore/Calculator/OutboundDay.swift) shares one identification across that sale and any transfers out. It prices the destinations before building the taxable sale's breakdown. Transfers need only the basis for the recipient.
- `AcquisitionDay` prices combined purchases. `AssetSchedule` groups and prices each purchase date once. Matching records units and gross cost together in each debit. The matcher and pool use `MatchedCost` to combine net purchase prices with the final draw, retaining their original proportions. Replay deposits the original day cost less the gross debits, independently of source attribution. `UnitRatio` converts units for physical holdings, repurchases and pool replay. `UnitBalance` preserves unresolved restructure ratios on the physical and pooled ledgers. The distribution plan also records whole-unit exits after legacy multipliers, even without a distribution. A matched repurchase can keep a pool open across such an exit, so the ledger applies only the signed difference from the physical exit before depositing more units.
- The engine carries the original cost proportions for purchases and pool draws into each disposal. `TaxReturnMath` combines them separately for the annual cost, gains, losses, net loss and rate-period totals in aggregate mode. It keeps the Decimal sum when a fraction cannot be recovered exactly. `TaxYearSummarizer` validates the provider's annual exemption and calculates relief and closing losses. The provider supplies exemptions only. `BuiltInTaxRateProvider` covers disposal years `2013/2014` through `2026/2027` inclusive. The default rounding mode remains per disposal.

### Checked result assembly

Use `CalculationResult(validating:roundingMode:transactions:assetEvents:holdings:spouseTransfersOut:)` to combine independently supplied summaries. It validates input rows, optional holdings and outgoing transfers. `CalculationResultValidator` checks the disposal equations and annual amounts and derives the closing loss carry. The legacy manual initializer accepts unchecked totals.

- `DisposalSources` tracks sale sources and each purchase ID across all supplied years. Purchase terms must agree with the original transaction when present, or with the first match otherwise. A purchase contributes its quantity once. Spare units in other fills cannot cover a second claim on an exhausted purchase.
- The matcher and validator share the inclusive UTC dates in `IdentificationWindow`. Same-day quantities must reconcile on both unit bases. Zero-unit rows cannot carry costs or adjustments. Pool sources cannot postdate the sale day.
- Supplied matches must cover the sale in sale-date units and account for costs including sale expenses. If adding a recurring quantity back to a pool draw loses precision, the engine's recorded draw must equal both the pooled rows and the sale quantity less the purchase matches. Hand-built disposals and draws shared with transfers have no such evidence.

The capacity check covers explicit same-day and 30-day matches. It does not reconstruct pool history or infer matches for outgoing transfers. With no matches, the caller supplies the underlying basis.

### Reporting and CLI

`ReportDocument` projects the result into years and disposals. `DisposalReportEntry` keeps the effective prices for exact trades and the actual pool denominator on partial sales. Its `Working` supplies the same display values to the disposal heading, match rows and equation in both renderers. `ReportPrecision` starts at eight decimal places for quantities and five for money, retaining extra digits for small values and large products. The formatter checks the displayed equation against the recorded gain. It uses exact gross proceeds and allowable costs if the difference reaches half a penny, the whole-pound result changes or the figures disagree about breaking even. Aggregate mode always uses exact totals.

Both renderers share summary, holdings and source rows. Holdings show the closing pool cost rounded independently of the average unit rate. Source prices, expenses, distributions and transfer handoffs retain their full precision. Display values never feed back into the engine.

`TextReportFormatter` is available on all platforms. On macOS, `PDFReportFormatter` uses `PDFLayout` for drawing and `PDFTextPlan` for text measurement and page limits. Cards and listings use the same measured lines for sizing and drawing. Slightly wide listing rows may use a compact font. Long identifiers wrap, and oversized transactions and calculations can span pages. In PDF summary and holding tables, `PDFTablePlan` uses spare label space for wide numbers and reserves extra lines for any that still overflow. Asset labels wrap across up to three lines. Longer labels keep their first and last lines with an ellipsis between them.

The executable validates output options, reads a file or stdin (`-`), then parses, calculates and renders. It writes to stdout or a selected file. The executable owns process exit codes and diagnostics.

## How a run works

```mermaid
flowchart TD
  A["Parsed rows or Swift input"] --> B["Validate IDs, fields and UTC dates"]
  B --> C["Group distributions and replay physical holdings"]
  C --> D["Process outbound groups by asset and day"]
  D --> E["Same-day and 30-day identification"]
  E --> F["Replay unmatched acquisitions and events"]
  F --> G["Price remaining units from Section 104"]
  G --> H["Check quantity and allocate costs to each outbound"]
  H --> I["Taxable disposals and spouse handoffs"]
  H --> J["Closing holdings after final events"]
  I --> K["Tax-year totals and loss carry"]
  J --> L["CalculationResult"]
  K --> L
  L --> M["ReportDocument and renderers"]
```

### Physical entitlement and tax identification

The two balances can differ between a sale and a matched repurchase. Physical trades determine the units eligible for `DIVIDEND` and `CAPRETURN`. The Section 104 holding determines pooled disposal prices. A sale matched to a later buy can leave the pool untouched while still reducing the physical balance.

Each `AssetSchedule` indexes purchase days, same-day reservations, the next outbound and ordered pool actions. The matcher searches from the sale day through day 30. A later purchase first reserves its own day's outbounds. Each `AssetLedger` stores the live pool, units used per purchase day, equalisation attributed to matches and the next action to replay. `CapitalReturnAllocation` records each event's matched units, value and cost. Final settlement requires the physical entitlement and applies any remaining value once.

### Reporting fund income

A single `ERI` rate per asset and UTC day passes through the physical distribution plan without closing the Group II period. The ledger leaves that day's `ERI` on the action cursor until the outbound group is complete. The next replay, including final replay, sees the closing units. Units identified with purchases after period end already remain in that balance. The furthest identified purchase determines whether a match crosses more than one supplied boundary.

Each `AssetLedger` owns an [`ERILedger`](Sources/CGTCalcCore/Calculator/ERILedger.swift). It fixes the GBP amount from the period-end `UnitBalance` and schedules a credit six months later. Replay settles due credits before each action day and before pricing outbounds. A draw on the pool also settles outstanding credits immediately before pricing. Final replay settles the rest. `Section104Pool.creditIncome` can recover an exact cost when a recurring income amount cancels a previous fraction.

`CalculationResult.eriAdjustments` maps each source event ID to its eligible units, amount, distribution date and effective date. Manually assembled summaries do not replay events and leave this map empty. Both renderers preserve the supplied rate and use `ReportPrecision` for derived units and amounts. See the [timing assumptions](TAX_DECISIONS.md#excess-reportable-income-on-reporting-offshore-funds).

### Quantities and costs

A match has both sale-date and purchase-date units. `BedAndBreakfastMatcher` converts a `UnitBalance` in either direction, reversing the order of restructures when it works back to the sale. The unmatched sale balance goes directly to the pool draw. The purchase day records its own used balance for future matches and replay. Only the day total changes the pool. Source rows explain how the units and cost were shared. Partial pool sales retain the same pricing ratio until the basis changes. The live `Section104Pool` keeps each source’s ID, order, date and remaining units. A draw prices and debits the pool in one operation. Purchases arrive in schedule order, so attribution resumes at the first live source. Full closure resets the cursor and the pricing basis. At closing, source entries are priced at the closing average. Earlier disposal matches retain the pool at the time of sale.

### Precision across calculation stages

The [precision guarantees and limits](TAX_DECISIONS.md#precision-guarantees-and-limits) define the intended results. Keep three decisions separate.

1. **Price the transaction.** `CostAllocation` prices cumulative endpoints, retaining exact proportions where available. A final transfer receives the outstanding balance. When a tiny source disappears at the usual scale, the breakdown uses higher precision and settles the difference on the largest source. `Section104Pool.Draw` owns the quantity and cost debited from the pool. Source rows explain that debit. A full draw receives the remaining cost even when earlier divisions repeat.
2. **Retain unresolved fractions.** [AllocationRatio](Sources/CGTCalcCore/Calculator/AllocationRatio.swift) stores a reduced numerator and positive denominator using checked `Int128` operations. It cancels common factors before multiplying. `UnitBalance` retains converted units, while the pool and matcher carry cost proportions. A recovered decimal must convert back to the same fraction. If a checked operation fails, the existing decimal path remains available. The ledger, public values and transfer handoff stay decimal.
3. **Round at the selected boundary.** Both modes benefit from recovering exact unit counts and costs. Only aggregate mode combines independent disposal proportions for annual figures in `TaxReturnMath`. It can recover an exact net loss even when the separate gain and loss totals repeat. A manually supplied disposal without a proportion contributes its recorded amounts.

For purchase capacity, `PurchaseShare` retains the debit and the original day quantity. A mixed outbound passes on only the sale's proportion. This lets checked assembly add recurring shares on the same basis as the matcher. When two summaries have different purchase-day totals, the validator expresses both shares on the smaller basis. Hand-built matches use their supplied `buyDateQuantity` directly. A debit that cannot be combined safely fails with `ArithmeticRangeError` in the matcher or `inconsistentDisposal` in checked assembly.

The [allocation and tolerance rules](TAX_DECISIONS.md#precision-and-rounding-architecture) define the scale for each operation. Unit reconciliation, broker quantity validation and the capital return cost floor have separate purposes. None supplies a general threshold for discarding small gains or losses.

## Testing Strategy

Apply the [independent expectation checks](docs/shared/common/testing.md#choose-an-independent-expectation) at the layer where the calculation or rendering decision is made.

- `AssetLedgerTests` checks scheduled replay and entitlement. `CalculationSessionTests` covers ordering across assets, retries and the timing of closing income.
- Test pricing, entitlement, matching, pool accounting and annual reporting directly. `GeneratedMatchingTests` compares two sales against independent integer-pence arithmetic in both modes and input orders.
- Use `ExcessReportableIncomeTests` for period-end balances, later acquisitions, dated cost credits and their interaction with other fund events. The `ERIAcrossReportingPeriods` example checks the end-to-end report.
- Use `RestructuredMatchingTests` for conversions across the repurchase window, `AllocationRatioTests` for cancellation and checked limits, and `PoolPrecisionTests` for source order, basis changes and transfers. Use `DistributionAllocationTests`, `GroupIIEntitlementTests` and `AssetEventValidatorTests` for distribution reconciliation, cost floors and physical exits. Use `AggregateAllocationTests` and `TaxYearSummarizerTests` to check annual totals and carry against the selected policy.
- Exercise public contracts through `CGTCalcCorePublicAPITests`. `PublicAPIResultValidationTests` checks hand-built claims and `PublicAPICrossYearPurchaseTests` combines independent calculations with overlapping purchases. Run invalid examples and output-file checks against the real CLI via `cgtcalcTests`.
- Read fixtures from the source tree. SwiftPM excludes `TestData` from products. Keep financial values out of private comparison failures.
- Test text and PDF presentation separately from numerical comparisons. The [fixture workflow](README.md#inputoutput-tests) covers explicit public snapshot recording and opt-in numerical references for private runs.

## Current Assumptions and Boundaries

Assumptions:
- input dates represent effective dates for matching/event semantics
- supported scope is share/fund-style disposal matching under current implemented rules
- all monetary input values are already GBP

Intentional boundaries:
- no GUI/persistence/network layers
- no filing integration
- no full tax-payable model based on taxpayer income context
- no broad support for other asset regimes outside current scope
- no currency conversion / FX-rate lookup inside calculator paths

## Future Improvement Areas

- richer invalid-input fixture coverage and clearer error-stability guarantees
- deeper formatter test coverage for tax-return detail edge cases
- clearer special-year rate-change treatment in tax-return presentation
- continued parser/calculator boundary refinement for validation ownership
