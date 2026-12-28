import Foundation
import CoreImage
import Vision
import simd

/// 曲线面板的背景直方图。横轴与曲线的横轴完全一致：取“进入曲线之前”的画面，同一套伽马
public struct CurveHist: Equatable, Sendable {
    public var r = [Float](repeating: 0, count: 256), g = [Float](repeating: 0, count: 256), b = [Float](repeating: 0, count: 256), l = [Float](repeating: 0, count: 256)
    public init() {}
    /// 单通道曲线作用在总曲线之后，所以它的背景要先经过总曲线
    public func mapped(_ a: [Float], through c: [Pt]) -> [Float] {
        if c == [Pt(0, 0), Pt(1, 1)] { return a }; let m = CurveMath.eval(c); var o = [Float](repeating: 0, count: 256)
        for i in 0..<256 { let x = m[i] * 255, k = min(254, Int(x)), f = Float(x - Double(k)); o[k] += a[i] * (1 - f); o[k + 1] += a[i] * f }; return CurveHist.smooth(o)
    }
    static func smooth(_ a: [Float]) -> [Float] { (0..<256).map { i in var s: Float = 0, m: Float = 0; for d in -3...3 where i + d >= 0 && i + d < 256 { let q = Float(4 - abs(d)); s += a[i + d] * q; m += q }; return s / m } }
}
extension Engine {
    public func curveHistogram() -> CurveHist {
        var o = CurveHist(); guard let c = colorIn else { return o }; let e = c.extent, k = min(1, 420 / max(e.width, e.height)), w = max(1, Int(e.width * k)), h = max(1, Int(e.height * k))
        let px = GPU.rgba8(Kernels.gamma(c).transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: Double(w) / e.width, y: Double(h) / e.height))), w, h, space: nil)
        var a = [[Float]](repeating: [Float](repeating: 0, count: 256), count: 4); for i in 0..<w * h { let r = Int(px[i * 4]), g = Int(px[i * 4 + 1]), b = Int(px[i * 4 + 2]); a[0][r] += 1; a[1][g] += 1; a[2][b] += 1; a[3][(r * 59 + g * 177 + b * 20) >> 8] += 1 }
        let s = a.map(CurveHist.smooth), top = max(1, s.map { $0[3..<252].sorted()[243] }.max()! * 1.1); func nz(_ v: [Float]) -> [Float] { v.map { min(1, pow($0 / top, 0.75)) } }
        o.r = nz(s[0]); o.g = nz(s[1]); o.b = nz(s[2]); o.l = nz(s[3]); return o
    }
}

/// 针对这张照片的一条改进建议
public struct Suggestion: Identifiable, Equatable, Sendable {
    public var id: String, icon: String, title: String, why: String, action: String
    public var set: [P: Double] = [:], style: LightStyle? = nil, angle: Double? = nil, dust: [Stroke] = []
    public var was: [P: Double] = [:] // 建立在已有数值上的建议：记住原来的值，撤回时还原
    /// 这条建议是否已经生效
    public func applied(_ e: Edit) -> Bool { if let d = dust.first?.pts.first { return e.heals.contains { d.x >= $0.rect[0] && d.x <= $0.rect[0] + $0.rect[2] && d.y >= $0.rect[1] && d.y <= $0.rect[1] + $0.rect[3] } }; if let a = angle { return abs(e.crop.angle - a) < 0.05 }; if set.isEmpty { return false }
        if !was.isEmpty { return set.allSatisfy { k, v in abs(e[k] - v) < (k == .exposure ? 0.03 : 1) } }
        // 数值到位就算处理过，不要求完全相同（一键精修会按自己的判断给出相近的力度）
        if style != nil { return e.lightStyle != nil && e[.lightAmt] + e[.lightLift] > 0 }; return set.allSatisfy { k, v in v == 0 || k == .sunX || e[k] / v > 0.55 } }
    public func apply(_ e: inout Edit) { for (k, v) in set { e[k] = v }; if let s = style { e.lightStyle = s }; if let a = angle { e.crop.angle = a } }
    public func revert(_ e: inout Edit) { if let d = dust.first?.pts.first { e.heals.removeAll { d.x >= $0.rect[0] && d.x <= $0.rect[0] + $0.rect[2] && d.y >= $0.rect[1] && d.y <= $0.rect[1] + $0.rect[3] } }; for k in set.keys { e[k] = was[k] ?? k.spec.def }; if style != nil { e.lightStyle = nil }; if angle != nil { e.crop.angle = 0 } }
}

