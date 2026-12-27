<h1><picture><source media="(prefers-color-scheme: dark)" srcset="docs/icon_dark.png?v=3" /><source media="(prefers-color-scheme: light)" srcset="docs/icon.png?v=3" /><img src="docs/icon.png?v=3" alt="Corduroy icon" width="40" valign="middle" /></picture> &nbsp;Corduroy</h1>

A ski and snowboard tracker for iPhone and Apple Watch with SceneKit/ARKit 3D terrain rendering and offline trail routing. Run detection, elevation blending, terrain loading, and routing live in a shared Swift core (`SkiCore`).

![Corduroy overview](docs/hero.png?v=3)

[Watch the walkthrough video (1080p)](https://github.com/zorral0/corduroy/releases/tag/v1.0), recorded from the live iOS app.

| Day Summary | 3D Run Replay | Offline Trail Routing | Trail Status | Logbook |
| :---: | :---: | :---: | :---: | :---: |
| ![Day Summary](docs/01_day_summary.png) | ![3D Run Replay](docs/02_3d_replay.png) | ![Offline Trail Routing](docs/03_trail_routing.png) | ![Trail Status](docs/04_trail_status.png) | ![Logbook](docs/05_logbook.png) |

### Apple Watch companion

![Corduroy Apple Watch companion](docs/06_watch_companion.png)

## How it works

**Run and lift detection.** `Detector.swift` cleans GPS fixes, resamples to 5-second steps, and runs a 4-state Viterbi HMM (`still`, `run`, `lift`, `climb`) with asymmetric transitions and five cleanup passes (`joinStoppedLifts`, `dropSmall`, `trimLifts`, `joinRuns`, `includeGlide`). On a Mont Tremblant recording, it matched 26/26 segments (14/14 runs and 12/12 lifts named) with 1.91 m vertical MAE, 45.0 m distance MAE, and 1.50 km/h top-speed MAE. `AltitudeBlend` trusts fused GPS altitude when `verticalAccuracy <= 10 m` and online-calibrates bare `CMAltimeter` scale (`[0.85, 1.05]`) across gaps.

**3D terrain streaming.** `LandCoverLoader` reads TIFF IFD entries (tags 324/325) from the first 64 KB of ESA WorldCover S3 GeoTIFFs and sends HTTP `Range` (`206`) requests for only the 1024x1024 zlib strips intersecting the resort bounds. `MountainModel` and `TerrainOverlays` build a 440x440 SceneKit mesh painted with northwest hillshade, carved trails, procedural trees, horizon shadows, Horn's slope/aspect normals, and wind-loading overlays.

**Trail matching, routing, and recording.** `TrailMatcher` snaps detected runs onto OpenStreetMap trail polylines with a second Viterbi pass. `TrailRouter` samples trails and lifts every 12 m into a spatial-hashed graph and runs binary-heap Dijkstra that penalizes uphill climbs and lift boarding. Recording writes append-only 1 Hz CSV logs with `CLBackgroundActivitySession`, HealthKit mirroring, WatchConnectivity, and BLE heart-rate support (16,504 consecutive points with a 1.0 s max gap on a live test day).

## Project structure

```
Sources/
├── SkiCore/      # Headless core: Detector HMM, AltitudeBlend, LandCoverLoader, TrailRouter, SlopesFile
└── skiday/       # macOS CLI evaluator and terrain fetcher
App/              # SwiftUI views, SceneKit MountainModel, ARKit tabletop replay
iOS/              # Corduroy, CorduroyWatch, CorduroyWidgets
Tests/
└── SkiCoreTests/ # 151 Swift Testing tests across 34 suites
```

## Running tests

```bash
./test.sh
```

`./test.sh` runs the `SkiCore` test suite on macOS (151 tests across 34 suites, verified with Xcode's Swift 6 toolchain).

## Known limitations

- Detector tuning and naming checks have mostly been validated on Mont Tremblant recordings so far.
- Offline routing quality depends on how completely a resort's pistes and lifts are mapped in OpenStreetMap.
- Sideloading with a free Apple provisioning profile omits the App Group entitlement, so Home Screen widgets cannot share data in that build.

## Data and credits

Open map, terrain, and weather data: OpenStreetMap / Overpass (ODbL), Mapterhorn terrain tiles, ESA WorldCover 2021 (CC BY 4.0), Open-Meteo (CC BY 4.0), LiftRadar (CC BY 4.0), open-piste (CC BY 4.0), and Apple Maps. Personal ski exports and device logs are excluded. Personal project with no affiliation to any commercial ski tracker.
