import Foundation
import CoreImage
import CoreGraphics

/// 直方图与示波器数据，全部由当前画面（sRGB）统计
public struct ScopeData: @unchecked Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable { case histogram = "直方图", waveform = "波形", parade = "RGB 分量", vector = "矢量" }
    public var r = [Float](repeating: 0, count: 256), g = [Float](repeating: 0, count: 256), b = [Float](repeating: 0, count: 256), l = [Float](repeating: 0, count: 256) // 0...1
    public var clipHi = [false, false, false], clipLo = [false, false, false], clipHiPct = 0.0, clipLoPct = 0.0
    public var image: CGImage?
    public var px: [UInt8] = [], w = 0, h = 0       // 供取色读数；第 0 行为画面顶部
    public init() {}

    public init(_ img: CIImage, _ kind: Kind, long: Double = 560) {
        self.init(); let e = img.extent, k = min(1, long / max(e.width, e.height)); w = max(1, Int(e.width * k)); h = max(1, Int(e.height * k))
        px = GPU.rgba8(img.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: Double(w) / e.width, y: Double(h) / e.height))), w, h)
        var c = [[Float]](repeating: [Float](repeating: 0, count: 256), count: 4), hi = 0, lo = 0; let n = w * h
        for i in 0..<n { let R = Int(px[i * 4]), G = Int(px[i * 4 + 1]), B = Int(px[i * 4 + 2]); c[0][R] += 1; c[1][G] += 1; c[2][B] += 1; c[3][(R * 54 + G * 183 + B * 19) >> 8] += 1; if max(R, G, B) >= 254 { hi += 1 }; if min(R, G, B) <= 1 { lo += 1 } }
        clipHiPct = Double(hi) / Double(n) * 100; clipLoPct = Double(lo) / Double(n) * 100; let t = Float(n) * 0.0004
        clipHi = (0..<3).map { c[$0][254] + c[$0][255] > t }; clipLo = (0..<3).map { c[$0][0] + c[$0][1] > t }
        // 轻微平滑；顶部按稳健最大值归一，单根尖峰不会把其余部分压扁
        func sm(_ a: [Float]) -> [Float] { (0..<256).map { i in var s: Float = 0, m: Float = 0; for d in -2...2 where i + d >= 0 && i + d < 256 { let q: Float = d == 0 ? 3 : abs(d) == 1 ? 2 : 1; s += a[i + d] * q; m += q }; return s / m } }
        let s = c.map(sm), top = max(1, s[0..<3].map { $0[3..<252].sorted()[244] }.max()! * 1.08); func nz(_ a: [Float]) -> [Float] { a.map { min(1, pow($0 / top, 0.8)) } }
        r = nz(s[0]); g = nz(s[1]); b = nz(s[2]); l = nz(s[3])
        switch kind { case .histogram: break; case .waveform: image = wave(false); case .parade: image = wave(true); case .vector: image = vector() }
    }
    private func wave(_ parade: Bool) -> CGImage? {
        let W = 360, H = 192, cw = parade ? 116 : W; var a = [Float](repeating: 0, count: W * H * 3)
        for y in 0..<h { for x in 0..<w { let i = (y * w + x) * 4, X = x * cw / w; for c in 0..<3 { let v = Int(px[i + c]), Y = H - 1 - v * (H - 1) / 255; a[(Y * W + X + (parade ? c * 122 : 0)) * 3 + c] += 1 } } }
        let k = 26 / Float(max(1, h)) * Float(cw) / Float(max(1, w)) * 1.0; var o = [UInt8](repeating: 0, count: W * H * 4)
        for i in 0..<W * H { var m = SIMD3<Float>(a[i * 3], a[i * 3 + 1], a[i * 3 + 2]); for c in 0..<3 { m[c] = 1 - exp(-m[c] * k) }
            if parade { let s = m.max() * 0.35; m = SIMD3(max(m.x, s), max(m.y, s), max(m.z, s)) }; for c in 0..<3 { o[i * 4 + c] = UInt8(m[c] * 235) }; o[i * 4 + 3] = 255 }
        return cg(o, W, H)
    }
    /// 矢量示波器：角度=色相，半径=饱和度（放大 1.6 倍，便于看肤色）
    public static let vectorGain = 1.6
    private func vector() -> CGImage? {
        let S = 256; var a = [Float](repeating: 0, count: S * S), col = [SIMD3<Float>](repeating: .zero, count: S * S)
        for i in 0..<w * h { let r = Float(px[i * 4]) / 255, g = Float(px[i * 4 + 1]) / 255, b = Float(px[i * 4 + 2]) / 255, y = 0.2126 * r + 0.7152 * g + 0.0722 * b
            let u = (b - y) / 1.8556 * Float(Self.vectorGain), v = (r - y) / 1.5748 * Float(Self.vectorGain), X = Int((0.5 + u) * Float(S - 1)), Y = Int((0.5 - v) * Float(S - 1)); guard X >= 0, Y >= 0, X < S, Y < S else { continue }
            let q = Y * S + X; a[q] += 1; col[q] += SIMD3(r, g, b) }
        let k = 9000 / Float(max(1, w * h)); var o = [UInt8](repeating: 0, count: S * S * 4)
        for i in 0..<S * S where a[i] > 0 { let c = col[i] / a[i], m = max(c.max(), 0.05), t = 1 - exp(-a[i] * k - 0.25), d = c / m * 0.75 + 0.25; for j in 0..<3 { o[i * 4 + j] = UInt8(min(255, d[j] * t * 255)) } }
        for i in 0..<S * S { o[i * 4 + 3] = 255 }
        return cg(o, S, S)
    }
    private func cg(_ o: [UInt8], _ w: Int, _ h: Int) -> CGImage? { CGDataProvider(data: Data(o) as CFData).flatMap { CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: GPU.srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) } }
    /// 归一化坐标（左下原点）处的 0...255 颜色，取 3×3 平均
    public func color(_ p: Pt) -> (Int, Int, Int)? {
        guard w > 2, h > 2, p.x >= 0, p.y >= 0, p.x < 1, p.y < 1 else { return nil }; let x = Int(p.x * Double(w)), y = Int((1 - p.y) * Double(h)); var s = [0, 0, 0], n = 0
        for b in max(0, y - 1)...min(h - 1, y + 1) { for a in max(0, x - 1)...min(w - 1, x + 1) { for c in 0..<3 { s[c] += Int(px[(b * w + a) * 4 + c]) }; n += 1 } }
        return n > 0 ? (s[0] / n, s[1] / n, s[2] / n) : nil
    }
}

