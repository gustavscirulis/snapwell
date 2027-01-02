# Snapwell

Native inspiration library that describes and tags what you save: SwiftUI + SwiftData, macOS 15+ and iOS 17+.
The Mac app is the reference implementation; both apps share media and JSON sidecars.

## Route by task

- [Architecture and platform conventions](docs/architecture.md): storage, iCloud, state ownership, project generation and native interaction patterns.
- [Testing](docs/testing.md): validation commands, automation builds, fixtures and evidence.
- [Releases](docs/releases.md): changelog, build numbers, notes, upload, App Review and public-content updates. A request to release delegates notes, submission, relevant site/help-center updates and automatic publication after approval; follow the release runbook without asking the user to repeat these steps.
- [Public repository hygiene](docs/workflows/public-repository.md): privacy hooks, commit identity, private validation artifacts, durable release evidence and safe cleanup.
- [Agent workflow](docs/workflows/agent-loop.md): task handoffs, and the required second review for risky changes.
- [Positioning and wording](site/PRODUCT.md): read before writing anything that describes Snapwell, including store, Help Center and in-app text.
- [Change history](CHANGELOG.md): user-visible changes waiting to ship.

Load the relevant docs before editing that subsystem. Update the owning document in the
same task when its behavior changes. User instructions always take precedence.

## Essential invariants

- All sidecar mutations go through `MetadataSidecarService` (Mac) or `SidecarWriteService` (iOS).
- Analysis belongs to `ImportService` (Mac) or `AnalysisCoordinator` (iOS), never views.
- iOS UI state belongs in `AppState`. Persisted `isAnalyzing` is transient and reset on launch.
- Handle iCloud placeholders explicitly: request download and wait; unreadable storage is not an empty library.
- Use `modelContext.saveOrLog()`. Tests must never use the real library, database or credentials.
- Use `SupportedMedia` for Mac media extensions and UTTypes.
- Preserve mode locking in iOS full-screen gestures and respect Reduce Motion.
- After adding/removing Mac sources: `cd macos && xcodegen generate && scripts/post-xcodegen.sh`.
- iOS uses a hand-maintained project: register new files in its references, groups and build phases.
- App Store Connect is the source of truth for each platform's build numbers. Verify archive metadata before uploading.

## Completion

**Each kind of check runs in one place. Don't repeat a check that already ran on the same code.**

| Check | Where it runs | When |
| --- | --- | --- |
| Mac and iPhone logic tests, tooling tests, privacy scan | GitHub | Every PR push, only for the platforms it affects |
| Full Mac and iPhone suites including UI tests | GitHub, by adding the `full-tests` label (`full-iphone-tests` for iPhone only) | Once, on a release candidate or a change to a tested user flow |
| One focused test while fixing a failure | The Mac, if a session is already there | Only the failing test |
| Test app, real library, real iCloud, signing and upload | The Mac | When the task needs it |

- Push a draft PR to compile and test; a cloud session needs no Mac for that. Don't run logic or
  full suites on the Mac first, after, or "to be sure". Releases reuse GitHub's result.
- Copy, layout and other view-only work needs inspection or a preview, not new or extra tests.
- If GitHub is unavailable, say so and ask before running a full suite on the Mac.
- A build, a skipped test or an unavailable service is not a pass. Say what was not run.
- To give someone a Mac build to try, use [the test app](docs/testing.md#the-test-app).

Changes to how the apps sync, delete, restore, import, migrate or store media, sidecars or
Spaces need a [second Claude review](docs/workflows/agent-loop.md#second-review-for-risky-changes)
by a fresh subagent before the PR is marked ready. This is a standing request to start one.

Swift Testing is required for logic/integration tests; XCTest is allowed in native UI-test
targets only. Add regression tests for sync, import, sidecars, trash, spaces and model changes.
Don't create unit tests that merely mirror layout constants.

Every user-visible change adds an entry to `CHANGELOG.md` in the same PR; otherwise state
that it has no user-visible change. Report what passed, what failed, and what could not run.
Screenshots, logs and local handoffs belong under `.context/`; preserve useful evidence.
Before committing or pushing, run the public-content checks and use a GitHub no-reply
commit identity. Never publish credentials, personal paths/contact details or raw artifacts.
Complete releases with the independent Apple audit, durable private evidence backup and
scoped cleanup, then commit the release records and update the PR. Reuse verified PR native
evidence for version-only bumps. If signing is sandbox-blocked, use the single local Terminal
upload handoff; keep secrets on the Mac. Follow
[public repository hygiene](docs/workflows/public-repository.md); do not claim unattended
signing is configured until a credentialed release runner has passed a real verification.

Every release also reviews the actual user-visible changes since the preceding release on
that platform. Prepare and validate any relevant `site/` and Help Center updates before
submission, include tracked site changes in the release PR, and publish applicable Help
Center changes with `fin` during the App Store submission phase. Keep landing-page changes
minimal unless a release materially changes positioning or setup. Re-fetch changed articles
and verify the site after its normal merge/deployment. Platform-specific releases update only
applicable content; explicitly record when reliability-only or visual-polish work needs no
public-content change.
