// Draws the Hark app icon and writes Support/Hark.icns.
// Run from the repo: swift Support/make-icon.swift
// Design: A slanted H with a wave crossbar and two short echoes.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Support/Hark.icns")

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let cg = NSGraphicsContext.current!.cgContext
    cg.scaleBy(x: s / 1024, y: s / 1024)   // draw on a 1024 grid

    // macOS icon grid: an 824 pt tile centred in 1024, corner radius about 185.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Soft drop shadow under the tile.
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    cg.addPath(tilePath); cg.setFillColor(NSColor.black.cgColor); cg.fillPath()
    cg.restoreGState()

    cg.addPath(tilePath)
    cg.clip()
    func gradient(_ colors: [NSColor]) -> CGGradient {
        CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors.map(\.cgColor) as CFArray, locations: nil)!
    }
    let ink = gradient([NSColor(srgbRed: 0.20, green: 0.22, blue: 0.36, alpha: 1),
                        NSColor(srgbRed: 0.07, green: 0.08, blue: 0.16, alpha: 1),
                        NSColor(srgbRed: 0.03, green: 0.035, blue: 0.08, alpha: 1)])
    cg.drawLinearGradient(ink, start: CGPoint(x: 300, y: 924), end: CGPoint(x: 660, y: 100), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    cg.addPath(tilePath)
    cg.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
    cg.setLineWidth(8)
    cg.strokePath()

    cg.saveGState()
    cg.translateBy(x: 512, y: 512)
    cg.concatenate(CGAffineTransform(a: 1, b: 0, c: 0.20, d: 1, tx: 0, ty: 0))
    for x: CGFloat in [-250, -119, 119, 250] {
        let h: CGFloat = abs(x) > 200 ? 55 : 210
        cg.move(to: CGPoint(x: x, y: -h))
        cg.addLine(to: CGPoint(x: x, y: h))
    }
    cg.move(to: CGPoint(x: -119, y: -90))
    cg.addCurve(to: CGPoint(x: 119, y: 90), control1: CGPoint(x: -60, y: 110), control2: CGPoint(x: 60, y: -110))
    cg.restoreGState()
    cg.setLineCap(.round)
    cg.setLineWidth(92)
    cg.replacePathWithStrokedPath()
    cg.clip()
    let glow = gradient([NSColor(srgbRed: 0.38, green: 1, blue: 0.84, alpha: 1),
                         NSColor(srgbRed: 0.82, green: 0.94, blue: 1, alpha: 1),
                         NSColor(srgbRed: 0.61, green: 0.53, blue: 1, alpha: 1)])
    cg.drawLinearGradient(glow, start: CGPoint(x: 285, y: 640), end: CGPoint(x: 745, y: 360), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// Each modern ICNS element contains a PNG and an eight-byte big-endian header.
func chunk(_ type: String, _ payload: Data) -> Data {
    let length = withUnsafeBytes(of: UInt32(payload.count + 8).bigEndian) { Data($0) }
    return Data(type.utf8) + length + payload
}

var icons = Data()
for (type, size) in [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256),
                     ("ic09", 512), ("ic10", 1024), ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)] {
    icons.append(chunk(type, draw(size)))
}
try chunk("icns", icons).write(to: out, options: .atomic)
if CommandLine.arguments.count > 2 { try draw(1024).write(to: URL(fileURLWithPath: CommandLine.arguments[2])) }
