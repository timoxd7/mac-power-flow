# Power Flow

A tiny native macOS app (Apple silicon) that shows, live and in watts, where your Mac's power comes
from and where it goes: wall → adapter loss → Mac → system / battery, as an animated Sankey-style
flow, plus a 3-minute history chart and a menu bar readout.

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
- `scripts/make_icon.swift` – renders the app icon
