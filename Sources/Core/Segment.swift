import Foundation
import CoreImage
import CoreVideo
import Vision
import simd

/// AI 分割：系统 Vision 的交互式分割模型（macOS 27 起）。给出包含点和排除点，逐点细化，得到人物、衣服、头发。
/// 模型是系统资源，由系统从苹果下载；没有就绪时退回颜色规则。
public enum Segmenter {
    public enum State: Equatable { case unsupported, missing, downloading, ready, failed(String) }
    private final class Box<T>: @unchecked Sendable { var v: T; init(_ v: T) { self.v = v } }
    private static let cached = Box<Bool?>(nil), cacheLock = NSLock()

    static func wait<T: Sendable>(_ f: @escaping @Sendable () async -> T) -> T {
        let s = DispatchSemaphore(value: 0), b = Box<T?>(nil); Task.detached(priority: .userInitiated) { b.v = await f(); s.signal() }; s.wait(); return b.v!
    }
    /// 系统给的状态只在本进程用过模型之后才准，所以直接拿一张小图试跑：没装模型会报“资源不可用”，不会自行下载
    public static func state() async -> State {
        guard #available(macOS 27.0, *) else { return .unsupported }
        guard let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0, space: GPU.srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return .unsupported }
        c.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1)); c.fillEllipse(in: CGRect(x: 16, y: 16, width: 32, height: 32)); let r = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: 0.5, y: 0.5))
        do { _ = try await ImageRequestHandler(c.makeImage()!).perform(r); return .ready } catch { dbg("试跑失败 \(error)"); if case .downloading = await r.assetStatus { return .downloading }; return .missing }
    }
    /// 由用户在界面上确认后调用
    public static func download() async throws {
        guard #available(macOS 27.0, *) else { return }
        try await GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: 0.5, y: 0.5)).downloadAssets(); cacheLock.withLock { cached.v = nil }
    }
    /// 不可在主线程调用
    public static var ready: Bool {
        if ProcessInfo.processInfo.environment["QX_NOSEG"] != nil { return false }
        if let c = cacheLock.withLock({ cached.v }) { return c }
        let r = wait { await state() } == .ready; cacheLock.withLock { cached.v = r }; return r
    }

    /// 读取结果在某点附近的值（半精度浮点，第 0 行为顶部）
    static func sample(_ b: CVPixelBuffer, _ p: NormalizedPoint) -> Float {
        guard CVPixelBufferGetPixelFormatType(b) == kCVPixelFormatType_OneComponent16Half else { return 0 }
        CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }; guard let m = CVPixelBufferGetBaseAddress(b) else { return 0 }
        let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), x = min(w - 2, max(1, Int(p.x * Double(w)))), y = min(h - 2, max(1, Int((1 - p.y) * Double(h)))), s = CVPixelBufferGetBytesPerRow(b); var t: Float = 0
        for j in -1...1 { for i in -1...1 { t += Float(m.advanced(by: (y + j) * s + (x + i) * 2).loadUnaligned(as: Float16.self)) } }; return t / 9
    }
    static func dbg(_ s: @autoclosure () -> String) { if ProcessInfo.processInfo.environment["QX_SEGDBG"] != nil { print("SEG", s()) } }
    /// 一次分割。点的坐标与 rect 同为分析图像素（左下原点）；返回贴回整图后的 w×h 遮罩（第 0 行为顶部）
    struct Prompt { var pos: [V2], neg: [V2], rect: CGRect }
    static func run(_ img: CIImage, _ ps: [Prompt], _ w: Int, _ h: Int) -> [[Float]?] {
        guard #available(macOS 27.0, *), !ps.isEmpty else { return ps.map { _ in nil } }
        let ext = img.extent, k = Double(w) / ext.width; var hs: [CGRect: ImageRequestHandler] = [:]
        for p in ps where hs[p.rect] == nil { if let c = GPU.ctx.createCGImage(img, from: p.rect, format: .RGBA8, colorSpace: GPU.srgb) { hs[p.rect] = ImageRequestHandler(c) } }
        let table = Box(hs), list = Box(ps)
        let raw: Box<[CVPixelBuffer?]> = wait {
            var o: [CVPixelBuffer?] = []
            for p in list.v { guard let hd = table.v[p.rect], let f = p.pos.first else { o.append(nil); continue }
                func n(_ v: V2) -> NormalizedPoint { NormalizedPoint(x: min(0.999, max(0.001, (v.x - p.rect.minX) / p.rect.width)), y: min(0.999, max(0.001, (v.y - p.rect.minY) / p.rect.height))) }
                do { let r = GenerateIterativeSegmentationRequest(seedPoint: n(f)); r.qualityLevel = .accurate; var res = try await hd.perform(r), used = 1
                    // 像人手点选那样逐步修正：只在当前结果选漏或选错的地方补点；模型总点数上限约为 10
                    func val(_ v: V2) -> Float { res.map { o in o.pixelBuffer.withUnsafeBuffer { Segmenter.sample($0, n(v)) } } ?? 0 }
                    for q in p.pos.dropFirst() where used < 6 && val(q) < 0.6 { try r.addIncludedPoint(n(q)); used += 1; res = try await hd.perform(r) }
                    for q in p.neg where used < 10 && val(q) > 0.22 { try r.addExcludedPoint(n(q)); used += 1; res = try await hd.perform(r) }
                    for q in p.pos where used < 10 && val(q) < 0.45 { try r.addIncludedPoint(n(q)); used += 1; res = try await hd.perform(r) }
                    o.append(res.map { $0.pixelBuffer.withUnsafeBuffer { $0 } })
                } catch { dbg("出错 \(error)"); o.append(nil) } }
            return Box(o)
        }
        return zip(ps, raw.v).map { p, b in guard let b else { return nil }
            let i = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]), t = CGAffineTransform(scaleX: p.rect.width * k / i.extent.width, y: p.rect.height * k / i.extent.height).concatenating(CGAffineTransform(translationX: p.rect.minX * k, y: p.rect.minY * k))
            let full = i.clampedToExtent().transformed(by: t).cropped(to: CGRect(x: p.rect.minX * k, y: p.rect.minY * k, width: p.rect.width * k, height: p.rect.height * k)).composited(over: CIImage(color: .black)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
            let px = GPU.rgba8(full, w, h, space: nil); let r = (0..<w * h).map { Float(px[$0 * 4]) / 255 }; dbg("遮罩 正\(p.pos.count) 负\(p.neg.count) \(CVPixelBufferGetWidth(b))x\(CVPixelBufferGetHeight(b)) 最大\(r.max()!) 面积\(r.reduce(0, +) / Float(w * h))"); return r }
    }
}

