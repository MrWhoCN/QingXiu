import Foundation
import CoreImage
import simd

/// 消除笔：多尺度 PatchMatch 补全。输出“取样偏移图”，在任意分辨率上都从原图取真实像素。
public enum Inpaint {
    struct Img { var w: Int, h: Int, px: [SIMD3<Float>], hole: [Bool] }
    static func half(_ s: Img) -> Img {
        let w = s.w / 2, h = s.h / 2; var o = Img(w: w, h: h, px: .init(repeating: .zero, count: w * h), hole: .init(repeating: false, count: w * h))
        for y in 0..<h { for x in 0..<w { var c = SIMD3<Float>.zero, n: Float = 0, hl = false
            for (a, b) in [(0, 0), (1, 0), (0, 1), (1, 1)] { let i = (y * 2 + b) * s.w + x * 2 + a; if s.hole[i] { hl = true } else { c += s.px[i]; n += 1 } }
            o.px[y * w + x] = n > 0 ? c / n : .zero; o.hole[y * w + x] = hl } }
        return o
    }
    static func dilate(_ m: [Bool], _ w: Int, _ h: Int, _ r: Int) -> [Bool] {
        var a = m, b = m
        for y in 0..<h { for x in 0..<w { var v = false; for k in max(0, x - r)...min(w - 1, x + r) where m[y * w + k] { v = true; break }; a[y * w + x] = v } }
        for y in 0..<h { for x in 0..<w { var v = false; for k in max(0, y - r)...min(h - 1, y + r) where a[k * w + x] { v = true; break }; b[y * w + x] = v } }
        return b
    }
    /// strokes 为归一化坐标；image 为 gamma 前的线性图
    public static func heal(_ img: CIImage, _ strokes: [Stroke]) -> Heal? {
        let W = Double(img.extent.width), H = Double(img.extent.height), L = max(W, H)
        var bb = CGRect.null; for s in strokes { for p in s.pts { let r = s.radius * L; bb = bb.union(CGRect(x: p.x * W - r, y: p.y * H - r, width: 2 * r, height: 2 * r)) } }
        guard !bb.isNull else { return nil }
        let m = max(max(bb.width, bb.height) * 1.1, L * 0.035); let roi = bb.insetBy(dx: -m, dy: -m).intersection(CGRect(x: 0, y: 0, width: W, height: H)).integral
        let k = min(1, 340 / max(roi.width, roi.height)), w = max(24, Int(roi.width * k)), h = max(24, Int(roi.height * k))
        let px = GPU.rgba8(img.cropped(to: roi).transformed(by: CGAffineTransform(translationX: -roi.minX, y: -roi.minY)).fit(CGSize(width: w, height: h)), w, h)
        let t = CGAffineTransform(translationX: -roi.minX, y: -roi.minY).concatenating(CGAffineTransform(scaleX: Double(w) / roi.width, y: Double(h) / roi.height))
        let mk = Raster.gray(w, h, t, 0) { c in for s in strokes { let p = s.pts.map { V2($0.x * W, $0.y * H) }, r = s.radius * L; if p.count == 1 { c.fillEllipse(in: CGRect(x: p[0].x - r, y: p[0].y - r, width: 2 * r, height: 2 * r)) } else { Raster.poly(c, p, r * 2) } } }
        var base = Img(w: w, h: h, px: (0..<w * h).map { SIMD3(Float(px[$0 * 4]), Float(px[$0 * 4 + 1]), Float(px[$0 * 4 + 2])) / 255 }, hole: mk.map { $0 > 100 })
        guard base.hole.contains(true), base.hole.contains(false) else { return nil }
        refine(&base)
        let nnf = solve(base), R = 3, ring = dilate(base.hole, w, h, R)
        // 软边
        var soft = [UInt8](repeating: 0, count: w * h); let dl = dilate(base.hole, w, h, 1); for i in 0..<w * h { soft[i] = dl[i] ? 255 : 0 }
        var out = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w { let i = y * w + x; guard ring[i] else { continue }; let n = nnf[i]
            var a: Float = 0, c: Float = 0; for yy in max(0, y - 1)...min(h - 1, y + 1) { for xx in max(0, x - 1)...min(w - 1, x + 1) { a += Float(soft[yy * w + xx]) / 255; c += 1 } }
            out[i * 4] = Float(Double(Int(n.x) - x) / Double(w) * roi.width / W); out[i * 4 + 1] = Float(-Double(Int(n.y) - y) / Double(h) * roi.height / H)
            out[i * 4 + 2] = base.hole[i] ? 1 : (a / c); out[i * 4 + 3] = base.hole[i] || dl[i] ? 0 : 1 } }
        return Heal(rect: [roi.minX / W, roi.minY / H, roi.width / W, roi.height / H], gw: w, gh: h, offsets: out.withUnsafeBytes { Data($0) })
    }
    /// 画笔里如果是一个被完整圈住的斑点/小物件，就只修它本身，避免盖掉旁边的嘴角、发际线、眉毛
    static func refine(_ b: inout Img) {
        let w = b.w, h = b.h, n = w * h; var ids = (0..<n).filter { b.hole[$0] }; guard ids.count > 30 else { return }
        let area = ids.count, rad = Int((Double(area) / 3.14159).squareRoot()), zone = dilate(b.hole, w, h, max(2, rad / 3)); ids = (0..<n).filter { zone[$0] }
        func med(_ a: [Float]) -> Float { a.sorted()[a.count / 2] }
        // 底色：先取中位数，再在接近底色的像素上拟合一个线性渐变
        let c0 = SIMD3(med(ids.map { b.px[$0].x }), med(ids.map { b.px[$0].y }), med(ids.map { b.px[$0].z }))
        let near = ids.filter { simd_length(b.px[$0] - c0) < 0.12 }; guard Double(near.count) > Double(ids.count) * 0.45 else { return }
        var mx: Float = 0, my: Float = 0, mc = SIMD3<Float>.zero; for i in near { mx += Float(i % w); my += Float(i / w); mc += b.px[i] }; let N = Float(near.count); mx /= N; my /= N; mc /= N
        var xx: Float = 1e-3, yy: Float = 1e-3, xy: Float = 0, xc = SIMD3<Float>.zero, yc = xc; for i in near { let x = Float(i % w) - mx, y = Float(i / w) - my, c = b.px[i] - mc; xx += x * x; yy += y * y; xy += x * y; xc += c * x; yc += c * y }
        let D = xx * yy - xy * xy; guard D > 1e-3 else { return }; let gx = (xc * yy - yc * xy) / D, gy = (yc * xx - xc * xy) / D
        func df(_ i: Int) -> Float { simd_length(b.px[i] - (mc + gx * (Float(i % w) - mx) + gy * (Float(i / w) - my))) }
        let th = max(0.03, 2.6 * med(near.map(df)))
        // 从低到高试阈值：低阈值时斑点可能和旁边的纹路连在一起，提高后会断开
        let D0 = ids.map(df), dif = { () -> [Float] in var a = [Float](repeating: 0, count: n); for (k, i) in ids.enumerated() { a[i] = D0[k] }; return a }()
        let inv = dilate(b.hole.map { !$0 }, w, h, max(1, rad / 2)) // 未被标记的是画笔中心区域
        var keep = [Bool](repeating: false, count: n), cnt = 0, used = th, cross: [Int] = [], cu = th, found = false
        for m in [Float(1), 1.4, 2, 2.8, 4] { let t = th * m; var seen = [Bool](repeating: false, count: n); keep = seen; cnt = 0; used = t; var deep = false
            for s0 in ids where b.hole[s0] && !seen[s0] && dif[s0] > t { var c = [s0], q = 0, out = 0, mid = 0, top: Float = 0; seen[s0] = true
                while q < c.count { let i = c[q]; q += 1; if !b.hole[i] { out += 1 }; if !inv[i] { mid += 1 }; top = max(top, dif[i]); let x = i % w; for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < n && !seen[j] && abs(j % w - x) <= 1 && zone[j] && dif[j] > t { seen[j] = true; c.append(j) } }
                if c.count > max(12, area / 500), out == 0, top > max(1.6 * t, 0.09) { for i in c { keep[i] = true }; cnt += c.count; if mid * 3 > c.count { deep = true } }
                else if out > 0, mid > 12 { let q = c.filter { b.hole[$0] }; if cu < t || q.count > cross.count { cross = q; cu = t } } }
            if deep { found = true; break } }
        if !found { guard !cross.isEmpty else { return }; keep = [Bool](repeating: false, count: n); for i in cross { keep[i] = true }; cnt = cross.count; used = cu } // 穿过画笔中心的线条：只去掉这条，不动旁边的结构
        guard cnt > 8, Double(cnt) < Double(area) * 0.6 else { return }
        // 向外补回低对比的边缘，但不越过明显的结构
        let g = dilate(keep, w, h, max(2, Int((Double(cnt) / 3.14159).squareRoot() * (used > th ? 0.7 : 0.4)) + 2)); for i in 0..<n { b.hole[i] = b.hole[i] && g[i] && (keep[i] || dif[i] < max(used, 0.12)) }
    }
    static func solve(_ base: Img) -> [SIMD2<Int32>] {
        var pyr = [base]; let R = 3
        while let l = pyr.last, min(l.w, l.h) > 44, pyr.count < 5 { pyr.append(half(l)) }
        var nnf: [SIMD2<Int32>] = [], prev: Img? = nil; var seed: UInt64 = 0x9E3779B97F4A7C15
        func rnd(_ n: Int) -> Int { seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17; return Int(seed % UInt64(max(1, n))) }
        for lv in stride(from: pyr.count - 1, through: 0, by: -1) {
            var im = pyr[lv]; let w = im.w, h = im.h, bad = dilate(im.hole, w, h, R)
            var src: [SIMD2<Int32>] = []; for y in R..<max(R + 1, h - R) { for x in R..<max(R + 1, w - R) where y < h - R && x < w - R && !bad[y * w + x] { src.append(SIMD2(Int32(x), Int32(y))) } }
            if src.isEmpty { // 选区几乎占满：放宽约束
                for y in 0..<h { for x in 0..<w where !im.hole[y * w + x] { src.append(SIMD2(Int32(x), Int32(y))) } } }
            func ok(_ x: Int, _ y: Int) -> Bool { x >= R && y >= R && x < w - R && y < h - R && !bad[y * w + x] }
            var nn = [SIMD2<Int32>](repeating: .zero, count: w * h); var act: [Int] = []; for i in 0..<w * h where bad[i] { act.append(i) }
            if let pv = prev { for i in act { let x = i % w, y = i / w, px = min(pv.w - 1, x / 2), py = min(pv.h - 1, y / 2), n = nnf[py * pv.w + px]; let c = SIMD2(n.x * 2 + Int32(x & 1), n.y * 2 + Int32(y & 1)); nn[i] = ok(Int(c.x), Int(c.y)) ? c : src[rnd(src.count)] }
                for i in 0..<w * h where im.hole[i] { im.px[i] = im.px[Int(nn[i].y) * w + Int(nn[i].x)] }
            } else { // 最粗层：边界颜色向内扩散
                for i in act { nn[i] = src[rnd(src.count)] }
                var mean = SIMD3<Float>.zero, c: Float = 0; for i in act where !im.hole[i] { mean += im.px[i]; c += 1 }; if c > 0 { mean /= c }
                for i in 0..<w * h where im.hole[i] { im.px[i] = mean }
                for _ in 0..<80 { let o = im.px; for i in act where im.hole[i] { let x = i % w, y = i / w; im.px[i] = (o[y * w + max(0, x - 1)] + o[y * w + min(w - 1, x + 1)] + o[max(0, y - 1) * w + x] + o[min(h - 1, y + 1) * w + x]) * 0.25 } }
            }
            var ds = [Float](repeating: 0, count: w * h)
            for em in 0..<(lv == 0 ? 3 : 6) {
                im.px.withUnsafeBufferPointer { P in
                    func dist(_ x: Int, _ y: Int, _ c: SIMD2<Int32>, _ lim: Float) -> Float {
                        var s: Float = 0; let cx = Int(c.x), cy = Int(c.y)
                        for b in -R...R { let y0 = min(h - 1, max(0, y + b)), y1 = min(h - 1, max(0, cy + b)); for a in -R...R { let d = P[y0 * w + min(w - 1, max(0, x + a))] - P[y1 * w + min(w - 1, max(0, cx + a))]; s += (d * d).sum() }; if s > lim { return s } }
                        return s
                    }
                    for i in act { ds[i] = dist(i % w, i / w, nn[i], .infinity) }
                    for it in 0..<3 { let fw = (it + em) % 2 == 0, st = fw ? 1 : -1
                        for q in 0..<act.count { let i = act[fw ? q : act.count - 1 - q], x = i % w, y = i / w; var best = nn[i], bd = ds[i]
                            func tryc(_ c: SIMD2<Int32>) { if ok(Int(c.x), Int(c.y)) { let d = dist(x, y, c, bd); if d < bd { bd = d; best = c } } }
                            if x - st >= 0 && x - st < w && bad[i - st] { let n = nn[i - st]; tryc(SIMD2(n.x + Int32(st), n.y)) }
                            if y - st >= 0 && y - st < h && bad[i - st * w] { let n = nn[i - st * w]; tryc(SIMD2(n.x, n.y + Int32(st))) }
                            var r = max(w, h) / 2; while r > 1 { tryc(SIMD2(best.x + Int32(rnd(2 * r + 1) - r), best.y + Int32(rnd(2 * r + 1) - r))); r /= 2 }
                            nn[i] = best; ds[i] = bd } }
                }
                var acc = [SIMD3<Float>](repeating: .zero, count: w * h), wt = [Float](repeating: 0, count: w * h)
                for i in act { let x = i % w, y = i / w, n = nn[i], k = exp(-ds[i] / 0.35) + 1e-4
                    for b in -R...R { for a in -R...R { let xx = x + a, yy = y + b, sx = Int(n.x) + a, sy = Int(n.y) + b; if xx >= 0, yy >= 0, xx < w, yy < h, sx >= 0, sy >= 0, sx < w, sy < h, im.hole[yy * w + xx] { let g = k * exp(-Float(a * a + b * b) / 6); acc[yy * w + xx] += im.px[sy * w + sx] * g; wt[yy * w + xx] += g } } } }
                for i in act where im.hole[i] && wt[i] > 0 { im.px[i] = acc[i] / wt[i] }
            }
            nnf = nn; prev = im
        }
        return nnf
    }
}
