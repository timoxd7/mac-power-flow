import Foundation
import IOKit
import CSMC

/// One consumer inside "System".
struct PowerComponent: Equatable, Identifiable {
    enum Kind: String, CaseIterable {
        case cpu, gpu, ane, dram, dcs, fabric, soc, display, rest
    }

    var kind: Kind
    var watts: Double
    var id: Kind { kind }

    var title: String {
        switch kind {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .ane: "Neural Engine"
        case .dram: "Memory"
        case .dcs: "Memory controller"
        case .fabric: "Other SoC"
        case .soc: "SoC"
        case .display: "Display"
        case .rest: "Rest of system"
        }
    }

    var detail: String {
        switch kind {
        case .dram: "DRAM"
        case .dcs: "DCS/PHY"
        case .fabric: "fabric, media"
        case .display: "backlight"
        case .rest: "I/O, VRM, audio"
        default: ""
        }
    }

    var icon: String {
        switch kind {
        case .cpu: "cpu"
        case .gpu: "cube.transparent"
        case .ane: "brain"
        case .dram: "memorychip"
        case .dcs: "arrow.left.arrow.right"
        case .fabric: "point.3.connected.trianglepath.dotted"
        case .soc: "cpu"
        case .display: "sun.max.fill"
        case .rest: "ellipsis.circle"
        }
    }
}

/// One snapshot of where power comes from and where it goes. All power values are in watts.
struct PowerSample: Equatable {
    var timestamp = Date()

    var hasBattery = false
    var hasTelemetry = false
    var adapterConnected = false

    /// Estimated power drawn from the wall (input + adapter conversion loss).
    var wall: Double = 0
    /// Power entering the Mac through the charging port.
    var input: Double = 0
    /// Power lost converting inside the power path (heat).
    var loss: Double = 0
    /// Power consumed by the computer itself (SoC, display, peripherals, ...).
    var system: Double = 0
    /// Battery power: positive while charging, negative while discharging.
    var battery: Double = 0

    var batteryPercent: Int = 0
    var isCharging = false
    var fullyCharged = false
    /// Minutes to full (charging) or empty (discharging), nil when unknown.
    var minutesRemaining: Int?

    var adapterName: String?
    var adapterWatts: Int = 0
    var inputVolts: Double = 0
    var inputAmps: Double = 0
    var batteryVolts: Double = 0
    var batteryAmps: Double = 0
    var cycleCount: Int = 0
    var healthPercent: Int = 0

    /// Breakdown of `system`, top to bottom as drawn. Empty when no telemetry is available.
    var components: [PowerComponent] = []

    var batteryCharging: Double { max(0, battery) }
    var batteryDischarging: Double { max(0, -battery) }
}

/// Reads power data from two sources:
/// - the SMC (`PDTR` DC input, `PSTR` system total, battery = input − system) for live, per-second values;
/// - the `AppleSmartBattery` IORegistry entry for slow-changing details (adapter, percent, health,
///   conversion-loss ratio). Its telemetry only refreshes every ~30-60 s, so it is never used for live flows.
final class PowerReader {
    private var service: io_service_t = IO_OBJECT_NULL
    private let hasSMC: Bool
    private let hasCLPC: Bool
    private var soc = [Double](repeating: 0, count: Int(CLPC_COUNT))
    private var slow = PowerSample()
    private var lastSlowRead = Date.distantPast
    private var lastExternalConnected = false
    /// Adapter loss as a fraction of input power, from the (slow) registry telemetry.
    private var lossRatio = 0.0

    init() {
        service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        hasSMC = smc_open()
        hasCLPC = clpc_open()
    }

    deinit {
        if service != IO_OBJECT_NULL { IOObjectRelease(service) }
        smc_close()
    }

