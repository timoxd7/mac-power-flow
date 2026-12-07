import SwiftUI

/// Lightweight line chart of the last few minutes, drawn with a single Canvas pass per sample.
struct HistoryChart: View {
    var history: History
    var minutes: Int

    private struct Series {
        let name: String
        let color: Color
        let value: (PowerSample) -> Double
    }

    private let series: [Series] = [
        Series(name: "Wall", color: Color(Palette.adapter)) { $0.wall },
        Series(name: "System", color: Color(Palette.system)) { $0.system },
        Series(name: "Battery", color: Color(Palette.battery)) { $0.battery },
    ]

    private static func niceStep(_ range: Double) -> Double {
        let raw = range / 4
        let mag = pow(10, floor(log10(max(raw, 0.001))))
        for m in [1.0, 2.0, 2.5, 5.0, 10.0] where raw <= m * mag { return m * mag }
        return 10 * mag
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                Text("Last \(minutes) minutes")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                ForEach(series, id: \.name) { s in
                    HStack(spacing: 5) {
                        Capsule().fill(s.color).frame(width: 12, height: 3)
                        Text(s.name).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }

            Canvas { ctx, size in
                draw(in: &ctx, size: size)
            }
        }
    }

    private func draw(in ctx: inout GraphicsContext, size: CGSize) {
        let n = history.items.count
        guard n > 1 else { return }

        var lo = 0.0, hi = 10.0
        history.forEach { _, s in
            for ser in series {
                let v = ser.value(s)
                lo = min(lo, v); hi = max(hi, v)
            }
        }
        let step = Self.niceStep(hi - lo)
        lo = floor(lo / step) * step
        hi = ceil(hi / step) * step

        let labelWidth: CGFloat = 34
        let plot = CGRect(x: labelWidth, y: 4, width: size.width - labelWidth, height: size.height - 8)
        let xStep = plot.width / CGFloat(history.capacity - 1)
        let xStart = plot.maxX - CGFloat(n - 1) * xStep
        func y(_ v: Double) -> CGFloat { plot.maxY - CGFloat((v - lo) / (hi - lo)) * plot.height }

        // Grid + labels.
        var v = lo
        while v <= hi + step / 2 {
            let yy = y(v)
            var line = Path()
            line.move(to: CGPoint(x: plot.minX, y: yy))
            line.addLine(to: CGPoint(x: plot.maxX, y: yy))
            ctx.stroke(line, with: .color(.secondary.opacity(v == 0 ? 0.45 : 0.15)),
                       style: StrokeStyle(lineWidth: 1, dash: v == 0 ? [] : [2, 3]))
            ctx.draw(Text("\(Int(v)) W").font(.system(size: 9)).foregroundStyle(.secondary),
                     at: CGPoint(x: labelWidth - 6, y: yy), anchor: .trailing)
            v += step
        }

        for ser in series {
            var path = Path()
            history.forEach { i, s in
                let p = CGPoint(x: xStart + CGFloat(i) * xStep, y: y(ser.value(s)))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            ctx.stroke(path, with: .color(ser.color),
                       style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
    }
}
