import Foundation
import IOKit
import CSMC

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
    private var slow = PowerSample()
    private var lastSlowRead = Date.distantPast
    private var lastExternalConnected = false
    /// Adapter loss as a fraction of input power, from the (slow) registry telemetry.
    private var lossRatio = 0.0

    init() {
        service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        hasSMC = smc_open()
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
            s.loss = s.input * lossRatio
        } else {
            s.loss = s.adapterConnected ? s.input * lossRatio : 0
        }

        if !s.adapterConnected { s.input = 0; s.loss = 0; s.adapterName = nil; s.adapterWatts = 0 }
        if abs(s.battery) < 0.1 { s.battery = 0 }
        s.wall = s.adapterConnected ? s.input + s.loss : 0
        return s
    }
}
