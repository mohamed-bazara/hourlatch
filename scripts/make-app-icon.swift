#!/usr/bin/env swift
// Generates the brand assets of Hourlatch (docs/10-design.md §2–3) from code, so they are
// reproducible and can be tweaked by changing a constant:
//
//   Assets.xcassets/AppIcon.appiconset        1024 px master + all macOS sizes (16 … 512 @1x/@2x)
//   Assets.xcassets/MenuBarIcon.imageset       18 pt template PDF: clock ring + hands
//   Assets.xcassets/MenuBarIconPaused.imageset 18 pt template PDF: clock ring + pause bars
//
// Usage (from the repo root):
//   swift scripts/make-app-icon.swift                      # writes into the asset catalog
//   swift scripts/make-app-icon.swift --preview <dir>      # additionally writes preview PNGs to <dir>
//   swift scripts/make-app-icon.swift --style shaped       # experiment: pre-shaped 824/1024 body (see below)
//
// Icon shape: since macOS 26 the system draws every app icon in its own squircle; icons whose shape it
// does not recognise are shrunk onto a gray plate ("icon jail"). Checked on macOS 27.0.1 with
// scripts/render-brand-previews.swift (NSWorkspace icon of the built app): both a full-bleed square and
// the classic pre-shaped 824/1024 body escape the plate, but the pre-shaped one gets extra system shading
// on the glyph. So the artwork is drawn FULL-BLEED: an opaque 1024×1024 square without margin, corner
// rounding or shadow. The system scales it into its icon body and masks it with its current squircle,
// flat and future-proof. The glyph stays well inside the mask (ring ≈ 66% of the width).
//
// Pure drawing code: no network access, no dependencies.

import AppKit
import CoreGraphics
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Configuration

/// sRGB colour from 0xRRGGBB.
func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

enum Brand {
    /// Icon background: night blue, lighter at the top (docs/10 §3).
    static let gradientTop = srgb(0x3D5BD9)
    static let gradientBottom = srgb(0x17205E)
    /// Warm paper white for ring, hour marks and hands.
    static let glyph = srgb(0xFFF9EE)
    /// The measured time: the arc from twelve o'clock to the minute hand.
    static let highlight = srgb(0xFFB84D)
}

/// The motif in unit coordinates (0…1, origin bottom left, y up, dial centre at 0.5/0.5): a clock at 10:10.
/// In the app icon the ring from twelve o'clock to the minute hand is a separate amber arc - the time being
/// measured - and the dial has hour marks; the menu bar template has one closed ring and only the hands.
struct ClockGlyph {
    var ringRadius: CGFloat     // centre line of the ring
    var ringWidth: CGFloat
    var handWidth: CGFloat
    var hourAngle: CGFloat      // degrees, 0 = 3 o'clock, counter-clockwise
    var hourLength: CGFloat     // pivot to the centre of the round cap
    var minuteAngle: CGFloat
    var minuteLength: CGFloat
    var markLength: CGFloat     // hour marks at 12, 3, 6 and 9 o'clock, 0 = none
    var gapDegrees: CGFloat     // visible gap at both ends of the amber arc
    var barWidth: CGFloat       // pause bars

    /// App icon proportions (relative to the full-bleed square, which the system scales into its icon body).
    static let appIcon = ClockGlyph(
        ringRadius: 0.310, ringWidth: 0.054, handWidth: 0.050,
        hourAngle: 145, hourLength: 0.118, minuteAngle: 30, minuteLength: 0.186,
        markLength: 0.030, gapDegrees: 6, barWidth: 0.062
    )

    /// Menu bar proportions (relative to the 18 pt canvas): heavier strokes.
    static let menuBar = ClockGlyph(
        ringRadius: 0.405, ringWidth: 0.092, handWidth: 0.092,
        hourAngle: 90, hourLength: 0.225, minuteAngle: 330, minuteLength: 0.175,
        markLength: 0, gapDegrees: 0, barWidth: 0.100
    )

    /// Small renditions get heavier strokes and lose the hour marks so the motif survives at 16/32 px.
    func weighted(_ factor: CGFloat) -> ClockGlyph {
        guard factor != 1 else { return self }
        var g = self
        g.ringWidth *= factor
        g.handWidth *= factor
        g.gapDegrees *= factor
        g.markLength = 0
        return g
    }
}

enum IconStyle: String {
    /// Opaque square, the system applies its squircle mask (default, see header).
    case fullBleed = "fullbleed"
    /// Classic pre-shaped body (824/1024 continuous rounded rect with transparent margin), kept to compare.
    case shaped
}

// MARK: - Drawing

func point(_ unit: CGPoint, in rect: CGRect) -> CGPoint {
    CGPoint(x: rect.minX + unit.x * rect.width, y: rect.minY + unit.y * rect.height)
}

