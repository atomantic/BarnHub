# BarnHub

Equine barn management iOS and native macOS app for tracking horses, clients, schedules, supplies, and accounting.

## Tech Stack

- **SwiftUI** + **SwiftData** (iOS 17.0+, macOS 14.0+)
- Direct `.xcodeproj` (no XcodeGen)
- Bundle ID: `net.shadowpuppet.BarnBook`, Team: `TYQ32QCF6K`

## Build Commands

```bash
# Build
xcodebuild build -project BarnHub.xcodeproj -scheme BarnHub \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO

# Build the native macOS app (separate target and scheme)
xcodebuild build -project BarnHub.xcodeproj -scheme 'BarnHub macOS' \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO

# Run tests
xcodebuild test -project BarnHub.xcodeproj -scheme BarnHub \
  -only-testing:BarnHubTests \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO

# Unit tests on iOS and macOS (a few min), what deploy.sh and CI run
./scripts/test.sh
# UI screen walk: a rare audit (30+ min), not a per-release step
./scripts/test.sh --ui       # iPhone + iPad; --all adds unit + Mac; or --iphone / --ipad / --mac
./scripts/test.sh --iphone --only testHorseScreens   # one UI test method
```

When more than one iOS runtime is installed, `name=iPhone 17` matches several
simulators and xcodebuild picks one. Pin the OS (`...,name=iPhone 17,OS=26.5`) or
use `id=<udid>` from `xcrun simctl list devices`. Run tests that touch SwiftData
on both the oldest iOS you have (26.x) and the newest. SwiftData behaves
differently across them; for example, batched fetches lose relationships before
iOS 27 (#69).

`scripts/test.sh` runs `BarnHubTests` on the iOS Simulator and `BarnHubMacTests` natively on macOS (the same test files, so list a new one in both targets); with `--ui`/`--all` it runs `ScreenWalkTests` (in `BarnHubUITests` for iPhone and iPad, and `BarnHubMacUITests` for the native Mac app). iPhone and iPad also run `DataResetUITests`, and iPhone runs the `BarnHubUITests` class; `--only` takes a `ScreenWalkTests` method or `Class/method`. The screen walk opens every screen with `-SeedSampleData` and fails when a screen crashes or doesn't show its sample content, including the document viewers and the invoice share sheet. It picks the newest runtime's iPhone 17 and iPad Pro 13-inch (M5); set `SIM_OS=26.5` to run on an older runtime, or `IPHONE_SIM` / `IPAD_SIM` for other devices. Results and failure screenshots land in `.build/test-results/<step>.xcresult`. The Mac step (`--mac`, or `--all`) is opt-in: it drives real windows, and the test app shares BarnHub's bundle ID, so XCUITest would quit a BarnHub that's open. It refuses to start while BarnHub is running; never start it while someone is using the Mac without asking first.

## Git Workflow

After every feature or bug fix:

1. **Build and test** — verify `xcodebuild build` and the unit tests pass (`./scripts/test.sh`). After a big UI change, walk just the screens you touched (e.g. `./scripts/test.sh --iphone --only testHorseScreens`); the full walk is a rare audit
2. **`/simplify`** — run code review for reuse, quality, and efficiency; fix issues found
3. **`/do:review`** — deep code review against best practices
4. **`/do:push`** — commit and push to GitHub
5. **`/release`** — when ready for TestFlight, run the local deploy (see below); it runs the unit tests first

## TestFlight Deployment

Before release, use the opt-in [CloudKit convergence checklist](docs/cloudkit-release-checklist.md) on a signed iPhone and Mac with dedicated test accounts. Record the result separately from simulator tests.

Local deploy via `./deploy.sh` (used when CI build credits are exhausted):

```bash
./deploy.sh              # unit tests, then archive + upload BOTH iOS (.ipa) and macOS (.pkg)
./deploy.sh --ios        # iOS only
./deploy.sh --macos      # macOS only
./deploy.sh --all        # every platform with a scheme (same as the default)
./deploy.sh --skip-tests # skip tests for faster iteration; combines with the platform flags
```

A default run uploads to TestFlight twice, one platform after the other, with a 60-second wait between uploads.

Requires `.env` file with App Store Connect API credentials (see `.env.example`).

CI via GitHub Actions (`.github/workflows/ci.yml`) runs `./scripts/test.sh` on the `xcode-27` runner image (the iOS 27 SDK isn't on `macos-latest`). It is **manual-only** (`workflow_dispatch`), never automatic: a maintainer starts each run. Start it from the Actions tab ("Run workflow") or with `gh workflow run ci.yml --ref <branch>`; it runs only the unit tests unless you pick `suite=full` (`--all`). The release gate is `./deploy.sh`, which runs the unit tests on the maintainer's Mac. Before merging, run `./scripts/test.sh` locally (see Build Commands). CI doesn't deploy: TestFlight uploads only happen through `./deploy.sh`.

## Key Patterns

- **Router**: 5-tab navigation (Home, Horses, Clients, Schedule, Accounting) with `NavigationPath` per tab
- **Models**: SwiftData `@Model` classes with enum-backed raw string properties (see `Enums.swift`). Every model is listed once in `BarnHubSchema.models` (`ModelContext+Helpers.swift`; `ModelSchemaTests` fails if one is missing) and the container uses `BarnHubSchemaV2` + `BarnHubMigrationPlan`. V1 is frozen in `BarnHubSchemaV1.swift`. Before changing a model again, freeze V2 and add a new version with a lightweight stage (CloudKit allows only additive changes)
- **Forms and Pro screens**: open add/edit forms with `router.navigate(to:)`, not `NavigationLink(value:)`, so they become sheets on Mac/iPad. Each route enum's exhaustive `isForm` and `requiredProFeature` (`Routes.swift`) decide sheet presentation and Pro gating at the destination
- **Brand colors**: Use `Color.barnGreen` and other brand colors from `Color+Brand.swift`
- **Currency formatting**: Use `Double.asCurrency` extension
- **Date formatting**: Use extensions in `Date+Formatting.swift`
- **Toasts**: Use `.toast()` modifier from `View+Toast.swift` — never `window.alert`
- **Destructive actions**: Use confirmation dialogs — never `window.confirm`
- **Logging**: Use `BarnHubLogger.info/success/warning/error`. Never log names, emails, or other personal data; log counts, types, or flags instead
- **Preview data**: Use `PreviewSampleData.previewContainer` and `-SeedSampleData` launch argument (Debug builds only, like `-screenshotRoute` and `barnhub://screenshot/…`; Release ignores them)
- **New screens need a UI check entry**: when adding a route or screen, add a page for it in `ScreenshotRouter` (Debug) and a `Screen` with the sample text it must show in `ScreenWalkTests`, so `scripts/test.sh` covers it. If the screen shows data, make sure `PreviewSampleData` has some
- **Deep links**: The `barnhub` URL scheme is registered in `BarnHub/Info.plist` (iOS/Catalyst) and `BarnHub/Info-macOS.plist` (native macOS); `DeepLinkHandler` handles `barnhub://home|horses|clients|accounting|barn|schedule[/reminders|vet|farrier|…]|supplies|reports|subscription` in all builds (`barn` is an alias for `schedule`). Drive a simulator with `xcrun simctl openurl <udid> barnhub://horses`; iOS asks "Open in BarnHub?" the first time, so tap Open once

## Localization

The app uses **Xcode String Catalogs** (`Localizable.xcstrings`) with English as the source and 8 translations (9 languages in all). Locale is set via `.environment(\.locale)` at the root view in `BarnHubApp.swift`.

### Adding localized strings

1. **In SwiftUI views** — `Text("My String")` auto-lookups via `LocalizedStringKey`. No extra work needed for `Text`, `Label`, `Button`, `.navigationTitle`, `Section` headers, `.confirmationDialog`, and `.alert` titles.

2. **In enums, computed properties, and non-UI code** — use `appLocalized()` (defined in `Locale+App.swift`):
   ```swift
   var displayName: String {
       switch self {
       case .feed: return appLocalized("Feed", comment: "Transaction category")
       }
   }
   ```
   Always return `String` (not `LocalizedStringKey`) so values work in both `Text()` and string interpolation.

3. **Never use** `String(localized:)` directly — it ignores in-app locale changes. Always use `appLocalized()` which passes `locale: .app`.

4. **Never use** `NSLocalizedString` — it's the legacy API.

5. **Date formatting in `Text()`** — use `Text(date, format:)` not `date.formatted()`. The former respects the SwiftUI environment locale; the latter uses the system locale.

### Rules

- **Always use `appLocalized()` for programmatic localized strings** — it reads the user's locale preference and resolves correctly without restart
- **Never store localized strings in SwiftData** — store raw enum values (`rawValue`), compute `displayName` at display time
- **Never cache `DateFormatter` as static** — use `Date.FormatStyle` or create formatters per-call so they respect locale changes
- **`comment:` parameter is required** on all `appLocalized()` calls — it helps translators and auto-populates in the string catalog
- **After adding new strings**, add their keys to `Localizable.xcstrings` with translations for all 8 non-English languages. Building in the Xcode app extracts new keys with state `"new"`, but a command-line `xcodebuild` build does not touch the catalog, so add keys by hand there (next to related keys, without re-sorting the file)
- **Every new user-facing string must be localized immediately** — never add strings without also adding translations for all 8 non-English languages in `Localizable.xcstrings`. This applies to SwiftUI view text (`Text`, `Label`, `Section`, `navigationTitle`, button labels, empty states, toast messages, confirmation dialogs) and programmatic strings via `appLocalized()`

### Supported languages

`en`, `de`, `fr`, `nl`, `sv`, `es-ES`, `es-MX`, `pt-BR`, `it`
