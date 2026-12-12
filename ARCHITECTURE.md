# cgtcalc Architecture

## Overview

`cgtcalc` is a Swift command-line calculator for UK capital gains on shares/funds.

Design goals:
- explicit tax-rule implementation
- deterministic, explainable output
- focused units with direct tests
- thin CLI over a pure calculation library

Repository shape:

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

### Parser

`InputParser`:
- parses text rows into typed transactions/events
- performs structural validation (field shape and simple numeric constraints)
- enforces strict decimal token grammar (optional `£`, valid thousands separators, no scientific notation)
- assigns source-order metadata for deterministic tie-breaking

### Calculation

`CGTEngine` validates the structured input, checks the source-order range, and normalizes timestamps to UTC calendar days. Transaction IDs must be unique among transactions and event IDs among events. `CalculationSession` owns the mutable state for a single run.

- `CalculationTimeline` defines day grouping, supported combinations and the order of events.
- `AssetEventValidator` builds one `DistributionPlan`. Its `PhysicalHolding` replay determines eligible quantities and the cost of surviving Group II units before any share identification.
- `SameDayDisposalMerger` preserves total proceeds and expenses when combining taxable sales. Sales and spouse transfers out share identification for the day.
- `AcquisitionDay` prices a day's combined purchases. Both `BedAndBreakfastMatcher` and `Section104Processor` use the same cumulative cost allocation, so matched shares and the remainder entering the pool reconcile.
- `UnitRatio` performs the same forward and backward conversions for physical holdings, the pool and repurchases.
- `TaxReturnMath` separates raw amounts from reported figures. `TaxYearSummarizer` handles the exemption and carries losses across years.

### Reporting

`ReportDocument` projects the calculation result into tax years and disposals. `DisposalReportEntry` owns the shared calculations, price display precision and Section 104 descriptions. `TextReportFormatter` and the macOS `PDFReportFormatter` lay out that data. The reporting layer never reprices a disposal from the displayed rates.

### CLI

`cgtcalc` executable:
- reads file or stdin (`-`)
- runs parse + calculate + format
- supports formatter selection via `--format` (`text` on all platforms, `pdf` on macOS)
- writes to stdout or optional output file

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

The two balances can differ between a sale and a matched repurchase. Physical trades determine the amounts eligible for a distribution. The Section 104 holding determines pooled disposal prices. A sale matched to a later buy can leave the pool untouched while still reducing the physical balance.

For each asset, `CalculationSession.AssetLedger` stores the pool, buy-date units already used, equalisation already attributed to matches and the previous outbound date. The matcher reserves each future day's own outbounds before earlier disposals can use those purchases. It records the part of each return already used by matched units, including the corresponding cost floor. The pool receives any remaining adjustment once on the event date.

### Quantities and costs

A match has both sale-date and purchase-date units. Use sale units to check that the full outbound was identified and purchase units to update the purchase ledger. Partial pool sales retain the same pricing ratio until the basis changes. At closing, source entries are priced at the closing average. Earlier disposal matches retain the pool at the time of sale.

The precision and carry decisions, including worked examples and follow-ups, are in [TAX_DECISIONS.md](TAX_DECISIONS.md).

## Testing Strategy

Layered test suite:
- parser unit tests
- focused unit tests per calculator component
- engine smoke tests
- golden end-to-end example tests
- golden end-to-end invalid-input tests
- CLI formatter tests (`Tests/cgtcalcTests`) for formatter behavior

Principle:
- test behavior at the narrowest useful seam first
- keep fixture-based integration tests for high-value end-to-end guarantees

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
