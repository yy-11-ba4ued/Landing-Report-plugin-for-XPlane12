<!--
  README.md  —  LandingReport for X-Plane 12
  Keep the install steps and field names identical to docs/LogSpec.txt.
-->

# LandingReport

A landing report / touchdown analysis plugin for **X-Plane 11 & 12**, written as a single
**FlyWithLua NG** script. It samples every frame, writes one clean `key=value` record per
landing, and shows a panel with sink rate, peak load, touchdown point, runway diagram and a
score.

![Landing report panel](docs/preview.png)

Most landing-rate plugins are timer-based: they poll a few times per second, so touchdown
numbers move around with frame rate and stutter. LandingReport runs inside
`do_every_frame`, keeps a ring buffer of the last few seconds, and interpolates the actual
touchdown instant between the last airborne frame and the first on-ground frame. The same
buffer feeds the bounce detector, so a bounced landing is reported as one landing plus a
bounce event, not as two unrelated touchdowns.

## Features

- **Per-frame sampling, sub-frame touchdown.** No `do_often` timers, no drift across
  consecutive landings.
- **FOQA-style touchdown values.** Sink rate comes from
  `sim/flightmodel/position/local_vy` (true vertical velocity), not the lagged barometric
  VSI. Touchdown G is the peak of `gforce_normal` after a 3-sample median filter (single-frame
  spikes dropped, a real 2–3 frame impact kept at full height), tracked for 1.2 s after contact.
- **Runway awareness.** Runway ID, heading, length, surface, centreline offset, touchdown
  zone distance and remaining runway, from a locally generated runway index. The index is
  loaded at script start, so short hops that never climb above 150 m still get a diagram.
- **Bounce detection that survives gear compression.** A re-contact counts as a bounce only
  if it happens within 35 s, after 0.30–10 s airborne, with 0.35–8 m peak AGL. Smaller hops
  are suspension travel, not bounces.
- **Strike detection.** Tail, wingtip and structural contacts from `misc/contact`, filtered
  against gear geometry so third-party gear points do not produce phantom wingtip strikes.
- **One log file.** `Output/LandingReport.txt` only; CSV is available but off by default.
  Event blocks (bounce / strike) are appended right after the landing record.
- **55 s popup** in sim time, with `KEEP` (freeze and inspect), `DISCARD`, and close-to-save.
- **English UI only**, drawn with the three built-in FlyWithLua fonts (10 / 12 / 18 px) and
  a fake-bold offset — no external font files, no texture loading.

## Install

1. Copy `LandingReport.lua` to:

   ```
   <X-Plane>/Resources/plugins/FlyWithLua/Scripts/LandingReport.lua
   ```

2. Generate the runway index once from your own X-Plane installation (Python 3, no
   dependencies):

   ```
   python tools/build_runway_index.py "<X-Plane root>"
   ```

   This writes `LandingReport_data/RunwayIndex.txt` in the current directory. Copy the
   whole folder next to the script:

   ```
   <X-Plane>/Resources/plugins/FlyWithLua/Scripts/LandingReport_data/RunwayIndex.txt
   ```

   The index is **not** shipped in this repository: it is derived from Laminar Research
   scenery data, so every user generates it locally.

3. In the FlyWithLua menu, choose **Reload Lua Scripts**. Disable other landing-rate
   plugins (`LandingRate.lua`, XGS, …) to avoid stacked popups.

Without the index the plugin still works: it reports `airport_icao=` empty and gives the
nearest airport plus distance (`nearest_airport`, `nearest_airport_dist_km`), but no runway
diagram or touchdown-zone distance.

## What gets logged

One block per landing in `Output/LandingReport.txt`:

```
# ==== LandingReport v1.7 record begin ====
timestamp_iso=...
airport_icao=ZSNJ
runway_id=07
sink_rate_fpm=-88
sink_rate_50ft_fpm=-695
g_touchdown=0.99
g_peak=1.11
touchdown_zone_m=624
score=92.0
grade=GOOD LANDING
...
# ==== record end ====
```

Bounce and strike events follow as `# ==== Event v1.7 begin ====` blocks with their own
22 fields (time from touchdown, vertical speed, G, peak AGL, air time, contact force and
location).

Every key, unit and empty-value convention is documented in
[`docs/LogSpec.txt`](docs/LogSpec.txt) (Chinese; the field names themselves are English).

Notes on two fields that are easy to misread:

- `sink_rate_fpm` is the vertical speed averaged over the last 80 ms **before** contact.
  This is what the score uses.
- `sink_rate_50ft_fpm` is the instantaneous vertical speed when the aircraft crossed
  15 m (≈50 ft) AGL. On a Boeing-style flare from 50 ft this is normally 600–800 fpm
  and is **recorded only, never scored** — a normal 737 flare starts around 50 ft.

