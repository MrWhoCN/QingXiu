import AppKit
// 生成 1024 图标：深色圆角底 + 柔光圆 + 光斑
let S = 1024.0, r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
let b = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(colors: [NSColor(red: 0.13, green: 0.14, blue: 0.17, alpha: 1), NSColor(red: 0.23, green: 0.24, blue: 0.29, alpha: 1)])!.draw(in: b, angle: 90); b.addClip()
func o(_ x: Double, _ y: Double, _ q: Double) -> NSBezierPath { NSBezierPath(ovalIn: NSRect(x: x - q, y: y - q, width: 2 * q, height: 2 * q)) }
NSGradient(colors: [NSColor(red: 1, green: 0.82, blue: 0.62, alpha: 1), NSColor(red: 0.98, green: 0.52, blue: 0.3, alpha: 1), NSColor(red: 0.5, green: 0.2, blue: 0.22, alpha: 1)])!.draw(in: o(500, 480, 250), relativeCenterPosition: NSPoint(x: -0.4, y: 0.45))
NSColor.white.setFill(); let s = NSBezierPath(), c = NSPoint(x: 715, y: 720); for i in 0..<8 { let a = Double(i) * .pi / 4, q = i % 2 == 0 ? 118.0 : 26.0, p = NSPoint(x: c.x + cos(a) * q, y: c.y + sin(a) * q); i == 0 ? s.move(to: p) : s.line(to: p) }; s.close(); s.fill()
try! r.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
