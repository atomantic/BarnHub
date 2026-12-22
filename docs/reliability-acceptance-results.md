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
