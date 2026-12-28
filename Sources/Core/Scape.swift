import CoreImage
import Foundation
import simd
import Vision

// MARK: 天空识别
extension Analysis {
    /// 用分割模型找天空。先在画面上方找平滑的取样点；雾里的山壁有竖向纹理，会被排除。返回 nil 表示模型不可用，返回全 0 表示没有天空
    func skyAI(_ img: CIImage, _ Y: [Float], _ U: [Float], _ V: [Float], _ per: [Float], _ w: Int, _ h: Int) -> [Float]? {
        guard Segmenter.ready else { return nil }; let n = w * h, k = Double(w) / size.width
        // 只看最细的纹理：云有大块明暗但没有细节，树叶、岩石、雾里的山壁都有
        let g1 = Analysis.box(Y, w, h, 1), tx = Analysis.box((0..<n).map { abs(Y[$0] - g1[$0]) }, w, h, max(4, w / 50))
        func pt(_ x: Int, _ y: Int) -> V2 { V2((Double(x) + 0.5) / k, (Double(h - 1 - y) + 0.5) / k) }
        struct C { var x: Int, y: Int, t: Float, Y: Float, u: Float }; var c: [C] = []
        for fy in [0.03, 0.08, 0.15] { for i in 0..<9 { let x = Int((0.05 + 0.9 * Double(i) / 8) * Double(w - 1)), y = Int(fy * Double(h - 1)), q = y * w + x; if per[q] < 0.2 { c.append(C(x: x, y: y, t: tx[q], Y: Y[q], u: U[q])) } } }
        Segmenter.dbg("天空候选 " + c.map { String(format: "%.4f/%.2f", $0.t, $0.Y) }.joined(separator: " "))
        let zero = [Float](repeating: 0, count: n), good = c.filter { $0.t < 0.0021 && $0.Y > 0.1 && $0.u > ($0.Y < 0.3 ? -0.03 : -0.12) } /* 暗的夜空不会是暖棕色，那多半是墙 */ .sorted { $0.t < $1.t }; guard good.count >= 2 else { return zero }
        // 横向铺开取三个平滑点；底部和纹理重的地方作为排除点
        var pos = [good[0]]; for g in good where pos.count < 3 && pos.allSatisfy({ abs($0.x - g.x) > w / 4 }) { pos.append(g) }
        var neg = [(0.2, 0.95), (0.8, 0.95), (0.5, 0.88)].map { pt(Int($0.0 * Double(w - 1)), Int($0.1 * Double(h - 1))) }
        if let r = (0..<11).map({ i -> Int in let x = Int((0.05 + 0.09 * Double(i)) * Double(w - 1)); return Int(0.55 * Double(h - 1)) * w + x }).max(by: { tx[$0] < tx[$1] }), tx[r] > 0.004 { neg.append(pt(r % w, r / w)) }
        guard let m = Segmenter.run(img, [Segmenter.Prompt(pos: pos.map { pt($0.x, $0.y) }, neg: neg, rect: CGRect(origin: .zero, size: size))], w, h).first ?? nil else { return nil }
        let area = m.reduce(0, +) / Float(n), low = (0..<w).filter { m[Int(0.93 * Double(h - 1)) * w + $0] > 0.5 }.count, rough = zip(m, tx).reduce(Float(0)) { $0 + ($1.0 > 0.5 ? $1.1 : 0) } / max(1, area * Float(n))
        Segmenter.dbg("天空 面积\(area) 触底\(low) 纹理\(rough)"); if area < 0.004 || low > w / 5 || rough > 0.0055 { return zero } // 一直延伸到画面底部的是墙面或背景布
        // 站姿全身照里“天空”一直到膝盖以下，多半是墙或背景布
        for b in bodies { let ks = ["kL", "kR"].compactMap { b[$0] }; if ks.count == 2, ks.allSatisfy({ q in let y = h - 1 - Int(q.y * k); guard y >= 0, y < h else { return false }; return (0..<w).filter { m[y * w + $0] > 0.5 }.count > w / 3 }) { return zero } }
        return skyEdge(joinHaze(m, Y, tx, w, h), Y, U, per, w, h)
    }
    /// 模型有时把云和下方的雾霭分成两块。逐列往下延伸，遇到山脊、楼顶、树梢就停；多数列都能延伸才算数
    func joinHaze(_ m: [Float], _ Y: [Float], _ tx: [Float], _ w: Int, _ h: Int) -> [Float] {
        let S = Analysis.box(Y, w, h, max(1, w / 400)), gap = max(2, h / 120); var o = m, ext = [Int](repeating: 0, count: w), low = [Int](repeating: -1, count: w), hard = [Bool](repeating: false, count: w)
        func edge(_ i: Int, _ q: Int) -> Bool { abs(S[q] - S[i]) > 0.05 }
        for x in 0..<w { guard var y = (0..<h).last(where: { m[$0 * w + x] > 0.5 }) else { continue }; low[x] = y; while y + gap < h - 1 { let i = y * w + x, q = (y + gap) * w + x; if tx[q] > 0.0021 || abs(S[q] - S[i]) > 0.022 { hard[x] = tx[q] > 0.0021 || edge(i, q); break }; y += 1 }; ext[x] = y - low[x] }
        guard ext.filter({ $0 > h / 40 }).count > w / 2 else { return m } // 只有零星几列能延伸，说明下面是山
        // 因为明暗渐变而提前停下的列，跟着左右邻列走
        let R = max(4, w / 14); var e2 = ext; for x in 0..<w where low[x] >= 0 && !hard[x] { let a = (max(0, x - R)...min(w - 1, x + R)).filter { low[$0] >= 0 }.map { low[$0] + ext[$0] }.sorted(); if let t = a.isEmpty ? nil : a[a.count * 3 / 4], t > low[x] + ext[x] { var y = low[x] + ext[x]; while y < t, tx[min(h - 1, y + gap) * w + x] <= 0.0021 { y += 1 }; e2[x] = y - low[x] } }
        // 停在有纹理的地方之后，再贴着剪影走完最后一小段
        for x in 0..<w where low[x] >= 0 && e2[x] > 0 { var y = low[x] + e2[x]; let y0 = S[max(0, y - gap) * w + x], end = min(h - 2, y + w / 28); while y < end, abs(Y[(y + 1) * w + x] - y0) < 0.045 { y += 1 }; for yy in low[x]...min(h - 1, y) { o[yy * w + x] = 1 } }
        return o
    }
    /// 模型给出的边界偏粗：在交界带里按亮度和颜色重新判定，树枝、山脊才不会带白边
    func skyEdge(_ m: [Float], _ Y: [Float], _ U: [Float], _ per: [Float], _ w: Int, _ h: Int) -> [Float] {
        let n = w * h, r = max(4, w / 55); var o = m; let hard = m.map { Float($0 > 0.5 ? 1 : 0) }, near = Analysis.box(hard, w, h, max(2, w / 160)), a = Analysis.box(hard, w, h, r)
        let core = (0..<n).map { near[$0] > 0.97 ? Float(1) : 0 }, land = (0..<n).map { near[$0] < 0.03 && per[$0] < 0.2 ? Float(1) : 0 }, wc = Analysis.box(core, w, h, r * 2), wl = Analysis.box(land, w, h, r * 2)
        let yc = Analysis.box((0..<n).map { core[$0] * Y[$0] }, w, h, r * 2), yl = Analysis.box((0..<n).map { land[$0] * Y[$0] }, w, h, r * 2), uc = Analysis.box((0..<n).map { core[$0] * U[$0] }, w, h, r * 2), ul = Analysis.box((0..<n).map { land[$0] * U[$0] }, w, h, r * 2)
        for i in 0..<n where near[i] > 0.03 && near[i] < 0.97 || (a[i] > 0.1 && a[i] < 0.98 && wc[i] > 0.1 && wl[i] > 0.1) {
            guard wc[i] > 0.02, wl[i] > 0.02 else { continue }; let dy = yc[i] / wc[i] - yl[i] / wl[i], du = uc[i] / wc[i] - ul[i] / wl[i], q = dy * dy + 4 * du * du; if q < 0.0025 { continue } // 两边几乎一样（雾里的山顶）就用模型的软边
            let v = ((Y[i] - yl[i] / wl[i]) * dy + 4 * (U[i] - ul[i] / wl[i]) * du) / q, t = min(1, max(0, (v - 0.35) / 0.45)), e = t * t * (3 - 2 * t), k = min(1, q / 0.02)
            o[i] = m[i] + (e - m[i]) * k * (near[i] > 0.03 && near[i] < 0.97 ? 1 : min(0.8, max(0, (a[i] - 0.1) * 5)))
        }
        for i in 0..<n { o[i] = min(1, max(0, o[i])) * (1 - min(1, per[i] * 1.4)) }; return o
    }
}

