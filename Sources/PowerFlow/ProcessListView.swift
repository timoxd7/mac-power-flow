import AppKit
import SwiftUI

/// App / executable icons, cached by path (NSWorkspace lookups are not free).
@MainActor
enum ProcessIcons {
    private static var cache: [String: NSImage] = [:]
    private static let generic: NSImage = {
        let img = NSWorkspace.shared.icon(for: .unixExecutable)
        img.size = NSSize(width: 16, height: 16)
        return img
    }()

    static func icon(for p: ProcessPower) -> NSImage {
        guard let path = p.appPath else { return generic }
        if let img = cache[path] { return img }
        let img = NSWorkspace.shared.icon(forFile: path)
        img.size = NSSize(width: 16, height: 16)
        cache[path] = img
        return img
    }
}

struct ProcessListView: View {
    var snapshot: ProcessSnapshot
    var ready: Bool
    var systemWatts: Double
    var coverage: Double
    @Bindable private var settings = AppSettings.shared

    private var coverageText: String? {
        let window = settings.processWindow
        guard window > 0, ready, coverage + 0.5 < window else { return nil }
        let s = Int(coverage.rounded())
        return "collected \(s / 60):" + String(format: "%02d", s % 60) + " so far"
    }

    private enum Row: Identifiable {
        case process(ProcessPower)
        case unattributed(Double)

        var id: String {
            switch self {
            case .process(let p): "p\(p.pid)"
            case .unattributed: "unattributed"
            }
        }
        var total: Double {
            switch self {
            case .process(let p): p.total
            case .unattributed(let w): w
            }
        }
    }

    private var rows: [Row] {
        var rows = snapshot.processes.map(Row.process)
        if snapshot.unattributedCPU >= 0.05 {
            let i = rows.firstIndex { $0.total < snapshot.unattributedCPU } ?? rows.count
            rows.insert(.unattributed(snapshot.unattributedCPU), at: i)
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Processes")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("CPU measured per process · GPU split by GPU time · display, memory and the rest of the system are not attributed")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if let text = coverageText {
                    Text(text)
                        .font(.system(size: 10))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                Text("Average")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Picker("Average", selection: $settings.processWindow) {
                    ForEach(AppSettings.processWindows, id: \.seconds) { Text($0.title).tag($0.seconds) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .help("Average each process's power over this time window")
            }
            header
            if !ready {
                Text("Measuring…")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let rows = rows
                let maxTotal = max(rows.first?.total ?? 1, 0.5)
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(rows) { row in
                            switch row {
                            case .process(let p): ProcessRow(process: p, maxTotal: maxTotal, systemWatts: systemWatts)
                            case .unattributed(let w): UnattributedRow(watts: w, maxTotal: maxTotal, count: snapshot.unreadableCount)
                            }
                        }
                    }
                }
                .scrollIndicators(.automatic)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("Process").frame(maxWidth: .infinity, alignment: .leading)
            Text("PID").frame(width: ProcessRow.pidWidth, alignment: .trailing)
            Text("CPU").frame(width: ProcessRow.numWidth, alignment: .trailing)
            Text("CPU W").frame(width: ProcessRow.numWidth, alignment: .trailing)
            Text("GPU W").frame(width: ProcessRow.numWidth, alignment: .trailing)
            Text("Power").frame(width: ProcessRow.barWidth + ProcessRow.numWidth + 8, alignment: .leading)
                .padding(.leading, 16)
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
    }
}

private struct PowerBar: View {
    var cpu: Double
    var gpu: Double
    var maxTotal: Double

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            HStack(spacing: 0) {
                Rectangle().fill(Color(Palette.cpu))
                    .frame(width: max(0, w * cpu / maxTotal))
                Rectangle().fill(Color(Palette.gpu))
                    .frame(width: max(0, w * gpu / maxTotal))
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: 2))
            .background(RoundedRectangle(cornerRadius: 2).fill(Color.secondary.opacity(0.12)))
        }
        .frame(width: ProcessRow.barWidth, height: 6)
    }
}

private struct ProcessRow: View {
    static let pidWidth: CGFloat = 56
    static let numWidth: CGFloat = 62
    static let barWidth: CGFloat = 140

    /// Two decimals below 1 W so small consumers still rank visibly.
    static func watts(_ w: Double) -> String {
        w < 1 ? String(format: "%.2f W", w) : Fmt.watts(w)
    }

    var process: ProcessPower
    var maxTotal: Double
    var systemWatts: Double

    var body: some View {
        let p = process
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(nsImage: ProcessIcons.icon(for: p))
                    .frame(width: 16, height: 16)
                Text(p.name).lineLimit(1).truncationMode(.middle)
                if let detail = p.detail {
                    Text(detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                } else if let app = p.appName {
                    Text(app).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: String(p.pid)).foregroundStyle(.secondary)
                .frame(width: Self.pidWidth, alignment: .trailing)
            Text(p.cpuWatts == nil ? "—" : String(format: "%.0f %%", p.cpuPercent))
                .frame(width: Self.numWidth, alignment: .trailing)
            Text(p.cpuWatts.map { String(format: "%.2f", $0) } ?? "—")
                .frame(width: Self.numWidth, alignment: .trailing)
            Text(p.gpuWatts >= 0.005 ? String(format: "%.2f", p.gpuWatts) : "—")
                .frame(width: Self.numWidth, alignment: .trailing)
            HStack(spacing: 8) {
                PowerBar(cpu: p.cpuWatts ?? 0, gpu: p.gpuWatts, maxTotal: maxTotal)
                Text(Self.watts(p.total))
                    .fontWeight(.semibold)
                    .frame(width: Self.numWidth, alignment: .trailing)
            }
            .padding(.leading, 16)
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.05)))
        .help(p.appPath ?? p.name)
    }
}

private struct UnattributedRow: View {
    var watts: Double
    var maxTotal: Double
    var count: Int

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "gearshape.2")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 16, height: 16)
                if count > 0 {
                    Text("System processes & kernel").lineLimit(1)
                    Text("\(count) not readable without the helper").foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("Unattributed CPU").lineLimit(1)
                    Text("kernel work & measurement difference").foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("").frame(width: ProcessRow.pidWidth)
            Text("—").frame(width: ProcessRow.numWidth, alignment: .trailing)
            Text(String(format: "%.2f", watts)).frame(width: ProcessRow.numWidth, alignment: .trailing)
            Text("—").frame(width: ProcessRow.numWidth, alignment: .trailing)
            HStack(spacing: 8) {
                PowerBar(cpu: watts, gpu: 0, maxTotal: maxTotal)
                Text(ProcessRow.watts(watts))
                    .fontWeight(.semibold)
                    .frame(width: ProcessRow.numWidth, alignment: .trailing)
            }
            .padding(.leading, 16)
        }
        .font(.system(size: 11))
        .monospacedDigit()
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .help("Measured CPU power minus everything attributed to individual processes. Without the helper this is mostly processes owned by root (WindowServer, kernel_task, daemons), whose energy macOS only exposes to root. Install the helper in Settings to see them individually.")
    }
}
