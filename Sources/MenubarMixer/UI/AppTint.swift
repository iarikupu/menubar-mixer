import AppKit
import SwiftUI

/// An app's own colour, taken from its icon, tuned so it reads as a control colour in both appearances
/// (at least 3:1 against the panel). Icons with no clear colour (Terminal, Finder-grey apps) fall back to
/// the system accent, so a row is never tinted with mud.
struct AppTint {
    typealias RGB = (r: Double, g: Double, b: Double)

    /// Light and dark variants; nil means "use the system accent".
    let light: RGB?
    let dark: RGB?

    init(icon: NSImage) {
        guard let base = Self.dominant(in: icon) else { light = nil; dark = nil; return }
        dark = Self.tune(base, against: (0.14, 0.14, 0.15), brighten: true)
        light = Self.tune(base, against: (0.96, 0.96, 0.97), brighten: false)
    }

    init(light: RGB?, dark: RGB?) { self.light = light; self.dark = dark }

    /// The fill colour for sliders, chips and the mute button.
    var color: Color {
        guard let light, let dark else { return Theme.accent }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        })
    }

    /// Black or white, whichever reads better on top of `color`.
    var ink: Color {
        guard let light, let dark else { return .white }
        return Color(nsColor: NSColor(name: nil) { appearance in
            let c = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return Self.luminance(c) > 0.42 ? NSColor(white: 0.05, alpha: 1) : .white
        })
    }

    // MARK: Extraction

    /// The most common saturated hue in the icon, averaged within that hue band.
    private static func dominant(in icon: NSImage) -> RGB? {
        let side = 32
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: side * 4, bitsPerPixel: 32),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return nil }

        let bins = 24
        var weight = [Double](repeating: 0, count: bins)
        var sum = [RGB](repeating: (0, 0, 0), count: bins)
        var total = 0.0, opaque = 0.0
        for i in 0..<(side * side) {
            let a = Double(data[i * 4 + 3]) / 255
            guard a > 0.5 else { continue }
            opaque += 1
            // Premultiplied → straight colour.
            let r = Double(data[i * 4]) / 255 / a, g = Double(data[i * 4 + 1]) / 255 / a, b = Double(data[i * 4 + 2]) / 255 / a
            let (h, s, v) = hsv((min(r, 1), min(g, 1), min(b, 1)))
            guard s > 0.28, v > 0.25 else { continue }
            let w = s * s * v
            let bin = min(bins - 1, Int(h * Double(bins)))
            weight[bin] += w
            sum[bin].r += r * w; sum[bin].g += g * w; sum[bin].b += b * w
            total += w
        }
        // Too little colour to call it the app's colour.
        guard opaque > 0, total / opaque > 0.06, let best = weight.indices.max(by: { weight[$0] < weight[$1] }) else { return nil }
        // Include the neighbouring bins so a hue on a bin edge isn't split in two.
        var w = 0.0, c: RGB = (0, 0, 0)
        for d in -1...1 {
            let k = (best + d + bins) % bins
            w += weight[k]; c.r += sum[k].r; c.g += sum[k].g; c.b += sum[k].b
        }
        return (c.r / w, c.g / w, c.b / w)
    }

    /// Keeps the hue, pins saturation to a lively range and moves brightness until the colour has 3:1
    /// contrast against the panel behind it.
    private static func tune(_ c: RGB, against bg: RGB, brighten: Bool) -> RGB {
        let h = hsv(c).0
        var (_, s, v) = hsv(c)
        s = min(max(s, 0.55), 0.92)
        v = brighten ? max(v, 0.82) : min(v, 0.86)
        var out = rgb(h, s, v)
        for _ in 0..<40 where contrast(out, bg) < 3 {
            if brighten { v = min(1, v + 0.03); s = max(0.35, s - 0.02) } else { v = max(0.2, v - 0.03) }
            out = rgb(h, s, v)
            if brighten && v >= 1 && s <= 0.35 { break }
        }
        return out
    }

    // MARK: Colour maths

    static func luminance(_ c: RGB) -> Double {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let la = luminance(a), lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func hsv(_ c: RGB) -> (Double, Double, Double) {
        let mx = max(c.r, c.g, c.b), mn = min(c.r, c.g, c.b), d = mx - mn
        var h = 0.0
        if d > 0 {
            if mx == c.r { h = ((c.g - c.b) / d).truncatingRemainder(dividingBy: 6) }
            else if mx == c.g { h = (c.b - c.r) / d + 2 }
            else { h = (c.r - c.g) / d + 4 }
            h /= 6
            if h < 0 { h += 1 }
        }
        return (h, mx == 0 ? 0 : d / mx, mx)
    }

    private static func rgb(_ h: Double, _ s: Double, _ v: Double) -> RGB {
        let i = Int(h * 6) % 6, f = h * 6 - Double(Int(h * 6))
        let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
        switch i {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}
