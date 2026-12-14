# Architecture review

Start with a normal entry point and a plausible failure. Follow both through the implementation and tests. Identify the source of truth, where validation occurs, what becomes durable and which consumers see the result.

## Questions worth tracing

- Can a cancelled save, failed migration or late response lose a newer edit? Check what the user sees after retry and relaunch. Use the [data integrity checks](data-integrity.md) for changes to durable state.
- Are two clients deriving the same value independently? Compare the inputs, defaults and boundary cases. Identify who should own the rule and where a contract test would catch divergence.
- Can a rule be exercised without launching a window, connecting to a service or using a real device? Locate the smallest boundary that would make the failure reproducible.
- Does work on an interactive path scale with document size, records or network calls? Capture a representative input and measurement before recommending a redesign.

## Present findings

Order findings by user impact and likelihood. For each, cite the relevant file or symbol, show the trigger and consequence, explain the evidence, and propose the smallest fix and a regression check. Label untested hypotheses and state what would settle them.

For a review request, deliver findings before editing. If implementation is in scope, preserve established behaviour outside the agreed changes and verify affected consumers.
