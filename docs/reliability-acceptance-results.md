# Reliability acceptance results

Results for the checks in [#109](https://github.com/atomantic/BarnHub/issues/109), covering the December 2026 reliability work (#99–#102) in 1.7.2.

- Date: 2026-12-22
- Candidate: `48bdc61` (1.7.2, build 40)
- Host: Apple silicon Mac (M4 Pro, 14 cores), macOS 27.2.1, Xcode 27.2 (27B52)
- Devices: iOS 26.3 and iOS 27.2 iPhone 17 simulators. No signed iPhone, signed Mac or test iCloud account was used.

## Summary

| Check | Result | Why |
| --- | --- | --- |
| 1. CloudKit convergence (#99) | **Not exercised** | Needs a signed iPhone, a signed Mac and two test Apple Accounts. The V2 fields in the Development schema were not confirmed either: no CloudKit management token was available. |
| 2. Recurring reminders (#100) | **Not exercised** | Needs two signed devices on one test iCloud account. |
| 3. Replacement restore (#101) | **Not exercised** | Needs a signed device and a second device to reconnect. |
| 4. Notification scans (#102) | **Pass** (simulator) | No main-queue stall over 50 ms during a concurrent import, and the same final requests as the pre-#102 build. |
| `BarnHubTests`, iOS 27.2 | **Pass** | 432 passed, 0 failed, 1 skipped (the opt-in benchmark below); 65 s. |
| `BarnHubTests`, iOS 26.3 | **Pass** | 432 passed, 0 failed, 1 skipped (the same); 67 s. |
| Native Mac app build | **Pass** | `BarnHub macOS`, unsigned; built but not launched. |

## Check 4: notification scans

The pre-#102 build is `a9ff4fd`, the parent of the #102 commit. The candidate also contains #99–#101 and later fixes, so differences are not all from #102. Both builds ran the same test code and seed on the same simulators with `-O`. Ranges are over five runs.

Seeds:

- **vet-scale**: 100 horses, 1,000 care records, 200 reminders, 5,000 transactions.
- **long-history**: the same, with 30,000 care records.

### Concurrent import

A second context saved 1,500 care records and 100 reminders in ten batches, 200 ms apart, with a foreground sync 500 ms into the import. This imitates a CloudKit import in a local store; it is not one. A stall is a gap over 50 ms between ticks of a 2 ms main-queue timer.

| Runtime, seed | Build | Longest main-queue gap | Stalls (total time) | Requests caught up after import |
| --- | --- | --- | --- | --- |
| 27.2, vet-scale | pre-#102 | 76–82 ms | 2–5 (161–320 ms) | 2.05–2.07 s, one run 6.16 s |
| 27.2, vet-scale | 1.7.2 | 4–5 ms | 0 | 2.12–2.14 s |
| 27.2, long-history | pre-#102 | 417–463 ms | 4–5 (1,348–1,443 ms) | 2.42–2.43 s |
| 27.2, long-history | 1.7.2 | 4–8 ms | 0 | 2.50–2.53 s |
| 26.3, vet-scale | pre-#102 | 70–74 ms | 3–5 (187–298 ms) | 2.06–2.07 s, one run 6.17 s |
| 26.3, vet-scale | 1.7.2 | 7–8 ms | 0 | 2.11 s |
| 26.3, long-history | pre-#102 | 388–409 ms | 5 (1,289–1,321 ms) | 2.38–2.41 s |
| 26.3, long-history | 1.7.2 | 7–8 ms | 0 | 2.44–2.46 s |

Pending requests, in every run on both builds and both runtimes:

- 61 pending afterwards (60 items and the morning summary).
- They matched a fresh sync of the final store, so none were stale.
- Their content (title, body, link and fire time) was identical between builds for each seed. The import replaced 53 of them in vet-scale and 56 in long-history.

The pending requests were held by the tests' in-memory notification center, not by `UNUserNotificationCenter`.

### Scan with no import

Five syncs of an unchanged store, from `testLargeBarnSyncPerformance`. No requests were added or removed.

| Runtime, seed | Build | Sync duration | Longest main-queue gap |
| --- | --- | --- | --- |
| 27.2, vet-scale | pre-#102 | 16–18 ms | 14–16 ms |
| 27.2, vet-scale | 1.7.2 | 78–82 ms | 3 ms |
| 27.2, long-history | pre-#102 | 376–391 ms | 374–388 ms |
| 27.2, long-history | 1.7.2 | 451–482 ms | 3–5 ms |
| 26.3, vet-scale | pre-#102 | 19–20 ms | 15 ms |
| 26.3, vet-scale | 1.7.2 | 58–73 ms | 4–5 ms |
| 26.3, long-history | pre-#102 | 335–362 ms | 330–357 ms |
| 26.3, long-history | 1.7.2 | 381–403 ms | 4–6 ms |

A scan takes longer in the background than it did on the main actor, but no longer holds the interface while it runs.

The host was also running other work (1-minute load average 4–6 as each run started, after heavier load earlier in the day). Treat absolute times as approximate; a physical iPhone will differ.

### Run it again

```bash
TEST_RUNNER_BENCH_ITERATIONS=5 xcodebuild test -project BarnHub.xcodeproj -scheme BarnHub \
  -only-testing:BarnHubTests/NotificationImportBenchmarkTests \
  -only-testing:BarnHubTests/NotificationServiceTests/testLargeBarnSyncPerformance \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=NO SWIFT_OPTIMIZATION_LEVEL=-O ENABLE_TESTABILITY=YES
```

For the baseline, export `a9ff4fd` with `git archive`. Copy `FakeNotificationCenter`, `NotificationImportBenchmarkTests`, `testLargeBarnSyncPerformance` with its helpers, `makeOnDiskContainer` and `PerformanceSeed` into its tests in place of the older versions.

## Supplemental CloudKit receipt (2026-12-27–28 UTC)

This is a partial, signed-device test for [#109](https://github.com/atomantic/BarnHub/issues/109), not a replacement for the native Mac/physical iPhone acceptance in [the convergence checklist](cloudkit-release-checklist.md). The original results above remain unchanged.

- Physical spare iPhone: iOS 26.6.1, source `2838ced97134bd99065c05d2e7bf9359a770df0a` (1.7.2, build 40; includes #254).
- Paired iPhone simulator: iOS 27.2, source `bac215e59a7c1f0865467a0a25a286e46751d325` (1.7.2, build 40).
- Both development-signed installs used the same dedicated test Apple Account and the same CloudKit container in the Development environment. An account-status probe returned available on both, and their CloudKit account identity matched in an ephemeral comparison. A read-only, exact-record fetch on the physical phone verified the existing synthetic reminder, including its edited note and five populated V2 recurrence fields, before the real app was installed.
- The fixture was one synthetic horse and one linked recurring reminder, with no clients or transactions. No personal records were used. Paired device stores had matching counts.

| Direction | Observation | Convergence evidence |
| --- | --- | --- |
| Simulator → physical iPhone | Normal launch at 23:24:21 UTC on Dec 27, after installing the signed app into a fresh local store. The reminder was visible in the physical app UI (confirmed by the user). | By 23:25:18 UTC (within 57 seconds of launch), read-only local store comparisons matched all 19 selected reminder fields and the horse relationship exactly. Cold-launch import was demonstrated; background push was not independently observed. |
| Physical iPhone → simulator | The user edited only the synthetic reminder's note in the normal app UI and confirmed Save at 00:02:34 UTC on Dec 28. The physical store's export event succeeded at 00:02:28.947–00:02:29.409 UTC; the saved note and no pending upload were verified. | The simulator had not yet imported the edit while observed before foreground return. Returning its existing BarnHub app to the foreground at 00:06:19 UTC (without terminating the app or rebooting the simulator) was followed by a successful import at 00:06:20.336–00:06:20.631 UTC. The edit was observed at 00:06:21.468 UTC (3m47s after the user's Save confirmation and within 2.5 seconds of foreground return). Final local store comparisons matched all 19 selected fields and the horse relationship exactly. |

Both directions passed this particular record-convergence test. The reverse edit demonstrably propagated to the paired store; an independent reverse server fetch from a separate probe app was refused (CloudKit error code 10). This does not establish delivery via a background push notification, the entire Development schema, or the full reliability acceptance suite.

Earlier dedicated simulator attempts also encountered CloudKit account-status callback timeouts; this receipt does not attribute those to BarnHub or to any particular iCloud account-setup prompt.

### Independent native Mac Development receipt (2026-12-28 UTC)

A native macOS Development-signed Debug build from the same source as the physical iPhone (`2838ced97134bd99065c05d2e7bf9359a770df0a`, 1.7.2 build 40) was launched without replacing or launching the installed Production app. Its CloudKit container environment and APNs entitlement were Development. The Mac used a different account from the paired physical iPhone and simulator, so this is independent server verification, not a same-account device-pair test. No existing records were edited, moved or deleted.

| Operation | Observed result |
| --- | --- |
| Create locally | At approximately 02:23 UTC, the normal native app UI saved one uniquely marked synthetic, completed, unlinked, nonrecurring reminder. It was marked completed so the test would not schedule a new reminder notification. The reminder and its synthetic note were visible in the app. |
| Export to Development | Core Data export activity completed at approximately 02:25:19–02:25:46 UTC; the app returned to Up to date with a fresh successful-sync timestamp. A separately signed, read-only probe using the same app identity, Development entitlement and private Core Data zone reported CloudKit account available. Its exact-title query requested only title and notes, yielded one exact title and note match, zero record failures and no continuation cursor. This directly verifies server-side presence rather than inferring it from sync status. The probe did not open a local model container or query unrelated records. |
| Delete and verify cleanup | The original staged app was reopened, and the exact persisted synthetic reminder was removed using its normal record-specific deletion confirmation at approximately 02:27:45 UTC. The local reminder list returned to its original empty state; Core Data export activity completed around 02:27:45–46 UTC. After the app quit, the same read-only Development query returned zero matches, zero record failures and no continuation cursor. The synthetic record was therefore absent from both the local app and the queried server zone. |

This verifies native Mac Development create/export and delete/export for one synthetic record. It does not establish native Mac/physical iPhone same-account convergence, independent background push, full schema coverage, or the other acceptance cases. The Production app and existing app data were preserved; the test build and read-only probe were closed after the verified cleanup.

### Remaining for #109

- Repeat the paired convergence checklist using the same exact candidate on a signed physical iPhone and a native Mac in a separate test-only macOS user signed in to the same dedicated account. Native Mac Development creation and deletion have now been independently verified above, but the two physical endpoints have not been tested for same-account convergence.
- Inspect the full Development schema field inventory; verify private subscription and physical background push receipt, not just foreground or cold-launch import.
- Exercise the complete linked horse/client/transaction/reminder/PDF fixture, compare exported field values and attachment bytes, Home totals, Schedule and actual notification requests.
- Exercise unique edits and offline/reconnect in both directions, genuine export failure/retry, deletion/unlink and notification replacement, and test-account switch/return isolation.
- Complete the recurring-reminder and replacement-restore acceptance cases that require two signed devices and real notifications.

**#109 remains open.** These supplemental receipts show real physical-device transfer in both directions with a simulator, plus independent native Mac Development export and deletion. They do not constitute a full acceptance pass.
