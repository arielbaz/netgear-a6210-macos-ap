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
            /* Wi-Fi in a circle for the card, the router for the access point. */
            Label("A6210", systemImage: !model.plugged && !model.running && !model.clientRunning ? "wifi.slash"
                : model.mode == 1 ? (model.clientRunning ? "wifi.circle.fill" : "wifi.circle")
                : (model.running ? "wifi.router.fill" : "wifi.router"))
        }
        .menuBarExtraStyle(.window)
        Window("Wi-Fi USB", id: "main") {
            MainWindow(model: model)
        }
        .defaultLaunchBehavior(.suppressed)
    }
}
