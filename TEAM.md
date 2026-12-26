# cgtcalc Team

## Project Snapshot

`cgtcalc` is a rule-focused UK capital gains calculator implemented as:
- a core library target (`CGTCalcCore`) containing tax logic
- a thin CLI target (`cgtcalc`) handling input/output orchestration

The codebase emphasizes explicit rule implementation, predictable behavior, and testability over abstraction-heavy design.

## Working Model

Use the [development workflow](docs/shared/common/development.md) to divide independent work and the [commit guide](docs/shared/common/commits.md) for handoff.

- **Architect** — trace the parser, calculator and formatter boundaries using the [review guide](docs/shared/common/architecture-review.md). Keep the [architecture notes](ARCHITECTURE.md) aligned with the implementation.
- **Coder** — implement each rule in a focused unit, preserve deterministic results and clear failure modes, and update the examples that demonstrate the rule.
- **Tester / tax reviewer** — verify arithmetic and chronology against the [recorded decisions](TAX_DECISIONS.md). Turn edge cases into [regression fixtures](README.md#inputoutput-tests).

## Engineering Rules

- Use `Decimal` for monetary and quantity calculations.
- Keep CLI I/O thin and business logic in `CGTCalcCore`. Document production functions with short `///` comments.
- Follow the [Swift workflow](docs/shared/swift/development.md) and run `swiftformat .` and `swift test` from the repository root as part of normal development. See the [CI matrix](.github/workflows/swift.yml) for macOS and Linux locale and time-zone coverage.

### Reviewing calculation precision

Use the [precision guarantees and limits](TAX_DECISIONS.md#precision-guarantees-and-limits) when changing matching, allocation or reporting. Identify the original total and trace where each division remainder goes. Keep the ledger balance separate from the rows that explain it.

Derive expected results from the original inputs, using integer arithmetic or fractions where helpful. Check the raw disposal, remaining units and basis, annual figures and carry in both modes. Include the exact boundary and genuine values on either side. For a transfer, feed the emitted `TOTALCOST` into the recipient calculation. For a change to checked arithmetic, exercise its range limit and fallback. See the [test coverage by calculation stage](ARCHITECTURE.md#testing-strategy).

## Supported Behavior (Current)

- same-day matching and same-day disposal merging
- 30-day-after matching
- Section 104 pooled matching
- `SPLIT` / `UNSPLIT` / `RESTRUCT` support across matching paths
- `CAPRETURN` and `DIVIDEND` with physical entitlement and strict voucher checks
- [`ERI` per unit](README.md#excess-reportable-income-eri-on-reporting-offshore-funds) with period-end identification and a dated pool cost adjustment
- grouped same-day distribution amount validation
- strict numeric token parsing (optional `£`, valid thousands separators, no scientific notation)
- oversell rejection with explicit errors
- stable report output via `TextReportFormatter` (all platforms) and `PDFReportFormatter` (macOS)
- golden fixture verification and formatter-focused tests

Platform note:
- Minimum macOS deployment target is macOS 15.

## Intentional Non-Coverage

The team currently treats these as out of scope:
- UI products and workflow layers
- filing integrations and tax-submission automation
- persistence, syncing, and external service integrations
- full tax-payable modeling that depends on taxpayer income-band context
- broader non-share/non-fund asset class regimes
- currency conversion / FX-rate lookup behavior
- mixed-currency accounting (inputs must be in GBP)

## Current Improvement Focus

- strengthen invalid-input fixture coverage
- expand formatter-focused output tests
- improve special-year tax-return presentation clarity
- keep documentation and tests tightly synchronized with behavior
