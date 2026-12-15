# Development and verification

Read the local instructions and inspect the working tree and index before editing. Identify the behaviour to preserve, what will change and how to observe it. Seek [architecture review before implementation](independent-review.md#before-implementation) for substantial design decisions. For changes to stored data, trace the [write and recovery paths](data-integrity.md) before choosing a design.

## Implementation and release plans

Keep written implementation and release plans in `docs/plans/` at the project root. Use descriptive lowercase, hyphen-separated Markdown filenames such as `offline-retry.md` or `desktop-release.md`. Follow established project conventions where they differ.

Link each active plan from the relevant README, roadmap or workflow guide using a relative link. As work progresses, update the plan with decisions and their rationale, completed work, verification results, remaining checks and open tasks. When the work finishes, record the outcome and update links that describe the plan as active.

## Working with subagents

Keep tightly coupled implementation work with one agent. Delegate independent tasks such as tracing separate consumers or checking a regression against the old behaviour. For non-trivial code changes, request an [independent review before committing](independent-review.md#before-committing) by default.

- Prefer a lower-cost model for a bounded search, mechanical edit or check with clear acceptance criteria. Use a more capable model when the task depends on ambiguous requirements, cross-component trade-offs or subtle failure modes.
- Give each agent the relevant constraints, permitted files, expected evidence and a clear stopping point. Assign disjoint edit scopes. Keep staging, commits and external actions with the lead unless explicitly delegated.
- Review returned changes together. Resolve incompatible assumptions and run the integrated checks before reporting completion. If delegation is unavailable, do the work directly.

## Choose checks by impact

For documentation and context changes alone, inspect the diff, resolve changed links and anchors from the reader's checkout, check command examples and run `git diff --check` and `git diff --cached --check`. Skip formatting, builds and application tests unless the project requires them or executable behaviour changed. Check the syntax and scope of published commands without performing release or deployment actions.

For code, scripts or configuration changes, use [focused regression checks](testing.md) during development and run the project's required suites on the final change. For a user flow, exercise the real entry point and relevant empty, error, accessibility and recovery states.

Update the document that owns a changed decision or command. Follow the [commit guide](commits.md) and report the outcomes, skipped checks and remaining risk. Keep credentials, personal data and production samples out of fixtures, logs and shared guidance.
