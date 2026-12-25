// Draws the app icon: one carved line down fresh corduroy. Run with: swift tools/icon.swift <out.png>
import AppKit
let n = 1024.0
let c = CGContext(data: nil, width: Int(n), height: Int(n), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func color(_ h: UInt32, _ a: Double = 1) -> CGColor { CGColor(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: a) }
func shade(_ a: UInt32, _ b: UInt32, _ from: Double, _ to: Double) {
    c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: [color(a), color(b)] as CFArray, locations: [0, 1])!, start: CGPoint(x: 0, y: from), end: CGPoint(x: 0, y: to), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
shade(0x10202E, 0x2B4A60, n, 640)
let hill = CGMutablePath()
hill.move(to: CGPoint(x: 0, y: 560))
hill.addCurve(to: CGPoint(x: n, y: 640), control1: CGPoint(x: 330, y: 800), control2: CGPoint(x: 700, y: 800))
hill.addLine(to: CGPoint(x: n, y: 0)); hill.addLine(to: .zero); hill.closeSubpath()
c.addPath(hill); c.clip()
shade(0xFFFFFF, 0xDCE8EF, 760, 0)
// The groomer's ridges, meeting far up the hill.
let far = CGPoint(x: 560, y: 1240), ridges = 30
for i in 0..<ridges {
    let w = 2600.0 / Double(ridges), x = -780 + Double(i) * w
    c.setFillColor(color(0x9FB9C8, 0.62))
    c.addLines(between: [far, CGPoint(x: x, y: -20), CGPoint(x: x + w * 0.42, y: -20)]); c.fillPath()
}
// One line of linked turns, wider as it comes toward you.
var left: [CGPoint] = [], right: [CGPoint] = []
for i in 0...400 {
    let t = Double(i) / 400, near = pow(t, 1.35)
    let y = 742 - near * 800, x = 540 - near * 40 + sin(pow(t, 0.8) * .pi * 3.1) * (36 + near * 250), half = 9 + near * 46
    left.append(CGPoint(x: x - half, y: y)); right.append(CGPoint(x: x + half, y: y))
}
c.setFillColor(color(0xE23744)); c.addLines(between: left + right.reversed()); c.fillPath()
let png = NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!
try png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
