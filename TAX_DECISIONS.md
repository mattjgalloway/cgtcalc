# Tax Decisions

This document records UK CGT interpretation and implementation decisions that materially affect calculator behavior.

The aim is to make it clear:

- what the calculator intentionally does
- whether that behavior is an explicit HMRC rule, a scope choice, or an implementation inference
- where the behavior is pinned down in tests or fixtures

This is not legal advice. It is a project decision log.

## Scope

### Post-6 April 2008 only

- Decision: input dates before `06/04/2008` are rejected.
- Why: the calculator is intended to model the post-6 April 2008 share-identification regime only.
- Status: explicit scope boundary.
- Code:
  - `Sources/CGTCalcCore/Calculator/CGTEngine.swift`
  - `Sources/CGTCalcCore/Models/CalculationError.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/CGTEngineRuleIntegrationTests.swift` `testPre2008InputDateThrowsUnsupportedScopeError`
  - `Tests/CGTCalcCoreTests/TestData/InvalidExamples/Inputs/UnsupportedPre2008Date.txt`

### Built-in disposal tax years run from 2013/2014 through 2026/2027

- Decision: the built-in HMRC provider covers disposals from 6 April 2013 through 5 April 2027 inclusive. Direct library callers may inject a `TaxRateProvider` for other years. Missing provider data remains an explicit error.
- Why: the lookup table contains an annual exempt amount for each of those years. The calculator does not extrapolate beyond the table.
- Status: explicit scope boundary.
- User-facing wording:
  - `README.md`
- Code:
  - `Sources/CGTCalcCore/Models/TaxYear.swift`
  - `Sources/CGTCalcCore/Calculator/TaxYearSummarizer.swift`

### UK-resident assumption for 30-day matching

- Decision: 30-day matching assumes the disposer is UK resident at the time of the later acquisition.
- Why: the current input model has no way to represent residence status or changes in residence.
- Status: explicit scope assumption, not a full residence-aware implementation.
- User-facing wording:
  - `README.md`

### No HMRC later-acquisitions fallback stage

- Decision: if same-day, following-30-day, and Section 104 rules still do not fully identify a disposal, the calculator stops and raises an unsupported-case error.
- Why: the project currently does not implement HMRC's additional later-acquisitions fallback stage.
- Status: explicit unsupported case.
- Code:
  - `Sources/CGTCalcCore/Calculator/AssetLedger.swift`
  - `Sources/CGTCalcCore/Calculator/IdentificationWindow.swift`
  - `Sources/CGTCalcCore/Models/CalculationError.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/CGTEngineRuleIntegrationTests.swift` `testUnsupportedLaterAcquisitionFallbackThrowsSpecificError`
  - `Tests/CGTCalcCoreTests/TestData/InvalidExamples/Inputs/UnsupportedLaterAcquisitionFallback.txt`

## Share Identification

### Core ordering for disposals

- Decision: share disposals are identified in this order:
  1. same-day acquisitions
  2. acquisitions in the following 30 days
  3. Section 104 holding
- Why: this follows the ordinary post-2008 UK share-identification rules within project scope.
- Status: intended core tax behavior.
- Code:
  - `Sources/CGTCalcCore/Calculator/AssetLedger.swift`
  - `Sources/CGTCalcCore/Calculator/BedAndBreakfastMatcher.swift`
  - `Sources/CGTCalcCore/Calculator/Section104Pool.swift`

### Same-date ordering architecture

- Decision: input row order must not change a tax result unless the input model explicitly defines the rows as sequential and documents that sequence as tax-significant.
- Why: input rows contain calendar dates rather than reliable legal intraday timestamps. Source order, dictionary order, and generated UUID order are not tax facts.
- Status: project-wide architecture for all same-date processing.

General rules:

1. Rows on different dates are processed chronologically.
2. Same-date rows are grouped, aggregated, or processed in a canonical tax order where the supported tax treatment determines one.
3. If date-only input cannot establish a legally necessary sequence and no safe canonical treatment exists, every permutation must fail with the same explicit unsupported-case error rather than produce different answers.
4. Stable semantic keys may be used for deterministic arithmetic residual placement, but residual assignment must not create a meaningful tax difference.
5. Public API inputs without `sourceOrder` must produce the same tax result as equivalent parsed input; random UUIDs must not decide tax outcomes.

Supported same-date behavior:

