# Independent review

## Before implementation

For a substantial design decision, ask a subagent to review the [architecture](#architecture) while alternatives are still open. Share the requirements, constraints and proposed approach. If there is an [implementation plan](development.md#implementation-and-release-plans), record the decision and its rationale there. A routine change that follows an established pattern can go straight to implementation.

## Before committing

By default, ask a subagent who did not implement the change to review the proposed diff for non-trivial code changes. Judge risk by behaviour, even for a one-line change to permissions or stored data. Include scripts and configuration that affect behaviour.

Start with one code reviewer. Add [specialist roles](#reviewer-roles) only for relevant risks. One reviewer can cover related questions. Run independent reviews in parallel when their scopes are distinct. For example, a schema migration may need a data integrity reviewer alongside the code reviewer. Revisit architecture if the implementation changed the design.

Skip delegation for trivial edits and documentation-only changes unless local rules require it. If delegation is unavailable or disallowed, review the change yourself and report the limitation. The lead can proceed without a subagent's sign-off, subject to the project's own review and verification gates.

## Reviewer roles

### Code

Compare the diff with the requirements. Trace a changed path and its callers. Look for incorrect results, regressions, missing error handling, gaps in tests and complexity that obscures behaviour. Explain the practical effect of any readability concern.

### Architecture

For a new boundary, shared abstraction or substantial refactor, use the [architecture questions](architecture-review.md#questions-worth-tracing). Identify who owns each decision, which consumers depend on it and whether a simpler design fits the existing system. State the trade-off that would change your recommendation.

### QA

For new features and behaviour changes, map acceptance criteria to [independent expectations](testing.md#choose-an-independent-expectation). Look for uncovered user flows, boundaries and recovery cases. For each gap, describe the steps, expected outcome and a test that would catch the regression.

### Data integrity

For changes to persistence, migrations, imports, sync or concurrent writes, follow the [data integrity checks](data-integrity.md). Trace what survives interruption, retry and reopening. Identify any point where data could be lost, duplicated or associated with the wrong record.

### Security

For changes to authentication, permissions, input handling or sensitive data, trace the trust boundary. Check where access is enforced, how invalid input is rejected and what reaches storage, logs or other users. Suggest a focused regression check using synthetic data.

## Brief the reviewer

Give the reviewer the original requirements, local rules, relevant role and exact scope. For a commit, identify the base and intended changes, including new files and any earlier changes being amended. Exclude unrelated work. Share available test evidence without suggesting a verdict. Follow the [model selection guidance](development.md#working-with-subagents).

> Review only the assigned scope. Leave files and Git state untouched. Do not delegate further or take external actions. Report findings to the lead in order of severity. For each finding, state the severity, cite a file and line or a plan section, describe the trigger and impact, and suggest a fix and regression check. Distinguish evidence from assumptions. If you find no actionable issues, say so and note any gaps in coverage.

## Resolve findings

Review the responses before deciding on the design or committing. The lead weighs each finding against the requirements and evidence, resolves disagreements and fixes confirmed issues in scope. Rerun affected checks and inspect the final staged diff. Request a focused follow-up if a fix introduces new risk. Report unresolved risks and keep responsibility for the [commit](commits.md) with the lead.