## Scoring

Score starts at 100 and loses points for sink rate, peak load, centreline offset, touchdown
zone, pitch, roll, bounces, strikes and runway excursion. Weights: sink 30, G 24,
offset 12, TDZ 12, pitch 10, roll 6; bounce −7 each (max −24), strike −26 each (max −45),
off-runway −10.

`ideal` values follow what a normal service landing actually looks like, and `hard` follows the
Boeing maintenance manual trigger points (≈600 fpm / 2.1 g for a 737):

| Class | Aircraft (examples) | Sink ideal / hard (fpm) | G ideal / hard | TDZ good → hard (m) |
|---|---|---|---|---|
| heavy | A330/A350/B747/B777/B787 | 150 / 700 | 1.22 / 2.10 | 650 / 1300 |
| narrow | A320 family, B737 | 140 / 620 | 1.20 / 2.00 | 550 / 1150 |
| regional | CRJ, E-Jet, ATR | 135 / 620 | 1.18 / 1.95 | 520 / 1100 |
| bizjet | Citation, Global, Gulfstream | 120 / 580 | 1.15 / 1.85 | 480 / 1000 |
| ga | C172, PA-28, DA40 | 180 / 800 | 1.25 / 2.20 | 550 / 1300 |

The aim point sits at 400 m on runways of 2400 m or more, 300 m on 1200–2400 m runways
(MH 5001 / ICAO). Touching down anywhere up to roughly 550 m is still a perfectly normal 737
landing and is not penalised. Landing long only starts costing points past that, and the full
TDZ penalty needs 1150 m.

Grades: ≥96 `SMOOTH`, ≥86 `GOOD`, ≥74 `ACCEPTABLE`, ≥62 `FIRM`, ≥46 `HARD`, below that
`CRASH`.

A class is chosen from the ICAO type code, with maximum landing weight as fallback.

## Bounce rules

A touchdown becomes a bounce of the previous landing when **all** of these hold:

| Condition | Value |
|---|---|
| Time since previous touchdown | ≤ 35 s |
| Airborne time | 0.30 – 10 s |
| Peak AGL above runway | 0.35 – 8 m |

A re-contact outside the window is a new landing. The 0.35 m / 0.30 s minimum exists because
`y_agl` measures the centre of gravity: oleo extension alone moves it 0.2–0.3 m, so a wheel
that never left the ground would otherwise be counted as a bounce.

## Configuration

Everything sits in the `cfg` table at the top of `LandingReport.lua`:

| Key | Default | Meaning |
|---|---|---|
| `popup_seconds` | 55 | Panel lifetime, sim time |
| `panel_w` / `panel_h` | 520 / 404 | Panel size at 1080p |
| `anchor_x` / `anchor_y` | 0.0 / 0.0 | 0 = left/bottom, 1 = right/top |
| `bg_alpha` | 0.55 | Background opacity |
| `save_txt` | true | Write `Output/LandingReport.txt` |
| `save_csv` | false | Also write CSV (machine analysis) |
| `bounce_window` | 35 | Seconds that still belong to the same landing |
| `bounce_airtime` | 10.0 | Max airborne time for a bounce |
| `bounce_agl` / `bounce_agl_min` | 8.0 / 0.35 | AGL window (m) |
| `bounce_airmin` | 0.30 | Min airborne time for a bounce |
| `touch_min_airtime` | 0.40 | Min airborne time to create a new report |

## Development

No Lua interpreter is required. The test harness uses
[lupa](https://pypi.org/project/lupa/) and a mock of the FlyWithLua API:

```
pip install lupa
python tests/test_landingreport.py
```

It runs nine offline scenarios (save, discard, keep, bounce, take-off contact + tail strike,
score regression, contact filtering, off-runway, C172 power-on landing) against the real
script, with strict type checks on the drawing calls. The tests use a two-row ZSNJ fixture
in `tests/testdata`; set `LR_INDEX_DIR` to a real `Scripts` folder to test with the full index.

Re-render the panel artwork without X-Plane:

```
pip install lupa pillow
python tools/render_panel.py
```

## Compatibility and known limits

- X-Plane 11/12, FlyWithLua NG 2.7+. Windows is the primary target; the Lua itself is
  platform independent.
- `local_vy` sign is auto-calibrated in flight, so different local-coordinate conventions
  are handled. Verified in the offline harness; Zibo 737 and other third-party aircraft have
  not been re-tested on a live install.
- `misc/contact` indices differ between aircraft. The gear-geometry filter is tuned for
  default and Zibo-style gear; unusual custom gear may need adjustment.
- Scores are a training aid, not a flight-standard tool.

## License

GNU General Public License v3.0 or later — see [LICENSE](LICENSE).

Runway index data is generated locally from the user's X-Plane installation and is not part
of this repository.
