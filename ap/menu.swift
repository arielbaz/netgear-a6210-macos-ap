// SPDX-License-Identifier: GPL-3.0-or-later
// Menu bar entry point. The window itself is the Dashboard (dashboard.swift),
// presented as a MenuBarExtra window, the same proven pattern as the old app.
import Cocoa
import SwiftUI

let root = Bundle.main.object(forInfoDictionaryKey: "APRoot") as? String ?? ""

// Original artwork: a USB stick sending Wi-Fi waves, drawn on a 100 x 100 grid.
func stick(_ size: CGFloat, _ color: NSColor, tile: Bool = false) -> NSImage {
    NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
        let t = NSAffineTransform()
        t.scale(by: size / 100)
        t.concat()
        if tile {
            let back = NSBezierPath(roundedRect: NSRect(x: 8, y: 8, width: 84, height: 84), xRadius: 19, yRadius: 19)
            NSGradient(starting: NSColor(red: 0.05, green: 0.22, blue: 0.55, alpha: 1),
                       ending: NSColor(red: 0.10, green: 0.55, blue: 0.90, alpha: 1))?.draw(in: back, angle: 90)
            let inner = NSAffineTransform()
            inner.translateX(by: 17, yBy: 16)
            inner.scale(by: 0.66)
            inner.concat()
        }
        color.set()
        NSBezierPath(roundedRect: NSRect(x: 30, y: 18, width: 40, height: 38), xRadius: 8, yRadius: 8).fill()
        NSBezierPath(rect: NSRect(x: 39, y: 3, width: 22, height: 13)).fill()
        NSBezierPath(ovalIn: NSRect(x: 44, y: 60, width: 12, height: 12)).fill()
        for r in [20.0, 33.0] {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: NSPoint(x: 50, y: 62), radius: r, startAngle: 40, endAngle: 140)
            arc.lineWidth = 8
            arc.lineCapStyle = .round
            arc.stroke()
        }
        return true
    }
}

/// The card's menu bar icon: the usual Wi-Fi fan with five levels (the dot and
/// four arcs) instead of three.
func signalIcon(_ bars: Int) -> NSImage {
    let image = NSImage(size: NSSize(width: 22, height: 16), flipped: false) { _ in
        /* Filled bands, like the system's fan, rather than thin strokes. */
        let center = NSPoint(x: 11, y: 1)
        for level in 0..<5 {
            let inner = level == 0 ? 0 : 3.6 + CGFloat(level - 1) * 2.8 + 0.9
            let outer = 3.6 + CGFloat(level) * 2.8
            let band = NSBezierPath()
            band.appendArc(withCenter: center, radius: outer, startAngle: 45, endAngle: 135)
            if level == 0 {
                band.line(to: center)
            } else {
                band.appendArc(withCenter: center, radius: inner, startAngle: 135, endAngle: 45, clockwise: true)
            }
            band.close()
            NSColor.black.withAlphaComponent(level < bars ? 1 : 0.28).setFill()
            band.fill()
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Signal \(bars) sur 5"
    return image
}

/// Five bars, small to tall.
func barsIcon(_ bars: Int) -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 15), flipped: false) { _ in
        for i in 0..<5 {
            NSColor.black.withAlphaComponent(i < bars ? 1 : 0.28).setFill()
            NSBezierPath(roundedRect: NSRect(x: 1 + CGFloat(i) * 3.4, y: 1, width: 2.4, height: 4 + CGFloat(i) * 2.4),
                         xRadius: 1, yRadius: 1).fill()
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Signal \(bars) sur 5"
    return image
}

/// Two keys plugged in: the fan cut in two with a line between. The left half is
/// the one in use, the right half (dimmed) the one that is only plugged in.
func splitIcon(_ bars: Int) -> NSImage {
    let used = signalIcon(bars), other = signalIcon(5)
    let image = NSImage(size: NSSize(width: 26, height: 16), flipped: false) { _ in
        used.draw(in: NSRect(x: 0, y: 0, width: 11, height: 16), from: NSRect(x: 0, y: 0, width: 11, height: 16),
                  operation: .sourceOver, fraction: 1)
        other.draw(in: NSRect(x: 15, y: 0, width: 11, height: 16), from: NSRect(x: 11, y: 0, width: 11, height: 16),
                   operation: .sourceOver, fraction: 0.5)
        NSColor.black.setFill()
        NSBezierPath(roundedRect: NSRect(x: 12.4, y: 0, width: 1.2, height: 15), xRadius: 0.6, yRadius: 0.6).fill()
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Deux clés Wi-Fi branchées"
    return image
}

/// Three levels like the system's fan, but ending in a round dot, so that the
/// two are not mistaken for each other in the menu bar.
func dotIcon() -> NSImage {
    let image = NSImage(size: NSSize(width: 20, height: 16), flipped: false) { _ in
        let center = NSPoint(x: 10, y: 3)
        NSColor.black.set()
        NSBezierPath(ovalIn: NSRect(x: center.x - 2.4, y: center.y - 2.4, width: 4.8, height: 4.8)).fill()
        for radius in [6.2, 10.6] {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: 44, endAngle: 136)
            arc.lineWidth = 2.6
            arc.lineCapStyle = .round
            arc.stroke()
        }
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Wi-Fi"
    return image
}

// "--icon DIR" renders the application icon set, used by menu.sh.
func writeIcons(_ dir: String) throws {
    for base in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = base * scale
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            stick(CGFloat(px), .white, tile: true).draw(in: NSRect(x: 0, y: 0, width: px, height: px))
            NSGraphicsContext.restoreGraphicsState()
            let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
            try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name))
        }
    }
}

@main
struct RepeaterApp: App {
    @StateObject private var model: DashboardModel
    @AppStorage("iconStyle") private var iconStyle = "auto"

    init() {
        let args = CommandLine.arguments
        if args.count == 3 && args[1] == "--icon" {
            try? writeIcons(args[2])
            exit(0)
        }
        _model = StateObject(wrappedValue: DashboardModel(root: root))
    }

    var body: some Scene {
        MenuBarExtra {
            Dashboard(model: model)
        } label: {
            /* The Wi-Fi fan for the card, the router for the access point. */
            if iconStyle == "auto" && model.mode == 1 && (model.plugged || model.clientRunning) {
                Image(nsImage: dotIcon())
            } else if iconStyle == "auto" && model.keys >= 2 {
                Image(nsImage: splitIcon(model.bars))
            } else if iconStyle == "auto" && model.keys == 0 && !model.running && !model.clientRunning && model.wired {
                Image(systemName: "cable.connector")
            } else if !model.plugged && !model.running && !model.clientRunning {
                Image(systemName: "wifi.slash")
            } else if iconStyle == "cable" {
                Image(systemName: "cable.connector")
            } else if model.mode == 1 && iconStyle == "circle" {
                Image(systemName: model.clientRunning ? "wifi.circle.fill" : "wifi.circle")
            } else if model.mode == 1 && iconStyle == "bars" {
                Image(nsImage: barsIcon(model.bars))
            } else if model.mode == 1 {
                Image(nsImage: signalIcon(model.bars))
            } else {
                Image(systemName: model.running ? "wifi.router.fill" : "wifi.router")
            }
        }
        .menuBarExtraStyle(.window)
        Window("USB Wi-Fi Network Manager", id: "main") {
            MainWindow(model: model)
        }
        .defaultLaunchBehavior(.suppressed)
    }
}