/// Draws the ring. With `highlight` the part from twelve o'clock to the minute hand is a separate arc in that colour.
func drawRing(_ g: ClockGlyph, in ctx: CGContext, rect: CGRect, color: CGColor, highlight: CGColor? = nil) {
    let s = rect.width
    let centre = point(CGPoint(x: 0.5, y: 0.5), in: rect)
    ctx.setLineWidth(g.ringWidth * s)
    guard let highlight else {
        ctx.setStrokeColor(color)
        ctx.strokeEllipse(in: CGRect(
            x: centre.x - g.ringRadius * s, y: centre.y - g.ringRadius * s,
            width: 2 * g.ringRadius * s, height: 2 * g.ringRadius * s
        ))
        return
    }
    // Round caps reach half a stroke beyond the arc ends, so they are added to the visible gap.
    let cap = g.ringWidth / 2 / g.ringRadius * 180 / .pi
    let inset = cap + g.gapDegrees / 2
    func arc(from start: CGFloat, to end: CGFloat, _ stroke: CGColor) {
        ctx.setStrokeColor(stroke)
        ctx.setLineCap(.round)
        ctx.beginPath()
        ctx.addArc(center: centre, radius: g.ringRadius * s, startAngle: (start + inset) * .pi / 180,
                   endAngle: (end - inset) * .pi / 180, clockwise: false)
        ctx.strokePath()
    }
    arc(from: 90, to: 360 + g.minuteAngle, color)
    arc(from: g.minuteAngle, to: 90, highlight)
}

/// Draws the hour marks and both hands; the hands are one stroke with a rounded joint in the centre.
func drawHands(_ g: ClockGlyph, in ctx: CGContext, rect: CGRect, color: CGColor) {
    func polar(_ degrees: CGFloat, _ length: CGFloat) -> CGPoint {
        let radians = degrees * .pi / 180
        return point(CGPoint(x: 0.5 + cos(radians) * length, y: 0.5 + sin(radians) * length), in: rect)
    }
    ctx.setStrokeColor(color)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    if g.markLength > 0 {
        let width = g.handWidth * 0.5
        let outer = g.ringRadius - g.ringWidth / 2 - 0.022 - width / 2
        ctx.setLineWidth(width * rect.width)
        for degrees: CGFloat in [0, 90, 180, 270] {
            ctx.beginPath()
            ctx.move(to: polar(degrees, outer))
            ctx.addLine(to: polar(degrees, outer - g.markLength))
            ctx.strokePath()
        }
    }
    ctx.setLineWidth(g.handWidth * rect.width)
    ctx.beginPath()
    ctx.move(to: polar(g.hourAngle, g.hourLength))
    ctx.addLine(to: polar(0, 0))
    ctx.addLine(to: polar(g.minuteAngle, g.minuteLength))
    ctx.strokePath()
}

func drawPauseBars(_ g: ClockGlyph, in ctx: CGContext, rect: CGRect, color: CGColor) {
    let s = rect.width
    ctx.setStrokeColor(color)
    ctx.setLineWidth(g.barWidth * s)
    ctx.setLineCap(.round)
    let gap: CGFloat = 0.105      // half distance between the bars
    let half: CGFloat = 0.150     // half bar length (to the cap centres)
    for dx in [-gap, gap] {
        ctx.beginPath()
        ctx.move(to: point(CGPoint(x: 0.5 + dx, y: 0.5 - half), in: rect))
        ctx.addLine(to: point(CGPoint(x: 0.5 + dx, y: 0.5 + half), in: rect))
        ctx.strokePath()
    }
}

func drawAppIcon(in ctx: CGContext, side: CGFloat, style: IconStyle, glyph: ClockGlyph) {
    let body: CGRect
    switch style {
    case .fullBleed:
        body = CGRect(x: 0, y: 0, width: side, height: side)
    case .shaped:
        // Apple's classic macOS grid: 824×824 body centred in 1024, continuous corners (radius ≈ 185.4).
        let inset = side * 100 / 1024
        body = CGRect(x: 0, y: 0, width: side, height: side).insetBy(dx: inset, dy: inset)
        let radius = body.width * 185.4 / 824
        ctx.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: body).cgPath)
        ctx.clip()
    }
    drawBackground(in: ctx, body: body)
    // In the shaped style the glyph is laid out on the body, in full-bleed on the whole square
    // (the system scales the square into the same body).
    drawRing(glyph, in: ctx, rect: body, color: Brand.glyph, highlight: Brand.highlight)
    drawHands(glyph, in: ctx, rect: body, color: Brand.glyph)
}

func drawBackground(in ctx: CGContext, body: CGRect) {
    let gradient = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
        colors: [Brand.gradientTop, Brand.gradientBottom] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: body.midX, y: body.maxY),
        end: CGPoint(x: body.midX, y: body.minY),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

// MARK: - Output helpers

