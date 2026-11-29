// Usage: swift <this file> out.png [A|B]   -> 1024x1024 PNG, variant A by default (the chosen one).
// Core Graphics / NSBezierPath only: no SF Symbols, no outside artwork.
import AppKit

let args = CommandLine.arguments
guard args.count >= 2 else { fputs("usage: swift \(args[0]) out.png [A|B]\n", stderr); exit(2) }
let variant = args.count > 2 ? args[2].uppercased() : "A"

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024,
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let gc = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = gc

/// Apple icon grid: an 824 px body centred on the 1024 px canvas; the margin holds the shadow.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}
func white(_ alpha: CGFloat) -> NSColor { NSColor(white: 1, alpha: alpha) }
func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x, y: y) }
/// A point at `angle` degrees (0 = right, 90 = up) and `distance` from `centre`.
func polar(_ centre: NSPoint, _ distance: CGFloat, _ angle: CGFloat) -> NSPoint {
    pt(centre.x + distance * cos(angle * .pi / 180), centre.y + distance * sin(angle * .pi / 180))
}

/// Continuous-corner "squircle" (superellipse, exponent 5 ~ Apple's 185 px corner on 824 px).
func squircle(_ r: NSRect) -> NSBezierPath {
    let path = NSBezierPath()
    for step in 0..<720 {
        let t = CGFloat(step) / 720 * 2 * .pi
        let c = cos(t), s = sin(t)
        let point = pt(r.midX + r.width / 2 * (c < 0 ? -1 : 1) * pow(abs(c), 0.4),
                       r.midY + r.height / 2 * (s < 0 ? -1 : 1) * pow(abs(s), 0.4))
        if step == 0 { path.move(to: point) } else { path.line(to: point) }
    }
    path.close()
    return path
}
func circle(_ centre: NSPoint, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(ovalIn: NSRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
}
func arc(_ centre: NSPoint, _ radius: CGFloat, from: CGFloat, to: CGFloat, width: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    path.appendArc(withCenter: centre, radius: radius, startAngle: from, endAngle: to, clockwise: from > to)
    path.lineWidth = width
    path.lineCapStyle = .round
    return path
}
func line(_ a: NSPoint, _ b: NSPoint, width: CGFloat) -> NSBezierPath {
    let path = NSBezierPath()
    path.move(to: a); path.line(to: b)
    path.lineWidth = width
    path.lineCapStyle = .round
    return path
}
func shadowed(blur: CGFloat, dy: CGFloat, color: NSColor, _ draw: () -> Void) {
    gc.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = blur
    shadow.shadowOffset = NSSize(width: 0, height: dy)
    shadow.shadowColor = color
    shadow.set()
    draw()
    gc.restoreGraphicsState()
}
func clipped(_ path: NSBezierPath, _ draw: () -> Void) {
    gc.saveGraphicsState()
    path.addClip()
    draw()
    gc.restoreGraphicsState()
}
func glow(_ centre: NSPoint, _ radius: CGFloat, _ color: NSColor) {
    NSGradient(colors: [color, color.withAlphaComponent(0)])!
        .draw(fromCenter: centre, radius: 0, toCenter: centre, radius: radius, options: [])
}

/// The tile: drop shadow, top-to-bottom gradient, a soft light from above, a darker foot, a glass rim.
func tile(_ colors: [NSColor]) {
    let shape = squircle(body)
    shadowed(blur: 26, dy: -12, color: NSColor(white: 0, alpha: 0.32)) { colors.last!.setFill(); shape.fill() }
    NSGradient(colors: colors)!.draw(in: shape, angle: -90)
    clipped(shape) {
        glow(pt(512, 1010), 640, white(0.20))
        NSGradient(colors: [NSColor(white: 0, alpha: 0.16), NSColor(white: 0, alpha: 0)])!
            .draw(in: NSRect(x: 100, y: 100, width: 824, height: 280), angle: 90)
        white(0.14).setStroke()
        shape.lineWidth = 10   // half is clipped away: a 5 px inner rim
        shape.stroke()
    }
}

func finish() {
    gc.flushGraphics()
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
}

// TuneVPN. A: a shield with a tunnel mouth: the only way out is through the tunnel.
//          B: looking down the tunnel: nested mouths lead to the light.
if variant == "B" {
    tile([rgb(0x1E4A5A), rgb(0x081822)])
    // Nested tunnel mouths, each one lighter: looking down the tunnel to the light.
    func mouth(_ halfWidth: CGFloat, _ base: CGFloat, _ top: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: pt(512 - halfWidth, base))
        path.line(to: pt(512 - halfWidth, top - halfWidth))
        path.appendArc(withCenter: pt(512, top - halfWidth), radius: halfWidth, startAngle: 180, endAngle: 0, clockwise: true)
        path.line(to: pt(512 + halfWidth, base))
        path.close()
        return path
    }
    let rings: [(CGFloat, CGFloat, UInt32, UInt32)] = [(290, 800, 0x18A383, 0x0B5F5A), (205, 690, 0x2BD9A0, 0x129A7C),
                                                      (125, 585, 0x8DFBD0, 0x35D9A2)]
    for (halfWidth, top, light, dark) in rings {
        let shape = mouth(halfWidth, 236, top)
        shadowed(blur: 30, dy: -10, color: rgb(0x02161A, 0.55)) { rgb(dark).setFill(); shape.fill() }
        NSGradient(colors: [rgb(light), rgb(dark)])!.draw(in: shape, angle: -90)
    }
    let light = mouth(56, 236, 470)
    shadowed(blur: 50, dy: 0, color: white(0.9)) { NSColor.white.setFill(); light.fill() }
} else {
    tile([rgb(0x34D690), rgb(0x08706C)])
    let shield = NSBezierPath()
    shield.move(to: pt(512, 826))
    shield.curve(to: pt(768, 716), controlPoint1: pt(590, 776), controlPoint2: pt(684, 734))
    shield.curve(to: pt(512, 206), controlPoint1: pt(784, 452), controlPoint2: pt(668, 282))
    shield.curve(to: pt(256, 716), controlPoint1: pt(356, 282), controlPoint2: pt(240, 452))
    shield.curve(to: pt(512, 826), controlPoint1: pt(340, 734), controlPoint2: pt(434, 776))
    shield.close()
    shadowed(blur: 40, dy: -20, color: rgb(0x033B3A, 0.5)) { NSColor.white.setFill(); shield.fill() }
    NSGradient(colors: [rgb(0xFFFFFF), rgb(0xD9F2E8)])!.draw(in: shield, angle: -90)
    func mouth(_ halfWidth: CGFloat, _ base: CGFloat, _ top: CGFloat) -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: pt(512 - halfWidth, base))
        path.line(to: pt(512 - halfWidth, top - halfWidth))
        path.appendArc(withCenter: pt(512, top - halfWidth), radius: halfWidth, startAngle: 180, endAngle: 0, clockwise: true)
        path.line(to: pt(512 + halfWidth, base))
        path.close()
        return path
    }
    let outer = mouth(128, 372, 668)
    NSGradient(colors: [rgb(0x0C8C78), rgb(0x054B4E)])!.draw(in: outer, angle: -90)
    clipped(outer) {
        glow(pt(512, 372), 190, rgb(0x7CF7C4, 0.95))
        rgb(0xD9FFF0).setFill(); mouth(46, 372, 500).fill()
    }
}
finish()

extension NSBezierPath {
    func strokeWith(_ color: NSColor) { color.setStroke(); stroke() }
}
