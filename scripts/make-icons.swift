// Draws every Dowse icon from one set of numbers.
// Run from the repo root:  swift scripts/make-icons.swift [output folder]
import AppKit
import CoreText
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [CGFloat(hex >> 16 & 255) / 255, CGFloat(hex >> 8 & 255) / 255, CGFloat(hex & 255) / 255, alpha])!
}
func gradient(_ stops: [(UInt32, CGFloat)]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: stops.map { rgb($0.0) } as CFArray, locations: stops.map(\.1))!
}

// MARK: The mark, in a 100 x 100 box with y pointing down

/// A gold line that comes in from the left edge and ends at the thing that was found.
/// It runs off the edge on purpose: with a loose end it looks like a tadpole.
struct Mark {
    var line: CGFloat = 7.5
    var dot: CGFloat = 7.2
    static let end = CGPoint(x: 74, y: 29)
    static var path: CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -8, y: 76))
        p.addCurve(to: CGPoint(x: 48, y: 51), control1: CGPoint(x: 22, y: 72), control2: CGPoint(x: 30, y: 51))
        p.addCurve(to: end, control1: CGPoint(x: 62, y: 51), control2: CGPoint(x: 68, y: 42))
        return p
    }

    func draw(in c: CGContext, gray: Bool = false) {
        c.saveGState()
        c.addPath(Mark.path.copy(strokingWithWidth: line, lineCap: .round, lineJoin: .round, miterLimit: 1)); c.clip()
        let g = gray ? gradient([(0x9A9A9A, 0), (0xD0D0D0, 0.6), (0xF4F4F4, 1)]) : gradient([(0xE8892A, 0), (0xF5B84A, 0.6), (0xFFD98C, 1)])
        c.drawLinearGradient(g, start: CGPoint(x: 5, y: 80), end: CGPoint(x: 76, y: 28), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
        c.setFillColor(gray ? rgb(0xFFFFFF) : rgb(0xFFE9BC))
        c.fillEllipse(in: CGRect(x: Mark.end.x - dot, y: Mark.end.y - dot, width: dot * 2, height: dot * 2))
    }
}

// MARK: Canvas helpers

/// `box` is where the 100 x 100 drawing space lands, in pixels.
func image(_ w: Int, _ h: Int, opaque: Bool = false, _ body: (CGContext) -> Void) -> CGImage {
    let info: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: info.rawValue)!
    c.interpolationQuality = .high
    c.translateBy(x: 0, y: CGFloat(h)); c.scaleBy(x: 1, y: -1)
    body(c)
    return c.makeImage()!
}
func within(_ c: CGContext, _ box: CGRect, _ body: () -> Void) {
    c.saveGState()
    c.translateBy(x: box.minX, y: box.minY); c.scaleBy(x: box.width / 100, y: box.height / 100)
    body()
    c.restoreGState()
}
func save(_ image: CGImage, _ path: String) {
    let url = root.appendingPathComponent(path)
    try! FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, image, nil)
    precondition(CGImageDestinationFinalize(d), "could not write \(path)")
}

/// Dark ground with faint cracks. The cracks are left out at small sizes, where they turn to dirt.
func ground(_ c: CGContext, cracks: Bool, gray: Bool = false) {
    let g = gray ? gradient([(0x2A2A2A, 0), (0x0C0C0C, 1)]) : gradient([(0x36363D, 0), (0x101012, 1)])
    c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 100), options: [])
    guard cracks else { return }
    let p = CGMutablePath()
    for run in [[(-2, 62), (33, 40), (45, -2)], [(33, 40), (56, 70), (102, 55)], [(56, 70), (47, 102)], [(82, 61), (93, -2)]] {
        p.addLines(between: run.map { CGPoint(x: $0.0, y: $0.1) })
    }
    c.addPath(p); c.setStrokeColor(rgb(0xFFFFFF, 0.05)); c.setLineWidth(1); c.strokePath()
}

