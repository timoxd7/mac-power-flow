import AppKit
import QuartzCore
import SwiftUI

/// Shared geometry for the diagram so the Core Animation flows and the SwiftUI cards line up.
struct FlowLayout: Equatable {
    static let card = CGSize(width: 172, height: 74)
    static let smallCard = CGSize(width: 150, height: 50)
    static let hubSize: CGFloat = 72

    let size: CGSize
    let adapter: CGPoint
    let hub: CGPoint
    let system: CGPoint
    let battery: CGPoint
    let loss: CGPoint

    init(size: CGSize) {
        self.size = size
        let w = size.width, h = size.height
        let pad: CGFloat = 16
        let leftX = pad + Self.card.width / 2
        let rightX = w - pad - Self.card.width / 2
        let midY = (h * 0.40).rounded()
        adapter = CGPoint(x: leftX, y: midY)
        hub = CGPoint(x: (w / 2).rounded(), y: midY)
        system = CGPoint(x: rightX, y: max(Self.card.height / 2 + pad, (h * 0.17).rounded()))
        battery = CGPoint(x: rightX, y: (h * 0.66).rounded())
        loss = CGPoint(x: ((leftX + w / 2) / 2).rounded(), y: h - pad - Self.smallCard.height / 2)
    }

    /// Midpoint of the adapter → Mac band, for its label.
    var inputLabel: CGPoint {
        CGPoint(x: (adapter.x + Self.card.width / 2 + hub.x - Self.hubSize / 2) / 2, y: adapter.y - 30)
    }
}

/// Visual description of one flow, computed from a sample.
struct FlowSpec: Equatable {
    var watts: Double
    var from: CGPoint
    var to: CGPoint
    var fromColor: NSColor
    var toColor: NSColor
    var shape: Shape

    enum Shape: Equatable { case sCurve, elbow }
}

enum Palette {
    static let adapter = NSColor(srgbRed: 1.00, green: 0.69, blue: 0.13, alpha: 1)
    static let system = NSColor(srgbRed: 0.30, green: 0.56, blue: 1.00, alpha: 1)
    static let battery = NSColor(srgbRed: 0.20, green: 0.80, blue: 0.40, alpha: 1)
    static let loss = NSColor(srgbRed: 1.00, green: 0.36, blue: 0.30, alpha: 1)
    static let idle = NSColor.secondaryLabelColor
}

extension Color {
    init(_ ns: NSColor) { self.init(nsColor: ns) }
}

/// Draws the flow bands and their moving particles with Core Animation.
/// All motion runs in the render server; the app only touches layers once per sample.
final class FlowLayerView: NSView {
    private final class Link {
        let gradient = CAGradientLayer()
        let band = CAShapeLayer()
        let clock = CALayer()       // its `speed` sets how fast the particles travel
        let dots = CAShapeLayer()
        var spec: FlowSpec?
        var size: CGSize = .zero

        static let period: CGFloat = 22

        init(parent: CALayer) {
            band.fillColor = nil
            band.strokeColor = NSColor.white.cgColor
            band.lineCap = .round
            gradient.mask = band
            gradient.opacity = 0.55

            dots.fillColor = nil
            dots.strokeColor = NSColor.white.withAlphaComponent(0.92).cgColor
            dots.lineCap = .round
            dots.lineDashPattern = [0.001, NSNumber(value: Double(Self.period))]
            dots.opacity = 0

            clock.addSublayer(dots)
            parent.addSublayer(gradient)
            parent.addSublayer(clock)
        }

        func ensureAnimation() {
            guard dots.animation(forKey: "flow") == nil else { return }
            let a = CABasicAnimation(keyPath: "lineDashPhase")
            a.fromValue = Self.period
            a.toValue = 0
            a.duration = 1
            a.repeatCount = .infinity
            a.isRemovedOnCompletion = false
            // 60 fps is plenty for drifting dots; don't make WindowServer render them at 120 Hz.
            a.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            dots.add(a, forKey: "flow")
        }

        func setSpeed(_ s: Float) {
            guard abs(s - clock.speed) > 0.02 else { return }
            let now = CACurrentMediaTime()
            let local = clock.convertTime(now, from: nil)
            clock.beginTime = now
            clock.timeOffset = local
            clock.speed = s
        }
    }

