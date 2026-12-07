// Renders the app icon (1024×1024 PNG). Usage: swift scripts/make_icon.swift out.png
import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: r, green: g, blue: b, alpha: a)
}
let space = CGColorSpace(name: CGColorSpace.sRGB)!

// macOS icon grid: 824pt body centred in 1024 canvas, continuous-ish corners.
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let shape = CGPath(roundedRect: body, cornerWidth: 185, cornerHeight: 185, transform: nil)

// Drop shadow under the tile.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0, 0, 0, 0.35))
ctx.addPath(shape); ctx.setFillColor(rgb(0.08, 0.09, 0.12)); ctx.fillPath()
ctx.restoreGState()

// Background gradient.
ctx.saveGState()
ctx.addPath(shape); ctx.clip()
let bg = CGGradient(colorsSpace: space, colors: [rgb(0.17, 0.19, 0.25), rgb(0.06, 0.07, 0.10)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

// Flow bands: one amber source splitting into blue (system) and green (battery).
let src = CGPoint(x: 250, y: 512)
let hub = CGPoint(x: 470, y: 512)
let sysEnd = CGPoint(x: 800, y: 690)
let batEnd = CGPoint(x: 800, y: 334)

func band(from a: CGPoint, to b: CGPoint, width: CGFloat, c0: CGColor, c1: CGColor) {
    let p = CGMutablePath()
    p.move(to: a)
    let mx = (a.x + b.x) / 2
    p.addCurve(to: b, control1: CGPoint(x: mx, y: a.y), control2: CGPoint(x: mx, y: b.y))
    ctx.saveGState()
    ctx.addPath(p.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 10))
    ctx.clip()
    let g = CGGradient(colorsSpace: space, colors: [c0, c0, c1] as CFArray, locations: [0, 0.2, 0.85])!
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
}

let amber = rgb(1.0, 0.69, 0.13), blue = rgb(0.30, 0.56, 1.0), green = rgb(0.20, 0.80, 0.40)
let sysStart = CGPoint(x: hub.x, y: hub.y + 37), batStart = CGPoint(x: hub.x, y: hub.y - 37)
band(from: sysStart, to: sysEnd, width: 76, c0: amber, c1: blue)
band(from: batStart, to: batEnd, width: 76, c0: amber, c1: green)
band(from: src, to: CGPoint(x: hub.x + 1, y: hub.y), width: 150, c0: amber, c1: amber)

// Particles along the bands.
func dots(from a: CGPoint, to b: CGPoint, ts: [CGFloat], r: CGFloat) {
    let mx = (a.x + b.x) / 2
    let c1 = CGPoint(x: mx, y: a.y), c2 = CGPoint(x: mx, y: b.y)
    for t in ts {
        let u = 1 - t
        let x = u*u*u*a.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*b.x
        let y = u*u*u*a.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*b.y
        ctx.setFillColor(rgb(1, 1, 1, 0.9))
        ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
}
dots(from: sysStart, to: sysEnd, ts: [0.3, 0.66], r: 14)
dots(from: batStart, to: batEnd, ts: [0.3, 0.66], r: 14)
dots(from: src, to: hub, ts: [0.72], r: 14)

// Source node with a lightning bolt.
let nodeR: CGFloat = 128
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 20, color: rgb(0, 0, 0, 0.4))
ctx.setFillColor(rgb(1.0, 0.74, 0.20))
ctx.fillEllipse(in: CGRect(x: src.x - nodeR, y: src.y - nodeR, width: 2 * nodeR, height: 2 * nodeR))
ctx.restoreGState()
let shine = CGGradient(colorsSpace: space, colors: [rgb(1, 0.85, 0.45), rgb(1.0, 0.58, 0.08)] as CFArray, locations: [0, 1])!
ctx.saveGState()
ctx.addEllipse(in: CGRect(x: src.x - nodeR, y: src.y - nodeR, width: 2 * nodeR, height: 2 * nodeR)); ctx.clip()
ctx.drawLinearGradient(shine, start: CGPoint(x: src.x, y: src.y + nodeR), end: CGPoint(x: src.x, y: src.y - nodeR), options: [])
ctx.restoreGState()

let bolt = CGMutablePath()
let k: CGFloat = 1.0
let pts: [CGPoint] = [(22, 92), (-52, -8), (-4, -8), (-22, -92), (52, 12), (4, 12)].map {
    CGPoint(x: src.x + $0.0 * k, y: src.y + $0.1 * k)
}
bolt.addLines(between: pts); bolt.closeSubpath()
ctx.addPath(bolt); ctx.setFillColor(rgb(0.12, 0.10, 0.08)); ctx.fillPath()

// End caps for the sinks.
for (p, c) in [(sysEnd, blue), (batEnd, green)] {
    ctx.setFillColor(c)
    ctx.fillEllipse(in: CGRect(x: p.x - 58, y: p.y - 58, width: 116, height: 116))
    ctx.setFillColor(rgb(1, 1, 1, 0.92))
    ctx.fillEllipse(in: CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44))
}

// Subtle top highlight.
let hl = CGGradient(colorsSpace: space, colors: [rgb(1, 1, 1, 0.10), rgb(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
ctx.drawLinearGradient(hl, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 600), options: [])
ctx.restoreGState()

// Hairline edge.
ctx.addPath(shape); ctx.setStrokeColor(rgb(1, 1, 1, 0.08)); ctx.setLineWidth(3); ctx.strokePath()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
