# Desktop refresh measurements

[Contributing](../CONTRIBUTING.md) · [App plan](app-plan.md) · [Issue #48](https://github.com/BrendanH18/Marketpulse/issues/48)

Issue #48 asked whether a persistent Python helper would make refreshes and edits
fast enough to justify its protocol, restart handling, and cross-process locking.
The maintainer closed it as not planned on 2026-11-15 after these measurements.
This benchmark measures the current engine. It does not implement a helper
or change either desktop client.

## Repeat the benchmark

```bash
uv sync --locked --dev --python 3.11
uv run --locked python scripts/benchmark_desktop.py > /tmp/desktop-benchmark.json
```

The script
creates a temporary directory, overrides inherited `MARKETPULSE_DATA` and
`MARKETPULSE_CONFIG` in its workers, and removes its ledger afterwards. It never
opens your portfolio. All quotes are fixed fictional responses; no requests go
to Yahoo or any other service. Unexpected endpoints or symbols fail the run.
There are no provider keys or alerts in the fixture.

The default is seven repetitions with both zero delay and 100 ms of simulated
wait per quote request. `--samples N` changes the repetition count;
`--delay-ms N` changes the delayed scenario (0–1000 ms). The JSON includes raw
samples, medians, ranges, output sizes, request counts, and OS/Python metadata.
Run it alone, without tests or a profiler competing for CPU. Use the same host,
Python version, sample count, and delay when comparing a later change. These are
observations, not timing thresholds for CI.

### Run on macOS in Actions

Open **Actions › CI › Run workflow**, select the branch to measure, and enable
**Run the offline desktop benchmark on macOS**. The normal CI checks
also run; benchmarks are skipped on ordinary pushes, pull requests, release
checks, and manual runs with the option disabled. With the GitHub CLI:

```bash
gh workflow run ci.yml --ref main -f desktop_benchmark=true
```

The job runs the unchanged workload above with Python 3.11, seven samples
per case, and both zero and 100 ms/request simulated waits. It uses
`macos-26`. The report records the actual
OS, architecture and Python version, since hosted runner images can change.
The runner is dedicated to that benchmark job, but hosted infrastructure still
has scheduling noise. It measures the Python engine on macOS,
not native app rendering, first-install latency or live quote-service delays.

Download the run's `desktop-benchmark-<OS>-<architecture>-<commit>` artifact
within 90 days. It contains `desktop-benchmark.json`: the complete samples
and summaries, full source commit, whether tracked files were modified, UTC
start time, run URL and runtime metadata. Copy reports cited in a decision into
`docs/benchmarks/` so the evidence survives artifact expiry. Compare revisions
on the same runner type and Python version; don't treat a cross-OS difference
as a measured optimization.

For a local file, use explicit UTF-8 output:

```bash
uv run --locked python scripts/benchmark_desktop.py --output desktop-benchmark.json
```

Standard output remains available when `--output` is omitted. Source metadata
requires a Git checkout; neither Git command contacts a remote. The file is
written only after every command exits successfully and snapshot cases pass
workload validation.

## What is timed

The fixture has exactly 5,000 valid transactions: 1,250 each of deposits,
purchases, partial sales, and dividends, dated from January 2020 through June
2023. Four fictional cash-tracked accounts (two TFSA and two taxable) hold 12
positions, split between CAD and USD. Each sale follows an adequately funded
purchase. Seeding checks replay for issues; every measured snapshot checks its
activity/position counts, warnings, quote errors, and staleness.

An untimed initial snapshot creates the daily backup and today's snapshot.
Every measured case starts with a copy of that baseline. Backups, SQLite writes,
and today's snapshot upsert remain enabled. There is no long historical snapshot
series, watchlist, import, tax report, or app rendering in this workload.

| JSON timing | Boundary |
| --- | --- |
| `startup` | Fresh Python process running `desktop transaction-status` with an unused UUID. Includes imports, CLI initialization, opening SQLite, backup-age check, and the receipt lookup; no ledger replay or quote request. This is a readiness proxy, not pure interpreter startup. |
| `refresh` | Fresh process running the real `desktop snapshot` CLI, including full activity, revision hashes, replay, valuation, FX, maintenance, JSON encoding and stdout capture. |
| `cached` | Fresh process running `desktop snapshot --cached`: the same payload from saved prices, with no request, alert check, snapshot or maintenance. It's what the app shows first at launch. |
| `refresh_known`, `cached_known` | The same two commands with `--known-revision`, given the ledger's own revision: what the app runs once it holds the activity, which the output then leaves out. |
| `edit` | Fresh process running `txn edit 2 --price 21`, including chronological replay validation. No quote lookup is needed. |
| `edit_refresh` | Sum of the edit and the immediately following refresh subprocess times. The edit is verified in the returned activity. These two processes share the edited scratch ledger; other samples start from the original 5,000 rows. Parent scheduling between the processes is excluded. |
| `edit_cached` | Sum of the edit and the following `desktop snapshot --cached`: what a save in the app waits for before it closes the form. |
| `reused_fresh` | One `snapshot(tracker, fresh=True)` plus JSON encoding on an already opened Tracker after an untimed snapshot. Measures `body_ms`, excluding worker startup and warm-up. Prices are fetched again; FX may remain in memory. |
| `reused_cached` | Same boundary, with the normal 15-second process quote cache enabled. Request counts show whether that cache was still usable. |

Each worker runs the CLI as the app's bundled backend does, `python -m marketpulse`, to the end
of its process. Until 2026-12-22 it called the CLI and then left as Python does by default.

Subprocess times use a monotonic clock from launch to exit. Reused-Tracker times
exclude stdout printing; their samples also record the whole worker time as
`process_ms`, but summaries use only `body_ms`. None of these boundaries includes
native UI decoding or drawing. Imports/file pages may already be in the OS cache;
"fresh process" does not mean cold disk or a first launch after a reboot.

The fixture replaces only `CurlTransport.get_json` inside each worker. The real
quote parser, batching, caches, FX, SQLite, and financial engine still run. A new
process fetches prices even when a persisted quote cache exists. Normally the
fixture makes one request for holdings and USD/CAD FX together (two in turn before the
[saved ledger first](#saved-ledger-first) change); reused fresh-price
runs make one and cached runs make none. This is not a model of Yahoo's latency,
retries, or outages. Requests can also be concurrent on larger symbol sets, so
summing request waits and subtracting them from elapsed time is invalid. Compare
the complete zero-delay and delayed cases instead.

## Baseline and recommendation

Measured 2026-11-09 on a Raspberry Pi 5 (Linux aarch64, Python 3.11.18),
against engine commit `3173c0e` (version 2.2.0), with seven samples per case.
[Raw JSON](benchmarks/desktop-refresh-linux-arm64.json) retains every sample.
Times below are median milliseconds, with the observed min–max in parentheses;
these host-specific numbers do not predict macOS or Windows app latency.


| Case | Zero delay, ms | 100 ms/request, ms | Requests, zero/delayed |
| --- | ---: | ---: | ---: |
| CLI readiness | 183 (181–232) | 184 (181–245) | 0/0 |
| Refresh | 1116 (1104–1156) | 1333 (1298–2134) | 2/2 |
| Edit | 324 (318–341) | 328 (323–774) | 0/0 |
| Edit + refresh | 1453 (1435–1518) | 1640 (1622–2346) | 2/2 |
| Reused Tracker, fresh prices | 954 (935–1069) | 1055 (1030–1090) | 1/1 |
| Reused Tracker, cached prices | 937 (925–969) | 950 (930–960) | 0/0 |

The refresh output is about 1.55 MB. The delayed scenario adds waiting without
changing the fixture or engine. Its ranges also show scheduling noise; the
largest samples should not be treated as a stable tail-latency estimate.

A separate `cProfile` diagnostic around a warmed, cached `snapshot(tracker)` and
`json.dumps` found eight `Store.transactions()` calls, three ledger replays,
10,000 transaction revision calls, and 15,015 `dataclasses.asdict()` calls in one
snapshot. Activity-row construction and `ledger_revision` both serialize every
transaction; those costs remain after a process is reused. Profiled timings
include profiler overhead and were not mixed into the benchmark samples.

**Recommendation:** investigate reducing repeated snapshot serialization and
ledger reads before committing to a persistent helper. A fresh-process refresh
still takes about 1.1 seconds locally, while a warmed cached snapshot body takes
about 0.94 seconds. That body cost remains without startup or network waiting.
Process reuse can help, but this experiment does not prove the benefit of a
server, and it omits the server protocol, crash recovery, locking, and UI costs.

The original measurement change did not optimize runtime. The maintainer approved
the snapshot reuse below as the next slice on 2026-11-09, and the target-platform
measurements after it.

## Snapshot reuse

After the refresh cycle fetches prices, the desktop snapshot now reads transactions
once for its own replay, manual-asset dates, Activity, and ledger revision. Each
transaction's serialized fields supply both its Activity row and revision hash;
the ledger revision reuses those hashes, including entries in archived accounts.
The revision algorithm, restore-generation read before the cycle, and bridge
version stay unchanged. Nothing is cached across refreshes, so edits and restores
are seen by the next refresh. Valuation, contribution room, and their replays are
unchanged.

On the same fictional ledger, profiling a warmed snapshot found five transaction
reads instead of eight, 5,015 dataclass serializations instead of 15,015, and 5,008
record revision hashes instead of 10,008 (the extra eight are account revisions).
The three ledger replays remain. A full sorted-JSON comparison with the previous
snapshot implementation, with timestamps fixed, matched every field on the
5,000-transaction fixture. Regression tests check every transaction type's original
Activity fields and revision bytes, hidden archived entries in the ledger hash,
and changed hashes after a later edit. Existing restore-during-refresh tests pass.

Measured on 2026-11-09 on the same Raspberry Pi 5 / Linux aarch64 / Python
3.11.18, using seven samples per case in each run. The fresh baseline is commit
`23de62d`; the optimized run uses the snapshot reuse in this change. The harness
and workload were unchanged, and each run ran alone. Raw samples:
[before](benchmarks/desktop-snapshot-before-linux-arm64.json) and
[after](benchmarks/desktop-snapshot-after-linux-arm64.json).

Times are median milliseconds (observed min–max).

| Case | Zero delay, before | Zero delay, after | 100 ms/request, before | 100 ms/request, after |
| --- | ---: | ---: | ---: | ---: |
| CLI readiness | 191 (184–475) | 203 (185–544) | 221 (183–501) | 199 (183–373) |
| Refresh | 1158 (1122–1432) | 736 (718–1016) | 1490 (1314–3052) | 959 (926–1220) |
| Edit | 349 (331–468) | 331 (319–710) | 444 (348–792) | 352 (323–476) |
| Edit + refresh | 1487 (1452–1700) | 1050 (1034–2131) | 1855 (1687–4091) | 1311 (1248–1771) |
| Reused Tracker, fresh prices | 955 (941–1179) | 551 (538–1219) | 1067 (1059–3648) | 673 (645–1297) |
| Reused Tracker, cached prices | 960 (941–1050) | 588 (544–839) | 994 (948–1826) | 589 (539–1356) |

The zero-delay refresh median fell 36%, and edit + refresh fell 29%. With the
simulated request delay, the corresponding reductions were 36% and 29%. Request
counts remained identical (two per one-shot refresh, one per reused fresh-price
snapshot, none per reused cached-price snapshot). CLI readiness and the edit
command did not gain a new optimization; their variation and the broad ranges
show host scheduling noise. These seven-sample runs are not tail-latency estimates.
The remaining snapshot work is still measurable; this result does not establish
macOS/Windows UI responsiveness or justify a persistent helper.

## Target-platform engine measurements

These were taken when a Windows app was planned. Windows has since been dropped
([ADR 0002](adr/0002-no-windows-build.md)) and CI no longer runs the Windows
benchmark; the Windows numbers stay here as a record of what was measured.

The opt-in jobs both passed in [Actions run 42755689928](https://github.com/BrendanH18/Marketpulse/actions/runs/42755689928),
measured 2026-11-10 UTC against clean commit
`427329735a03fd87ce66ab68cd6e192e929f8c1b`. This commit adds benchmark metadata
and file output; its engine is unchanged from the snapshot-reuse commit
`b402869`. Seven samples per case use the same 5,000-transaction fixture and
timing boundaries described above. The checked-in reports preserve the uploaded
artifact JSON; Git normalizes Windows line endings to LF:

- [macOS ARM64 raw JSON](benchmarks/desktop-platform-macos-arm64.json):
  `namespace-profile-macos`, macOS 27.2, Python 3.11.18.
- [Windows x64 raw JSON](benchmarks/desktop-platform-windows-x64.json):
  `windows-latest`, Windows build 26100, Python 3.11.9.

Times are median milliseconds (observed min–max), rounded to whole milliseconds.
These are two different hosted machines and Python builds, not an OS performance
comparison or a before/after optimization experiment.

| Case | macOS, zero delay | macOS, 100 ms/request | Windows, zero delay | Windows, 100 ms/request |
| --- | ---: | ---: | ---: | ---: |
| CLI readiness | 67 (65–83) | 65 (64–72) | 216 (213–216) | 220 (214–225) |
| Refresh | 209 (200–214) | 411 (405–440) | 628 (626–658) | 832 (826–839) |
| Edit | 109 (102–117) | 103 (99–117) | 352 (343–381) | 347 (346–368) |
| Edit + refresh | 313 (304–343) | 519 (512–562) | 986 (978–1056) | 1188 (1183–1200) |
| Reused Tracker, fresh prices | 135 (130–145) | 236 (232–243) | 358 (348–366) | 452 (450–455) |
| Reused Tracker, cached prices | 142 (135–150) | 130 (128–140) | 340 (332–342) | 338 (333–340) |

All 24 summary medians and ranges were recomputed from the 168 retained samples.
Both reports identify the same clean commit and workload. Request counts are
unchanged in every sample: readiness/edit 0, refresh/edit-plus-refresh 2,
reused fresh-price snapshot 1, reused cached-price snapshot 0. Each snapshot
also passed the harness's activity/position, warning, quote-error and staleness
checks. The file output path and platform workflow succeeded on both systems.

**Recommendation:** keep the persistent helper deferred. On these hosts, an
offline fresh-process refresh takes about 0.21 seconds on macOS and 0.63 seconds
on Windows; save plus refresh takes about 0.31 and 0.99 seconds. The Windows path
is worth following up if it produces noticeable waiting in the app. First
measure the native clients' save-to-visible-result latency on representative
user hardware and, if it is a problem, profile that path to pick the next
optimization. The unchanged benchmark is now repeatable on both platforms.

The reused-Tracker body timings show that local snapshot work remains even
without startup. They are not a helper implementation or a prediction of its
speedup: protocol transport, stdout capture, restart/fallback behavior, locking,
native decoding and UI drawing remain unmeasured. The simulated wait is not a
measurement of live Yahoo latency. Seven samples do not establish tail latency,
and these results do not cover Intel Macs, Windows ARM64, bundled runtimes,
long snapshot histories or interactive UI QA. No native UI item is claimed as
passing. Following this recommendation, #48 was closed as not planned on
2026-11-15; a helper or other runtime change needs a new issue.

## Saved ledger first

Measured 2026-12-17. Until then every save in the Mac app, and every launch, waited for a
full refresh: a request for holdings, then one each for exchange rates, the watchlist and
alerts. The app now shows `desktop snapshot --cached` first and refreshes in the background,
and a refresh asks for everything in one request. The CLI also loads only the module behind
the command it was given.

Both runs used 15 samples per case on the same idle 4-vCPU x86_64 Linux sandbox with Python
3.14.6. "Before" is the engine at `0d2b1c7`. Both were run from a scratch checkout, so the
commits the reports record exist only there. Raw samples:
[before](benchmarks/desktop-saved-first-before-linux-x64.json) and
[after](benchmarks/desktop-saved-first-after-linux-x64.json). Times are median milliseconds
(observed min–max).

| Case | Zero delay, before | Zero delay, after | 100 ms/request, before | 100 ms/request, after |
| --- | ---: | ---: | ---: | ---: |
| CLI readiness | 120 (111–137) | 91 (83–100) | 117 (110–131) | 92 (84–114) |
| Refresh | 251 (239–281) | 194 (185–205) | 450 (439–471) | 294 (283–353) |
| Saved prices only | — | 149 (139–161) | — | 148 (142–175) |
| Edit | 167 (159–183) | 144 (131–165) | 173 (160–205) | 143 (133–173) |
| Edit + refresh | 422 (397–449) | 341 (332–361) | 625 (599–679) | 439 (417–477) |
| Edit + saved prices | — | 293 (272–320) | — | 297 (275–382) |

With the simulated delay, what a launch waits for before it can show the portfolio went from
450 ms (a refresh) to 148 ms, and what a save waits for from 625 ms to 297 ms. Neither now
grows with the network's delay, which is the larger gain on a slow or missing connection. A
save also no longer waits for a refresh already running to release the automation lock,
which this benchmark doesn't measure.

These are engine times on Linux. App decoding and drawing, and the Mac itself, weren't
measured.

## Tax and table work

Measured 2026-12-20. For each loss it checked, the tax report went through the whole ledger and
replayed that security's entries again, and Rich laid out every table cell as a document of its
own. The report now replays each security once and looks each loss up by date, and a table
asks Rich to lay out one row and fills in the rest.

Both versions ran on the same 4-vCPU x86_64 Linux sandbox with Python 3.12.3. "Before" is
`20ce825`. Each command ran nine times per version in a new process, alternating between the
two, on fictional ledgers of 5,000 entries: an ordinary one, and one where most sales are losses.
Every command's output was the same from both versions. Times are median milliseconds (observed
min–max) for the whole command; all 30 cases are in the [raw samples](benchmarks/cli-overhaul-linux-x64.json).

| Command | Before | After |
| --- | ---: | ---: |
| Tax report for the Mac app, many losses | 1,183 (1,136–1,343) | 145 (126–171) |
| `tax plan`, many losses | 741 (654–1,459) | 161 (137–178) |
| `tax`, many losses | 451 (431–463) | 159 (156–329) |
| `tax foreign-property`, many losses | 398 (372–449) | 138 (128–148) |
| Tax report for the Mac app | 410 (288–423) | 187 (155–267) |
| `tax` | 227 (201–385) | 173 (148–232) |
| `realized` | 711 (561–789) | 308 (243–363) |
| `activity` | 348 (240–383) | 232 (155–288) |
| `income` | 283 (211–433) | 191 (140–236) |
| `holdings` | 240 (221–280) | 175 (150–223) |
| `desktop snapshot --cached` | 210 (164–273) | 190 (158–231) |
| `txn edit` | 147 (121–169) | 131 (119–160) |

The desktop benchmark above changed much less, and most ranges overlap. It used 15 samples per
case ([before](benchmarks/desktop-overhaul-before-linux-x64.json),
[after](benchmarks/desktop-overhaul-after-linux-x64.json)). The median refresh is
7–12% faster; an edit is about the same.

| Case | Zero delay, before | Zero delay, after | 100 ms/request, before | 100 ms/request, after |
| --- | ---: | ---: | ---: | ---: |
| CLI readiness | 86 (76–99) | 79 (65–99) | 82 (75–106) | 81 (70–107) |
| Refresh | 192 (166–271) | 169 (145–192) | 290 (273–322) | 269 (251–299) |
| Saved prices only | 140 (123–166) | 131 (118–153) | 143 (131–168) | 132 (120–163) |
| Edit | 134 (121–165) | 132 (108–200) | 141 (122–163) | 135 (116–181) |
| Edit + refresh | 323 (288–392) | 298 (248–341) | 427 (410–506) | 410 (377–491) |
| Edit + saved prices | 271 (249–299) | 260 (233–352) | 286 (255–312) | 278 (244–350) |

These are engine and CLI times on Linux. The Mac app and the terminal app weren't timed.

## Ending sooner, and sending less

Measured 2026-12-22. Much of what was left in a command wasn't its answer. Python freed every
object and unloaded every module before it ended, a refresh and an edit each read the ledger
twice, every command loaded modules it didn't use, and the app was sent the whole activity list
again on each refresh. Now `python -m marketpulse` ends as soon as the output is written and the
ledger closed, a command reads the ledger once and a purchase only its own security's entries,
and the app can say which ledger it already has (`--known-revision`). The snapshot also gained
figures for each security and account, which take about 3 ms on 1,000 entries and 8 ms on 5,000.

On 2026-12-23 it also began to look for entries made after their date in the saved values, and to work
out what each unit paid. These took 11 to 18 ms more of `desktop snapshot --cached` on 5,000 entries with a
value saved for each day of five years, or 33 ms when 250 of the entries were made late, and 2 to 17 ms on
1,000 (medians of 20 samples, taking turns, on a 4-vCPU x86_64 Linux sandbox). The tables below don't
include them.

Both versions ran on the same 4-vCPU x86_64 Linux sandbox with Python 3.14.6. "Before" is
`0f9d7f9`, and both were run by this version of the script, without `--known-revision` for the
older one. Each ran four times with five samples per case, taking turns, so there are 20 samples
per case. They ran from scratch checkouts, so the commits the reports record exist only there.
Raw samples: [before](benchmarks/desktop-revamp-before-linux-x64.json) and
[after](benchmarks/desktop-revamp-after-linux-x64.json). Times are median milliseconds
(observed min–max).

| Case | Zero delay, before | Zero delay, after | 100 ms/request, before | 100 ms/request, after |
| --- | ---: | ---: | ---: | ---: |
| CLI readiness | 103 (89–123) | 71 (62–102) | 109 (84–173) | 74 (59–103) |
| Refresh | 223 (197–746) | 151 (133–554) | 347 (272–838) | 262 (222–602) |
| Refresh, activity already held | — | 117 (95–494) | — | 221 (190–413) |
| Saved prices only | 176 (149–204) | 138 (116–176) | 179 (149–271) | 136 (107–164) |
| Saved prices only, activity already held | — | 100 (83–137) | — | 103 (75–121) |
| Edit | 188 (149–526) | 98 (79–297) | 193 (158–416) | 98 (68–253) |
| Edit + refresh | 402 (343–1003) | 247 (220–904) | 533 (443–799) | 363 (280–649) |
| Edit + saved prices | 379 (305–589) | 239 (196–438) | 372 (323–621) | 232 (181–378) |
| Reused Tracker, fresh prices | 107 (87–210) | 64 (49–241) | 208 (182–511) | 163 (148–244) |
| Reused Tracker, cached prices | 93 (79–132) | 62 (50–104) | 105 (75–140) | 60 (43–83) |

With the activity already held, the output is 70 KB instead of 1.7 MB. That also saves the app
decoding it, which isn't in these times.

The same comparison was made with the app's bundled Python, started as the app starts it
(`python3 -I -B -m marketpulse`), on fictional ledgers nearer a real one: a value saved for each
day of five years, a watchlist, alerts, targets, notes, and assets priced by hand. 15 samples
per case, taking turns, with prices from a server on the same machine that answers at once
([raw samples](benchmarks/desktop-revamp-bundle-linux-x64.json)).

| Command | 1,000 entries, before | after | 5,000 entries, before | after |
| --- | ---: | ---: | ---: | ---: |
| CLI readiness | 98 (79–173) | 66 (51–82) | 133 (118–153) | 78 (66–112) |
| `desktop snapshot --cached` | 168 (137–200) | 106 (89–113) | 246 (216–284) | 164 (144–181) |
| the same, activity already held | — | 93 (82–105) | — | 119 (96–145) |
| `desktop snapshot --fresh` | 259 (243–319) | 183 (170–207) | 327 (273–401) | 231 (210–292) |
| the same, activity already held | — | 173 (149–205) | — | 181 (157–215) |
| `buy` | 181 (134–213) | 91 (79–109) | 239 (193–327) | 100 (84–127) |
| `txn edit` | 169 (146–237) | 96 (84–115) | 238 (184–294) | 107 (91–124) |
| `desktop performance` | — | 102 (94–111) | — | 141 (128–151) |
| `desktop invest` | — | 75 (68–83) | — | 91 (83–97) |

These are engine times on Linux. The Mac app, its decoding and its drawing weren't timed.

## The Mac app's own work

Measured 2026-12-23. After each refresh, the app decoded the whole ledger again and redrew the window,
and each letter typed in Activity's search went through every entry with Foundation's text search. It
now keeps the entries for as long as the ledger's revision is the same, redraws only what changed, and
searches one block of folded text.

The first table is the main thread's work, drawing included, with the app open on a fictional ledger of
5,000 entries: a refresh that finds nothing new, and going to the workspace from Overview (to Overview, from
Income). Before (`0f9d7f9`, the old design) and after (`d2e21e4`, the new one) took turns on GitHub `macos-26`
runners, five runs each on two of them, and each run took the median of six. Tax and Performance had their
reports already, and the sales of one security were showing in Tax. The table shows the median of the ten
runs in milliseconds of processor time (observed min–max).

| Workspace | Refresh, before | after | Opening, before | after |
| --- | ---: | ---: | ---: | ---: |
| Overview | 48 (41–62) | 22 (12–25) | 97 (74–133) | 121 (110–189) |
| Performance | — | 20 (11–26) | — | 82 (76–116) |
| Holdings | 99 (83–125) | 19 (17–23) | 222 (192–358) | 245 (185–357) |
| Allocation | 32 (27–42) | 21 (11–25) | 53 (39–70) | 91 (75–102) |
| Watchlist | 49 (36–57) | 21 (12–24) | 79 (66–108) | 119 (103–176) |
| Activity | 152 (132–202) | 20 (12–24) | 242 (209–322) | 201 (148–255) |
| Accounts | 27 (19–35) | 19 (11–24) | 65 (54–81) | 109 (90–166) |
| Income | 26 (24–34) | 20 (12–25) | 41 (36–61) | 95 (88–139) |
| Tax | 167 (144–207) | 24 (14–29) | 237 (214–323) | 179 (164–307) |
| Automation | 59 (52–77) | 36 (21–44) | 97 (77–129) | 112 (90–275) |

The title, the lines at the bottom of the sidebar and the notices still follow each refresh as it starts and
ends, and Automation redraws every time, because its list of runs is new. Nothing in the toolbar comes or
goes, since macOS would lay all of it out again. Most of the saving in Holdings and Activity came
from `SideBySide`: SwiftUI measured each arrangement of the bar above the table again with every redraw of the
window.

Activity and Tax open sooner than in the old design, and Holdings takes about as long: with both versions open
on one runner and asked in turn, 23 times each, it took 372 ms before and 378 after. The other workspaces take
about 15 to 55 ms longer, because they show more. Income, for one, gained a table of what each holding paid.
SwiftUI builds and measures every row of a short table as its page opens. Only the rows of Tax's longest
lists, its sales and its denied losses, wait until they're scrolled to: the page's height is a guess until
then, so the others don't.

The second table, measured 2026-12-22, is the work behind that. Reading a refresh happens off the main thread;
searching and writing out Tax don't. Both versions of the app's model files (`24d1617` and `097674f`) were
compiled with Swift 6.2 `-O` and ran on the same 4-vCPU x86_64 Linux sandbox, alternating, five times each on
fictional ledgers. Each run took the median of 11 samples. The table shows the median of the five runs in
milliseconds (observed min–max).

| Work | Entries | Before | After |
| --- | ---: | ---: | ---: |
| Read a refresh, ledger unchanged | 5,000 | 75 (70–97) | 13 (11–14) |
| The same, entries left out by the engine (`--known-revision`) | 5,000 | 75 (70–97) | 5.9 (5.1–7.3) |
| Read a refresh, ledger unchanged | 20,000 | 292 (273–327) | 32 (31–40) |
| The same, entries left out by the engine | 20,000 | 292 (273–327) | 5.3 (5.2–5.7) |
| Read the ledger the first time, or once it changed | 5,000 | 75 (70–80) | 87 (77–88) |
| The same | 20,000 | 286 (266–311) | 326 (311–343) |
| Search Activity, per letter | 5,000 | 7.1 (6.7–7.5) | 0.05 (0.05–0.08) |
| Search Activity, per letter | 20,000 | 36 (28–44) | 0.21 (0.21–0.24) |
| Write out a year's 292 sales in Tax | 20,000 | 12 (10–16) | 2.7 (2.7–4.5) |

Reading a changed ledger takes longer because it now prepares the search as well, off the main
thread; the first letter typed used to wait 14 ms (5,000 entries) or 52 ms (20,000) for that. Linux uses another
build of Foundation than the Mac, so this table compares the two versions and doesn't say how long a Mac
takes. Every run of both tables is in [mac-app-work.json](benchmarks/mac-app-work.json).
