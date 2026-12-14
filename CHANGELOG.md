# Changelog

Versions before 1.4 were private iterations and are summarized, not itemized.

## 1.11 — 2026-12-15

- **Weather and sim clock in every record.** Visibility, ceiling (AGL), cloud cover, rain,
  turbulence, QNH and OAT are sampled at touchdown, next to the existing local and Zulu sim times,
  so a landing can be reproduced under the same conditions. Seven new `wx_*` keys, 60 in total.
- **A single main gear lifting and settling back is no longer a bounce, nor a hard landing.**
  When one gear unloads below 4 % of gross weight for ≥ 0.10 s while another wheel still carries the
  aircraft, it is recorded as a `GEAR_REBOUND` event (`gear_rebound_count`, contact x = that gear's
  station) with no bounce and no score penalty.
- **Touchdown G scoring is limited to the impact.** The G term now uses the peak inside
  `g_score_window` (0.5 s); `g_peak` still tracks 1.2 s for reference, so a wheel re-contact later in
  the rollout can no longer be charged as the whole aircraft hitting the runway.

## 1.10 — 2026-12-15

- **Ground state now comes from the wheels themselves.** `tire_vertical_force_n_mtr` is summed over
  every gear and divided by gross weight: ~1.0 while rolling, 0 only when the tires really leave the
  runway. Any load on the tires forces "on ground", so a flickering `on_ground` flag can no longer
  fake a liftoff, and oleo compression/rebound is physically incapable of producing a bounce. The
  state only turns airborne after the ratio stays under 5 % for 0.10 s. Aircraft that do not publish
  the load data keep the previous `onground_any` behaviour.
- **Bounce decision prefers the physical evidence.** With load data, a re-contact inside the 35 s
  window after 0.30–10 s of genuinely unloaded tires is a bounce even if the AGL never rose
  noticeably; the geometric test (rise ≥ 0.25 m + real sink rate) is now only the fallback.
- Rejected candidates log `load=` as well, so a borderline case can be diagnosed directly from
  `FlyWithLua_Debug.txt`.

## 1.9 — 2026-12-15

- **Fixed false bounces caused by oleo rebound.** The old test required an absolute AGL of 0.35 m,
  but `y_agl` is the reference-point height, which is already ~0.6 m on a 737 rolling on the
  runway. When `on_ground` flickered, that resting height was read as "airborne" and counted as a
  bounce — all four bounces in the log showed peak AGL 0.5–0.7 m, G below 1.0 and vertical speed
  within ±70 fpm, i.e. no impact and no real sink.
- **Bounce test is now relative plus physical.** The plugin tracks the normal rolling attitude
  (slow filter over ground frames) and requires a rise of ≥ 0.25 m above it, airborne time
  ≥ 0.30 s, and a sink rate of ≥ 100 fpm at the re-contact (or ≥ 0.45 m rise as a fallback when
  `local_vy` is unavailable). AGL is also median-filtered over 3 frames so a single bad frame
  cannot fake a climb. Both readings of the same data now give the same answer: a 0.6 m resting
  height gives rise ≈ 0 and is rejected, while a genuine 0.6 m hop is still accepted.
- Event blocks gain `agl_rise_m` (23 fields), CSV gains a column, and rejected candidates are
  written to `FlyWithLua_Debug.txt` as `bounce? ignored rise=... air=... vs=...` for later review.

## 1.8 — 2026-12-13

- **Runway diagram markings follow MH 5001 / ICAO.** The aiming point is now drawn at 400 m on
  2400 m-plus runways, 300 m on 1200–2400 m, 250 m and 150 m below that. Touchdown zone bar pairs
  start at 150 m and step 150 m, with 3/2/1 bars, omitting pairs within 50 m of the aiming point.
  Previously the block was always painted at 300 m, so on a 3.6 km runway it sat ~100 m early and
  a normal 314 m touchdown looked like it had landed on/after the block.
- Touchdown position itself is unchanged: it is X-Plane's aircraft reference point (essentially the
  CG, ~1 m ahead of the main wheels), not the camera or the cockpit.

## 1.7 — 2026-12-12

- **Peak load no longer under-read.** The 0.09 s EMA kept only 30–40 % of a 3–5 frame impact,
  so a normal 737 touchdown (≈1.45 g) was reported as 1.24 g. Replaced with a 3-sample median:
  single-frame glitches are still dropped, real impacts keep their amplitude.
- **Score thresholds re-based on real service landings.** Narrow: sink 140 / hard 620 fpm,
  G 1.20 / hard 2.00, TDZ good 550 m / hard 1150 m (was 420 / 1200 — a normally long-ish
  touchdown was being penalised). `hard` now lines up with the Boeing inspection trigger
  (≈600 fpm / 2.1 g). Other classes scaled the same way.
- Sink and touchdown pitch ideals loosened to match (140 fpm, 1.2° for narrow).

## 1.6 — 2026-11-26

- **Touchdown measurement switched to FOQA practice.** Sink rate now comes from
  `sim/flightmodel/position/local_vy` averaged over the last 80 ms before contact, instead of
  a height regression over 0.55 s that crossed into the flare. Touchdown G is the peak of
  `gforce_normal` after a 0.09 s low-pass, tracked for 1.2 s.
- `local_vy` sign is calibrated in flight from the AGL slope, so both local-axis conventions
  work.
- **Score is finalized 1.2 s after touchdown**, when the peak G is known; the earlier
  immediate score only saw the pre-contact frames.
- **Scoring `ideal` values re-based on real touchdown data** (narrow: 120 fpm / 1.10 g;
  heavy: 130 / 1.12; ga: 150 / 1.15 …). A normal 737 flare from 50 ft is no longer penalised.
- `sink_rate_50ft_fpm` now looks back without a time limit and takes the instantaneous value
  at the 15 m AGL crossing. Recorded only, never scored.
- **Bounce window widened and gated by a minimum height:** ≤35 s, 0.30–10 s airborne,
  0.35–8 m peak AGL. Oleo travel no longer counts as a bounce.
- **Popup lifetime 55 s** (was 40 s).
- Runway index loads at script start, fixing missing runway diagrams on short hops that never
  exceed 150 m AGL.
- UI reduced to English only; labels use a fake-bold double draw, values stay regular weight.

## 1.5 — 2026-11-23

- Scoring changed to a deduction model with per-item `score_pen_*` fields; score keeps one
  decimal.
- `save_csv` defaults to `false`: only `Output/LandingReport.txt` is written.
- Log order changed to landing record first, then event blocks, flushed together.

## 1.4 — 2026-11-22

- Take-off configuration detection removed. Any airborne period of ≥0.4 s followed by a
  contact produces a report; touch-and-go and power-on landings are no longer discarded.
- `touch_min_airtime` introduced.

## 1.2 – 1.3

- CSV export and event CSV, legacy column migration, strike events (tail / wingtip /
  structure), gear-geometry filtering for `misc/contact`.

## 1.0 – 1.1

- First working version: per-frame sampling, touchdown interpolation, popup panel, runway
  matching and basic landing score.