/// Apple's rounded square (continuous corners), as a path in the 100 box.
func tilePath(radius: CGFloat = 22.4) -> CGPath {
    // Superellipse-like corner made from Apple's published continuous-corner ratios.
    let r = radius / 1.0, s: CGFloat = 100
    let p = CGMutablePath()
    func pt(_ corner: Int, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
        switch corner { case 0: CGPoint(x: s - x * r, y: y * r)      // top right, x measured from the corner
        case 1: CGPoint(x: s - y * r, y: s - x * r)
        case 2: CGPoint(x: x * r, y: s - y * r)
        default: CGPoint(x: y * r, y: x * r) }
    }
    p.move(to: pt(0, 1.52866483, 0))
    for k in 0..<4 {
        p.addLine(to: pt(k, 1.52866483, 0))
        p.addCurve(to: pt(k, 0.66993427, 0.06549600), control1: pt(k, 1.08849323, 0), control2: pt(k, 0.86840689, 0))
        p.addLine(to: pt(k, 0.63149399, 0.07491100))
        p.addCurve(to: pt(k, 0.07491176, 0.63149399), control1: pt(k, 0.37282392, 0.16905899), control2: pt(k, 0.16906013, 0.37282401))
        p.addCurve(to: pt(k, 0, 1.52866483), control1: pt(k, 0, 0.86840701), control2: pt(k, 0, 1.08849299))
    }
    p.closeSubpath()
    return p
}

/// Rounded tile on a clear background.
func tile(_ size: Int, inset: CGFloat, shadow: Bool) -> CGImage {
    let small = size <= 64
    return image(size, size) { c in
        let s = CGFloat(size), box = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * inset, dy: s * inset)
        if shadow {
            c.saveGState()
            c.setShadow(offset: CGSize(width: 0, height: -s * 0.01), blur: s * 0.022, color: rgb(0, 0.35))
            within(c, box) { c.addPath(tilePath()); c.setFillColor(rgb(0x101012)); c.fillPath() }
            c.restoreGState()
        }
        within(c, box) {
            c.saveGState()
            c.addPath(tilePath()); c.clip()
            ground(c, cracks: !small)
            c.restoreGState()
            // A light edge, so the dark tile still shows on a dark Dock or toolbar.
            c.saveGState()
            c.addPath(tilePath()); c.clip()
            c.addPath(tilePath()); c.setStrokeColor(rgb(0xFFFFFF, small ? 0.22 : 0.16)); c.setLineWidth(small ? 200 / box.width : 1.6); c.strokePath()
            c.restoreGState()
            c.saveGState()
            c.addPath(tilePath()); c.clip()
            (size <= 32 ? Mark(line: 11, dot: 11) : size <= 64 ? Mark(line: 8.5, dot: 8.5) : Mark()).draw(in: c)
            c.restoreGState()
        }
    }
}

// MARK: Mac

for size in [16, 32, 64, 128, 256, 512, 1024] {
    save(tile(size, inset: 100.0 / 1024, shadow: size > 32), "Xcode/Assets.xcassets/AppIcon.appiconset/icon_\(size).png")
}
// Menu bar: the app icon as an outline, black on clear. macOS recolors it for light and dark bars.
func glyph(_ size: Int) -> CGImage {
    image(size, size) { c in
        c.scaleBy(x: CGFloat(size) / 18, y: CGFloat(size) / 18)
        c.setStrokeColor(rgb(0)); c.setFillColor(rgb(0)); c.setLineWidth(1.5)
        c.addPath(CGPath(roundedRect: CGRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5), cornerWidth: 3.9, cornerHeight: 3.9, transform: nil)); c.strokePath()
        c.move(to: CGPoint(x: 1.75, y: 13))
        c.addCurve(to: CGPoint(x: 8.4, y: 9.5), control1: CGPoint(x: 5, y: 12.8), control2: CGPoint(x: 5.8, y: 9.5))
        c.addCurve(to: CGPoint(x: 11.9, y: 6.2), control1: CGPoint(x: 10.4, y: 9.5), control2: CGPoint(x: 11.1, y: 8.2)); c.strokePath()
        c.fillEllipse(in: CGRect(x: 10, y: 4.3, width: 3.8, height: 3.8))
    }
}
for (scale, suffix) in [(1, ""), (2, "@2x"), (3, "@3x")] {
    save(glyph(18 * scale), "Xcode/Assets.xcassets/MenuBarGlyph.imageset/glyph18\(suffix).png")
}

// MARK: iPhone. Full square: iOS rounds the corners itself.

let ios = "Companion/iOS/Assets.xcassets/"
func square(_ size: Int, gray: Bool = false, dark: Bool = false) -> CGImage {
    image(size, size, opaque: !dark) { c in
        within(c, CGRect(x: 0, y: 0, width: size, height: size)) {
            if !dark { ground(c, cracks: !gray, gray: gray) }
            Mark().draw(in: c, gray: gray)
        }
    }
}
save(square(1024), ios + "AppIcon.appiconset/Icon.png")
save(square(1024, dark: true), ios + "AppIcon.appiconset/Icon-Dark.png")
save(square(1024, gray: true), ios + "AppIcon.appiconset/Icon-Tinted.png")
for scale in 1...3 { save(tile(96 * scale, inset: 0, shadow: false), ios + "DowseMark.imageset/Mark\(scale == 1 ? "" : "@\(scale)x").png") }

