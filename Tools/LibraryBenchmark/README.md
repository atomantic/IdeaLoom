# Incremental library storage (#15)

Run `Tools/LibraryBenchmark/run.sh` on a Mac with Xcode. For a booted iOS simulator, run `SIMULATOR_ID=<UDID> Tools/LibraryBenchmark/run.sh` with the identifier from `xcrun simctl list devices booted`. Each run uses fresh processes, temporary databases and unique defaults suites. It fails if any 10,000-list SQLite median is at least as slow as the corresponding defaults median.

## Results

Measured December 11, 2026 on the same iPhone Air simulator running iOS 26.5 on an Apple M5 Max. The executable uses Swift 6.4.2 with whole-module optimization. The paired numbers give median / p95 main-thread elapsed time in milliseconds for 21 samples. The reopened column is a separate single measurement with a fresh connection. Peak resident memory includes seeding, migration and all timed samples before the separate reopen.

| Lists | Store | Add (ms) | Complete (ms) | Open History (ms) | Reopened History (ms) | Peak MiB |
|---:|---|---:|---:|---:|---:|---:|
| 100 | defaults | 4.186 / 11.979 | 13.747 / 25.951 | 1.248 / 3.852 | 1.482 | 75.2 |
| 100 | sqlite | 0.563 / 20.220 | 0.371 / 7.725 | 0.027 / 0.502 | 18.228 | 76.2 |
| 1000 | defaults | 40.197 / 97.230 | 73.939 / 127.450 | 9.862 / 22.056 | 15.853 | 80.7 |
| 1000 | sqlite | 0.291 / 3.651 | 0.517 / 2.903 | 0.111 / 1.229 | 37.968 | 80.7 |
| 10000 | defaults | 243.484 / 355.846 | 540.853 / 1147.795 | 128.212 / 190.940 | 135.530 | 141.3 |
| 10000 | sqlite | 0.124 / 2.796 | 3.538 / 5.386 | 3.694 / 5.598 | 199.645 | 127.4 |

Each library starts with half four-idea drafts and half ten-idea completed lists. The defaults baseline reproduces the array operations in `2d6f9fa`, including the completed-list reread when removing a draft. The SQLite path uses the app's actual models, migration and persistence manager. The harness substitutes disconnected vault and pack services. It warms both collections, adds an idea to each of 21 distinct drafts, completes those drafts and repeatedly loads and sorts History by completion date. The timings cover synchronous persistence and sorting. They exclude setup, view rendering and network activity.

SQLite reduced the median for all three tasks at each size. Opening History on a fresh connection still decodes every completed row and took longer than reading one defaults array. Peak memory was slightly higher at 100 lists. That size also saw a higher p95 for adding an idea. These are simulator measurements on a busy host. Recheck tail latency and cold launch on device before setting fixed budgets. Migration still verifies both collections off the main thread. Normal launches use the narrower queries below.

## Migration and recovery

The app opens `Application Support/IdeaLoom.sqlite` on first use. Each list retains its UUID and embedded prompt, so vault links survive migration. Draft and completed states share one primary key. Custom prompts, favorites, stars and the private sync checkpoint live in the same database. Transactions update the revision together with the data, and a failed save rolls back without notifying sync observers of a change.

Migration decodes all five legacy collections and verifies the SQLite round trip before committing schema version 1. A matching draft left behind by an interrupted completion yields one history entry. Conflicting duplicate IDs, malformed input or a failed verification abort migration and leave the defaults untouched. Correct the damaged source from a known good backup and reopen to retry. The database schema records success even if the app quits before writing the secondary defaults flag. A missing database after that flag is set blocks writes to avoid silently replaying old content.

The original defaults remain a frozen pre-upgrade backup until Clear All Data. An older build can read that snapshot. It will miss later edits and may show items deleted since the upgrade. For rollback, disable sync and back up the entire app container while the app is closed, including any SQLite sidecars. Keep that backup for reconciliation. Restore a known good pre-upgrade container with the older build. Avoid alternating versions against the same container. Clear All Data removes both the current library and legacy snapshot.

Run `PersistenceManagerTests` for the legacy fixture, migration retries, missing-store protection, concurrent edits, draft transitions, vault conflict copies, revision checks, atomic cloud checkpoints and reset behavior.

## Cold launch (#18)

After migration, Home needs a draft count, the daily prompt’s completion state and the lists that contain starred ideas. Count with the status index. Select the ordered union of matches on the prompt and list ID indexes. Fetch complete collections on a background task when Drafts, History or Insights opens. First-time streak and prompt-use migrations still require the full history.

Run `SIMULATOR_ID=<UDID> Tools/LibraryBenchmark/run.sh --cold`. This compares 21 fresh SQLite connections per size on each path using the same deterministic prompts and IDs, 100 topics, a single starred idea and an equal mix of drafts and completions. Both paths validate the same match. The full snapshot comparison reproduces the old list read. Home also checks metadata and the badge count. Neither includes rendering, widget updates or cloud traffic. Migration is a separate single observation. Peak RSS includes migration and seeding.

| Lists | Full median / p95 (ms) | Home median / p95 (ms) | Migration, Home run (ms) | Full / Home peak MiB |
|---:|---:|---:|---:|---:|
| 100 | 3.740 / 6.098 | 1.921 / 2.771 | 16.05 | 76.4 / 76.5 |
| 1,000 | 24.524 / 38.134 | 2.111 / 2.730 | 68.99 | 80.9 / 81.1 |
| 10,000 | 190.899 / 224.625 | 5.954 / 7.938 | 827.82 | 125.5 / 125.4 |

Measured on the same iPhone Air simulator running iOS 26.5 on December 11, 2026. The regression check requires the 10,000-list median to stay below half of the full read. This leaves room for host variance while catching a return to loading the entire library.

### Measuring the app

Run `DESTINATION='platform=iOS Simulator,id=<UDID>' Tools/LibraryBenchmark/launch.sh` on a simulator or `DESTINATION='platform=iOS,id=<UDID>' Tools/LibraryBenchmark/launch.sh` on a dedicated test phone with a matching development profile. The latter installs a signed Debug build. Each size uses its own disposable library. A setup launch seeds the rows, verifies the draft badge and finishes one-time migrations. Five timed process launches wait for the daily prompt on Home. The clock includes XCTest automation overhead. This procedure does not erase the device or flush the OS file cache.

On a test phone, repeat the run with Instruments Time Profiler and Allocations attached separately. Compare the first migration, connection setup, row decoding and Home rendering before setting a device budget. Include a warm return to History and repeat the small-library add benchmark. Hardware timings remain outstanding.

The iPhone Air simulator on iOS 26.5 produced these end-to-end timings for the optimized app on December 11, 2026. With five samples, nearest-rank p95 is the slowest observation. The busy host and XCTest startup cost dominate these values. Use the paired storage benchmark above to evaluate the query change.

| Lists | Median to Home (s) | p95 to Home (s) |
|---:|---:|---:|
| 100 | 6.080 | 7.186 |
| 1,000 | 5.678 | 6.074 |
| 10,000 | 5.653 | 6.077 |
