import AppKit
/// 合成测试人物（非真人），带已知瑕疵。3000x4500
enum Synth {
    static func draw(_ out: String) {
        let W = 3000, H = 4500, sp = CGColorSpace(name: CGColorSpace.sRGB)!
        let c = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: sp, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func col(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor { CGColor(colorSpace: sp, components: [r / 255, g / 255, b / 255, a])! }
        func grad(_ cs: [CGColor], _ p: CGPoint, _ q: CGPoint) { c.drawLinearGradient(CGGradient(colorsSpace: sp, colors: cs as CFArray, locations: nil)!, start: p, end: q, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]) }
        func soft(_ x: Double, _ y: Double, _ r: Double, _ k: CGColor, _ sy: Double = 1) { c.saveGState(); c.translateBy(x: x, y: y); c.scaleBy(x: 1, y: sy); c.drawRadialGradient(CGGradient(colorsSpace: sp, colors: [k, k.copy(alpha: 0)!] as CFArray, locations: [0, 1])!, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: r, options: []); c.restoreGState() }
        func path(_ p: [(Double, Double)], closed: Bool = true) -> CGPath { let m = CGMutablePath(), n = p.count; func g(_ i: Int) -> (Double, Double) { closed ? p[((i % n) + n) % n] : p[max(0, min(n - 1, i))] }; m.move(to: CGPoint(x: p[0].0, y: p[0].1)); for i in 0..<(closed ? n : n - 1) { let a = g(i - 1), b = g(i), d = g(i + 1), e = g(i + 2); m.addCurve(to: CGPoint(x: d.0, y: d.1), control1: CGPoint(x: b.0 + (d.0 - a.0) / 6, y: b.1 + (d.1 - a.1) / 6), control2: CGPoint(x: d.0 - (e.0 - b.0) / 6, y: d.1 - (e.1 - b.1) / 6)) }; if closed { m.closeSubpath() }; return m }
        func fill(_ p: CGPath, _ k: CGColor) { c.addPath(p); c.setFillColor(k); c.fillPath() }
        func line(_ p: [(Double, Double)], _ w: Double, _ k: CGColor) { c.addPath(path(p, closed: false)); c.setLineWidth(w); c.setLineCap(.round); c.setLineJoin(.round); c.setStrokeColor(k); c.strokePath() }
        grad([col(150, 160, 170), col(196, 202, 208)], .zero, CGPoint(x: 0, y: H)); c.setFillColor(col(128, 122, 116)); c.fill(CGRect(x: 0, y: 0, width: W, height: 420)); for x in stride(from: 200, to: W, by: 400) { c.setFillColor(col(120, 128, 138, 0.5)); c.fill(CGRect(x: x, y: 420, width: 14, height: H)) }
        let sk = col(226, 182, 158), sd = col(190, 138, 114), hr = col(52, 36, 30), cx = 1500.0
        // 后发
        fill(path([(cx, 4230), (cx + 330, 4120), (cx + 400, 3750), (cx + 400, 3350), (cx + 340, 3080), (cx, 3120), (cx - 340, 3080), (cx - 400, 3350), (cx - 400, 3750), (cx - 330, 4120)]), hr)
        // 腿脚
        for s in [-1.0, 1.0] {
            fill(path([(cx + s * 60, 1950), (cx + s * 330, 1950), (cx + s * 300, 1500), (cx + s * 245, 1180), (cx + s * 262, 950), (cx + s * 205, 560), (cx + s * 200, 470), (cx + s * 120, 470), (cx + s * 118, 560), (cx + s * 100, 950), (cx + s * 95, 1180), (cx + s * 40, 1500)]), sk)
            fill(path([(cx + s * 120, 520), (cx + s * 205, 520), (cx + s * 270, 400), (cx + s * 330, 330), (cx + s * 250, 300), (cx + s * 140, 330)]), sk); soft(cx + s * 170, 1180, 90, col(170, 110, 90, 0.4)); line([(cx + s * 280, 330), (cx + s * 262, 345)], 6, sd)
        }
        // 手臂与手
        for s in [-1.0, 1.0] {
            line([(cx + s * 440, 2960), (cx + s * 560, 2480), (cx + s * 640, 2060)], 150, sk); line([(cx + s * 560, 2480), (cx + s * 640, 2040)], 110, sk)
            let hx = cx + s * 660, hy = 1960.0; fill(path([(hx - 62, hy + 90), (hx + 62, hy + 90), (hx + 78, hy - 40), (hx + 60, hy - 110), (hx - 60, hy - 110), (hx - 78, hy - 40)]), sk)
            for (i, L) in [150.0, 185, 175, 130].enumerated() { let x = hx + (-54 + Double(i) * 36) * -s, dx = (-18 + Double(i) * 12) * -s; line([(x, hy - 90), (x + dx * 0.6, hy - 90 - L * 0.55), (x + dx, hy - 90 - L)], 31, sk); line([(x + dx * 0.96, hy - 90 - L * 0.93), (x + dx, hy - 90 - L * 1.02)], 18, col(240, 206, 196)); if i < 3 { line([(x + 18 * -s, hy - 100), (x + 18 * -s + dx * 0.6, hy - 90 - L * 0.55)], 3, sd) } }
            line([(hx - s * 60, hy + 20), (hx - s * 118, hy - 50), (hx - s * 128, hy - 128)], 36, sk); line([(hx - 20, hy + 60), (hx - 12, hy - 60)], 9, col(150, 150, 160, 0.45))
        }
        // 脖子、衣服
        fill(path([(cx - 120, 3420), (cx + 120, 3420), (cx + 125, 3200), (cx + 260, 3080), (cx, 2900), (cx - 260, 3080), (cx - 125, 3200)]), sk); soft(cx, 3300, 170, col(150, 96, 78, 0.55), 0.6); line([(cx - 100, 3210), (cx, 3190), (cx + 100, 3210)], 6, sd); line([(cx - 105, 3160), (cx, 3138), (cx + 105, 3160)], 5, sd)
        let dress = path([(cx - 230, 3110), (cx - 470, 3030), (cx - 500, 2800), (cx - 400, 2700), (cx - 330, 2350), (cx - 420, 1950), (cx - 480, 1500), (cx, 1450), (cx + 480, 1500), (cx + 420, 1950), (cx + 330, 2350), (cx + 400, 2700), (cx + 500, 2800), (cx + 470, 3030), (cx + 230, 3110), (cx, 2900)])
        fill(dress, col(58, 92, 142)); c.saveGState(); c.addPath(dress); c.clip(); for i in 0..<14 { let y = 1550 + Double(i) * 100, k = Double(i % 3) * 60; line([(cx - 420 + k, y), (cx - 120 + k, y + 70), (cx + 200, y + 10 + k), (cx + 440, y + 90)], 26, col(30, 56, 96, 0.35)); line([(cx - 420 + k, y + 30), (cx - 120 + k, y + 100), (cx + 200, y + 40 + k), (cx + 440, y + 120)], 20, col(110, 148, 200, 0.3)) }; c.restoreGState()
        // 脸
        let fc: [(Double, Double)] = [(cx, 4100), (cx + 200, 4040), (cx + 270, 3850), (cx + 262, 3650), (cx + 200, 3480), (cx + 90, 3375), (cx, 3352), (cx - 90, 3375), (cx - 200, 3480), (cx - 262, 3650), (cx - 270, 3850), (cx - 200, 4040)]
        for s in [-1.0, 1.0] { fill(path([(cx + s * 262, 3800), (cx + s * 305, 3810), (cx + s * 296, 3700), (cx + s * 262, 3640)]), sd) }
        let fp = path(fc); fill(fp, sk); c.saveGState(); c.addPath(fp); c.clip()
        soft(cx - 290, 3650, 190, col(180, 125, 100, 0.6), 1.8); soft(cx + 290, 3650, 190, col(180, 125, 100, 0.6), 1.8); soft(cx, 3340, 170, col(170, 115, 95, 0.5), 0.5); soft(cx, 3960, 170, col(255, 236, 222, 0.75), 0.6); soft(cx, 3690, 60, col(255, 240, 228, 0.7), 2.4); for s in [-1.0, 1.0] { soft(cx + s * 160, 3610, 110, col(224, 120, 110, 0.35), 0.7); soft(cx + s * 118, 3725, 88, col(120, 84, 96, 0.55), 0.42) }
        for y in [3930.0, 3965, 4000] { line([(cx - 120, y), (cx, y + 9), (cx + 120, y)], 5, col(176, 124, 100, 0.8)) }
        for s in [-1.0, 1.0] { line([(cx + s * 72, 3650), (cx + s * 118, 3590), (cx + s * 132, 3530)], 8, col(168, 112, 92, 0.75)) }
        var seed: UInt64 = 7; func rn() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 40) / Double(1 << 24) }
        for (x, y, r, red) in [(-150.0, 3560.0, 9.0, true), (-190, 3640, 7, true), (140, 3540, 10, true), (176, 3650, 6, false), (60, 3430, 9, true), (-70, 3420, 6, false), (90, 4020, 8, true), (-120, 3900, 6, false), (30, 3880, 5, false)] { soft(cx + x, y, r * 2, red ? col(196, 70, 62, 0.95) : col(110, 66, 48, 0.95)) }
        c.restoreGState()
        // 五官
        for s in [-1.0, 1.0] { let ex = cx + s * 118.0, ey = 3762.0
            let e = path([(ex - s * 62, ey - 8), (ex - s * 28, ey + 23), (ex + s * 10, ey + 29), (ex + s * 45, ey + 18), (ex + s * 66, ey + 4), (ex + s * 34, ey - 20), (ex - s * 5, ey - 25), (ex - s * 38, ey - 18)]); fill(e, col(236, 230, 226)); c.saveGState(); c.addPath(e); c.clip(); line([(ex + s * 60, ey), (ex + s * 38, ey - 4)], 3, col(214, 120, 116, 0.8)); fill(CGPath(ellipseIn: CGRect(x: ex - 27, y: ey - 24, width: 54, height: 54), transform: nil), col(74, 50, 36)); fill(CGPath(ellipseIn: CGRect(x: ex - 12, y: ey - 9, width: 24, height: 24), transform: nil), col(14, 10, 10)); soft(ex, ey + 32, 60, col(40, 20, 20, 0.5), 0.3); c.restoreGState()
            line([(ex - s * 62, ey - 8), (ex - s * 28, ey + 23), (ex + s * 10, ey + 30), (ex + s * 45, ey + 19), (ex + s * 70, ey + 3)], 9, col(46, 28, 24)); line([(ex - s * 50, ey + 36), (ex + s * 10, ey + 48), (ex + s * 60, ey + 28)], 4, sd)
            fill(path([(ex - s * 66, 3834), (ex - s * 20, 3862), (ex + s * 40, 3868), (ex + s * 86, 3834), (ex + s * 40, 3848), (ex - s * 10, 3840)]), col(70, 48, 40)); fill(CGPath(ellipseIn: CGRect(x: cx + s * 30 - 13, y: 3622, width: 26, height: 14), transform: nil), col(120, 66, 56)); line([(cx + s * 58, 3650), (cx + s * 60, 3628), (cx + s * 44, 3618)], 6, col(180, 124, 102)); line([(cx + s * 30, 3800), (cx + s * 24, 3700)], 8, col(204, 156, 132, 0.6)) }
        soft(cx, 3650, 46, col(246, 206, 186), 0.8)
        let mo = path([(cx - 98, 3520), (cx - 40, 3545), (cx, 3538), (cx + 40, 3545), (cx + 98, 3520), (cx + 50, 3478), (cx, 3466), (cx - 50, 3478)]); fill(mo, col(190, 100, 96)); fill(path([(cx - 78, 3518), (cx, 3524), (cx + 78, 3518), (cx + 36, 3496), (cx, 3491), (cx - 36, 3496)]), col(92, 40, 40)); fill(path([(cx - 62, 3517), (cx, 3522), (cx + 62, 3517), (cx + 32, 3501), (cx, 3498), (cx - 32, 3501)]), col(232, 218, 176)); for i in -3...3 { line([(cx + Double(i) * 17 + 8, 3519), (cx + Double(i) * 16 + 8, 3501)], 1.5, col(170, 150, 120)) }
        // 前发与碎发
        fill(path([(cx, 4250), (cx + 320, 4130), (cx + 372, 3800), (cx + 330, 3500), (cx + 285, 3620), (cx + 272, 3900), (cx + 160, 4060), (cx - 40, 4110), (cx - 220, 4010), (cx - 276, 3850), (cx - 285, 3620), (cx - 330, 3500), (cx - 372, 3800), (cx - 320, 4130)]), hr)
        for i in 0..<130 { let t = Double(i) / 130 * .pi, r1 = 300 + rn() * 60; let x = cx + cos(t) * r1 * 1.0, y = 3900 + sin(t) * 340; line([(x, y - 40), (x + cos(t) * 20 + rn() * 16, y - 90), (x + cos(t) * 40, y - 380 * abs(cos(t)))], 3, col(88 + rn() * 40, 62 + rn() * 26, 50, 0.45)) }
        for i in 0..<26 { let t = (0.1 + 0.8 * Double(i) / 26) * .pi, l = 40 + rn() * 80; let x = cx + cos(t) * 345, y = 3900 + sin(t) * 345; line([(x, y - 10), (x + cos(t) * l * 0.6 + rn() * 30, y + sin(t) * l * 0.5), (x + cos(t) * l + rn() * 50, y + sin(t) * l * 0.7)], 2.5, hr) }
        // 皮肤/布料噪点
        let p = c.data!.assumingMemoryBound(to: UInt8.self), rb = c.bytesPerRow
        for y in 0..<H { for x in 0..<W { let i = y * rb + x * 4, n = (rn() + rn() - 1) * 13; for k in 0..<3 { p[i + k] = UInt8(max(0, min(255, Double(p[i + k]) + n))) } } }
        try! NSBitmapImageRep(cgImage: c.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    }
}