- same-class acquisitions are treated together for same-day identification and their aggregate cost is conserved
- same-asset taxable sells are one effective disposal
- mixed `SELL` and `SPOUSEOUT` rows share one identification pool and receive pro-rata allocations
- `SPOUSEIN` participates as a same-day acquisition
- a single `ERI` row for a share class captures the closing units after the day's trades and events. It can share a date with any otherwise supported combination
- same-asset/date/type `DIVIDEND` rows form one logical event
- same-asset/date/type `CAPRETURN` rows form one logical event
- when `DIVIDEND` and `CAPRETURN` are components on the same asset/date, the Group II share of the accumulation `DIVIDEND` uplift is reflected before the `CAPRETURN` cost-floor validation, regardless of input row order
- one `SPLIT`, `UNSPLIT`, or `RESTRUCT` may share a date with `SELL` and/or `SPOUSEOUT`; the restructure is effective before the outbounds and outbound quantities must use the post-restructure basis

Unsupported same-date behavior:

- `DIVIDEND` or `CAPRETURN` with any transaction or restructure for the same asset, because date-only input cannot determine event entitlement
- `SPLIT`, `UNSPLIT`, or `RESTRUCT` with `BUY` or `SPOUSEIN`, because date-only input cannot determine the acquisition's quantity basis
- more than one restructure for the same asset/date, because the input does not define a reliable sequence or intermediate basis

These combinations raise `unsupportedSameDateCombination` for every input permutation. Different assets remain independent.

Regression standard:

- For each supported same-date combination, permutation tests must assert identical raw disposals, rounded gains/losses, match allocations, spouse transfer cost, event allocation, and final holdings.
- For an unsupported ambiguous combination, permutation tests must assert the same explicit error.
- Adding a new row type or same-date interaction requires an ordering decision and permutation coverage.
- Code:
  - `Sources/CGTCalcCore/Calculator/CalculationTimeline.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/CalculationTimelineGroupingTests.swift`
  - `Tests/CGTCalcCoreTests/CalculationTimelineValidationTests.swift`
  - `Tests/CGTCalcCoreTests/CalculatorTests.swift` `testSameDateTransactionPermutationsProduceIdenticalEconomics`
  - `Tests/CGTCalcCoreTests/CalculatorTests.swift` `testSameDateDistributionOrderIsIndependentOfPublicAPIArrayOrderAndUUIDs`
  - `Tests/CGTCalcCoreTests/CalculatorTests.swift` `testSameDateRestructureAndOutboundUsePostRestructureBasisRegardlessOfInputOrder`
  - `Tests/CGTCalcCoreTests/TestData/Examples/Inputs/SameDateDividendAndCapitalReturn.txt`
  - `Tests/CGTCalcCoreTests/TestData/InvalidExamples/Inputs/UnsupportedSameDateEntitlement.txt`

### Same-day taxable sells are treated as one effective disposal

- Decision: same-asset same-day `SELL` rows are merged before matching and rounding.
- Why: same-day disposals of the same class are intended to be treated together.
- Status: intended tax behavior.
- Code:
  - `Sources/CGTCalcCore/Calculator/SameDayDisposalMerger.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/SameDayDisposalMergerTests.swift`
  - `Tests/CGTCalcCoreTests/CGTEngineRuleIntegrationTests.swift` `testSameDaySellsAreMergedBeforeRounding`

### Same-day mixed `SELL` and `SPOUSEOUT` share one identification pool

- Decision: same-day outbounds for the same asset are grouped for identification, even when they mix taxable sells and spouse/civil-partner no-gain/no-loss transfer-outs.
- Why: this avoids source-order dependence and treats same-day outbound identification consistently.
- Status: project interpretation based on same-day disposal treatment plus spouse transfers being disposals for identification purposes.
- Allocation rule:
  - shared matches are allocated back to individual same-day outbounds pro rata by quantity
  - use the original combined proportion when it gives an exact cumulative amount. Allocate the sale first, then transfers in increasing quantity order. The last transfer receives any division remainder. If several small transfers cannot reconcile at the sale’s precision, price the sale and the combined handoff first. Divide the actual handoff balance between the transfers using the retained proportion when available. Recalculate collapsed or over-allocated source rows at higher precision, placing any residual on the largest source. Sale and purchase quantities stay equal unless a restructure changed the basis (PublicAPIOutboundAllocationTests).
- Code:
  - `Sources/CGTCalcCore/Calculator/OutboundDay.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/CGTEngineRuleIntegrationTests.swift` `testSameDaySellAndSpouseOutUseCombinedIdentificationRegardlessOfSourceOrder`
  - `Tests/CGTCalcCoreTests/TestData/Examples/Inputs/SameDaySellAndSpouseOutSellFirst.txt`
  - `Tests/CGTCalcCoreTests/TestData/Examples/Inputs/SameDaySellAndSpouseOutSpouseFirst.txt`

