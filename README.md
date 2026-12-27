<h1><img src="docs/icon.png" alt="Corduroy App Icon" width="40" valign="middle" /> &nbsp;Corduroy</h1>

**Native iOS and watchOS ski & snowboard tracker** powered by a shared cross-platform Swift core (`SkiCore`), SceneKit/ARKit 3D terrain rendering, and a 4-state Viterbi HMM run/lift detector.

![Swift 6](https://img.shields.io/badge/Swift-6.0-orange?logo=swift&logoColor=white)
![Platforms](https://img.shields.io/badge/Platforms-iOS%2018%2B%20%7C%20watchOS%2011%2B%20%7C%20macOS%20CLI-1458B2)
![Tests](https://img.shields.io/badge/Swift%20Testing-151%20tests-34C759)
![Codebase](https://img.shields.io/badge/Swift-23.4K%20LOC-5856D6)

![Corduroy overview](docs/hero.png)

### Walkthrough Video

https://github.com/zorral0/corduroy/releases/download/v1.0/Corduroy_Demo.mp4

*(Direct download: [Corduroy_Demo.mp4 · 1080p](https://github.com/zorral0/corduroy/releases/tag/v1.0), recorded directly from the live iOS app.)*

---

## Screenshots (Mont Tremblant 3D Terrain)

| Day Summary | 3D Run Replay | Offline Trail Routing | Trail Status | Logbook |
| :---: | :---: | :---: | :---: | :---: |
| ![Day Summary](docs/01_day_summary.png) | ![3D Run Replay](docs/02_3d_replay.png) | ![Offline Trail Routing](docs/03_trail_routing.png) | ![Trail Status](docs/04_trail_status.png) | ![Logbook](docs/05_logbook.png) |

---

## Key Engineering Highlights

### 1. 4-State Viterbi HMM Run/Lift Segmentation & Barometer Blending
- **`Detector.swift`**: Cleans GPS fixes, resamples to 5 s intervals, and runs a 4-state Viterbi HMM (`still`, `run`, `lift`, `climb`) with asymmetric transitions and five post-passes (`joinStoppedLifts`, `dropSmall`, `trimLifts`, `joinRuns`, `includeGlide`).
- **Validated on Mont Tremblant export**: Matched **26/26** runs and lifts (14/14 runs named, 12/12 lifts named) with **1.91 m vertical MAE**, **45.0 m distance MAE**, and **1.50 km/h top-speed MAE**.
- **`AltitudeBlend` & `SlopeSpeed`**: Trusts fused GPS altitude when `verticalAccuracy ≤ 10 m`, online-calibrates bare `CMAltimeter` scale (`[0.85, 1.05]`) to bridge gaps, and adds vertical drop into slope-adjusted speed.

### 2. Hand-Rolled GeoTIFF HTTP Range Streamer & 3D Terrain Engine
- **`LandCoverLoader`**: Parses raw TIFF IFD entries (tags `324`/`325`) from the first 64 KB of ESA WorldCover S3 GeoTIFFs and issues HTTP `Range` (`206`) requests for only the 1024×1024 zlib strips intersecting the resort bounding box.
- **`MountainModel` & `TerrainOverlays`**: Builds a 440×440 SceneKit mesh painted concurrently with northwest hillshade, carved trail corridors, procedural trees, sweeping-horizon shadow propagation (accounting for Earth curvature), Horn's slope/aspect normals, and wind-loading overlays.

### 3. Trail Matching, Offline Routing & Crash-Safe Recording
- **`TrailMatcher`**: Secondary Viterbi sequence matcher snapping recorded runs onto OpenStreetMap trail polylines.
- **`TrailRouter`**: Discretizes OSM trails/lifts at 12 m intervals into a spatial-hashed graph and runs binary-heap Dijkstra penalizing uphill climbs and lift boarding.
- **Crash-safe 1 Hz logging**: Append-only CSV logs with `CLBackgroundActivitySession`, HealthKit workout mirroring, WatchConnectivity, and BLE Heart Rate (`180D`/`2A37`) integration (16,504 consecutive points, **1.0 s max gap** on live test day).

---

## Architecture

```
Sources/
├── SkiCore/   # Headless Swift core: Detector HMM, AltitudeBlend, LandCoverLoader, TrailRouter, SlopesFile (151 tests)
└── skiday/    # macOS CLI evaluator, remake tool & terrain fetcher
App/           # SwiftUI views, SceneKit MountainModel, ARKit tabletop replay
iOS/           # Corduroy, CorduroyWatch (bounded-state RunningDetector), CorduroyWidgets
Tests/         # 13 Swift Testing suites (151 @Test declarations)
```

## Build & Test

```bash
# Run the headless SkiCore test suite
swift test
```

> **Privacy & Open-Data Credits:** Personal ski exports, live GPS tracks, and local device-debugging scripts are excluded from this public repository. Map and terrain data credits: OpenStreetMap / Overpass (ODbL), Mapterhorn (terrain tiles), ESA WorldCover 2021 (CC BY 4.0), Open-Meteo (CC BY 4.0), LiftRadar (CC BY 4.0), open-piste (CC BY 4.0), and Apple Maps. Independent personal project with no affiliation to any commercial ski-tracking app.
