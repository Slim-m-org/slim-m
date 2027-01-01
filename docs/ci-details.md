<!-- SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0 -->
# CI details

The long-form reasoning behind each workflow in [ci.md](ci.md): measurements, incidents, and why a step is shaped the way it is.
One section per workflow, in the same order as ci.md.

## server-ci

### The Rust compiler is pinned

`rust-toolchain.toml` names an exact version rather than `stable`, and every job that installs Rust reads it, so a new Rust release cannot turn `clippy -D warnings` red on a pull request that touched no Rust (as it did once with `unnecessary_sort_by`).
The server image copies that file in with the source, so `docker/server.Dockerfile`'s builder tag carries the same version; `scripts/lib/test_rust_toolchain_pinned.py` fails when the two disagree, or when the channel stops being an exact version.
Bumping Rust is one pull request that changes the pin, the Dockerfile tag and digest together.
`Cargo.toml` still declares `rust-version = "1.94"`, but no job builds with that version, so the MSRV is declared and not checked.

### Broken doc links

`cargo doc --no-deps --workspace` runs with `-D rustdoc::broken_intra_doc_links`, so a doc comment that links to a renamed or moved item fails the build.
Nothing else reads doc comments: clippy and the compiler skip intra-doc links, so a link to an enum variant that later moved into another enum rotted silently until someone clicked it.
Only unresolvable links fail it; a public doc linking to a private item is a warning and is left alone.
When a link has no public target worth naming, write the path as a plain code span instead of a link.

### The sqlx cache

`cargo sqlx prepare --workspace --check -- --all-targets`, against a database created and migrated in the same step.
It is the `cargo fmt --check` of `.sqlx/`: it re-derives every query's metadata from the real schema and fails if that differs from what is committed.

A *new or edited* query never needed this - sqlx keys each cache entry by a hash of the query text, so a query with no entry fails the offline build loudly on its own.
The gap is narrower and much quieter: a migration that changes a column's nullability or type **without touching any query text**.
The committed entries keep their old inferred types, the offline build compiles clean, and nothing re-derives them against the new schema.
A relaxed `NOT NULL` then ships a Rust type the database can no longer satisfy, and it surfaces as a runtime decode error against real data rather than as a red build.

`CLAUDE.md` is the realistic way in rather than a theoretical one: it says to regenerate `.sqlx/` after changing a `query!`, which a migration-only change is not.

### Unused dependencies

`cargo machete` runs beside clippy, because a dependency nobody imports is invisible to every other check here: the build is green, the tests pass and the binary works, so it accrues quietly until somebody goes looking.
It found one on the day it was added - `jiff`, declared in the workspace and never used by any crate, its only mention a doc comment in `http/search.rs` explaining why that call site had *not* used it - and removing it took ten crates out of the build: `jiff` and its four siblings, plus `bitflags`, three `defmt` crates and two `portable-atomic` ones.

It is source-text based, so it can be wrong, and a flag is a question rather than a verdict.
Anything it raises that is genuinely needed belongs in `[package.metadata.cargo-machete] ignored` with a reason, not deleted on its say-so.
The same audit run against the client's pubspecs is the cautionary half: three flags, three false positives, all of them native side-effect packages with no Dart API to import - `sqlite3_flutter_libs` bundling SQLite for drift, `media_kit_libs_video` whose own pubspec comment already says it is a no-op marker on Linux, and `firebase_core` behind `firebase_messaging`'s plugin registration.
There is no equivalent gate on the Dart side for that reason: it would be three false positives and nothing else.

`SQLX_OFFLINE: "true"` is set workflow-wide: the crate compiles against the committed `.sqlx` query cache and needs no database in CI.

The binary size budget step exists because the brief treats binary size as a first-class budget rather than something to notice after the fact.

### The jobs are split, measured 2026-11-17

Until 2026-11-17 server-ci was one serial job.
Over 30 successful first-attempt pull request runs it took a median 23.3 minutes (p90 32.5), and 37.9 on 15 pushes to `main`.
Its step medians on pull requests were: tests 14.0 minutes, release build 5.9, installing sqlx-cli 1.5, clippy 1.2, the sqlx check 0.8, and every other step under 0.3.
On `main` they were tests 22.6, clippy 4.2, the sqlx check 2.7 and the release build 5.8; the runners there were slower and the cache was colder.

The run was CPU-bound on the 4-vCPU runner.
In run 44109443625 the per-test times summed to 2,383 seconds over a 596-second run, exactly 4 threads busy throughout.
More threads on one runner cannot help that, so the tests now run on three runners.

The work is now four jobs that start together, plus the aggregate:

- `lint`: fmt, clippy, rustdoc links, cargo machete and the sqlx cache check.
- `test (1/3)`, `test (2/3)` and `test (3/3)`: each compiles the test binaries and runs `cargo nextest run --partition hash:k/3`, a third of the tests chosen by a hash of their names.
  The doctests run in leg 1 only.
- `release build and size budget`: the release binary and its 36 MiB budget.
- `check`: needs the other three and does nothing else, so `verify-server-ci` keeps the name it waits on.

Hash partitioning keeps a test in the same leg when other tests are added, and it splits this suite evenly.
Listing the three partitions locally and summing the measured per-test times from that run gives 806, 792 and 781 CPU seconds, and the longest single test is 33.5 seconds.
Each leg compiles the tests itself instead of downloading a `nextest archive`: the compile is about 2.3 minutes on a warm cache, and an archive would add a build job and an upload and download in series.
The three legs build the same thing, so they share one rust-cache entry (`cache-shared-key: server-ci-test`) and only leg 1 saves it.
`lint` and the release build keep their own entries, because they build different profiles.

sqlx-cli is cached by version with `actions/cache`.
install-action has no prebuilt sqlx-cli and cargo-binstall finds none either, so every run built it from source in about 1.5 minutes.

Estimated from those medians, not yet measured: a test leg takes about 0.5 minutes of setup, 2.3 of compile and 3.4 of tests, so about 6-7 minutes.
The release build job is about 7, and `lint` is 3-4.5.
A pull request's server-ci therefore goes from a median 23.3 minutes to about 7-8, and `main` from 37.9 to about 11-12.
It costs runner time: about 31 runner-minutes per run against 23, on a plan capped at 20 concurrent jobs.

## client-ci

### The web bundle budget

