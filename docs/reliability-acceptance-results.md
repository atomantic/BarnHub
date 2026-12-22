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
| 27.2, vet-scale | pre-#102 | 79–82 ms | 2–5 (135–334 ms) | 1.85–1.87 s, one run 6.03 s |
| 27.2, vet-scale | 1.7.2 | 4–6 ms | 0 | 1.93–1.98 s |
| 27.2, long-history | pre-#102 | 451–473 ms | 4–5 (1,418–1,521 ms) | 2.22–2.24 s |
| 27.2, long-history | 1.7.2 | 4–6 ms | 0 | 2.32–2.36 s |
| 26.3, vet-scale | pre-#102 | 70–74 ms | 3–5 (180–314 ms) | 1.84–1.86 s, one run 5.95 s |
| 26.3, vet-scale | 1.7.2 | 8–23 ms | 0 | 1.89–1.90 s |
| 26.3, long-history | pre-#102 | 399–420 ms | 4–5 (1,289–1,360 ms) | 2.17–2.22 s |
| 26.3, long-history | 1.7.2 | 6–8 ms | 0 | 2.20–2.26 s |

Pending requests, in every run on both builds and both runtimes:

- 61 pending afterwards (60 items and the morning summary).
- They matched a fresh sync of the final store, so none were stale.
- Their content (title, body, link and fire time) was identical between builds for each seed. The import replaced 53 of them in vet-scale and 56 in long-history.

The pending requests were held by the tests' in-memory notification center, not by `UNUserNotificationCenter`.

### Scan with no import

Five syncs of an unchanged store, from `testLargeBarnSyncPerformance`. No requests were added or removed.

| Runtime, seed | Build | Sync duration | Longest main-queue gap |
| --- | --- | --- | --- |
| 27.2, vet-scale | pre-#102 | 17–19 ms | 15–16 ms |
| 27.2, vet-scale | 1.7.2 | 84–94 ms | 2–4 ms |
| 27.2, long-history | pre-#102 | 382–390 ms | 379–387 ms |
| 27.2, long-history | 1.7.2 | 474–512 ms | 2–4 ms |
| 26.3, vet-scale | pre-#102 | 16–18 ms | 13–14 ms |
| 26.3, vet-scale | 1.7.2 | 60–61 ms | 4 ms |
| 26.3, long-history | pre-#102 | 348–374 ms | 343–369 ms |
| 26.3, long-history | 1.7.2 | 400–428 ms | 4–6 ms |

A scan takes longer in the background than it did on the main actor, but no longer holds the interface while it runs.

The host was running other work, with a 15-minute load average near 200 during part of the session. Treat absolute times as approximate; a physical iPhone will differ.

### Run it again

```bash
TEST_RUNNER_BENCH_ITERATIONS=5 xcodebuild test -project BarnHub.xcodeproj -scheme BarnHub \
  -only-testing:BarnHubTests/NotificationImportBenchmarkTests \
  -only-testing:BarnHubTests/NotificationServiceTests/testLargeBarnSyncPerformance \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=NO SWIFT_OPTIMIZATION_LEVEL=-O ENABLE_TESTABILITY=YES
```

For the baseline, export `a9ff4fd` with `git archive`. Copy `FakeNotificationCenter`, `NotificationImportBenchmarkTests`, `testLargeBarnSyncPerformance` with its helpers, `makeOnDiskContainer` and `PerformanceSeed` into its tests in place of the older versions.
