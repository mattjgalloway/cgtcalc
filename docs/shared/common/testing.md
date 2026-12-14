# Testing

Choose a check that would fail for the reason the user cares about. Reproduce a bug with the smallest realistic input and, when practical, run the regression test against the old behaviour before fixing it.

## Choose an independent expectation

- Derive an expected result from a worked example, a simpler calculation or an invariant. Reusing the production helper in the assertion can reproduce the same defect on both sides.
- Exercise exact boundaries and inputs just either side. Change the input order when chronology or tie-breaking matters. Use duplicate display names with distinct IDs to catch accidental matches.
- Give ordered items distinct marks. Reopen generated output and check content, placement and order. A document with the correct page count can still be blank. Compare structured properties or small rendered regions with justified tolerances when serialised bytes vary.
- Test the public entry point as a consumer would. For a CLI, run the executable and inspect exit status, stdout, stderr and output files. For an API, check the actual encoded fields, defaults and errors. Where two clients expose the same result, pass the same example through both.

## Protect reference data

Keep checked-in fixtures synthetic, small and deterministic. Use a unique temporary directory or isolated store for each test and clean up afterwards. Keep private comparisons outside the repository and identify discrepancies without printing sensitive values.

Verification must fail on a missing expected result. Make recording an explicit, narrowly scoped operation. Compare an unexpected snapshot change against an unchanged build in the same environment before updating it. Inspect the resulting diff and explain why the new result is correct.

## Report what ran

Record the command or manual flow, build, environment and outcome. Separate skipped suites from passes, and simulated dependencies from live integrations. If a failure appears unrelated, reproduce it in isolation or on the unchanged revision and report the evidence.
