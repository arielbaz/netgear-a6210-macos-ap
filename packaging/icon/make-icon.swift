// SPDX-License-Identifier: GPL-3.0-or-later
// Draws the MT76 icon: the system Wi-Fi symbol on a blue rounded tile.
//   swift packaging/icon/make-icon.swift OUT.png [SIZE]
import AppKit

let args = CommandLine.arguments
let out = args[1]
let size = CGFloat(Double(args.count > 2 ? args[2] : "1024") ?? 1024)

let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Apple's icon grid: an 824/1024 tile with a 185/1024 corner radius.
let inset = size * 100 / 1024
let tile = NSRect(x: inset, y: inset, width: size - 2 * inset, height: size - 2 * inset)
let path = NSBezierPath(roundedRect: tile, xRadius: size * 185 / 1024, yRadius: size * 185 / 1024)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
shadow.shadowOffset = NSSize(width: 0, height: -size * 10 / 1024)
shadow.shadowBlurRadius = size * 20 / 1024
shadow.set()
NSColor(srgbRed: 0.15, green: 0.39, blue: 0.92, alpha: 1).setFill()
path.fill()
NSGraphicsContext.restoreGraphicsState()
NSGradient(starting: NSColor(srgbRed: 0.29, green: 0.56, blue: 1.0, alpha: 1),
           ending: NSColor(srgbRed: 0.11, green: 0.31, blue: 0.85, alpha: 1))!
    .draw(in: path, angle: -90)

let config = NSImage.SymbolConfiguration(pointSize: size * 0.42, weight: .semibold)
    .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
let symbol = NSImage(systemSymbolName: "wifi", accessibilityDescription: nil)!
    .withSymbolConfiguration(config)!
let s = symbol.size
symbol.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2 + size * 0.01,
                       width: s.width, height: s.height))
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
