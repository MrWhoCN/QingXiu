import Foundation
import CoreImage
import simd

/// 从照片量出的皮肤状况，决定一键精修的强度。只量化“需要多少”，不追求修到最干净
public struct SkinReport { public var spots = 0.0, rough = 0.0, patchy = 0.0, circles = 0.0, shine = 0.0, red = 0.0, folds = 0.0 }

extension Engine {
    /// 最大那张脸的皮肤状况。以瞳距 110 像素的统一尺度测量，与照片分辨率无关
    public func skinReport() -> SkinReport? {
        let an = photo.an, src = photo.src; guard let f = an.faces.max(by: { $0.fw < $1.fw }) else { return nil }
        let toSrc = src.size.width / an.size.width, sc = min(1, 110 / (f.ew * toSrc)), k = sc * toSrc, W = (src.size.width * sc).rounded(), H = (src.size.height * sc).rounded(); if f.ew * k < 24 { return nil }
        let c = f.at(0, -0.3) * k, R = 1.75 * f.ew * k, box = CGRect(x: c.x - R, y: c.y - R, width: R * 2, height: R * 2).integral.intersection(CGRect(x: 0, y: 0, width: W, height: H)); guard box.width > 60, box.height > 60 else { return nil }
        let w = Int(box.width), h = Int(box.height), n = w * h, t = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        let px = GPU.rgba8(src.image(src.key(Edit(), scale: sc)).transformed(by: t), w, h), mk = GPU.rgba8(an.m1.fit(CGSize(width: W, height: H)).transformed(by: t), w, h, space: nil)
        var L = [Float](repeating: 0, count: n), A = L, ok = [Float](repeating: 0, count: n); let e = f.ew * k
        for i in 0..<n { let r = Float(px[i * 4]) / 255, g = Float(px[i * 4 + 1]) / 255, b = Float(px[i * 4 + 2]) / 255; L[i] = 0.3 * r + 0.59 * g + 0.11 * b; A[i] = (r - g) / (L[i] + 0.05)
            // 只看脸颊、额头、下巴；眼、眉、鼻孔、嘴不算
            let p = V2((Double(i % w) + 0.5 + box.minX) / k, (Double(h - 1 - i / w) + 0.5 + box.minY) / k), l = f.loc(p), m = f.loc(centroid(f.outer))
            let feat = (abs(l.x) > 0.12 && abs(l.x) < 0.95 && l.y > -0.3 && l.y < 0.62) || (abs(l.x - m.x) < 0.52 && abs(l.y - m.y) < 0.3) || (abs(l.x) < 0.34 && l.y < -0.45 && l.y > -0.88)
            ok[i] = mk[i * 4 + 1] > 200 && !feat && l.y < 1.15 && abs(l.x) < 1.0 ? 1 : 0 }
        func avg(_ a: [Float], _ r: Double) -> [Float] { let q = max(1, Int(r * e)), s = Analysis.box((0..<n).map { a[$0] * ok[$0] }, w, h, q), c = Analysis.box(ok, w, h, q); return (0..<n).map { c[$0] > 0.05 ? s[$0] / c[$0] : a[$0] } }
        let s1 = avg(L, 0.018), s2 = avg(L, 0.09), s3 = avg(L, 0.28), a1 = avg(A, 0.018), a2 = avg(A, 0.09), a3 = avg(A, 0.4); var cnt = 0.0, sp = 0.0, md = 0.0, ld = 0.0, sh = 0.0, rd = 0.0
        let ls = (0..<n).filter { ok[$0] > 0 }.map { L[$0] }.sorted(); guard ls.count > 400 else { return nil }; let ml = ls[ls.count / 2]
        for i in 0..<n where ok[i] > 0 { cnt += 1; let d = Double((s2[i] - s1[i]) / max(0.05, s2[i])), q = Double(a1[i] - a2[i]); if d > 0.035 || q > 0.035 { sp += 1 }; if abs(d) < 0.06 { md += d * d }; let z = Double((s3[i] - s2[i]) / max(0.05, s3[i])); if abs(z) < 0.1 { ld += z * z }
            if L[i] > max(0.8, ml * 1.22) && a1[i] < a3[i] * 0.75 { sh += 1 }; if a2[i] - a3[i] > 0.03 { rd += 1 } }
        var r = SkinReport(); r.spots = sp / cnt; r.rough = (md / cnt).squareRoot(); r.patchy = (ld / cnt).squareRoot(); r.shine = sh / cnt; r.red = rd / cnt
        // 眼下与脸颊的亮度差
        func at(_ p: V2, _ rad: Double) -> Double { var s = 0.0, c = 0.0; let q = p * k, x0 = Int(q.x - box.minX), y0 = h - 1 - Int(q.y - box.minY), d = max(1, Int(rad * e)); for y in max(0, y0 - d)...max(0, min(h - 1, y0 + d)) { for x in max(0, x0 - d)...max(0, min(w - 1, x0 + d)) where y < h && x < w { s += Double(L[y * w + x]); c += 1 } }; return c > 0 ? s / c : 0 }
        var dc: [Double] = []; for ey in [f.eyeL, f.eyeR] { let ec = f.loc(centroid(ey)), wd = f.eyeW(ey) / f.ew, u = at(f.at(ec.x * 0.92, ec.y - wd * 0.42), 0.05), ck = at(f.at(ec.x * 1.05, ec.y - wd * 1.0), 0.07); if ck > 0.05 { dc.append((ck - u) / ck) } }
        r.circles = max(0, dc.reduce(0, +) / Double(max(1, dc.count))); return r
    }

