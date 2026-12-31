# Commits

Commit each coherent, verified change locally unless the user asks otherwise or project rules require a different workflow. Follow the project's branch, review and verification gates. Push only when explicitly requested.

Prefer small, logical commits throughout implementation. Split substantial features into independently reviewable and verifiable changes. Include regression tests alongside the behaviour they cover. Avoid accumulating an entire feature into one large commit.

Keep history linear. Never create merge commits. Use `git pull --ff-only` for pulls. Rebase branches onto the latest `main`. When integrating locally, fast-forward `main` to the rebased branch.

On GitHub, use **Rebase and merge** for pull requests. When configuring a repository, disable **Allow merge commits** and enable **Allow rebase merging**. If only a merge commit is available, stop and flag the conflict.

When revising unpushed work, amend the commit that owns the change. Corrections, review feedback, missing tests and documentation for the same change belong in that commit. Create a separate commit only for genuinely new work. Split mixed edits accordingly.

Confirm the target is unpushed and the project's history rules allow rewriting it. Use `git commit --amend` only when the intended commit is HEAD. For an earlier local commit, fold the rework into that commit while preserving later changes. If you cannot establish that a rewrite is safe, ask before proceeding. Leave published history intact and use a follow-up for corrections to pushed work.

Before staging, inspect the working tree and index. Stage just the intended paths or hunks. Review the staged diff, including new files, and run `git diff --cached --check`. Keep unrelated work out of the commit.

For non-trivial code changes, request an [independent subagent review](independent-review.md#before-committing) by default. Resolve findings and verify the final change before committing or amending.

Use Conventional Commits. Write a short imperative subject with an optional meaningful scope. Explain the reason in the body when it is unclear from the change. Separate paragraphs with blank lines. Use a message file or separate quoted paragraphs to preserve real newlines and literal backticks.

When amending, update the message and verification record to match the final change. Record what actually ran, including important overrides, outcomes and gaps. Include a `Testing:` paragraph in every commit body, including documentation changes.

```text
fix(export): preserve page orientation on rotated documents

The preview used the display bounds while the export read the page bounds.

Testing: Ran the export regression tests and compared a landscape fixture with the preview.
```

If a required check is blocked, explain what prevented it, what you could verify and the remaining risk. Ask the user for approval before committing and wait for their decision. Respect stricter project gates. Fix failing checks and rerun them.
