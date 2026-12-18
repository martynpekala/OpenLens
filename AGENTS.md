# OpenLens Project Rules

## Project Context
- OpenLens is a native iOS companion app for OpenCode.
- Main code lives in `OpenLens/`, `OpenLensActivityWidget/`, and `OpenLensTests/`.
- Prefer existing local patterns over introducing new architectural layers.

## Architecture Defaults
- Do not introduce `ViewModel`, `VM`, or `Presenter` types.
- Inject shared services through `@Environment`.
- Keep view-local state in `@State`, preferably with enums for loading, error, and loaded flows.
- Put business logic in `@Observable` services.
- Use Swift Testing for new tests.

## Navigation Behavior
- Keep Chat tab bar hiding on `ConnectedRootView.tabNavigationView(for:)`'s `NavigationStack`. Do not move the `.toolbar(..., for: .tabBar)` modifier into `SessionChatDestinationView` or `ChatView`; that regresses tab bar hiding when entering a chat session.

## Skill Usage
- Project-local skills live in `.opencode/skills/` and are available to OpenCode in this repo.
- Use `swiftui-ui-patterns` for new UI, screen composition, navigation, sheets, tabs, lists, forms, and state ownership decisions.
- Use `swiftui-view-refactor` when cleaning up large SwiftUI files, extracting subviews, removing inline side effects, or simplifying data flow.
- Use `swiftui-liquid-glass` when implementing or reviewing iOS 26+ Liquid Glass APIs.
- Use `swiftui-performance-audit` when diagnosing janky scrolling, excessive updates, hangs, layout thrash, or other SwiftUI runtime performance issues.
- Use `appstore-screenshot-plan` when planning which screens to capture, writing marketing headlines, or configuring visual parameters for App Store screenshot compositions.
- Use `appstore-screenshot-capture` when building and running the app in screenshot mode, navigating through screens, taking raw simulator screenshots.
- Use `ios-appstore-audit` when preparing the app for App Store submission, checking for rejection risks, verifying privacy manifests, concurrency issues, IPv6 compliance, StoreKit integration, or detecting private API usage.
- Load a skill only when it is relevant to the task; do not preload skills just because they are available.
- Load multiple skills only when the task genuinely spans multiple areas.

## Verification
- When app, widget, or test code changes, run from the repo root: `xcodegen generate && xcodebuild test -project OpenLens.xcodeproj -scheme OpenLens -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO`. CI runs the same steps (`.github/workflows/ci.yml`).
- For focused iteration add `-only-testing:OpenLensTests/<Suite>` to the `xcodebuild test` command. Finish with a full-suite run. See `CONTRIBUTING.md`'s Verification section.
- Keep Xcode's test action idle on the same simulator while a command-line run is in progress.
- Tests are hosted in the iOS app, so they cannot run without a simulator unless the app is signed for "My Mac (Designed for iPad)".
- Use the `iPhone 18 Pro` simulator for OpenLens verification unless the user explicitly asks for another destination.

## Token Efficiency
- Search first, then read only the line ranges you need; do not re-read files that have not changed.
- Run the narrowest test first (`-only-testing:`); run the full suite once at the end.
- Never stream raw `xcodebuild` output into the conversation; redirect it to a log file, and on failure read the log filtered (`grep -E "error:|failed"`).
- Wait inside one command (`gh pr checks --watch`, an `until` loop) instead of repeated sleep-and-check turns.
- Delegate broad, self-contained searches to a subagent on a small, fast model; keep the main model for decisions and edits.
- Before adding code, check whether the codebase, the Swift standard library, or an Apple framework already solves it. Prefer the smallest working change.
- Use the simulator accessibility tree/text first; take screenshots only to verify something visual.
- Lead with the result; skip restating the plan or narrating each tool call.
- After two failed attempts at the same fix, stop and report what was learned instead of looping.
- Start a new session for unrelated tasks, carrying over only a short handoff note.

## Collaboration Notes
- Keep changes focused on the user-facing reason for the task.
- Include screenshots for visible UI changes.
- Do not commit secrets, signing material, or local editor/workspace files.
- After marking an OpenCode V2 completion ticket done, add an entry to `.scratch/opencode-v2-completion/ENABLED.md` describing what the ticket now lets the user do, with its commits.