extension Analysis {
    struct Parts { var person: [Float], skin: [Float], hair: [Float], cloth: [Float] }
    /// 用模型分出人物、头发、衣服和皮肤。取样点由图像本身决定：头发点头顶与脸侧，衣服点“人物里最不像本人肤色的一片”，逐件抠完为止
    func segment(_ img: CIImage, _ vn: [Float], _ Y: [Float], _ U: [Float], _ V: [Float], _ w: Int, _ h: Int) -> Parts? {
        guard Segmenter.ready, !faces.isEmpty else { return nil }
        let n = w * h, k = Double(w) / size.width, full = CGRect(origin: .zero, size: size)
        func idx(_ p: V2) -> Int? { let x = Int(p.x * k), y = h - 1 - Int(p.y * k); return x >= 0 && y >= 0 && x < w && y < h ? y * w + x : nil }
        func pt(_ i: Int) -> V2 { V2((Double(i % w) + 0.5) / k, (Double(h - 1 - i / w) + 0.5) / k) }
        func med(_ a: [Float]) -> Float { a.isEmpty ? 0 : a.sorted()[a.count / 2] }
        func ss(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        let who = Array(faces.sorted { $0.fw > $1.fw }.prefix(8)), ewk = max(6, (who[0].ew) * k)
        let r0 = max(1, Int(ewk * 0.03)), sy = Analysis.box(Y, w, h, r0), bu = Analysis.box(U, w, h, r0), bv = Analysis.box(V, w, h, r0)
        var nu = [Float](repeating: 0, count: n), nv = nu; for i in 0..<n { nu[i] = bu[i] / (sy[i] + 0.06); nv[i] = bv[i] / (sy[i] + 0.06) }
        struct Tone { var u: Float, v: Float, y: Float }

        // —— 人物
        var per = [Float](repeating: 0, count: n), used: [Face] = []
        let pm = Segmenter.run(img, who.map { Segmenter.Prompt(pos: [$0.at(0, -0.3)], neg: [], rect: full) }, w, h)
        for (c, m) in zip(who, pm) { guard let m else { continue }
            let hit = [c.at(0, 0.6), c.at(-0.5, -0.5), c.at(0.5, -0.5)].compactMap(idx).filter { m[$0] > 0.5 }.count, area = m.reduce(0, +) / Float(n); if hit < 2 || area > 0.92 { continue }
            used.append(c); for i in 0..<n { per[i] = max(per[i], m[i]) } }
        guard !used.isEmpty else { return nil }
        // 漏掉的人（背对镜头等）用系统人物分割补上，只补成片的
        let gap = Analysis.box((0..<n).map { vn[$0] > 0.6 && per[$0] < 0.2 ? 1 : 0 }, w, h, max(3, w / 110)); for i in 0..<n { if gap[i] > 0.72 { per[i] = max(per[i], vn[i]) }; per[i] = ss(0.22, 0.78, per[i]) }

        // —— 肤色：来自脸部各处，受光与阴影分别成组
        var face = [Bool](repeating: false, count: n), tones: [Tone] = []
        for f in used { let cy = f.loc(f.chin).y, m = (1.3 + cy) / 2, R = (1.3 - cy) / 2, c = f.c * k
            let x0 = max(0, Int(c.x - ewk * 2.6)), x1 = min(w - 1, Int(c.x + ewk * 2.6)), y0 = max(0, h - 1 - Int(c.y + ewk * 2.6)), y1 = min(h - 1, h - 1 - Int(c.y - ewk * 3)); guard x1 > x0, y1 > y0 else { continue }
            for y in y0...y1 { for x in x0...x1 { let l = f.loc(pt(y * w + x)); if (l.x / 1.1) * (l.x / 1.1) + ((l.y - m) / R) * ((l.y - m) / R) < 1 { face[y * w + x] = true } } }
            var a: [Int] = []; for x in stride(from: -0.75, through: 0.75, by: 0.05) { for y in stride(from: -1.0, through: 0.9, by: 0.05) where !(abs(x) > 0.2 && y > -0.25 && y < 0.5) && !(abs(x) < 0.45 && y < -0.7) { if let i = idx(f.at(x, y)) { a.append(i) } } }
            guard a.count > 50 else { continue }; let my = med(a.map { sy[$0] })
            for (lo, hi) in [(Float(0.4), Float(0.8)), (0.8, 1.2), (1.2, 1.9)] { let b = a.filter { sy[$0] > my * lo && sy[$0] <= my * hi }; if b.count > a.count / 14 { tones.append(Tone(u: med(b.map { nu[$0] }), v: med(b.map { nv[$0] }), y: med(b.map { sy[$0] }))) } } }
        guard !tones.isEmpty else { return nil }; let skinY = med(tones.map { $0.y })
        func skinLike(_ i: Int) -> Float { var b: Float = 0; for t in tones { let a = (nu[i] - t.u) / 0.04, c = (nv[i] - t.v) / 0.05, d = max(0, t.y * 0.6 - sy[i]) / (t.y * 0.15); b = max(b, exp(-0.5 * max(0, a * a + c * c + d * d - 0.8))) }
            if sy[i] > 0.88 { b = max(b, min(1, (sy[i] - 0.88) * 14)) }; return b }
        var sl = [Float](repeating: 0, count: n); for i in 0..<n where per[i] > 0.05 { sl[i] = skinLike(i) }

        /// 试几组提示，挑出满足约束（need 要选中、avoid 不选中）且最干脆的一个
        func best(_ ps: [Segmenter.Prompt], need: [V2], avoid: [V2], inRect: CGRect? = nil, clear: Float = 0) -> [Float]? {
            var o: ([Float], Float)?, done: [([V2], [Float])] = []
            for p in ps { // 同样的起点，新增的排除点本来就没被选中：结果不会变，跳过
                if done.contains(where: { d in d.0 == p.pos && p.neg.allSatisfy { q in idx(q).map { d.1[$0] < 0.22 } ?? true } }) { continue }
                guard let m = Segmenter.run(img, [p], w, h)[0] else { continue }; done.append((p.pos, m))
                var hit = 0, bad = 0; for q in need { if let i = idx(q), m[i] > 0.5 { hit += 1 } }; for q in avoid { if let i = idx(q), m[i] > 0.5 { bad += 1 } }
                if hit * 2 < need.count || bad * 3 > avoid.count { continue }
                var crisp: Float = 0, c: Float = 0, sel: Float = 0; for i in stride(from: 0, to: n, by: 5) where per[i] > 0.5 { if let r = inRect { let q = pt(i); if !r.contains(q.cg) { continue } }; c += 1; let v = abs(m[i] - 0.5) * 2; crisp += v * v; if m[i] > 0.5 { sel += 1 } }
                guard c > 0, sel > 0, crisp / c >= clear else { continue }; let q = crisp / c + 0.25 * Float(hit) / Float(max(1, need.count)) - 0.5 * Float(bad) / Float(max(1, avoid.count)); Segmenter.dbg("候选 干脆\(crisp / c) 选中\(sel / c) 中\(hit)/\(need.count) 误\(bad)/\(avoid.count)"); if q > o?.1 ?? -1 { o = (m, q) } }
            return o?.0
        }
        // —— 头发
        var hair = [Float](repeating: 0, count: n), tops: [V2] = [], hairPos: [[V2]] = [], hairTone: [Tone] = []
        for f in used { hairPos.append([])
            func hairish(_ p: V2) -> Int? { guard let i = idx(p), per[i] > 0.6, sl[i] < 0.5 || sy[i] < skinY * 0.55 else { return nil }; return i }
            var t: [(V2, Int)] = []; for a in stride(from: -0.7, through: 0.7, by: 0.1) { for b in stride(from: 1.35, through: 2.3, by: 0.08) { let p = f.at(a, b); if let i = hairish(p) { t.append((p, i)) } } }
            guard t.count > 12 else { continue }
            let m = Tone(u: med(t.map { nu[$0.1] }), v: med(t.map { nv[$0.1] }), y: med(t.map { sy[$0.1] }))
            func d(_ i: Int) -> Float { abs(sy[i] - m.y) + hypotf(nu[i] - m.u, nv[i] - m.v) * min(1, sy[i] / 0.2) * 0.5 }
            let top = t.min { d($0.1) + Float(abs(f.loc($0.0).x)) * 0.06 + Float(abs(f.loc($0.0).y - 1.75)) * 0.06 < d($1.1) + Float(abs(f.loc($1.0).x)) * 0.06 + Float(abs(f.loc($1.0).y - 1.75)) * 0.06 }!.0
            var pos = [top]
            for s in [-1.0, 1.0] { var best: (V2, Float)?; for y in stride(from: -1.1, through: 0.7, by: 0.1) { for x in stride(from: 1.05, through: 1.9, by: 0.08) { let p = f.at(s * x, y); if let i = hairish(p) { let q = d(i) + Float(abs(x - 1.4)) * 0.08; if q < 0.2, q < best?.1 ?? 9 { best = (p, q) } } } }; if let b = best { pos.append(b.0) } }
            // 衣服上找一个最不像皮肤也不像头发的点作排除
            var cn: (V2, Float)?; for x in stride(from: -1.6, through: 1.6, by: 0.2) { for y in stride(from: -5.0, through: -2.6, by: 0.2) { let p = f.at(x, y); if let i = idx(p), per[i] > 0.7 { let q = min(1 - sl[i], min(1, d(i) * 4)); if q > 0.55, q > cn?.1 ?? 0 { cn = (p, q) } } } }
            var sn: V2?; for y in stride(from: -3.4, through: -1.7, by: 0.15) { for x in stride(from: -1.4, through: 1.4, by: 0.2) where sn == nil { let p = f.at(x, y); if let i = idx(p), per[i] > 0.7, sl[i] > 0.85, sy[i] > skinY * 0.6 { sn = p } } }
            let a = [f.at(-3.7, 3.2), f.at(3.7, 3.2), f.at(-3.7, -6), f.at(3.7, -6)], r = CGRect(x: a.map { $0.x }.min()!, y: a.map { $0.y }.min()!, width: a.map { $0.x }.max()! - a.map { $0.x }.min()!, height: a.map { $0.y }.max()! - a.map { $0.y }.min()!).intersection(full).integral.intersection(full)
            func ins(_ v: [V2?]) -> [V2] { v.compactMap { $0 }.filter { r.insetBy(dx: 3, dy: 3).contains($0.cg) } }
            let fh = f.at(0, 0.7), nose = f.at(0, -0.35), c0 = cn?.0, sets: [([V2], [V2])] = [(pos, ins([nose, sn, c0])), (pos, ins([fh, nose, c0])), (pos, ins([nose, c0, sn, f.at(-0.5, -0.6), f.at(0.5, -0.6)])), ([top] + pos.suffix(1), ins([nose, sn, c0])), ([top], ins([nose, sn ?? c0]))]
            guard let q = best(sets.map { Segmenter.Prompt(pos: $0.0, neg: $0.1, rect: r) }, need: pos, avoid: [f.at(0, 0.5), f.at(-0.45, -0.55), f.at(0.45, -0.55), f.at(0, -0.9)] + ins([sn, c0]), inRect: r) else { continue }
            tops.append(top); hairPos[hairPos.count - 1] = pos; hairTone.append(m); for i in 0..<n { hair[i] = max(hair[i], q[i]) }
        }
        func hairLike(_ i: Int) -> Float { var b: Float = 0; for m in hairTone { let c = hypotf(nu[i] - m.u, nv[i] - m.v) * min(1, sy[i] / 0.22) / 0.14, d = sy[i] > m.y ? (sy[i] - m.y) / 0.2 : (m.y - sy[i]) / 0.3; b = max(b, exp(-0.5 * (c * c + d * d))) }; return b }

        // —— 衣服与皮肤：先在躯干上找一个可靠的衣服点，再逐个部位问模型“这里和脸是不是同一类”
        let R = max(2, Int(ewk * 0.2)), rt = max(2, Int(ewk * 0.12)), mY = Analysis.box(Y, w, h, rt), qY = Analysis.box(Y.map { $0 * $0 }, w, h, rt)
        func rough(_ i: Int) -> Float { max(0, qY[i] - mY[i] * mY[i]).squareRoot() / (mY[i] + 0.05) } // 局部起伏：布料的褶皱和花纹明显高于皮肤
        func tight(_ i: Int) -> Float { var b: Float = 0; for t in tones { let a = (nu[i] - t.u) / 0.024, c = (nv[i] - t.v) / 0.03; b = max(b, exp(-0.5 * max(0, a * a + c * c - 0.6))) }; return sy[i] > 0.88 ? max(b, 0.7) : b }
        func fabric(_ i: Int) -> Float { max(1 - tight(i), ss(0.05, 0.13, rough(i))) }
        func patch(_ p: V2, _ f: (Int) -> Float) -> Float { var a: [Float] = []; let d = Double(R) / k / 2; for x in -2...2 { for y in -2...2 { if let i = idx(p + V2(Double(x) * d, Double(y) * d)) { a.append(f(i)) } } }; return med(a) }
        var cloth = [Float](repeating: 0, count: n), skm = cloth, solid = cloth, clothClear = false // solid：模型非常确定的衣服，不再用颜色规则修改
        func sure(_ m: [Float]) -> Bool { var c: Float = 0, k0: Float = 0; for i in stride(from: 0, to: n, by: 7) where per[i] > 0.5 { k0 += 1; c += abs(m[i] - 0.5) * 2 }; return c / max(1, k0) > 0.8 }
        func free(_ p: V2) -> Bool { idx(p).map { per[$0] > 0.8 && !face[$0] && hair[$0] < 0.45 } ?? false }
        func body(_ f: Face) -> Body? { bodies.min { a, c in func d(_ b: Body) -> Double { ((b["nose"] ?? b["neck"] ?? V2(1e6, 1e6)) - f.c).len }; return d(a) < d(c) }.flatMap { ((($0["nose"] ?? $0["neck"]) ?? V2(1e6, 1e6)) - f.c).len < f.ew * 5 ? $0 : nil } }
        func hairy(_ i: Int) -> Float { hairLike(i) * max(1 - sl[i], 1 - ss(0.5, 0.75, sy[i] / skinY)) }
        /// 选中的一块是什么：皮肤平滑、布料粗糙（褶皱、花纹），头发按发色
        func kind(_ m: [Float], _ w8: [Float]? = nil) -> Int { // 0 布料 1 皮肤 2 头发
            if w8 == nil && hasFace(m) { return 1 }; var r: [Float] = [], l = r, b = r; for i in stride(from: 0, to: n, by: 11) where m[i] > 0.7 && !face[i] && hair[i] < 0.5 && (w8?[i] ?? 1) > 0.4 { r.append(rough(i)); l.append(sl[i]); b.append(hairy(i)) }
            guard r.count > 4 else { return 0 }
            if med(b) > 0.5 { // 头发必须挨着已选中的头发；颜色相近的短裤、裙子不算
                let nh = Analysis.box(hair.map { $0 > 0.6 ? 1 : 0 }, w, h, max(3, Int(ewk * 0.7))); var c = 0, t = 0; for i in stride(from: 0, to: n, by: 11) where m[i] > 0.7 && !face[i] { t += 1; if nh[i] > 0.05 { c += 1 } }; if c * 4 > t { return 2 } }
             return med(r) < 0.052 && med(l) > 0.55 ? 1 : 0 }
        func hasFace(_ m: [Float]) -> Bool { used.contains { f in [f.at(0, 0.6), f.at(-0.45, -0.55), f.at(0.45, -0.55)].compactMap(idx).filter { m[$0] > 0.5 }.count > 1 } }
        for (fi, f) in used.enumerated() {
            let b = body(f), hp = hairPos[fi], face0 = f.at(0, -0.3)
            // 躯干上的候选点，取最像布料的
            var axis: [V2] = []; let W: V2
            if let b, let nk = b["neck"], let l = b["sL"], let r = b["sR"] { W = V2(max((l - r).len, f.ew * 1.6), 0); let root = b["root"] ?? nk - f.v * (W.x * 1.5); for t in stride(from: 0.4, through: 1.0, by: 0.1) { axis.append(mix2(nk, root, t)) } }
            else { W = V2(f.ew * 2.4, 0); for t in stride(from: 1.8, through: 5.0, by: 0.5) { axis.append(f.chin - f.v * (f.ew * t)) } }
            var cand: [(V2, Float)] = []; for a in axis { for x in [-0.22, 0, 0.22] { let p = a + W * x; guard free(p) else { continue }; cand.append((p, patch(p, fabric) - Float(abs(x)) * 0.12)) } }
            cand.sort { $0.1 > $1.1 }; var Ts: [V2] = []; for (p, q) in cand where q > 0.4 && Ts.count < 3 && Ts.allSatisfy({ ($0 - p).len > f.ew * 0.7 }) { Ts.append(p) }
            for t in tones { Segmenter.dbg("肤色 \(t)") }; for t in Ts { Segmenter.dbg("躯干点 \(t.x / size.width) \(1 - t.y / size.height) 布料\(patch(t, fabric))") }
            let cheeks = [f.at(0, 0.6), f.at(-0.45, -0.55), f.at(0.45, -0.55)], th = Array(hp.prefix(1))
            if let c = best(Ts.flatMap { t in [Segmenter.Prompt(pos: [t], neg: [face0], rect: full), Segmenter.Prompt(pos: [t], neg: [face0] + th, rect: full)] }, need: Array(Ts.prefix(1)), avoid: cheeks) { var cr: Float = 0, k0: Float = 0; for i in stride(from: 0, to: n, by: 7) where per[i] > 0.5 { k0 += 1; cr += abs(c[i] - 0.5) * 2 }; clothClear = cr / max(1, k0) > 0.62; let ok = sure(c); for i in 0..<n { let v = ss(0.28, 0.72, c[i]); cloth[i] = max(cloth[i], v); if ok { solid[i] = max(solid[i], v) } } }
            // 从脸出发排除衣服：模型会把所有裸露皮肤连同头发一起选出来
            let Tc = Ts.filter { t in idx(t).map { cloth[$0] > 0.6 } ?? false }
            if let m = best((Tc.isEmpty ? [[]] : Tc.map { [$0] } + (Tc.count > 1 ? [Tc] : [])).flatMap { [Segmenter.Prompt(pos: [face0], neg: $0, rect: full), Segmenter.Prompt(pos: [face0], neg: $0 + th, rect: full)] }, need: cheeks, avoid: Tc) { for i in 0..<n { skm[i] = max(skm[i], ss(0.28, 0.72, m[i])) } }
            // 已确认的裸露部位补充进肤色样本（手臂、腿的颜色常和脸不同）
            var limbs: [V2] = []; if let b { for s in ["L", "R"] { for (p, q, ts) in [("h", "k", [0.3, 0.65]), ("s", "e", [0.3, 0.7]), ("e", "w", [0.5]), ("k", "a", [0.5])] { if let a = b[p + s], let c = b[q + s] { for t in ts { limbs.append(mix2(a, c, t)) } } } }
                if let l = b["hL"], let r = b["hR"] { limbs.append((l + r) / 2) }; if let nk = b["neck"], let r = b["root"] { limbs += [0.55, 0.8, 1.0].map { mix2(nk, r, $0) } } }
            let palms = hands.map { hd in centroid(["wrist", "i1", "m1", "r1", "l1"].compactMap { hd.pts[$0] }) }.filter { ($0 - f.c).len < f.ew * 16 && free($0) }; limbs += palms
            for p in limbs where free(p) && patch(p, { skm[$0] }) > 0.8 && patch(p, { cloth[$0] }) < 0.2 { if let i = idx(p), rough(i) < 0.08, tones.count < 14 { tones.append(Tone(u: patch(p) { nu[$0] }, v: patch(p) { nv[$0] }, y: patch(p) { sy[$0] })) } }
            // 其余部位逐个确认
            for p in limbs where free(p) { guard let i = idx(p), palms.contains(p) ? skm[i] < 0.6 : max(cloth[i], skm[i]) < 0.6 else { continue }
                guard let m = best([[face0], [face0] + Tc.prefix(1), Array(Tc.prefix(1))].map { Segmenter.Prompt(pos: [p], neg: $0, rect: full) }, need: [p], avoid: Tc, clear: 0.42) else { continue }
                let palm = palms.contains(p) && (patch(p, { sl[$0] }) > 0.35 || patch(p, { nv[$0] - nu[$0] }) > 0.08), q = palm ? 1 : kind(m), ok = q == 0 && sure(m); for i in 0..<n { if ok { solid[i] = max(solid[i], ss(0.28, 0.72, m[i])) }; let v = ss(0.28, 0.72, m[i]); if q == 1 { skm[i] = max(skm[i], v * (palm ? 1 : 1 - cloth[i])); if palm { cloth[i] *= 1 - v } } else if q == 2 { hair[i] = max(hair[i], m[i] * (0.3 + 0.7 * hairy(i))) } else { cloth[i] = max(cloth[i], v * (1 - (skm[i] > 0.8 ? tight(i) : 0))) } } }
        }
        // 长发没选全的部分：从已选头发出发，沿发色连通地向下生长（衣服选得很明确的地方不进入）
        do { var q: [Int] = [], on = [Bool](repeating: false, count: n), hd = 0; for i in 0..<n where hair[i] > 0.6 && per[i] > 0.5 { on[i] = true; q.append(i) }
            while hd < q.count { let i = q[hd]; hd += 1; let x = i % w; for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < n && !on[j] && abs(j % w - x) <= 1 && per[j] > 0.5 && !face[j] && hairy(j) > 0.45 && !(clothClear && cloth[j] > 0.85) {
                let pj = pt(j); guard used.contains(where: { let l = $0.loc(pj); return abs(l.x) < 5.5 && l.y > -10.5 }) else { continue }; on[j] = true; q.append(j) } }
            for i in 0..<n where on[i] { hair[i] = max(hair[i], min(1, hairy(i) * 1.5)) } }
        // 仍没有归类的大片：再问几次
        for i in 0..<n where per[i] > 0.05 { sl[i] = skinLike(i) }
        for _ in 0..<4 { var left = [Float](repeating: 0, count: n); for i in 0..<n where !face[i] { left[i] = per[i] * (1 - ss(0.35, 0.65, max(cloth[i], hair[i], skm[i]))) }
            let b = Analysis.box(left, w, h, R); var bi = -1, bv: Float = 0.75; for i in stride(from: 0, to: n, by: 3) where b[i] > bv { bv = b[i]; bi = i }; guard bi >= 0 else { break }
            let p = pt(bi), near = used.min { ($0.c - p).len < ($1.c - p).len }!
            if let m = best([[near.at(0, -0.3)], [near.at(0, -0.3)] + tops.prefix(1)].map { Segmenter.Prompt(pos: [p], neg: $0, rect: full) }, need: [p], avoid: [near.at(0, 0.6), near.at(-0.45, -0.55), near.at(0.45, -0.55)], clear: 0.45) {
                let q = kind(m, left)
                for i in 0..<n { let v = ss(0.28, 0.72, m[i]) * left[i]; if q == 1 { skm[i] = max(skm[i], v) } else if q == 2 { hair[i] = max(hair[i], v) } else { cloth[i] = max(cloth[i], v) } } }
            for y in max(0, bi / w - R * 2)...min(h - 1, bi / w + R * 2) { for x in max(0, bi % w - R * 2)...min(w - 1, bi % w + R * 2) { let i = y * w + x; if max(cloth[i], hair[i], skm[i]) < 0.5 { if hairy(i) > 0.6 { hair[i] = max(hair[i], left[i]) } else if rough(i) < 0.055 && sl[i] > 0.5 { skm[i] = max(skm[i], left[i]) } else { cloth[i] = max(cloth[i], left[i]) } } } } }

        // —— 三类按概率竞争，颜色作旁证
        let nearH = Analysis.box(hair.map { ss(0.3, 0.7, $0) }, w, h, max(2, Int(ewk * 0.45)))
        // 脖子，以及与裸露皮肤相连、平滑且正是肤色的地方：一定是皮肤，模型有时会把它们并进衣服
        let nearS = Analysis.box((0..<n).map { skm[$0] > 0.6 && cloth[$0] < 0.4 ? 1 : 0 }, w, h, R * 2); var sureP = [Float](repeating: 0, count: n)
        for f in used { let cy = f.loc(f.chin).y, c = f.chin * k, d = ewk * 1.7; for y in max(0, h - 1 - Int(c.y + d))...max(0, min(h - 1, h - 1 - Int(c.y - d))) { for x in max(0, Int(c.x - d))...max(0, min(w - 1, Int(c.x + d))) { let i = y * w + x, l = f.loc(pt(i)), cx = f.loc(f.chin).x
            if l.y < cy + 0.15, l.y > cy - 1.15, abs(l.x - cx) < 0.95 { sureP[i] = ss(0.3, 0.6, sl[i]) * (1 - hairy(i) * (1 - ss(0.5, 0.8, sl[i]))) * (1 - ss(0.1, 0.2, rough(i))) } } } }
        for i in 0..<n where !face[i] && cloth[i] > 0.1 && solid[i] < 0.5 && nearS[i] > 0.06 { sureP[i] = max(sureP[i], ss(0.7, 0.9, sl[i]) * (1 - ss(0.035, 0.055, rough(i))) * min(1, nearS[i] * 6)) }
        var skin = [Float](repeating: 0, count: n)
        for i in 0..<n where per[i] > 0.01 {
            let hl = hairLike(i), f = face[i], dark = 1 - ss(0.5, 0.75, sy[i] / skinY), g = sl[i] * (f ? 1 : 1 - 0.75 * hl * dark), C = cloth[i] * (1 - ss(0.45, 0.8, hair[i]) * (0.4 + 0.6 * hl)) * (!f && skm[i] > 0.35 && sl[i] > 0.6 ? 1 - 0.85 * (1 - ss(0.04, 0.065, rough(i))) : 1)
            let H = max(ss(0.2, 0.8, hair[i]) * (0.55 + 0.45 * max(hl, 1 - g)), hl * (1 - g) * min(1, nearH[i] * 5) * 0.8 * (1 - 0.6 * C)) * (f ? ss(0.45, 0.8, max(hair[i], 0)) * 0.4 + 0.6 * (1 - g) : 1)
            let S = f ? max(0.7 * (1 - ss(0.5, 0.85, hair[i])), g) : skm[i] * (0.25 + 0.75 * g) * (1 - 0.85 * ss(0.35, 0.75, hair[i]))
            let S1 = max(S, sureP[i] * 0.9), C1 = C * (1 - 0.9 * sureP[i]), a = S1 * S1, b = H * H, c = C1 * C1, t = a + b + c + 0.012 // 末项：首饰、手表等哪类都不像的
            skin[i] = per[i] * a / t; hair[i] = per[i] * b / t; cloth[i] = per[i] * c / t
        }
        return Parts(person: per, skin: skin, hair: hair, cloth: cloth)
    }
}

extension Analysis {
    /// 指甲：在每个指尖附近的小画面里让模型抠出甲面；形状或大小不合理的宁可不涂
    func nailMask(_ img: CIImage, _ w: Int, _ h: Int) -> [UInt8] {
        var o = [UInt8](repeating: 0, count: w * h); let k = Double(w) / size.width, full = CGRect(origin: .zero, size: size); var ps: [Segmenter.Prompt] = [], info: [(V2, V2, Double)] = []
        for hd in hands { for f in Hand.fingers { guard let tip = hd.pts[f[3]], let dip = hd.pts[f[2]] else { continue }; let L = (tip - dip).len; guard L > 7 else { continue }; let d = (tip - dip) / L, c = tip - d * (L * 0.15), R = max(L * 1.5, 22), r = CGRect(x: c.x - R, y: c.y - R, width: 2 * R, height: 2 * R).intersection(full).integral.intersection(full); guard r.width > 20, r.height > 20 else { continue }
            ps.append(Segmenter.Prompt(pos: [tip - d * (L * 0.12)], neg: [dip - d * (L * 0.1), dip + d * (L * 0.25)], rect: r)); info.append((tip, d, L)) } }
        for (m, (tip, d, L)) in zip(Segmenter.run(img, ps, w, h), info) { guard let m else { continue }; var a = 0.0, cx = 0.0, cy = 0.0, far = 0.0
            let bx = CGRect(x: (tip.x - L * 1.6) * k, y: Double(h) - (tip.y + L * 1.6) * k, width: L * 3.2 * k, height: L * 3.2 * k).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h)); if bx.isEmpty { continue }
            for y in Int(bx.minY)..<Int(bx.maxY) { for x in Int(bx.minX)..<Int(bx.maxX) where m[y * w + x] > 0.5 { let p = V2((Double(x) + 0.5) / k, (Double(h - 1 - y) + 0.5) / k); a += 1; cx += p.x; cy += p.y; if simd_dot(p - tip, d) < -L * 0.95 || (p - tip).len > L * 1.15 { far += 1 } } }
            let ar = a / (k * k * L * L); if a < 8 || ar < 0.03 || ar > 0.62 || far / a > 0.12 || (V2(cx / a, cy / a) - tip).len > L * 0.75 { continue }
            for y in Int(bx.minY)..<Int(bx.maxY) { for x in Int(bx.minX)..<Int(bx.maxX) { let v = m[y * w + x]; if v > 0.25 { o[y * w + x] = max(o[y * w + x], UInt8(min(1, max(0, (v - 0.3) / 0.4)) * 255)) } } } }
        return o
    }
}