extension Analysis {
    /// 没有人，或者人在画面里很小，就按风景处理
    public var isLandscape: Bool {
        if !faces.isEmpty { return Double(faces.map { $0.fw }.max()!) < max(size.width, size.height) * 0.022 }
        if bodies.isEmpty && hands.isEmpty { return true } // 花、雕像有时会被当成人的轮廓
        guard mw > 0 else { return true }; return Double(person.reduce(0) { $0 + ($1 > 128 ? 1 : 0) }) < Double(mw * mh) * 0.035
    }
    func saliency() -> CIImage? {
        guard let b = base, let cg = GPU.ctx.createCGImage(b, from: b.extent, format: .RGBA8, colorSpace: GPU.srgb) else { return nil }; let r = VNGenerateAttentionBasedSaliencyImageRequest(); try? VNImageRequestHandler(cgImage: cg).perform([r])
        guard let p = r.results?.first?.pixelBuffer else { return nil }; let i = CIImage(cvPixelBuffer: p, options: [.colorSpace: NSNull()]), W = 96.0, H = 96.0, f = i.fit(CGSize(width: W, height: H)); return GPU.bake(f.blur(5), CGRect(x: 0, y: 0, width: W, height: H), linear: false)
    }
}
extension Analysis {
    /// 天空下沿的大致高度（0 = 底，1 = 顶），渐变压暗从这里开始
    func measureSkyline(_ sky: [Float], _ w: Int, _ h: Int) -> Double { var a: [Int] = []; for x in stride(from: 0, to: w, by: 4) { if let y = (0..<h).last(where: { sky[$0 * w + x] > 0.5 }) { a.append(y) } }; a.sort(); return a.isEmpty ? 0.5 : min(0.9, 1 - Double(a[a.count * 3 / 4]) / Double(h)) }
}
extension Photo {
    /// 视线热区的重心
    func center(_ i: CIImage) -> Pt { let px = GPU.rgba8(i.fit(CGSize(width: 48, height: 48)), 48, 48, space: nil); var s = 0.0, X = 0.0, Y = 0.0; for y in 0..<48 { for x in 0..<48 { let v = pow(Double(px[(y * 48 + x) * 4]) / 255, 3); s += v; X += v * Double(x); Y += v * Double(y) } }; return s > 0 ? Pt((X / s + 0.5) / 48, 1 - (Y / s + 0.5) / 48) : Pt(0.5, 0.45) }
}
// MARK: 三原色、去雾、造光
extension Engine {
    /// 三原色校准：移动红、绿、蓝三个原色的色相与纯度，白色和灰色保持不变
    static func primaries(_ e: Edit) -> [SIMD3<Double>]? {
        guard e.used(.calRH, .calRS, .calGH, .calGS, .calBH, .calBS) else { return nil }
        let L = SIMD3(0.2289, 0.6917, 0.0793); func col(_ i: Int, _ up: Int, _ dn: Int, _ h: Double, _ s: Double) -> SIMD3<Double> {
            var c = SIMD3<Double>.zero; c[i] = 1; c[h > 0 ? up : dn] += abs(h) * 0.28; let y = (c * L).sum(); c = SIMD3(repeating: y) + (c - SIMD3(repeating: y)) * (1 + s * (s > 0 ? 0.32 : 0.75)); return c }
        // 右移：红→橙，绿→青，蓝→紫；左移：红→品红，绿→黄，蓝→青
        let r = col(0, 1, 2, e[.calRH] / 100, e[.calRS] / 100), g = col(1, 2, 0, e[.calGH] / 100, e[.calGS] / 100), b = col(2, 0, 1, e[.calBH] / 100, e[.calBS] / 100)
        let k = simd_double3x3(r, g, b).inverse * SIMD3(1, 1, 1); return [r * k.x, g * k.y, b * k.z]
    }
    func primaries(_ b: CIImage, _ e: Edit) -> CIImage {
        var o = b; if let m = Engine.primaries(e) { o = o.applyingFilter("CIColorMatrix", parameters: ["inputRVector": Kernels.f4(m[0].x, m[1].x, m[2].x), "inputGVector": Kernels.f4(m[0].y, m[1].y, m[2].y), "inputBVector": Kernels.f4(m[0].z, m[1].z, m[2].z)]) }
        if e[.calShadow] != 0 { o = Kernels.run("shTint", b.extent, [(o, .same)], [e[.calShadow] / 100]) }; return o
    }
    /// 雾光的亮度：取画面里最“雾”的部分
    func airLight(_ b: CIImage, _ e: Edit, _ ext: CGRect) -> Double {
        var h = Hasher(); for p in Spec.keys(.tone) + Spec.keys(.presence) { h.combine(e.v[p]) }; h.combine(e.lensCorrection); h.combine(e.bgMode); h.combine(e.bgImage); let k = h.finalize(); if let c = airCache, c.0 == k { return c.1 }
        let s = 160 / max(ext.width, ext.height), w = max(8, Int(ext.width * s)), hh = max(8, Int(ext.height * s)); let px = GPU.rgba8(b.clampedToExtent().transformed(by: CGAffineTransform(scaleX: Double(w) / ext.width, y: Double(hh) / ext.height), highQualityDownsample: true).cropped(to: CGRect(x: 0, y: 0, width: w, height: hh)), w, hh)
        let a = (0..<w * hh).map { min(px[$0 * 4], px[$0 * 4 + 1], px[$0 * 4 + 2]) }.sorted(), v = min(0.98, max(0.55, Double(a[a.count * 93 / 100]) / 255 + 0.02)); airCache = (k, v); return v
    }
    /// 整幅画面的雾色：最“雾”的那部分像素的平均颜色（明度归一）
    func hazeColor(_ sm: CIImage, _ la: Double, _ se: CGRect) -> CIVector {
        if let c = hazeCache, c.0 == airCache?.0 ?? 0 { return c.1 }; let px = GPU.rgba8(sm, Int(se.width), Int(se.height)); var s = SIMD3<Double>.zero, n = 0.0
        for i in 0..<px.count / 4 { let c = SIMD3(Double(px[i * 4]), Double(px[i * 4 + 1]), Double(px[i * 4 + 2])) / 255, w = pow(min(1, c.min() / la), 8) * (c.max() > 0.97 ? 0.15 : 1); s += c * w; n += w }
        s /= max(n, 1e-6); s /= max(0.01, (s * SIMD3(0.2289, 0.6917, 0.0793)).sum()); let v = CIVector(x: s.x, y: s.y, z: s.z); hazeCache = (airCache?.0 ?? 0, v); return v
    }
    /// 把小图上的数值图按照片边缘还原到原尺寸
    static func guide(_ p: CIImage, _ small: CIImage, _ full: CIImage, _ r: Double, _ eps: Double, _ lo: Double = 0, _ hi: Double = 1) -> CIImage {
        let e = small.extent, m = Kernels.run("gpA", e, [(small, .same), (p, .same)]).blur(r), q = Kernels.run("gpB", e, [(small, .same)], [0.0]).blur(r)
        let ab = GPU.bake(Kernels.run("gpC", e, [(m, .same), (q, .same)], [CIVector(x: eps, y: 0)]).blur(r * 0.7), e, linear: false); return Kernels.run("gpD", full.extent, [(ab.fit(full.extent.size), .same), (full, .same)], [CIVector(x: lo, y: hi)])
    }
    func scape(_ b: inout CIImage, _ e: Edit, _ m1: CIImage, _ m2: CIImage, _ ext: CGRect, _ long: Double, fix: (CIImage) -> CIImage) {
        let hz = e.used(.dehaze, .farClear, .hazeTone), sc = e.used(.relief, .nearPop, .skyDark, .cloud, .skyBlue, .greenVivid, .greenTone), su = e.used(.sun, .focus); guard hz || sc || su else { return }
        let la = airLight(b, e, ext), k = min(1, 288 / long), se = CGRect(x: 0, y: 0, width: max(8, (ext.width * k).rounded()), height: max(8, (ext.height * k).rounded()))
        let sm = GPU.bake(b.clampedToExtent().transformed(by: CGAffineTransform(scaleX: se.width / ext.width, y: se.height / ext.height), highQualityDownsample: true).cropped(to: se), se)
        let hs = GPU.bake(Kernels.run("hzN", se, [(Kernels.run("hzA", se, [(sm, .same)], [la, 1.0]).blur(18), .same), (Kernels.run("hzB", se, [(sm, .same)], [CIVector(x: la, y: 1)]).blur(18), .same)], [hazeColor(sm, la, se)]), se), H = hs.fit(ext.size)
        // 一小片区域里最暗的点决定雾有多浓：近处的岩石总有深色缝隙，浓雾里没有
        let ds = GPU.bake(Kernels.run("hzD", se, [(sm, .same), (hs, .same)], [la]).clampedToExtent().applyingFilter("CIMorphologyMinimum", parameters: [kCIInputRadiusKey: 3.0]).cropped(to: se), se, linear: false), dk = Engine.guide(ds, sm, b, 12, 0.0006)
        if hz { b = autoreleasepool { fix(Kernels.run("hazeK", ext, [(b, .same), (dk, .same), (H, .same), (m1, .same), (m2, .same)], [Kernels.f4(e[.dehaze] / 100, e[.farClear] / 100, e[.hazeTone] / 100), la])) } }
        if sc { b = autoreleasepool { let g = Kernels.gamma(b); return fix(Kernels.run("scapeK", ext, [(b, .same), (g.blur(long * 0.0013), .same), (Kernels.guided(g, long * 0.006, 0.006), .same), (Kernels.guided(g, long * 0.032, 0.03), .same), (dk, .same), (m1, .same), (m2, .same)], [Kernels.f4(e[.relief] / 100, e[.nearPop] / 100), Kernels.f4(e[.skyDark] / 100, e[.cloud] / 100, e[.skyBlue] / 100, photo.an.skyline), Kernels.f4(e[.greenVivid] / 100, e[.greenTone] / 100), ext.height])) } }
        if su { let g = Kernels.gamma(b), n = GPU.bake(Kernels.run("sunN", se, [(Kernels.guided(Kernels.gamma(sm), 5, 0.004), .grow(12))], [CIVector(x: e[.sunX] / 100, y: 5)]).blur(1.5), se, linear: false), sz = CIVector(x: ext.width, y: ext.height)
            let sal = e[.focus] > 0 ? Engine.guide(subject(e, se), sm, b, 16, 0.01) : CIImage(color: CIColor(red: 0.4, green: 0.4, blue: 0.4)).cropped(to: ext)
            b = fix(Kernels.run("sunK", ext, [(b, .same), (Kernels.guided(g, long * 0.008, 0.006), .same), (Kernels.guided(g, long * 0.045, 0.05), .same), (Engine.guide(n, sm, b, 8, 0.002), .same), (dk, .same), (sal, .same), (m1, .same), (m2, .same)], [Kernels.f4(e[.sun] / 100, e[.sunX] / 100, e[.sunWarm] / 100, e[.focus] / 100), sz])) }
    }
    /// 主体位置图：用户点过就以点为中心，否则用视线热区
    func subject(_ e: Edit, _ se: CGRect) -> CIImage {
        var c = e.focusAt ?? Pt(0.5, 0.45); let sal = photo.saliency; if e.focusAt == nil, let q = photo.salCenter { c = q }
        let L = max(se.width, se.height), g = CIFilter(name: "CIRadialGradient", parameters: ["inputCenter": CIVector(x: c.x * se.width, y: c.y * se.height), "inputRadius0": L * 0.06, "inputRadius1": L * 0.5, "inputColor0": CIColor.white, "inputColor1": CIColor.black])!.outputImage!.cropped(to: se)
        guard e.focusAt == nil, let sal else { return GPU.bake(g, se, linear: false) }; return GPU.bake(Kernels.run("mixK", se, [(g, .same), (sal.fit(se.size), .same)], [0.6]), se, linear: false)
    }
    func defringe(_ b: CIImage, _ e: Edit, _ long: Double) -> CIImage { e[.defringe] > 0 ? Kernels.run("fringeK", b.extent, [(b, .same), (b.blur(max(0.6, long * 0.0003)), .same), (b.blur(max(2, long * 0.0014)), .same)], [e[.defringe] / 100]) : b }
}