    /// 一键精修：影调没动过才自动校正；皮肤各项按实际状况给强度，上限保守
    public func smart(_ e: inout Edit) {
        if !e.used(group: .tone) { autoTone(&e); e[.highlights] = max(-48, e[.highlights]); e[.blacks] = max(-12, e[.blacks]); keepSky(&e) }
        guard let r = skinReport() else { return }
        func amt(_ x: Double, _ lo: Double, _ hi: Double, _ a: Double, _ b: Double) -> Double { (a + (b - a) * max(0, min(1, (x - lo) / (hi - lo)))).rounded() }
        e[.blemish] = amt(r.spots, 0.04, 0.32, 38, 75); e[.smooth] = amt(r.rough, 0.011, 0.032, 24, 52); e[.even] = amt(r.patchy, 0.02, 0.08, 15, 38)
        e[.darkCircle] = amt(r.circles, 0.08, 0.42, 12, 48); e[.oil] = amt(r.shine, 0.01, 0.12, 0, 32); e[.redness] = amt(r.red, 0.04, 0.35, 8, 34)
        e[.nasolabial] = 15; e[.whiten] = 5; e[.eyeBright] = 14; e[.teethWhite] = 20
    }
    /// 整体提亮时不让天空和浅色背景变成一片白：少提一点整体曝光，差的部分只补到人身上
    func keepSky(_ e: inout Edit) {
        faceGoal = nil; guard e[.exposure] > 0.12, photo.an.hasPerson, let goal = faceLuma(tone(of: e)) else { return }
        let base = blown(Edit()), hot = max(0.87, faceRange(Edit())?.hi ?? 1), full = e[.exposure]; var n = 0
        func over() -> Bool { let t = tone(of: e); return blown(t) > base + 0.02 || (faceRange(t)?.hi ?? 0) > hot + 0.005 }
        while e[.exposure] > 0.03, n < 8, over() { e[.exposure] = (e[.exposure] * 0.66 * 100).rounded() / 100; n += 1 }
        if e[.exposure] < full { faceGoal = min(goal, 0.66) }
    }
    /// 背景里接近纯白的比例
    func blown(_ e: Edit) -> Double {
        let s = photo.src.size, sc = min(1, 320 / max(s.width, s.height)), img = render(e, scale: sc, cache: false, crop: false), w = Int(img.extent.width), h = Int(img.extent.height), px = GPU.rgba8(img, w, h), m = GPU.rgba8(photo.an.m1.fit(img.extent.size), w, h, space: nil); var c = 0
        for i in 0..<w * h where m[i * 4] < 80 { if (Int(px[i * 4]) * 54 + Int(px[i * 4 + 1]) * 183 + Int(px[i * 4 + 2]) * 19) >> 8 >= 244 { c += 1 } }; return Double(c) / Double(w * h)
    }
    func tone(of e: Edit) -> Edit { var q = Edit(); for p in Spec.keys(.tone) { q[p] = e[p] }; return q }
    /// 脸部中位亮度（显示值 0~1）
    func faceLuma(_ e: Edit) -> Double? { faceRange(e)?.mid }
    /// 脸部的中位亮度，以及受光面（最亮 8%）的亮度
    func faceRange(_ e: Edit) -> (mid: Double, hi: Double)? {
        let an = photo.an; guard let f = an.faces.max(by: { $0.fw < $1.fw }) else { return nil }; let s = photo.src.size, sc = min(1, 700 / max(s.width, s.height)), img = render(e, scale: sc, cache: false, crop: false), w = Int(img.extent.width), h = Int(img.extent.height), px = GPU.rgba8(img, w, h), k = Double(w) / an.size.width; var a: [Double] = []
        for x in stride(from: -0.7, through: 0.7, by: 0.07) { for y in stride(from: -1.0, through: 0.9, by: 0.07) { let p = f.at(x, y) * k, X = Int(p.x), Y = h - 1 - Int(p.y); if X >= 0, Y >= 0, X < w, Y < h { let i = (Y * w + X) * 4; a.append((0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])) / 255) } } }
        a.sort(); return a.isEmpty ? nil : (a[a.count / 2], a[min(a.count - 1, a.count * 92 / 100)])
    }
    /// 载入照片后才能决定的项目：一键精修、按本张光线重新计算的打光
    public func resolve(_ e: inout Edit) {
        if e.pendingScape == true || (e.pendingSmart == true && photo.an.isLandscape) { let light = e.pendingLight; smartScape(&e); if e.pendingSmart == true, light == .auto { e.pendingLight = nil; e.lightStyle = nil }; e.pendingSmart = nil }; e.pendingScape = nil // 批量一键时，风景照自动走风景流程
        if e.pendingSmart == true { smart(&e) }; e.pendingSmart = nil
        let smart = e.pendingLight == .auto && e.used(group: .tone)
        if let s = e.pendingLight { applyLight(s, to: &e); e.pendingLight = nil }
        if smart, let goal = faceGoal { faceGoal = nil; var q = tone(of: e); for p in Spec.keys(.light) { q[p] = e[p] }; q.lightStyle = e.lightStyle
            // 受光面已经够亮（比如大太阳下）就不再往上补，否则皮肤会发白、像打了闪光
            if let r = faceRange(q) { let want = min(goal, r.mid * max(1, 0.86 / max(0.2, r.hi))); if r.mid < want * 0.985 { e[.lightLift] = min(58, e[.lightLift] + min(30, 2.2 * log2(want / r.mid) / 1.25 * 100)).rounded() } }; return }
        // 压天空高光时脸会跟着变暗：量一下，用打光补回来（打光自带上限，不会过亮）
        if smart, let a = faceLuma(Edit()), let b = faceLuma(tone(of: e)), b < a * 0.985, a < 0.86 { e[.lightLift] = min(60, e[.lightLift] + min(22, 2.2 * log2(a / b) / 1.25 * 100)).rounded() }
    }
}
