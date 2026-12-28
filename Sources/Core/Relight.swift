import Foundation
import CoreImage
import simd

/// 光位预设。auto 根据照片自动判断。
public enum LightStyle: String, CaseIterable, Codable, Identifiable {
    case auto, soft, loop, rembrandt, butterfly, side, window, rim
    public var id: String { rawValue }
    public var title: String { switch self { case .auto: "AI 自动"; case .soft: "自然补光"; case .loop: "环形光"; case .rembrandt: "伦勃朗光"; case .butterfly: "蝴蝶光"; case .side: "侧光"; case .window: "窗光"; case .rim: "轮廓光" } }
}

/// 从照片反推的光照情况
public struct LightProbe {
    public var gx = 0.0, gy = 0.0        // 脸部明暗沿法线 x / y 的变化（曝光档）
    public var face = 0.3, scene = 0.3    // 脸部与背景的线性亮度
    public var clipped = 0.0              // 脸部接近过曝的比例
}

final class NormalMap {
    /// 每张脸：rgb = 法线 * 0.5 + 0.5，a = 权重
    struct Tile { var rect: CGRect; var px: [Float]; var img: CIImage }
    static let n = 200
    var body: CIImage, faces: [Tile]
    init(_ a: Analysis) {
        // 身体：把人物遮罩“充气”成厚度，取梯度
        let w = max(1, a.mw), h = max(1, a.mh); var z = [Float](repeating: 0, count: w * h)
        if a.mw > 0 {
            let m = a.person.map { Float($0) / 255 }, base = Double(max(w, h)); let ew = (a.faces.map { $0.ew }.max() ?? Double(a.size.width) * 0.06) * Double(w) / Double(a.size.width)
            for (r, q) in [(0.5, 0.35), (1.1, 0.8), (2.2, 1.4)] { let rr = max(1, min(Int(base * 0.12), Int(ew * r))); var b = Analysis.box(m, w, h, rr); b = Analysis.box(b, w, h, rr); for i in 0..<w * h { z[i] += b[i] * Float(q * ew) } }
            z = Analysis.box(z, w, h, max(1, Int(ew * 0.12)))
        }
        var f = [Float](repeating: 0.5, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let i = y * w + x, l = z[y * w + max(0, x - 1)], r = z[y * w + min(w - 1, x + 1)], u = z[max(0, y - 1) * w + x], d = z[min(h - 1, y + 1) * w + x]
            let v = simd_normalize(SIMD3<Float>((l - r) / 2, (d - u) / 2, 1)); f[i * 4] = v.x * 0.5 + 0.5; f[i * 4 + 1] = v.y * 0.5 + 0.5; f[i * 4 + 2] = v.z * 0.5 + 0.5; f[i * 4 + 3] = 1 } }
        body = CIImage(bitmapData: f.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil)
        faces = a.faces.map { NormalMap.face($0) }
    }
    static func face(_ f: Face) -> Tile {
        let R = f.ew * 2.3, c = f.at(0, -0.35), rect = CGRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2), cy = f.loc(f.chin).y
        let nose = f.loc(f.nose.min { f.loc($0).y < f.loc($1).y } ?? f.at(0, -0.7)), mouth = f.loc(centroid(f.outer)), el = f.loc(centroid(f.eyeL)), er = f.loc(centroid(f.eyeR)), bl = f.loc(centroid(f.browL)), br = f.loc(centroid(f.browR))
        let yaw = asin(max(-0.75, min(0.75, nose.x / 0.62))), mid = (1.35 + cy) / 2, B = (1.35 - cy) / 2 * 1.12, A = 1.28, C = 1.3, off = sin(yaw) * 0.28
        func g(_ x: Double, _ y: Double, _ px: Double, _ py: Double, _ sx: Double, _ sy: Double) -> Double { let a = (x - px) / sx, b = (y - py) / sy; return exp(-0.5 * (a * a + b * b)) }
        func H(_ x: Double, _ y: Double) -> Double { // 头部椭球 + 五官起伏，单位为瞳距
            let q = 1 - pow((x + off * 0.4) / A, 2) - pow((y - mid) / B, 2); var z = C * (q > 0.02 ? q.squareRoot() : 0.1414 + (q - 0.02) * 3.5)
            let t = max(0, min(1, (0.05 - y) / max(0.2, 0.05 - nose.y))), nx = (el.x + er.x) / 2 * (1 - t) + nose.x * t
            if y > nose.y - 0.3 && y < 0.35 { let d = (x - nx) / (0.11 + 0.07 * t); z += (0.06 + 0.24 * t) * exp(-0.5 * d * d) * sstep(nose.y - 0.18, nose.y + 0.06, y) * (1 - sstep(0.05, 0.32, y)) }
            for e in [el, er] { z -= 0.10 * g(x, y, e.x, e.y + 0.02, 0.26, 0.13) }
            for b in [bl, br] { z += 0.05 * g(x, y, b.x, b.y, 0.32, 0.1) }
            for (e, s) in [(el, -1.0), (er, 1.0)] { z += 0.10 * g(x, y, e.x + s * 0.12, nose.y + 0.18, 0.3, 0.24) }
            z += 0.06 * g(x, y, mouth.x, mouth.y, 0.3, 0.13) + 0.07 * g(x, y, mouth.x * 0.7, cy + 0.2, 0.24, 0.16) - 0.03 * g(x, y, mouth.x, mouth.y - 0.24, 0.28, 0.07)
            return z
        }
        let s = R * 2 / Double(n); var px = [Float](repeating: 0, count: n * n * 4), e = 0.05
        e = max(e, s / f.ew)
        for y in 0..<n { for x in 0..<n { let p = V2(rect.minX + (Double(x) + 0.5) * s, rect.maxY - (Double(y) + 0.5) * s), l = f.loc(p)
            let dx = (H(l.x + e, l.y) - H(l.x - e, l.y)) / (2 * e), dy = (H(l.x, l.y + e) - H(l.x, l.y - e)) / (2 * e)
            let g2 = f.u * -dx + f.v * -dy, v = simd_normalize(SIMD3(g2.x, g2.y, 1.0)), rr = (pow(l.x / 1.25, 2) + pow((l.y - mid) / (B * 1.02), 2)).squareRoot(), i = (y * n + x) * 4
            px[i] = Float(v.x * 0.5 + 0.5); px[i + 1] = Float(v.y * 0.5 + 0.5); px[i + 2] = Float(v.z * 0.5 + 0.5); px[i + 3] = Float(1 - sstep(0.78, 1.08, rr)) } }
        // 预乘 alpha，便于直接叠加
        var pm = px; for i in 0..<n * n { for c in 0..<3 { pm[i * 4 + c] *= pm[i * 4 + 3] } }
        return Tile(rect: rect, px: px, img: CIImage(bitmapData: pm.withUnsafeBytes { Data($0) }, bytesPerRow: n * 16, size: CGSize(width: n, height: n), format: .RGBAf, colorSpace: nil))
    }
    func image(_ size: CGSize, _ s: Double) -> CIImage {
        let ext = CGRect(origin: .zero, size: size); var o = body.fit(size)
        for t in faces { let k = t.rect.width * s / Double(NormalMap.n); let i = t.img.transformed(by: CGAffineTransform(scaleX: k, y: k).concatenating(CGAffineTransform(translationX: t.rect.minX * s, y: t.rect.minY * s))); o = i.composited(over: o).cropped(to: ext) }
        return o
    }
}

