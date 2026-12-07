<p align="center">
  <img src="docs/icon.png" width="128" height="128" alt="Power Flow icon">
</p>

<h1 align="center">Power Flow</h1>

<p align="center">
  A tiny native macOS app (Apple silicon) that shows, live and in watts, where your Mac's power comes
  from and where it goes: wall → adapter loss → Mac → system / battery → CPU, GPU, Neural Engine,
  memory, display and the rest.
</p>

<p align="center">
  <img src="docs/screenshot.png" width="720" alt="Power Flow window: animated flow from wall to system and battery, history chart below">
</p>

## Features

- Animated Sankey-style flow: band width = watts, particle speed = power, direction = charging vs. discharging
- System power split into components: CPU, GPU, Neural Engine, memory (DRAM), memory controller,
  other SoC (fabric, media), display backlight, rest of system — each with watts and share
- Live values every second (wall, adapter loss, input V/A, system, battery), battery %, health, cycles
- Per-process power (list icon, bottom right): expands the window with a live list of which processes
  the power flows into — measured CPU watts per process, GPU watts split by GPU time, plus the CPU
  power of root/system processes that macOS doesn't expose per process without root.
  Values can be averaged over Instant / 2 s / 5 s / 10 s / 30 s / 1 min / 5 min / 10 min
  (energy ÷ time, so short spikes and processes that already exited still count)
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
| CPU, GPU, Neural Engine, DRAM, memory controller, SoC package | `AppleCLPC` energy reports via IOReport | live, 1 s |
| Display backlight | SMC `PDBR` | live, 1 s |
| Rest of system | system − SoC package − display | live, 1 s |
| Per-process CPU | `proc_pid_rusage` `ri_energy_nj` (own processes; root processes are summed as a remainder) | live, while the panel is open |
| Per-process GPU | CLPC GPU power × each process's share of `accumulatedGPUTime` (GPU driver user clients) | live, while the panel is open |
| Adapter loss | `AppleSmartBattery` `AdapterEfficiencyLoss / SystemPowerIn` ratio × live input | ratio every 5 s |
| Adapter name, %, health, cycles, time remaining | `AppleSmartBattery` IORegistry | 5 s, and immediately on plug/unplug |

The `PowerTelemetryData` in the IORegistry is only republished every ~30–60 s, so it is not used for
live flows. Everything is read-only and needs no privileges.

To see every process individually (WindowServer, kernel_task, daemons) instead of the
"System processes & kernel" remainder, install the optional **process details helper** in
Settings. It is a tiny read-only launchd daemon (`Sources/PowerFlowHelper`, plain C) that answers one
request — the energy/CPU-time counters of all processes, which macOS only exposes to root:

- Installing (admin password) copies it to `/Library/PrivilegedHelperTools/local.powerflow.helper`
  and registers `/Library/LaunchDaemons/local.powerflow.helper.plist`; uninstalling removes both.
- It is started by launchd only when Power Flow asks and exits after 30 s idle.
- It accepts no other input and changes nothing; any local process could query the same counters
  from it (similar information to what `top` shows).

On macOS 27 the IOReport "Energy Model" CPU/DRAM/ANE counters are only refreshed for entitled
samplers (they look frozen to everyone else), so the SoC breakdown reads the ungated AppleCLPC
energy reports instead. Their per-chip report IDs come from the MIT-licensed
[macmon](https://github.com/vladkens/macmon) and [macpow](https://github.com/k06a/macpow) projects.
On other macOS versions or unknown chips the breakdown falls back to the SMC SoC rail (`PHPC`).

## Performance notes

- The flow animation is pure Core Animation (animated `lineDashPhase`, layer `speed` for flow rate),
  so it runs in the render server; the app touches layers once per second.
- The window's SwiftUI views only receive updates while the window is visible / not occluded.
- The menu bar uses a plain `NSStatusItem` (SwiftUI `MenuBarExtra` re-renders far more than needed)
  and only redraws when the displayed number changes.
- Typical cost: ~1 % of one core, ~45 MB RSS.

## Layout

- `Sources/CSMC` – minimal read-only SMC client, AppleCLPC energy reader, helper protocol (C)
- `Sources/PowerFlowHelper` – optional privileged helper (C)
- `Sources/PowerFlow/HelperManager.swift` – helper install / uninstall / XPC client
- `Sources/PowerFlow/PowerReader.swift` – sampling
- `Sources/PowerFlow/PowerModel.swift` – 1 Hz model, history ring buffer, visibility gating
- `Sources/PowerFlow/FlowLayerView.swift` – Core Animation flow bands and particles
- `Sources/PowerFlow/FlowDiagram.swift` – node cards and layout
- `Sources/PowerFlow/HistoryChart.swift` – Canvas history chart
- `Sources/PowerFlow/StatusBarController.swift` – menu bar item
- `Sources/PowerFlow/ProcessMonitor.swift`, `ProcessListView.swift` – per-process power
- `Sources/PowerFlow/AppSettings.swift`, `SettingsView.swift` – preferences
- `scripts/make_icon.swift` – renders the app icon

## License

MIT, see [LICENSE](LICENSE).
