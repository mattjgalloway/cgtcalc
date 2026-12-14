# Data integrity

Trace validation, transformation, durable writes and subsequent reads. Identify when the caller sees success and what survives a crash at that point. Use isolated copies of synthetic data for destructive checks.

| Scenario | Evidence to collect |
| --- | --- |
| Upgrade | Open frozen on-disk fixtures from every supported historical shape through the normal upgrade path. Compare identifiers, relationships, ordering, optional fields and attached files. Make a new edit, close and reopen. |
| Import or restore | Exercise empty, mixed, damaged and newer-than-supported input. Check that validation completes before replacement and that rejected input leaves the previous data readable. |
| Interrupted write | Fail between related writes, such as saving a record and its attachment. Reopen with a fresh reader. Verify atomic replacement or an explicit recovery path, including cleanup of partial output. |
| Lost response | Interrupt the connection after the write succeeds. Retry the same operation and check the durable state for exactly one effect. |
| Concurrent edits | Start two writers at the same revision. Save one, then replay the other. Confirm the conflict is visible and both edits remain recoverable. Repeat with an edit and a deletion. |
| Restore or relaunch | Resolve selection and navigation from current records. Check that missing records cannot redirect a subsequent edit to a different item. |

Before changing a schema, identify the supported versions, local approval rules and rollout order. Preserve historical models and fixtures. Check a clean install as well as upgrades, repeat application and any supported rollback on a disposable store. Record which results came from real storage and which relied on substitutes.
