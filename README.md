# BarnHub

<p align="center">
  <img src="logo.png" width="120" alt="BarnHub Logo">
</p>

<p align="center">
  <strong>Privacy-first barn management.</strong><br>
  No email. No login. No tracking. Your data lives in your iCloud.<br>
  Track horses, clients, schedules, supplies, and finances — all in one app.
</p>

<p align="center">
  <img src="screenshots/01_home.png" width="200">
  <img src="screenshots/02_horses.png" width="200">
  <img src="screenshots/06_schedule.png" width="200">
  <img src="screenshots/07_accounting.png" width="200">
</p>

## Privacy by Design

- **No email or login required** — works immediately with your Apple ID
- **All data stored locally** and in your personal iCloud via CloudKit
- **Zero third-party servers**, analytics, or tracking
- **No ads, ever**
- **Import and export your data** privately

## Features

- **Horses** — Manage your herd with breed, stall, weight, feeding schedules, medical notes, and activity status
- **Clients** — Track contact info, emergency contacts, horse assignments, and payment history
- **Schedule** — Reminders, vet appointments, farrier visits, and recurring task management
- **Supplies** — Inventory tracking with low-stock alerts and reorder thresholds
- **Accounting** — Income and expense tracking by category with monthly summaries
- **Reports** — Financial breakdowns by category with visual bar charts

## Tech Stack

- **SwiftUI** + **SwiftData** for a modern, declarative iOS experience
- **CloudKit** sync via SwiftData for seamless multi-device access
- **NavigationStack** with deep-linkable routes (`barnhub://` URL scheme)
- Manual **GitHub Actions** CI for builds and tests; TestFlight uploads use the local `./deploy.sh` workflow

## Requirements

- iOS 17.0+
- Xcode 27 with the iOS 27 SDK (also builds for iOS 17.0+ and macOS 14.0+)

## Getting Started

```bash
git clone https://github.com/atomantic/BarnHub.git
cd BarnHub
open BarnHub.xcodeproj
```

Select a simulator or device and hit Run.

### Sample Data

To launch the app with sample data for development or screenshots:

1. In Xcode, edit the scheme (Product > Scheme > Edit Scheme)
2. Under Run > Arguments, add `-SeedSampleData` to launch arguments
3. Run the app — it will use an in-memory store populated with demo horses, clients, and transactions

## Testing & Screenshots

Run the unit tests on the newest available iPhone 17 simulator and natively on macOS (override the simulator with `IPHONE_SIM` and `SIM_OS`):

```bash
./scripts/test.sh
```

To regenerate the App Store screenshots, use the screenshot scripts:

```bash
./take_screenshots.sh         # iPhone and iPad, all languages; --help for options
./take_screenshots_macos.sh   # native Mac app, all languages
```

`./take_screenshots.sh` captures two simulator profiles by default: iPhone 17 Pro Max and iPad Pro 13-inch (M5), both on the newest installed iOS runtime. Override the device names with `IPHONE_SIM` and `IPAD_SIM`, and pin a runtime with `SIM_OS` (for example `SIM_OS=26.5`). The opt-in `--duo-outer` and `--duo-inner` flags capture an iPhone Duo (Xcode 27.1+) closed or open; set its pose in Xcode's Device Hub first, and override its name and runtime with `DUO_SIMULATOR_NAME` and `DUO_SIMULATOR_OS`. These screenshot profiles are separate from the iPhone 17 simulator used by the unit-test script.

## License

BarnHub's source code is released under the [MIT License](LICENSE). Copyright (c) 2025-2026 ShadowPuppet, LLC.

The license covers the code only. The BarnHub name, logo and app icon are trademarks of ShadowPuppet, LLC and aren't licensed for reuse. If you publish your own build, give it a different name and icon.

### Replacing data from a backup

Keep the entire **BarnHub Export** folder, including `manifest.json` and its attachment subfolders. New exports use manifest version 1, which records each file's byte length and SHA-256 digest and each CSV's number of data rows. Moving or editing individual files breaks verification. For an older export without a manifest, use **Restore and Keep My Data**. To use an older export for replacement, restore it in BarnHub on a separate test iCloud account, check its records and attachments, and export a new All Data folder.

Before replacing anything, BarnHub verifies a private copy of the selected backup. Replacement needs up to 2 GiB of local recovery storage, including metadata. Free space for SwiftData is needed separately, and BarnHub checks for it before deleting anything. If BarnHub closes or a write fails, reopen BarnHub on the same device and select **Resume Replacement**. BarnHub replays the same backup and preserves the original Keep Documents selection. Recovery completes the planned replacement. To retain a separate copy of your current records, export them before replacing anything.

BarnHub keeps one pending copy in local Application Support, excluded from iCloud Backup and outside the synced barn database. Failed attempts retain the copy for retry. Successful attempts remove it, and the next launch removes any staging files left by an interruption before replacement started or during cleanup.

To leave recovery without finishing the replacement, select **Discard Pending Backup** and confirm. BarnHub deletes the local recovery copy and opens with the data currently in the store. If file removal is interrupted, select **Discard Pending Backup** again to finish it. Any deletions or imports that already finished remain in effect. The original export folder is still available if you kept it.

#### CloudKit acceptance check

Prepare the dedicated signing and test devices using the [CloudKit convergence checklist](docs/cloudkit-release-checklist.md).

Use a test iCloud account on two signed BarnHub installations, with no other devices editing the barn. Create linked horses and clients and attach a photo and a document. Export All Data, then add a distinguishable record and wait for it to sync. Disconnect the second device. On the first device, start a replacement, terminate BarnHub during deletion or restoration, relaunch, and select **Resume Replacement**. Once the first device finishes and reports sync success, reconnect the second device and wait for its sync to finish. Compare record counts, horse/client links and attachment contents on both devices. The post-export record should be absent from both, and the restored links and attachments should match the export. Repeat with **Keep Documents** and verify that the original retained documents survive. Keep the second device read-only during the test to avoid mixing concurrent edits with the replacement.