// MARK: Browser add-on

for size in [16, 32, 48, 128] {
    save(tile(size, inset: size == 128 ? 0.125 : 0, shadow: false), "Companion/BrowserExtension/icons/icon\(size).png")
}

// MARK: Store and download pictures

func text(_ c: CGContext, _ string: String, size: CGFloat, weight: NSFont.Weight, color: CGColor, x: CGFloat, baseline: CGFloat, centered: Bool = false, tracking: CGFloat = 0) {
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight), .kern: tracking,
        .init(kCTForegroundColorAttributeName as String): color]))
    let width = CTLineGetTypographicBounds(line, nil, nil, nil)
    c.saveGState()
    c.translateBy(x: centered ? x - width / 2 : x, y: baseline); c.scaleBy(x: 1, y: -1)
    c.textMatrix = .identity; c.textPosition = .zero
    CTLineDraw(line, c)
    c.restoreGState()
}
save(square(512), "Docs/brand/play-store-icon-512.png")
func banner(_ w: Int, _ h: Int) -> CGImage {
    image(w, h, opaque: true) { c in
        let W = CGFloat(w), H = CGFloat(h), u = H / 500
        c.setFillColor(rgb(0x0B0B0D)); c.fill(CGRect(x: 0, y: 0, width: W, height: H))
        // The line runs in from the bottom edge, past the words, to the find.
        c.saveGState()
        c.translateBy(x: W - 640 * u, y: -20 * u); c.scaleBy(x: 6.6 * u, y: 6.6 * u); c.translateBy(x: 0, y: 6)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 2, y: 84))
        p.addCurve(to: CGPoint(x: 48, y: 51), control1: CGPoint(x: 26, y: 76), control2: CGPoint(x: 30, y: 51))
        p.addCurve(to: Mark.end, control1: CGPoint(x: 62, y: 51), control2: CGPoint(x: 68, y: 42))
        c.addPath(p.copy(strokingWithWidth: 5, lineCap: .round, lineJoin: .round, miterLimit: 1)); c.clip()
        c.drawLinearGradient(gradient([(0xE8892A, 0), (0xF5B84A, 0.6), (0xFFD98C, 1)]), start: CGPoint(x: 5, y: 80), end: CGPoint(x: 76, y: 28), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.restoreGState()
        c.setFillColor(rgb(0xFFE9BC))
        c.fillEllipse(in: CGRect(x: W - 640 * u + (Mark.end.x - 5) * 6.6 * u, y: -20 * u + (Mark.end.y + 6 - 5) * 6.6 * u, width: 66 * u, height: 66 * u))
        text(c, "Dowse", size: 104 * u, weight: .bold, color: rgb(0xF2F2F3), x: 72 * u, baseline: 252 * u, tracking: -3 * u)
        text(c, "Finds anything on your Mac.", size: 32 * u, weight: .regular, color: rgb(0xB4B4BC), x: 76 * u, baseline: 312 * u)
    }
}
save(banner(1024, 500), "Docs/brand/play-store-banner-1024x500.png")
save(banner(1280, 640), "Docs/brand/share-picture-1280x640.png")
// Installer window: 600 x 400 pt. App at (150, 190), Applications at (450, 190).
for scale in [1, 2] {
    save(image(600 * scale, 400 * scale, opaque: true) { c in
        c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        // Light, because Finder writes the file names in black in a light window.
        c.setFillColor(rgb(0xF5F5F7)); c.fill(CGRect(x: 0, y: 0, width: 600, height: 400))
        c.setStrokeColor(rgb(0xD98A1F)); c.setLineWidth(5); c.setLineCap(.round); c.setLineJoin(.round)
        c.move(to: CGPoint(x: 262, y: 190)); c.addLine(to: CGPoint(x: 336, y: 190))
        c.move(to: CGPoint(x: 322, y: 176)); c.addLine(to: CGPoint(x: 336, y: 190)); c.addLine(to: CGPoint(x: 322, y: 204)); c.strokePath()
        text(c, "Drag Dowse to Applications", size: 15, weight: .medium, color: rgb(0x3A3A40), x: 300, baseline: 336, centered: true)
    }, "Docs/brand/installer-background\(scale == 2 ? "@2x" : "").png")
}
print("Icons written to \(root.path)")
