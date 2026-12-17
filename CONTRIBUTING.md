# Contributing

Thanks for taking the time to improve OpenLens.

## Local Setup

- Use Xcode 26 or newer.
- Install XcodeGen (`brew install xcodegen`).
- Install OpenCode locally if you want to exercise real server flows.
- Run `xcodegen generate` from the repository root.
- Open the generated `OpenLens.xcodeproj` in Xcode.
- If you want to run on your own device, copy `Config/Signing.local.xcconfig.example` to `Config/Signing.local.xcconfig` and replace the signing team, bundle identifiers, and App Group values with your own.

## Project Layout

- `OpenLens/` - main iOS app
- `OpenLensActivityWidget/` - Live Activity widget extension
- `OpenLensWatchApp/` - Apple Watch app container
- `OpenLensWatchExtension/` - Apple Watch companion UI and logic
- `OpenLensTests/` - app tests

## Architecture Notes

- Do not introduce `ViewModel`, `VM`, or `Presenter` types.
- Inject shared services through `@Environment`.
- Keep view-local state in `@State`, preferably with enums for loading/error/loaded flows.
- Put business logic in `@Observable` services.
- Use Swift Testing for new tests.

The repository also includes additional architecture notes in `AGENTS.md` and `.opencode/skills/`.

## Verification

Run the main app tests from the repository root using XcodeGen and the selected Xcode command-line tools:

```bash
xcodegen generate
xcodebuild test -project OpenLens.xcodeproj -scheme OpenLens \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' CODE_SIGNING_ALLOWED=NO
```

To use another installed simulator, change the destination (list them with `xcrun simctl list devices`), for example `-destination 'platform=iOS Simulator,id=<UDID>'`.

For focused iteration, add `-only-testing:OpenLensTests/V2SessionInboxTests` to the `xcodebuild test` command.

Finish verification with a full-suite run. Keep Xcode's test action idle on the selected simulator while the command runs. Add `-resultBundlePath build/TestResults.xcresult` to keep a result bundle; `build/` is ignored by Git. CI (`.github/workflows/ci.yml`) runs the same steps on every pull request.

## Pull Requests

- Keep PRs focused and explain the user-facing reason for the change.
- Include screenshots for visible UI changes.
- Note the test commands you ran.
- Call out any areas you could not verify.
- Do not commit secrets, signing material, or local editor/workspace files.