extension Engine {
    /// 溢出提示：高光溢出标红，暗部溢出标蓝
    public static func clipOverlay(_ b: CIImage, hi: Bool, lo: Bool) -> CIImage { hi || lo ? Kernels.run("clipK", b.extent, [(b, .same)], [CIVector(x: hi ? 1 : 0, y: lo ? 1 : 0)]) : b }

    /// 白平衡吸管：求解色温与色调，使该点变为中性灰。p 为原图归一化坐标
    public func pickWhite(_ e: inout Edit, at p: Pt) -> Bool {
        let s = photo.src, sc = min(1, 700 / max(s.size.width, s.size.height)), W = s.size.width * sc, H = s.size.height * sc, n = 7.0
        func sample(_ t: Double, _ i: Double) -> SIMD3<Double> { var q = Edit(); q[.temp] = t; q[.tint] = i; q[.exposure] = 0
            let img = s.image(s.key(q, scale: sc)).clampedToExtent().transformed(by: CGAffineTransform(translationX: -p.x * W + n / 2, y: -p.y * H + n / 2)); var f = [Float](repeating: 0, count: 7 * 7 * 4)
            GPU.ctx.render(img, toBitmap: &f, rowBytes: 7 * 16, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBAf, colorSpace: GPU.work); var c = SIMD3<Double>.zero; for k in 0..<49 { c += SIMD3(Double(f[k * 4]), Double(f[k * 4 + 1]), Double(f[k * 4 + 2])) }; return c / 49 }
        let base = sample(0, 0); guard base.min() > 0.0008, base.max() < 6 else { return false }
        func res(_ t: Double, _ i: Double) -> SIMD2<Double> { var c = base; if s.isRaw { c = sample(t, i) } else { let w = Engine.wb(t / 100, i / 100); c = SIMD3(c.x * w.0, c.y * w.1, c.z * w.2) }; c = SIMD3(max(c.x, 1e-6), max(c.y, 1e-6), max(c.z, 1e-6)); return SIMD2(log2(c.x / c.y), log2(c.z / c.y)) }
        var t = 0.0, i = 0.0; for _ in 0..<(s.isRaw ? 5 : 8) { let r = res(t, i); if abs(r.x) + abs(r.y) < 0.006 { break }; let h = 4.0, a = (res(t + h, i) - r) / h, b = (res(t, i + h) - r) / h, d = a.x * b.y - b.x * a.y; guard abs(d) > 1e-9 else { break }
            t = max(-100, min(100, t - (r.x * b.y - b.x * r.y) / d)); i = max(-100, min(100, i - (a.x * r.y - r.x * a.y) / d)) }
        e[.temp] = t.rounded(); e[.tint] = i.rounded(); return true
    }