`scripts/check-web-bundle-budget.sh` runs right after the web release build and fails when `main.dart.js`, gzipped at level 9, is over 3,800,000 bytes.
It was 1,906,651 when the budget landed at 2,400,000 (2026-10-07), so the budget was about a quarter of headroom: normal growth fits for a while, and something like an accidentally pulled-in heavy dependency trips it.
v121 (2026-11-02) reached 2,400,798 with no new dependency, about 97 KB of its own call, lounge and diagnostics code, and moved the budget to 2,600,000, which is the kind of raise the next paragraph describes.
0.128.0 (2026-11-11) reached 2,620,603, up from 0.127.0's 2,585,611, again with no new dependency: its fit-to-box call stage, the shared call menus, transcripts and Steam linking.
Its release run stopped at the web build, and the budget moved to 2,800,000 in the 0.128.1 fix.
main reached 2,785,656 by 0.131.0, and #2423 (the batch after it) reached 2,831,818 with no new dependency: about 46 KB of its own code across the connection details, the roster check, the sign-up steps and the break-it fixes. The budget moved to 3,000,000 in that pull request.
main was 2,992,143 at 71a652d62, and audit round 4 (#2491) reached 3,007,656 with no new dependency: about 15.5 KB of its own code spread across the round's client fixes, with no desktop or phone-only code reachable from the web entry point.
The budget moved to 3,200,000 in that pull request.
main was 3,199,513 at 2484db61c, and #2666 reached 3,206,997 with no new dependency: about 7.5 KB of its own code across the call notices, phone back handling and settings wording.
The budget moved to 3,400,000 in that pull request, with the client half of the December audit right behind it.
main was 3,392,204 at b1fda6dfb, and #2709 reached 3,406,435 with no new dependency: about 14 KB of its own code for the shorter list of direct messages, its setting and the checked video connection.
The budget moved to 3,600,000 in that pull request.
The joined branch for 0.176 reached 3,632,066 with no new dependency.
The largest single part measured is the list of Spaces that follows a person with the profile copy: 3,593,017 in its own branch, against 3,562,284 for the calls branch from the same base.
The budget moved to 3,800,000 in that pull request.
Raising it is a decision, made in the same pull request as the growth with the reason in its body, like the server's binary budget (36 MiB since 2026-12-23, see docs/dependencies.md).
Run it locally after `flutter build web --release` in `client/packages/app`.

### Android builds download from Google's Maven Central mirror first

Maven Central and the Gradle plugin portal answer GitHub's shared runner addresses with 429 Too Many Requests often enough that android builds failed on dependency downloads, before any of our code built (three times on 2026-11-18 alone).
The setup-java Gradle cache does not break that loop by itself, because it is saved only after a job succeeds.
`.github/actions/gradle-mirror` installs an init script in `~/.gradle/init.d` that puts `maven-central.storage-download.googleapis.com` first in every build's repositories, Flutter's own included `flutter_tools/gradle` build too, and raises Gradle's download retries to 8 with a 2 s backoff.
The mirror skips plugin markers (except `org.jetbrains.kotlin.android`, whose copy matches Central's and the pin, so the plugin portal is never asked for it) and Google's own groups (`com.android`, `androidx`, `com.google.android`, `com.google.firebase`, `com.google.gms`, `com.google.mlkit`), because those differ from Central's copies and dependency verification pins the originals.
A build whose settings declare no plugin repositories gets the plugin portal back after the mirror, and a build that fails on project repositories (flutter_tools sets `FAIL_ON_PROJECT_REPOS`) keeps its settings list.
Checked from an empty Gradle home: the release runtime classpath resolves with verification on, with about 1,200 downloads through the mirror and 14 left on Central.

### Native build hooks are cached, and explain their own failures

Every job that runs `flutter build` or `flutter test` (here, in `client-macos-ci`, `client-windows-ci`, `client-ios-ci`, `desktop-clients`, `main-builds`, `release` and `flatpak-ci`) uses two composite actions.
`native-hooks-cache` caches `client/.dart_tool/hooks_runner/shared`, where sqlite3's build hook downloads the sqlite3mc binary (`shared/sqlite3/build/download-<hash>`).
The key is the runner OS and arch plus `hashFiles('client/pubspec.lock', 'client/pubspec.yaml')`: the lockfile pins the sqlite3 version and so the sqlite3mc release, and `pubspec.yaml` carries the `source: sqlite3mc` user define.
Only `shared` is cached because the per-hook directories beside it embed absolute pub-cache paths and are cheap to rebuild.
With `shared` restored and no network, the hook finishes and the tests pass, which is how this was checked locally.

The action also fetches the libraries itself, before the build, with `fetch_sqlite.py`.
The hook downloads once and fails the job when a file arrives damaged, so the script tries each one up to three times and keeps only a file whose hash matches the list in the pinned package.
The hook hashes the file again before using it, and a file that only ever arrived with a wrong hash fails the step.
A download that fails all three times only warns, and the hook tries for itself.
The web build links none of these libraries, so it passes `sqlite: 'false'`.
It runs with the cache off too, and resolves the workspace (`flutter pub get --enforce-lockfile`) to find that list, so the action has to come after the Flutter setup.
No build or test run is retried.

Before this, nothing cached it, so an upstream hiccup failed an unrelated PR with only `Building assets for package:sqlite3 failed` (seen on #1501).
`native-hooks-diagnose` runs as an `if: failure()` step after the build.
Flutter does not keep a failed hook's stderr (`stderr.txt` is empty), so the action finds every hook directory with an `input.json` and no `output.json` and re-runs the command recorded in its `stdout.txt`, printing the real cause.

`media_kit_libs_linux` has the same shape: its CMake downloads mimalloc at configure time, before any hook, into `build/linux/x64/release/mimalloc-*.tar.gz`.
`native-hooks-cache` caches that archive on Linux, keyed on the lockfile (which pins the plugin and so the mimalloc release).
CMake skips the download when the file exists and only MD5-checks what it just downloaded, so a stale entry is not a risk as long as only a successful build saves the cache, which `actions/cache` guarantees.
A failed download leaves an empty archive and the log says only `Integrity check failed`, so `native-hooks-diagnose` reports a missing or empty archive as a failed download.
With both caches restored and no network, a full `flutter build linux --release` succeeds.
The `linux-tarball` composite carries the cache itself, but a composite cannot run a failure step after its caller's, so each job that calls it adds the `native-hooks-diagnose` step.
`release`'s `linux-client` calls the same composite rather than keeping a copy of the build and staging commands.
`scripts/lib/test_flutter_build_jobs_cache_and_diagnose_native_hooks.py` fails on a job that builds or tests Flutter without both.

### Logic tests also run as JavaScript

The `test-chrome` job (`logic tests compiled to javascript (chrome)`) runs `scripts/chrome-tests.sh`, which runs every file named in `client/chrome-tests.txt` under `flutter test --platform chrome` through `scripts/lib/chrome_bundles.py`.
`flutter test --platform chrome` compiles with DDC rather than dart2js, but both make an `int` a JavaScript number, which is what this is for.
JavaScript evaluates integer shifts and 64-bit maths differently from the VM, so a bug can exist only in the web build: web ids once minted a wrong timestamp and the canvas grid key collided (#1540), both found only by running the suite under Chrome by hand.
The list holds 224 files (api, app, design_system, platform, rtc, voice_canvas), chosen by running every candidate that imports no `dart:io`, `dart:ffi`, drift or platform channel and keeping the ones that pass.
A file is opt-in: run `flutter test --platform chrome <file>` first and add it only if it passes.
A logic test kept off the list on purpose goes in `client/chrome-tests-vm-only.txt` with its reason, tab separated: the eleven there need drift's native database, `dart:io`, or desktop-only code (`isDesktopHost` is false on the web), and `scripts/lib/test_chrome_test_lists.py` checks both lists name real files and never the same one.
`canvas_convergence_property_test` runs 10 random seeds as JavaScript instead of the VM's 40, since it was only ever too slow for the 30 second default there, never wrong.

The tool compiles every file it is given in one go, then loads each file in a page of its own, one page at a time, since web tests ignore `--concurrency`.
On a runner a page load cost about six seconds: in one leg's app group on 2026-11-18, 86 s went to the compile and 428 s to loading 73 pages.
So `chrome_bundles.py` writes one bundle per package into its gitignored `test/.chrome_bundles/`, the way the app shards bundle files on the VM, and a package is one page.
Files are split only by state no teardown undoes (real fonts, `PackageInfo` mocks), as on the VM.
A file that cannot share a page loads alone: the VM bundles' reasons, a library-level test annotation (`@TestOn`, `@Timeout` and the like, which only an entrypoint's own library carries), and the files in `scripts/lib/chrome_bundle_lone.txt`.
Three packages run at once, each with `--no-pub`, since the workspace's `pub get` ran a step earlier and concurrent ones would race on its package config.
A failed package reruns its failed bundled files alone: a file that passes alone is a warning naming it, the same rule as the app shards, and `SLIMM_TEST_PER_FILE=1` turns the bundling off here too.
A package's output prints only once it finishes, so when the job fails or is cancelled, its 25 minute limit included, it uploads `client/build/chrome-tests/` (every package's log and json results) as the `chrome-tests-logs` artifact.
`scripts/lib/test_chrome_bundles.py` checks every listed file is bundled once or loads alone, and the retry rules.

Measured locally on the whole list, 2026-11-18: about nine minutes one file at a time, 207 s bundled one package at a time, 94 s three at a time, with the same 1800 tests, and every app file's results matched a per-file run.
Until 2026-11-18 the job ran as two legs, `logic tests under dart2js (chrome 1)` and `(chrome 2)`, each with every other file: a median 11.1 and 10.9 minutes over 12 runs (9.7 to 14.3).
On the first CI run bundled (PR #2422, run 44361882823) the one job took 4.4 minutes, 3.9 of it the test step, with the same 1800 tests passing.
Each package's own time there, compile included: app 232 s, rtc 119, api 75, platform 64, design_system 62, voice_canvas 41; app is the whole critical path, and the other five finish on the other two workers inside it.
Sharding with `flutter test --total-shards` would not help: it splits the tests but still compiles every file in every shard, which is how the two legs took 15 to 24 minutes each until 2026-11-10 and twice hit the 25 minute limit.
The job has no `needs`, so it runs beside the test shards.
It is not in `verify-client-ci`'s `required_checks`.

### The app shards are dealt by measured time

The six `app-N` legs deal `packages/app`'s test files by measured time, not by count: `scripts/lib/client_shards.py deal` puts each file, longest first, on the emptiest shard using the seconds in `scripts/lib/client_durations.json`, and a file missing from it costs a default so a new test is never dropped.
To refresh the durations after the suite changes a lot, run `flutter test --reporter json --concurrency=2 > run.json` in `client/packages/app`, then `python3 scripts/lib/client_shards.py record run.json`.
Record from that plain per-file run, never from a bundled one: the durations are per test file.

### The app shards run bundles, not one isolate per file

About half of a per-file run is loading, not testing: every file is compiled on its own and boots a fresh `flutter_tester`.
So `scripts/lib/client_bundles.py deal` writes gitignored entrypoints under `client/packages/app/test/.bundles/`, one per folder (`test/features/<x>`, `test/<dir>`, or the `test/` root), cut into chunks of about 30 seconds of test time.
Each bundle imports its folder's test files with a prefix and runs each `main` inside a `group` named after the file, so a failure reads `test/features/x/y_test.dart <test name>` and still names its file.
Files that load real fonts share bundles only with each other (`<folder>_fonts_<n>`): a loaded font stays loaded and changes text metrics for every later file, which broke a geometry test in `continuation_marker_test` when it followed `attachment_spoiler_test`.
Files that set `PackageInfo`'s mock values are kept apart the same way (`<folder>_appinfo_<n>`), since nothing resets them: `title_bar_consolidation_test`'s version overflowed `update_chip_test`'s title bar.
The dealer then deals bundles and the files that run alone across the six shards by predicted time.

Some files cannot share an isolate, and those still run alone:

- the snapshot matrix (`test/snapshots/`, `ui_snapshot_*`), which capture mode runs per file;
- a `main` that is not a plain synchronous `void main()`, since a group body cannot be async;
- a top-level `tearDownAll`, process-wide `HttpOverrides`/`IOOverrides` or `Directory.current`, `Platform.script`, a custom test binding, or `matchesGoldenFile`;
- a file that binds a real loopback server: once any earlier file in the isolate starts the test binding, its mock HTTP answers every request with 400;
- the files in `scripts/lib/client_bundle_lone.txt`, each proven to fail only when bundled, with what leaks into it.

`python3 scripts/lib/client_bundles.py verify [features_sync ...]` runs the named bundles (all by default) and then their files one by one, and lists every file whose test names or results differ; `compare per-file.json bundled.json` does the same for two runs already made.
A bundled failure that passes when its file runs alone is a leak between files: add the file to `client_bundle_lone.txt` with the reason, or fix whatever earlier file leaves state behind.
`python3 scripts/lib/client_bundles.py run --concurrency 2` runs the whole app package bundled, for a local gate.
The repository variable `SLIMM_TEST_PER_FILE=1` (or the same environment variable locally) turns bundling off and deals plain files again.

Measured 2026-11-17 on the 32-core dev box, whole app package, `--concurrency=2 --reporter json`, same tree, load about 2: one file per isolate took 1158 s wall and 2531 CPU-s; bundled it took 505 s and 1128 CPU-s, with the same 12620 tests and the same results for every one.
Two of the twelve CI shards run locally the same way went from 111 s to 36 s and from 96 s to 44 s.
A failed shard reruns its failed bundled files alone (`client_bundles.py retry`): a file that passes alone is reported as a warning naming it, and the shard stays green, so a leak a new file brings never turns an unrelated pull request red.
Hand-picked runs (`flutter test <files>`) and the pre-push hook still run files one by one, so a test that passes only because of state an earlier file left behind still fails there.

### Where a pull request's time goes, measured 2026-10-02

Over the last 400 runs (2026-10-01 15:33 to 2026-10-02 01:25 UTC, 399 completed, jobs read with `gh run view --json jobs`):

| What | Median | p90 | Max |
| --- | --- | --- | --- |
| client-ci pull request run, wall clock, successful runs | 44.7 min | - | - |
| An app shard's test step | 11.4 min | 12.3 min | 14.9 min |
| App shard test-step medians, fastest to slowest shard | 10.7 min | - | 12.4 min |
| The `libmpv` apt step in a shard | 1.0 min | 4 to 17 min by shard | 24.9 min |
| `linux build deps` in `linux desktop compiles` | 1.3 min | 20.6 min | 26.7 min |
| The dart2js suite as one job | 20.6 min | 21.1 min | 21.8 min |
| A client-ci job's wait for a runner | 5 to 12 min | 70 to 85 min | - |

The test steps are balanced and fast.
The tail was apt: about 45 shard jobs were cancelled at the 25 minute limit while still inside the `libmpv` step, never inside a test.
So the eight-shard split stays, `libmpv2` (213 packages) replaces `libmpv-dev` (413) in the shards, the apt steps retry and carry their own step timeout, and the shard limit is 30 minutes, twice the slowest observed test step plus setup.
Retrying the same slow mirror still failed four PRs and a release run on 2026-10-06, so the shards' `libmpv` step and the `linux-build-deps` action now go through `scripts/apt-install.sh` (the `apt-install` composite action for a plain step).
It bounds each attempt (4 minutes for `update`, 6 for `install`) and, when the runner's Azure mirror stalls or fails, points the sources at `archive.ubuntu.com` and tries once more.
Around 2026-11-10 jobs on main and on pull requests still stalled with both attempts on Azure: the ubuntu 24.04 image's sources name a mirror list (`mirror+file:/etc/apt/apt-mirrors.txt`) rather than a host, so the rewrite matched nothing, and apt only moves down that list on an error, not on a slow mirror.
The fallback now rewrites the mirror lists the sources name as well, and `scripts/lib/test_apt_install.py` drives both shapes against a fake apt that stalls while it is resolving to Azure.
The deb cache is also saved by its own step right after the install, because the post-job save only runs when the whole job passes, so a job that failed later never seeded it and every retry on a new image downloaded everything again.
`server-binaries` installs nothing from apt: it builds inside the container image's own alpine builder, because Ubuntu's arm64 musl-gcc could not compile jemalloc (server-v0.84.0).
Runner-minutes per client PR, from the same data: the dart2js job 21, eight shards about 104, `other-packages` 6, `linux desktop compiles` 4 to 23, the rest under 6.

Cancellation is already per pull request: every workflow with a `pull_request` trigger groups on `github.ref` and cancels in progress, and none cancels on `main`.
`scripts/lib/test_pr_workflows_cancel_superseded_runs_but_main_never.py` pins both.
24 of 39 client-ci pull request runs in the window were cancelled by a newer push, which is that rule working.
Per-job `startedAt` minus run `createdAt` includes time spent waiting for `needs`, and a job cancelled while queued reports a `startedAt`, so a "wasted minutes" figure computed from it is inflated and is not quoted here.

### The UI snapshot capture is its own leg

`client tests (ui-snapshots-1)` and `(ui-snapshots-2)` each run half of the UI snapshot files in capture mode (`SLIMM_UI_SNAPSHOTS=1`; one leg came to 7 to 10 minutes against a limit of 10), and `client tests (other-packages)` runs every package except app.
Until 2026-11-17 one leg ran both, one after the other.
Over 30 successful pull request runs that leg took a median 10.9 minutes (p90 13.6): 4.8 for the capture and 5.5 for the other packages.
It was the last real job to finish in 21 of those 30 runs, while an app shard took about 5.
Split, each leg should take about 6 minutes, so the longest job becomes the first dart2js leg, at about 11.6.
Both legs are listed first in the matrix, since GitHub tends to start jobs in that order.
The wall clock is still bounded by how many runners the run gets, because the org shares 20 concurrent jobs across all its workflows.
An audit replaying the measured timelines estimated about 14-15 minutes instead of 19.3; that is an estimate, not yet measured.

### Runner labels are pinned

Every `runs-on` and matrix `runner` names `ubuntu-24.04` (or `ubuntu-24.04-arm`), never `ubuntu-latest`.
GitHub moves `ubuntu-latest` to Ubuntu 26 on 2026-10-19, which would change the glibc floor of the Linux tarball and rpm built on the runner and split the amd64 legs from the arm64 ones.
`scripts/lib/test_runners_are_pinned.py` refuses the label in any workflow.
Moving to a new image is a deliberate PR, dispatched against an existing tag first.
Windows jobs run on `windows-2025`, and the same test refuses `windows-latest`.
The same test refuses `macos-latest`: the iOS and macOS jobs run on `xcode-27`, the next section's pin.

### Xcode is pinned

Every iOS and macOS job (`client-ios-ci`, `client-macos-ci`, the two `ios-testflight` jobs and `desktop-clients`' `macos-client`) runs on the `xcode-27` runner label and calls `.github/actions/select-xcode` before Flutter or any Xcode tool runs.
That action is the one place the Xcode version is written down: it runs `scripts/select-xcode.sh`, which points `xcode-select` at `/Applications/Xcode_<version>.app` and fails, naming the Xcodes the image does have, when that path is missing.
It also fails when the selected Xcode's iOS SDK is older than the one App Store Connect accepts, so a pin moved back to an old Xcode stops before a 30 minute build rather than at the store.
Until 2026-11-18 no job chose an Xcode, and every build took the `macos-latest` default, Xcode 26.6 with the iOS 26.5 SDK.
Every TestFlight upload then came back with ITMS-90725 ("Starting April 2027, iOS and iPadOS apps must be built with the iOS 27 SDK or later"), as a warning in the altool output and an App Store Connect email per build.
GitHub organises its macOS images by Xcode major since Xcode 27 (`xcode-27`, generally available 2026-10-15, on macOS 27, arm64 only); `macos-26` and `macos-latest` carry only Xcode 26.
The pin is 27.2 (27B52), the newest release on the image; the image also carries 27.0, 27.1 (its default) and, from its next update, a 27.3 beta, and App Store Connect refuses a submission built with a beta.
A newer Xcode is a deliberate PR: change the version in the action, and the label with it when the major moves; `scripts/lib/test_xcode_is_pinned.py` fails when a macOS job is on another label, never selects the pin, or builds before selecting it.
Xcode 27 refuses a deployment target below iOS 15 or macOS 12.
The iOS targets were already at 15.0; the macOS project moved from 10.15 to 12.0, the same edit Flutter 3.47's own migration had been making to the working copy at every `flutter build macos`.
Every macOS job gets at least 45 minutes and the two TestFlight jobs 60, two to three times the slowest recent successful run as [ci.md](ci.md#job-timeouts) sizes them; four of the five had been at 30.
On macos-26 the slowest recent runs were 10.4 minutes for the nightly debug build (each failed only at its last step, the self-update test), 12.6 for `desktop-clients`' macOS tester build and 20.8 for a TestFlight build, and the upload's two retries can add about two minutes of waiting.
The first xcode-27 runs came in near the macos-26 spread (the debug build 11.5 minutes against 4.2 to 10.4, the iOS release device build 6.4 minutes against 4.4 to 6.6), but that is one run each on an image that swings about 2.5x, and the tester build runs only on a release, so it has no xcode-27 run yet.
`scripts/lib/test_xcode_is_pinned.py` fails on a macOS job allowed under 45 minutes.

### Goldens are not a separate job

Golden-file assertions (`matchesGoldenFile`) live inside each package's ordinary `flutter test` suite, not in a job of their own.
Golden PNGs are sensitive to the exact Flutter engine and Skia build and to font rendering, so goldens are generated and verified on the same `stable` channel on `ubuntu-24.04`.
If goldens start flaking across runs, pin an exact Flutter version in the workflow instead of floating on `stable`, and regenerate the goldens with `flutter test --update-goldens` on that same pinned version so both sides render identically.

design_system's two golden-bearing suites (`golden_matrix_test.dart`, `presence_desaturation_test.dart`) gate their pixel comparisons behind the compile-time flag `--dart-define=SLIMM_GOLDENS=true`, checked with `const bool.fromEnvironment('SLIMM_GOLDENS')`.
Nothing generated that flag's references on a contributor's own machine: doing so would diff against a Skia and font build CI does not use, which is a permanently red build in the making rather than a real gate.
The `every other workspace package` step in `client-ci`'s `client tests (other-packages)` shard passes the flag itself, but only when `client/packages/design_system/test/goldens/` already holds PNGs; with the directory empty or absent it runs the same suites with the flag off, exactly as before this existed.
That makes the reference images, not a second workflow edit, the only thing standing between here and a real pixel gate: `update-golden-references` (workflow_dispatch only, so it never runs on a push or pull request) builds on the identical channel, Flutter version and runner as the test job, runs `flutter test --update-goldens --dart-define=SLIMM_GOLDENS=true` inside `design_system`, and uploads the resulting `goldens/` directory as a build artifact.
A human downloads that artifact and commits its PNGs into `client/packages/design_system/test/goldens/`; the very next `client-ci` run finds them and starts diffing, with no further edit to this workflow.
The same job is how a deliberate design change gets new references later: run it again, review the diff, commit the replacement PNGs.
Until the first references are committed the pixel comparison is off, and the step says so with a `pixel goldens are off` warning for each package, so the gap shows on every run instead of only here.

voice_canvas follows the same rule for its painter scenes (`test/visual/`, whose `renderVisualScene` compares against `test/goldens/` under the same flag): the step passes the flag once `client/packages/voice_canvas/test/goldens/` holds PNGs, and `update-golden-references` writes that directory too.

### The iOS unit-test job, and why it is its own workflow

The CallKit synchronous-report invariant is a real termination risk, not a style rule.
iOS kills an app that takes a VoIP push without reporting a call before the handler returns, and repeat offences cost it VoIP push entirely.
That makes it worth a macOS runner of its own, because the ubuntu job runs Dart tests and cannot compile a line of Swift.
The wiring XCTest cannot see (no early exit before the report, the PushKit callback only calls the handler, `AppDelegate` constructs the registrar at launch, `voip` declared exactly then) is read from the Swift source by `scripts/lib/test_ios_voip_invariant.py` in the `hygiene` unittest suite.

The XCTest run is simulator only, so it needs no signing identity and no secrets: it compiles the Swift and runs XCTest, it does not produce a shippable build.
The signed device build stays in the release workflow.

Its Flutter SDK and pub caches are restored and saved as ordinary steps, not by `subosito/flutter-action`'s own `cache: true`.
That option saves in a post step, and a post step has no timeout.
On 2026-12-21 the repository's caches were over GitHub's 10 GB limit, the macOS SDK entry had been evicted, and the post step's upload of a fresh one stalled until the job's 75 minute limit, four runs in a row, each after the tests had passed.
Client 0.157.1's release waited on it.
The action now only names the caches (`dry-run: true`), and each save has a ten minute timeout and cannot fail the job.
The SDK itself is no longer cached at all.
Its macOS entry is 2.1 GB, more than a fifth of the repository's cache limit, and setting up Flutter without it took 67 seconds against about 75 with it, so it only pushed other caches out.

### The registration and release-configuration checks, and why PR #292 needed both

Client 0.21.2 shipped a category on a private engine class from `ClipboardPasteBridge.m`, an undefined-symbol link error.
`ios unit tests` passed, because it links a Debug, simulator build; `build ipa` failed, because only a Release, device archive takes the same linking path the App Store review needs.
Separately, a new Swift file left out of `project.pbxproj`'s Sources build phase is skipped by `xcodebuild` with no error at all, so no test on either side can see it: not the native build (nothing failed) and not the Dart suite (it passes against a method channel that would have no handler).

Two checks close this, at very different costs.
`pbxproj-registration` is a grep over `project.pbxproj` with no Xcode involved, so it runs on `ubuntu-24.04` unconditionally, ahead of the macOS jobs.
The `ios-unit-tests` job gained a second build step, `flutter build ios --release --no-codesign`: a real, unsigned, device-target Release build, which is what takes the same linking path `build ipa` does.
That step is narrowed to the `changes` job's `native` path filter rather than "main is never trusted on a filter alone": unlike the XCTest job, a linking failure can only come from a native source file, `project.pbxproj`, a dependency version, or the workflow's own steps, since Dart code takes no part in native linking.
`ios sources are registered` is in `verify-client-ci`'s `required_checks` and `ios unit tests` in `verify-client-ios`'s, since each can fail with the other green.
It stays a step rather than a parallel job, which would save its median 5.1 minutes of wall clock: GitHub's macOS arm64 runners are short of capacity, and a queued job they cannot place is cancelled with "The job was not acquired by Runner of type hosted even after multiple attempts" (the client 0.131.1 release pull request's XCTest job on 2026-11-18, and the parallel build job tried on #2422).
A second macOS job per run is a second way for that to fail a release.

It lives in `client-ios-ci.yml` rather than beside the Dart job because it is the expensive one by an order of magnitude: 14 minutes against 5, measured across recent runs, which made `client-ci` a median of 11 minutes when the Dart half finishes in a third of that.
A GitHub workflow cannot path-filter one job, so the split is what lets it be gated on the paths that can actually change its answer: the iOS project, the plugins carrying CallKit and WebRTC, `data/` (its encrypted database compiles native sqlite code, and a change there once shipped an iOS launch failure with no iOS job run), and the dependency set, which is how a Dart-side change reaches an Xcode build.
A push to `main` uses that filter, since it gates nothing except a release, and the release commit always matches it: release-please bumps `client/packages/app/pubspec.yaml`, which is in the filter.
Since 2026-11-18 a pull request uses a narrower one, only what reaches Xcode natively: any package's `ios/`, `darwin/` or `hook/`, every pubspec, the lockfile, the workflow and its actions.
A Dart-only change in `rtc/`, `platform/` or `data/` compiles on every other platform's job first, and still runs this on `main` and on its release commit before anything publishes; what moved is only when it runs, never whether.
There is no CocoaPods cache: the plugin tree is SPM-only and the app tracks no Podfile.

`flutter build ios --simulator --no-codesign --config-only` runs first because xcodebuild needs the generated Flutter config and the plugin registrant to exist before the project will open.
`--config-only` writes them and resolves the Swift packages without compiling anything, so `xcodebuild build-for-testing` is the only simulator build.
Until 2026-11-17 this step was a full `flutter build ios --simulator`, which built the app into `build/ios`, and `xcodebuild test` then built it again in its own DerivedData, about 3.8 minutes more.
The extension check reads `BroadcastExtension.appex`, `ShareExtension.appex` and `CallActivity.appex` from that DerivedData once the build is done; it checks every copy it finds, the embedded one included.

The build and the run are separate steps, `build-for-testing` and then `test-without-building` with `-parallel-testing-enabled NO`: the scheme marks `RunnerTests` parallelizable, and xcodebuild would clone and boot more simulators for a suite that runs in seconds.
The run reads the `.xctestrun` file the build wrote rather than the workspace, since opening the workspace again (about 55 pod targets and the Swift package graph) took 0.8 to 2.5 minutes before the first test.
The simulator boots in a step of its own just before the run, which also means xcodebuild, finding it already booted, leaves it running instead of waiting for it to shut down.
Measured 2026-11-18 on a slow runner (the same image swings about 2.5x between runs, and every phase scales with it): before, 255 s passed between the build finishing and the tests finishing, and another 91 s after "Test Succeeded" while xcodebuild shut its simulators down; after, the tests took 1.3 to 1.6 minutes.
Booting in the background does not pay on these 3-core runners, since the boot slows whatever runs beside it by about as much as it would save: from the job's second step, the Flutter cache restore beside it downloaded at 11 to 12 MB/s against the 64 to 68 MB/s the pub cache got once the boot was done, and during `--config-only` the step took 8.75 minutes instead of about 3.5.
A booted simulator also keeps its own daemons busy (`diagnosticd`, `ApplePushService`, `SpringBoard`: about seven CPU-minutes over one 15 minute job), so it is shut down (13 s) before the release device build: that build's Xcode phase took 421 s with it left running and 321 s with it shut down, one run each, so that is a hint more than a measurement.
The shutdown is best-effort, since simctl exits 149 for a device that is no longer booted and a cleanup step must not turn a required check red.
The xcodebuild steps pipe only stdout through xcpretty, which drops every line it does not recognize, `Testing failed:` among them.
The script shuts the simulator down when it ends: on 2026-12-31 three jobs whose steps had all passed stayed at "Complete job" until their time limit, where a good run ends the simulator's leftover processes.

`run xctest` is `scripts/ios-xctest.sh`: it stops a run in which no test has started after 14 minutes (a healthy one is usually silent for 5 to 7 while the app launches, and has been for 11.5) or which prints nothing for 3 minutes after that, then shuts down, erases and boots the simulator and tries once more with the same limits, also on exit 70, so a hang costs about 32 minutes against the step's 40; a failing test is never run twice.
Every `simctl` call there has its own limit, since an unbounded shutdown once hung a green job for an hour, and `scripts/lib/test_ios_xctest_retry.py` runs it against fake tools.
A job that dies with "the hosted runner lost communication with the server" is not a test failure and no step can catch it: rerun the failed job, and dispatch `release.yml` again if `verify-client-ci` already failed on it.
Stderr, where `xcodebuild: error:` goes, reaches the log directly, and a failed step prints the last 200 lines of the raw output it saved; `scripts/lib/test_xcode_ci_steps.py` runs both steps against fake tools to hold that.
`build-for-testing` prints Xcode's build timing summary, where the Flutter build script (the Dart compile, 70 to 95 s of silence on a slow runner) and the Swift compile lead.
It passes `-clonedSourcePackagesDirPath ../build/ios/SourcePackages`, where `--config-only` resolved the Swift packages: without it xcodebuild cloned every package again into its own DerivedData, about 80 s.
It also turns off the index store (`COMPILER_INDEX_STORE_ENABLE=NO`), which nothing on CI reads.

Measured on #2422's runs, 2026-11-18, in minutes, against the 30 runs before it:

| | before | after |
| --- | --- | --- |
| build plus boot plus tests (the old `run xctest` step) | median 10.8, 4.2 to 24.6 | 4.3, 7.0 and 9.0 with the final steps; 7.9 to 8.3 on slow runners with earlier ones |
| release device build | median 5.1 | 2.7, 3.4 and 7.0 |
| whole job, native change | no run since #2419; 17.1 and 19.8 without the release build, so an estimated 22 to 25 | 9.5, 14.0 and 21.1 |

On the fastest runner the test part is unchanged (4.2 against 4.3): what this saves is the slow runner's simulator work, and what it cannot touch is the runner's speed, the Flutter cache restore and the Swift package fetch, which together moved the whole job by more than every change here.
The tests themselves take 20 s; launching the Flutter app they are hosted in takes most of the rest of that step.

The simulator is chosen from what the runner actually has rather than by name.
A hardcoded `iPhone 16` broke the first time this ran, and it would break again silently every time GitHub rolls the image forward.

`schema/openapi.yaml` is in the path filter even though it is not Dart, for the same reason `server-ci` watches it: a client test reads it.
`packages/api`'s `schema_coverage_test.dart` fails when a route is documented with no `SlimmApi` call behind it, so a schema-only change can break this workflow while never triggering it.
That is not hypothetical - #675 documented `bulkDeleteMessages`, touched no `client/` file, and landed a red `api` package on main that no PR check had run.

## schema-ci

### OpenAPI 3.0 `nullable` in a 3.1 schema

`schema/openapi.yaml` declares OpenAPI 3.1 but writes nullable fields with the 3.0 `nullable: true` keyword beside a `type`, at about thirty sites.
oasdiff cannot read a 3.1 `type: [x, "null"]` union and reports the conversion as the property losing nullability, which fails the additive-only gate on a request property, and redocly rejects carrying both forms at once.
JSON Schema 2020-12 has no `nullable` keyword, so the response contract test (`tests/it_infra/response_contract/openapi.rs`) rewrites each `nullable: true` into the union when it loads the schema; without that, a documented-nullable field holding null would fail validation (issue 2089).

## hygiene

### The shell, which nothing checked until 2026-09-11

22 workflow files, roughly 84 inline `run:` blocks and 17 shell scripts orchestrate every build, release and deploy this project has, and no linter looked at any of it.
That is the layer a mistake is most expensive in: a bad `${{ }}` expression, a `needs:` naming a job that does not exist, or an invalid key is a runtime failure on `main`, after the merge, rather than a red check on the pull request.

`actionlint` is the workflow half, pinned by image digest.
It also runs `shellcheck` over the inline `run:` blocks, so the two steps here cover the same language from both ends.
It found eight things when it was first run, all minor - unquoted `${PIPESTATUS[0]}`, unused `i` in four retry loops, two `ls | head` pipelines and one deliberately word-split variable - and all eight were fixed in the change that added it, so it lands green.
The word-split one is worth naming since it was in `release.yml`: `refs` became an array, which produces an argv identical to the old unquoted expansion for digest strings and cannot break on one containing a space.

`shellcheck` is the standalone-script half, run over every tracked `*.sh` plus every extensionless tracked file whose first line is a `sh` or `bash` shebang (the tarball's `packaging/linux/slim-m` launcher), and pinned by image digest for a reason worth recording: this gate failed on the very pull request that added it.
It was written against the runner's preinstalled shellcheck, and verified locally against the image tagged `stable`.
Those are different programs - the runner ships 0.10.0, `stable` is 0.11.0, and 0.11.0 no longer reports the `SC2015` that 0.10.0 does - so "clean locally" and "clean in CI" were answering about different versions.
A gate that disagrees with itself depending on where it runs is worse than no gate, so both linters here are pinned by digest.
The three `SC2015` sites it did find (`[[ -n "$PID" ]] && kill "$PID" || true` in two cleanup traps) are now plain `if` blocks, which reads better anyway, and every tracked script is clean under both versions.

### The e2e harness's own unit tests

`scripts/lib/test_*.py` covers the harness's scenario logic (the read-state and sync assertions, the settings assertions) against stubs, with no server and no browser.
`e2e.yml` runs the `test_e2e_*.py` part of the same discovery, but only at night and on path-matching PRs, and only as an advisory check; this is the unconditional `pull_request` gate on it, so a regression in the harness itself fails a PR rather than a nightly run nobody is watching.

Four optional dependencies decide whether some of those tests run at all: `numpy` (the canvas alignment detector), `websockets` (the load-test listener pool), `rpmdev-vercmp` (the only proof that the Python port of rpm's version compare behind the COPR snapshot Release equals real rpm) and `g++` (it compiles the Windows runner's pure logic, which cannot run on Windows here).
A test that needs one skips when it is missing, which is right on a laptop and invisible on a runner.
The `hygiene` job installs the first two as pinned wheels and relies on the runner's own `g++`, and `scripts/check-rpm-ordering.sh` runs the COPR tests in the `fedora:44` image the COPR jobs use, because `rpmdev-vercmp` is not packaged for Ubuntu.
Both name what they provide in `SLIMM_REQUIRE_TEST_DEPS`, and `test_required_test_dependencies_are_present.py` fails when a named dependency is absent, so a dropped install step turns red instead of skipping.

### iOS purpose strings

App Store review rejects a binary whose linked SDKs reference a sensitive API without a purpose string, and it does it asynchronously.
altool uploads, the job goes green, and the rejection arrives by email some minutes later.
This gate turns that into a red PR instead.

### The iOS broadcast extension is wired up

Every piece of the screen-share broadcast extension (the Xcode target, its App Group, its Info.plist entries, its embedding in the app bundle) fails silently at runtime when wrong: the button does nothing, or the broadcast starts and sends no frames.
This step checks the identifiers agree with each other across `project.pbxproj` and both Info.plists rather than merely that each file exists, since that is exactly how this shipped broken once already.

### The iOS share extension is wired up

slim-m appears in the iPhone share sheet only if a chain of pieces all agree, and every break is silent on a phone: the extension target, its embedding in the app, its own bundle id and provisioning profile, the App Group it copies shared files into, the URL scheme it opens the app with, and the channel the app answers on for Dart.
`scripts/lib/test_ios_share_extension_wired.py` parses `project.pbxproj` with `scripts/lib/pbxproj_parse.py` (no Xcode and no plutil on a Linux runner) and compares those pieces with each other, the way the broadcast check does with text.
It runs with the other `scripts/lib` tests, so it needs no step of its own.
What it cannot prove is that the extension compiles or that iOS offers it; `client-ios-ci` builds it, and a TestFlight build on a real iPhone is the only proof of the share sheet itself.

### Orientation is locked on phones only

Phones are locked to portrait and tablets are free to rotate, on both platforms, and the two halves fail in opposite directions if either is quietly edited.
This step reads the iOS orientation arrays, the two Android `bools.xml` overrides, and the Kotlin code that applies the lock, and fails if any of the four no longer agrees with the others.
The one exception is full screen call video (decision 0058): the iPhone array may list landscape as a ceiling only while `AppDelegate.swift` still defaults to portrait and `fullscreen_video_overlay.dart` is the only Dart code that asks for landscape, and the step fails otherwise.
It also fails if the web manifest sets an orientation: an installed web app cannot tell a phone from a desktop, so a lock there would lock every desktop install too.

### No emoji in UI source

Emoji are user content (reactions), never interface chrome; chrome uses Lucide icons.
The gate is `scripts/check-no-emoji.sh`, tested by `scripts/lib/test_check_no_emoji.py`.
It fails on any `Extended_Pictographic` codepoint, the regional-indicator flags, and the variation selector and zero-width joiner, except the copyright and registered signs, which are plain text here.
A grep error is a failure, never a pass, because a scan that could not run proves nothing.
It matches text sources only and passes `--binary-files=without-match`, so a compiled artifact that happens to contain those bytes cannot trip it.

### SPDX headers on Rust source

Every file under `crates/` needs an `SPDX-License-Identifier` header on its first line; this step fails and names the file otherwise.
the pre-trim CLAUDE.md's own contribution rule says "a CI gate checks the Rust ones," and `find crates -name '*.rs'` is that scope exactly, not a gap - widening it to the Dart, Swift and Kotlin sources that also lack headers is a separate, smaller decision nobody has made yet.

### The file-size budget

`scripts/check-file-budget.sh` enforces the rule in `CLAUDE.md`: 300 lines soft, 500 lines hard.
It warns at 300 and past 500, and fails only more than 60 lines past 500 (or past an allowlisted file's own ceiling), because 300 is the review budget rather than a limit and a file a few lines over 500 wants a split card, not a split in the middle of a feature (owner, 2026-10-13).
When this was written 64 files were over 300 and 14 were over 500.

The check runs over hand-authored source only, from `git ls-files`, so nothing untracked or ignored is counted: `.rs`, `.dart`, `.py`, `.sh`, `.swift`, `.kt`, `.kts`, `.js`, `.mjs`, `.ts`, `.tsx`, `.go`, `.css`, `.sql`, `.yml`, `.yaml`, `.toml`, `.cc`, `.cpp`, `.h`, `.gradle`.
Generated Dart (`.g.dart`, `.freezed.dart`, the protobuf suffixes), the committed `.sqlx/` cache, the vendored `node_modules/` and `schema/openapi.yaml` are excluded, because their size is nobody's decision here.
The schema is the wire contract, already guarded by the router contract test and the additive-only breaking-change gate, and it had its own allowlist line that nearly every server PR edited, so any two of them conflicted.
Markdown is excluded too, deliberately: the budget is a code-review budget, and prose is not reviewed by the line.
Including it would put this file, `CLAUDE.md` and most of `docs/` over the hard limit on day one, which would make the gate noise rather than a gate.

The files already past 500 are listed in `scripts/file-budget-allow.txt` with the line count they were listed at and a one-line reason.
That number is the point.
The exhaustive-match file `ws/frames.rs` keeps its ceiling in steps of 50 so two PRs that each add one variant do not both rewrite the same number.
The gate treats it as that file's own ceiling, so a listed file may shrink and may not grow, and raising a number is a visible line in a diff somebody has to justify.
An entry whose file has dropped back under 500, or which no longer names a checked file, is an error rather than a silent no-op, so the list cannot rot the way a plain exemption list would.

Nothing in that list is a judgement that the file is acceptable.
The two worst are production code, not tests: `store/sessions.rs` at 815 lines carries tokens, refresh rotation, ws tickets and account deletion together, and `push.rs` at 600 carries envelope sealing, the relay client and fan-out triggering.
Splitting them is real work with real regression risk and does not belong in the change that introduces the gate.
`schema/openapi.yaml` is the one that will most likely stay: one OpenAPI document split across `$ref` files would give `tests/it_infra/openapi_contract.rs` two sources to reconcile.
`release.yml` left the list when the steps of `linux-client`, `android-client`, `ios-testflight` and the COPR submit moved into the `release-*` composite actions.

### The test-pattern ratchet

`scripts/check-test-patterns.py` stops the app tests gaining `find.byType` (a `find.byWidgetPredicate` that is only a type test counts as one) or `pumpAndSettle`.
A type finder pins a widget's name and `pumpAndSettle` waits out an animation that never settles instead of failing on it, so neither is banned, but no file may hold more than the count listed for it in `scripts/test-pattern-allow.txt` (zero when unlisted).
Prefer `expectSettled`, `waitUntil` (`test/support/async_wait.dart`) and the geometry helpers (`test/support/geometry.dart`).
For model state outside a widget test, `pollUntil` (`slimm_test_support`) waits in real time and fails with a reason, instead of a guessed `Future.delayed` or a deadline loop that gives up silently.
`python3 scripts/check-test-patterns.py --update` lowers the ceilings after a cleanup and never raises one.

### The comment cap

`scripts/check-comment-cap.sh` enforces the other half of the same `CLAUDE.md` rule: a plain `//` or `#` comment never exceeds one line.
It ratchets rather than merely allows: a file may not gain a new run past its listed count, and the pre-existing ones are frozen at the count they were found at in `scripts/comment-cap-allow.txt`, the same shape as the file-size allowlist above.
Doc comments (`///`, `//!`, `/**`) are exempt everywhere.
Scope is Dart, Rust, Python, shell, YAML (inline workflow `run:` blocks included), TOML, and the native and web sources: Swift, Kotlin, C, C++, Objective-C, TypeScript and JavaScript.
Generated files (`generated_plugin_registrant.*`, `GeneratedPluginRegistrant.swift`), the vendored wayland-scanner output and the source of the crates in `vendor/` are skipped.
Shell, YAML and TOML only have `#` comments, and a `#` block is also how such a file documents itself, so the leading block at the top of the file is a header and never counts as a run.
That covers the shebang, the SPDX line, a description and the blank lines between them, up to the first line of real content.
Any run after that point counts like it does in every other language, and `//` and `/* */` are not read as comments in these file types.
Python reads `#` comments only too, with no header exemption.
Every other language has no `#` comments, so a stacked Rust `#[attr]` or a C `#include` is never counted as a run.

### The error-surface gate

`scripts/check-error-surface.py` fails a PR that shows a failure caught from the server in a SnackBar.
The nine-specialist audit (2026-07-29) replaced 27 vanishing SnackBars with a persistent `AppErrorState`, on the grounds that a failure which disappears on its own is a failure nobody saw.
A later copy pass found three of them back: the channel overwrites screen, avatar upload and removal, and the blocked-row unblock each caught their own `ApiException` and showed it with a SnackBar, beside a sibling row doing it properly.
Nothing gated that, and [decision 0018](decisions/0018-confirmation-toasts-and-why-errors-never-are.md) records the rule.

The distinction is not "is there a SnackBar", which `run_guarded.dart`'s own doc comment already draws.
A surface that has already closed by the time its request answers, such as a popover dismissed on tap, has nowhere to put an inline state, so it reports through `showMenuFailure` or `showMenuOutcome` (`widgets/menu_outcome.dart`): an error toast that stays until dismissed.
Every such call site reaches it through `runGuarded`'s returned sentence and never catches `ApiException` itself.
So the gate looks for the narrower shape: a widget that catches an API exception directly and hands the message to `ScaffoldMessenger`, `SnackBar(`, `showMenuFailure(` or `showMenuOutcome(` instead of `GuardedActionState` or `AppErrorState`.

It reads the catch blocks straight out of each tracked `.dart` file under `client/packages/app/lib/` rather than keeping a list of what to check, so there is nothing to fall out of date.
Each of these shapes was added after a real file or a planted violation showed the gate reporting zero offenders:

- An `on (api.)?<Something>Exception` block, with `catch (e)` optional, because `on api.ApiException { ... }` is valid Dart and an earlier pattern that required the word `catch` never saw it.
  The prefix is optional too, since roughly a fifth of the package imports the api library unaliased, and a planted `on ApiException catch (e) { showAppSnackbar(...); }` (the helper's name then) passed silently.
  The exception names are read from the sealed hierarchy in `exceptions.dart`, so a subtype added there is covered with nothing to update here.
  The scope stays that hierarchy: `PlatformException`, `MissingPluginException` and `ClipboardImageReadException` are out, because the gate is about a failure caught from the server.
- A bare `catch (e) { ... }`, added when three file-picker-open failures (the emoji upload card, the avatar section, the composer) carried this shape.
  A native picker throwing is not an `ApiException`, so the narrower pattern could never see it, and the two patterns cannot overlap.
- A Future's own `.catchError((e) { ... })`, which this codebase already uses for the swallow-and-log case (`sync_controller.dart`, `providers.dart`).
  It carried no pattern until an adversarial review planted one in a tracked file.
  A callback that is a named function reference rather than an inline literal is accepted, for the reason given under the blind spots below.
- A `runGuarded` result handed to `showMenuFailure` or `showMenuOutcome` in the same function (`guarded_snackbars`).
  `runGuarded` does the catching itself, so `final failure = await runGuarded(...); showMenuFailure(context, failure)` has no `catch` in the caller, and the member pane's bulk timeout and bulk remove, the row menu's remove and the profile's eject all shipped that way.

`SHOWS_SNACKBAR` matches the two closed-menu helpers as well as the raw `ScaffoldMessenger` and `SnackBar(`.
At first it matched none of the real calls, because every site called the shared helper (`showAppSnackbar` then), so the gate reported zero offenders whether or not one existed (confirmed by mutating a fixed site back to its old shape).

A `/* ... */` block comment is blanked out before any of this runs, string-aware so a quoted `'/*'` such as the `blockComment` tuple in `message_code_langs.dart` is left alone.
The scan that finds where a catch block ends reads "the next line starting with `}` at or above this indent", and a block comment can contain a stray `}` at column zero.
Planting a real violation behind such a comment made the gate report zero offenders.

`EXCEPTIONS` and `GUARDED_EXCEPTIONS` are short named allowlists, each entry with its one-line reason, and `EXCEPTIONS` starts empty on purpose.
`GUARDED_EXCEPTIONS` is keyed by function name so an edit above a site does not un-allow it.
Add an entry only for a surface that has gone by the time the request answers, never to silence a regression.

Two blind spots are accepted rather than chased:

- The composer's picker failure runs through `attachment_picker.dart`'s shared `runAttachmentPick`, whose catch block calls back a plain `onPickerFailed()` instead of naming a toast helper.
  A regex reading one function at a time cannot see across that, so `composer_affordances_test.dart` guards the site, mutation-tested.
- A multi-line string literal (`'''...'''`) whose own content has a bare `}` at column zero defeats the same body-boundary scan.
  Closing it needs a real Dart string tokenizer, for a shape nothing writes inside a catch block today.

### The MediaQuery scope gate

`scripts/check-media-query-scope.py` fails a PR that adds an unscoped `MediaQuery.of(context)` or `maybeOf` to a tracked `client/**/*.dart` file.
The convention, set by `design_system`'s `sheet.dart` and `menu.dart` and followed in 20+ `app` files, is the scoped accessors: `MediaQuery.sizeOf`, `viewInsetsOf`, `textScalerOf` and the rest.
`MediaQuery.of` subscribes the calling element to every field on `MediaQueryData`, so a widget that only cares about the keyboard inset still rebuilds on a text-scale or brightness change.

A 2026-08 audit found a dozen keyboard-avoidance call sites copy-pasted with the unscoped form, with `threads_sheet.dart` using both forms about a hundred lines apart.
That made it copy-paste drift and not a choice, so the gate reads each file's own text rather than keeping a list, as the error-surface gate does.
Comments and string literals are stripped first (`dart_source`, shared with that gate), so a doc comment that mentions `MediaQuery.of(` is never read as a call site.

`scripts/media-query-of-allow.txt` lists the rare call sites that need the whole `MediaQueryData`, usually to `copyWith` one field on top of the ambient value.
Each entry is a ceiling on how many unscoped calls the file may hold, the ratchet shape `check-comment-cap.sh` uses, and not a line number, which drifts with every edit above it.
Listing a file used to exempt the whole of it, so a second unrelated unscoped call in an already-listed file was never flagged.

### The ref-after-await gate

`scripts/check-ref-after-await.py` fails a PR that adds a `ref.<member>` or `setState(` after an `await` in a widget function with no `mounted` check in between.
A sheet, menu or row that is dismissed while its request is in flight is unmounted when the request answers, and `WidgetRef` and `setState` both throw then, so the redirect, the invalidate or the local store write that was meant to follow is skipped.
The fix is to take a `ProviderContainer` (`ProviderScope.containerOf(context, listen: false)`) or the notifiers needed before the first await and use those afterwards, or to check `mounted` first.

The gate reads each tracked widget file under `client/packages/app/lib` with comments and strings stripped (`dart_source`), and follows each function body on its own.
An await counts once its statement ends, so `await ref.read(x)` is clean; a `mounted` token clears it, and a block that ends in `return` or `throw` leaves the state as it found it.
Provider files (`providers/`, `sync/`, `push/`) are out of scope, since their `ref` has its own lifetime.
A helper that guards with its own predicate, such as `dropped()`, is not recognised and sits in the allowlist.
An entry that lists more than its file now holds also fails, so the list cannot go stale.

`scripts/ref-after-await-allow.txt` lists the files that still hold a use, each as a ceiling count that only goes down, the same ratchet shape as the MediaQuery gate.

### The native launch screens follow the splash surface

`scripts/lib/test_launch_screen_color_drift.py` fails when a pre-Flutter launch surface drifts from the colour the startup splash paints.
It reads that token from the splash `Scaffold`'s `backgroundColor` in `startup_screen.dart` (comments stripped with `dart_source.py`), today `surfaceRaised` (`#FFFFFF` light, `#1F2226` dark), and its values from `client/packages/design_system/lib/src/app_tokens.dart`.
Each launch screen follows the system light or dark setting, as the splash after it does until the stored theme loads.
The values are hand-copied into Android's `colors.xml` (`values` light, `values-night` dark), iOS's `LaunchBackground` colour set (any and dark appearance, which `LaunchScreen.storyboard` paints by name), `web/index.html` (the `theme-color` metas and the page background) and `web/manifest.json`'s `background_color` (one value, so dark), so the launch screen hands off to the splash with no visible step while the engine starts.
None of those files is Dart or read by anything else in the repository, so a retune of the token, or a splash that moves to another surface, would bring that step back on whichever platform was missed, with nothing else able to see it.
The Linux and Windows runners need no copy: both keep the window hidden until Flutter's first frame.

The storyboard also stores its own copy of the named colour as an sRGB float triple, and that check has a one-step tolerance because a storyboard stores an 8-bit channel divided by 255.
`round(x * 255)` recovers every one of the 256 byte values from that exactly (checked, not assumed), so the tolerance is for a hand-typed decimal that only approximates the quotient, such as a truncated `0.090196`.
The Android, colour set and web checks compare the full hex string with no tolerance, so a real drift of any size, down to one channel step, fails there first.

### Commit bodies that crash release-please's parser

`scripts/commit-lint/check-parses.mjs` catches a commit body that crashes release-please's real parser, without failing a PR over a commit subject that is merely not a conventional commit, which under squash-merge is normal and harmless.
release-please reads the squash commit's whole message, not the PR title alone, and parses it with `@conventional-commits/parser`.
The gate pins that package to the version `googleapis/release-please-action`'s pinned commit resolves (release-please 17.3.0, which depends on `^0.4.1` and resolved to 0.4.1 when this was written), with `package-lock.json` holding the exact version and integrity hash so a floating install cannot drift the gate away from the real parser.

The distinction was found by reading the parser's `lib/parser.js`, not by matching error text.
The top-level `message()` production parses its first line as `<summary>`, a strict `type ["(" scope ")"] [!] ":" text` grammar, and throws if that fails.
Every later line is `<body>`, whose footer-detection scan is deliberately forgiving: a candidate footer that does not fully form returns an `Error` value and the scanner treats the line as plain text.
One production has no such fallback: `scope()` throws unconditionally, with nothing above it catching, whenever a `(` is opened and never closed before a newline or another `(`.
That fires from body text at any position, is fatal to the whole parse, and is what silently drops a real commit from the changelog (reproduced against real merged history, PR #443's commit `7eebab8`).

The two kinds of input are checked differently:

- A PR title is checked against the strict top-level grammar, because it occupies that position.
  GitHub composes a squash message as the PR title, then each commit's message as a `* ` bullet, then a deduplicated trailer block (confirmed against `7eebab8` and `58b9d5a`), so a title that fails this parse would throw in the real squash and drop the whole PR from the changelog.
- An individual commit is never held to that grammar, because under squash-merge its subject becomes a body bullet and an ordinary non-conventional one parses there with no error.
  Its full message is parsed as body text under a fixed synthetic `chore: placeholder` summary, so `scope()`'s unrecoverable throw is exercised exactly as in the real squash with nothing else disturbed.
  Against PR #460's history, `7eebab8`'s offending commit still throws this way, and the two ordinary commits an earlier version wrongly failed (`95fb2d5`, `732c0c8`) now parse cleanly, because only testing them out of context made them look broken.

The gate deliberately does not warn on a commit subject that is not conventional: squash-merge discards its standing as a changelog entry, and a warning would be noise about a non-problem.
What it cannot see is a hand-edit made when the person confirming the squash rewrites the composed message, and nothing that runs before that moment can know what they typed.

## licenses

### What is allowed, and what is not

Every entry in `allow` is permissive and imposes no source-disclosure obligation on either the server or the client (see `LICENSING.md`).
Nothing is listed speculatively: the list is exactly what the two trees resolve to today, so a new license of any kind stops the gate and gets a human decision.

Package-level exceptions, each named one package at a time rather than allowing the license outright:

- `slimm-server` and `slimm-listener` are allowed `LicenseRef-PolyForm-Noncommercial-1.0.0`, since they are slim-m itself. Allowing that across the board would let an unrelated crate claim it unnoticed, which is the opposite of what this is for.
- `dbus` and `nm` are allowed `MPL-2.0`. MPL-2.0 is per-file copyleft: the obligation reaches modifications to those packages' own files and not the application that links them, so it is compatible with shipping the client. That is a decision rather than a default, which is why it is two named entries and not a line in `allow`; a new MPL dependency still stops the gate. Both are Linux desktop transitives reached through `connectivity_plus`.

Advisories and bans are deliberately not configured here, so this is `cargo deny check licenses` and not `check all`.
A CVE published upstream would turn every unrelated pull request red through no fault of its own, which is a different job wanting a different trigger; `docs/STRATEGY.md` names `cargo audit` and `osv-scanner` for it.
Advisories are checked daily by `advisory-watchdog` (cargo-deny `check advisories`, which gates nothing and opens an issue); `osv-scanner` is not wired.

The call-audio listener is excluded from the root workspace and has its own `Cargo.lock` (decision 0105), so a cargo-deny run at the repo root never reads it.
`licenses` and `advisory-watchdog` each run cargo-deny a second time with `manifest-path: crates/slimm-listener/Cargo.toml`, and the advisory issue names which lockfile was flagged.
`scripts/lib/test_cargo_deny_covers_the_listener.py` keeps those steps from being dropped.

`-A license-exception-not-encountered` is passed because the allow list is shared: `dbus` and `nm` are pub packages, so cargo-deny correctly reports never having seen them, and that is not a finding.
`unused-allowed-license = "allow"` in the config is there for the same reason in the other direction.

### The Dart half, and why it reads license text

pub has no cargo-deny, and a pub package declares no license anywhere in its pubspec; pub.dev derives what it displays from the package's `LICENSE` file.
So the script parses `client/pubspec.lock`, finds each hosted package in the pub cache, and classifies the license text itself.

That means the job has to run a real `flutter pub get --enforce-lockfile` first, and it means two failure modes are checked explicitly rather than skipped:

- A package the classifier cannot identify is an error, not a pass. A gate that shrugs at what it cannot read is not a gate, and the fix is to look at the file and either widen the classifier or record what it is.
- A package missing from the cache is an error naming the count, so an empty or partial cache fails loudly instead of the run going green having checked nothing.

One trap in the classifier, found by running it rather than by reading it: MPL-2.0's own text names the GPL, the LGPL and the AGPL, in the clause defining a Secondary License.
Matching the GNU family anywhere in the file therefore read `dbus` and `nm` as AGPL-3.0-only, which was a wrong label on a correct-enough refusal, and would have been a wrong label on a wrongly permissive answer just as easily.
The GNU family is matched against the first 600 characters only, where a real GPL text carries its title.

Today it reads 157 packages: 124 BSD-3-Clause, 24 MIT, 5 Apache-2.0, 2 BSD-2-Clause and the 2 MPL-2.0 above.

## compose-smoke

### Building the image locally

The published image is only correct for `main`.
On a PR that changes the Dockerfile the whole point is to boot what that branch would produce, so the image is built locally under the tag `SLIMM_VERSION=smoke` resolves to, and compose uses it instead of pulling.

### Text chat on its own, which is the default

The base `docker-compose.yml` is a text-only deployment and that is a complete one, not a degraded one: the server treats an absent SFU as a normal configuration and answers 501 for every voice request.
So the first thing the smoke run does is bring up the stack with nothing but `SLIMM_API_DOMAIN` set, and assert the server becomes healthy and logs that voice is disabled.

That step exists for a specific regression rather than as a formality.
The shipped example used to pass `SLIMM_MAX_TOTAL_ATTACHMENT_BYTES: ${VAR:-}`, which is an empty string rather than an absent variable, and the server exited on boot with "cannot parse integer from empty string".
Nobody noticed because LiveKit's own `:?` requirement aborted compose earlier, so the example could not get far enough to reveal it.
A deployment that crash-loops must never be mistaken for one that simply has voice switched off, which is why the assertion is on the log line and not just on the container's health.

### Refusing to start without LiveKit credentials

`deploy/.env.example` ships `LIVEKIT_API_KEY` and `LIVEKIT_API_SECRET` empty on purpose.
Once the voice overlay is in play compose must refuse and name the missing one rather than starting an SFU anybody can mint tokens for, and that refusal is worth a test of its own because it is a security property, not a convenience.

Any of the three LiveKit names is a correct refusal: compose stops at the first variable it interpolates, and that order is not ours to fix.

### What the smoke run covers, and why only part of the stack

For `localhost` Caddy signs with its own authority, so the runner can start the whole text stack and ask over https for `/version`, the bare address, `/app/` and `/app/version.json`.
It then switches the web client off with `SLIMM_WEB_CLIENT=0`, and starts the trial in `deploy/try.yml` on `http://localhost:8080`.
The web image is the published `latest`, since the web workflows already build and test it.
It comes in through `deploy/web-newest`, the stand-in for a version without a web image, because none is published as `smoke`.
The voice part covers the two services that carry it: the server and the SFU.
Voice arrives through `docker-compose.voice.yml`, an overlay rather than a profile, because Compose refuses a project where a service outside a profile declares `depends_on` a service inside one - and Caddy legitimately depends on LiveKit when voice is on.
The run therefore covers both shapes in turn: text-only first, then the overlay enabled through `COMPOSE_FILE`.
The values written into `.env` are real-looking so the config renders; nothing there is reachable from outside the runner.

The server image ships no shell, so `/version` is asked for from the host through a throwaway container on the same network rather than by exec-ing into it.

`voice enabled` in the server log is the regression check for a real gap: the compose file ran an SFU for months without ever telling the server about it, so every voice request would have answered 501 on a stack that looked complete.

That line is still only the server's opinion of its own config, and says nothing about whether the SFU came up.
The first real deployment of this stack hit exactly that gap: the server reported voice enabled while LiveKit crashlooped on DNS behind it, and nothing in CI would have noticed.
So the SFU is checked separately, and because a crashloop looks like a start too, the job also confirms the container is still running a moment after the start line appears rather than trusting the one log line.

The last check is the end-to-end property that matters: a token signed the way the server signs one is a token this SFU honours.
A key and secret pair that reached only one of the two services would pass every check above and fail on the first real call.
The converse is checked too, so that check cannot be passing on an SFU that would accept anything.

That validation call is plain HTTP on purpose, and it is the only correct choice there: it is a container-to-container call on a private compose network, to the port LiveKit serves unencrypted by design.
TLS is Caddy's job one hop further out, and Caddy is not running on the runner because it has neither a domain nor a certificate to serve.

## e2e

### e2e-playwright runs the same stack under Playwright Test

`e2e-playwright.yml` boots the stack through `scripts/e2e-stack.sh`, the same script `scripts/e2e.sh` now uses, and runs the suite in `e2e/`.
Each test gets one browser context per user, so the HTML report carries a video of alice and a video of bob for every test, and a trace to step through.
The report (`e2e/playwright-report`), the per-test results with their videos (`e2e/test-results`) and the server log upload as the `e2e-playwright-report` artifact on every run, failures included.
It runs beside the Python harness until the ported scenarios reach parity, and is advisory for the same reason: a real browser and a real SFU can fail for reasons the change under test did not cause.
Like `e2e` it runs on path-matching pull requests and once a night, not on a push to `main`, and the red-streak watchdog reads both.
See `e2e/README.md` for running it locally.

### red-streak-watchdog closes the "advisory and nobody is watching" gap this section already names

`e2e` has been red for a day, then red for two days a second time, each time with a release shipping over the top of it and nothing anywhere saying so; see PRs #379 and #550 for the two incidents.
Neither happened because `e2e` gates anything - it does not, on purpose, per this section above - they happened because nothing was watching a check that fails loudly in its own terms but reaches nobody.

`red-streak-watchdog.yml` runs on a daily schedule (plus `workflow_dispatch`; PR #688 cut it from hourly on purpose, to stop the watchdogs drowning the run history) and asks `scripts/check-workflow-red-streak.sh` a plain question of each watched workflow's run history on `main`: how many completed runs in a row, most recent first, have failed, treating a cancelled run as neither a failure nor a recovery since it never actually ran the harness (see `e2e.yml`'s own "queued, not cancelled" concurrency comment).
A run whose only successful job is the `changes` filter built nothing, so it is skipped the same way: it neither resets the streak nor closes an open issue.
That shape is what a `main-builds` push whose paths matched no filter produces, and counting it as a recovery would close an issue with nothing proven.
The threshold is two in a row for `e2e` and `e2e-playwright` and three for `main-builds`: one is ordinary flake in a job driving a real browser and a real SFU, and firing on it would make this exactly the kind of check people learn to ignore.
The two browser suites run on `main` once a night, so a third run would add a day before anyone hears of it.
Scheduled runs start hours late, so the alarm for a break comes about two to three days after its merge.

**The signal is a GitHub issue, not this workflow's own colour.** A cancelled-while-pending run or a required check reading `cancelled` as failure are both already-documented ways a workflow's own status silently misses a problem (see "A release can succeed and still ship no store build" in CLAUDE.md); failing this workflow's job would only add a second thing nobody is watching. `scripts/check-workflow-red-streak.sh` opens an issue, labelled and deduplicated so a repeat run cannot open a second one, once the streak crosses the threshold, and closes it automatically the next time `e2e` succeeds on `main`. The label is created on first use rather than assumed to exist, since nothing else in this repository needs it.

Pulled into a script for the same reason `check-release-tag-lag.sh` was: `scripts/lib/test_check_workflow_red_streak.py` drives it against a fixture run list (`E2E_RUNS_JSON`) and a faked `gh` on PATH, so the threshold and the dedup/close logic are both tested without a real red workflow. One fixture replays the real 2026-08-09 history up to its third failure and asserts the script would have fired; a second is a genuinely mixed history (one failure among real successes) rather than an all-failure fixture, since an all-failure fixture proves nothing about where the threshold actually falls.

No concurrency group, the same reasoning the `release-tag-watchdog` section above gives for having none: an unconditional `cancel-in-progress: true` over a cron interval is what made that workflow fail three times within an hour of shipping (a run slower than its own 15-minute interval gets cancelled by the next one, and a cancelled run never asks the question), and this job is read-only and idempotent, so two of it overlapping costs nothing worth guarding against.

**This does not promote `e2e` to a required check.** `verify-release-checks.yml`'s required-check lists are untouched, and `e2e` runs on a pull request only when its path filter matches (see below). Whether to promote it is still the open question this section's own advisory-not-required paragraph leaves for the owner; this closes the separate problem of a red streak going unnoticed regardless of what the answer turns out to be.

It runs on pull requests as well, but only for the paths that can break what the harness drives (voice, calls, canvas, the rtc and api packages, server auth, ws, hub and voice code, migrations, `docker/`, the schema and the harness itself).
Owner decision 2026-09-29: at ~20 minutes it saturated the account's runners on every PR push and starved required checks, so a docs-only, bot-only or settings-UI change pays nothing and is covered only by the nightly run, after it is live.
A superseded PR run is cancelled; nightly runs and runs by hand queue.
The red-streak watchdog reads only `main` runs, so it is unaffected.

That reverses the workflow's original position, and the reversal is worth recording because the original reasoning was good and still turned out to be incomplete.
The argument was that e2e is too slow and heavy for a pull request, and that the faster per-area workflows already gate one.
What that missed is that none of those workflows drives the product: when #653 moved the canvas into voice channels and the harness kept driving a text channel, fourteen scenarios were red on every commit for two days while every per-area check stayed green.
Both fixes then had to be merged unvalidated, because nothing ran e2e until after a merge.

It stays advisory rather than required even so.
Surfacing a break while it is cheap to fix is worth a slow check; blocking a merge on browser automation that can be flaky for unrelated reasons is a separate decision, and one to take only once real runs show it stable.

## push-relay-contract

### No `token:` input on the relay checkout

The relay checkout deliberately passes no `token:` input.
An empty string is a provided value, not "unset", so it overrides checkout's own `default: ${{ github.token }}` and the step authenticates with a blank bearer instead of falling back to it, and GitHub responds 401 rather than serving the clone anonymously.
Leaving it unset lets the default apply, which is already sufficient to read a public repo.

### Three ways this job could go green having asserted nothing

Each of these is guarded explicitly, because all three fail silently.

A silently broken generation step, from a wrong env var name, a wrong path, or a future refactor of the fixture test that stops writing the file, must not fall through into the relay step quietly skipping while the job still goes green.
The workflow asserts the fixture file exists and is non-empty before using it.

A missing fixture at the relay step is a bug in this workflow, not a normal local-dev situation, so `SLIMM_PUSH_CONTRACT_FIXTURE_REQUIRED=1` makes the Go test fail loudly rather than take the `t.Skipf` it uses for an ordinary `go test ./...` run without a sibling slim-m checkout.

`go test -run` silently matching zero tests exits 0 with nothing asserted, which is the same failure shape as that skip.
Requiring the test's own `PASS` line means a typo'd pattern and a skip both fail the step.
`go test -v` prints the duration after the name (`--- PASS: X (0.00s)`), so anchoring the grep on the name alone would never match and the gate would fail every run regardless of the result.

## release

### How a release is cut

release-please maintains release PRs on push to `main`.
When a release PR is merged, that same push run cuts the GitHub Release plus tag and sets the per-package `release_created` outputs, which gate every downstream publish job.
A tag push does not start a run: since `RELEASE_PLEASE_TOKEN` is a PAT, the tag release-please creates raises a `push` event, and a tag trigger made every release publish twice (two TestFlight, Android and image runs on the same commit).
To re-publish, run `gh workflow run release.yml --ref <server-v*|client-v*>`.
The run reads the tag as `github.ref`, so the workflow and the checkout are both the tag's own, and a tag cut before this trigger existed has no `workflow_dispatch` to run; re-cut the tag on a newer commit instead.

The release-please job runs manifest mode twice, once per package, each against its own config and manifest file (`release-please-config.server.json` / `.release-please-manifest.server.json` for the server, the `.client.json` pair for the client), and only on main-branch pushes.
Splitting the manifest is what stops one package's release commit from conflicting the other's still-open standing PR: both used to read and write one shared `.release-please-manifest.json`, so merging either PR moved that file underneath the other, on every merge that did not also carry releasable commits for it. See PR #321 for the incident history.

The server config carries a second package rooted at the repo root, `.`, with component `schema`.
It exists for one reason: `schema/openapi.yaml`'s `info.version` has to track the server's own version, and `scripts/lib/test_openapi_version_matches_cargo.py` reds hygiene when it does not.
release-please resolves an `extra-files` path relative to the package directory, so a package rooted at `crates/slimm-server` cannot legally name a repo-root file - a parent-relative path is rejected with `illegal pathing characters in path`, and that rejection takes down every release-please run rather than just the one file, which is how PR #933 froze the standing release PR several merges behind main before #940 reverted it.
Declaring the key at the config's top level does not help either; the path still resolves against the package directory.
A package rooted at `.` can name the file, and the `linked-versions` plugin holds it to the server's version so a client-only release cannot drift `info.version` away from the server's Cargo version.
That package writes no changelog of its own (`skip-changelog`), but it does cut a `schema-v<version>` tag and GitHub release; see the next section for why.
Its one visible artifact is a repo-root `version.txt`, which `release-type: simple` maintains; nothing reads it, and it is auto-maintained so it cannot drift.
`scripts/lib/test_openapi_version_is_release_managed.py` pins each of those moving parts, since dropping any one silently returns us to hand-editing the release branch, which is how 0.46.0 and 0.47.0 shipped.

### The schema package cuts its own tag

The package used to set `skip-github-release`, so no `schema-v*` tag ever existed.
release-please reads a package's last version from the manifest but finds the commit for it from a release or the expected tag name, so with none it had no boundary and took the whole `commit-search-depth` window on every run.
Because the package is rooted at `.` it matches every commit in the repo, client-only merges included.
Any feature in that window made the schema package want a bump, and `linked-versions` dragged `crates/slimm-server` along with a `chore(server): Synchronize server versions` entry.
Merging that PR shipped a no-op server release, an image and a deploy, and the next run proposed another one (0.53.0, 0.67.0, then #1262).

The owner decided on 2026-09-29 to anchor the package instead of working around it: `skip-github-release` is dropped, so each server release now also creates `schema-v<version>`, and the second GitHub release per version is accepted.
The next run then has a boundary and only sees commits since the last release.

What was checked, not assumed:

- Branch and title do not change. The combined branch `release-please--branches--main` and title `chore: release main` follow from the package count and `separate-pull-requests`, and neither is touched. `skip-github-release` is not an input to the branch name. The open standing PR uses exactly that branch.
- `release.yml` only triggers its tag path on `server-v*` and `client-v*`, and reads outputs by the `crates/slimm-server--` and `client--` prefixes, so `schema-v*` starts no image, binary or desktop build. `desktop-clients.yml` is `client-v*` only.
- `perf.yml`'s `benchmark` job runs on any published release, so it skips `schema-v*` explicitly; otherwise the benchmarks would run twice per server version.
- `scripts/lib/test_openapi_version_is_release_managed.py` pins both the config and that guard.

Known limit: the manifest already reads `.` = 0.74.0 with no `schema-v0.74.0` tag, so the first release after this lands still walks the window once and anchors from then on.
Pushing `schema-v0.74.0` at the `server-v0.74.0` commit anchors it immediately; that is a new tag, not a moved one.
`release-tag-watchdog` also checks the schema tag against the `.` key of the server manifest, so a missing `schema-v<version>` is reported like a missing server or client tag.

That same `skip-github-release` history is why the server config carries `commit-search-depth`.
release-please bounds its walk back through main by the releases it can find, and a package that publishes no release gives it nothing to find: the run logs `looking for tagName: schema-v<version>`, then `could not find release`, and walks to the default depth of 500 merge commits every time.
That walk grew expensive enough to be refused outright on 2026-09-15, with GitHub answering the paged GraphQL query `Something went wrong while executing your query` at around 120 commits in - which failed the job, which left both standing release PRs frozen several merges behind main while every merge looked green.
A depth of 100 is far more history than this repo puts between two releases and bounds the query permanently.
The failure mode if it is ever too small is a commit missing from a changelog rather than a bad release, and it would show up as a release PR that does not mention a merge everyone can see on main.

### The release PR's own checks

Both `release-please-action` invocations take `token: ${{ secrets.RELEASE_PLEASE_TOKEN || secrets.GITHUB_TOKEN }}`, and which one is in play decides whether a release PR can ever go green.

A PR opened with `GITHUB_TOKEN` is authored by `app/github-actions`.
GitHub holds bot-triggered workflow runs at `action_required`, so `e2e`, `licenses` and `hygiene` never start on it, and the PR sits at `UNSTABLE` with only SonarCloud reporting, permanently.
It is not a failure and not a slow queue, and it looks identical from `gh pr checks` to the other reason a PR here shows few checks, which is a merge conflict.
Measured on 2026-08-18 over every `hygiene` run ever queued on a release-please branch: bot-triggered was held 13 of 13, owner-triggered ran 3 of 3, and the three that ran are the ones approved by hand.
The discriminator is `triggering_actor`, not the workflow, the branch or the event.

With `RELEASE_PLEASE_TOKEN` set to a fine-grained PAT, the PR is authored by the token's owner and its checks run like any other PR's.
The secret is set on this repository now, and the release PRs and the tags release-please cuts are authored by the owner.
The PAT needs `contents: read and write` and `pull requests: read and write` on this repository, and nothing else.

Since 2026-11-21 a release PR runs only the checks that read its own diff: `hygiene` (the commit-lint parse of its title and body), `licenses`, `schema-ci` and SonarCloud.
The test, build, e2e, perf and publish-paths jobs skip on a `release-please--` head branch of this repository (a fork's branch of that name runs everything), because the PR is main plus a version bump and that code was tested on main (end to end only by its own pull request or the nightly run).
release-please rebases both release PRs onto every push to main, so before this each merge started those workflows three times at once: in the 11 hours to 2026-11-21 07:00 the two release PRs used about 2,100 runner minutes, and a main push queued up to 23 minutes behind them on the 20-job limit.
The release gates never read the PR's runs: `verify-release-checks` waits on the release commit's own push run, which still runs everything.
One kind of test is not covered by main: a test that reads the version the release PR bumps.
Of the 144 release PR runs since August that failed while main was green on the same base, 47 were `whats_new_freshness_test.dart`, which reads the app version from the pubspec and exists to fail at exactly that point; the rest were flakes and apt stalls.
So client-ci's `release version gates` job runs only on the client release PR and runs that test, in about two minutes.
A new client test that opens a `pubspec.yaml` must be added to that job or named as version-blind in the gate below.
`scripts/lib/test_release_prs_skip_main_tested_ci.py` holds every job in those workflows to the skip, directly or through a job it needs, and holds the version-reading tests to that job.
Set it with `gh secret set RELEASE_PLEASE_TOKEN` so the value never lands in a file or a shell history; rotating it is a re-run of that one command.

The fallback to `GITHUB_TOKEN` keeps releases working while the secret is absent, at the cost of that behaviour.
So an unset secret is a quiet degradation rather than a broken release, which is the right default for a self-hoster forking this repository, and the reason it is written as a fallback rather than required.
On a manual run on a tag both invocations are a no-op so downstream jobs can still resolve their outputs via `needs`.

Server and client are versioned and released independently, each with its own tag and its own set of jobs. Both are under PolyForm Noncommercial 1.0.0.

### Gating publish on the commit's own CI

Every publish job additionally requires `verify-server-ci` or `verify-client-ci` (both call `verify-release-checks.yml`) to have succeeded, on both trigger paths; the web images also need the web suites and the iPhone app the iOS unit test.
Before this existed, the tag path published unconditionally: `git tag server-v9.9.9 <sha> && git push --tags` built, signed and shipped an image with fmt, clippy, `cargo test --all`, the openapi-vs-router contract test, the license gate and the hygiene gates never having run on that ref, straight to a production deployment that auto-updates from the moving `latest` tag.

workflow_run cannot close this gap.
It fires only when a named workflow completes for the event that triggered it, and none of `server-ci`, `client-ci`, `client-ios-ci`, `hygiene` or `licenses` trigger on a tag push at all, by design, so that a ref that already ran CI on `main` does not run it again.
A tag push therefore raises no `workflow_run` event for any of them, which rules out the one mechanism that otherwise looks like the obvious fit.

The gate resolves the caller's `ref` (a tag on the release-please path, `github.sha` on the by-hand dispatch on a tag ref) to a commit SHA once, then polls `GET /repos/{owner}/{repo}/commits/{sha}/check-runs` for that SHA and requires each listed check-run name to show `status: completed` and `conclusion: success`, retrying for up to 180 minutes before failing on a timeout.
A check run is attached to the commit rather than to the event that produced it, so this answers both paths uniformly: the SHA a tag points at is normally already on `main` and already carries the check runs its original push or PR produced, so re-pushing a tag to the same SHA still finds them and still republishes, which is the documented re-publish capability above.
A required name **absent** from the response is treated the same as one that failed, never as a pass, so a commit that never went through CI at all (never pushed to `main`, never opened as a PR) times out and fails closed instead of silently succeeding on an empty result - unless something is still queued for that commit, in which case it keeps waiting past the grace period rather than giving up on a slow runner.
A `cancelled` check is pinned as a hard failure too, on purpose: see client-ios-ci.yml's own header on the concurrency group that used to cancel it on every push to `main`.

The polling loop itself is `scripts/verify-release-checks.sh`, not inlined in the workflow, so `scripts/lib/test_verify_release_checks.py` can drive it against a fake `gh`.
It reads the newest run of each required name per check suite, so a rerun replaces its failed attempt but a same-named job in another workflow cannot stand in for it; `copr-catch-up`'s `check` job is named `is copr behind` for that reason, and `test_release_required_checks_exist.py` requires every required name to belong to exactly one job.
It shipped three separate incidents before anything tested it: a cancelled check read as success, the release-please path verified `github.sha` instead of the commit it actually released, and a tag was passed to an endpoint that only accepts a SHA.
All three are now regression tests, not just fixed code.

`verify-server-ci` requires `check` (server-ci), `docker-tests` and the two `supervisor image` legs (supervisor-ci, whose paths a server release commit touches through the supervisor's version bump), `hygiene`, `cargo dependency licenses` (licenses) and `breaking-change gate (additive-only, push to main)` (schema-ci).
`web-image` additionally waits on `verify-web-ci`, a second call on the same commit that requires client-ci's `analyze, format check`, `test and web build` and `logic tests compiled to javascript (chrome)` (a server release bumps `schema/openapi.yaml`, which is in client-ci's path filter), because the web bundle it signs is the client's.
`client-web-release` (its own file, because `release.yml` is at its line budget) checks the same list on the client release commit, gating only its `client-web-image`; a failure there holds back no other client publish.
Its build restores no layer cache, and its digest artifacts have their own name (`digest_artifacts`), so one run can release both sides.
`release-tag-watchdog` re-dispatches a server release only when both verify jobs have passed, so a failed web check no longer reads as "the builds ran".
Release jobs restore no Actions cache: the apt, native-hook and layer caches carry a `cache` switch the release callers set to false, and the COPR job builds from the tarball `linux-client` uploaded as an artifact rather than downloading the release asset again.
The `fedora` and `ubuntu` images in release paths and `visqol.Dockerfile` are pinned by digest (`test_release_images_are_pinned.py`), and `server-release-assets` lists the local action it uses in its sparse checkout (`test_sparse_checkout_lists_local_actions.py`).
`verify-client-ci` requires `analyze, format check`, `test and web build`, `linux desktop compiles` and `linux desktop shell smoke (Xvfb)` (all client-ci), `ios sources are registered in project.pbxproj` (client-ios-ci), `hygiene`, `pub dependency licenses` (licenses) and the same schema-ci gate.
`ios unit tests (callkit invariant)` is not in that list since 2026-12-30: a second call, `verify-client-ios`, asks for it and the schema-ci gate, and only `ios-testflight` needs it.
The test needs a Mac runner that can be hours late, and no other client build contains CallKit.
When `verify-client-ios` fails (no Mac came), the other downloads still publish and the iPhone app is missing: once the test is green on the commit, run `gh run rerun <release run id> --failed`.
The `redispatch` watchdog does not do this, since it reads `verify-client-ci` only.

Every name in that list comes from `client-ci` or `client-ios-ci`, so both must run on the release commit itself, which is why neither path-excludes a release-please version bump the way `main-builds` does.
Excluding `client/CHANGELOG.md` and the two pubspecs once did exactly that: the checks were absent on the release commit, `verify-client-ci` timed out, and client 0.47.0 published its GitHub release and macOS/Windows builds but shipped nothing to COPR, TestFlight or Play.
`server-ci` never excluded its own version files, which is why server releases always delivered.
Do not re-add that exclusion to save a run on a version bump; it silently breaks client delivery.

Those names are matched by exact string against check-run names, and nothing in the workflow graph connects the string to the jobs it names.
`scripts/lib/test_release_required_checks_exist.py` is what closes that: it fails a pull request when a `required_checks` entry names no job, so a rename is caught there rather than at release time on `main`. Its sibling `test_release_required_checks_schema_gate.py` checks the other half - that the entry named can structurally reach a release commit at all.
The two Linux jobs joined the list on 2026-08-11: a release ships a Linux tarball, rpm and flatpak from every `client-v*` tag, and until then a client release could cut with the Linux desktop build red - the exact class both jobs' own doc comments describe main going red on, only at release time with nothing failing loudly.
Neither is path-filtered on `main` (both run on every push there), so the release commit always carries them; the iOS checks get the same guarantee from the pubspec bump matching their filter.
Those are exact check-run names (a job's `name:`, or its id when a job sets none), matched literally; renaming one of those jobs without updating the matching `required_checks` string silently reopens the gap this closes, since the renamed check is simply absent and the gate times out and fails rather than warns.

~~`schema-ci` is not required: `tests/it_infra/openapi_contract.rs` already runs inside `server-ci`'s `cargo test --all`, and `schema-ci`'s own job is a redocly lint of the document's syntax, not part of what either release actually ships.~~
Wrong, and corrected once checked rather than assumed: `tests/it_infra/openapi_contract.rs` gates the route surface - method and path - against the router, but never the shape of a response body, which is exactly what a breaking `oasdiff` change (a removed field, a narrowed type, a newly required property) reshapes.
Every already-installed client, on a self-host that auto-updates from `latest` or a phone on its own store-review schedule, is trusting that the wire only ever grows.
Nothing enforced that at the release gate before this: `breaking-change-gate`, the job that actually checks additive-only-ness, ran on pull requests alone, which protects a reviewed PR but not a release cut from whatever is on `main` regardless of how it got there - and branch protection requiring it on `main` is an owner-only repository setting, not something this gate can lean on.
`breaking-change-gate-main` (schema-ci) is what closes that: see its own section above for why the PR-time job could never be the one `required_checks` points at.

Every job that pushes to GHCR, signs, attaches release assets, or touches TestFlight runs under a reviewer-gated GitHub Environment and requests only the permissions it needs.
Secrets are referenced by name only and never invented; jobs stay inert, showing a visible warning and producing no fake artifact, until the corresponding secrets and packaging inputs exist.

The workflow-level `permissions` is a minimal default that individual jobs widen to exactly what they require.

### A queued run is not an in-flight run

`cancel-in-progress: false` protects a run that has already started; it says nothing about one still queued.
GitHub allows at most one pending run per concurrency group, and when a newer run is queued behind an already-pending one, the older pending run is cancelled outright - a different rule from `cancel-in-progress`, and one that flag cannot reach.
The group used to be keyed on `github.ref`, which is identical for every push to `main`, so two merges landing within one release run's runtime (roughly ten minutes end to end) put the second push's run in exactly that position.

This happened for real on 2026-08-06.
Run `31083287291` (the server 0.33.1 release commit) was in progress from 08:02:48.
Run `31083316052` (the client 0.32.1 release commit, pushed 26 seconds later) queued pending behind it.
A third, unrelated push (`c15e82f`, a canvas fix) landed at 08:13:40, while the server run was still going, and that new run replaced the pending client run in the group - `31083316052` shows `cancelled` with zero jobs ever started, confirmed against the real run history via `gh api repos/.../actions/runs/<id>/jobs`, which returns an empty job list for it.
Had the third push not arrived, main would have been left with a merged release PR, a bumped manifest, a changelog commit, no tag, and no store build, with nothing anywhere saying so - the same failure shape as "A release can succeed and still ship no store build" above, one layer deeper: there the required check itself was cancelled and read as a failure; here the *release run* is cancelled before any check can even run, and nothing polls for a run that never happened.
The only reason client 0.32.1 shipped that night is that the third push's own release-please invocation, running to completion at 08:13:40-08:14:36, found the already-merged-but-untagged client release PR and cut `client-v0.32.1` from it - confirmed by that tag pointing at the release commit's own SHA, not the third push's.

**The fix is keying the concurrency group on the commit, `release-${{ github.sha }}`, rather than the ref.**
Every push produces a distinct SHA, so two different commits' runs are never in the same group and neither can ever be left pending behind the other; each runs to completion independently, which is what actually guarantees a queued run is never silently dropped - not a narrower `cancel-in-progress` condition, which only ever governs a run already in progress.
This was checked against what serialization by ref was actually protecting, rather than assumed to be free: two release-please invocations running concurrently each touch only their own package's config and manifest file (see the manifest-split entry above), so a client run and a server run were already independent; and two *ordinary* pushes (no releasable commits) running their release-please refresh of a standing PR concurrently, rather than queued one after another, trades a rare git-ref race for never dropping a push's refresh entirely - a race there surfaces as one release-please job step failing visibly, which the standing-PR-conflict pattern documented above already establishes self-heals on the next push, where the previous behavior's silent full-run cancellation did not surface anywhere at all.
A job-level concurrency group scoped to just the `release-please` job, rather than the whole run, was considered and rejected: since every other job in this workflow transitively depends on `release-please`'s outputs, a cancelled-while-pending `release-please` job would starve the same downstream jobs a cancelled-while-pending *run* does today, reproducing the identical failure at job granularity rather than closing it.
`cancel-in-progress: false` is kept, now only relevant to the SHA appearing twice in the group (a re-triggered run against the same commit), which release-please's own tag creation cannot cause here: `release.yml` has no tag trigger, so the PAT-created tag does not re-trigger this workflow at that SHA (it once did, and published every release twice).

**`schema-ci.yml` had the identical hole, unrelated to this incident and found only by checking every other release-adjacent workflow for the same shape rather than assuming this was the only file with it.**
Its `breaking-change-gate-main` job is required by both `verify-server-ci` and `verify-client-ci` and runs on every push to `main`, but the workflow's `concurrency` block was `cancel-in-progress: true` unconditionally - the exact bug "A release can succeed and still ship no store build" above already fixed on `client-ci`, `client-ios-ci`, `hygiene` and `licenses`, left unapplied on the one workflow added after that fix landed.
It now carries the same `cancel-in-progress: ${{ github.ref != 'refs/heads/main' }}` condition those four already use.

**Superseded on 2026-08-11 by the stronger fix `release.yml` itself already used: all six required-check workflows (`hygiene`, `server-ci`, `client-ci`, `client-ios-ci`, `licenses`, `schema-ci`) now key their concurrency group per commit on `main`** (`group: <name>-${{ github.ref == 'refs/heads/main' && github.sha || github.ref }}`), keeping the ref-keyed group with cancellation on PR branches.
The conditional `cancel-in-progress` closed only the cancelled-while-running mechanism; a run still *queued* behind a pending one in the same ref-keyed group was still replaced outright, the separate rule the release.yml incident above proved `cancel-in-progress` cannot reach.
During a merge burst that left required checks silently missing on the middle commit, and `verify-release-checks` treats an absent required check the same as a failed one, so a release cut from that commit times out and fails 180 minutes later with nothing naming the cause.
Per-commit groups on `main` mean distinct pushes are never in one group, so no push's checks can be dropped by a newer push; the cost is concurrent runs during a burst, which these workflows tolerate by design (every job is read-only against the repo).
The other unconditionally-`true` workflows (`compose-smoke`, `audio-ci`, `push-relay-contract`, `perf`, `e2e`) were checked too and are not required checks in either `required_checks` string above, so a cancellation there cannot block a release the way `schema-ci`'s could; `main-builds.yml`'s own `cancel-in-progress: true` is unrelated to this release pipeline entirely and is documented as deliberate in its own section below.

**Proven versus reasoned, stated plainly.** The 2026-08-06 sequence above (run IDs, timestamps, an empty job list, the tag's own commit) is read from the real run history through `gh`, not inferred. That a SHA-keyed group can never produce a pending run is a property of the group key having no collisions across distinct pushes, which is git's own guarantee rather than something this repo can test against a real two-workflow-runs-racing GitHub instance; the git-ref-race trade for an ordinary push's release-please refresh is reasoned from how release-please's own standing-PR mechanism is documented to behave and from this repository's own recorded experience of it self-healing, not measured against a live race.
See PR #250 ("A release can succeed and still ship no store build") for the fuller incident record and the earlier variant of this bug.

### release-tag-watchdog closes the detection gap the fix alone leaves open

The SHA-keyed group stops a run from being silently cancelled, but nothing before this watched for the state that cancellation already produced once: a release-please manifest bumped to a new version, meaning its release PR merged, with no tag ever following it.
A push-triggered check cannot close this on its own, because the push that should have cut the tag is the same one that did not - there is no later event to hang a check on.
`release-tag-watchdog.yml` runs hourly instead (plus `workflow_dispatch`) and asks a plain question of git history: for each package, does the current manifest version have a matching `<component>-v<version>` tag, and if not, how long has the manifest read that version?
The workflow has no concurrency group on purpose: it shipped with `cancel-in-progress: true`, and a run slower than the cron interval was cancelled by the next one, three times in the first hour.
A cancelled run never asks the question, so the silent failure it exists to catch could pass underneath it; the job is read-only and idempotent, so overlap costs nothing.
`scripts/check-release-tag-lag.sh` does the check itself, pulled out so `scripts/lib/test_check_release_tag_lag.py` can drive it against a real temp git repo rather than the live one; a missing tag inside a 15-minute grace window is normal (the same run that merges a release PR usually tags it within its own run) and a missing tag past it is reported with `::error::`, naming the tag, the version, and how long it has been missing.

### The watchdog re-dispatches a release that verify timed out on

`verify-release-checks.sh` waits up to 180 minutes (10800 seconds; the job ceiling is 195).
The audit of 2026-09-29 measured the Linux queue p90 per day: 5 to 15 minutes on ordinary days, 45 minutes on 09-23 and 76 minutes on 09-25, with a single worst wait of 151 minutes.
Adding the 13-minute run of the slowest required check gives 164 minutes for the worst wait seen, so 180 passes every measured day, including the busiest, with margin.
The old 70 minutes failed that day, and client 0.84.0 to 0.86.0 lost their builds.
It fails closed as before: a failed check or an absent one with nothing running still ends the wait immediately.

A queue worse than that still leaves a release with no builds, so the `redispatch` job of `release-tag-watchdog.yml` recovers it.
`scripts/redispatch-stalled-release.py` takes each component's current manifest tag and dispatches `gh workflow run release.yml --ref <tag>` only when all of this holds:

- every release run for the tag's commit has completed, and at least one has a `verify-<component>-ci` job that failed, was cancelled or timed out, and none has one that succeeded;
- every name in that component's `required_checks` now shows `success` on the commit;
- the tag's commit is under 72 hours old;
- no `workflow_dispatch` run with the tag as its ref exists, whatever its outcome.

The last condition is the idempotency: GitHub's run history is the record, so a second hourly run, or a person who already dispatched by hand, finds it and does nothing.
A tag whose verify succeeded is never touched, even if a later build job failed; that is a different problem from a queue.
`scripts/lib/test_redispatch_stalled_release.py` covers the decision.

### server-image and server-image-merge

`server-image` builds one single-arch image per architecture on a native runner (amd64 on `ubuntu-24.04`, arm64 on `ubuntu-24.04-arm`), each pushed to GHCR by digest with an SBOM and max provenance.
There is no QEMU cross-compilation.
It needs no secrets beyond the automatic `GITHUB_TOKEN` (`packages: write` to push to GHCR), and no cosign key material is stored.
Every image job (here, `main-builds`' `server-image` and `web-image`) names its image `ghcr.io/<owner>/<image>`, with the owner taken from `GITHUB_REPOSITORY_OWNER` and lowercased, so the images follow the repository from `NC1107` to `Slim-m-org` rather than pushing to a namespace the moved repo's token cannot write.
`scripts/decide-latest-tag.sh` reads the owner back out of the image and lists its tags under `orgs/` first, then `users/`.

`server-image-merge` assembles the per-arch digests into one multi-arch manifest tag and cosign-signs it keylessly over OIDC.
The steps of both jobs after the checkout are `.github/actions/release-server-image`, run in `build` and `merge` mode.
Both jobs also run `.github/actions/release-supervisor-image`, which does the same for `ghcr.io/<owner>/slim-m-supervisor` from `docker/supervisor.Dockerfile` (decision 0134), so the supervisor gets the server image's tags, `latest` included only when the server's moved, and refuses a manifest with fewer than both arch digests.
`main-builds`' `server-image` runs it in `push` mode, an amd64 image with the server image's `sha-`, `main` and `latest` tags.
It signs the manifest-list digest, which covers both arch images and every tag that resolves to it.

It also requires that *every* arch actually built, and that requirement has to be written out.
Its limit is 60 minutes: the arm64 build takes 17 to 30, starts without a cache on purpose, and once hit a 30 minute limit seconds before its last push.

`server-image` is a `fail-fast: false` matrix, so one arch can fail while the other succeeds.
A job carrying any `if:` at all loses GitHub's implicit "every need succeeded" gate, and `server-image-merge`'s condition named only `verify-server-ci` - so a failed arch left it assembling a manifest out of whichever digests did arrive.
That publishes a **single-arch** image under the version tag, `sha-<commit>` and, when `decide-latest-tag.sh` allows it, `latest`, with the job green and nothing saying an architecture is missing.
Both halves of the fix are in `release.yml`: the condition names `needs.server-image.result` as well, and the digest download sets `if-no-files-found: error`.
`server-release-assets` had the same shape against `server-binaries` and carries the same fix, where the consequence was a GitHub Release with only one arch's binary attached.
`copr` was the third instance of it, found by an audit on 2026-09-21, in both `release.yml` and `main-builds.yml`: it consumes `linux-client`'s tarball with an `if:` that named only `verify-client-ci` and the `changes` outputs.
That one degraded quietly rather than publishing something wrong, because both COPR submission scripts run `set -uo pipefail` without `-e`, so a missing tarball became a `::warning::` and an exit 0 - a broken Linux client build showing green in a job nobody was watching.
`copr-catch-up.yml`'s `copr` job was a fourth, consuming the `tarball` job's artifact behind an `if:` that named only the `check` output; it carries the same fix.
All five pairs are pinned by name now in `scripts/lib/test_conditional_jobs_keep_their_needs_gate.py`, which also records why a blanket "every need appears in the `if:`" rule was rejected: nine jobs legitimately omit `release-please`, because the gate reaches them through `verify-server-ci` / `verify-client-ci`.

`latest` is the rolling tag deployments track for auto-updates, since Watchtower polls a mutable tag.
The version and sha tags stay alongside it, for pinning and for tracing an image back to its commit.

`server-image-merge` moves `latest` only when the version it is about to publish is the newest one GHCR has ever seen for this image, compared with `sort -V` against every semver-shaped tag the registry already lists (`scripts/decide-latest-tag.sh`).
Re-pushing an old `server-v*` tag (the documented re-publish capability above) still builds, signs and republishes that version's own tag, but `latest` is left pointing at whatever is genuinely newest, with a `::warning::` annotation naming what was skipped and why.
A tag listing GitHub cannot read (a rate limit, a permissions gap) fails the same way, closed: the step answers `false` and warns by name, rather than treating "could not tell" as "nothing published yet".
This protects only tags cut at a commit that already contains this script: GitHub runs the workflow and the scripts it calls from the pushed ref, so a `server-v*` tag pointing at an older commit (every one that exists through 0.18.5) still republishes unconditionally, moving `latest` exactly as before this existed.
Closing that needs something outside this file: a tag protection ruleset, or GHCR's own immutable-tag setting.
Without this, republishing a newer-than-nothing-else tag would silently roll every auto-updating deployment backwards to it.

The version check alone is not enough, because `latest` has a second writer: `main-builds` publishes it from main on every server merge, so main is usually ahead of the release commit.
On 2026-10-14 the 0.89.0 release built its image from the release commit, one commit behind a merged migration (0107), and moved `latest` backwards past it; Watchtower pulled it and the server refused to start against a database that had already applied 0107.
So `server-image-merge` also fetches main and runs `scripts/release-latest-allowed.sh`, which allows the move only when main has no change under the server image paths (`scripts/server-image-paths.txt`, the same list `server-image-needed.sh` uses) that the release does not.
When main is ahead, the release still publishes its version and sha tags, and `latest` stays with `main-builds`.

### server-binaries and server-release-assets

`server-binaries` produces static musl binaries for direct download, built per arch into artifacts and aggregated by `server-release-assets`.
It is a reusable workflow (`server-binaries.yml`, one `server_version` input) called by the `server-binaries` job in `release`, which keeps that job's name and result for `server-release-assets` to gate on.
Each arch builds its own musl target natively on a native runner, with no `cross` and no QEMU, the same approach the container image uses.
It builds with `--locked`, the same as the container image and every other server build in this workflow, so the raw binary someone downloads is built from exactly what `Cargo.lock` pins.

`server-release-assets` attaches a GPG-signable `SHA256SUMS` plus the raw binaries to the server GitHub Release, under a reviewer-gated environment.
The download, checksum, sign and attach steps live in `.github/actions/release-server-assets`, which reads the GPG secrets from the job env like `release-linux-client`.
`GPG_PRIVATE_KEY` (ASCII-armored private key) and `GPG_PASSPHRASE` are optional: the attach still works without them and only the `.asc` is skipped.

### linux-client

The job publishes `slim-m-client-<version>-linux-amd64.tar.gz` on every client release, gated on nothing.
It is the Flutter bundle as built, plus the licence, `packaging/linux/README.md` and the `slim-m` launcher that names any missing shared library, under one top-level directory.
It resolves with `dart pub get --enforce-lockfile`, the same as the Android and iOS builds, so this download and the tarball the rpm and Flatpak jobs both build from are resolved from exactly what `pubspec.lock` pins.
That one artifact serves both readers: it is the download for a user whose distribution has no package, and it is the `Source0` the rpm spec fetches from the release.
Naming follows the server binaries in this same workflow (`slimm-server-<version>-linux-<arch>`), so one release page does not call the same machine `amd64` in one asset and `x86_64` in another.

Packaging then gates per format, not on both at once: `packaging/flatpak/top.npcserver.slimm.yaml` enables the Flatpak step and `packaging/rpm/slim-m-client.spec` enables the rpm step, independently.
An earlier version required both, which would have held a working rpm behind a flatpak manifest nobody had written.
Each missing input still warns by name, and the tarball ships either way.
The flatpak step also carries `continue-on-error: true`, unlike the rpm step: it has far fewer real releases behind it than the rpm, so a bad run must not be able to take the tarball or rpm down with it; see `packaging/flatpak/README.md`.
That guard let a real failure (`flatpak-builder` needs `eu-strip` from `elfutils` to strip debuginfo, and the step never installed it) hide across every release through `client-v0.61.0`, because a `continue-on-error` step's own `conclusion` reports `success` over the API regardless of what its logs say.
A `verify flatpak bundle was produced` step right after it stays non-blocking the same way, but fails by name and with an `::error::` annotation whenever `dist/*.flatpak` does not exist, so the next time the build breaks it is loud instead of silent.

The rpm is built inside a `fedora:latest` container rather than on the runner, because the spec is written against Fedora's macros and dependency generators and Ubuntu's `rpm` has neither.
It builds from the tarball staged moments earlier in the same job, not from the URL in `Source0`, since that release asset does not exist yet at that point in the run.
The `copr` job below is the one that goes through the published URL.
Both stamp the tag's version over the spec's `Version:` line, so a spec that is behind in git cannot mislabel a release.

The flatpak manifest is no longer a skeleton; see `packaging/flatpak/README.md` for what has actually been built and launched with it.

`GPG_PRIVATE_KEY` and `GPG_PASSPHRASE` are optional here too, for signing the checksums only.

The job needs no `libsecret-1-dev`.
`flutter_secure_storage` is a pub dependency of the platform package, used on iOS and Android (see `persistent_key_store.dart`), and pub has no per-target scoping, so the workspace `pubspec.yaml` overrides `flutter_secure_storage_linux` with the empty package in `client/third_party/`.
Linux keeps its sign-in in a file (decision 0042), and the bundle links no libsecret.

### copr

Submits the Fedora package to COPR at `nc1107/slim-m`, so `dnf copr enable` reaches a built and signed repository rather than a release page.
It runs in a `fedora:latest` container because `copr-cli`, `rpmbuild` and `spectool` are Fedora packages and installing them onto the Ubuntu runner is more work than using the distribution that ships them.

Two things make it inert rather than red.
It skips with a visible warning when `COPR_CONFIG` is unset, the same shape as the Android and iOS jobs, and it skips again when `packaging/rpm/slim-m-client.spec` does not exist, which is the same condition `linux-client` already gates its packaging steps on.
A submit that is attempted and fails is also only a warning: the `.rpm` is already attached to the release by then, so COPR being unreachable must not fail a release that has otherwise published everything.

`COPR_CONFIG` is the verbatim contents of `~/.config/copr`, the `[copr-cli]` block that <https://copr.fedorainfracloud.org/api/> generates.
It is a bearer credential for the whole COPR account, not just this project, and it expires: the token page states an expiry date and a build submitted after it fails with an authentication error rather than anything that names expiry.

The version reaches the spec through an `%app_version` macro appended to `~/.rpmmacros`, rather than a `--define` flag, because both `spectool` and `rpmbuild` read the macro file and the job needs the same value in both.
The `Version:` line is rewritten only when the spec hardcodes it; a spec that expands a macro there is left alone.

`spectool -g -R` downloads `Source0` into the SRPM before submitting.
That step is the whole reason this job exists in this shape: COPR builds in a mock buildroot with no network, so anything `Source0` points at has to already be inside the SRPM when it arrives.
It is also why the package repackages the release tarball instead of building from source, since a Flutter build resolves pub dependencies over the network and could never run there.

Operator-facing detail, including how to submit a build by hand, is in `packaging/fedora/README.md`.

### android-client

Builds the upload-signed apk and appbundle and attaches them to the client release.
It is inert until the signing secrets exist, and it verifies the signer is the upload key, since silently falling back to the debug keystore is the exact failure this job exists to close.

All three secrets must be present for the job to do real work:

- `ANDROID_UPLOAD_KEYSTORE_B64` - base64 of the upload keystore (`.jks`).
- `ANDROID_KEY_PROPERTIES` - the contents of `key.properties`.
- `ANDROID_GOOGLE_SERVICES_JSON` - the contents of `google-services.json`, which is gitignored; without it push is silently disabled.

`EXPECTED_SHA256` in the verify step is Play's registered upload certificate fingerprint.
It is public information, not a secret, and it is the only check that proves Play will accept the upload.
The apksigner output is captured to a file and echoed before matching, because the previous form assigned a grep pipeline and a miss aborted with no output at all.

Java is pinned to Temurin 21, the LTS the Android Gradle Plugin supports; local builds match.

`PLAY_SERVICE_ACCOUNT_JSON` is optional.
When it is set, the last step uploads the appbundle to the `internal` track of `top.npcserver.slimm` with status `completed`, through `r0adkll/upload-google-play` pinned by commit SHA.
The release name is the client version, and no release notes are sent.
When it is empty the step is skipped with a `::notice::`.
The upload runs after the apk is attached to the release, so a Play failure fails the job visibly without costing the release its apk.

The appbundle is built with `--dart-define=SLIMM_PLAY_BUILD=true`, which compiles the sideload apk updater out of the Dart code, and Gradle sets `BuildConfig.SIDELOAD_UPDATER` false for any bundle task, which leaves the native installer channel unregistered.
A step after the signer check fails the job before any upload when the bundle's manifest still names `REQUEST_INSTALL_PACKAGES`, `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO` or `READ_MEDIA_VISUAL_USER_SELECTED`.

### The flatpak remote

`linux-client` keeps the flatpak-builder repo as a one-day `flatpak-repo` artifact whenever the bundle built.
`flatpak-remote` then copies the app ref and its Locale extension (never `.Debug`) into a fresh archive repo with `scripts/flatpak-remote.py` (through `.github/actions/release-flatpak-remote`), signing every commit and the summary with `FLATPAK_GPG_KEY`, and writes `slim-m.flatpakrepo`, `top.npcserver.slimm.flatpakref` and `slim-m.gpg` beside it.
Before anything is uploaded, the script adds the result as a remote in a throwaway installation and lists it, so a bad key fails the job instead of reaching a user.
`flatpak-pages` deploys the site with `actions/deploy-pages`, which needs its own `github-pages` environment and an OIDC token, so it is a job of its own.
Without the secret, `flatpak-remote` warns and stops, and nothing is published: an unsigned remote is never deployed.
With the secret but GitHub Pages off, `actions/configure-pages` fails the job by name.
Nothing needs either job, so a failure reds only itself and never holds the release, its checksums or the update manifest.
GitHub Pages was chosen over the owner's host because CI has no push access to that host (it only pulls images), Pages is a CDN that stays up when the home server does not, and the site carries only signed, public data.
Each release replaces the site with that release's repo alone, so `flatpak update` pulls the new commit in full; there is no history to delta from.
`scripts/lib/test_flatpak_remote.py` covers the ref choice and the files, and, where flatpak and ostree are installed, signs a fake app and checks that a client trusting another key refuses it.

Both the version and the tag are emitted by the resolve step: the tag names the release and the version feeds `--build-name`.
Emitting only the tag left `--build-name=` empty on every run before that was fixed.

### ios-testflight

Builds the signed ipa and uploads it to TestFlight, under a reviewer-gated environment.
It is intentionally inert until the signing and App Store Connect secrets exist, and warns and stops rather than faking an upload.

All ten secrets must be present for the job to do real work.
The list said six and named six until 2026-08-11, having never been updated when the broadcast extension gained a profile of its own:

- `APP_STORE_CONNECT_KEY_ID` - App Store Connect API key id.
- `APP_STORE_CONNECT_ISSUER_ID` - App Store Connect issuer id.
- `APP_STORE_CONNECT_PRIVATE_KEY` - the contents of the `.p8` API private key.
- `IOS_SIGNING_CERTIFICATE_P12` - base64 of the distribution certificate (`.p12`).
- `IOS_SIGNING_CERTIFICATE_PASSWORD` - the password for that `.p12`.
- `IOS_PROVISIONING_PROFILE` - base64 of the app's own `.mobileprovision` profile.
- `IOS_BROADCAST_PROVISIONING_PROFILE` - the same for the broadcast upload extension.
- `IOS_NSE_PROVISIONING_PROFILE` - the same for the notification service extension.
- `IOS_SHARE_PROVISIONING_PROFILE` - the same for the share extension, whose bundle id is `top.npcserver.slimm.ShareExtension` and whose profile is named `slim-m Share Extension App Store`.
- `IOS_ACTIVITY_PROVISIONING_PROFILE` - the same for the call Live Activity extension, whose bundle id is `top.npcserver.slimm.CallActivity` and whose profile is named `slim-m Call Activity App Store`.

The app and its four extensions are separately signed bundles, so each needs its own profile.
A missing one fails the export naming only that bundle id, which sends you looking at the wrong thing, so the gate checks all five before the build rather than at export time.

The signing identity goes into a throwaway keychain rather than the login one.
The runner is ephemeral, and a dedicated keychain keeps the private key out of any shared default that later steps touch.

`security set-key-partition-list` is mandatory: without it, `codesign` prompts for permission and hangs a headless run.

xcodebuild finds a provisioning profile by its UUID under `~/Library/MobileDevice/Provisioning Profiles`, so the file has to be named for the UUID embedded in its own signed plist.

The job prints the identities visible to codesign before building.
A signing failure downstream is otherwise reported only as "no valid code signing certificates were found", which says nothing about whether the import worked.

The upload is tried up to three times, a minute apart.
On 2026-11-17 main-builds' upload of 0.130.0 failed with altool's "Cannot determine the Apple ID from Bundle ID" (error 19), an App Store Connect lookup that fails before anything is sent, and the next build uploaded cleanly with nothing changed.
A retry after an upload that did land fails as a duplicate build, so it cannot put two builds up.
`scripts/lib/test_testflight_upload_retries.py` runs the step's own text, under the shell the action names, against a fake `xcrun` that fails until a chosen try: it fails when a first-try success uploads again, a third-try success fails the step, or three failures pass it.

### Build numbers and build names, on both mobile jobs

`--enforce-lockfile` on `flutter pub get` so a release build resolves exactly what the committed `pubspec.lock` pins, rather than whatever is newest today.

`--build-number` comes from the GitHub run number, not from pubspec.
Both stores reject a build number that has already been used, and App Store Connect does it asynchronously: altool uploads happily, the job goes green, and the build is rejected minutes later by email.
That is how the iPhone build sat on build 4 through four client tags while CI looked fine every time.
A run number is monotonic and cannot be forgotten, so a reused build number stops being possible rather than being something to remember.

`--build-name` comes from the tag, not from pubspec.
The pubspec version is a local-build default and has sat at 0.1.0 across every release, so without this a tester cannot tell one build from another and every TestFlight build reads 0.1.0 whatever was tagged.

## web-image

### Spotify client id

Linking a Spotify account needs a client id, which is the compile-time define `SLIMM_SPOTIFY_CLIENT_ID`.
The id is the repository variable of the same name, not a secret, and it is read as `vars.SLIMM_SPOTIFY_CLIENT_ID`.
A composite action cannot read `vars`, so the `linux-tarball` action takes it as the input `spotify_client_id` and its callers pass the variable in (PR #1531, [CHANGING-CI.md](CHANGING-CI.md)).
Every build a user installs passes it: the Android, iOS and Linux jobs in `release` and `main-builds`, the `linux-tarball` action (so `copr-catch-up` too), `desktop-clients`, and the web image through a build arg.
The test builds (`client-ci`, `client-ios-ci`, `client-macos-ci`, `client-windows-ci`, `flatpak-ci`) do not, because nothing runs or ships what they produce.
The release flatpak and rpm repackage the Linux bundle, so they carry whatever that build was given.
An empty value, which is what a fork pull request or a self-hoster without the variable gets, compiles fine and leaves the feature off.

nginx marks the entry points and `version.json` `no-cache`, `main.dart.js` immutable (it is only requested through its `?v=` URL) and everything else, `canvaskit/` included, revalidating on ETag because its URL carries no version, and answers at `/` and at `/app/`, because the live host's Traefik strips `/app` and a plain `docker run` does not.
`--pwa-strategy=none` keeps Flutter's service worker from serving an old bundle after a redeploy.

## desktop-clients

### The Windows build runs under pwsh, and the one release that shipped without it

Client 0.89.0 was published without its Windows zip and without `manifest.json`, so no desktop install on any platform could update to or from it until the release was backfilled.
The change that wired the Spotify client id into the build moved the Windows build step to `shell: bash`.
The job sets `CL` to a value that begins with a slash, Git Bash rewrites slash-leading environment values into Windows paths before handing them to a native program, and the first thing to notice was CMake: `No CMAKE_CXX_COMPILER could be found`, eleven seconds into `flutter build windows`.
The same tag built under pwsh on the same runner image, with nothing else changed, which is what the fix is.
The failed run took the manifest job with it, because `manifest` needs both desktop builds and a failed need skips it without a word.

Two things made it expensive.
This workflow runs on a tag and nowhere else, so the pull request that broke it could not have failed: the first run of a change here is the release.
That still holds.
And nothing compared a published release against the assets it should have, so the release page looked finished; `release-asset-watchdog` does that now.

`scripts/lib/test_windows_builds_do_not_run_under_bash.py` refuses `flutter build` under `shell: bash` in any Windows job.
That closes this exact door and no other.
Before merging a change to this file, dispatch it from the branch against the newest existing tag (`gh workflow run desktop-clients.yml --ref <branch> -f tag=client-vX.Y.Z`): it rebuilds and re-attaches the same assets with `--clobber`, which is harmless, and it is the only way the change runs before a release depends on it.
Both desktop jobs and the signing jobs name the `release` environment, whose deployment rules, once the owner sets them to `main`, `client-v*` and `server-v*` tags, mean a branch dispatch builds and attaches nothing until the owner allows that branch for the run; the manifest is not signed from a branch.

## main-builds

Every step that pushes an image goes through `.github/actions/push-image`, which tries a second time on the same runner because GHCR now and then refuses a finished image (`blob unknown to registry`); `scripts/lib/test_image_pushes_try_twice.py` holds that.

### What triggers it, and the one filter step that replaces two workflows

A single `on.push.paths` list cannot tell a client-only merge from a server-only one, so the trigger is deliberately wide (`client/**`, `crates/**` or `packaging/**`, minus a release commit's own `client/CHANGELOG.md` and `client/pubspec.yaml`, plus the root server files and every local action and reusable workflow the file calls) and a `changes` job built on `dorny/paths-filter` narrows that into the three booleans (`client`, `server`, `packaging`) every downstream job gates on.
The brief allowed splitting this into two workflows with their own top-level `paths` instead; one workflow with one filter step was chosen because it keeps the concurrency group, the header, and this section in one place, and because the filter step is one checkout rather than two.

The filter's own patterns are include-only, and that is load-bearing rather than tidy.
`dorny/paths-filter` defaults to predicate-quantifier `some`, which ORs the patterns, so a negated entry like `!client/CHANGELOG.md` is true of nearly every file in the repository and makes the whole filter match unconditionally.
That is exactly what it did: the Android, iOS and Linux client jobs ran on every server-only merge, uploading a TestFlight build with no client change in it.
The version-bump exclusion belongs in `on.push.paths` above, where GitHub's own path semantics apply negation correctly, and it lives there now.

`packaging` used to not exist, and every job below gated on `client`/`server` alone even though `on.push.paths` already listed `packaging/**`.
The trigger fired on a packaging-only commit, and then every downstream job's own `if:` read `client`/`server` as both false and skipped, so the run did nothing at all; confirmed directly against the real run for the commit that merged #964, which touched only `packaging/flatpak/top.npcserver.slimm.yaml`.
`linux-client` (the rpm build) and `copr` now also gate on `packaging`, so a packaging-only change reaches them; `android-client` and `ios-testflight` deliberately do not, since a packaging change has nothing to do with either.

The two client exclusions are load-bearing.
A release-please release commit for the client touches exactly `.release-please-manifest.client.json`, `client/CHANGELOG.md` and `client/pubspec.yaml` (verified against the actual `chore(main): release client 0.16.0` commit, back when the manifest was still the single shared file; the split manifest changed only which root-level file name that first one is).
Without the exclusions, that commit would also match `client/**`, and this workflow would rebuild and re-upload the exact commit `release.yml` just shipped to TestFlight and Play, under the same version, racing a second altool upload against the first.
No equivalent exclusion exists for the server side: a server release-please commit touches `crates/slimm-server/Cargo.toml` and `crates/slimm-server/CHANGELOG.md`, both under `crates/**`, so it still re-triggers `server-image` here.
That is accepted rather than worked around: excluding `Cargo.toml` from the trigger would also hide a real dependency-bump PR that happens to touch only that file, and there is no path-only way to tell the two apart.
The redundant build pushes the same `latest` the release itself would have pushed moments earlier for the same commit, so nothing wrong reaches production; it is simply a build that did not need to happen.

The trigger must also name everything the workflow calls.
Commit f453f678 fixed `.github/actions/linux-tarball` and matched no path, so the run it started skipped every job and finished green with nothing built.
The trigger and the `client` filter now list each composite action the workflow reaches, nested calls included (`apt-install`, `linux-build-deps`, `linux-tarball`, `native-hooks-cache`, `native-hooks-diagnose`), and `copr-publish.yml` feeds `packaging`.
A wildcard over `.github/actions/` is deliberately not used: the other `release-*` actions are called only by `release.yml`, so an edit to one of them would otherwise build the client, upload to TestFlight and redeploy web.
`release-ios-testflight` and `select-xcode` are listed because `ios-testflight` here calls them, the first since 2026-11-18.
`scripts/lib/test_main_builds_triggers_on_everything_it_uses.py` fails when a `uses: ./.github/...` target is missing from the trigger or the filter, or when a trigger path reaches no filter and is not on its short allowlist.
A change to `main-builds.yml` itself still triggers a run that builds nothing; that is on the allowlist on purpose.

### What each side does

The client side reuses `release.yml`'s `ios-testflight`, `android-client` and `linux-client` steps verbatim where the two paths overlap: the throwaway keychain and `set-key-partition-list` for iOS, the upload-key signer verification for Android, the Fedora container for the rpm build.
For iOS that is the same `release-ios-testflight` action since 2026-11-18; until then this job carried an inline copy of its steps.
It differs because there is no tagged release to publish against: `softprops/action-gh-release` has nothing to attach to on an untagged push, so the Android apk and aab go up as `actions/upload-artifact` run artifacts instead (there is no Android device to test the push path here, and the Play upload stays manual regardless, so an artifact is all this path is for).
The Linux side goes further than an artifact: it lands on the owner's actual Fedora machine, through COPR, covered in its own section below.
And the version name passed to `--build-name` is read directly out of `client/pubspec.yaml` (the file release-please itself writes, and the exact value this workflow's own trigger excludes from re-triggering it) rather than out of a release-please output or a tag, since neither exists here; it therefore repeats across every continuous build until the next real release moves it, which is fine, because uniqueness is per version-and-build, not per version alone.
`--build-number` still comes from `github.run_number`, exactly as `release.yml` uses its own, for the same reason: both stores reject a reused build number for a version.
Worth naming rather than assuming away: `release.yml` and `main-builds.yml` are two different workflow files, so each has its own independent `run_number` counter, and nothing here proves those two counters can never land on the same integer while a version briefly overlaps between a continuous build and the release that follows it.
No such collision has been observed, and `release.yml` runs on every push to `main` regardless of path while this workflow only runs on a subset of those pushes, which keeps its counter behind; if that ever stops holding, the fix is to derive the build number from something workflow-independent, such as a count of commits.

The server side pushes one native `linux/amd64` image to GHCR, tagged `sha-<commit>`, `main` and `latest`, with no arm64 build, no digest-then-merge manifest assembly and no cosign signing.
amd64 only because nothing consumes an arm64 image from this path: the owner's live instance (the pre-trim `CLAUDE.md`'s "Running deployment" section) is an amd64 Ubuntu Docker host, and a released version still gets the full signed multi-arch manifest `release.yml` builds.
Moving `latest` here is continuous deployment in the plain sense of the term: Watchtower on the live instance polls that tag, so a server merge reaches production within one build with nobody deploying it by hand, and a bad merge reaches it exactly as fast.
That is the trade the owner asked for explicitly, not a gap: fast iteration on the one host that matters to him, at the cost of no gate between a merge and production.

The image is two `build-push-action` steps on one builder.
The first builds only the Dockerfile's `deps` stage, the dependency tree compiled from manifests and empty sources, and exports it to the Actions cache, so a push that leaves `Cargo.lock` and the manifest alone restores it and uploads nothing.
Each image has its own cache scope (`server-deps`, `listener`, and the web image's per-arch ones), because builds that share the default scope each replace the manifest the last one wrote.
The second builds the whole image from the layers the first left in the builder and exports nothing: with `mode=max` it used to upload the compiled `target` directory of every push, about two minutes for layers the next run could not reuse.
`release.yml` and `publish-paths.yml` build with no export, so a release never ships a stale layer.

What it does not trade away is the direction `latest` moves.
Re-running an older run's failed `server-image` job rebuilds that run's own commit, and without a check it pushed `main` and `latest` back onto it.
A database that had already applied a later migration then refused to start the older server, the same incident `release-latest-allowed.sh` guards on the release path.
So the job asks `scripts/main-latest-allowed.sh` first: it reads the commit `latest` holds from the `sha-<commit>` tag on that version in GHCR, compares it with this commit through the compare API (the build checkout is shallow), and tags `main` and `latest` only when this commit is not behind it.
The web image asks again in its merge job, right before tagging (`scripts/drop-stale-latest-tags.sh`), because the first answer is a whole build old and a re-run of failed jobs reuses it.
A refused commit still gets its `sha-<commit>` tag, with a `::warning::` saying why.
It deliberately does not require this commit to be the tip of `main`: a docs-only merge after a server merge triggers no `main-builds` run, and would otherwise strand the server build that is still running.
If GHCR or the compare API cannot be read it lets the move through, since a refused move is a server change nobody deploys (the failure in the concurrency section) and the stale re-run it exists for would also need the API down.
A run on any ref other than `main`, which `workflow_dispatch` allows, fails the job before it builds, because the image it would push is tagged `latest`.
`scripts/lib/test_main_latest_allowed.py` drives the script against a fake `gh` and pins the workflow wiring.

### Fedora, COPR, and the two problems a snapshot build has that a release does not

`packaging/rpm/slim-m-client.spec`'s `Source0` points at a GitHub *release* asset (`.../releases/download/client-v%{version}/slim-m-client-%{version}-linux-amd64.tar.gz`), and the release path's `copr` job fetches it with `spectool -g -R` because COPR's mock buildroot has no network and needs the tarball inside the SRPM before it submits.
An untagged main push has no such release, so `spectool` would 404 on every single continuous build.
The fix is not to create a release to satisfy it: `linux-client` already builds the identical tarball for its own rpm, uploads it as the `slim-m-client-tarball` artifact, and the `copr` job downloads that artifact and copies it into `~/rpmbuild/SOURCES/` under the exact filename `Source0` names, then calls `rpmbuild -bs` directly with no `spectool` step at all.
The release path's own `spectool` call is untouched; this is a second, parallel way of populating `SOURCES/`, not a change to the first.

The spec is committed at `Version: 0.4.0` / `Release: 1%{?dist}`, and the release job already rewrites `Version` to the tag's version on its own copy of the spec, never on the one in git.
A continuous build does the same version rewrite (to the client's current tracked version, read out of `client/pubspec.yaml`, the same value the mobile builds use), but it also has to rewrite `Release`, or every snapshot of one version would collide with the committed `1%{?dist}` and with each other.
`scripts/copr-snapshot-release.sh` derives it as `<N>.<commit time in UTC, YYYYMMDDHHMMSS>git<sha7>%{?dist}`, where N is the integer in the spec's own `Release:` line.
RPM's version comparison splits `Release` into alphanumeric segments and compares them one at a time, a number above letters, so `1.2026...git...fc44` beats `1.fc44` (number against letters on the second segment) and loses to a `2`.
The stamp has the same width until the year 9999 and compares as a number, so a newer commit always sorts above an older snapshot, whichever workflow built either; the sha only breaks a tie inside one second.
The first scheme, `0.<run_number>`, sorted below the release rpm: between releases `pubspec.yaml` equals the last released version, `release.yml` had already put `<version>-1` into COPR, and `dnf upgrade` skipped every snapshot of that version until the next bump (`0.94.0-1` followed by `0.94.0-0.1128`).
A snapshot now outranks the tagged release of the same version, which is the same code plus later commits, and the next version's release (`0.96.0-1`) outranks every snapshot of `0.95.0`.
A hand bump of the spec's Release to rebuild a tag raises N, so that rebuild outranks the older snapshots and later snapshots outrank it.
COPR puts no rule on Release beyond rpm's own (no `-`, no whitespace; the stamp uses digits, `git` and a hex sha); it only prunes by keeping the build with the greatest EPOCH:NAME-VERSION-RELEASE, which this ordering agrees with.
`scripts/lib/test_copr_snapshot_release_sorts_above_the_release.py` orders real names with a port of rpmvercmp, checked against `rpmdev-vercmp` where it is installed.
Neither the committed spec's `Release:` line nor the release path's own behaviour is touched; both rewrites happen only on the build-time copy under `~/rpmbuild/SPECS/`.

### Secrets, gating, and the environments it deliberately does not use

Every job that needs a secret checks for it first and warns rather than fails when it is absent, the identical shape `release.yml` uses for its Android, iOS and COPR jobs: a fork or a repo missing a credential gets a visible warning and a skipped step, never a red required check.
`release.yml`'s equivalent jobs declare `environment: release` or `environment: testflight`; this workflow's jobs deliberately do not.
Checked directly against the repository (`gh secret list`, `gh api repos/.../environments`): every secret these jobs read is a repository-level secret, not an environment-level one, and both environments currently carry no protection rules, so omitting the environment name changes nothing about what a job can read today.
It is still the right default for this workflow rather than an oversight: an owner open item already on record is adding reviewer protection to those two environments for real releases, and if that lands later, a job that names the same environment here would suddenly require a manual approval on every ordinary merge, which defeats the entire point of a fast, unattended path.

### Concurrency, and why it is the opposite of `release.yml`

`release.yml` sets `cancel-in-progress: false`, because a half-published release is worse than a queued one.
This workflow sets it `true`, on the reasoning that a continuous build carries no such asymmetry: a newer commit's build supersedes an older one's, so cancelling the older run in favour of the newer one loses nothing worth keeping.

**That reasoning has one hole, and it cost a day's worth of undeployed server fixes on 2026-09-10.**
A newer run only supersedes an older one for the sides its own `changes` filter turns on.
If the cancelled run was the only one whose filter said `server: true`, and the push that cancelled it touched `client/**` alone, then `server-image` is cancelled in the first run and *skipped* in the second, and no image is ever published.
Nothing reports this: both runs end green, because a skipped job is a successful run.

Measured, not reasoned: `fad3339d` (a server fix to the avatar change event) had `server-image` cancelled by the next merge, and every main-builds run after it that day - `483d5fa`, `be39c5e`, `57f2e5e`, `92dd49a`, `cf109c1`, `baf2b58` - reported `server-image: skipped`.
GHCR's `latest` still pointed at `sha-f6dab94a` from 03:15Z, and the live instance was running a 16-hour-old container with two merged server changes missing from it.
Re-running the cancelled job alone does not recover it either: `server-image` needs `changes`, and in a cancelled run that dependency has no output, so the rerun skips as well.

`workflow_dispatch` is the manual recovery path: three booleans, one per side, ORed into the filter's own outputs so a manual run builds exactly what is asked for and a push behaves exactly as before.

**The structural fix is the `undeployed` step**, which stops deciding the server side from the push's own diff.
`scripts/server-image-needed.sh` finds the newest `main-builds` run whose `server-image` job really succeeded, and reports `server: true` when anything under `crates/**` has moved since that commit.
The question becomes "has the server changed since the image that is actually out there", which is the question this job exists to answer, so a cancelled build is picked up by the next push of any kind rather than lost.
Checked against the incident above: `git diff 92dd49a2..ab598657 -- crates/` names `crates/slimm-server/src/lib.rs`, so the missed identity-log image would have been rebuilt by the very next client-only merge; the same diff from `6d437bd1`, which `latest` did hold, is empty, so a settled server side still costs no build.

It reports `server: true` and never `server: false` - the paths filter beside it owns that answer.
Every way of failing to resolve a base commit (a short history, a GitHub hiccup, an unreachable SHA) prints a line and stays quiet, leaving the filter as the only voice.
That is the old behaviour, and it is the safe direction: an extra image costs minutes of runner time, a missed one costs a deploy nobody notices.
`scripts/lib/test_server_image_base.py` pins the decision itself, including the cancelled-then-skipped shape this was built for, and that malformed API output degrades rather than fails.

The web image closed the same hole later, because Watchtower follows it and a cancelled build left the live web client stale for a median of about 1.7 hours and once for 23.
The `web_undeployed` step runs `scripts/web-image-needed.sh`, which asks the same question of the published `slim-m-web` package (a client release publishes it from `release`, which `main-builds`' history does not show) and reports `web: true` when `client/**`, the web Dockerfiles or `web-image.yml` moved since; the web image calls no local action.
The listener, backup and voice bridge images ask the same of `scripts/listener-image-needed.sh`, `scripts/backup-image-needed.sh` and `scripts/voice-bridge-image-needed.sh`, and `server-image-needed.sh` also watches the supervisor image's Dockerfile and action, which the release guard's shared path list leaves out.
Those two are built rarely enough that 25 runs of history can hold no success, as the listener showed (its `latest` was 93 runs old), so they read the base commit from the `sha-<commit>` tag on the GHCR version that holds `latest`, which is why `changes` has `packages: read`.
When neither GHCR nor the history names a base they count as needed rather than leaving the push diff alone.
All of them share `scripts/image-needed.sh`, and `scripts/lib/test_main_builds_web_image_decides_from_what_is_deployed.py` pins which jobs read the new outputs.

`client` and `packaging` still decide from the push diff alone and keep the same hole.
That is deliberate for now: a missed TestFlight or COPR build is visible to whoever goes looking for it on their phone or in `dnf upgrade`, where a missed server image is invisible until somebody notices a fix is not live.

## flatpak-ci

### Why a full build, not a manifest lint

A schema/lint check on the YAML would not have caught #964.
`flatpak-builder` builds a manifest that omits a runtime library without complaint; the failure only exists at `dlopen` time, when the installed app actually starts and the dynamic loader cannot resolve `libmpv.so.2`.
`packaging/flatpak/README.md`'s own account of finding this defect is explicit that it was found "by actually building both versions and launching each, rather than reasoning from the plugin's ELF headers alone."
A lint is cheap but would have reported this manifest as fine, which is worse than the two-checks status quo it replaces: a green check that cannot see the actual failure mode invites more trust than no check at all.

### Why gated narrowly on the manifest, not on all of `packaging/**`

The build compiles mpv, libplacebo, libass and the `libayatana-appindicator` stack from source; per `packaging/flatpak/README.md` this has taken multiple real passes on the author's own machine and is not a build to run on every PR.
`packaging/**` also covers the rpm spec, the Linux desktop file and the icon set, none of which touch the flatpak sandbox at all, so a build gated on that whole tree would run far more often than the manifest actually changes.
Triggering only on `packaging/flatpak/top.npcserver.slimm.yaml` and `packaging/flatpak/shared-modules/**` (the vendored build inputs the manifest reads directly) keeps the expensive path rare without weakening it: those are exactly the files whose breakage this workflow exists to catch, and per the manifest's own README they have changed only a handful of times since the manifest was introduced.

### What this does and does not prove

It builds on `ubuntu-24.04`, the same runner `release.yml`'s `linux-client` job uses, and installs the same `linux-build-deps` composite action, so it links against the same host packages, notably `libayatana-appindicator3-dev`.
`packaging/flatpak/README.md` documents a real host-dependent link: `tray_manager`'s CMake picks `ayatana-appindicator3-0.1` or the older `appindicator3-0.1` from whichever the build host's pkg-config offers, and a Fedora desktop build links a different soname than Ubuntu CI does.
Building on the same Ubuntu runner CI already uses for the raw Linux build means this check cannot diverge that way itself; it does not and cannot prove anything about a contributor's own machine, since it never builds on one.

It also does not catch a client-side change that adds a new native Linux dependency without touching this manifest in the same PR.
The regression class #964 fixed was really introduced whenever `media_kit_video` was wired into the client, not when the manifest was edited to catch up; a future plugin addition with the identical shape would not trigger this workflow unless the same PR also touches the flatpak manifest.
Closing that fully would mean cross-checking the flatpak manifest's declared modules against `linux-build-deps`' apt package list on every client change, which is out of scope here and left as a known gap.

### The launch check, and why a timeout is not a failure

After installing the built bundle, the job runs `flatpak run` for 20 seconds under `xvfb-run` and a private D-Bus session (`dbus-run-session`, which ships in the `dbus-daemon` package on Ubuntu 24.04/noble, not `dbus-bin`; checked directly against `packages.ubuntu.com`'s content search for that suite and architecture rather than assumed).
The check asserts positively rather than only on a bad substring, because a grep-for-the-known-error-else-pass shape is exactly the "green check that verifies nothing" `#967` fixed elsewhere in this pipeline: it would pass just as readily on an empty log, or on `flatpak run` never actually starting the sandbox, as it would on a clean run.
So the step fails on any of: the captured log being empty (the launch never happened at all); a line indicating the sandbox itself failed to start or the app could not be found (`bwrap:`, a permission or namespace error, "not installed", "no such ref" - proves nothing about the bundle's own libraries either way); the literal dynamic-linker error `#964` reproduced (`error while loading shared libraries`, `cannot open shared object file`); or any other nonzero exit code that is not `timeout`'s own `124`.
`124` is treated as the expected shape, not a failure: `packaging/flatpak/README.md` records that this app has never been confirmed to paint a window in any environment tried so far, only that a fixed manifest gets past plugin loading and into the engine's own run loop, which does not exit on its own, so getting killed by the 20-second timeout is what success looks like here.

### The first real run caught a genuine defect, before this manifest ever built in CI at all

This workflow's very first run failed the `build flatpak` step: `libayatana-indicator`'s CMake configure could not find `libayatana-ido3-0.4` via `pkg-config`, even though `ayatana-ido` (which provides it) builds directly before it in the module order.
The real cause, read from that run's own log rather than reasoned from the manifest text: `ayatana-ido` installed to `/app/lib64/pkgconfig`, not `/app/lib/pkgconfig`, because CMake's `GNUInstallDirs` module defaults `CMAKE_INSTALL_LIBDIR` to `lib64` on any 64-bit Linux system lacking `/etc/debian_version`, which the `org.freedesktop.Sdk//25.08` build sandbox is.
`flatpak-builder` has shipped an unconditional `-DCMAKE_INSTALL_LIBDIR:PATH='lib'` default for `cmake`/`cmake-ninja` modules since July 2024 specifically to paper over this, but Ubuntu 24.04's apt package is `flatpak-builder 1.4.2-1build2` (read from the failing run's own `apt-get install` log), which predates that default: checked directly against that tag's own `src/builder-module.c`, it only sets `CMAKE_INSTALL_LIBDIR` when a module's manifest sets `build-options.libdir` explicitly.
`org.flatpak.Builder`, the newer, Flathub-published tool this manifest's local verification passes use, already carries the safe default, which is why this never surfaced before this workflow existed: nothing had ever built this manifest with the specific `flatpak-builder` version `ubuntu-24.04` installs.
Fixed by adding `"build-options": {"libdir": "lib"}` to the three `cmake-ninja` modules in the chain, individually rather than once at a shared parent: `flatpak-builder`'s own option resolution does not walk an intermediate parent module, only a module's own options and the top-level manifest's, and a single manifest-wide setting would have broken the `autotools`/`meson` modules that currently work by relying on their own different default.
Full account, including why the `autotools`/`meson` modules were confirmed rather than assumed safe: `packaging/flatpak/README.md`'s "fifth defect" section.

The next run past that fix got further and hit the identical shape twice more, each caught by this workflow doing exactly what it exists to do: `libplacebo` (a `meson` module) had the same `lib64` problem the `cmake-ninja` chain did, needing the same `build-options.libdir: lib` fix; and once every module built, the export step itself failed validating the app's icon, because `flatpak build-export` checks icons through gdk-pixbuf **on the CI runner**, and `ubuntu-24.04` carries no gdk-pixbuf image loaders by default.
`librsvg2-common` (confirmed against Ubuntu's own package-contents search for noble/amd64) provides the missing SVG loader; added to both `flatpak-ci.yml`'s and `release.yml`'s `build flatpak` steps, since `release.yml`'s own flatpak build had never gotten far enough to hit this either.
`packaging/flatpak/README.md`'s sixth-defect section and its follow-up section frame all three real defects here (the appindicator soname, the libdir default, this icon loader) as one pattern: the build host leaking into the result in places the sandbox does not cover.

One more failure after that was this workflow's own bug, not the manifest's: `flatpak-builder --repo=dist/flatpak-repo` failed with `Creating repo: mkdirat: No such file or directory`, because nothing in `flatpak-ci.yml` creates `dist/` first.
`release.yml`'s own flatpak step never hits this, because its earlier "stage portable tarball" step already runs `mkdir -p dist` for the tarball; this workflow has no such step, so it needs its own `mkdir -p dist`.
Fixed directly rather than documented as a manifest defect, since it is not one.

### What remains unverified until the fix runs for real

Four fix commits landed in the same PR that introduced this workflow (three manifest defects plus this workflow's own missing `mkdir`), each addressing exactly what the previous run's own log showed; that is what the run linked from the PR confirms or does not.
Once it is green, the build itself (the harder half of this check, and the half that just proved three times over that it can catch a real defect) is confirmed for this exact `flatpak-builder`/CMake/meson/sandbox/runner combination.
Still unconfirmed even after a green build: the launch check's own assertions past that point.
`flatpak-builder` was not available locally while writing the launch-check logic, so the `124`-vs-any-other-nonzero-exit split (see above) is reasoned from documented `timeout` and `flatpak run` behavior, not confirmed against a live launch of this bundle.
It is not yet confirmed that `flatpak run` actually reaches the plugin-loading stage within the 20-second timeout on a GitHub-hosted runner with no display attached at all, that unprivileged flatpak sandboxing works unmodified on `ubuntu-24.04`'s current image, or that some other headless-environment quirk unrelated to a missing shared library (a portal or D-Bus service genuinely absent in that runner) does not also exit nonzero and trip the exit-code assertion.
If a future run fails on exactly that shape, the fix is to loosen the exit-code assertion, not the `grep` patterns, which are the actual defect class this workflow exists to catch.

## Notes moved out of workflow headers

### advisory-watchdog

Nothing watched for a security advisory against a dependency.
`licenses` runs `cargo deny check licenses` and not `check all`, because a CVE published upstream would turn every unrelated pull request red through no fault of its own.
This workflow is the different trigger that reasoning asked for.
It does not gate a pull request or a release and does not report by its own colour, since a scheduled workflow that only fails itself is a red tab nobody opens.
The output is a deduplicated issue that closes itself once the tree is clean.
It runs daily because the RustSec database is published on a human schedule.
It has no concurrency group, because the reporting half is idempotent.

### audio-ci

The notification WAVs are committed and generated from source, and this job regenerates them and fails on drift.
It also runs the palette's own checks: format, the two level bands, the peak ceiling and the loop seams.
The first build of the old set passed every per-file check while spanning 3.4 dB, because nothing had compared them.

### red-streak-watchdog

Some workflows fail without anything else noticing.
`e2e` and `e2e-playwright` are advisory, and the silence of `e2e` let a multi-day regression ship under two releases (PRs #379 and #550).
`main-builds` puts a build on a phone between releases, and it sat red for five hours on 2026-08-11 with a missing signing profile.
None of them becomes a required check; the watchdog opens an issue instead of adding a second red workflow.
It has no concurrency group, since it runs daily against workflows that run far less often and dedups issues by label.

### client-windows-ci

Compile-only and not a required check.
It was the first CI job to build a Windows target for this client, and `docs/os_backlog/windows_backlog.md` has little confirmed behind it.
A green run proves the native plugin graph links, not that the app runs or that the tray and window-shell features of decision 0012 work.
Read that file before promoting it or building on a green run.
The build is Debug because the job exists to catch link failures, and release packaging runs in `desktop-clients`, on `client-v*` tags only.

