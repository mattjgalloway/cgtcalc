# Swift development

Find the owning package or Xcode target, the minimum deployment version and the active Swift language mode. Use two-space indentation by default. Follow the repository's formatter configuration and invocation, including any required whole-project pass. Inspect the diff and keep unrelated formatting out of the commit.

## Verify the right target

- For SwiftPM, run the package's documented checks. Exercise the public API from a consumer without privileged test access. For a CLI, include a test of the built executable.
- Check which package product and revision each affected app or service resolves. A sibling checkout on the same branch can contain different code. Confirm the integration test actually uses the proposed change and disclose local overrides. Keep temporary dependency overrides out of the commit.
- For Xcode, use the documented project or workspace, shared scheme, configuration and destination. Check what the scheme builds and which tests it runs. Use focused tests while iterating and the required suites on the final change.
- For cross-platform code, check conditional imports and platform-specific output. Exercise parsing and formatting under different locales and time zones when they could affect persisted or exchanged values.

## Check asynchronous state

Identify which actor owns each mutation and which assumptions can change across an `await`. Start two loads, complete the second first and then deliver the old success or error. Check that only the current request updates content, progress and error state. Repeat after cancellation, navigation and retry. Use controlled completions in tests so a timing-dependent defect is reproducible.

Record the scheme or package, revision, destination, test selection and outcome. If a required SDK is unavailable, give the command needed on an equipped host.