// MARK: 自动白平衡与一键风景
extension Engine {
    /// 自动白平衡：在接近中性的像素里找最集中的一簇当作灰色。不把天空、植被、皮肤当灰；日出日落和蓝调时刻只做部分校正
    /// 返回：需要的色温、色调，以及可信度 0~1
    public func whiteBalance() -> (temp: Double, tint: Double, trust: Double)? {
        canopy = false
        let s = photo.src, sc = min(1, 360 / max(s.size.width, s.size.height)), w = max(8, Int(s.size.width * sc)), h = max(8, Int(s.size.height * sc)), z = CGSize(width: w, height: h), box = CGRect(origin: .zero, size: z)
        func grab(_ t: Double, _ i: Double) -> [Float] { var q = Edit(); q[.temp] = t; q[.tint] = i; var f = [Float](repeating: 0, count: w * h * 4); GPU.ctx.render(s.image(s.key(q, scale: sc)).fit(z), toBitmap: &f, rowBytes: w * 16, bounds: box, format: .RGBAf, colorSpace: GPU.work); return f }
        let f = grab(0, 0), m1 = GPU.rgba8(photo.an.m1.fit(z), w, h, space: nil), m2 = GPU.rgba8(photo.an.m2.fit(z), w, h, space: nil)
        struct S { var x: Double, y: Double, w: Double }; var a: [S] = [], sk: [(Double, Double)] = [], raw: [(Double, Double, Double)] = [], blue = 0.0, skyN = 0.0, vivid = 0.0, seen = 0.0
        for i in 0..<w * h { let r = Double(f[i * 4]), g = Double(f[i * 4 + 1]), b = Double(f[i * 4 + 2]), hi = max(r, g, b), lo = min(r, g, b), Y = 0.2289 * r + 0.6917 * g + 0.0793 * b; guard lo > 0.004, hi < (s.isRaw ? 1.6 : 0.93), Y > 0.012 else { continue }
            let x = log2(r / g), y = log2(b / g); if m1[i * 4 + 1] > 220, Y > 0.08 { sk.append((x, y)) }; let sky = Double(m2[i * 4 + 1]) / 255, skin = Double(m1[i * 4 + 1]) / 255, green = max(0, min(1, (g / max(r, b) - 1.04) / 0.12)); seen += 1; if sky > 0.5 { skyN += 1; if y > 0.25, x < -0.1 { blue += 1 } } else if hypot(x, y) > 1.0, y > 0.3 || x > 0.5 { vivid += 1 }; if x * x + y * y > 1.7 { continue }
            let grass = x > -0.12 && x < 0.3 && y < -0.42 ? min(1, (-0.42 - y) / 0.25) : 0 // 发黄的草地
            var k = pow(Y, 0.45) * (1 - 0.95 * skin) * (1 - 0.9 * green) * (1 - 0.92 * grass); let ch = hypot(x, y); if sky > 0.5, ch < 0.3, Y > 0.3 { k *= 1.4 } else { k *= 1 - 0.8 * sky }; if x < -0.3, y > -0.3 { k *= 0.12 } /* 湖水、海水的青绿色 */; raw.append((ch, x, y)); a.append(S(x: x, y: y, w: k)) } // 蓝天当灰会把整张照片调黄
        guard a.count > w * h / 40 else { return nil }
        // 沿“日光色轨迹”（偏黄—偏蓝）放宽，垂直方向（偏绿—偏品红）收紧，逐步收拢到最密的一簇
        if photo.an.faces.isEmpty { let leaf = raw.filter { $0.1 < -0.05 && $0.2 < 0.12 }.count; if Double(leaf) > Double(raw.count) * 0.62 { // 林荫里光线被树叶染绿：取颜色最淡的那部分（石阶、树干、路面）当参考，只校正一部分
            let m = raw.sorted { $0.0 < $1.0 }[raw.count / 10 ..< raw.count * 45 / 100], n = Double(m.count); let gx = m.reduce(0) { $0 + $1.1 } / n, gy = m.reduce(0) { $0 + $1.2 } / n, cast = -(gx + gy) / 2; if cast > 0.03 { let r = solve(gx * 0.7, gy * 0.35, f, grab, w, h); canopy = true; return (max(-8, min(14, r.0)), max(0, min(38, r.1)), 1) } } }
        let W = a.reduce(0) { $0 + $1.w }; var cx = a.reduce(0) { $0 + $1.x * $1.w } / W * 0.5, cy = a.reduce(0) { $0 + $1.y * $1.w } / W * 0.5, mass = 0.0
        for sg in [0.55, 0.4, 0.3, 0.24, 0.2, 0.2, 0.2] { var sw = 0.0, sx = 0.0, sy = 0.0; for p in a { let u = (p.x - cx) - (p.y - cy), v = (p.x - cx) + (p.y - cy), q = p.w * exp(-(u * u / (4 * sg * sg) + v * v / (1.1 * sg * sg)) / 2); sw += q; sx += q * p.x; sy += q * p.y }; guard sw > 0 else { return nil }; cx = sx / sw; cy = sy / sw; mass = sw / W }
        var share = 1.0
        // 有人脸时看肤色：已经正常就不往外推，偏得多才校正
        if !photo.an.faces.isEmpty, sk.count > 25 { let mx = sk.map { $0.0 }.sorted()[sk.count / 2], my = sk.map { $0.1 }.sorted()[sk.count / 2], ok = (x: 0.62, y: -0.42), d0 = hypot((mx - ok.x) / 0.22, (my - ok.y) / 0.24); var best = 0.0, bd = d0
            Segmenter.dbg("肤色 \(mx) \(my) 灰簇 \(cx) \(cy)"); for j in 1...20 { let q = Double(j) / 20, d = hypot((mx - cx * q - ok.x) / 0.22, (my - cy * q - ok.y) / 0.24); if d < max(bd, 0.75) { best = q; bd = min(bd, d) } }; share = best }
        let (t, i) = solve(cx, cy, f, grab, w, h)
        let lim = photo.an.faces.isEmpty ? 14.0 : 30.0; // 风景里很少有很重的绿—品红偏色，大多是误判
        if photo.an.faces.isEmpty { let bs = skyN > seen * 0.05 ? blue / skyN : 0, leaf = Double(raw.filter { $0.1 < -0.05 && $0.2 < 0.12 }.count) / Double(max(1, raw.count)), v = vivid / max(1, seen); Segmenter.dbg(String(format: "白平衡 蓝天 %.2f 树叶 %.2f 彩灯 %.2f 色温 %.0f", bs, leaf, v, t))
            // 天空已经是蓝的、满眼绿叶时，地面的暖色是阳光，不是偏色：基本不往冷调。彩灯多的夜景只轻轻动一点
            let floor = -70 + 66 * max(min(1, bs / 0.4), min(1, max(0, leaf - 0.2) / 0.25)), calm = 1 - 0.75 * max(0, min(1, (v - 0.12) / 0.2)); return (max(floor, t) * calm, max(-lim, min(lim, i)) * calm, max(0, min(1, (mass - 0.12) / 0.3))) }
        return (t * share, max(-lim, min(lim, i * share)), max(0, min(1, (mass - 0.12) / 0.3)))
    }
    /// 解出让颜色 (cx, cy) 变成中性灰的色温和色调
    private func solve(_ cx: Double, _ cy: Double, _ f: [Float], _ grab: (Double, Double) -> [Float], _ w: Int, _ h: Int) -> (Double, Double) {
        let s = photo.src
        func res(_ t: Double, _ i: Double) -> SIMD2<Double> {
            if !s.isRaw { let k = Engine.wb(t / 100, i / 100); return SIMD2(cx + log2(k.0 / k.1), cy + log2(k.2 / k.1)) }
            let g = grab(t, i); var d = SIMD2<Double>.zero, n = 0.0; for j in stride(from: 0, to: w * h, by: 3) { let r0 = Double(f[j * 4]), g0 = Double(f[j * 4 + 1]), b0 = Double(f[j * 4 + 2]); guard min(r0, g0, b0) > 0.004, max(r0, g0, b0) < 0.9 else { continue }; let x = log2(r0 / g0) - cx, y = log2(b0 / g0) - cy; if x * x + y * y > 0.05 { continue }
                let r = max(1e-5, Double(g[j * 4])), gg = max(1e-5, Double(g[j * 4 + 1])), b = max(1e-5, Double(g[j * 4 + 2])); d += SIMD2(log2(r / gg), log2(b / gg)); n += 1 }; return n > 0 ? d / n : .zero }
        var t = 0.0, i = 0.0; for _ in 0..<5 { let r = res(t, i); if abs(r.x) + abs(r.y) < 0.008 { break }; let e = 5.0, A = (res(t + e, i) - r) / e, B = (res(t, i + e) - r) / e, d = A.x * B.y - B.x * A.y; guard abs(d) > 1e-9 else { break }; t = max(-70, min(70, t - (r.x * B.y - B.x * r.y) / d)); i = max(-45, min(45, i - (A.x * r.y - r.x * A.y) / d)) }
        return (t, i)
    }
    /// 写入参数。gentle：只校正一部分，保留现场的光线气氛
    @discardableResult public func autoWhite(_ e: inout Edit, gentle: Bool = false) -> Bool {
        guard let w = whiteBalance() else { return false }; var k = gentle ? 0.55 : 0.85; let glow = goldenHour(); if glow > 0, w.temp < 0 { k *= 1 - 0.92 * glow } // 暖光是日出日落的气氛，不能洗掉
        k *= 0.5 + 0.5 * w.trust; if canopy { k = 0.9 }; e[.temp] = (w.temp * k).rounded(); e[.tint] = (w.tint * k * 0.9).rounded(); return true
    }
    /// 天空带有明显的橙红色时，多半是日出日落
    public func goldenHour() -> Double {
        let n = 64, an = photo.an, src = photo.src, sc = min(1, 256 / max(src.size.width, src.size.height)), z = CGSize(width: n, height: n), a = GPU.rgba8(src.image(src.key(Edit(), scale: sc)).fit(z), n, n), m = GPU.rgba8(an.m2.fit(z), n, n, space: nil); var c = 0.0, k = 0.0
        for i in 0..<n * n where m[i * 4 + 1] > 150 { k += 1; let r = Double(a[i * 4]), b = Double(a[i * 4 + 2]); if r > b * 1.22, r > 90 { c += 1 } }; return k < 120 ? 0 : min(1, max(0, (c / k - 0.12) / 0.3))
    }
    public struct SceneReport: Sendable { public var haze = 0.0, sky = 0.0, skyBright = 0.0, green = 0.0, contrast = 0.0, mid = 0.0, blue = 0.0, skySat = 0.0, mood = 0.0 }
    /// 风景照的现状：雾的浓度、天空占比与亮度、植被占比、明暗跨度、远处偏蓝程度
    public func scene() -> SceneReport {
        let n = 96, an = photo.an, src = photo.src, sc = min(1, 360 / max(src.size.width, src.size.height)), z = CGSize(width: n, height: n), ext = CGRect(x: 0, y: 0, width: (src.size.width * sc).rounded(), height: (src.size.height * sc).rounded())
        let a = GPU.rgba8(tone(src.image(src.key(Edit(), scale: sc)), Edit(), ext, raw: src.isRaw).fit(z), n, n), m = GPU.rgba8(an.m2.fit(z), n, n, space: nil), p = GPU.rgba8(an.m1.fit(z), n, n, space: nil); var r = SceneReport(), land = 0.0, hz = 0.0, gr = 0.0, sk = 0.0, sb = 0.0, ss = 0.0, bl = 0.0, far = 0.0; var Y: [Double] = []
        for y in 0..<n { for x in 0..<n { let i = y * n + x; func v(_ j: Int, _ c: Int) -> Double { Double(a[j * 4 + c]) / 255 }; let c = SIMD3(v(i, 0), v(i, 1), v(i, 2)), l = 0.2126 * c.x + 0.7152 * c.y + 0.0722 * c.z
            if m[i * 4 + 1] > 128 { sk += 1; sb += l; ss += max(0, c.z - c.x); continue }; if p[i * 4] > 128 { continue }; land += 1; Y.append(l)
            var d = 1.0, u = 0.0; for yy in max(0, y - 2)...min(n - 1, y + 2) { for xx in max(0, x - 2)...min(n - 1, x + 2) { let j = yy * n + xx; d = min(d, v(j, 0), v(j, 1), v(j, 2)); u = max(u, v(j, 1)) } }; hz += max(0, min(1, (d - 0.12) / 0.38)) * (1 - max(0, min(1, (u - d - 0.2) / 0.3))) /* 白墙、亮岩石反差大，不是雾 */; if d > 0.25 { far += 1; bl += c.z - c.x }
            if c.y > c.x * 1.03, c.y > c.z * 1.05 { gr += 1 } } }
        let N = Double(n * n); r.sky = sk / N; r.skyBright = sk > 0 ? sb / sk : 0; r.haze = hz / max(1, land); r.green = gr / max(1, land); r.blue = far > 0 ? bl / far : 0; Y.sort(); if Y.count > 20 { r.contrast = Y[Y.count * 95 / 100] - Y[Y.count * 5 / 100]; r.mid = Y[Y.count / 2] }; r.skySat = sk > 0 ? ss / sk : 0
        // 黄昏、夜景、剪影：天空本来就不亮，地面更暗。提亮要克制，否则气氛就没了
        func ramp(_ x: Double, _ a: Double, _ b: Double) -> Double { let t = max(0, min(1, (x - a) / (b - a))); return t * t * (3 - 2 * t) }; let dark = 1 - ramp(r.mid, 0.2, 0.36)
        r.mood = max(goldenHour() * 0.9 * max(0.4, dark), r.sky > 0.08 ? (1 - ramp(r.skyBright, 0.45, 0.7)) * dark : 0, (1 - ramp(r.mid, 0.05, 0.13)) * 0.8); return r
    }
    /// 一键风景：先还原颜色和通透，再塑造光影。力度由这张照片的情况决定
    public func smartScape(_ e: inout Edit) {
        let r = scene(); func amt(_ x: Double, _ lo: Double, _ hi: Double, _ a: Double, _ b: Double) -> Double { (a + (b - a) * max(0, min(1, (x - lo) / (hi - lo)))).rounded() }
        if e[.temp] == 0, e[.tint] == 0 { autoWhite(&e, gentle: true) }
        // 通透：雾越重力度越大；整体去雾只用一点，主要处理远景，留住空气感
        e[.farClear] = amt(r.haze, 0.08, 0.6, 12, 68); e[.dehaze] = amt(r.haze, 0.15, 0.65, 4, 26); e[.relief] = amt(r.haze, 0.05, 0.6, 26, 48); e[.nearPop] = 28
        // 去雾会让画面变暗，之后再定曝光和黑白场
        for p in [P.exposure, .highlights, .shadows, .whites, .blacks, .contrast] { e[p] = 0 }
        func stat() -> (lo: Double, mid: Double, hi: Double, p5: Double) { var q = e; q.crop = Crop(); q[.sun] = 0; q[.focus] = 0; let s = photo.src.size, k = min(1, 360 / max(s.width, s.height)), i = render(q, scale: k, cache: false, crop: false), w = Int(i.extent.width), h = Int(i.extent.height), px = GPU.rgba8(i, w, h), m = GPU.rgba8(photo.an.m2.fit(i.extent.size), w, h, space: nil); var a: [Double] = [], all: [Double] = []
            for j in 0..<w * h { let l = (Double(px[j * 4]) * 0.2126 + Double(px[j * 4 + 1]) * 0.7152 + Double(px[j * 4 + 2]) * 0.0722) / 255; all.append(l); if m[j * 4 + 1] < 100 { a.append(l) } }; a.sort(); all.sort(); let b = a.count > w * h / 12 ? a : all; return (all[all.count * 4 / 1000], b[b.count / 2], all[all.count * 995 / 1000], b[b.count / 20]) }
        for _ in 0..<2 { let a = stat(), goal = max(0.38 - 0.16 * r.mood, a.mid > 0.46 ? 0.46 + (a.mid - 0.46) * 0.4 : a.mid); e[.exposure] = (max(-0.8, min(0.9 - 0.55 * r.mood, e[.exposure] + 2.2 * log2(goal / max(0.05, a.mid)) * 0.7)) * 100).rounded() / 100 }
        if r.sky > 0.04 { let veil = max(0, min(1, (r.skyBright - 0.7) / 0.2)); e[.highlights] = -amt(r.skyBright + max(0, e[.exposure]) * 0.12, 0.6, 0.95, 10, 30); e[.skyDark] = ((22 - 11 * veil) * (1 - r.mood * 0.8)).rounded(); e[.cloud] = 34; e[.skyBlue] = (26 * max(0, min(1, 1 - (r.skySat - e[.temp] * 0.006) / 0.2)) * (1 - r.mood)).rounded() /* 阴天、雾天的天空少压，不然会发灰发闷 */ } else { let a = stat(); e[.highlights] = -max(0, min(40, (a.hi - 0.93) * 500)).rounded() }
        // 地面很暗时提曝光不能把天空推成死白：少提一点，差的部分交给阴影和暗部
        if r.sky > 0.04, e[.exposure] > 0.1 { let b0 = burnt(Edit(), sky: true); var n = 0; while e[.exposure] > 0.05, n < 7, burnt(e, sky: true) > b0 + 0.04 { e[.exposure] = (e[.exposure] * 0.78 * 100).rounded() / 100; n += 1 } }
        var a = stat(); e[.shadows] = max(0, min(34 - 16 * r.mood, (0.12 - a.p5) * 320)).rounded(); a = stat(); e[.blacks] = max(-18, min(6, (0.02 - a.lo) * 220)).rounded(); e[.whites] = max(-10, min(22, (0.95 - a.hi) * 110)).rounded(); e[.contrast] = amt(r.contrast, 0.62, 0.32, 2, 16)
        // 光影：顺着来光方向
        e[.sunX] = (sunSide() * 100).rounded(); e[.sun] = 42; e[.sunWarm] = 34; e[.focus] = 26
        e[.vibrance] = (12 * max(0.25, 1 - r.skySat / 0.4)).rounded(); if r.green > 0.12 { e[.greenVivid] = 12; e[.greenTone] = 8 }; e[.sharpen] = max(e[.sharpen], 28); e[.sharpenMask] = max(e[.sharpenMask], 30); e[.defringe] = 40
    }
    /// 来光在左还是右：比较坡面左右两侧的明暗；分不清时看天空哪边更亮
    func sunSide() -> Double {
        let n = 128, src = photo.src, sc = min(1, 512 / max(src.size.width, src.size.height)), z = CGSize(width: n, height: n), a = GPU.rgba8(src.image(src.key(Edit(), scale: sc)).fit(z), n, n), m = GPU.rgba8(photo.an.m2.fit(z), n, n, space: nil); let Y = (0..<n * n).map { (Float(a[$0 * 4]) * 0.3 + Float(a[$0 * 4 + 1]) * 0.6 + Float(a[$0 * 4 + 2]) * 0.1) / 255 }, b = Analysis.box(Y, n, n, 4)
        var L = 0.0, R = 0.0, sl = 0.0, sr = 0.0, cl = 1.0, cr = 1.0; for y in 0..<n { for x in 6..<n - 6 { let i = y * n + x; if m[i * 4 + 1] > 128 { if x < n / 2 { sl += Double(Y[i]); cl += 1 } else { sr += Double(Y[i]); cr += 1 }; continue }; let d = Double(b[i - 5] - b[i + 5]); if d > 0.02 { L += d } else if d < -0.02 { R -= d } } }
        var v = (R - L) / max(1e-3, L + R) * 1.6; if cl + cr > Double(n * n) / 20 { v += max(-0.5, min(0.5, (sr / cr - sl / cl) * 4)) }; return max(-0.85, min(0.85, abs(v) < 0.25 ? (v < 0 ? -0.5 : 0.5) : v))
    }
}