extension Engine {
    /// 看完照片后给出的建议；没有明显问题就不凑数
    public func suggestions() -> [Suggestion] {
        if photo.an.isLandscape { return scapeTips() }
        var o: [Suggestion] = []; let an = photo.an, r = skinReport(), base = Edit()
        func amt(_ x: Double, _ lo: Double, _ hi: Double, _ a: Double, _ b: Double) -> Double { (a + (b - a) * max(0, min(1, (x - lo) / (hi - lo)))).rounded() }
        if let a = horizon(), abs(a) > 0.6, abs(a) < 7 { o.append(Suggestion(id: "level", icon: "level", title: "画面歪了 \(String(format: "%.1f", abs(a)))°", why: "按地平线或建筑自动扶正", action: "拉直", angle: (a * 10).rounded() / 10)) }
        if let f = faceLuma(base) {
            if f < 0.58 { var e = base; applyLight(.auto, to: &e); var s: [P: Double] = [:]; for p in Spec.keys(.light) where e[p] != p.spec.def { s[p] = e[p] }; if !s.isEmpty { o.append(Suggestion(id: "light", icon: "lightbulb.max", title: f < 0.42 ? "脸部明显偏暗" : "脸部稍暗", why: "顺着现场光线给人物补光", action: "补光", set: s, style: .auto)) } }
            else if f > 0.87 { o.append(Suggestion(id: "bright", icon: "sun.max", title: "脸部偏亮", why: "压低亮部，找回皮肤层次", action: "压暗", set: [.highlights: -40, .exposure: -0.2])) }
        } else { var e = base; autoTone(&e); if abs(e[.exposure]) > 0.25 { let d = e[.exposure] > 0; o.append(Suggestion(id: "tone", icon: "circle.lefthalf.filled", title: d ? "画面偏暗" : "画面偏亮", why: "自动校正曝光和明暗", action: "校正", set: Dictionary(uniqueKeysWithValues: [P.exposure, .highlights, .shadows, .whites, .blacks, .contrast].filter { e[$0] != 0 }.map { ($0, e[$0]) }))) } }
        if let r {
            if r.circles > 0.17 { o.append(Suggestion(id: "eye", icon: "eye", title: "黑眼圈较明显", why: "提亮眼下，保留卧蚕和细纹", action: "淡化", set: [.darkCircle: amt(r.circles, 0.12, 0.42, 25, 55)])) }
            if r.spots > 0.09 { o.append(Suggestion(id: "spot", icon: "sparkle.magnifyingglass", title: "皮肤有些斑点", why: "只处理斑点，毛孔和纹理不动", action: "清理", set: [.blemish: amt(r.spots, 0.06, 0.32, 40, 75), .smooth: amt(r.rough, 0.011, 0.032, 22, 45)])) }
            if r.shine > 0.035 { o.append(Suggestion(id: "oil", icon: "drop", title: "脸上有反光", why: "减轻油光，肤色更匀净", action: "去油光", set: [.oil: amt(r.shine, 0.02, 0.12, 22, 45)])) }
            if r.red > 0.17 { o.append(Suggestion(id: "red", icon: "thermometer.medium", title: "局部泛红", why: "让脸颊、鼻翼的红回到正常肤色", action: "祛红", set: [.redness: amt(r.red, 0.1, 0.35, 20, 45)])) }
        }
        if let k = skyShare(), k.area > 0.06, k.bright > 0.9 { o.append(Suggestion(id: "sky", icon: "cloud.sun", title: "天空太亮", why: photo.src.isRaw ? "RAW 里还存着云层细节，可以找回来" : "压低亮部，让云层更清楚", action: "找回云层", set: [.highlights: photo.src.isRaw ? -55 : -35])) }
        return Array(o.prefix(4))
    }
    /// 天空占画面的比例与平均亮度
    func skyShare() -> (area: Double, bright: Double)? {
        let n = 96, an = photo.an, src = photo.src, sc = min(1, 360 / max(src.size.width, src.size.height)), img = tone(src.image(src.key(Edit(), scale: sc)), Edit(), CGRect(x: 0, y: 0, width: (src.size.width * sc).rounded(), height: (src.size.height * sc).rounded()), raw: src.isRaw)
        let a = GPU.rgba8(img.transformed(by: CGAffineTransform(scaleX: Double(n) / img.extent.width, y: Double(n) / img.extent.height)), n, n), m = GPU.rgba8(an.m2.transformed(by: CGAffineTransform(scaleX: Double(n) / an.m2.extent.width, y: Double(n) / an.m2.extent.height)), n, n, space: nil)
        var c = 0.0, s = 0.0; for i in 0..<n * n where m[i * 4 + 1] > 160 { c += 1; s += (0.2126 * Double(a[i * 4]) + 0.7152 * Double(a[i * 4 + 1]) + 0.0722 * Double(a[i * 4 + 2])) / 255 }; return c > 0 ? (c / Double(n * n), s / c) : nil
    }
    /// 需要旋转多少度才水平。依据画面里的长直线（建筑、门窗、地平线），避开人物；没有足够的直线时返回 nil
    public func horizon() -> Double? {
        let s = photo.src, k = min(1, 640 / max(s.size.width, s.size.height)), i = s.image(s.key(Edit(), scale: k)), w = Int(i.extent.width), h = Int(i.extent.height); guard w > 80, h > 80 else { return nil }
        let px = GPU.rgba8(i.blur(0.8), w, h), mk = GPU.rgba8(Kernels.channel(photo.an.m1, 0).fit(CGSize(width: w, height: h)).clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 6]).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)), w, h, space: nil)
        var L = [Float](repeating: 0, count: w * h); for i in 0..<w * h { L[i] = Float(px[i * 4]) * 0.3 + Float(px[i * 4 + 1]) * 0.59 + Float(px[i * 4 + 2]) * 0.11 }
        var H: [(Double, Double, Double)] = [], V = H; let lim = 12.0
        for y in 2..<h - 2 { for x in 2..<w - 2 { let i = y * w + x; if mk[i * 4] > 60 { continue }; let gx = Double(L[i + 1] - L[i - 1]) + 0.5 * Double(L[i + 1 - w] - L[i - 1 - w] + L[i + 1 + w] - L[i - 1 + w]), gy = Double(L[i + w] - L[i - w]) + 0.5 * Double(L[i + w - 1] - L[i - w - 1] + L[i + w + 1] - L[i - w + 1]), m = hypot(gx, gy); if m < 26 { continue }
            let a = atan2(gy, gx) * 180 / .pi, q = min(m, 120), dh = abs(abs(a) - 90), dv = min(abs(a), 180 - abs(a)); if dh < lim + 3 { H.append((Double(x), Double(y), q)) } else if dv < lim + 3 { V.append((Double(x), Double(y), q)) } } }
        /// 沿某个倾角投影：直线对齐时能量集中在少数几格
        func scan(_ p: [(Double, Double, Double)], _ vertical: Bool) -> (Double, Double)? { guard p.count > (w + h) / 2 else { return nil }; var e: [Double] = []; let st = max(1, p.count / 14000), q = stride(from: 0, to: p.count, by: st).map { p[$0] }, tot = q.reduce(0) { $0 + $1.2 }
            for t in stride(from: -lim, through: lim, by: 0.2) { let r = tan(t * .pi / 180); var b = [Double](repeating: 0, count: w + h + 400); for (x, y, m) in q { let d = vertical ? x + y * r : y - x * r, k = Int(d + 200); if k >= 0, k < b.count { b[k] += m } }; e.append(b.reduce(0) { $0 + $1 * $1 } / (tot * tot)) }
            let i = e.indices.max { e[$0] < e[$1] }!, med = e.sorted()[e.count / 2]; guard i > 1, i < e.count - 2 else { return nil }; return (-lim + Double(i) * 0.2, e[i] / max(med, 1e-12)) }
        let a = scan(H, false), b = scan(V, true); var c: [(Double, Double)] = []; if let a, a.1 > 1.9 { c.append((a.0, a.1 * 1.3)) }; if let b, b.1 > 1.9 { c.append((b.0, b.1)) }
        if c.count == 2, abs(c[0].0 - c[1].0) > 1.6 { return nil } // 横线与竖线说法不一，多半是透视，不乱动
        guard let r = c.max(by: { $0.1 < $1.1 }) else { return nil }; return (r.0 * 10).rounded() / 10
    }
    /// 最大一张脸在原图中的位置（归一化，左下原点）与瞳距（相对长边）
    public func mainFace(_ person: Int? = nil) -> (center: Pt, ew: Double)? {
        let an = photo.an; guard let f = person.flatMap({ $0 < an.faces.count ? an.faces[$0] : nil }) ?? an.faces.max(by: { $0.fw < $1.fw }) else { return nil }; let c = f.at(0, -0.25)
        return (Pt(c.x / an.size.width, c.y / an.size.height), f.ew / max(an.size.width, an.size.height))
    }
    /// 提前算好识别结果里按需生成的部分，之后多个线程同时渲染才安全
    public func warm() { _ = photo.an.tiles; _ = photo.an.region; _ = photo.stats }
}