extension Engine {
    /// 反推脸部现有光线：对皮肤像素做 log 亮度 ~ 法线 的最小二乘
    public func probeLight() -> LightProbe? {
        if let p = probe { return p }
        let an = photo.an; guard let fi = an.faces.indices.max(by: { an.faces[$0].fw < an.faces[$1].fw }) else { return nil }
        let long = max(photo.src.size.width, photo.src.size.height), sc = min(1, 1200 / long), k = photo.src.key(Edit(), scale: sc)
        let W = (photo.src.size.width * sc).rounded(), H = (photo.src.size.height * sc).rounded(), img = photo.src.image(k), t = normals.faces[fi], s = W / an.size.width, n = NormalMap.n
        let r = CGRect(x: t.rect.minX * s, y: t.rect.minY * s, width: t.rect.width * s, height: t.rect.height * s), f = CGAffineTransform(translationX: -r.minX, y: -r.minY).concatenating(CGAffineTransform(scaleX: Double(n) / r.width, y: Double(n) / r.height))
        let px = GPU.rgba8(img.clampedToExtent().blur(max(0.5, r.width / Double(n) * 1.2)).transformed(by: f), n, n), mk = GPU.rgba8(an.m1.fit(CGSize(width: W, height: H)).transformed(by: f), n, n, space: nil)
        func lin(_ v: UInt8) -> Double { pow(Double(v) / 255, 2.2) }
        var A = simd_double3x3(0), b = SIMD3<Double>.zero, ys: [Double] = [], hot = 0
        var pts: [(SIMD3<Double>, Double)] = []
        for i in 0..<n * n where t.px[i * 4 + 3] > 0.85 && mk[i * 4 + 1] > 200 { let y = 0.2126 * lin(px[i * 4]) + 0.7152 * lin(px[i * 4 + 1]) + 0.0722 * lin(px[i * 4 + 2]); guard y > 0.004 else { continue }
            ys.append(y); if y > 0.86 { hot += 1 }; pts.append((SIMD3(1, Double(t.px[i * 4]) * 2 - 1, Double(t.px[i * 4 + 1]) * 2 - 1), log2(y))) }
        guard ys.count > 60 else { return nil }
        let md = ys.sorted()[ys.count / 2], lm = log2(md)
        for (v, y) in pts where abs(y - lm) < 2 { A += simd_double3x3(columns: (v * v.x, v * v.y, v * v.z)); b += v * y }
        for d in 0..<3 { A[d][d] += 0.02 * Double(pts.count) * (d == 0 ? 0 : 1) }
        let x = A.inverse * b; var p = LightProbe(); p.gx = max(-2.5, min(2.5, x.y)); p.gy = max(-2.5, min(2.5, x.z)); p.face = md; p.clipped = Double(hot) / Double(ys.count)
        let q = 48, sm = GPU.rgba8(img.transformed(by: CGAffineTransform(scaleX: Double(q) / W, y: Double(q) / H)), q, q), pm = GPU.rgba8(an.m1.transformed(by: CGAffineTransform(scaleX: Double(q) / an.m1.extent.width, y: Double(q) / an.m1.extent.height)), q, q, space: nil)
        let bg = (0..<q * q).filter { pm[$0 * 4] < 60 }.map { 0.2126 * lin(sm[$0 * 4]) + 0.7152 * lin(sm[$0 * 4 + 1]) + 0.0722 * lin(sm[$0 * 4 + 2]) }.sorted(); p.scene = bg.isEmpty ? md : bg[bg.count * 6 / 10]
        probe = p; return p
    }
    /// 一键 AI 打光：按照片现有光线决定主光方向与强度，光向始终顺着环境光，避免违和
    public func applyLight(_ st: LightStyle, to e: inout Edit) {
        e.reset(group: .light); guard let p = probeLight() else { return }; let now = p.face * exp2(e[.exposure]) // 已加的曝光也要算进去，避免重复提亮
        let mag = (p.gx * p.gx + p.gy * p.gy).squareRoot(), side = abs(p.gx) > 0.1 ? (p.gx > 0 ? 1.0 : -1.0) : -1.0
        let back = log2(max(0.01, p.scene) / max(0.01, p.face)), need = log2(0.36 / max(0.02, now))
        func set(_ amt: Double, _ x: Double, _ y: Double, _ fill: Double, _ soft: Double, _ rim: Double, _ bg: Double, even: Double = 0, warm: Double = 8) {
            for (k, v) in [(P.lightAmt, amt), (.lightX, x), (.lightY, y), (.lightFill, fill), (.lightSoft, soft), (.lightRim, rim), (.lightBg, bg), (.lightEven, even), (.lightWarm, warm)] { e[k] = v.rounded() }
            e[.lightLift] = (max(-15, min(60, need * 48)) * (p.clipped > 0.05 ? 0.5 : 1)).rounded()
        }
        e.lightStyle = st
        switch st {
        case .auto:
            let harsh = max(0, min(1, (mag - 0.9) / 1.1)), flat = max(0, min(1, (0.8 - mag) / 0.6))
            set(24 + 14 * flat - 8 * harsh, side * (34 + 10 * flat), 38, 16 + 22 * harsh + max(0, min(22, back * 11)), 75, max(4, min(16, 6 + back * 6)), max(4, min(16, 6 + back * 5)), even: 18 + 34 * harsh, warm: 4)
        case .soft: set(22, side * 18, 30, 34, 95, 0, 0, even: 25 + 20 * min(1, mag), warm: 5)
        case .loop: set(48, side * 40, 42, 18, 65, 12, 12)
        case .rembrandt: set(78, side * 66, 50, 2, 30, 14, 34, even: 25)
        case .butterfly: set(64, 0, 70, 14, 40, 10, 18, even: 45)
        case .side: set(82, side * 100, 14, 0, 30, 10, 38, even: 25)
        case .window: set(54, side * 66, 26, 20, 90, 6, 14, warm: 0)
        case .rim: set(18, side * 30, 34, 20, 80, 90, 34)
        }
    }
    func relight(_ b: CIImage, _ e: Edit, _ m1: CIImage, _ ext: CGRect) -> CIImage {
        guard !photo.an.faces.isEmpty || !photo.an.bodies.isEmpty, e.used(.lightAmt, .lightFill, .lightRim, .lightBg, .lightEven, .lightLift) else { return b }
        let an = photo.an, s = ext.width / an.size.width, p = probeLight() ?? LightProbe(), f = an.faces.max { $0.fw < $1.fw }
        let ew = (f?.ew ?? an.size.width * 0.07) * s, c = (f?.at(0, -0.4) ?? V2(an.size.width / 2, an.size.height * 0.6)) * s
        let az = e[.lightX] / 100 * 80 * Double.pi / 180, el = (e[.lightY] / 100 * 75) * Double.pi / 180, l = SIMD3(sin(az) * cos(el), sin(el), cos(az) * cos(el))
        let g = Kernels.gamma(b), lo = Kernels.guided(g, ew * 0.35, 0.01), mb = Kernels.channel(m1, 0).clampedToExtent().applyingGaussianBlur(sigma: ew * 0.14).cropped(to: ext)
        return Kernels.run("relightK", ext, [(b, .same), (normals.image(ext.size, s), .same), (lo, .same), (m1, .same), (mb, .same)], [
            CIVector(x: l.x, y: l.y, z: l.z, w: 0.05 + e[.lightSoft] / 100 * 0.8), Kernels.f4(e[.lightAmt] / 100, e[.lightFill] / 100, e[.lightWarm] / 100, e[.lightRim] / 100),
            Kernels.f4(e[.lightBg] / 100, p.gx, p.gy, e[.lightEven] / 100), Kernels.f4(c.x, c.y, ew, e[.lightLift] / 100), Kernels.f4(p.face * (photo.src.isRaw ? exp2(e[.exposure]) : 1), photo.src.isRaw ? 0 : e[.exposure], photo.src.isRaw ? 0 : 1)])
    }
}