## Spouse / Civil Partner Transfers

### `SPOUSEOUT` uses ordinary disposal identification ordering

- Decision: `SPOUSEOUT` is costed using the same identification ordering as any other share disposal: same day, then following 30 days, then Section 104.
- Why: a qualifying spouse/civil-partner no-gain/no-loss transfer is still a disposal for identification purposes.
- Status: intended tax behavior.
- Code:
  - `Sources/CGTCalcCore/Calculator/OutboundDay.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/CGTEngineRuleIntegrationTests.swift` `testSpouseOutUsesSameDayAcquisitionPriorityBeforeSection104Pool`
  - `Tests/CGTCalcCoreTests/CGTEngineRuleIntegrationTests.swift` `testSpouseOutUsesThirtyDayAcquisitionPriorityBeforeSection104Pool`

### `SPOUSEIN` uses a lossless manual carry-over basis

- Decision: the canonical spouse handoff is the exact `TOTALCOST` input row emitted by the transferor's `SPOUSEOUT` report. The displayed per-unit average is informational only; legacy per-unit `SPOUSEIN` input remains supported.
- Why: the calculator works one person at a time and does not join two taxpayers' histories automatically.
- Why: copying a display-rounded per-unit average can change the recipient's allowable cost, especially for large or fractional quantities.
- Status: explicit product choice.
- User-facing wording:
  - `README.md`
- Tests:
  - `Tests/CGTCalcCoreTests/ParserTests.swift` `testParseSpouseInWithExactTotalCost`
  - `Tests/CGTCalcCoreTests/CalculatorTests.swift` `testExactTotalCostSpouseHandoffPreservesRecipientBasis`
  - `Tests/CGTCalcCoreTests/TestData/Examples/Inputs/SpouseInExactTotalCost.txt`

### Future-buy reservation applies to spouse transfers too

- Decision: when a future buy day also has a same-day disposal, that day's buy quantity is reserved for that day's own same-day identification before any earlier `SPOUSEOUT` can use the remainder under the 30-day rule.
- Why: same-day priority on the future day should win before earlier 30-day matching consumes the buy.
- Status: intended tax behavior within the current matching model.
- Tests:
  - `Tests/CGTCalcCoreTests/CGTEngineRuleIntegrationTests.swift` `testSpouseOutRespectsFutureBuyReservedForLaterSameDaySell`

## Fund Event Semantics

### `DIVIDEND` means accumulation distribution

- Decision: `DIVIDEND` rows represent accumulation distributions that increase allowable cost.
- Why: this project uses `DIVIDEND` specifically for the CGT cost-basis effect of accumulation funds, not for ordinary cash dividends.
- Status: explicit semantic choice.
- User-facing wording:
  - `README.md`