    /// 自动影调：以人脸亮度为主、整体分布为辅，结果保守
    /// 至少有一个颜色通道顶到头的比例（彩色灯光往往亮度不高，但红色已经满了）。sky：只看天空
    func burnt(_ e: Edit, sky: Bool = false) -> Double {
        let s = photo.src.size, sc = min(1, 320 / max(s.width, s.height)), img = render(tone(of: e), scale: sc, cache: false, crop: false), w = Int(img.extent.width), h = Int(img.extent.height), px = GPU.rgba8(img, w, h), m = GPU.rgba8(photo.an.m2.fit(img.extent.size), w, h, space: nil); var c = 0, n = 0
        for i in 0..<w * h { if sky && m[i * 4 + 1] < 150 { continue }; n += 1; if sky ? (Int(px[i * 4]) * 54 + Int(px[i * 4 + 1]) * 183 + Int(px[i * 4 + 2]) * 19) >> 8 >= 243 : max(px[i * 4], px[i * 4 + 1], px[i * 4 + 2]) >= 252 { c += 1 } }; return n > 0 ? Double(c) / Double(n) : 0
    }
    public func autoTone(_ e: inout Edit) {
        let s = photo.src, sc = min(1, 420 / max(s.size.width, s.size.height))
        for p in [P.exposure, .contrast, .highlights, .shadows, .whites, .blacks] { e[p] = 0 }
        func stat() -> (lo: Double, p10: Double, mid: Double, p95: Double, hi: Double, face: Double?) {
            var q = Edit(); for p in [P.exposure, .temp, .tint, .highlights, .shadows, .contrast, .whites, .blacks] { q[p] = e[p] }; let img = render(q, scale: sc, cache: false, crop: false), w = Int(img.extent.width), h = Int(img.extent.height), px = GPU.rgba8(img, w, h)
            var H = [Int](repeating: 0, count: 256), f = [Int](); for y in 0..<h { for x in 0..<w { let i = (y * w + x) * 4; let l = (Int(px[i]) * 54 + Int(px[i + 1]) * 183 + Int(px[i + 2]) * 19) >> 8; H[l] += 1 } }
            for fc in photo.an.faces { let A = photo.an.size, c = fc.at(0, 0), r = fc.ew * 0.7; for y in stride(from: c.y - r, through: c.y + r, by: max(1, r / 14)) { for x in stride(from: c.x - r, through: c.x + r, by: max(1, r / 14)) { let X = Int(x / A.width * Double(w)), Y = h - 1 - Int(y / A.height * Double(h)); if X >= 0, Y >= 0, X < w, Y < h { let i = (Y * w + X) * 4; f.append((Int(px[i]) * 54 + Int(px[i + 1]) * 183 + Int(px[i + 2]) * 19) >> 8) } } } }
            func pc(_ t: Double) -> Double { var a = 0; for i in 0..<256 { a += H[i]; if Double(a) >= t * Double(w * h) { return Double(i) / 255 } }; return 1 }
            f.sort(); return (pc(0.004), pc(0.1), pc(0.5), pc(0.95), pc(0.996), f.isEmpty ? nil : Double(f[f.count / 2]) / 255) }
        for _ in 0..<2 { let a = stat(), m = max(0.03, a.mid), gl = (min(max(m, 0.42), 0.66) - m) * 0.5 + m; // 正常范围内不动
            var d = 2.2 * log2(gl / m); if let f = a.face { d = d * 0.25 + 2.2 * log2(min(max(f, 0.05) * 1.6, max(0.62, min(f, 0.82))) / max(f, 0.05)) * 0.75 }; e[.exposure] = (max(-1.5, min(1.5, e[.exposure] + d * 0.75)) * 100).rounded() / 100 }
        let ev = e[.exposure]; e[.exposure] = 0; let base = stat(); if ev > 0 { e[.exposure] = (min(ev, max(0.12, min(1.5, 2.2 * log2(1.12 / max(0.3, base.p95))))) * 100).rounded() / 100 } else { e[.exposure] = ev }
        // 没有人脸的夜景、室内灯光：暗是现场气氛，只提一部分；发光的地方不能因此烧成一片
        if photo.an.faces.isEmpty, e[.exposure] > 0.1 { let low = max(0, min(1, (0.3 - base.mid) / 0.22)); e[.exposure] = (e[.exposure] * (1 - 0.55 * low) * 100).rounded() / 100; let b0 = burnt(Edit()); var n = 0; while e[.exposure] > 0.05, n < 7, burnt(e) > b0 + 0.012 { e[.exposure] = (e[.exposure] * 0.72 * 100).rounded() / 100; n += 1 } }
        var a = stat(); for _ in 0..<3 { e[.highlights] = max(-85, min(0, e[.highlights] - max(-20, (a.p95 - 0.9) * 420))).rounded(); a = stat() }; e[.shadows] = max(0, min(55, (0.2 - a.p10) * 230)).rounded()
        a = stat(); e[.whites] = max(-25, min(25, (0.965 - a.hi) * 110)).rounded(); e[.blacks] = max(-30, min(10, (0.02 - a.lo) * 200)).rounded(); e[.contrast] = max(0, min(15, (0.62 - (a.p95 - a.p10)) * 60)).rounded()
        if e[.vibrance] == 0 { e[.vibrance] = 6 }
    }
}