extension Edit {
    /// 效果强度：t=0 为 a，t=1 为 b，可略超过 1。方向、大小类参数不参与插值
    public static func blend(_ a: Edit, _ b: Edit, _ t: Double) -> Edit {
        if t == 1 { return b }; if t == 0 { return a }; var o = b; let keep: Set<P> = [.lightX, .lightY, .lightSoft, .lightWarm, .sunX, .sunWarm, .hazeTone, .bodySkin, .sharpenRadius, .grainSize]
        for p in Set(a.v.keys).union(b.v.keys) where !keep.contains(p) { let s = p.spec, v = a[p] + (b[p] - a[p]) * t; o[p] = max(s.lo, min(s.hi, p == .exposure ? (v * 100).rounded() / 100 : v.rounded())) }
        func arr(_ x: [Double], _ y: [Double]) -> [Double] { zip(x, y).map { max(-100, min(100, ($0 + ($1 - $0) * t).rounded())) } }
        o.hslH = arr(a.hslH, b.hslH); o.hslS = arr(a.hslS, b.hslS); o.hslL = arr(a.hslL, b.hslL)
        for k in [\Grading.shadow, \.mid, \.high, \.global] { let p = a.grading[keyPath: k], q = b.grading[keyPath: k]; o.grading[keyPath: k] = .init(h: q.s > 0 ? q.h : p.h, s: max(0, min(100, p.s + (q.s - p.s) * t)), l: max(-100, min(100, p.l + (q.l - p.l) * t))) }
        o.lutAmt = b.lutPath != nil && a.lutPath != b.lutPath ? min(100, b.lutAmt * t) : b.lutAmt; return o
    }
}
/// 同一张照片保存的多个修图方案
public struct Version: Codable, Hashable, Identifiable { public var id = UUID(), name: String, edit: Edit, date = Date(); public init(_ n: String, _ e: Edit) { name = n; edit = e } }

