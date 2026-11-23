// Draws the Arbor app icon with Core Graphics and writes a macOS .iconset.
// Usage: swift Scripts/make-icon.swift <out.iconset> [night|daylight]
// Then:  iconutil -c icns <out.iconset> -o Resources/AppIcon.icns
// (Scripts/make-icon.sh does both.)
//
// Geometry is on Apple's 1024 px icon grid (824 px body), y pointing down,
// and matches the brand kit drawing exactly.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct RGB { let r, g, b: CGFloat; var a: CGFloat = 1
    init(_ hex: UInt32, alpha: CGFloat = 1) {
        r = CGFloat((hex >> 16) & 0xFF) / 255; g = CGFloat((hex >> 8) & 0xFF) / 255
        b = CGFloat(hex & 0xFF) / 255; a = alpha
    }
    var cg: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

struct Appearance {
    let top: RGB, bottom: RGB, rim: RGB
    static let night = Appearance(top: RGB(0x252830), bottom: RGB(0x16181C), rim: RGB(0xFFFFFF, alpha: 0.07))
    static let daylight = Appearance(top: RGB(0xFBFCFD), bottom: RGB(0xE6E9EE), rim: RGB(0x000000, alpha: 0.08))
}

let root = RGB(0x4085F5)     // BranchPalette 0
let magenta = RGB(0xC74DDB)  // BranchPalette 1
let teal = RGB(0x33B38C)     // BranchPalette 2

func draw(_ ctx: CGContext, size: Int, look: Appearance) {
    let s = CGFloat(size) / 1024
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: s, y: -s)  // work in 1024 grid, y down

    // Background squircle with vertical gradient.
    let body = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824),
                      cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.addPath(body); ctx.clip()
    let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                          colors: [look.top.cg, look.bottom.cg] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: 100), end: CGPoint(x: 0, y: 924), options: [])
    ctx.restoreGState()

    // Hairline rim.
    ctx.addPath(CGPath(roundedRect: CGRect(x: 100.5, y: 100.5, width: 823, height: 823),
                       cornerWidth: 184.5, cornerHeight: 184.5, transform: nil))
    ctx.setStrokeColor(look.rim.cg); ctx.setLineWidth(1); ctx.strokePath()

    // Branches (drawn under the panes).
    ctx.setLineWidth(48); ctx.setLineCap(.round)
    func branch(_ y0: CGFloat, _ y1: CGFloat, _ c: RGB) {
        ctx.move(to: CGPoint(x: 440, y: y0))
        ctx.addCurve(to: CGPoint(x: 612, y: y1), control1: CGPoint(x: 540, y: y0), control2: CGPoint(x: 520, y: y1))
        ctx.setStrokeColor(c.cg); ctx.strokePath()
    }
    branch(450, 300, magenta)
    branch(574, 724, teal)

    // Panes.
    func pane(_ r: CGRect, _ c: RGB) {
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: 48, cornerHeight: 48, transform: nil))
        ctx.setFillColor(c.cg); ctx.fillPath()
    }
    pane(CGRect(x: 196, y: 300, width: 270, height: 424), root)
    pane(CGRect(x: 596, y: 180, width: 240, height: 240), magenta)
    pane(CGRect(x: 596, y: 604, width: 240, height: 240), teal)
}

func writePNG(size: Int, look: Appearance, to url: URL) throws {
    guard let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw NSError(domain: "make-icon", code: 1)
    }
    ctx.setShouldAntialias(true); ctx.interpolationQuality = .high
    draw(ctx, size: size, look: look)
    guard let img = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw NSError(domain: "make-icon", code: 2)
    }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { throw NSError(domain: "make-icon", code: 3) }
}

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: make-icon.swift <out.iconset> [night|daylight]\n".data(using: .utf8)!)
    exit(64)
}
let out = URL(fileURLWithPath: args[1])
let look = (args.count > 2 && args[2] == "daylight") ? Appearance.daylight : .night
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

// Standard macOS iconset members: 16…512 at 1x and 2x.
for base in [16, 32, 128, 256, 512] {
    try writePNG(size: base, look: look, to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try writePNG(size: base * 2, look: look, to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
print("Wrote \(out.path)")