    private func value(_ key: String) -> Any? {
        guard service != IO_OBJECT_NULL else { return nil }
        return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private func int(_ key: String) -> Int64? { (value(key) as? NSNumber)?.int64Value }
    private func bool(_ key: String) -> Bool { (value(key) as? NSNumber)?.boolValue ?? false }

    private static func int(_ dict: [String: Any]?, _ key: String) -> Int64? {
        (dict?[key] as? NSNumber)?.int64Value
    }

    private func smc(_ key: String) -> Double? {
        guard hasSMC else { return nil }
        var v = 0.0
        let ok = key.withCString { smc_read($0, &v) }
        return ok && v.isFinite ? v : nil
    }

    /// Registry values that change slowly; refreshed every few seconds or on plug/unplug.
    private func readSlow() {
        var s = PowerSample()
        s.hasBattery = true
        s.adapterConnected = bool("ExternalConnected")
        s.isCharging = bool("IsCharging")
        s.fullyCharged = bool("FullyCharged")
        s.batteryPercent = Int(int("CurrentCapacity") ?? 0)
        s.cycleCount = Int(int("CycleCount") ?? 0)

        if let raw = value("BatteryData") as? [String: Any],
           let design = Self.int(raw, "DesignCapacity"), design > 0,
           let full = Self.int(raw, "FullChargeCapacity") {
            s.healthPercent = Int((Double(full) / Double(design) * 100).rounded())
        }

        let minutes: Int64? = s.adapterConnected ? int("AvgTimeToFull") : int("AvgTimeToEmpty")
        if let m = minutes, m > 0, m < 65535 { s.minutesRemaining = Int(m) }

        if s.adapterConnected, let adapter = value("AdapterDetails") as? [String: Any] {
            s.adapterWatts = Int(Self.int(adapter, "Watts") ?? 0)
            s.adapterName = (adapter["Name"] as? String) ?? (s.adapterWatts > 0 ? "\(s.adapterWatts) W source" : nil)
        }

        if let t = value("PowerTelemetryData") as? [String: Any] {
            s.hasTelemetry = true
            func w(_ key: String) -> Double { Double(Self.int(t, key) ?? 0) / 1000 }
            let input = w("SystemPowerIn"), loss = w("AdapterEfficiencyLoss")
            if input > 1, loss >= 0 { lossRatio = min(0.3, loss / input) }
            // Fallback values for Macs without the SMC power keys.
            s.system = max(0, w("SystemLoad"))
            if s.adapterConnected { s.input = max(0, input) }
            let mA = int("Amperage") ?? 0
            let magnitude = abs(w("BatteryPower"))
            s.battery = mA >= 0 ? magnitude : -magnitude
        } else {
            let v = Double(int("Voltage") ?? 0) / 1000, a = Double(int("Amperage") ?? 0) / 1000
            s.battery = v * a
            if !s.adapterConnected { s.system = max(0, -s.battery) }
        }
        slow = s
        lastSlowRead = Date()
        lastExternalConnected = s.adapterConnected
    }

    /// Splits system power into SoC blocks (CLPC energy counters), display backlight (SMC `PDBR`)
    /// and whatever remains. Without CLPC, falls back to the SMC SoC rail (`PHPC`).
    private func components(system: Double) -> [PowerComponent] {
        let display = max(0, smc("PDBR") ?? 0)
        var list: [PowerComponent] = []
        var accounted = display

        var values = soc
        if hasCLPC, values.withUnsafeMutableBufferPointer({ clpc_sample($0.baseAddress) }) {
            soc = values
        }
        if hasCLPC {
            let cpu = soc[Int(CLPC_CPU)], gpu = soc[Int(CLPC_GPU)], ane = soc[Int(CLPC_ANE)]
            let dram = soc[Int(CLPC_DRAM)], dcs = soc[Int(CLPC_DCS)], package = soc[Int(CLPC_PACKAGE)]
            let parts = cpu + gpu + ane + dram + dcs
            list = [
                PowerComponent(kind: .cpu, watts: cpu),
                PowerComponent(kind: .gpu, watts: gpu),
                PowerComponent(kind: .ane, watts: ane),
                PowerComponent(kind: .dram, watts: dram),
                PowerComponent(kind: .dcs, watts: dcs),
                PowerComponent(kind: .fabric, watts: max(0, package - parts)),
            ]
            accounted += max(package, parts)
        } else if let socRail = smc("PHPC"), socRail > 0 {
            list = [PowerComponent(kind: .soc, watts: socRail)]
            accounted += socRail
        }
        list.append(PowerComponent(kind: .display, watts: display))
        list.append(PowerComponent(kind: .rest, watts: max(0, system - accounted)))
        return list
    }

    func read() -> PowerSample {
        guard service != IO_OBJECT_NULL else { return PowerSample() }

        // Plug/unplug flips this flag promptly; re-read details right away when it does.
        let external = bool("ExternalConnected")
        if external != lastExternalConnected || Date().timeIntervalSince(lastSlowRead) > 5 {
            readSlow()
        }
        var s = slow
        s.timestamp = Date()

        let mV = Double(int("Voltage") ?? 0)
        let mA = Double(int("Amperage") ?? 0)
        s.batteryVolts = mV / 1000
        s.batteryAmps = mA / 1000

        if let input = smc("PDTR"), let system = smc("PSTR") {
            s.hasTelemetry = true
            s.input = max(0, input)
            s.system = max(0, system)
            s.adapterConnected = s.input > 0.3
            s.inputVolts = s.adapterConnected ? (smc("VD0R") ?? 0) : 0
            s.inputAmps = s.adapterConnected ? (smc("ID0R") ?? 0) : 0
            // Battery = what comes in minus what the system uses (positive = charging).
            // (SMC `PPBR` only covers the discharge rail, so it can't be used while charging.)
            s.battery = s.input - s.system
            // The two SMC sensors disagree by a watt or so; if the battery itself reports no
            // current, a small imbalance is measurement noise, not charging.
            if abs(s.battery) < 2.5 && abs(s.batteryAmps) < 0.05 { s.battery = 0 }
            s.loss = s.input * lossRatio
        } else {
            s.loss = s.adapterConnected ? s.input * lossRatio : 0
        }

        if !s.adapterConnected { s.input = 0; s.loss = 0; s.adapterName = nil; s.adapterWatts = 0 }
        if s.hasTelemetry { s.components = components(system: s.system) }
        if abs(s.battery) < 0.1 { s.battery = 0 }
        s.wall = s.adapterConnected ? s.input + s.loss : 0
        return s
    }
}
