import Foundation
import CoreImage
import simd

func oklab(_ c: SIMD3<Double>) -> SIMD3<Double> { // sRGB(gamma) → OKLab
    func l(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    let r = l(c.x), g = l(c.y), b = l(c.z)
    let L = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b), M = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b), S = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return SIMD3(0.2104542553 * L + 0.793617785 * M - 0.0040720468 * S, 1.9779984951 * L - 2.428592205 * M + 0.4505937099 * S, 0.0259040371 * L + 0.7827717662 * M - 0.808675766 * S)
}
func fromOklab(_ c: SIMD3<Double>) -> SIMD3<Double> {
    let l = pow(c.x + 0.3963377774 * c.y + 0.2158037573 * c.z, 3), m = pow(c.x - 0.1055613458 * c.y - 0.0638541728 * c.z, 3), s = pow(c.x - 0.0894841775 * c.y - 1.291485548 * c.z, 3)
    func g(_ x: Double) -> Double { let v = min(1, max(0, x)); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
    return SIMD3(g(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s), g(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s), g(-0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s))
}

/// 追色：保存参考图的明度分位、三段影调的色度统计和肤色
public struct ColorMatch: Codable, Hashable {
    public var name = ""; var q: [Double], a: [Double], b: [Double], sa: [Double], sb: [Double], skin: [Double]?
    static func zone(_ L: Double) -> SIMD3<Double> { let s = 1 - sstep(0.25, 0.55, L), h = sstep(0.6, 0.88, L); return SIMD3(s, max(0, 1 - s - h), h) }
    public init(image: CIImage, analysis: Analysis?, name: String = "") {
        self.name = name; let k = 200 / max(image.extent.width, image.extent.height), w = max(8, Int(image.extent.width * k)), h = max(8, Int(image.extent.height * k))
        let px = GPU.rgba8(image.fit(CGSize(width: w, height: h)), w, h); let mk = analysis.map { GPU.rgba8($0.m1.fit(CGSize(width: w, height: h)), w, h, space: nil) }
        var Ls: [Double] = [], w0 = SIMD3<Double>.zero, sA = w0, sB = w0, qA = w0, qB = w0, sk = SIMD3<Double>.zero, sn = 0.0
        for i in 0..<w * h {
            let c = oklab(SIMD3(Double(px[i * 4]), Double(px[i * 4 + 1]), Double(px[i * 4 + 2])) / 255), z = ColorMatch.zone(c.x)
            Ls.append(c.x); w0 += z; sA += z * c.y; sB += z * c.z; qA += z * c.y * c.y; qB += z * c.z * c.z
            if let mk, mk[i * 4 + 1] > 170 { sk += c; sn += 1 }
        }
        Ls.sort(); q = (0...16).map { Ls[min(Ls.count - 1, $0 * (Ls.count - 1) / 16)] }
        let W = w0 + SIMD3(repeating: Double(w * h) * 0.004), ma = sA / W, mb = sB / W
        func arr(_ v: SIMD3<Double>) -> [Double] { [v.x, v.y, v.z] }; func sd(_ v: SIMD3<Double>, _ m: SIMD3<Double>) -> [Double] { arr(v / W - m * m).map { max(1e-6, $0).squareRoot() + 0.004 } }
        a = arr(ma); b = arr(mb); sa = sd(qA, ma); sb = sd(qB, mb); skin = sn > Double(w * h) * 0.004 ? arr(sk / sn) : nil
    }
    func cube(from s: ColorMatch, _ n: Int = 33) -> Data {
        var f = [Float](); f.reserveCapacity(n * n * n * 4)
        func mapL(_ x: Double) -> Double {
            var i = 0; while i < 15 && x > s.q[i + 1] { i += 1 }; let d = s.q[i + 1] - s.q[i], t = d > 1e-5 ? min(1.5, max(-0.5, (x - s.q[i]) / d)) : 0
            return x + max(-0.16, min(0.16, (q[i] + (q[i + 1] - q[i]) * t - x) * 0.6))
        }
        for bi in 0..<n { for gi in 0..<n { for ri in 0..<n {
            var c = oklab(SIMD3(Double(ri), Double(gi), Double(bi)) / Double(n - 1)); let z = ColorMatch.zone(c.x); var na = 0.0, nb = 0.0
            for k in 0..<3 { let ra = min(1.5, max(0.65, sa[k] / s.sa[k])), rb = min(1.5, max(0.65, sb[k] / s.sb[k])); na += z[k] * ((c.y - s.a[k]) * ra + a[k]); nb += z[k] * ((c.z - s.b[k]) * rb + b[k]) }
            if let k = skin, let t = s.skin { // 肤色单独对齐
                let da = c.y - t[1], db = c.z - t[2], dl = c.x - t[0], g = exp(-(da * da + db * db) / (2 * 0.035 * 0.035) - dl * dl / 0.18); na = mixd(na, c.y + k[1] - t[1], g * 0.85); nb = mixd(nb, c.z + k[2] - t[2], g * 0.85)
            }
            c = SIMD3(mapL(c.x), na, nb); let o = fromOklab(c); f += [Float(o.x), Float(o.y), Float(o.z), 1]
        } } }
        return f.withUnsafeBytes { Data($0) }
    }
}

public enum LUT {
    static var cache: [String: (Int, Data)] = [:]; static let lock = NSLock()
    public static func load(_ path: String) -> (Int, Data)? {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[path] { return c }; guard let t = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        var n = 0, f: [Float] = []
        for l in t.split(whereSeparator: \.isNewline) { let p = l.split(whereSeparator: { $0 == " " || $0 == "\t" }); if p.first == "LUT_3D_SIZE", p.count > 1 { n = Int(p[1]) ?? 0; f.reserveCapacity(n * n * n * 4) } else if p.count >= 3, let r = Float(p[0]), let g = Float(p[1]), let b = Float(p[2]) { f += [r, g, b, 1] } }
        guard n > 1, n <= 128, f.count == n * n * n * 4 else { return nil }; let r = (n, f.withUnsafeBytes { Data($0) }); cache[path] = r; return r
    }
    static func apply(_ i: CIImage, _ n: Int, _ d: Data) -> CIImage { i.applyingFilter("CIColorCubeWithColorSpace", parameters: ["inputCubeDimension": n, "inputCubeData": d, "inputColorSpace": GPU.srgb]) }
}

public enum CurveMath {
    /// 单调三次插值，保证曲线不回弹
    public static func eval(_ pts: [Pt], _ n: Int = 256) -> [Double] {
        let p = pts.sorted { $0.x < $1.x }; guard p.count > 1 else { return (0..<n).map { Double($0) / Double(n - 1) } }
        let m = p.count; var d = [Double](), t = [Double](repeating: 0, count: m); for i in 0..<m - 1 { d.append((p[i + 1].y - p[i].y) / max(1e-5, p[i + 1].x - p[i].x)) }
        t[0] = d[0]; t[m - 1] = d[m - 2]; if m > 2 { for i in 1..<m - 1 { t[i] = d[i - 1] * d[i] <= 0 ? 0 : 2 * d[i - 1] * d[i] / (d[i - 1] + d[i]) } }
        return (0..<n).map { k in let x = Double(k) / Double(n - 1); if x <= p[0].x { return p[0].y }; if x >= p[m - 1].x { return p[m - 1].y }
            var i = 0; while x > p[i + 1].x { i += 1 }; let h = max(1e-5, p[i + 1].x - p[i].x), s = (x - p[i].x) / h, s2 = s * s, s3 = s2 * s
            return min(1, max(0, (2 * s3 - 3 * s2 + 1) * p[i].y + (s3 - 2 * s2 + s) * h * t[i] + (3 * s2 - 2 * s3) * p[i + 1].y + (s3 - s2) * h * t[i + 1])) }
    }
    static func image(_ c: Curves) -> CIImage {
        let m = eval(c.rgb), r = eval(c.r), g = eval(c.g), b = eval(c.b); var f = [Float]()
        func at(_ a: [Double], _ x: Double) -> Double { let v = x * 255, i = min(254, Int(v)); return a[i] + (a[i + 1] - a[i]) * (v - Double(i)) }
        for i in 0..<256 { f += [Float(at(r, m[i])), Float(at(g, m[i])), Float(at(b, m[i])), 1] }
        return CIImage(bitmapData: f.withUnsafeBytes { Data($0) }, bytesPerRow: 256 * 16, size: CGSize(width: 256, height: 1), format: .RGBAf, colorSpace: nil).clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: 256, height: 1))
    }
}