// MARK: 传感器污点
extension Engine {
    /// 在天空、云雾等平滑区域里找小而圆的暗点。坐标归一化，半径相对长边
    public func dustSpots() -> [(p: Pt, r: Double)] {
        var o = dust(4096, 1); for q in dust(1024, 1) where !o.contains(where: { hypot($0.p.x - q.p.x, $0.p.y - q.p.y) < max($0.r, q.r) }) { o.append(q) }; return Array(o.prefix(60)) // 小灰尘和大块污渍分两种尺寸找
    }
    private func dust(_ res: Double, _ unit: Double) -> [(p: Pt, r: Double)] {
        let s = photo.src, long = max(s.size.width, s.size.height), sc = min(1, res / long), w = Int(s.size.width * sc), h = Int(s.size.height * sc), n = w * h, box = CGRect(x: 0, y: 0, width: w, height: h)
        let g = Kernels.gamma(s.image(s.key(Edit(), scale: sc))), k = Double(max(w, h)) / res * unit
        // 暗点图：周围平均减去小范围平均；粗糙图：稍大范围里的起伏
        let o = Kernels.run("dustK", box, [(g.blur(2.2 * k), .same), (g.blur(9 * k), .same), (g.blur(26 * k), .same)]); var px = [Float](repeating: 0, count: n * 4); GPU.ctx.render(o, toBitmap: &px, rowBytes: w * 16, bounds: box, format: .RGBAf, colorSpace: nil)
        var d = [Float](repeating: 0, count: n), ro = d, Y = d; for i in 0..<n { d[i] = px[i * 4]; ro[i] = abs(px[i * 4 + 1]); Y[i] = px[i * 4 + 2] }; let R = max(6, Int(30 * k)), rough = Analysis.box(ro, w, h, R), ad = Analysis.box(d.map { abs($0) }, w, h, R), m1 = GPU.rgba8(photo.an.m1.fit(CGSize(width: w, height: h)), w, h, space: nil)
        var out: [(Pt, Double, Float)] = []; let m = max(8, Int(12 * k)); var used = [Bool](repeating: false, count: n)
        for y in stride(from: m, to: h - m, by: 1) { for x in m..<w - m { let i = y * w + x, v = d[i]; guard v > 0.0045, !used[i], m1[i * 4] < 40 else { continue }; let onSky = v > (res < 2000 ? 0.0055 : 0.0045) && Y[i] > 0.25 && rough[i] < 0.004 && ad[i] < 0.0021 && v > ad[i] * 4.5, onDark = res < 2000 && v > 0.02 && Y[i] > 0.08 && rough[i] < 0.0065 && ad[i] < 0.006 && v > ad[i] * 9 /* 深色山体、水面上特别显眼的 */; guard onSky || onDark else { continue }
            var top = true; for (a, b) in [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (-1, -1), (1, -1), (-1, 1)] where d[i + a + b * w] > v { top = false }; if !top { continue }
            // 圆形检查：半高处各方向的距离要接近，排除电线、树枝、飞鸟
            var rs: [Double] = []; for t in 0..<12 { let a = Double(t) * .pi / 6; var q = 1.0; while q < 26 * k { let X = x + Int((cos(a) * q).rounded()), Z = y + Int((sin(a) * q).rounded()); if X < 0 || Z < 0 || X >= w || Z >= h || d[Z * w + X] < v * 0.45 { break }; q += 0.5 }; rs.append(q) }
            rs.sort(); guard rs[11] < 25 * k, rs[11] / rs[1] < 2.1 else { continue }; let r = rs[8]; for b in -Int(r * 3)...Int(r * 3) { for a in -Int(r * 3)...Int(r * 3) { let X = x + a, Z = y + b; if X >= 0, Z >= 0, X < w, Z < h { used[Z * w + X] = true } } }
            out.append((Pt((Double(x) + 0.5) / Double(w), 1 - (Double(y) + 0.5) / Double(h)), (r * 1.9 + 3 * k) / Double(max(w, h)), v / max(ad[i], 1e-4))) } }
        return out.sorted { $0.2 > $1.2 }.prefix(40).map { ($0.0, $0.1) }
    }
}

