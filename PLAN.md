# LoopTune — Implementation Plan & Status

> Living document. Every phase has a **status** and a checklist. Update the
> status table and the phase checklists as work lands. Keep the "Status log"
> at the bottom append-only so we can always see how we got here.

Task ownership and PR state follow the [coordination workflow](docs/coordination.md).
Durable decisions live in [ADRs](adr/README.md). The
[2026-10-12 audit](docs/code-reviews/2026-10-12-repository-audit-review.md) links
all 20 findings to their remediation issues and records each finding's status.

---

## 1. Vision

A native macOS app (SwiftUI + Swift Package Manager) that fetches a Loop user's
Nightscout history (CGM, insulin, carbs, overrides, profile) and recommends
tuned therapy settings — **basal schedule, insulin sensitivity factor (ISF),
and carb ratio (CR)** — by replaying that history through **Loop's own
algorithm models**, not oref0's.

It is the Loop-native analogue of [AutotuneWeb](https://github.com/MarkMpn/AutotuneWeb)
and its successor [nighttune](https://github.com/houthacker/nighttune), which
wrap oref0 autotune for OpenAPS/AndroidAPS users.

### Why not just run oref0 autotune (like nighttune does)?

The reference research (see `references/notes/`) makes the case concrete: oref0
autotune's output is **not valid for Loop users** because the two systems use
different physiological models. Specifically:

- **Insulin model mismatch.** oref0 clamps DIA to 5 h (300 min); Loop uses a
  6 h (360 min) exponential curve and defines ISF as the drop from 1 U over the
  *full* 6 h. Consequence: a correct Loop ISF is typically **2–3× larger** than
  the equivalent oref0/pre-Loop correction factor. Transplanting oref0's ISF/CR
  into Loop under-doses corrections — a safety problem. (Source: Loop and Learn,
  loopdocs prediction; `references/notes/07-prior-art.md` §2d.)
- **Temp-basal / autobolus upload semantics.** Loop's Automatic Bolus delivers
  up to 40% of needed insulin as discrete boluses, and Omnipod pulse timing
  distorts the `amount` field oref0 doesn't fully consume — so oref0 mis-splits
  basal vs ISF for Loop data. (oref0 issue #1362; `07-prior-art.md` §2a–2c.)
- **No UAM in Loop.** Loop requires carb entries and uses dynamic absorption;
  oref0's UAM handling doesn't correspond to anything Loop does.

**LoopTune's key idea:** compute the per-5-minute glucose *deviations* (insulin
counteraction effect minus modeled carb effect) using the **real LoopKit
`LoopAlgorithm` Swift package** — Loop's exact exponential insulin model,
dynamic piecewise-linear carb absorption, and ICE pipeline — and then apply an
**autotune-style tuning layer** (adapted from oref0's well-understood
categorization + adjustment math) on top of those Loop-native deviations. The
result is a recommendation expressed in Loop's own model, so it is semantically
valid to enter into Loop's therapy settings.

> This is a novel synthesis: oref0's *tuning structure* over LoopAlgorithm's
> *forward model*. No prior tool does exactly this (the defunct LoopKit `Learn`
> app replayed effects but never shipped a settings tuner — `07-prior-art.md` §3).

### Non-goals

- Not a medical device; **never auto-applies** settings. Advisory only, with
  loud disclaimers and mandatory human review (matches Loop's design philosophy
  of user-controlled therapy settings).
- No pump/loop control, no writing back to Nightscout in v1 (a later, clearly
  gated "upload as new profile" feature is possible — nighttune has it — but
  off by default and out of the initial scope).
- Does not tune DIA/insulin-peak or targets (Loop doesn't let users edit the
  insulin model in-app, and targets are a personal/clinical choice).

---

## 2. High-level architecture

```
┌─────────────────────────────────────────────────────────────────┐
│ LoopTuneApp (SwiftUI macOS)      LoopTuneCLI (headless, testable) │
└───────────────┬─────────────────────────────┬───────────────────┘
                │                             │
                ▼                             ▼
┌─────────────────────────────────────────────────────────────────┐
│                          LoopTuneKit                             │
│                                                                   │
│  Nightscout/    HTTP client, auth (token/api-secret/JWT), DTOs,   │
│                 per-day windowed fetch, same-origin redirects     │
│      │                                                            │
│      ▼                                                            │
│  Ingest/        NS DTO → domain model; profile schedule expansion │
│                 (timezone/DST) into AbsoluteScheduleValue; temp-  │
│                 basal→dose volume; suspend materialization; carb  │
│                 dedupe/overlap-trim; override exclusion            │
│      │                                                            │
│      ▼                                                            │
│  Replay/        For each 5-min datum: build LoopAlgorithm windows │
│                 and compute deviations = ICE − carbEffect using   │
│                 the real LoopAlgorithm package (Loop's models)    │
│      │                                                            │
│      ▼                                                            │
│  Tune/          Categorize each datum (basal/ISF/CSF/UAM), then   │
│                 tune basal schedule + ISF + CR with day-chaining  │
│                 and safety caps (autotune-adapted logic)          │
│      │                                                            │
│      ▼                                                            │
│  Recommend/     Recommendation model: per-parameter pump vs tuned │
│                 value, day-count/confidence, change tier, Loop    │
│                 guardrail clamping                                 │
│                                                                   │
│  Support/       LoopUnit bridging, timezone, errors, logging      │
└─────────────────────────────────────────────────────────────────┘
                │
                ▼
        depends on  →  LoopKit/LoopAlgorithm  (pinned by revision)
                       apple/swift-argument-parser (CLI)
```

**Dependencies:** `LoopAlgorithm` is pinned by commit `2f5c630…` because the
repository publishes no version tags. Swift Argument Parser is pinned to 1.8.2,
and both resolutions are committed in `Package.resolved`. Platform floor is
**macOS 14** (LoopAlgorithm requires 13; we take 14 for modern
SwiftUI/Observation).

---

## 3. The LoopTune algorithm (the heart)

Adapts oref0 autotune (`references/notes/03-oref0-autotune.md`) but replaces its
internal IOB/BGI/deviation computation with LoopAlgorithm output
(`references/notes/04-loopalgorithm.md`). Reference oref0 numbers are the
starting point; each is a tunable constant we can validate against golden data.

### 3.1 Deviation computation (Loop-native — this is the big departure)

For a replay window, use LoopAlgorithm's public pipeline (all verified public in
`04-loopalgorithm.md` §5, Option B):

```
annotated  = doses.annotated(with: basalSchedule)               // [BasalRelativeDose], nets temps vs scheduled
insulinFx  = annotated.glucoseEffects(insulinSensitivityHistory: isf, from:…, to:…)
ice        = glucose.counteractionEffects(to: insulinFx)        // [GlucoseEffectVelocity], mg/dL/s
statuses   = carbEntries.map(to: ice, carbRatio: cr, insulinSensitivity: isf)   // dynamic absorption
carbFx     = statuses.dynamicGlucoseEffects(from:…, to:…, carbRatios: cr, insulinSensitivities: isf)
deviations = ice.subtracting(carbFx)                            // [GlucoseEffect] per ~5-min CGM interval, mg/dL
```

`deviations[i]` = observed BG change minus (insulin-modeled + carb-modeled)
change over that interval, in mg/dL — **exactly the autotune "deviation" but
computed with Loop's insulin curve and Loop's dynamic carb absorption**.
`ice` velocities are mg/dL/**s** (× 300 for per-5-min mg/dL). We also derive per
datum, from LoopAlgorithm, the equivalents of the oref0 quantities:

| oref0 quantity | LoopTune source |
|---|---|
| `BGI` (insulin-only ΔBG/5m) | difference of consecutive `insulinFx` cumulative values |
| `deviation` | `deviations[i]` (per-interval, already carb-adjusted) |
| `avgDelta` | mean five-min glucose delta over the trailing 20 minutes of CGM time (oref0's four five-min deltas, at any cadence) |
| `iob.activity`, `iob.iob` | `insulinOnBoardTimeline(…)` + activity via `insulinFx` slope |
| `basalBGI` | `scheduledBasal(t) × ISF(t) / 60 × 5` (same formula) |
| COB / CSF | LoopAlgorithm `dynamicCarbsOnBoard` / CarbStatus (Loop's model, replaces oref0's `min_5m_carbimpact` decay) |

> **Design note.** oref0 decays COB with a crude `min_5m_carbimpact` floor.
> LoopAlgorithm already produces observed carb absorption from ICE. LoopTune uses
> LoopAlgorithm's COB directly and does **not** reintroduce `min_5m_carbimpact`;
> the "absorbing/meal" categorization keys off LoopAlgorithm COB > 0 and
> CarbStatus activity instead. (Open question OQ-2 below.)

### 3.2 Categorization (adapted from `categorize.js`)

Per 5-min datum, in priority order (oref0 §1.5, `03-oref0-autotune.md`):

1. **CSF (meal)**: LoopAlgorithm COB > 0, or still absorbing (IOB > basal/2 and
   deviation > 0), or inside a meal period (COB > 0 until COB = 0 and
   IOB < basal/2, the carb ratio's period). Loop's dynamic absorption
   "finishes" carbs early, so without the meal period a slow meal's continued
   rise would fall into UAM and then basal (`mealPeriodIsMeal`, default on).
2. **UAM**: `iob > 2×basal || deviation > 6`. Since **Loop has no UAM**, default
   policy is `categorizeUAMAsBasal = true` (nighttune's default is also true) —
   but we keep the reassignment logic (lowest-50% deviation retention) available
   and documented, because unlogged carbs still happen. (OQ-3.)
3. **basal vs ISF**: `if basalBGI > −4×BGI → basal`; else if
   `avgDelta > 0 && avgDelta > −2×BGI → basal`; else **ISF**.

Clamps preserved: skip datum if BG < 40 or BG[i+4] < 40; zero positive
deviations when BG < 80 (post-hypo rebound guard).

### 3.3 Parameter tuning (adapted from `autotune/index.js`)

Each datum is one CGM interval. Its deviation and BGI are five-minute rates.
Sums and medians weight each datum by its duration in five-minute intervals,
evidence minimums compare CGM time rather than readings, and evidence is
reported in five-minute intervals
([ADR 0007](adr/0007-measure-tuning-evidence-by-cgm-duration.md)).
Regular five-minute data gives every datum weight 1, as in oref0.

- **Basal (per hour, 24 slots):** `basalNeeded(h) = 0.2 × Σdeviations(h) / ISF`.
  Positive → add `basalNeeded/3` to hours h−3, h−2, h−1 (wrap mod 24); negative →
  scale those 3 hours by `1 + basalNeeded/threeHourSum`. Then clamp each hour to
  `[pumpRate(h)×autotuneMin, pumpRate(h)×autotuneMax]`. An hour that no basal
  evidence informs keeps its current rate and counts as a day missing; oref0's
  `0.8×orig + 0.1×lastAdjusted + 0.1×nextAdjusted` smoothing is replaced by the
  interpolated alternative in §3.6 (kept only as a parity-test mode). Hours
  evaluated in **profile timezone**.
- **ISF (per configured Loop block):** per ISF datum
  `ratio = 1 + deviation/BGI`; `fullNewISF = ISF × median(ratios)` (needs ≥10
  usable five-minute intervals, or 50 minutes, in that block; otherwise the
  block has insufficient data and keeps the pump value with an interpolated
  alternative, §3.6); optional blend toward pump ISF via `adjustmentFraction`
  (default 1.0 = none);
  `newISF = 0.8×ISF + 0.2×adjustedISF`; clamp
  `[pumpISF/autotuneMax, pumpISF/autotuneMin]`. LoopTune preserves the pump's
  existing time boundaries and does not invent new schedule blocks. A flat
  profile retains exact single-value oref0 parity.
- **Carb Ratio (per configured Loop block):** oref0's meal-period method
  (`categorize.js` CR periods, `autotune/index.js` totalCR). A period runs from
  the first sample with COB > 0 until COB = 0 and net IOB < basal/2; stacked
  meals share it; periods under an hour, cut by a CGM gap, or still open at
  the segment end are dropped. Per period, needed insulin =
  `IOB at start + net insulin delivered (boluses, temps vs schedule) +
  (end BG − start BG) / replay ISF`; periods with needed ≤ 0 are dropped.
  A block's `fullNewCR = Σcarbs / Σneeded` over periods whose first meal was
  entered in it, capped 0.7×–1.2× pump, then a 20% step. This counts the
  insulin Loop adds when glucose stays high after a meal, and does not depend
  on the tuned ISF. (It replaced a CSF-residual method: Loop's dynamic
  absorption fits the early meal rise exactly, so residuals were biased low
  and the late rise landed in basal.) **Absolute CR bounds use Loop
  guardrails (4–28 recommended, 2–150 absolute), not oref0's 3–150.**

### 3.4 Day chaining & weighting

Run prep+tune per local day chronologically; each day's tuned profile seeds the
next (oref0 model). No explicit averaging — the 20% step yields implicit
exponential recency weighting (`0.2 × 0.8^(k−1)`). All safety caps are computed
against the **fixed pump profile** so multi-day drift is bounded regardless of
window length. Default window 7 days (max 30), matching AutotuneWeb/nighttune.

### 3.5 Safety caps & guardrails

- Per-run multipliers vs pump profile: `autotuneMax = 1.2`, `autotuneMin = 0.7`
  (basal, CR, CSF); ISF inverted (`/0.7`, `/1.2`).
- **Loop guardrails** clamp the final recommendation (from LoopKit
  `Guardrail+Settings.swift`, `07-prior-art.md` §5): Basal 0.05–30 U/hr; ISF
  abs 10–500, rec 16–399 mg/dL/U; CR abs 2–150, rec 4–28 g/U; suspend threshold
  67–110. Present a value outside *recommended* but inside *absolute* with a
  yellow warning; at the absolute limit, red.
- **Change tiers** (from AutotuneWeb): yellow when |Δ| ≥ 10%, red when
  Δ ≥ +20% or ≤ −30%.
- **Confidence:** per basal hour and per parameter, show days-of-real-data vs
  interpolated (AutotuneWeb's green/red strip). Downweight/flag meal-dominated
  basal hours (they get flattened — `03` pitfalls).

### 3.6 Blocks without sufficient evidence

[ADR 0011](adr/0011-insufficient-evidence-blocks.md). A basal hour, ISF block
or carb-ratio block whose tuner found no usable evidence (or rejected its
computation) on every day of the final settings period has **insufficient
data**. LoopTune makes no recommendation for it: the recommended value is the
pump value, and the value the tuner carried forward is never shown. Beside it,
every output shows an **interpolated alternative** and its sources, and the
user chooses which to enter:

- nearest evidence-backed block before and after, wrapping at midnight,
  weighted by the time between block midpoints;
- one evidence-backed block in the schedule → its value;
- none, or a single-block schedule → no alternative, pump value only;
- ISF and carb ratio: capped to the block's pump-relative limits, then Loop's
  guardrails; basal: Loop's guardrails, then the hour's limits, then rounded to
  the pump increment like a recommendation.

The alternative's change tier and guardrail status are relative to the pump
value and labelled as the alternative's. The pump value is shown at its stored
precision wherever it is a choice. JSON keeps its existing keys (`recommended` =
pump value) and adds `evidenceStatus`, `interpolated`, `note` and a top-level
`insufficientData` summary; the Loop schedule keeps the pump rate and marks the
entry with both values. The basal chart draws no LoopTune line for these hours:
they are shaded and the alternative is dashed.

---

## 4. Data model (domain types in `Model/`)

- `NightscoutProfile` / `TunableProfile` — basal/ISF/CR/target schedules +
  timezone + units + loop settings (dosingStrategy, suspend threshold, max
  basal/bolus). Schedules stored as time-of-day; expanded to
  `AbsoluteScheduleValue<…>` timelines per day for LoopAlgorithm.
- `GlucoseSample` (mg/dL, provenance constant for replay), `DoseRecord`
  (bolus/tempBasal/suspend → LoopAlgorithm `FixtureInsulinDose` with absolute
  volume), `CarbRecord` (grams + absorptionTime), `OverridePeriod`.
- `DeviationSample` — timestamp, BG, avgDelta, BGI, deviation, IOB, COB,
  category, meal/uam flags.
- `TuningResult` — tuned basal schedule, ISF, CR, plus per-parameter
  `Recommendation { pumpValue, tunedValue, changePercent, tier, daysMissing,
  guardrailStatus }`.

Persistence uses the LoopAlgorithm **Fixture** Codable types (the non-Fixture
`AlgorithmOutput` is Encodable-only — `04` pitfalls), so replay inputs/outputs
serialize cleanly for golden tests.

---

## 5. Reference-parity & correctness strategy

The reference repos are production-grade; we mine them for exact numbers and use
them as oracles:

1. **LoopAlgorithm golden fixtures.** Reuse the package's own JSON fixture format
   (`AlgorithmInputFixture` / `LoopAlgorithmRunner`). Our replay must reproduce
   LoopAlgorithm's `insulinCounteraction` / effects bit-for-bit for shared
   inputs (they're the same package — this validates our *wiring*, not the math).
2. **oref0 tuning parity harness.** Port a handful of oref0
   `autotune.<date>.json` → `newprofile.<date>.json` cases as fixtures and check
   our tuning *structure* matches oref0 when fed oref0-style deviations (isolates
   tuning-logic bugs from model differences).
3. **Nightscout DTO fixtures.** Capture real-shaped (anonymized) NS documents
   from the formats documented in `06` and round-trip them through Ingest.
4. **Property tests.** Guardrail clamping, timezone/DST bucketing, temp-basal
   overlap trimming, unit conversion (mmol×18), schedule expansion.

---

## 6. Phased plan & status

Status legend: ⬜ not started · 🟡 in progress · ✅ done · ⏸️ blocked

| # | Phase | Status |
|---|-------|--------|
| 0 | Repo, package scaffold, CI, dependency wiring | ✅ |
| 1 | Domain model + LoopAlgorithm bridging types | ✅ |
| 2 | Nightscout client (auth, endpoints, windowed fetch) | ✅ |
| 3 | Ingest: NS → domain (profile expansion, doses, carbs, TZ) | ✅ |
| 4 | Replay: deviation computation via LoopAlgorithm | ✅ |
| 5 | Tune: categorization + basal/ISF/CR tuning + chaining | ✅ |
| 6 | Recommendations: guardrails, tiers, confidence | ✅ |
| 7 | CLI end-to-end (`fetch` / `tune`) | ✅ |
| 8 | SwiftUI app (wizard + results + charts) | ✅ |
| 9 | Hardening: golden fixtures, edge cases, security, docs | ✅ |

### Phase 0 — Scaffold ✅
- [x] Git repo, MIT license, README, .gitignore
- [x] Private GitHub repo `carlrosell/looptune`, pushed
- [x] SwiftPM package: `LoopTuneKit` lib + `looptune` CLI + `LoopTuneApp`
- [x] Depend on pinned `LoopAlgorithm`; `swift build` + `swift test` green
- [x] GitHub Actions CI (build + test on macOS)
- [x] Clone reference repos + capture research notes under `references/notes/`

### Phase 1 — Domain model + bridging ✅
- [x] `GlucoseSample`, `DoseRecord`, `CarbRecord`, `OverridePeriod`, `TherapyProfile`
- [x] Time-of-day schedule types (basal/ISF/CR/target) with `value` coercion (`DailySchedule`)
- [x] Expansion to `AbsoluteScheduleValue` timelines honoring timezone/DST
- [x] `GlucoseUnit` mmol↔mg/dL + `NightscoutTimeZone` (ETC/GMT sign inversion)
- [x] Adapters from domain doses/carbs/glucose to LoopAlgorithm fixture types
- [x] `InsulinType` (Sendable mirror of `FixtureInsulinType`)
- [x] Unit tests: schedule expansion, DST spring-forward, unit conversion, TZ parsing (25 tests green)

### Phase 2 — Nightscout client ✅
- [x] URL normalization (strip pasted paths/query/fragment)
- [x] Auth: `?token=`, `api-secret` (SHA-1 hex via CryptoKit); JWT deferred (token covers reads)
- [x] Auth probe `/api/v1/experiments/test` (`checkAuthorized`)
- [x] Endpoints: entries/sgv, treatments, profile history, status
- [x] Windowed fetch (epoch-ms entries, ISO treatments) + explicit `count`
- [x] Lenient DTOs (string numbers, bools, fractional-second + epoch dates)
- [x] Injectable `NightscoutTransport` + stub-based tests (39 tests green)
- [ ] devicestatus endpoint + JWT (deferred — not needed for core tuning)
- [x] Per-day fetch orchestration with dose/carb/glucose lookback padding (implemented in pipeline/cache)
- [x] Complete fetches: saturated range queries are split, profile history reaches the earliest replay input, and incomplete data fails the run ([ADR 0005](adr/0005-complete-nightscout-fetches.md))

### Phase 3 — Ingest ✅ (core)
- [x] Profile doc → `TherapyProfile` (store[defaultProfile], TZ incl. ETC/GMT sign inversion, mmol→mg/dL for ISF/targets/suspend threshold)
- [x] Temp Basal → effective rate (`amount/duration` preferred; else `rate`/`absolute`); suspend (rate 0 / reason) → suspend dose
- [x] Overlap trimming (sort, clip to next start, drop zero-length); skip percent temps lacking absolute rate
- [x] Bolus → dose (delivered `insulin`; automatic flag; square via `duration`)
- [x] Carb Correction / Meal Bolus → `CarbRecord` (absorptionTime default 3h; ±2s dedupe)
- [x] Override periods → scale factor + correction range; indefinite closed at next override
- [x] Glucose entries → samples (filter <39, sort, dedupe)
- [x] Tests: mmol conversion, overlap trim, suspend, dedupe, indefinite override (53 tests green)
- [x] Profile-history alignment at exact `startDate` changes
- [x] Fill scheduled-basal gaps for LoopAlgorithm annotation

### Phase 4 — Replay ✅ (core)
- [x] Coverage-safe schedule timelines spanning all inputs + insulin tail (avoids `preconditionFailure`)
- [x] Pipeline: `annotated(fillBasalGaps)` → `glucoseEffects` → `counteractionEffects` → carb `map(to:)` → `dynamicGlucoseEffects`
- [x] Per-interval deviation = observed ΔBG − modeled insulin ΔBG − modeled carb ΔBG
- [x] `DeviationSample` with deviation, insulin effect (BGI), avgDelta, IOB, COB
- [x] Constant glucose provenance for ICE continuity; sorted fixture arrays
- [x] `CumulativeEffectLookup` (interpolated, off-grid CGM timestamps)
- [x] Guards: skip BG<40, long CGM gaps (>20min), post-hypo rebound zeroing
- [x] Tests: no-insulin (deviation = ΔBG), bolus (10-min delay then negative effect), carb absorption, gap skipping (63 tests green)
- [ ] `PrecomputedInsulinInput` fast path — optional future optimization; the current tuner does not sweep candidates

### Phase 5 — Tune ✅
- [x] Categorizer (CSF/UAM/basal/ISF) with post-hypo + gap clamps
- [x] UAM reassignment policy (default UAM→basal for Loop)
- [x] Basal per-hour tuner (h−3…h−1 distribution) + unused-hour smoothing + pump-relative caps
- [x] ISF median-ratio tuner (≥10 pts, negative-ratio guard, adjustmentFraction, inverted caps)
- [x] CR tuner in **carb-sensitivity space** (Loop-native residual, not oref0 raw impact — see design note below)
- [x] `LoopTuner` orchestrator + `TuningOutput`; oref0-faithful percentile
- [x] Tests: math primitives, categorizer, all three tuners with sign checks (78 tests green)
- [x] Day-chaining harness (04:00 windows, exact profile-change splits, evolving profile, fixed pump cap baseline)
- [x] oref0 parity tests on ported prep→core fixtures
- [ ] Full CRData meal-period tuner (alternative to CSF method) — future

> **Design note (CR tuning).** oref0's CR method treats the meal-interval
> deviation as the carb impact itself. In LoopTune the replay already subtracts
> the modeled carb effect, so a CSF deviation is the carb-model *residual*. The
> tuner therefore works in carb-sensitivity space:
> `CSF_true = replayISF/currentCR + Σresidual/Σcarbs`, `CR = tunedISF/CSF_true`.
> A naive port (residual used as impact) moved CR the wrong way — caught by a
> sign test.

### Phase 6 — Recommendations ✅
- [x] Loop guardrail clamping + status (ok / outside-recommended / at-limit)
- [x] Change tiers (minimal / notable ≥10% / large ≥+20% or ≤−30%)
- [x] Per-parameter + per-hour untuned/"no data" flags; category counts
- [x] `TuningRecommendation` model + autotune-style text report with disclaimer
- [x] JSON serialization (`RecommendationJSON`)
- [x] Tests: guardrail clamp, tiers, end-to-end pipeline render (84 tests green)
- [x] Per-hour day-count confidence and evidence counts

### Phase 7 — CLI ✅
- [x] `looptune tune <url>` (full pipeline → table or `--json`)
- [x] `looptune fetch <url>` (diagnostic: counts, timezone, units, auth probe)
- [x] Config: URL, `--token`/`--api-secret`, `--days`, `--insulin` flags
- [x] `TuningPipeline` orchestrator (online fetch + offline inputs paths)
- [x] Verified end-to-end against a mock Nightscout server (`references/mock_nightscout.py`)
- [ ] `report` from saved JSON + golden CLI output tests (nice-to-have)

### Phase 8 — SwiftUI app ✅ (core)
- [x] `@Observable` `TuningViewModel` running the pipeline off the main actor
- [x] Split-view UI: connection/options form + results pane (idle/running/error/done)
- [x] Results: ISF/CR cards + basal table with pump vs tuned + tier coloring + "no data" flags
- [x] Prominent medical disclaimer banner
- [x] Builds and launches as a native macOS app (verified process starts)
- [x] Charts (basal curve and per-hour deviation coverage)
- [x] Keychain token storage per host/port; persisted URL sanitization
- [ ] Profile picker and snapshot/UI automation tests (future)

### Phase 9 — Hardening ✅ (core)
- [x] Two `coderabbit` CLI passes; all findings addressed (or documented as intentional)
- [x] Element-level array decoding with visible partial-corruption failure; DST spring-forward test; ETC/GMT cases
- [x] README usage docs; medical disclaimer everywhere output is produced
- [x] COB precompute perf fix (O(intervals) not O(intervals×carbs))
- [x] **Multi-day chained tuning** (`ChainedTuner`): 4am-local day windows, evolving
      profile, pump-anchored caps, per-hour days-missing + coverage accumulation,
      daily ISF/CR trajectories; pipeline chains any window > 1 day
- [x] **oref0 golden parity fixtures**: generated by running oref0's real
      `tuneAllTheThings` (commit 88cf032) via `scripts/generate-oref0-fixtures.js`;
      SensitivityTuner and BasalTuner match oref0 to ±0.001 on all scenarios after
      reproducing its exact rounding (3dp sums/rates, 2dp basalNeeded, 3dp p50) and
      smoothing quirks (forward pass, live-array reads, 0/23 defaults, no wrap)
- [x] **Charts in the app** (Swift Charts): basal pump-vs-tuned step chart + per-hour
      data-coverage bars; series colors validated with the dataviz palette validator
      in light and dark modes (blue/aqua categorical pair)
- [x] **Keychain storage**: token stored per-host in the login Keychain;
      URL/days/insulin remembered in UserDefaults; restored on launch, saved on
      successful runs
- [ ] `PrecomputedInsulinInput` fast path for 30-day sweeps (perf, only if needed)
- [ ] Snapshot/UI tests for the app (future)

---

## 7. Open questions / decisions to revisit

- **OQ-1 (settled).** Use LoopAlgorithm for the forward model + oref0-adapted
  tuning layer. Rationale in §1.
- **OQ-2.** Should categorization COB come purely from LoopAlgorithm's dynamic
  absorption, or do we keep a `min_5m_carbimpact`-style floor for robustness on
  sparse data? Leaning: pure LoopAlgorithm COB; revisit if meal periods look
  unstable on real data.
- **OQ-3.** UAM handling for Loop: default UAM→basal. Expose as an option?
  nighttune defaults `uam_as_basal = true`. Likely keep as an advanced toggle.
- **OQ-4 (settled).** Tune existing Loop ISF and carb-ratio schedule blocks
  independently. Preserve existing boundaries. Sparse blocks keep the pump
  value and offer an interpolated alternative (§3.6, ADR 0011).
  When Loop has one all-day value, suggest the same blocks for both settings,
  set per person as any list of start hours (default meal blocks 06–10,
  10–14 and 14–06).
- **OQ-5 (settled for v1).** Exclude intervals whose override changes insulin
  needs from basal/ISF/CR attribution and report the excluded sample count.
- **OQ-6.** Write-back to Nightscout as a new profile (nighttune has it). Out of
  v1 scope; if added, gate behind explicit confirmation + `api:profile:*` roles.

---

## 8. Status log (append-only)

- **2026-08-25:** Flat carb-ratio profiles now receive the same four six-hour
  suggestions as flat ISF profiles. Each carb-ratio block needs at least one
  eligible logged meal; empty blocks remain unchanged and are marked as having
  no data.

- **2026-08-25:** Flat ISF profiles now receive time-of-day suggestions at
  00:00, 06:00, 12:00, and 18:00. Each proposed block keeps the existing
  10-sample minimum and the same pump-relative safety caps. Existing multi-block
  schedules retain their configured boundaries.

- **2026-08-21:** Time-of-day ISF and carb-ratio tuning. The tuner now keeps
  the schedule blocks already configured in Loop and tunes each independently.
  ISF blocks require their own usable evidence; carb residuals follow the meal
  entry's CR block across absorption boundaries. Chained replay, diagnostics,
  saved runs, text/JSON output, and the macOS recommendations view all retain
  the resulting schedules. Older saved runs decode as one-block schedules.
  157 tests green.

- **2026-07-25** — Whole-application adversarial review completed. Every
  first-party file was read and tracked in
  `docs/code-reviews/2026-07-25-whole-application-review.html`. Fixed 15 findings
  spanning override attribution, exact profile-change timing, historical
  insulin models, minimum evidence, basal cap enforcement, irregular CGM
  normalization, strict Nightscout/profile validation, TLS and stale-token
  handling, dependency locking, complete treatment deduplication, private and
  traversal-safe persistence, diagnostic claims, disclaimers, UI failure
  visibility, and stale documentation. The suite now covers app URL handling,
  malformed/partial data, calculation boundaries, persistence permissions,
  backward-compatible saved runs, and recommendation safety.

- **2026-07-12** — Performance: chained tuning was quadratic (each day window
  replayed the entire multi-day dataset) and diagnostics added two more
  full-window replays. `ReplayEngine.trimmedInputs` now trims each replay to
  the physically relevant inputs (doses 18h back, carbs/glucose 10h back), the
  chained tuner and diagnostics both use it, and the diagnostics before/after
  replays run as concurrent child tasks. Benchmark (7 days, 5-min temp basals,
  debug build): tune 34.7s → 2.1s, diagnostics 8.7s → 2.4s (~10× overall).
  122 tests green — trimming preserves results exactly (insulin tail and carb
  absorption windows are fully covered by the lookbacks).

- **2026-07-04** — Run history + diagnostics tab. Completed runs are persisted
  (`RunStore`, one JSON per run under Application Support, newest-50 kept) and
  listed in the sidebar; selecting one reopens it. The detail pane is now two
  tabs: Recommendations and Data & diagnostics. `DiagnosticsBuilder` replays the
  window twice — current settings vs recommended — and reports the mean-absolute
  deviation improvement, per-hour before/after deviation (chart + flagged
  table), and per-day ingested-data summaries (CGM count, mean, TIR, boluses,
  insulin, carbs). `TuningRecommendation`/`RunDiagnostics`/`SavedRun` are
  Codable for persistence. 122 tests green.

- **2026-07-04** — Local day cache. `DayCache` stores raw Nightscout documents
  per site host and UTC day under Application Support, in wire format (DTOs
  gained symmetric `Encodable`). The pipeline fetches per day bucket, serves
  finished days from disk, never caches days younger than 24h (Loop's
  retroactive-edit window), dedupes boundary documents, and prunes days older
  than 30 days on every run. Used by the app and CLI (`--no-cache` opt-out).
  109 tests green; verified against the mock server (finished days cached,
  fresh days fetched live).
- **2026-07-04** — Repo initialized; scaffold (LoopTuneKit/CLI/App) builds and
  tests green against pinned LoopAlgorithm; CI added; pushed to
  `carlrosell/looptune` (private). Ran a 7-agent research workflow over
  nighttune, AutotuneWeb, oref0, LoopAlgorithm, loopdocs, Nightscout/Loop data
  formats, and prior art; distilled notes saved under `references/notes/`.
  Wrote this plan. Core architectural decision (OQ-1) settled: LoopAlgorithm
  forward model + oref0-adapted tuning.
- **2026-07-04** — Phase 1 done. Domain model (`GlucoseSample`, `DoseRecord`,
  `CarbRecord`, `OverridePeriod`, `TherapyProfile`, `InsulinType`) plus the
  reusable `DailySchedule` primitive with DST-correct expansion to
  `AbsoluteScheduleValue` timelines, `GlucoseUnit` conversions, and the
  `NightscoutTimeZone` parser (handles Loop's inverted-sign `ETC/GMT±N`). 25
  unit tests green, including a spring-forward DST case.
- **2026-07-04** — Phase 2 done. Read-only `NightscoutClient` with URL
  normalization, token/api-secret auth (SHA-1 via CryptoKit), an injectable
  `NightscoutTransport` for testing, entries/treatments/profile/status
  endpoints, and lenient DTOs that tolerate Nightscout's stringy numbers,
  fractional-second timestamps, and epoch/ISO date mixing. 39 tests green.
  Deferred: devicestatus + JWT (not needed for core tuning); per-day fetch
  orchestration folds into Phase 3.
- **2026-07-04** — Third CodeRabbit pass: only 2 findings (a README typo and
  `TherapyProfile.replacing` trapping instead of throwing) — both fixed. The
  review surface is converging: 20 findings in round 1+2, 2 in round 3.
- **2026-07-04** — Phase 9 core complete; all four remaining features landed.
  (1) Multi-day chaining: `ChainedTuner` implements oref0's day-chaining model
  with 4am-local windows and pump-anchored caps; surfaced as per-hour "days
  missing" in report/JSON/app. (2) oref0 golden parity: fixtures generated from
  oref0's real JS (`tuneAllTheThings`), and the Swift tuners now match to
  ±0.001 — including oref0's rounding and smoothing quirks. (3) Swift Charts in
  the results view (validated palette, light+dark). (4) Keychain token storage
  + settings persistence. 95 tests green; CLI verified end-to-end with a
  2-day chained run.
- **2026-07-04** — Phase 8 (core) + Phase 9 (partial). Native SwiftUI macOS app
  (`TuningViewModel` + split-view form/results, ISF/CR cards, basal table, and
  disclaimer) builds and launches. Second CodeRabbit pass addressed: categorizer
  gap-state reset, COB precompute, array-length precondition, basal guardrail
  status, off-main-actor compute; kept oref0's `n*p` percentile deliberately
  (documented + test-pinned). 85 tests green.
  **State of the project:** phases 0–8 are functionally complete and the tool
  runs end-to-end (CLI + app) against a Nightscout site. Remaining work is
  refinement: multi-day chaining, golden parity fixtures, charts, and Keychain.
- **2026-07-04** — Phases 6 & 7 done. `TuningRecommendation` with Loop guardrail
  clamping, change tiers, and category/confidence context; autotune-style text
  report (with mandatory disclaimer) and JSON output. `TuningPipeline` ties
  fetch → ingest → replay → tune → recommend into one call, with an offline
  inputs path for tests. `looptune` CLI (`tune`/`fetch`) — **verified
  end-to-end against a mock Nightscout server**: 288 samples fetched, replayed,
  categorized (basal/ISF/CSF), and rendered as a recommendation. ISF correctly
  held (only 7 ISF points < 10 minimum). 84 tests green. **LoopTune is now a
  working program**, not just a library.
- **2026-07-04** — Phase 5 (single-run) done. Categorizer (CSF/UAM/basal/ISF)
  and the three tuners — per-hour basal, median-ratio ISF, and CR — with
  oref0-faithful percentile and pump-relative + per-run-step safety caps,
  orchestrated by `LoopTuner`. Notably fixed a genuine adaptation bug: the CR
  tuner must operate in carb-sensitivity space because Loop-native deviations
  are carb-model residuals, not raw carb impact (a sign test caught the naive
  port). 78 tests green. Remaining: multi-day chaining harness + oref0 parity
  fixtures.
- **2026-07-04** — Phase 4 core done, and the central thesis is now
  demonstrated: `ReplayEngine` runs history through the real LoopAlgorithm
  pipeline (annotate → insulin effects → ICE → dynamic carb absorption) and
  produces Loop-native per-interval deviations plus BGI/IOB/COB. Tests confirm
  correct behavior including Loop's 10-min insulin delay and dynamic carb
  attribution. This validates the whole architecture (OQ-1). 63 tests green.
  Also fixed a CodeRabbit pass (NaN sgv, lenient array skipping, TZ HHMM,
  target-offset guard, epsilon compare).
- **2026-07-04** — Phase 3 core done. Ingest layer: `ProfileIngest`
  (NS profile → `TherapyProfile` with unit conversion + TZ), `TreatmentIngest`
  (boluses, temp-basal effective rate + overlap trimming, suspends, carb dedupe,
  indefinite-override resolution), and `GlucoseIngest` (filter/sort/dedupe). 53
  tests green. Profile-history alignment and basal-gap filling deferred to the
  Phase 4 window builder where they're actually consumed.
- **2026-10-12**: Recorded the full repository audit and linked all 20 findings
  to GitHub remediation issues. Added shared coordinator, worker, and lander
  skills, issue and PR templates, ADRs 0000 through 0002, read-only status
  tooling, documentation checks, and CI coverage for the workflow tools.
  All findings remain open; no application behavior changed.
- **2026-10-12**: Landed wave 1 of the audit remediation for SEC-01 (#25),
  CORE-01 (#26), CORE-04 (#27), and CORE-02 (#29). Plain HTTP is limited to
  validated loopback literals; no-evidence ISF and CR blocks stay within
  pump-relative caps; a therapy change resets chained output and evidence,
  reporting insufficient data when the final settings lack evidence; and final
  basal rates, including rounding, stay inside tuning and Loop limits with
  change tiers taken from the entered rate. The audit records commits and
  verification for each. DATA-01 (#28) remains in review.
- **2026-10-12**: Landed DATA-01 (#28), completing wave 1 of the audit
  remediation. Sites are identified by canonical origin (scheme, validated
  host, and effective port), so sites sharing a hostname no longer share
  cached days; the cache moved to an origin-keyed `v2` layout and older
  hostname-only entries are refetched once. ADR 0003 is accepted. The audit
  records the commit and verification.
- **2026-10-12**: Landed CORE-03 (#32) and SEC-03 (#33) from wave 2 of the
  audit remediation. Schedule expansion now matches direct lookup through
  repeated and skipped daylight-saving hours, including 30-minute shifts.
  Network requests follow redirects only within the original site's origin and
  check the HTTPS or loopback rule on every hop, so credentials never reach
  another site; ADR 0006 is accepted. The audit records the commits and
  verification.
- **2026-10-12**: Landed CORE-06 (#38) and DATA-04 (#36) from wave 2 of the
  audit remediation. Replay models every input with the therapy settings
  recorded at its start, through one historical replay context shared by
  tuning and diagnostics (ADR 0004). Nightscout fetches subdivide saturated or
  possibly capped responses and require profile history to reach the earliest
  replay input, failing instead of truncating (ADR 0005). Both ADRs are
  accepted, and the audit records the commits and verification.
- **2026-10-12**: Landed CORE-05 (#34) and CORE-07 (#39), completing wave 2 of
  the audit remediation. Tuning weights and evidence now measure CGM time
  rather than reading counts, so recommendations no longer depend on sensor
  cadence (ADR 0007). Replay retains meals for their full modeled absorption
  and rejects absorption times the model cannot bound (ADR 0008). Both ADRs
  are accepted, and the audit records the commits and verification. An
  intermittent Foundation trap in the redirect tests is tracked as #41.
- **2026-10-13**: Landed the first wave-3 audit fixes: ARC-01 (#46), ARC-02
  (#44), DOC-01 (#45), APP-01 (#47), and DATA-03 (#48). The unused connection
  form is gone, recommendation construction rejects malformed hourly arrays
  instead of trapping, the oref0 fixtures can be regenerated from a pinned
  clone, a completed run persists the settings it actually used, and
  out-of-range Nightscout timestamps are rejected before they reach the cache.
  The audit records the commits and verification.
- **2026-10-13**: Landed SEC-02 (#50) and DATA-02 (#43) from wave 3 of the
  audit remediation. Site URLs lose any user information before requests or
  storage, and the transport refuses URLs that carry it (ADR 0009, accepted).
  Saved runs with out-of-day schedule offsets, invalid basal hours, or
  overflowing evidence counts are skipped instead of crashing the app. The
  audit records the commits and verification.
- **2026-10-13**: Landed APP-02 (#53) and the #41 test fix (#54) from wave 3
  of the audit remediation. Results and run history show each saved run's own
  site, including sites that differ only by port. The fake HTTPS site used by
  the redirect tests no longer races the redirect delegate, which removes the
  intermittent SIGTRAP in the test suite; production redirect handling was
  unchanged. The audit records APP-02's commit and verification.
- **2026-10-13**: Landed SEC-04 (#58), completing the 2026-10-12 audit
  remediation: all 20 findings are fixed and recorded with their commits and
  verification. Errors reach the app and CLI only through controlled messages
  built from the error's type and code, so failing request URLs and access
  tokens are never shown (ADR 0010, accepted).
- **2026-10-13**: Landed three wave-4 follow-ups to the audit. Saved run
  diagnostics with out-of-day hours or overflowing evidence counts are skipped
  on load instead of crashing the diagnostics view, and evidence durations
  format without overflow (#52, #60). Two test-only flakes are fixed: the
  view-model tests wait for a run request with a signal instead of a fixed
  two-second poll (#55, #61), and the chart-rendering tests draw into a bitmap
  they own instead of reading back `ImageRenderer`'s snapshot (#49, #63). No
  known flaky tests remain in the suite.
- **2026-10-13**: Landed #37 (#62), completing wave 4. A basal hour, ISF
  block, or carb-ratio block without sufficient evidence under the final
  settings no longer carries a historical value forward: every output shows
  the pump value beside a value interpolated from the nearest evidence-backed
  blocks, with its sources and guardrail status, and the user chooses which to
  enter (§3.6, ADR 0011, accepted). Production basal tuning drops oref0's
  0.8/0.1/0.1 smoothing of unused hours; the oref0 parity fixtures still check
  it through a test-only mode, unchanged.
- **2026-12-01:** Flat carb-ratio profiles now receive meal blocks 06–10,
  10–14 and 14–06 instead of six-hour blocks. The 14–06 block spans midnight,
  so its 00:00 and 14:00 entries share evidence and one value.
- **2026-12-01:** The suggested blocks are now one setting for both ISF and
  carb ratio (person settings **Blocks**, CLI `--blocks`), defaulting to meal
  blocks. ISF evidence for 00:00 and 14:00 is pooled the same way.
- **2026-12-01:** Blocks are now any list of start hours (`ScheduleBlocks`),
  edited in the person's settings with presets (meals, every 4/6/8 hours, whole day) or
  passed to the CLI as `--blocks 6,10,14`.
- **2026-12-01:** The app starts in a People window. Each person holds a
  Nightscout site and analysis settings and opens in their own window with
  only their runs (`SavedRun.personID`; older runs belong to the first person
  with the same site). The old single-site settings become the first person.
- **2026-12-01:** In-range limits are a person setting (default 70–180 mg/dL),
  passed as `TuningConfiguration.inRange` and stored with each run's
  diagnostics for the daily time in range and the hourly chart's reference
  lines. Tuning does not use them.
- **2026-12-01:** Merged the audit remediation from `main`. The meal-period
  carb ratio, time blocks and scopes run inside the epoch-based chained tuner,
  untuned carb-ratio blocks are capped like ISF, and the view model keeps the
  injectable analysis runner, now fed from the person's settings.