func bitmap(pixels: Int, draw: (CGContext) -> Void) -> CGImage {
    let ctx = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    draw(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("cannot create \(url.path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("cannot write \(url.path)") }
}

func writePDF(points: CGFloat, to url: URL, draw: (CGContext, CGRect) -> Void) {
    var box = CGRect(x: 0, y: 0, width: points, height: points)
    guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { fatalError("cannot create \(url.path)") }
    ctx.beginPDFPage(nil)
    draw(ctx, box)
    ctx.endPDFPage()
    ctx.closePDF()
}

func writeJSON(_ text: String, to url: URL) {
    do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { fatalError("cannot write \(url.path): \(error)") }
}

func freshDirectory(_ url: URL) {
    let fm = FileManager.default
    if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) }
    do { try fm.createDirectory(at: url, withIntermediateDirectories: true) } catch { fatalError("\(error)") }
}

// MARK: - Main

var previewDir: URL?
var style = IconStyle.fullBleed
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let arg = args.removeFirst()
    switch arg {
    case "--preview" where !args.isEmpty:
        previewDir = URL(fileURLWithPath: args.removeFirst(), isDirectory: true)
    case "--style" where !args.isEmpty:
        guard let s = IconStyle(rawValue: args.removeFirst()) else { fatalError("--style fullbleed|shaped") }
        style = s
    default:
        fatalError("usage: swift scripts/make-app-icon.swift [--preview <dir>] [--style fullbleed|shaped]")
    }
}

let repoRoot = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent()
let catalog = repoRoot.appendingPathComponent("Hourlatch/Assets.xcassets", isDirectory: true)
guard FileManager.default.fileExists(atPath: catalog.path) else { fatalError("asset catalog not found at \(catalog.path)") }

// App icon: every size is drawn from vectors (not downsampled); small sizes get heavier strokes.
let appIconDir = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
freshDirectory(appIconDir)
var entries: [String] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = points * scale
        let weight: CGFloat = pixels <= 16 ? 1.45 : pixels <= 32 ? 1.25 : pixels <= 64 ? 1.1 : 1
        let image = bitmap(pixels: pixels) { ctx in
            drawAppIcon(in: ctx, side: CGFloat(pixels), style: style, glyph: ClockGlyph.appIcon.weighted(weight))
        }
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        writePNG(image, to: appIconDir.appendingPathComponent(name))
        entries.append("""
            {
              "filename" : "\(name)",
              "idiom" : "mac",
              "scale" : "\(scale)x",
              "size" : "\(points)x\(points)"
            }
        """)
    }
}
writeJSON("""
{
  "images" : [
\(entries.joined(separator: ",\n"))
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  }
}

""", to: appIconDir.appendingPathComponent("Contents.json"))

// Menu bar: single-colour template PDFs (vector, rasterised by the asset compiler for each scale).
let menuBarPoints: CGFloat = 18
let templateJSON = { (file: String) in """
{
  "images" : [
    {
      "filename" : "\(file)",
      "idiom" : "universal"
    }
  ],
  "info" : {
    "author" : "xcode",
    "version" : 1
  },
  "properties" : {
    "preserves-vector-representation" : true,
    "template-rendering-intent" : "template"
  }
}

""" }
let black = srgb(0x000000)
let menuBarVariants: [(name: String, draw: (CGContext, CGRect, CGColor) -> Void)] = [
    ("MenuBarIcon", { ctx, rect, color in
        drawRing(.menuBar, in: ctx, rect: rect, color: color)
        drawHands(.menuBar, in: ctx, rect: rect, color: color)
    }),
    ("MenuBarIconPaused", { ctx, rect, color in
        drawRing(.menuBar, in: ctx, rect: rect, color: color)
        drawPauseBars(.menuBar, in: ctx, rect: rect, color: color)
    }),
]
for variant in menuBarVariants {
    let dir = catalog.appendingPathComponent("\(variant.name).imageset", isDirectory: true)
    freshDirectory(dir)
    writePDF(points: menuBarPoints, to: dir.appendingPathComponent("\(variant.name).pdf")) { ctx, rect in
        variant.draw(ctx, rect, black)
    }
    writeJSON(templateJSON("\(variant.name).pdf"), to: dir.appendingPathComponent("Contents.json"))
}

// Optional previews for review (never part of the app).
if let previewDir {
    try? FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
    writePNG(bitmap(pixels: 1024) { ctx in
        drawAppIcon(in: ctx, side: 1024, style: style, glyph: .appIcon)
    }, to: previewDir.appendingPathComponent("app-icon-master.png"))
    // Menu bar glyphs at 8× on light and dark strips, as they would appear (black / white template).
    for variant in menuBarVariants {
        for (suffix, background, ink) in [("light", srgb(0xECECEC), srgb(0x000000, alpha: 0.85)),
                                          ("dark", srgb(0x2B2B2B), srgb(0xFFFFFF))] {
            let px = Int(menuBarPoints) * 8
            let image = bitmap(pixels: px) { ctx in
                ctx.setFillColor(background)
                ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
                variant.draw(ctx, CGRect(x: 0, y: 0, width: px, height: px), ink)
            }
            writePNG(image, to: previewDir.appendingPathComponent("\(variant.name)-\(suffix)-8x.png"))
        }
    }
}

print("Wrote AppIcon (\(style.rawValue)), MenuBarIcon, MenuBarIconPaused to \(catalog.path)")