    private let root = CALayer()
    private var links: [Link] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(root)
        root.isGeometryFlipped = true
        root.actions = ["bounds": NSNull(), "position": NSNull(), "sublayers": NSNull()]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        links.forEach { $0.ensureAnimation() }
        updateScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateScale()
    }

    private func updateScale() {
        let scale = window?.backingScaleFactor ?? 2
        for l in links { l.band.contentsScale = scale; l.dots.contentsScale = scale }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        root.frame = bounds
        CATransaction.commit()
    }

    private static func path(_ spec: FlowSpec) -> CGPath {
        let p = CGMutablePath()
        p.move(to: spec.from)
        switch spec.shape {
        case .sCurve:
            let mx = (spec.from.x + spec.to.x) / 2
            p.addCurve(to: spec.to, control1: CGPoint(x: mx, y: spec.from.y), control2: CGPoint(x: mx, y: spec.to.y))
        case .elbow:
            // Leave horizontally, arrive vertically (or the reverse when flipped).
            let horizontalFirst = abs(spec.from.y - spec.to.y) > 0 && spec.from.y < spec.to.y
            let corner = horizontalFirst ? CGPoint(x: spec.to.x, y: spec.from.y) : CGPoint(x: spec.from.x, y: spec.to.y)
            p.addQuadCurve(to: spec.to, control: corner)
        }
        return p
    }

    func update(_ specs: [FlowSpec], scale: Double, size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        if links.count != specs.count {
            links.forEach { $0.gradient.removeFromSuperlayer(); $0.clock.removeFromSuperlayer() }
            links = specs.map { _ in Link(parent: root) }
            updateScale()
            if window != nil { links.forEach { $0.ensureAnimation() } }
        }

        let maxWidth: CGFloat = 36
        for (link, spec) in zip(links, specs) {
            let active = spec.watts >= 0.1
            let width = active ? min(maxWidth, max(3, CGFloat(spec.watts / scale) * maxWidth)) : 1.5
            let dotWidth = min(7, max(2.5, width * 0.36))
            // Points per second the particles travel: grows with power, gently capped.
            let pps = 18 + min(spec.watts, 150) * 1.6
            let speed = Float(pps / Double(Link.period))

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let geometryChanged = link.spec.map { $0.from != spec.from || $0.to != spec.to || $0.shape != spec.shape } ?? true
            if geometryChanged || link.size != bounds.size {
                let path = Self.path(spec)
                link.gradient.frame = bounds
                link.band.frame = link.gradient.bounds
                link.clock.frame = bounds
                link.dots.frame = link.clock.bounds
                link.band.path = path
                link.dots.path = path
                link.size = bounds.size
            }
            if bounds.width > 0, bounds.height > 0 {
                link.gradient.startPoint = CGPoint(x: spec.from.x / bounds.width, y: spec.from.y / bounds.height)
                link.gradient.endPoint = CGPoint(x: spec.to.x / bounds.width, y: spec.to.y / bounds.height)
            }
            CATransaction.commit()

            // Smoothly morph widths, colours and visibility.
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.6)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            link.band.lineWidth = width
            link.gradient.colors = active
                ? [spec.fromColor.cgColor, spec.toColor.cgColor]
                : [Palette.idle.withAlphaComponent(0.35).cgColor, Palette.idle.withAlphaComponent(0.35).cgColor]
            link.gradient.opacity = active ? 0.6 : 1
            CATransaction.commit()

            link.setSpeed(speed)
            // The dots live in the clock's time space, so stretch their duration by its speed.
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.6 * Double(link.clock.speed))
            link.dots.lineWidth = dotWidth
            link.dots.opacity = active ? 1 : 0
            CATransaction.commit()

            link.spec = spec
        }
    }
}

struct FlowLayers: NSViewRepresentable {
    var specs: [FlowSpec]
    var scale: Double
    var size: CGSize

    func makeNSView(context: Context) -> FlowLayerView { FlowLayerView(frame: .zero) }

    func updateNSView(_ view: FlowLayerView, context: Context) {
        view.update(specs, scale: scale, size: size)
    }
}