extension Engine {
    /// 风景照的建议
    func scapeTips() -> [Suggestion] {
        var o: [Suggestion] = []; let r = scene(); func amt(_ x: Double, _ lo: Double, _ hi: Double, _ a: Double, _ b: Double) -> Double { (a + (b - a) * max(0, min(1, (x - lo) / (hi - lo)))).rounded() }
        if let a = horizon(), abs(a) > 0.6, abs(a) < 7 { o.append(Suggestion(id: "level", icon: "level", title: "画面歪了 \(String(format: "%.1f", abs(a)))°", why: "按地平线或建筑自动扶正", action: "拉直", angle: (a * 10).rounded() / 10)) }
        if r.haze > 0.22 { o.append(Suggestion(id: "haze", icon: "aqi.medium", title: r.haze > 0.42 ? "雾比较重，远处发灰" : "远处有些发灰", why: "去雾并还原颜色，不会越去越蓝", action: "变通透", set: [.farClear: amt(r.haze, 0.2, 0.6, 35, 72), .dehaze: amt(r.haze, 0.2, 0.65, 8, 24), .relief: amt(r.haze, 0.2, 0.6, 25, 45)])) }
        var w = Edit(); if autoWhite(&w), abs(w[.temp]) > 9 || abs(w[.tint]) > 9 { o.append(Suggestion(id: "wb", icon: "thermometer.medium", title: abs(w[.temp]) >= abs(w[.tint]) ? (w[.temp] > 0 ? "颜色偏蓝" : "颜色偏黄") : (w[.tint] > 0 ? "颜色偏绿" : "颜色偏紫"), why: "自动白平衡，还原景物本来的颜色", action: "校正", set: [.temp: w[.temp], .tint: w[.tint]].filter { $0.value != 0 })) }
        let d = dustSpots(); if !d.isEmpty { o.append(Suggestion(id: "dust", icon: "circle.dotted", title: "发现 \(d.count) 个小黑点", why: "传感器灰尘，或远处的飞虫、飞鸟", action: "去除", dust: d.map { Stroke(pts: [$0.p], radius: $0.r) })) }
        if r.sky > 0.05, r.skyBright > 0.78 { o.append(Suggestion(id: "sky", icon: "cloud.sun", title: "天空偏亮，层次不明显", why: "像用渐变灰镜一样压暗，云更立体", action: "找回层次", set: [.skyDark: 26, .cloud: 45, .skyBlue: 20, .highlights: photo.src.isRaw ? -30 : -18])) }
        if r.mid < 0.3 || r.contrast < 0.5 { o.append(Suggestion(id: "relief", icon: "mountain.2", title: r.contrast < 0.5 ? "画面偏平，缺少明暗" : "地面偏暗", why: "顺着原有光线补出受光面和背光面", action: "加光影", set: [.sun: 45, .sunX: (sunSide() * 100).rounded(), .focus: 25])) }
        return Array(o.prefix(4))
    }
}

