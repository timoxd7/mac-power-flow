import SwiftUI

enum Fmt {
    static func watts(_ w: Double) -> String {
        let a = abs(w)
        if a < 0.05 { return "0 W" }
        return a < 10 ? String(format: "%.1f W", a) : String(format: "%.0f W", a)
    }

    static func duration(_ minutes: Int) -> String {
        minutes >= 60 ? "\(minutes / 60)h \(String(format: "%02d", minutes % 60))m" : "\(minutes)m"
    }
}

struct NodeCard: View {
    var icon: String
    var title: String
    var value: String
    var subtitle: String
    var tint: Color
    var active: Bool
    var size: CGSize = FlowLayout.card

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: size.height > 60 ? 20 : 15, weight: .semibold))
                .foregroundStyle(active ? tint : .secondary)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary).lineLimit(1)
                Text(value)
                    .font(.system(size: size.height > 60 ? 22 : 15, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(active ? .primary : .secondary)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(width: size.width, height: size.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(active ? tint.opacity(0.55) : Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

struct HubNode: View {
    var tint: Color

    var body: some View {
        ZStack {
            Circle().fill(.regularMaterial)
            Circle().strokeBorder(tint.opacity(0.6), lineWidth: 1.5)
            Image(systemName: "bolt.fill")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.primary)
        }
        .frame(width: FlowLayout.hubSize, height: FlowLayout.hubSize)
        .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
    }
}

extension PowerComponent {
    var color: NSColor {
        switch kind {
        case .cpu, .soc: Palette.cpu
        case .gpu: Palette.gpu
        case .ane: Palette.ane
        case .dram: Palette.dram
        case .dcs: Palette.dcs
        case .fabric: Palette.fabric
        case .display: Palette.display
        case .rest: Palette.rest
        }
    }
}

/// Compact one-line card for a component of System.
struct ComponentCard: View {
    var component: PowerComponent
    var share: Double

    var body: some View {
        let active = component.watts >= 0.1
        let tint = Color(component.color)
        HStack(spacing: 8) {
            Image(systemName: component.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? tint : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(component.title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                Text(String(format: "%.0f %%", share * 100) + (component.detail.isEmpty ? "" : " · " + component.detail))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(Fmt.watts(component.watts))
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(active ? .primary : .secondary)
                .fixedSize()
                .layoutPriority(1)
        }
        .padding(.horizontal, 9)
        .frame(width: FlowLayout.componentCard.width, height: FlowLayout.componentCard.height)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(active ? tint.opacity(0.5) : Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.1), radius: 4, y: 1)
    }
}

struct FlowDiagram: View {
    var sample: PowerSample
    var scale: Double

    private func specs(_ L: FlowLayout) -> [FlowSpec] {
        let s = sample
        let hubColor = s.batteryDischarging > s.input ? Palette.battery : Palette.adapter
        let charging = s.battery >= 0
        // Component bands leave System stacked like a Sankey: each band's slot is as thick as its flow.
        let widths = s.components.map { FlowLayerView.bandWidth($0.watts, scale: scale) }
        var y = L.system.y - widths.reduce(0, +) / 2
        var componentSpecs: [FlowSpec] = []
        for (i, c) in s.components.enumerated() where i < L.components.count {
            let from = CGPoint(x: L.system.x, y: y + widths[i] / 2)
            y += widths[i]
            componentSpecs.append(FlowSpec(watts: c.watts, from: from, to: L.components[i],
                                           fromColor: Palette.system, toColor: c.color, shape: .sCurve))
        }
        return componentSpecs + [
            FlowSpec(watts: s.input, from: L.adapter, to: L.hub,
                     fromColor: Palette.adapter, toColor: Palette.adapter, shape: .sCurve),
            FlowSpec(watts: s.loss, from: L.adapter, to: L.loss,
                     fromColor: Palette.adapter, toColor: Palette.loss, shape: .elbow),
            FlowSpec(watts: s.system, from: L.hub, to: L.system,
                     fromColor: hubColor, toColor: Palette.system, shape: .sCurve),
            charging
                ? FlowSpec(watts: s.batteryCharging, from: L.hub, to: L.battery,
                           fromColor: hubColor, toColor: Palette.battery, shape: .sCurve)
                : FlowSpec(watts: s.batteryDischarging, from: L.battery, to: L.hub,
                           fromColor: Palette.battery, toColor: Palette.battery, shape: .sCurve),
        ]
    }

    private var batteryIcon: String {
        if sample.isCharging || sample.battery > 0.1 { return "battery.100percent.bolt" }
        switch sample.batteryPercent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private var batteryTitle: String {
        if sample.battery > 0.1 { return "Battery · Charging" }
        if sample.battery < -0.1 { return "Battery · In use" }
        return sample.fullyCharged ? "Battery · Full" : "Battery · Idle"
    }

    private var batterySubtitle: String {
        var parts = ["\(sample.batteryPercent) %"]
        if let m = sample.minutesRemaining, abs(sample.battery) > 0.1 {
            parts.append(sample.battery > 0 ? "\(Fmt.duration(m)) to full" : "\(Fmt.duration(m)) left")
        }
        return parts.joined(separator: " · ")
    }

    private var adapterSubtitle: String {
        guard sample.adapterConnected else { return "Not connected" }
        if let name = sample.adapterName {
            return name.replacingOccurrences(of: " Power Adapter", with: "")
        }
        return "Connected"
    }

    var body: some View {
        GeometryReader { geo in
            let s = sample
            let L = FlowLayout(size: geo.size, componentCount: s.components.count)
            ZStack(alignment: .topLeading) {
                FlowLayers(specs: specs(L), scale: scale, size: geo.size)
                    .frame(width: geo.size.width, height: geo.size.height)

                if s.adapterConnected {
                    Text("\(Fmt.watts(s.input)) in" + (s.inputVolts > 0 ? String(format: " · %.1f V", s.inputVolts) : ""))
                        .font(.system(size: 10, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary).lineLimit(1)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.thinMaterial, in: Capsule())
                        .position(L.inputLabel)
                }

                NodeCard(icon: "powerplug.fill", title: "Wall",
                         value: s.adapterConnected ? Fmt.watts(s.wall) : "—",
                         subtitle: adapterSubtitle,
                         tint: Color(Palette.adapter), active: s.wall > 0.1)
                    .position(L.adapter)

                NodeCard(icon: "flame.fill", title: "Adapter loss",
                         value: Fmt.watts(s.loss), subtitle: "",
                         tint: Color(Palette.loss), active: s.loss > 0.1,
                         size: FlowLayout.smallCard)
                    .position(L.loss)

                HubNode(tint: Color(s.batteryDischarging > s.input ? Palette.battery : Palette.adapter))
                    .position(L.hub)

                ForEach(Array(s.components.enumerated()), id: \.element.id) { i, c in
                    if i < L.components.count {
                        ComponentCard(component: c, share: s.system > 0 ? c.watts / s.system : 0)
                            .position(L.components[i])
                    }
                }

                NodeCard(icon: "laptopcomputer", title: "System",
                         value: Fmt.watts(s.system),
                         subtitle: s.hasTelemetry ? "total consumption" : "estimated",
                         tint: Color(Palette.system), active: s.system > 0.1)
                    .position(L.system)

                NodeCard(icon: batteryIcon, title: batteryTitle,
                         value: (s.battery < -0.05 ? "−" : "") + Fmt.watts(s.battery),
                         subtitle: batterySubtitle,
                         tint: Color(Palette.battery), active: abs(s.battery) > 0.1)
                    .position(L.battery)
            }
        }
    }
}
