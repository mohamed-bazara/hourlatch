#!/usr/bin/env swift
// Renders the brand assets of a BUILT app the way macOS shows them, for visual review:
//   app-icon-as-rendered.png      NSWorkspace icon of the .app at 512 pt (@2x), what Finder/Dock draw
//   app-icon-sizes.png            the same icon at 16/32/64/128 pt on light and dark backgrounds
//   menubar-icons-as-rendered.png MenuBarIcon / MenuBarIconPaused from the compiled Assets.car,
//                                 tinted like the menu bar does (light and dark), at 1× and 2×
//
// Usage: swift scripts/render-brand-previews.swift <path to .app> <output dir>
// Reads only the app bundle; no network access, nothing is written into the app or the repo.

import AppKit

let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: swift scripts/render-brand-previews.swift <App.app> <output dir>")
    exit(2)
}
let appURL = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2], isDirectory: true)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

func render(width: Int, height: Int, scale: CGFloat = 2, _ draw: () -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(CGFloat(width) * scale), pixelsHigh: Int(CGFloat(height) * scale),
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func save(_ rep: NSBitmapImageRep, _ name: String) {
    let url = outDir.appendingPathComponent(name)
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
    print(url.path)
}

// MARK: App icon as the system renders it

let icon = NSWorkspace.shared.icon(forFile: appURL.path)
save(render(width: 512, height: 512) {
    icon.draw(in: NSRect(x: 0, y: 0, width: 512, height: 512))
}, "app-icon-as-rendered.png")

let sizes: [CGFloat] = [16, 32, 64, 128]
let stripWidth = Int(sizes.reduce(0) { $0 + $1 + 24 } + 24)
save(render(width: stripWidth, height: 2 * (128 + 24)) {
    for (row, background) in [NSColor(white: 0.93, alpha: 1), NSColor(white: 0.16, alpha: 1)].enumerated() {
        background.setFill()
        NSRect(x: 0, y: CGFloat(row) * 152, width: CGFloat(stripWidth), height: 152).fill()
        var x: CGFloat = 24
        for size in sizes {
            icon.draw(in: NSRect(x: x, y: CGFloat(row) * 152 + 12 + (128 - size) / 2, width: size, height: size))
            x += size + 24
        }
    }
}, "app-icon-sizes.png")

// MARK: Menu bar template images from the compiled asset catalog

guard let bundle = Bundle(url: appURL) else { fatalError("not a bundle: \(appURL.path)") }
let names = ["MenuBarIcon", "MenuBarIconPaused"]
let images = names.map { name -> NSImage in
    guard let image = bundle.image(forResource: name) else { fatalError("\(name) missing in \(appURL.path)") }
    print("\(name): \(image.size.width)×\(image.size.height) pt, template: \(image.isTemplate)")
    return image
}

/// Draws a template image the way the menu bar tints it.
func drawTinted(_ image: NSImage, in rect: NSRect, color: NSColor) {
    let tinted = NSImage(size: image.size, flipped: false) { bounds in
        image.draw(in: bounds)
        color.set()
        bounds.fill(using: .sourceIn)
        return true
    }
    tinted.draw(in: rect)
}

// Two rows (light / dark menu bar), each: icons at 1× and 2× pixel density, magnified 6× for review.
let barHeight: CGFloat = 24
let magnify: CGFloat = 6
for (label, scale) in [("1x", CGFloat(1)), ("2x", CGFloat(2))] {
    let width = Int((CGFloat(images.count) * 30 + 10))
    let small = render(width: width, height: Int(barHeight) * 2, scale: scale) {
        for (row, (background, ink)) in [
            (NSColor(white: 0.92, alpha: 1), NSColor(white: 0, alpha: 0.85)),
            (NSColor(white: 0.12, alpha: 1), NSColor.white),
        ].enumerated() {
            background.setFill()
            NSRect(x: 0, y: CGFloat(row) * barHeight, width: CGFloat(width), height: barHeight).fill()
            for (i, image) in images.enumerated() {
                let origin = NSPoint(x: 10 + CGFloat(i) * 30, y: CGFloat(row) * barHeight + (barHeight - image.size.height) / 2)
                drawTinted(image, in: NSRect(origin: origin, size: image.size), color: ink)
            }
        }
    }
    // Magnify with nearest-neighbour so the real pixels stay visible.
    let big = render(width: Int(CGFloat(width) * magnify), height: Int(barHeight * 2 * magnify), scale: 1) {
        NSGraphicsContext.current?.imageInterpolation = .none
        let image = NSImage(size: small.size)
        image.addRepresentation(small)
        image.draw(in: NSRect(x: 0, y: 0, width: CGFloat(width) * magnify, height: barHeight * 2 * magnify))
    }
    save(big, "menubar-icons-\(label)-magnified.png")
}