extension Edit {
    /// 自然保护：单项超过舒适区后逐渐收敛；同一类叠加太多时整体再收一点。数值在舒适区内时完全不变
    static let comfort: [Group: (knee: Double, slope: Double)] = [.skin: (65, 0.5), .reshape: (45, 0.5), .expression: (45, 0.5), .eyes: (60, 0.5), .makeup: (60, 0.55), .teeth: (60, 0.5), .hair: (70, 0.6), .body: (45, 0.5), .hands: (65, 0.5), .feet: (65, 0.5), .clothes: (65, 0.5), .light: (70, 0.6), .presence: (65, 0.6), .detail: (75, 0.6), .effects: (75, 0.6), .scape: (72, 0.6)]
    static let free: Set<P> = [.lightX, .lightY, .lightSoft, .lightWarm, .sunX, .sunWarm, .hazeTone, .bodySkin, .sharpenRadius, .sharpenMask, .grainSize, .saturation, .noiseLuma, .noiseColor, .grain, .vignette, .fade]
    static let stack: [Group: Double] = [.skin: 330, .reshape: 210, .makeup: 330, .body: 170]
    public var naturalOn: Bool { natural != false }
    public func guarded() -> Edit {
        guard naturalOn, !v.isEmpty || !faceV.isEmpty else { return self }; var o = self
        func soft(_ p: P, _ x: Double) -> Double { guard !Self.free.contains(p), let c = Self.comfort[p.spec.group] else { return x }; let a = abs(x); return a <= c.knee ? x : (x < 0 ? -1 : 1) * (c.knee + (a - c.knee) * c.slope) }
        func run(_ d: inout [P: Double]) {
            for (p, x) in d { d[p] = soft(p, x) }
            for (g, lim) in Self.stack { let ks = d.keys.filter { $0.spec.group == g && !Self.free.contains($0) }, t = ks.reduce(0) { $0 + abs(d[$1]!) }; if t > lim { let k = (lim + (t - lim) * 0.45) / t; for p in ks { d[p]! *= k } } }
        }
        run(&o.v); for k in o.faceV.keys { run(&o.faceV[k]!) }; return o
    }
    /// 力度是否偏重，以及最该收的一项；供界面提醒
    public var heavy: P? {
        var worst: (P, Double)?; for (p, x) in v where !Self.free.contains(p) { guard let c = Self.comfort[p.spec.group] else { continue }; let r = abs(x) / (c.knee * 1.25); if r > 1, r > worst?.1 ?? 0 { worst = (p, r) } }; return worst?.0
    }
}
