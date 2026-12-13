# Changelog

Versions before 1.4 were private iterations and are summarized, not itemized.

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
