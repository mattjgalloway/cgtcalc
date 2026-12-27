# Working on cgtcalc

Read [the team guide](TEAM.md) for engineering rules, [architecture](ARCHITECTURE.md) for the calculation and reporting pipeline and [tax decisions](TAX_DECISIONS.md) before changing rule semantics.

- Keep calculation rules in `CGTCalcCore` and the CLI focused on input and output. Use `Decimal` for amounts and quantities.
- Prioritise correct SA108 figures for each tax year on realistic inputs. Follow the [precision guarantees and limits](TAX_DECISIONS.md#precision-guarantees-and-limits). Avoid adding complexity solely to support extreme digit counts.
- Preserve original proportions across allocations, keep display rounding out of the ledger and test both modes at break-even and whole-pound boundaries. Include a genuine small fee or fractional balance as a control.
- Use the [project commands](TEAM.md#engineering-rules) and check the [test targets](ARCHITECTURE.md#testing-strategy) affected by your change.
- Follow the [fixture workflow](README.md#tests) for examples and snapshots. Keep private inputs and numerical references out of Git and diagnostic output.

<!-- agent-handbook:begin -->
## Shared engineering handbook

Read the relevant checked-in guide for your task. Local project rules take precedence.
- **Common** · [architecture review](docs/shared/common/architecture-review.md) · [commits](docs/shared/common/commits.md) · [data integrity](docs/shared/common/data-integrity.md) · [development](docs/shared/common/development.md) · [independent review](docs/shared/common/independent-review.md) · [testing](docs/shared/common/testing.md)
- **Swift** · [development](docs/shared/swift/development.md)

Keep [implementation and release plans](docs/shared/common/development.md#implementation-and-release-plans) in `docs/plans/` by default.

Seek [architecture review](docs/shared/common/independent-review.md#before-implementation) before implementing substantial design decisions.
By default, ask a subagent for an [independent review](docs/shared/common/independent-review.md#before-committing) before committing non-trivial code changes.

Read the commit guide and commit verified changes locally by default. Use Conventional Commits with a `Testing:` paragraph.
Keep history linear. Never create merge commits. Rebase branches onto the latest `main`. On GitHub, use **Rebase and merge** for pull requests.
Amend the original unpushed commit for rework where permitted. If a required check is blocked, ask and wait for approval.

Use subagents when useful and available. Prefer lower-cost models for well-defined tasks.
You may improve shared files here. Keep project details local. If you edit a listed file or this section, tell the user in your final response
that a handbook sync is needed. List each changed path and why it changed. Leave distribution to the maintainer.
<!-- agent-handbook:end -->
