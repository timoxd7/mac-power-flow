<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Power Flow icon">
</p>

<h1 align="center">Power Flow</h1>

<p align="center">
  A tiny native macOS app (Apple silicon) that shows, live and in watts, where your Mac's power comes
  from and where it goes: wall → adapter loss → Mac → system / battery.
</p>

<p align="center">
  <img src="docs/screenshot.png" width="720" alt="Power Flow window: animated flow from wall to system and battery, history chart below">
</p>

## Features

- Animated Sankey-style flow: band width = watts, particle speed = power, direction = charging vs. discharging
- Live values every second (wall, adapter loss, input V/A, system, battery), battery %, health, cycles
- History chart (3 / 10 / 30 minutes)
- Menu bar readout (system, wall, input or battery power)
- Settings (gear icon, bottom right, or ⌘,): closing behaviour (quit / keep in menu bar /
  keep in menu bar and hide the Dock icon — default), menu bar item and value, update interval,
  history length, launch at login

## Build & run

```sh
./scripts/build.sh          # builds "build/Power Flow.app" (release, ad-hoc signed, icon included)
open "build/Power Flow.app"
```

Requires Xcode / Swift 6 command line tools, macOS 14+.

## Data sources

| Value | Source | Refresh |
|---|---|---|
| Input (DC in) | SMC `PDTR`, `VD0R`, `ID0R` | live, 1 s |
| System | SMC `PSTR` | live, 1 s |
| Battery | input − system (+ charging / − discharging) | live, 1 s |
| Adapter loss | `AppleSmartBattery` `AdapterEfficiencyLoss / SystemPowerIn` ratio × live input | ratio every 5 s |
| Adapter name, %, health, cycles, time remaining | `AppleSmartBattery` IORegistry | 5 s, and immediately on plug/unplug |

The `PowerTelemetryData` in the IORegistry is only republished every ~30–60 s, so it is not used for
live flows. Everything is read-only and needs no privileges.

## Performance notes

- The flow animation is pure Core Animation (animated `lineDashPhase`, layer `speed` for flow rate),
  so it runs in the render server; the app touches layers once per second.
- The window's SwiftUI views only receive updates while the window is visible / not occluded.
- The menu bar uses a plain `NSStatusItem` (SwiftUI `MenuBarExtra` re-renders far more than needed)
  and only redraws when the displayed number changes.
- Typical cost: ~1 % of one core, ~45 MB RSS.

## Layout

- `Sources/CSMC` – minimal read-only SMC client (C)
- `Sources/PowerFlow/PowerReader.swift` – sampling
- `Sources/PowerFlow/PowerModel.swift` – 1 Hz model, history ring buffer, visibility gating
- `Sources/PowerFlow/FlowLayerView.swift` – Core Animation flow bands and particles
- `Sources/PowerFlow/FlowDiagram.swift` – node cards and layout
- `Sources/PowerFlow/HistoryChart.swift` – Canvas history chart
- `Sources/PowerFlow/StatusBarController.swift` – menu bar item
- `Sources/PowerFlow/AppSettings.swift`, `SettingsView.swift` – preferences
- `scripts/make_icon.swift` – renders the app icon
