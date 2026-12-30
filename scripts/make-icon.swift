// Draws the logo: a C made from a ring of used storage, with one slice taken out.
// Usage: swift scripts/make-icon.swift <output.iconset> [logo.png]
import AppKit
import SwiftUI

let folder = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

let space = CGColorSpace(name: CGColorSpace.sRGB)!
func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func gradient(_ top: Int, _ bottom: Int) -> CGGradient {
    CGGradient(colorsSpace: space, colors: [color(top), color(bottom)] as CFArray, locations: [0, 1])!
}

let center = CGPoint(x: 484, y: 512)
let outer: CGFloat = 286, inner: CGFloat = 142

/// A piece of the ring between two angles, in degrees from the right, with soft corners. The
/// ends are cut parallel to the gap, so every gap is the same width all the way through.
func slice(from start: CGFloat, to end: CGFloat, gap: CGFloat, corner: CGFloat) -> CGPath {
    func point(_ radius: CGFloat, _ degrees: CGFloat, _ side: CGFloat) -> CGPoint {
        let angle = degrees * .pi / 180 + side * asin((gap / 2 + corner) / radius)
        return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
    }
    func angle(_ p: CGPoint) -> CGFloat { atan2(p.y - center.y, p.x - center.x) }
    // Draw the shape smaller, then grow it by the corner radius to round it.
    let far = outer - corner, near = inner + corner
    let a = point(far, start, 1), b = point(far, end, -1), c = point(near, end, -1), d = point(near, start, 1)
    let core = CGMutablePath()
    core.move(to: a)
    core.addArc(center: center, radius: far, startAngle: angle(a), endAngle: angle(b), clockwise: false)
    core.addLine(to: c)
    core.addArc(center: center, radius: near, startAngle: angle(c), endAngle: angle(d), clockwise: true)
    core.closeSubpath()
    return core.union(core.copy(strokingWithWidth: corner * 2, lineCap: .round, lineJoin: .round, miterLimit: 1))
}

func draw(_ pixels: Int) -> Data {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let unit = CGFloat(pixels) / 1024
    context.scaleBy(x: unit, y: unit)

    func fill(_ path: CGPath, _ colors: CGGradient, shadow: CGFloat) {
        let box = path.boundingBox
        if shadow > 0 {
            context.saveGState()
            // Shadows are measured in pixels, whatever the scale.
            context.setShadow(offset: CGSize(width: 0, height: -shadow * unit), blur: shadow * 2.2 * unit, color: color(0x01251F, 0.45))
            context.addPath(path)
            context.setFillColor(color(0x0A5A4C))
            context.fillPath()
            context.restoreGState()
        }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(colors, start: CGPoint(x: box.midX, y: box.maxY), end: CGPoint(x: box.midX, y: box.minY), options: [])
        context.restoreGState()
    }

    let tile = RoundedRectangle(cornerRadius: 186, style: .continuous).path(in: CGRect(x: 100, y: 100, width: 824, height: 824)).cgPath
    fill(tile, gradient(0x17A08A, 0x06473C), shadow: pixels >= 64 ? 10 : 0)

    let opening: CGFloat = 37
    if pixels < 64 {
        fill(slice(from: opening, to: 360 - opening, gap: 0, corner: 26), gradient(0xFFFFFF, 0xE3F4F0), shadow: 0)
    } else {
        // Largest first, like the lists in the app.
        let gap: CGFloat = 20, corner: CGFloat = 22
        fill(slice(from: opening, to: 190, gap: gap, corner: corner), gradient(0xFFFFFF, 0xEAF7F4), shadow: 12)
        fill(slice(from: 190, to: 275, gap: gap, corner: corner), gradient(0xCDEBE4, 0xB4DFD5), shadow: 12)
        fill(slice(from: 275, to: 360 - opening, gap: gap, corner: corner), gradient(0x93D0C3, 0x7CC2B4), shadow: 12)
    }
    var away = CGAffineTransform(translationX: pixels < 64 ? 74 : 62, y: 0)
    let taken = slice(from: -opening, to: opening, gap: 16, corner: pixels < 64 ? 24 : 22).copy(using: &away)!
    fill(taken, gradient(0xFFCB6B, 0xF2A22E), shadow: pixels < 64 ? 0 : 16)
    return NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!
}

for size in [16, 32, 128, 256, 512] {
    try draw(size).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size).png"))
    try draw(size * 2).write(to: URL(fileURLWithPath: "\(folder)/icon_\(size)x\(size)@2x.png"))
}
if CommandLine.arguments.count > 2 { try draw(512).write(to: URL(fileURLWithPath: CommandLine.arguments[2])) }
