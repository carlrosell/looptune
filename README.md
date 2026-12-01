# LoopTune

A native macOS app (and CLI) that analyzes your Nightscout data and recommends
tuned insulin pump settings — basal schedule, insulin sensitivity factor (ISF),
and carb ratio (CR) — using the **Loop algorithm's** own models (exponential
insulin models, dynamic carb absorption, insulin counteraction effects).

LoopTune is to [Loop](https://loopkit.github.io/loopdocs/) what
[nighttune](https://github.com/houthacker/nighttune) /
[AutotuneWeb](https://github.com/MarkMpn/AutotuneWeb) are to OpenAPS/oref0:
it replays your historical CGM, insulin, and carb data through the algorithm's
own physiological models and suggests settings that better explain what
actually happened.

> ⚠️ **Medical disclaimer**
>
> LoopTune is an experimental analysis tool. It is **not** a medical device
> and its output is **not** medical advice. Never apply recommended settings
> blindly — review every suggestion with your diabetes care team, change one
> setting at a time, and monitor closely. Use entirely at your own risk.

## Why a Loop-specific tool?

oref0 autotune's output is not valid for Loop users: the two systems use
different insulin models (Loop's 6-hour exponential curve vs oref0's 5-hour DIA)
and define ISF differently, so a Loop ISF is typically 2–3× the equivalent
oref0 correction factor. LoopTune computes glucose *deviations* using the **real
[LoopKit `LoopAlgorithm`](https://github.com/LoopKit/LoopAlgorithm) package** —
Loop's exact models — and layers an autotune-style tuning pass on top, so the
recommendations are expressed in Loop's own terms.

See [PLAN.md](PLAN.md) for the full design, rationale, and current status.

## How it works

```
Nightscout ─▶ Ingest ─▶ Replay (LoopAlgorithm) ─▶ Tune ─▶ Recommend
   CGM,        domain     per-5-min deviations      basal/    guardrail-clamped
   insulin,    model      = observed − modeled       ISF/CR    suggestions with
   carbs,                 insulin − modeled carbs     tuners    change tiers
   profile
```

Windows longer than one day are tuned with **day-by-day chaining** (oref0's
model): each day's tuned profile seeds the next day's replay, while your pump
profile stays fixed as the safety-cap baseline, so recommendations can never
drift beyond ±20–30% of your actual settings no matter how many days are
analyzed. Per-hour **"days missing"** counts show how much real data sits
behind each basal hour. Profile changes take effect at their exact timestamps,
and periods where an override changes insulin needs are excluded and reported.
ISF and carb ratio are tuned independently for every time block already
configured in Loop. When Loop has one all-day value for either setting,
LoopTune suggests the same time blocks for both, set with **Blocks** in the
person's settings (CLI: `--blocks meals|six-hours|6,10,14`) as any number of start
hours. The default is meal blocks 06–10, 10–14 and 14–06. A block that crosses
midnight is entered in Loop at 00:00 and at its own start, with one value.
A basal hour or block without enough evidence of its own gets no
recommendation: LoopTune shows your pump value and a value interpolated from
the nearest blocks with evidence, marks it as insufficient data in the app,
report, JSON and Loop schedule, and leaves the choice to you
([ADR 0011](adr/0011-insufficient-evidence-blocks.md)).
Evidence is measured in CGM time, so one-minute and five-minute sensors carry
the same weight, and the trailing glucose trend covers 20 minutes at any
cadence. Evidence counts are five-minute intervals of CGM time. An analysis
requires at least one hour of usable evidence. Within that analysis, each ISF
block needs 50 minutes of usable ISF evidence. A carb-ratio block needs at least
one complete meal period: from a logged meal until its carbs are gone and most
of the insulin has acted. As in oref0, the carb ratio compares the carbs with
all insulin given in that period plus any correction still needed at the end,
so insulin Loop adds while glucose stays high after a meal counts toward it.
The app can also show each setting changed on its own (basal only, ISF only, or
carb ratio only) next to the all-settings report.

## Validation status

Selected tuning math is pinned to the reference implementation by **golden
parity fixtures**: on three crafted, pre-categorized scenarios, the ISF and
basal tuners reproduce the output of oref0's real `autotune` JavaScript to
within 0.001, including its rounding and smoothing quirks. LoopTune itself does
not smooth basal hours without evidence; the parity tests use an oref0 mode for
that step ([ADR 0011](adr/0011-insufficient-evidence-blocks.md)). The fixtures do not
cover carb-ratio tuning, categorization, or replay. See
[the fixture README](Tests/LoopTuneKitTests/Fixtures/oref0/README.md) for the
oracle's scope and the regeneration commands. The forward model is the
unmodified LoopKit `LoopAlgorithm` package. That said, **LoopTune as a whole
has not been clinically validated** — parity with reference code is an
engineering guarantee, not a medical one.

## Usage

### CLI

```sh
swift build
LOOPTUNE_TOKEN='<access-token>' \
  .build/debug/looptune tune https://your-site.example.com --days 7 --insulin novolog
# --token also works, but an environment variable avoids exposing the token
# in process arguments.
# --units mmol   (or mgdl; default "auto" uses your site's own unit)
# --json         for machine-readable output
```

`looptune fetch <url>` prints a diagnostic summary (sample counts, timezone,
units, auth status) without tuning.

Each run retrieves every glucose entry and treatment in its window, splitting
any query that returns 1,000 or more records in case a server capped it, and
fetches profile history back to the settings active at the earliest replay
input. If either cannot be retrieved completely, the run fails instead of
analyzing partial data
([ADR 0005](adr/0005-complete-nightscout-fetches.md)).

Fetched days are cached locally (`~/Library/Application Support/LoopTune/DayCache`,
one JSON file per site and UTC day). Sites are kept apart by scheme, host, and
port, so `http://localhost:1337` and `http://localhost:8080` never share cached
data. Days cached by older versions, which were keyed by hostname alone, are
deleted on the next run and refetched. Only completely retrieved days are
cached; days cached before completeness was recorded are refetched once. A day
is cached once it has been over for
24 hours — Loop edits treatments retroactively for about a day — and cached
days older than 30 days are deleted automatically. Pass `--no-cache` to bypass
the cache; delete the directory to reset it. Cache and run-history directories
are owner-only (`0700`), and their health-data JSON files are `0600`.

Requests use HTTPS; plain HTTP is accepted only for `localhost` and loopback
addresses. Redirects are followed only within the same scheme, host, and port,
so credentials never reach another site. A site that redirects elsewhere,
including from `http` to `https`, fails until you enter its final address.

### App

```sh
swift run LoopTuneApp
```

The app starts in **People** (⇧⌘P): one entry per person, each with their
Nightscout site, access token (kept in the Keychain), history length, insulin
type, time blocks, glucose unit (mmol/L or mg/dL) and in-range limits (for
example 4.0–8.0 mmol/L; they set the daily in-range % and the chart lines, not
the suggestions). **New Person** (⌘N) or **⋯ ▸ Edit** opens the settings
sheet; **Open** gives that person their own window with only their analyses,
and the app reopens the last person on launch. Click Analyze there.
The results view shows an hourly CGM percentile profile, time-of-day ISF and
carb-ratio tables, a pump-vs-tuned basal chart, per-hour data coverage, and the
full basal table with days-missing confidence. Every glucose value in a
person's window uses the unit from their settings, which defaults to the usual
unit for this Mac's region. Your access token is stored per host and port in the login Keychain;
paths, fragments, and pasted query tokens are stripped before the URL is
remembered.

## Development

- Work coordination uses repo-local [coordinator, worker, and lander skills](AGENTS.md),
  [GitHub task issues](https://github.com/carlrosell/looptune/issues?q=is%3Aissue%20is%3Aopen%20label%3Atask),
  and [architecture decision records](adr/README.md). Read the
  [workflow](docs/coordination.md) and run `python3 tools/status.py --no-local`
  for current task state. The [repository audit](docs/code-reviews/2026-10-12-repository-audit-review.md)
  links each finding to its remediation issue.
- `swift build` / `swift test` (371 tests across 64 suites)
- `LOOPTUNE_REDIRECT_STRESS=5000 swift test --filter RedirectStressTests/fakeSites`
  runs rounds of concurrent redirects through the real `URLSessionTransport`
  (#41). The suite is skipped unless the variable sets a round count. The
  `loopbackServers` case uses real local servers and is slower, so use about
  50 rounds for it.
- `scripts/dev.sh` — watch mode: rebuilds and relaunches the app on every
  save (the app restores its state on launch, so a relaunch is nearly free);
  pass `release` for an optimized build
- For real workloads build with optimizations: `swift run -c release LoopTuneApp`
  (debug builds are 5–10× slower on the replay math)
- Depends on `LoopKit/LoopAlgorithm` (pinned by revision — the repo has no tags)
- Dependency resolution is committed in `Package.resolved`; ArgumentParser is
  pinned exactly.
- Reference repos and research notes live under `references/` (gitignored)
- Completed review records live in [docs/code-reviews/](docs/code-reviews/);
  the archive includes the file-by-file whole-application review ledger and
  verification evidence.

## License

[MIT](LICENSE)