// MARK: 镜头色差
extension Photo {
    /// 测出红、蓝通道相对绿通道的径向错位（按半径的比例）。取画面外圈边缘清楚的小块，逐块找最吻合的位移
    func measureCA() -> SIMD2<Double> {
        let S = src.size, W = S.width, H = S.height, full = src.image(src.key(Edit(), scale: 1)), n = 320, c = V2(W / 2, H / 2); struct T { var o: CGPoint, px: [Float] }; var ts: [T] = []
        for (fx, fy) in [(0.04, 0.5), (0.96, 0.5), (0.06, 0.12), (0.94, 0.12), (0.06, 0.88), (0.94, 0.88), (0.5, 0.05), (0.5, 0.95), (0.05, 0.32), (0.95, 0.32), (0.05, 0.68), (0.95, 0.68), (0.25, 0.06), (0.75, 0.06), (0.25, 0.94), (0.75, 0.94)] {
            let x = min(max(8, fx * W - Double(n) / 2), W - Double(n) - 8).rounded(), y = min(max(8, fy * H - Double(n) / 2), H - Double(n) - 8).rounded(), r = CGRect(x: x, y: y, width: Double(n), height: Double(n)); var f = [Float](repeating: 0, count: n * n * 4)
            GPU.ctx.render(Kernels.gamma(full), toBitmap: &f, rowBytes: n * 16, bounds: r, format: .RGBAf, colorSpace: nil); ts.append(T(o: r.origin, px: f)) }
        var ks = [[(Double, Double)]](repeating: [], count: 2)
        for t in ts { let mid = V2(t.o.x + Double(n) / 2, t.o.y + Double(n) / 2) - c, rad = mid.len, u = mid / rad; func at(_ x: Double, _ y: Double, _ ch: Int) -> Double { let X = min(n - 2, max(0, Int(x))), Y = min(n - 2, max(0, Int(y))), a = x - Double(X), b = y - Double(Y); func v(_ i: Int, _ j: Int) -> Double { Double(t.px[((Y + j) * n + X + i) * 4 + ch]) }; return (v(0, 0) * (1 - a) + v(1, 0) * a) * (1 - b) + (v(0, 1) * (1 - a) + v(1, 1) * a) * b }
            // 沿径向的梯度最能反映错位；图像第 0 行在顶部，y 要反过来
            let dx = u.x, dy = -u.y; var pts: [(Double, Double, Double)] = []; for y in stride(from: 10, to: n - 10, by: 3) { for x in stride(from: 10, to: n - 10, by: 3) { let X = Double(x), Y = Double(y), g = at(X + dx * 1.5, Y + dy * 1.5, 1) - at(X - dx * 1.5, Y - dy * 1.5, 1); if abs(g) > 0.045 { pts.append((X, Y, g)) } } }
            guard pts.count > 90 else { continue }
            for (i, ch) in [0, 2].enumerated() { var best = (0.0, -1.0), s: [Double] = []; let ds = stride(from: -5.0, through: 5.0, by: 0.5).map { $0 }
                for d in ds { var ab = 0.0, aa = 0.0, bb = 0.0; for p in pts { let q = at(p.0 + dx * (d + 1.5), p.1 + dy * (d + 1.5), ch) - at(p.0 + dx * (d - 1.5), p.1 + dy * (d - 1.5), ch); ab += p.2 * q; aa += p.2 * p.2; bb += q * q }; let v = ab / max(1e-9, (aa * bb).squareRoot()); s.append(v); if v > best.1 { best = (d, v) } }
                guard best.1 > 0.7, let j = ds.firstIndex(of: best.0), j > 0, j < ds.count - 1 else { continue }; let den = s[j - 1] - 2 * s[j] + s[j + 1], sub = abs(den) > 1e-9 ? 0.25 * (s[j - 1] - s[j + 1]) / den : 0; ks[i].append(((best.0 + sub) / rad, Double(pts.count) * best.1)) } }
        func med(_ a: [(Double, Double)]) -> Double { guard a.count >= 3 else { return 0 }; let b = a.sorted { $0.0 < $1.0 }, h = b.reduce(0) { $0 + $1.1 } / 2; var t = 0.0; for x in b { t += x.1; if t >= h { return abs(x.0) < 0.0016 ? x.0 : 0 } }; return 0 }
        let r = SIMD2(med(ks[0]), med(ks[1])); Segmenter.dbg("色差 红\(r.x) 蓝\(r.y) 块\(ks[0].count)"); return r
    }
}
extension Engine {
    /// 解码后的原始画面；打开“去紫边”时先校正镜头色差
    func source(_ k: Source.RawKey, _ e: Edit) -> CIImage {
        let i = photo.src.image(k); guard e[.defringe] > 0 else { return i }; let q = photo.ca; if abs(q.x) + abs(q.y) < 0.00003 { return i }; let x = i.extent
        return Kernels.run("caK", x, [(i.clampedToExtent(), .grow(max(x.width, x.height) * 0.001 + 4))], [CIVector(x: x.midX, y: x.midY), CIVector(x: q.x, y: q.y)])
    }
}