**Accumulation vouchers.** Enter the retained taxable income as `DIVIDEND`, excluding equalisation. Omit `CAPRETURN` for equalisation retained in the fund. Each explicit `CAPRETURN` instructs the calculator to deduct capital. See the [worked example for both share classes](README.md#accounting-for-dividends).

### Excess reportable income on reporting offshore funds

**Scope.** For an ordinary UK-resident investor holding a reporting fund, `ERI` supplies the amount of excess chargeable as income in GBP per eligible unit for one share class. The date is the final day of the reporting period. Each asset and day accepts one non-negative rate. If the rate or eligible quantity is zero, the adjustment is zero. The caller determines reporting status, any required income adjustments and currency conversion. The calculator covers the CGT cost effect only.

**Entitlement.** Under [regulation 94(3A) and (4), HMRC IFM13326](https://www.gov.uk/hmrc-internal-manuals/investment-funds/ifm13326), include the part of a disposal identified under section 106A with an acquisition in the next reporting period. For the supported histories, the closing pool already contains these units. For example, 60 units held plus 40 matched across the boundary qualify for 100 units of ERI. An ordinary `DIVIDEND` on the same date would require 60. Neither an extra acquisition nor a second addition of the matched units is needed. `ERI` does not close a Group II period, change the equalisation cost floor or adjust a matched purchase.

**Timing.** [Regulation 99 and HMRC IFM13372](https://www.gov.uk/hmrc-internal-manuals/investment-funds/ifm13372) give the fund distribution date as the usual date of expenditure and bring a qualifying amount forward immediately before an earlier disposal of the interest. The calculator adds six calendar months to the period end, using the last available day for shorter months. The period-end amount stays fixed in GBP through subsequent changes in units.

**Project interpretation for pooled holdings.** Credit the entire amount once at the earlier of the distribution date and the first subsequent draw on that Section 104 holding. A sale fully identified with purchases leaves the pool intact. A partial draw receives its proportion of the adjusted pooled cost, including any intervening purchases in the denominator. For 100 eligible units at £1 ERI and 100 further purchases, selling 50 from the pool before distribution uses £25 of the £100 credit. The remaining £75 stays in the pool. The project applies the same cost allocation to outgoing spouse transfers. The cited guidance does not give a worked allocation for this combination of interim trades. Closing holdings settle every supplied credit even if the distribution date is later than the final input.

**Limits and checks.** Assume complete matching history and consecutive reporting periods. A 30-day match crossing multiple supplied period ends cannot be represented by this closing balance and fails validation. Missing period ends cannot be inferred. Supply zero-rate periods where relevant. Ratios from unit changes use the same [checked fractions and decimal fallback](#precision-guarantees-and-limits) as pool draws. See [the worked example](README.md#excess-reportable-income-eri-on-reporting-offshore-funds) and [the regression tests](Tests/CGTCalcCoreTests/ExcessReportableIncomeTests.swift).

### `CAPRETURN` means capital return / equalisation

- Decision: `CAPRETURN` rows reduce allowable cost.
- Supported scope: fund equalisation cost reductions only. A `CAPRETURN` cannot reduce the cost attributable to its eligible Group II units below zero; excess values are rejected because general capital distributions require part-disposal rules outside the current model.
- Group II attributable cost includes the acquisition cost and expenses of the eligible Group II units, adjusted by same-period distributions. It is tracked separately from the legal Section 104 pool average.
- Physical outbounds deplete Group II provenance even where ordinary share identification assigns their legal allowable cost elsewhere. `SPLIT`, `UNSPLIT`, and `RESTRUCT` rescale the eligible quantity without changing its cost, and a distribution starts a new Group II period for later acquisitions.
- A monetary tolerance of £0.0001 permits harmless decimal dust at the zero-cost boundary. The whole grouped return must fit within one tolerance of total eligible cost including eligible same-day dividend uplift. Each destination and the final pool must also satisfy its own cost floor (GroupIIEntitlementTests).
- Why: they model equalisation or other capital-return style adjustments relevant to pooled fund cost basis.
- Why: the whole Section 104 average can contain older Group I cost and therefore is not the cost floor for a return attributable specifically to Group II units.
- Status: explicit semantic choice.
- User-facing wording:
  - `README.md`
- Code:
  - `Sources/CGTCalcCore/Calculator/AssetLedger.swift`
  - `Sources/CGTCalcCore/Calculator/CapitalReturnAllocation.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/GroupIIEntitlementTests.swift` `testCapitalReturnUsesHighCostGroupIITrancheInsteadOfPoolAverage`
  - `Tests/CGTCalcCoreTests/TestData/Examples/Inputs/GroupIICapitalReturnUsesAttributableCost.txt`
  - `Tests/CGTCalcCoreTests/TestData/InvalidExamples/Inputs/GroupIICapitalReturnExceedsAttributableCost.txt`

### Asset events use effective / entitlement dates

- Decision: `DIVIDEND` and `CAPRETURN` should be entered on the effective or entitlement date for the holding, not just the later cash reporting date.
- Why: matching and pool adjustments depend on the holding state on the legally relevant date.
- Status: explicit input convention.
- User-facing wording:
  - `README.md`

### Same-day event rows are validated by aggregate amount

- Decision:
  - same-day `DIVIDEND` rows for one asset/date must sum to the holding quantity on that date
  - same-day `CAPRETURN` rows for one asset/date must sum to the Group II tranche still held at that date
  - rows are grouped separately by asset, UTC calendar date, and event type; both amount and value are summed before cost-basis apportionment
  - both validations allow a small broker/fund rounding tolerance of `max(0.0001, expected units * 0.00001)`
  - an amount accepted within that tolerance is normalized to the eligible quantity established by validation; event value is apportioned proportionately using eligible event-date quantities, independent of disposal processing order
  - proportional event values normally round to the nearest 10 decimal places. When the whole matched purchase slice is eligible and its net cost after equalisation is exactly representable, use that cost and derive the adjustment from the actual gross debit. This allows repeating fee and return shares to cancel without creating a loss. The last eligible destination still takes the remainder. See DistributionAllocationTests.
- Why: multiple lines on one date are treated as one logical distribution event of that type, while the tolerance accepts harmless broker/platform fractional-unit dust without accepting meaningful mismatches.
- Status: intended validation behavior.
- Code:
  - `Sources/CGTCalcCore/Calculator/AssetEventValidator.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/AssetEventValidatorTests.swift`

## Post-Buy Event Handling On Bed-And-Breakfast Matches

### Accumulation distributions increase the pool cost on their effective date

- Decision: credit `DIVIDEND` to Section 104 on the effective date. The same-day and 30-day rules identify the acquisition and its cost for a disposal. Income earned later on units still held increases the pool for subsequent disposals.
- The units actually held determine entitlement. If an event falls between a sale and its matched rebuy, the actual holding can be smaller than the Section 104 holding.
- Sources: [HMRC share identification guidance](https://www.gov.uk/hmrc-internal-manuals/capital-gains-manual/cg51560), [HMRC reporting fund guidance](https://www.gov.uk/government/publications/offshore-funds-self-assessment-helpsheet-hs265/hs265-offshore-funds), [issue #38](https://github.com/mattjgalloway/cgtcalc/issues/38)
- Tests: `testIssue38DividendOnRebuyDoesNotReduceEarlierTaxYearGain` and `testIssue38DividendBetweenSaleAndRebuyUsesUnitsActuallyHeld` in `CGTEngineRuleIntegrationTests.swift`.

### Equalisation can adjust matched rebuy cost through the next outbound date

- Decision: an attributable `CAPRETURN` reduces a matched rebuy's cost up to its acquisition cost. The matched portion uses its share of dividend uplift when validating the allowable cost floor. Any equalisation covered by that uplift reduces the dividend credit in the pool.
- The first distribution after acquisition ends eligibility for that purchase. Both components on that date belong to one period. A later period cannot adjust an earlier match.
- The next outbound date also limits matched adjustments. If there is an intervening disposal, validate the remaining physical units and apply their equalisation to the pool at the event date. The residual must fit both the remaining eligible cost and the actual pool.
- Use older physical holdings first. Combine new acquisitions by day for the cost check. Units used to cover a shortfall or sold on their purchase day cannot receive a later return. Allocate the unavailable units to the same-day match first and then to earlier sales in date order.
- Regression tests include `testInterveningSalePreservesPhysicalEqualisationCost`, `testOnlySurvivingSameDayReplacementsReceiveEqualisation` and `testMatchedEqualisationUsesCombinedRebuyCost`.
- Status: project interpretation to avoid double-counting.
- Code:
  - `Sources/CGTCalcCore/Calculator/BedAndBreakfastMatcher.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/CalculatorTests.swift` `testSameDateDividendUpliftPrecedesCapitalReturnForMatchedRebuyRegardlessOfInputOrder`
  - `Tests/CGTCalcCoreTests/BedAndBreakfastMatcherTests.swift` `testEventAdjustmentExcludesEventsAfterEndDate`

### Equalisation uses the event-date quantity basis

- Decision: if a `SPLIT`, `UNSPLIT`, or `RESTRUCT` occurs between the rebuy and a later `CAPRETURN`, the matched rebuy quantity is first converted onto the event-date basis. The matched cost-floor validation uses the same basis for any dividend uplift.
- Why: the event amount is expressed on the event-date quantity basis, so apportionment must use the same basis.
- Status: intended tax behavior.
- Code:
  - `Sources/CGTCalcCore/Calculator/BedAndBreakfastMatcher.swift`
- Tests:
  - `Tests/CGTCalcCoreTests/BedAndBreakfastMatcherTests.swift` `testEventAdjustmentScalesMatchedQuantityAcrossSplitBeforeCapitalReturn`
  - `Tests/CGTCalcCoreTests/BedAndBreakfastMatcherTests.swift` `testEventAdjustmentScalesMatchedQuantityAcrossUnsplitBeforeCapitalReturn`

## Rounding And Reporting

### Precision guarantees and limits

**Priority for future work.** Check each tax year's SA108 figures under the selected rounding mode using realistic trade histories. Compare each box separately, since errors can cancel in the net gain. Follow any affected pool balance, transfer basis or carried loss into later years.

Before extending the arithmetic, demonstrate a realistic case where an error changes a reported figure, corrupts a balance or prevents a valid calculation. Use extreme inputs such as 39-digit quantities to check that the calculator fails safely. They do not set a minimum precision requirement. Keep full practical `Decimal` precision in calculations and shorten displayed workings where helpful.

The following accounting invariants apply to both reporting modes unless a row names one mode. The numeric limits below qualify what the engine can guarantee.

| Where | Expected result | Regression example |
| --- | --- | --- |
| Pool and transfers | Price a draw once. Changing the order of equivalent source rows may change attribution only. Fully disposing of a pool consumes its entire remaining basis. | [PoolPrecisionTests](Tests/CGTCalcCoreTests/PoolPrecisionTests.swift) checks a sale, transfer and recipient sale after a 17:1 consolidation. |
| Unit changes | A pure restructure preserves cost. Recover an exact balance after inverse conversions where the ratios fit. | Ten units at £10,000 each become 10/3 units after a 3:1 consolidation. Two new units cost £60,000. |
| Matched purchases and distributions | Allocate acquisition costs and each grouped return once. Keep genuine residual units eligible. A fully eligible matched slice with an exactly recoverable net cost should retain it. | [DistributionAllocationTests](Tests/CGTCalcCoreTests/DistributionAllocationTests.swift) checks £31 of gross cost less £1 of equalisation across three units. Each costs £10. |
| Break-even and genuine expenses | Recover a mathematical zero when the retained proportions cancel. Never round a raw gain to zero solely because it is small. | [AggregateAllocationTests](Tests/CGTCalcCoreTests/AggregateAllocationTests.swift) distinguishes an exact offset from a £10⁻²⁴ fee. |
| Annual figures | Per-disposal mode rounds each effective disposal first. Aggregate mode reconciles each annual total independently, including the net amount used for loss carry. | Three independent costs of £302/3 total £302 in aggregate mode. The individual decimal workings can differ from that sum in their last digits. |
| Reports and transfers | Shorter displayed workings cannot change a calculation. The recipient receives the full recorded decimal cost through `TOTALCOST`. | [TextReportFormatterTests](Tests/CGTCalcCoreTests/TextReportFormatterTests.swift) checks rounded equations and the amounts behind them. |

**Numeric limits.** Input parsing rejects decimal tokens that would lose precision. The ledger and public amounts use Foundation `Decimal`. The engine can retain an additional checked fraction for selected proportions. Recovery depends on the original proportion still being available, the reduced values and intermediate operations fitting the checked range, and the result converting losslessly to `Decimal`. If any of these conditions fails, the calculation uses its decimal allocation or sum. A repeating share can therefore remain approximate. An arithmetic result outside the supported decimal range can still fail calculation.

In reports and APIs, “exact” refers to the retained value before whole-pound reporting. The engine offers no universal error bound across arbitrarily many operations. A final digit can affect a whole-pound result at a boundary. A transferred decimal cannot restore an unresolved fraction from another calculation. [AllocationRatioTests](Tests/CGTCalcCoreTests/AllocationRatioTests.swift) covers checked limits and a recurring share that becomes exactly representable after a deposit.

### Precision and rounding architecture

- Decision: economic values are preserved through calculation and taxpayer-to-taxpayer handoff; rounding is applied only at a named boundary for a named purpose.
- Status: project-wide architecture. New calculation code and reviews should use these rules rather than introducing local rounding conventions.

The stages are deliberately separate:

1. **Input precision**
   - Valid input prices, quantities, expenses, distribution values, and transferred costs are parsed as `Decimal` and retained as entered.
   - Input values are not rounded merely to match report display precision.
2. **Core calculation precision**
   - Acquisition cost, proceeds, expenses, Section 104 cost, share matching, and raw gains retain full practical `Decimal` precision.
   - Intermediate values are not rounded unless division has created non-economic representation residue covered by an explicit normalization policy.
3. **Apportionment precision**
   - Fund event values use the ten-place allocation policy with the exact net cost exception above. Determine exhaustion in distribution-date units, retaining the ratios of converted matches so recurring thirds can exhaust the event. The last destination receives any remaining event value. A real unmatched fraction keeps its share in the pool (DistributionAllocationTests).
   - `CostAllocation` uses cumulative amounts for acquisition days, pool sources and mixed outbounds. The default cumulative endpoint in `through` uses 24 decimal places, retaining a finer scale when present in the input total. This leaves room in `Decimal` for sums across many rows. Exact proportions and small residuals can need more places. For equalisation, preserve the net cost and reduction totals independently if deriving one from the other introduces a discrepancy. The last digits of a source breakdown may therefore differ from its gross weight.
   - A sale can match recurring shares from several purchase days. If their original proportions give an exact combined cost, a partial purchase or pool draw can settle the difference against its remaining basis. Preserve any equalisation already allocated. The last match or deposit receives the actual remaining cost of that day (PublicAPIOutboundAllocationTests).
   - A Section 104 draw has one quantity and cost before attribution to sources. These totals determine the pool debit and the amount shared by sales and transfers. Source order can change the breakdown only. Repeating source quantities reconcile under the existing arithmetic tolerance and never define the remaining balance. This accounting invariant is covered by `PoolPrecisionTests.testConsolidatedPoolDrawIsIndependentOfSourceOrder`.
   - Partial pool sales keep the original pricing ratio until a purchase or cost adjustment changes it. Restructures rescale the units. An exactly representable balance settles prior division residue. Full consumption always receives the remaining pool cost.
   - A partial pool draw can leave an unresolved fraction of the original cost. Retain its reduced ratio through deposits and cost adjustments. Use it when a subsequent partial draw is exactly representable, including transfers. If a checked ratio exceeds its range, keep the cumulative Decimal calculation. This avoids rounding the same fraction twice (PoolPrecisionTests).
   - Same-day merged sells retain exact aggregate proceeds separately from the weighted per-unit price used for display.
4. **Tax reporting precision**
   - The selected reporting policy rounds at the disposal or tax-year boundary described below.
   - For aggregate reporting, combine original proportions for annual cost, gains, losses, net loss and rate-period gains independently. Use a recovered Decimal only when the ratio converts exactly. This prevents independent thirds from creating a pound of carry or suppressing a pound of gain (AggregateAllocationTests).
   - Tax reporting rounding must not be reused as an intermediate calculation or allocation rule.
5. **Display precision**
   - Text and PDF rounding exists only to render values for a person.
   - Display-rounded values must not feed later calculations or be presented as authoritative handoff data.
6. **Lossless handoffs**
   - When output from one taxpayer's calculation is input to another taxpayer's calculation, the canonical transferred value must preserve the exact calculation basis.
   - In particular, a spouse/civil-partner transfer must hand over exact total transferred cost; a rounded explanatory per-unit average is not authoritative.
7. **Tolerance policy**
   - Approximate comparisons use named quantity or monetary tolerances with documented units and purpose.
   - Tolerance accepts harmless source or arithmetic dust; it must not silently move a meaningful value across a tax boundary.
   - `max(0, ...)` is not a substitute for validation when a negative value would indicate an unsupported or inconsistent tax state.
   - Asset-event quantity validation uses `max(0.0001, expected units * 0.00001)`; the CAPRETURN zero-cost boundary uses a £0.0001 monetary tolerance.
   - Matching requires two positive quantities. The arithmetic tolerance is `10⁻²⁸ × min(1, requested, available)`. The separate allowance for whole-unit exits after a fractional legacy multiplier is limited to `min(10⁻¹², requested × 10⁻¹⁵)` units and resets on closure. Use `RESTRUCT` for a known exact ratio.
   - The physical and pooled balances apply the same closure test independently. A physical exit clears prior entitlement before same-day purchases. When matching keeps an old pool open across that exit, apply only the signed unit discrepancy to the old pool. This preserves the units associated with earlier matches. A new purchase retains genuine fractions. A positive dividend requires a pool to receive the credit (AssetEventValidatorTests).

Implementation guidance:

- Prefer purpose-specific helpers whose names expose the policy, for example `normalizedAllocation`, `roundedDisposalFigure`, `quantitiesMatch`, and `amountsMatch`.
- Keep report formatting helpers separate from calculation helpers.
- Avoid adding direct calls to generic fixed-scale rounding in calculator code unless the applicable policy is clear at the call site.
- Tests should cover exact boundaries, values immediately above and below boundaries, conservation, and order independence.

The retrospective precision audit confirmed the reporting boundary and corrected four conservation paths: shared bed-and-breakfast acquisition cost including expenses, exact proceeds from merged same-day sells, exact cost depletion when a Section 104 pool is fully consumed, and exact reconciliation when shared matches are allocated across mixed same-day outbounds. Text and PDF reports use the same calculation model, and spouse handoff uses exact total cost rather than display-rounded values.

Tests:

- `Tests/CGTCalcCoreTests/CalculatorTests.swift` `testSharedRebuyCostIncludingExpensesIsConservedAcrossDisposals`
- `Tests/CGTCalcCoreTests/SameDayDisposalMergerTests.swift` `testMergedWeightedPriceReconstructsExactOriginalProceeds`
- `Tests/CGTCalcCoreTests/Section104PoolTests.swift` `testSellingEntireRepeatingAveragePoolConsumesExactCost`
- `Tests/CGTCalcCoreTests/CalculatorTests.swift` `testSameDateTransactionPermutationsProduceIdenticalEconomics`

### Per-disposal rounding remains the default

Disposal proceeds, allowable costs and signed gains are rounded down individually and then summed. Losses are reported as positive magnitudes after signed rounding. For example, a signed loss of −£5.79 rounds down to −£6 and contributes £6 to total losses. The summary and return section use the same annual proceeds and allowable costs. The March 2026 reporting handover describes this default.

**Loss carry follows the selected rounding mode.** Per-disposal mode uses the sum of the rounded disposal results to calculate new losses. This keeps the carry consistent with the individual figures in the report. Aggregate mode uses the exact annual net loss and rounds a positive balance up once.

For example, a £100.40 gain and a £100.40 loss cancel exactly. Both modes report £100 of gains and £101 of losses. Per-disposal mode adds £1 to the carry. Aggregate mode adds £0. This difference is intentional and covered by `TaxYearSummarizerTests.testRoundingOfExactlyOffsettingFractionalAmounts`.

### Aggregate rounding is opt-in

Sum exact gross proceeds, allowable costs, positive gains and loss magnitudes separately for the year. Round total proceeds and gains down and total allowable costs and loss magnitudes up. Allowable costs include eligible disposal fees once. Reports use the same annual values and show the unrounded workings. The current input identifies assets by name, so the report displays totals for all supplied disposals. Use the figures for the relevant category and tax year when filling in a specific section of SA108. The two net figures can differ by £1 from rounding when the exact totals for a category reconcile. [SA100 paper instructions](https://assets.publishing.service.gov.uk/media/69c14d07cfa346b9d4704a8d/SA100-2026.pdf#page=3) · [SA108 forms and notes](https://www.gov.uk/government/publications/self-assessment-capital-gains-summary-sa108) · [TCGA 1992 section 38](https://www.legislation.gov.uk/ukpga/1992/12/section/38)

The filing calculation offsets current-year losses first, then the annual exemption, then brought-forward losses up to the remaining gain. A fractional exemption from a custom rate provider is rounded up for this whole-pound calculation. New losses available to carry are the positive excess of exact current-year loss magnitudes over exact gains, rounded up once. An exact offset adds zero, even if the rounded gain and loss boxes differ. The closing whole-pound balance becomes the next year's opening balance within the calculation. Upward rounding of a positive fractional unused loss for box 47 is a project policy. The report derives its balance from the supplied history, so reconcile it with any prior balance already reported or agreed with HMRC. [TCGA 1992 section 1K](https://www.legislation.gov.uk/ukpga/1992/12/section/1K) · [HMRC loss guidance](https://www.gov.uk/hmrc-internal-manuals/capital-gains-manual/cg15800) · [HMRC technical specifications](https://www.gov.uk/government/publications/self-assessment-technical-specifications-2026-for-individual-returns)

In aggregate mode, the 2024/25 rate split shows unrounded positive gains through 29 October and from 30 October. These are workings for the separate rate adjustment. Calculating that adjustment also requires allocation of losses, the exemption and any available basic-rate band. [HMRC 2024/25 adjustment guidance](https://www.gov.uk/guidance/work-out-your-capital-gains-tax-adjustment-for-the-2024-to-2025-tax-year)

The annual calculation lives in `TaxReturnMath` and `TaxYearSummarizer`. The calculator and CLI test suites cover both policies.

## Restructures

### `SPLIT`, `UNSPLIT`, and `RESTRUCT` are pure quantity-basis changes

- Decision: these events rescale quantities while preserving pooled allowable cost.
- Arithmetic invariant: retain unresolved unit ratios through pool and physical balance changes. Price a partial draw against the unrounded denominator and recover exact units after reciprocal conversions where representable. This includes a restructure between a sale and a matched repurchase. A sale of one old unit before a 3:1 consolidation uses one third of a new unit for both the purchase cost and any equalisation. The unmatched purchase and any remaining pool draw retain their own fractions. This preserves the basis and the existing oversell limits (PoolPrecisionTests and RestructuredMatchingTests).
- Why: the current model treats them as ratio-based quantity restructures without cash proceeds or multiple replacement assets.
- Status: intended supported corporate-action scope.
- Code:
  - `Sources/CGTCalcCore/Calculator/Section104Pool.swift`
  - `Sources/CGTCalcCore/Calculator/BedAndBreakfastMatcher.swift`
- User-facing wording:
  - `README.md`

### More complex reorganisations are out of scope

- Decision: the calculator does not attempt to model broader reorganisation cases such as cash boot, multiple new securities, or connected-party deemed-market-value substitutions unless explicitly represented by supported rows.
- Why: current input rows and pool logic do not encode those scenarios.
- Status: scope boundary by omission.

## How To Use This File

When behavior is disputed, update this file with:

1. the decision
2. the reason for it
3. whether it is an explicit HMRC rule, an inference, or a scope/product choice
4. the tests or fixtures that pin it down

If the implementation changes in a way that alters tax outcomes, this file should be updated in the same change.
