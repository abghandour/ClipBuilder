#!/usr/bin/env swift
// Generates ClipBuilder/Assets.xcassets/AppIcon-Beta.appiconset from the
// stable AppIcon set: the same artwork tinted blue (the gold metal reads as
// blued steel) under a white diagonal BETA banner across the lower-right
// corner, so the two sets never drift. Run from the repo root after changing
// the stable icon:
//
//     swift scripts/make_beta_icon.swift
//
// The tint alone tells the two apps apart at any size. The banner is about a
// third of the icon wide, blue heavy uppercase text on white, legible at
// 32 pt in the Dock and Finder lists; at 16 pt it is a white corner.
import AppKit
import Foundation

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("ClipBuilder/Assets.xcassets/AppIcon.appiconset")
let target = root.appendingPathComponent("ClipBuilder/Assets.xcassets/AppIcon-Beta.appiconset")
let blue = NSColor(srgbRed: 0.0, green: 0.478, blue: 1.0, alpha: 1)  // Color.blue on macOS

guard let stable = NSImage(contentsOf: source.appendingPathComponent("icon_512x512@2x.png")) else {
    fatalError("missing stable master icon_512x512@2x.png")
}

/// The stable artwork in blue: red and blue trade places, which keeps the
/// metal's shading, mixed with a blue ramp over luminance for saturation.
func tinted(_ image: NSImage, pixels n: Int) -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: n * 4, bitsPerPixel: 32)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current!.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: n, height: n), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    let p = rep.bitmapData!
    let ramp: [(Double, [Double])] = [(0, [0.01, 0.03, 0.10]), (0.35, [0.05, 0.22, 0.58]),
                                      (0.7, [0.30, 0.62, 1.0]), (1, [0.90, 0.97, 1.0])]
    let mix = 0.4
    for i in 0..<(n * n) {
        let a = Double(p[i * 4 + 3]) / 255
        guard a > 0 else { continue }
        let r = Double(p[i * 4]) / 255 / a, g = Double(p[i * 4 + 1]) / 255 / a, b = Double(p[i * 4 + 2]) / 255 / a
        let swapped = [b * 0.9, g * 0.92 + b * 0.05, r * 1.05]
        let luma = min(1, 0.2126 * r + 0.7152 * g + 0.0722 * b)
        let k = ramp.firstIndex { luma <= $0.0 } ?? ramp.count - 1
        let low = ramp[max(0, k - 1)], high = ramp[k]
        let t = high.0 > low.0 ? (luma - low.0) / (high.0 - low.0) : 0
        for c in 0..<3 {
            let duotone = low.1[c] + (high.1[c] - low.1[c]) * t
            let value = swapped[c] + (duotone - swapped[c]) * mix
            p[i * 4 + c] = UInt8(max(0, min(1, value)) * a * 255)
        }
    }
    let result = NSImage(size: NSSize(width: n, height: n))
    result.addRepresentation(rep)
    return result
}

let master = tinted(stable, pixels: 1024)

func render(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    master.draw(in: NSRect(x: 0, y: 0, width: size, height: size), from: .zero, operation: .sourceOver, fraction: 1)

    let cg = context.cgContext
    // Banner geometry: a band at 45° through the lower-right corner. Its
    // centre line passes through (0.76, 0.24) of the icon; width 0.2.
    let bandWidth = size * 0.2
    cg.translateBy(x: size * 0.76, y: size * 0.24)
    cg.rotate(by: .pi / 4)
    let band = CGRect(x: -size, y: -bandWidth / 2, width: size * 2, height: bandWidth)
    cg.setFillColor(NSColor.white.cgColor)
    cg.fill(band)
    if pixels >= 32 {
        let font = NSFont.systemFont(ofSize: bandWidth * 0.68, weight: .black)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: blue,
                                                         .kern: bandWidth * 0.04]
        let text = NSAttributedString(string: "BETA", attributes: attributes)
        let textSize = text.size()
        text.draw(at: NSPoint(x: -textSize.width / 2, y: -textSize.height / 2 + bandWidth * 0.02))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
for point in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = scale == 1 ? "icon_\(point)x\(point).png" : "icon_\(point)x\(point)@2x.png"
        try render(pixels: point * scale).write(to: target.appendingPathComponent(name))
    }
}
try FileManager.default.copyItem(at: source.appendingPathComponent("Contents.json"),
                                 to: target.appendingPathComponent("Contents.json.tmp"))
_ = try? FileManager.default.removeItem(at: target.appendingPathComponent("Contents.json"))
try FileManager.default.moveItem(at: target.appendingPathComponent("Contents.json.tmp"),
                                 to: target.appendingPathComponent("Contents.json"))
print("wrote \(target.path)")
