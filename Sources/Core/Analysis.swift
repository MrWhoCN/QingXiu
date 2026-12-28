import Foundation
import CoreImage
import Vision
import simd
import Accelerate

public typealias V2 = SIMD2<Double>
extension CGPoint { var v: V2 { V2(Double(x), Double(y)) } }
extension V2 { var cg: CGPoint { CGPoint(x: x, y: y) }; var len: Double { simd_length(self) }; var perp: V2 { V2(-y, x) } }
@inline(__always) func mixd(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
@inline(__always) func mix2(_ a: V2, _ b: V2, _ t: Double) -> V2 { a + (b - a) * t }
@inline(__always) func sstep(_ a: Double, _ b: Double, _ x: Double) -> Double { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
func centroid(_ p: [V2]) -> V2 { p.isEmpty ? .zero : p.reduce(.zero, +) / Double(p.count) }

/// 单张人脸。坐标单位：分析图像素（左下原点）
public struct Face {
    public var box: CGRect
    public var contour: [V2], eyeL: [V2], eyeR: [V2], browL: [V2], browR: [V2], nose: [V2], outer: [V2], inner: [V2]
    public var pupilL: V2, pupilR: V2
    public var quality = 0.0
    // 局部坐标系
    public var c = V2.zero, u = V2(1, 0), v = V2(0, 1), ew = 1.0, fw = 1.0, fh = 1.0
    public var skinYCC = SIMD3<Double>(0.6, 0, 0)
    func at(_ a: Double, _ b: Double) -> V2 { c + u * (a * ew) + v * (b * ew) }
    func loc(_ p: V2) -> V2 { V2(simd_dot(p - c, u), simd_dot(p - c, v)) / ew }
    public var chin: V2 { contour.min { simd_dot($0, v) < simd_dot($1, v) } ?? c - v * fh }
    func eyeW(_ e: [V2]) -> Double { let x = e.map { simd_dot($0, u) }; return (x.max() ?? 1) - (x.min() ?? 0) }
    public func openness(_ e: [V2]) -> Double { let y = e.map { simd_dot($0, v) }; return ((y.max() ?? 0) - (y.min() ?? 0)) / max(1e-6, eyeW(e)) }
    public var eyesClosed: Bool { max(openness(eyeL), openness(eyeR)) < 0.11 } // 眯眼笑约 0.15 以上，真正闭眼约 0.05
    public var top: V2 { at(0, 1.45) }
    public init(box: CGRect, contour: [V2], eyeL: [V2], eyeR: [V2], browL: [V2], browR: [V2], nose: [V2], outer: [V2], inner: [V2], pupilL: V2?, pupilR: V2?) {
        self.box = box; self.contour = contour; self.nose = nose; self.outer = outer; self.inner = inner
        var a = centroid(eyeL), b = centroid(eyeR); let mouth = centroid(outer)
        var up = (a + b) / 2 - mouth; up /= max(1e-6, up.len); let uu = V2(up.y, -up.x)
        let sw = simd_dot(a, uu) > simd_dot(b, uu); if sw { swap(&a, &b) }
        self.eyeL = sw ? eyeR : eyeL; self.eyeR = sw ? eyeL : eyeR
        let bs = simd_dot(centroid(browL), uu) > simd_dot(centroid(browR), uu)
        self.browL = bs ? browR : browL; self.browR = bs ? browL : browR
        let pa = pupilL ?? a, pb = pupilR ?? b
        let ps = simd_dot(pa, uu) > simd_dot(pb, uu); self.pupilL = ps ? pb : pa; self.pupilR = ps ? pa : pb
        u = b - a; ew = max(1, u.len); u /= ew; v = V2(-u.y, u.x); c = (a + b) / 2
        // 轮廓从画面左侧到右侧
        if let f = contour.first, let l = contour.last, simd_dot(f, u) > simd_dot(l, u) { self.contour.reverse() }
        let xs = contour.map { simd_dot($0, u) }; fw = max(1, (xs.max() ?? 1) - (xs.min() ?? 0))
        fh = max(1, simd_dot(c - chin, v))
    }
}
public struct Body {
    public var j: [String: V2]
    subscript(k: String) -> V2? { j[k] }
}
public struct Hand { public var pts: [String: V2] }

public final class Analysis {
    var skyline = 0.5
    /// 画面里真的有人：遮罩是空的（纯风景）不算
    public var hasPerson: Bool { share > 0.002 }
    var share = 0.0 // 人物占画面的比例
    public var size: CGSize                         // 分析图尺寸
    public var faces: [Face] = [], bodies: [Body] = [], hands: [Hand] = []
    public var m1 = CIImage.black, m2 = CIImage.black // (人物, 皮肤, 头发) (衣服, 天空, 0)
    var person: [UInt8] = [], mw = 0, mh = 0          // CPU 端人物遮罩，量肢体宽度用
    var hairCols: [Int: CIVector] = [:]
    var base: CIImage? // 分析用的画面，按需精细识别（如指甲）时再用
    public var sharpness = 0.0, brightness = 0.0, aesthetics = 0.0
    lazy var tiles: [FaceTile] = faces.map { FaceTile($0) }
    lazy var region: CIImage = drawRegions()          // (手, 脚, 指甲)
    public init(size: CGSize) { self.size = size }

    func personAt(_ p: V2) -> Bool {
        guard mw > 0 else { return false }
        let x = Int(p.x / size.width * Double(mw)), y = Int((1 - p.y / size.height) * Double(mh))
        return x >= 0 && y >= 0 && x < mw && y < mh && person[y * mw + x] > 127
    }
    /// 人物在画面里的最高 / 最低位置（分析图坐标，左下原点）
    func personSpan() -> (Double, Double)? {
        guard mw > 0 else { return nil }; var a = -1, b = -1
        for y in 0..<mh { var c = 0; for x in 0..<mw where person[y * mw + x] > 127 { c += 1 }; if c > max(2, mw / 200) { if a < 0 { a = y }; b = y } }
        return a < 0 ? nil : ((1 - Double(a) / Double(mh)) * size.height, (1 - Double(b + 1) / Double(mh)) * size.height)
    }
    /// 沿法线方向量出肢体半宽
    func halfWidth(_ p: V2, _ n: V2, cap: Double) -> Double {
        func go(_ s: Double) -> Double { var d = 0.0; let st = max(1, cap / 60); while d < cap && personAt(p + n * (s * d)) { d += st }; return d }
        let a = go(1), b = go(-1); let r = min(a, b) * 0.5 + max(a, b) * 0.5
        return r < cap * 0.08 ? cap * 0.5 : min(r, cap)
    }

    public static func run(_ src: Source) -> Analysis {
        let s = 2048 / max(src.size.width, src.size.height), scale = min(1, Double(s))
        return run(image: GPU.bake(src.image(Source.RawKey(scale: scale)), CGRect(x: 0, y: 0, width: (src.size.width * scale).rounded(), height: (src.size.height * scale).rounded())))
    }
    public static func run(image img: CIImage, quick: Bool = false) -> Analysis {
        let W = Int(img.extent.width), H = Int(img.extent.height), a = Analysis(size: img.extent.size)
        guard let cg = GPU.ctx.createCGImage(img, from: img.extent, format: .RGBA8, colorSpace: GPU.srgb) else { return a }
        let h = VNImageRequestHandler(cgImage: cg)
        let lm = VNDetectFaceLandmarksRequest(), q = VNDetectFaceCaptureQualityRequest(), bp = VNDetectHumanBodyPoseRequest(), hp = VNDetectHumanHandPoseRequest(), ps = VNGeneratePersonSegmentationRequest()
        lm.constellation = .constellation76Points; hp.maximumHandCount = 8; ps.qualityLevel = .accurate; ps.outputPixelFormat = kCVPixelFormatType_OneComponent8
        let ae = VNCalculateImageAestheticsScoresRequest()
        for r in [lm, q, bp, hp, ps, ae] as [VNRequest] { do { try h.perform([r]) } catch { NSLog("vision: \(type(of: r)) \(error.localizedDescription)") } }
        a.aesthetics = Double(ae.results?.first?.overallScore ?? 0)
        let sz = CGSize(width: W, height: H)
        for f in lm.results ?? [] {
            guard let l = f.landmarks, f.boundingBox.width * Double(W) > 24 else { continue }
            func g(_ r: VNFaceLandmarkRegion2D?) -> [V2] { r?.pointsInImage(imageSize: sz).map { $0.v } ?? [] }
            let ct = g(l.faceContour), e1 = g(l.leftEye), e2 = g(l.rightEye), ol = g(l.outerLips)
            guard ct.count > 4, e1.count > 2, e2.count > 2, ol.count > 4 else { continue }
            var face = Face(box: VNImageRectForNormalizedRect(f.boundingBox, W, H), contour: ct, eyeL: e1, eyeR: e2, browL: g(l.leftEyebrow), browR: g(l.rightEyebrow), nose: g(l.nose), outer: ol, inner: g(l.innerLips), pupilL: g(l.leftPupil).first, pupilR: g(l.rightPupil).first)
            face.quality = (q.results ?? []).filter { $0.boundingBox.intersects(f.boundingBox) }.compactMap { $0.faceCaptureQuality }.map(Double.init).max() ?? 0
            a.faces.append(face)
        }
        a.faces.sort { $0.c.x < $1.c.x }
        for b in bp.results ?? [] {
            var j: [String: V2] = [:]
            let names: [(VNHumanBodyPoseObservation.JointName, String)] = [(.nose, "nose"), (.neck, "neck"), (.root, "root"), (.leftShoulder, "sL"), (.rightShoulder, "sR"), (.leftElbow, "eL"), (.rightElbow, "eR"), (.leftWrist, "wL"), (.rightWrist, "wR"), (.leftHip, "hL"), (.rightHip, "hR"), (.leftKnee, "kL"), (.rightKnee, "kR"), (.leftAnkle, "aL"), (.rightAnkle, "aR")]
            for (n, k) in names { if let p = try? b.recognizedPoint(n), p.confidence > (k.hasPrefix("k") || k.hasPrefix("a") ? 0.1 : 0.25) { j[k] = V2(p.x * Double(W), p.y * Double(H)) } }
            if j.count >= 4 { a.bodies.append(Body(j: j)) }
        }
        for o in hp.results ?? [] {
            guard let pts = try? o.recognizedPoints(.all) else { continue }
            var d: [String: V2] = [:]
            for (n, p) in pts where p.confidence > 0.3 { d[Hand.key(n)] = V2(p.location.x * Double(W), p.location.y * Double(H)) }
            if d.count >= 8 { a.hands.append(Hand(pts: d)) }
        }
        a.buildMasks(img, ps.results?.first?.pixelBuffer, quick)
        a.findAnkles(); if !quick { a.base = img }; return a
    }

    func buildMasks(_ img: CIImage, _ pb: CVPixelBuffer?, _ quick: Bool = false) {
        let ai = !quick && Segmenter.ready, s = min(1, (ai ? 1536 : 1024) / max(size.width, size.height)), w = max(8, Int(size.width * s)), h = max(8, Int(size.height * s)), n = w * h
        let small = img.fit(CGSize(width: w, height: h)), px = GPU.rgba8(small, w, h)
        var per = [Float](repeating: 0, count: n)
        if let pb {
            let m = GPU.rgba8(CIImage(cvPixelBuffer: pb, options: [.colorSpace: NSNull()]).fit(CGSize(width: w, height: h)), w, h, space: nil)
            for i in 0..<n { per[i] = Float(m[i * 4]) / 255 }
        }
        person = per.map { UInt8($0 * 255) }; mw = w; mh = h; share = Double(person.reduce(0) { $0 + ($1 > 127 ? 1 : 0) }) / Double(max(1, person.count))
        var Y = [Float](repeating: 0, count: n), U = Y, V = Y
        for i in 0..<n {
            let r = Float(px[i * 4]) / 255, g = Float(px[i * 4 + 1]) / 255, b = Float(px[i * 4 + 2]) / 255
            Y[i] = 0.299 * r + 0.587 * g + 0.114 * b; U[i] = 0.564 * (b - Y[i]); V[i] = 0.713 * (r - Y[i])
        }
        let k = Double(w) / size.width
        func idx(_ p: V2) -> Int? { let x = Int(p.x * k), y = h - 1 - Int(p.y * k); return x >= 0 && y >= 0 && x < w && y < h ? y * w + x : nil }
        func med(_ a: [Float]) -> Float { a.sorted()[a.count / 2] }
        // —— 皮肤：归一化色度（除以亮度，阴影里也稳定）+ 局部纹理 + 从平滑核心区生长
        struct M { var u, v, su, sv: Float }
        var nu = [Float](repeating: 0, count: n), nv = nu
        for i in 0..<n { nu[i] = U[i] / (Y[i] + 0.06); nv[i] = V[i] / (Y[i] + 0.06) }
        let ewk = max(6, (faces.map { $0.ew }.max() ?? max(size.width, size.height) * 0.05) * k)
        func sdev(_ a: [Float], _ r: Int) -> ([Float], [Float]) { // 均值、标准差
            let m = Analysis.box(a, w, h, r), q = Analysis.box(a.map { $0 * $0 }, w, h, r); var s = m; for i in 0..<n { s[i] = max(0, q[i] - m[i] * m[i]).squareRoot() }; return (m, s) }
        let rr = max(2, Int(ewk * 0.07)), (mY, sY) = sdev(Y, rr), (mU, sU) = sdev(nu, rr), (mV, sV) = sdev(nv, rr)
        var skins: [M] = []
        for (fi, f) in faces.enumerated() {
            var ids: [Int] = []
            for a in stride(from: -0.8, through: 0.8, by: 0.05) { for b in stride(from: -0.95, through: -0.35, by: 0.05) where abs(a) > 0.3 { if let i = idx(f.at(a, b)) { ids.append(i) } } }
            for a in stride(from: -0.4, through: 0.4, by: 0.05) { for b in stride(from: 0.55, through: 0.9, by: 0.05) { if let i = idx(f.at(a, b)) { ids.append(i) } } }
            guard ids.count > 20 else { continue }
            let mu = med(ids.map { nu[$0] }), mv = med(ids.map { nv[$0] }), my = med(ids.map { Y[$0] })
            let su = med(ids.map { abs(nu[$0] - mu) }) * 1.48, sv = med(ids.map { abs(nv[$0] - mv) }) * 1.48
            skins.append(M(u: mu, v: mv, su: max(0.026, min(0.045, su * 1.7)), sv: max(0.032, min(0.055, sv * 1.7))))
            faces[fi].skinYCC = SIMD3(Double(my), Double(med(ids.map { U[$0] })), Double(med(ids.map { V[$0] })))
        }
        func g1(_ m: M, _ u: Float, _ v: Float) -> Float { let a = (u - m.u) / m.su, b = (v - m.v) / m.sv; return exp(-0.5 * max(0, a * a + b * b - 0.8)) }
        func sp(_ u: Float, _ v: Float) -> Float { var r: Float = 0; for m in skins { r = max(r, g1(m, u, v)) }; return r }
        let minY = Float(faces.map { $0.skinYCC.x }.min() ?? 0.5)
        var skP = [Float](repeating: 0, count: n), inFace = [Bool](repeating: false, count: n), core = inFace
        for y in 0..<h { for x in 0..<w { let i = y * w + x; guard per[i] > 0.02, !skins.isEmpty else { continue }
            let pt = V2(Double(x) / k, Double(h - 1 - y) / k); for f in faces { let l = f.loc(pt), cy = f.loc(f.chin).y; if (l.x / 1.15) * (l.x / 1.15) + pow((l.y - (1.35 + cy) / 2) / ((1.35 - cy) / 2), 2) < 1 { inFace[i] = true } }
            if inFace[i] { let m0 = skins[0], yy = Double(Y[i] / minY)
                let strict = sp(nu[i], nv[i]) * Float(sstep(0.3, 0.55, yy)), loose = g1(M(u: m0.u, v: m0.v, su: 0.075, sv: 0.09), nu[i], nv[i]) * Float(sstep(0.6, 0.85, yy))
                skP[i] = min(1, max(strict, loose) * 1.15); core[i] = skP[i] > 0.4 } } }
        let parts = ai ? segment(img, per, Y, U, V, w, h) : nil; let old = parts == nil
        // 每个部位各自取样、各自生长；躯干没有种子，默认是衣服
        let R2 = max(3, Int(ewk * 0.2)), (_, bU) = sdev(nu, R2), (_, bV) = sdev(nv, R2)
        struct Grp { var m: M; var y: Float; var seeds: [Int]; var c: V2; var lim: Double; var hand: Bool; var bones: [(V2, V2, Double)] = [] }
        func near(_ p: V2, _ bs: [(V2, V2, Double)]) -> Bool { bs.contains { a, b, r in let d = b - a, t = min(1, max(0, simd_dot(p - a, d) / max(1e-6, simd_dot(d, d)))); return (p - a - d * t).len < r } }
        var grps: [Grp] = []
        if old, let f0 = skins.first { let fy = Float(faces[0].skinYCC.x)
            func add(_ pts: [V2], _ c: V2, _ lim: Double, hand: Bool = false, neck: Bool = false, maxTex: Float = 0.02, bones: [(V2, V2, Double)] = []) {
                var ids = pts.compactMap(idx).filter { per[$0] > 0.6 && sY[$0] < (hand ? 0.1 : 0.035) && (hand || (neck ? sU[$0] + sV[$0] < 0.035 : bU[$0] + bV[$0] < maxTex)) && hypotf(nu[$0] - f0.u, (nv[$0] - f0.v) * 0.8) < (hand ? 0.16 : 0.085) && Y[$0] > fy * 0.3 }
                guard ids.count > 5, Double(ids.count) > Double(pts.count) * (neck ? 0.05 : hand ? 0.15 : maxTex > 0.03 ? 0.12 : 0.3) else { return }
                let mu = med(ids.map { nu[$0] }), mv = med(ids.map { nv[$0] }), my = med(ids.map { Y[$0] }); ids = ids.filter { abs(nu[$0] - mu) < 0.04 && abs(nv[$0] - mv) < 0.045 }
                if ids.count > 4 { grps.append(Grp(m: M(u: mu, v: mv, su: hand ? 0.034 : 0.024, sv: hand ? 0.044 : 0.03), y: my, seeds: ids, c: c, lim: lim, hand: hand, bones: bones)) }
            }
            for f in faces { // 脖子：从下巴朝身体的脖子关键点取样；没有关键点时竖直向下
                let nk = bodies.compactMap { $0.j["neck"] }.min { ($0 - f.chin).len < ($1 - f.chin).len }, ch = f.chin
                var d = nk.map { $0 - ch } ?? V2(0, -f.ew); if d.len < f.ew * 0.3 || d.len > f.ew * 4 || d.y > 0 { d = V2(0, -f.ew) }; d = simd_normalize(d); let q = V2(-d.y, d.x)
                add(stride(from: -0.7, through: 0.7, by: 0.06).flatMap { a in stride(from: 0.12, through: 0.8, by: 0.06).map { ch + q * (a * f.ew) + d * ($0 * f.ew) } }, ch + d * (f.ew * 0.5), f.ew * 4.5, neck: true) }
            for hd in hands { var p: [V2] = []; for q in Hand.fingers { for z in 0..<3 { if let a = hd.pts[q[z]], let b = hd.pts[q[z + 1]] { for t in stride(from: 0.0, to: 1.0, by: 0.25) { p.append(mix2(a, b, t)) } } } }
                if let wr = hd.pts["wrist"], let mm = hd.pts["m1"] ?? hd.pts["i1"] ?? hd.pts["l1"] { for t in stride(from: 0.2, to: 1.0, by: 0.1) { p.append(mix2(wr, mm, t)) } }; var bn: [(V2, V2, Double)] = []; for q in Hand.fingers { let c = (["wrist"] + q).compactMap { hd.pts[$0] }; for (a, b) in zip(c, c.dropFirst()) { bn.append((a, b, hd.scale * 0.75)) } }
                if let wr = hd.pts["wrist"], let el = bodies.flatMap({ b in ["eL", "eR"].compactMap { b[$0] } }).min(by: { ($0 - wr).len < ($1 - wr).len }), (el - wr).len < hd.scale * 14 { bn.append((wr, mix2(wr, el, 0.35), hd.scale * 1.1)) } // 手常搭在衣服上，只允许在手骨附近生长
                add(p, centroid(Array(hd.pts.values)), hd.scale * 5.5, hand: true, bones: bn) }
            for b in bodies { for (x, y) in [("hL", "kL"), ("hR", "kR"), ("kL", "aL"), ("kR", "aR"), ("eL", "wL"), ("eR", "wR"), ("sL", "eL"), ("sR", "eR")] { if let p = b[x], let q = b[y] { add(stride(from: 0.35, through: 0.95, by: 0.03).map { mix2(p, q, $0) }, mix2(p, q, 0.5), (q - p).len * (x.hasPrefix("h") || x.hasPrefix("k") ? 2.8 : 1.6), bones: [(p - (q - p) * 0.35, q + (q - p) * 0.35, (q - p).len * 0.42)]) } } }
            // 肩和锁骨：露肩、低领时这里是皮肤，常被头发隔成孤立的一块
            for b in bodies { guard let nk = b["neck"], let l = b["sL"], let r = b["sR"] else { continue }; let W = max((l - r).len, 1)
                for (sh, el) in [(l, b["eL"]), (r, b["eR"])] { guard let el, grps.contains(where: { !$0.hand && !$0.bones.isEmpty && near(mix2(sh, el, 0.85), $0.bones) }) else { continue } // 同侧手臂裸露才认
                    let d = simd_normalize(el - sh)
                    let pts = stride(from: -0.05, through: 0.3, by: 0.05).flatMap { t in stride(from: -0.08, through: 0.08, by: 0.04).map { sh + d * (t * W) + V2(-d.y, d.x) * ($0 * W) } }
                    add(pts, sh, W * 0.7, maxTex: 0.036, bones: [(sh - d * (W * 0.12), sh + d * (W * 0.5), W * 0.24)])
                    let col = stride(from: 0.15, through: 0.8, by: 0.06).flatMap { t in stride(from: 0.02, through: 0.2, by: 0.05).map { mix2(nk, sh, t) - V2(0, $0 * W) } }
                    add(col, mix2(nk, sh, 0.5), W * 0.8, bones: [(nk, sh, W * 0.34)]) } }
            // 关键点缺失时：大片平滑、亮度接近脸部、颜色接近肤色的区域
            var seen = [Bool](repeating: false, count: n); let need = Int(ewk * ewk * 1.1)
            func cand(_ i: Int) -> Bool { per[i] > 0.7 && !inFace[i] && bU[i] + bV[i] < 0.021 && sY[i] < 0.022 && Y[i] > fy * 0.72 && Y[i] < fy * 1.7 && hypotf(nu[i] - f0.u, (nv[i] - f0.v) * 0.8) < 0.075 && nv[i] - nu[i] > min(0.07, (f0.v - f0.u) * 0.45) }
            var comps: [(m: M, y: Float, tex: Float, ids: [Int])] = []
            for s0 in 0..<n where !seen[s0] && cand(s0) { var st = [s0], comp: [Int] = []; seen[s0] = true
                while let i = st.popLast() { comp.append(i); let x = i % w; for q in [i - 1, i + 1, i - w, i + w] where q >= 0 && q < n && !seen[q] && abs(q % w - x) <= 1 && cand(q) { seen[q] = true; st.append(q) } }
                if comp.count > need / 8 { comps.append((M(u: med(comp.map { nu[$0] }), v: med(comp.map { nv[$0] }), su: 0.024, sv: 0.03), med(comp.map { Y[$0] }), med(comp.map { bU[$0] + bV[$0] }), comp)) } }
            // 大片且很平滑的先认定；小片只在颜色、亮度与已认定的皮肤接近时才接受
            let big = comps.filter { $0.ids.count > need && $0.tex < 0.0125 }; let known = big.map { ($0.m, $0.y) } + grps.map { ($0.m, $0.y) }
            for c in comps where big.contains(where: { $0.ids[0] == c.ids[0] }) || (c.tex < 0.015 && known.contains { abs($0.0.u - c.m.u) < 0.018 && abs($0.0.v - c.m.v) < 0.022 && abs($0.1 / c.y - 1) < 0.2 }) {
                grps.append(Grp(m: c.m, y: c.y, seeds: c.ids, c: .zero, lim: 1e9, hand: false)) }
        }
        for g in grps { var q = g.seeds, hd = 0; var mk = [Bool](repeating: false, count: n); for i in q { mk[i] = true }
            var stop = Int.max, ring = 0, end = q.count; if g.lim > 1e8 { stop = max(2, Int(ewk * 0.45)) } // 按颜色找到的大片皮肤已基本完整，一小圈以外要求更严，免得漫到颜色相近的衣服上
            while hd < q.count { if hd == end { ring += 1; end = q.count; }; let far = ring >= stop; let i = q[hd]; hd += 1; let x = i % w
                for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < n && !mk[j] && abs(j % w - x) <= 1 && per[j] > 0.4 && !inFace[j] {
                    if g.lim < 1e8 { let pj = V2(Double(j % w) / k, Double(h - 1 - j / w) / k); if (pj - g.c).len > g.lim || (!g.bones.isEmpty && !near(pj, g.bones)) { continue } }
                    let r = Y[j] / g.y, lo: Float = g.hand ? 0.45 : 0.55; if r < lo || r > 1.7 || sU[j] + sV[j] > (g.hand ? 0.12 : 0.05) || sY[j] > (g.hand ? 0.11 : 0.06) { continue }
                    if far && (r < 0.86 || r > 1.25 || sY[j] > 0.022 || sU[j] + sV[j] > 0.022) { continue }
                    if g1(g.m, nu[j], nv[j]) > (far ? 0.7 : 0.42) { mk[j] = true; q.append(j) } } }
            // 边缘的 skP 用本部位模型，供下一步向外补一圈
            for i in q { core[i] = true; skP[i] = 1 }
            let R = rr * 2; var fr = q.filter { let i = $0, x = i % w; return x > 0 && x < w - 1 && i >= w && i < n - w && !(mk[i - 1] && mk[i + 1] && mk[i - w] && mk[i + w]) }
            for _ in 0..<R { var nx: [Int] = []; for i in fr { let x = i % w; for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < n && !mk[j] && abs(j % w - x) <= 1 && per[j] > 0.05 && !inFace[j] { mk[j] = true; let e = min(1, g1(M(u: g.m.u, v: g.m.v, su: 0.036, sv: 0.045), nu[j], nv[j]) * 1.2) * (Y[j] / g.y > 0.4 ? 1 : 0); if e > 0.3 { skP[j] = max(skP[j], e); nx.append(j) } } }; fr = nx } }
        // 从核心区向外补回边缘
        var reach = core.map { $0 ? Int32(0) : Int32.max }
        do { var q = (0..<n).filter { core[$0] }, hd = 0; let maxd = Int32(Double(rr) * 1.7)
            while hd < q.count { let i = q[hd]; hd += 1; let d = reach[i] + 1; if d > maxd { continue }; let x = i % w
                for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < n && reach[j] > d && abs(j % w - x) <= 1 && skP[j] > 0.25 { reach[j] = d; q.append(j) } } }
        for i in 0..<n where reach[i] == .max { skP[i] = 0 }

        // —— 头发：头顶取样，沿发色向下生长，两轮自适应更新颜色模型（受光和背光的发丝都能包含）
        var hrP = [Float](repeating: 0, count: n)
        for (fi, f) in faces.enumerated() {
            let sm = f.skinYCC, chinB = f.loc(f.chin).y - 0.6; var hs: [Int] = []
            func l0(_ j: Int) -> Double { f.loc(V2(Double(j % w) / k, Double(h - 1 - j / w) / k)).y }
            for a in stride(from: -1.3, through: 1.3, by: 0.07) { for b in stride(from: 1.1, through: 2.6, by: 0.07) { if let i = idx(f.at(a, b)), per[i] > 0.7, skP[i] < 0.3 || Y[i] < Float(sm.x) * 0.55, !(inFace[i] && b < 1.3) { hs.append(i) } } }
            guard hs.count > 12 else { continue }
            var hy = med(hs.map { Y[$0] }), hu = med(hs.map { nu[$0] }), hv = med(hs.map { nv[$0] })
            hs = hs.filter { abs(Y[$0] - hy) < 0.16 }; guard hs.count > 10 else { continue }
            hairCols[fi] = { let a = Double(med(hs.map { Y[$0] })), b = Double(med(hs.map { U[$0] })), c = Double(med(hs.map { V[$0] })); return CIVector(x: a + c / 0.713, y: a - (0.299 * c / 0.713 + 0.114 * b / 0.564) / 0.587, z: a + b / 0.564, w: 1) }()
            var up: Float = 0.2, su: Float = 0.12, sv: Float = 0.12
            for pass in 0..<2 {
                func pr(_ i: Int) -> Float { // 很暗时色度不可靠，降低其权重
                    let a = (nu[i] - hu) / su, b = (nv[i] - hv) / sv, cw = min(1, Y[i] / 0.16), c = Y[i] > hy ? (Y[i] - hy) / up : (hy - Y[i]) / 0.25; return exp(-0.5 * ((a * a + b * b) * cw + c * c)) }
                var mark = [Bool](repeating: false, count: n), q = hs; for i in q { mark[i] = true }; var hd = 0
                while hd < q.count { let i = q[hd]; hd += 1; let x = i % w, y = i / w
                    for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < n && !mark[j] && abs(j % w - x) <= 1 && per[j] > 0.15 && reach[j] > Int32(rr / 2) {
                        let dx = (Double(x) / k - f.c.x) / f.ew, dy = (Double(h - 1 - y) / k - f.c.y) / f.ew; if abs(dx) > 4.5 || dy < -11 || dy > 3.6 || (l0(j) < chinB && mY[j] > hy + 0.11) || Y[j] > min(hy + 0.3, max(Float(sm.x) * 0.72, hy + 0.12)) { continue }
                        if inFace[j] { let e = f.loc(V2(Double(j % w) / k, Double(h - 1 - j / w) / k)); if abs(e.x) < 0.95 && e.y < 0.75 && e.y > -1.3 { continue } }
                        if pr(j) > 0.32 { mark[j] = true; q.append(j) } } }
                if pass == 0, q.count > 60 { let t = q.filter { Y[$0] > 0.1 }; hy = med(q.map { Y[$0] }); if t.count > 30 { hu = med(t.map { nu[$0] }); hv = med(t.map { nv[$0] }); su = max(0.09, min(0.17, med(t.map { abs(nu[$0] - hu) }) * 3)); sv = max(0.09, min(0.17, med(t.map { abs(nv[$0] - hv) }) * 3)) }; up = max(0.14, min(0.2, med(q.map { abs(Y[$0] - hy) }) * 5)) }
                else { for i in q { hrP[i] = max(hrP[i], min(1, pr(i) * 1.9 + (hs.contains(i) ? 0.3 : 0))) } }
            }
        }
        do { // 填补发丝间的小缝
            let r = max(1, Int(ewk * 0.05)), kk = vImagePixelCount(r * 2 + 1); var a = hrP.map { UInt8($0 * 255) }, b = a, z = a
            a.withUnsafeMutableBytes { p in b.withUnsafeMutableBytes { q in z.withUnsafeMutableBytes { t in func vb(_ m: UnsafeMutableRawBufferPointer) -> vImage_Buffer { vImage_Buffer(data: m.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w) }
                var A = vb(p), B = vb(q), Z = vb(t); vImageMax_Planar8(&A, &B, nil, 0, 0, kk, kk, 0); vImageMin_Planar8(&B, &Z, nil, 0, 0, kk, kk, 0) } } }
            // 额头以上、不是皮肤且颜色接近头发的部分都归入头发，补齐发际线
            for i in 0..<n where per[i] > 0.3 && skP[i] < 0.6 && hrP[i] < 1 { let pt = V2(Double(i % w) / k, Double(h - 1 - i / w) / k)
                for f in faces { let l = f.loc(pt); if l.y > 0.45, l.y < 3, abs(l.x) < 2.3, Double(Y[i]) < f.skinYCC.x * 0.82 { hrP[i] = max(hrP[i], (1 - skP[i] / 0.6) * Float(sstep(0.45, 0.7, l.y))) }
                    else if abs(l.x) > 0.7, abs(l.x) < 1.8, l.y > -1.6, l.y <= 0.45, Double(Y[i]) < f.skinYCC.x * 0.6 { hrP[i] = max(hrP[i], (1 - skP[i] / 0.6) * Float(sstep(0.7, 0.95, abs(l.x)))) } } }
            for i in 0..<n where !inFace[i] || hrP[i] > 0 { hrP[i] = max(hrP[i], Float(z[i]) / 255 * min(1, per[i] * 1.2)) }
        }
        var o1 = [UInt8](repeating: 255, count: n * 4), o2 = o1
        // 天空：从上边缘向下连通、平滑、偏蓝或高亮的区域
        if let q = parts { per = q.person; person = per.map { UInt8($0 * 255) } }
        var sky = [Float](repeating: 0, count: n)
        let ais = quick ? nil : skyAI(img, Y, U, V, per, w, h)
        if let ais { sky = ais; skyline = measureSkyline(ais, w, h) } else {
            func ok(_ i: Int) -> Bool { per[i] < 0.3 && ((U[i] > 0.02 && Y[i] > 0.25) || (Y[i] > 0.72 && abs(U[i]) < 0.06 && abs(V[i]) < 0.06)) }
            var st = (0..<w).filter(ok); st.forEach { sky[$0] = 1 }
            while let i = st.popLast() {
                let x = i % w, y = i / w
                for (xx, yy) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where xx >= 0 && yy >= 0 && xx < w && yy < h {
                    let q = yy * w + xx; if sky[q] == 0, abs(Y[q] - Y[i]) < 0.035, ok(q) { sky[q] = 1; st.append(q) }
                }
            }
        }
        if ais == nil { let ys = (0..<n).filter { sky[$0] > 0 }.map { Y[$0] }.sorted(); if ys.count > 20 { let lo = ys[ys.count / 2] - 0.2; for i in 0..<n where sky[i] > 0 && Y[i] < lo { sky[i] = 0 } } }
        if ais == nil, sky.contains(1) { Analysis.cutLand(&sky, Y, U, w, h); Analysis.refineSky(&sky, Y, U, V, per, w, h) }
        var ban = [Float](repeating: 0, count: n) // 只用于衣服遮罩，不影响磨皮
        // 手与脖子：颜色接近肤色就从衣服里排除，避免改衣服颜色时染到（阴影里的手偏红，所以容差放宽）
        if let sk0 = skins.first {
            let s2 = Double(w) / size.width
            let zone = Raster.gray(w, h, CGAffineTransform(scaleX: s2, y: s2), 1.5) { c in
                for b in bodies { for (p, q) in [("eL", "wL"), ("eR", "wR")] { if let a = b[p], let z = b[q] { let L = (z - a).len; Raster.poly(c, [z + (z - a) * 0.06, z + (z - a) * 0.5], L * 0.5) } } }
                for hd in hands { for f in Hand.fingers { Raster.poly(c, (["wrist"] + f).compactMap { hd.pts[$0] }, hd.scale * 0.55) } }
                for f in faces { if let nk = bodies.compactMap({ $0["neck"] }).min(by: { ($0 - f.chin).len < ($1 - f.chin).len }), (nk - f.chin).len < f.ew * 5 { Raster.poly(c, [f.chin, mix2(f.chin, nk, 0.6)], f.ew * 1.5) } }
            }
            for i in 0..<n where zone[i] > 60 && per[i] > 0.3 && hrP[i] < 0.5 { let a = (nu[i] - sk0.u) / sk0.su, b = (nv[i] - sk0.v) / sk0.sv; let q = a * a + b * b; if q < 7 && nv[i] > sk0.v - 1.2 * sk0.sv || (a < 0.6 && b > 0 && q < 40 && nv[i] > 0) { ban[i] = min(1, Float(zone[i]) / 160) } }
        }
        // 四肢兜底：人物分割漏掉的手臂、手、腿，用关键点区域 + 肤色补回
        if old, let sk0 = skins.first {
            let s2 = Double(w) / size.width
            func missed(_ a: V2, _ z: V2) -> Bool { let v = stride(from: 0.1, through: 0.9, by: 0.1).compactMap { idx(mix2(a, z, $0)) }.map { per[$0] }; return v.count > 3 && v.filter { $0 < 0.5 }.count * 4 >= v.count }
            let limb = Raster.gray(w, h, CGAffineTransform(scaleX: s2, y: s2), 1) { c in
                for b in bodies { for (p, q, r) in [("sL", "eL", 0.3), ("sR", "eR", 0.3), ("eL", "wL", 0.28), ("eR", "wR", 0.28), ("kL", "aL", 0.26), ("kR", "aR", 0.26), ("hL", "kL", 0.3), ("hR", "kR", 0.3)] { if let a = b[p], let z = b[q], missed(a, z) { Raster.poly(c, [a, z], (z - a).len * r * 1.6) } } }
                for hd in hands { for f in Hand.fingers { let q = (["wrist"] + f).compactMap { hd.pts[$0] }; if let a = q.first, let z = q.last, q.count > 1, missed(a, z) { Raster.poly(c, q, hd.scale * 0.8) } } }
            }
            for i in 0..<n where limb[i] > 90 && per[i] < 0.95 { let a = (nu[i] - sk0.u) / sk0.su, b = (nv[i] - sk0.v) / sk0.sv; if a * a + b * b < 2.2, Y[i] > minY * 0.5 { per[i] = max(per[i], Float(limb[i]) / 255); skP[i] = max(skP[i], 0.95) } }
            person = per.map { UInt8($0 * 255) }
        }
        let fs = faces, bans = ban
        o1.withUnsafeMutableBufferPointer { p1 in o2.withUnsafeMutableBufferPointer { p2 in
            let q1 = UnsafeSendable(p1.baseAddress!), q2 = UnsafeSendable(p2.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                for x in 0..<w {
                    let i = y * w + x, p = per[i]
                    var sk: Float = 0, hr: Float = 0
                    if p > 0.02 { hr = hrP[i]; sk = skP[i] * (1 - hr) }
                    var cl = p * (1 - sk) * (1 - hr) * (1 - bans[i])
                    if cl > 0 { let pt = V2(Double(x) / k, Double(h - 1 - y) / k); for f in fs { let l = f.loc(pt); cl *= Float(sstep(0.95, 1.15, ((l.x / 1.12) * (l.x / 1.12) + ((l.y + 0.12) / 1.5) * ((l.y + 0.12) / 1.5)).squareRoot())) } }
                    q1.p[i * 4] = UInt8(p * 255); q1.p[i * 4 + 1] = UInt8(min(1, sk * p) * 255); q1.p[i * 4 + 2] = UInt8(min(1, hr * p) * 255)
                    q2.p[i * 4] = UInt8(max(0, cl) * 255); q2.p[i * 4 + 1] = UInt8(sky[i] * 255); q2.p[i * 4 + 2] = 0
                }
            }
        } }
        if let q = parts { for i in 0..<n { o1[i * 4] = UInt8(min(1, q.person[i]) * 255); o1[i * 4 + 1] = UInt8(min(1, q.skin[i]) * 255); o1[i * 4 + 2] = UInt8(min(1, q.hair[i]) * 255); o2[i * 4] = UInt8(min(1, q.cloth[i]) * 255) } }
        // 皮肤遮罩闭运算：痘印、痣、细纹颜色偏离肤色，会在遮罩里形成小洞，这里补上
        if !faces.isEmpty {
            let r = max(1, Int(faces.map { $0.ew }.max()! * Double(w) / size.width * 0.075)), kk = vImagePixelCount(r * 2 + 1)
            var a = [UInt8](repeating: 0, count: n), b = a, z = a; for i in 0..<n { a[i] = o1[i * 4 + 1] }
            a.withUnsafeMutableBytes { p in b.withUnsafeMutableBytes { q in z.withUnsafeMutableBytes { t in
                func vb(_ m: UnsafeMutableRawBufferPointer) -> vImage_Buffer { vImage_Buffer(data: m.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w) }
                var A = vb(p), B = vb(q), Z = vb(t); vImageMax_Planar8(&A, &B, nil, 0, 0, kk, kk, 0); vImageMin_Planar8(&B, &Z, nil, 0, 0, kk, kk, 0)
            } } }
            for i in 0..<n { let hr = o1[i * 4 + 2]; o1[i * 4 + 1] = max(o1[i * 4 + 1], min(z[i], o1[i * 4], 255 - hr)) }
        }
        if old { // 衣服 = 人物 − 皮肤 − 头发；去掉夹在皮肤和头发之间的零碎小块
            for i in 0..<n { o2[i * 4] = UInt8(max(0, min(Int(o2[i * 4]), Int(o1[i * 4]) - Int(o1[i * 4 + 1]) - Int(o1[i * 4 + 2])))) }
            // 下巴以上、紧挨头发的一圈是逆光发丝；再做一次开运算去掉皮肤边缘的细线
            if let ew = faces.map({ $0.ew }).max().map({ $0 * Double(w) / size.width }) {
                let near = Analysis.box((0..<n).map { Float(o1[$0 * 4 + 2]) / 255 }, w, h, max(2, Int(ew * 0.35)))
                for i in 0..<n where o2[i * 4] > 0 && near[i] > 0.06 { let pt = V2(Double(i % w) / k, Double(h - 1 - i / w) / k); for f in faces { let l = f.loc(pt); if abs(l.x) < 3, l.y > f.loc(f.chin).y - 0.35, l.y < 3 { o2[i * 4] = 0 } } }
                let r = max(1, Int(ew * 0.05)), kk = vImagePixelCount(r * 2 + 1); var a = (0..<n).map { o2[$0 * 4] }, b = a, z = a
                a.withUnsafeMutableBytes { p in b.withUnsafeMutableBytes { q in z.withUnsafeMutableBytes { t in func vb(_ m: UnsafeMutableRawBufferPointer) -> vImage_Buffer { vImage_Buffer(data: m.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w) }
                    var A = vb(p), B = vb(q), Z = vb(t); vImageMin_Planar8(&A, &B, nil, 0, 0, kk, kk, 0); vImageMax_Planar8(&B, &Z, nil, 0, 0, kk, kk, 0) } } }
                for i in 0..<n { o2[i * 4] = min(o2[i * 4], z[i]) }
            }
            var seen = [Bool](repeating: false, count: n), comps: [[Int]] = []
            for s0 in 0..<n where !seen[s0] && o2[s0 * 4] > 60 { var c = [s0], q = 0; seen[s0] = true
                while q < c.count { let i = c[q]; q += 1; let x = i % w; for j in [i - 1, i + 1, i - w, i + w] where j >= 0 && j < n && !seen[j] && abs(j % w - x) <= 1 && o2[j * 4] > 60 { seen[j] = true; c.append(j) } }
                comps.append(c) }
            let top = comps.map { $0.count }.max() ?? 0; for c in comps where Double(c.count) < Double(top) * 0.015 { for i in c { o2[i * 4] = 0 } }
        }
        // 清晰度与亮度（选片用）
        var lap = 0.0, cnt = 0.0, bri = 0.0
        let boxes = faces.isEmpty ? [CGRect(origin: .zero, size: size)] : faces.map { $0.box }
        let big = GPU.rgba8(img, Int(size.width), Int(size.height)), BW = Int(size.width), BH = Int(size.height)
        for b in boxes {
            let x0 = max(1, Int(b.minX)), x1 = min(BW - 2, Int(b.maxX)), y0 = max(1, BH - Int(b.maxY)), y1 = min(BH - 2, BH - Int(b.minY))
            guard x1 > x0, y1 > y0 else { continue }
            for y in stride(from: y0, to: y1, by: 2) { for x in stride(from: x0, to: x1, by: 2) {
                func g(_ x: Int, _ y: Int) -> Double { Double(big[(y * BW + x) * 4 + 1]) }
                let l = 4 * g(x, y) - g(x - 1, y) - g(x + 1, y) - g(x, y - 1) - g(x, y + 1); lap += l * l; bri += g(x, y); cnt += 1
            } }
        }
        sharpness = cnt > 0 ? (lap / cnt).squareRoot() : 0; brightness = cnt > 0 ? bri / cnt / 255 : 0
        func up(_ b: [UInt8]) -> CIImage {
            let i = CIImage(bitmapData: Data(b), bytesPerRow: w * 4, size: CGSize(width: w, height: h), format: .RGBA8, colorSpace: nil)
            return GPU.bake(Kernels.jbu(mask: i, guideSmall: small, guide: img), CGRect(origin: .zero, size: size), linear: false)
        }
        m1 = up(o1); m2 = up(o2)
    }

    /// 脚踝没识别出来时，从膝盖沿小腿在人物遮罩里往下找到末端来推算
    func findAnkles() {
        for i in bodies.indices { for s in ["L", "R"] where bodies[i]["a" + s] == nil {
            guard let k = bodies[i]["k" + s], let h = bodies[i]["h" + s] else { continue }
            let L = (k - h).len, d = simd_normalize(V2((k - h).x * 0.35, (k - h).y)); guard d.y < -0.5, L > 8 else { continue }
            var p = k, t = 0.0; let st = max(1, L / 60)
            while t < L * 1.7 { // 逐步下移并跟随小腿中线
                var q = p + d * st; let n = V2(1, 0); var l = 0.0, r = 0.0; guard personAt(q) else { break }
                while l < L * 0.35 && personAt(q - n * l) { l += st }; while r < L * 0.35 && personAt(q + n * r) { r += st }
                q.x += (r - l) * 0.15; p = q; t += st
            }
            if t > L * 0.55 && p.y > size.height * 0.015 { bodies[i].j["a" + s] = p - d * (t * 0.17) }
        } }
    }
    /// 手、脚、指甲区域
    func drawRegions() -> CIImage {
        let s = (hands.isEmpty ? 1024 : 1800) / max(size.width, size.height), w = max(8, Int(size.width * s)), h = max(8, Int(size.height * s))
        func plane(_ blur: Double, _ f: (CGContext) -> Void) -> [UInt8] { Raster.gray(w, h, CGAffineTransform(scaleX: s, y: s), blur, f) }
        let hand = plane(3) { c in
            for hd in hands { let p = hd.pts, scale = hd.scale
                for f in Hand.fingers { let ch = (["wrist"] + f).compactMap { p[$0] }; Raster.poly(c, ch, scale * 0.85) }
                let palm = ["wrist", "t1", "i1", "m1", "r1", "l1"].compactMap { p[$0] }; Raster.fill(c, palm); Raster.poly(c, palm + palm.prefix(1), scale * 1.1)
            } }
        let foot = plane(12) { c in
            for b in bodies { for (k, a) in [("kL", "aL"), ("kR", "aR")] { if let kn = b[k], let an = b[a] {
                let L = (an - kn).len, d = (an - kn) / max(1, L)
                c.fillEllipse(in: CGRect(x: an.x + d.x * L * 0.18 - L * 0.42, y: an.y + d.y * L * 0.18 - L * 0.3, width: L * 0.84, height: L * 0.48))
            } } } }
        if let base, !hands.isEmpty, Segmenter.ready { return Raster.pack(hand, foot, nailMask(base, w, h), w, h).fit(size) }
        let nail = plane(0.8) { c in
            for hd in hands { for f in Hand.fingers { if let tip = hd.pts[f[3]], let dip = hd.pts[f[2]] {
                let L = (tip - dip).len, d = (tip - dip) / max(1, L), ctr = tip - d * (L * 0.12)
                c.saveGState(); c.translateBy(x: ctr.x, y: ctr.y); c.rotate(by: atan2(d.y, d.x)); c.fillEllipse(in: CGRect(x: -L * 0.3, y: -L * 0.2, width: L * 0.6, height: L * 0.4)); c.restoreGState()
            } } } }
        return Raster.pack(hand, foot, nail, w, h).fit(size)
    }
}
struct UnsafeSendable<T>: @unchecked Sendable { let p: UnsafeMutablePointer<T>; init(_ p: UnsafeMutablePointer<T>) { self.p = p } }

extension Analysis {
    /// 盒式均值，边缘自适应
    static func box(_ a: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        var t = a, o = a
        for y in 0..<h { var s: Float = 0, c: Float = 0; for x in 0..<min(w, r) { s += a[y * w + x]; c += 1 }
            for x in 0..<w { if x + r < w { s += a[y * w + x + r]; c += 1 }; if x - r - 1 >= 0 { s -= a[y * w + x - r - 1]; c -= 1 }; t[y * w + x] = s / c } }
        var s = [Float](repeating: 0, count: w), c: Float = 0; for y in 0..<min(h, r) { for x in 0..<w { s[x] += t[y * w + x] }; c += 1 }
        for y in 0..<h { if y + r < h { for x in 0..<w { s[x] += t[(y + r) * w + x] }; c += 1 }; if y - r - 1 >= 0 { for x in 0..<w { s[x] -= t[(y - r - 1) * w + x] }; c -= 1 }; for x in 0..<w { o[y * w + x] = s[x] / c } }
        return o
    }
}
extension Hand {
    static let fingers = [["t1", "t2", "t3", "t4"], ["i1", "i2", "i3", "i4"], ["m1", "m2", "m3", "m4"], ["r1", "r2", "r3", "r4"], ["l1", "l2", "l3", "l4"]]
    static func key(_ n: VNHumanHandPoseObservation.JointName) -> String {
        let m: [VNHumanHandPoseObservation.JointName: String] = [.wrist: "wrist", .thumbCMC: "t1", .thumbMP: "t2", .thumbIP: "t3", .thumbTip: "t4", .indexMCP: "i1", .indexPIP: "i2", .indexDIP: "i3", .indexTip: "i4", .middleMCP: "m1", .middlePIP: "m2", .middleDIP: "m3", .middleTip: "m4", .ringMCP: "r1", .ringPIP: "r2", .ringDIP: "r3", .ringTip: "r4", .littleMCP: "l1", .littlePIP: "l2", .littleDIP: "l3", .littleTip: "l4"]
        return m[n] ?? n.rawValue.rawValue
    }
    /// 参考尺度：手指节平均长度
    var scale: Double {
        var s = 0.0, n = 0.0
        for f in Hand.fingers { for i in 0..<3 { if let a = pts[f[i]], let b = pts[f[i + 1]] { s += (a - b).len; n += 1 } } }
        return n > 0 ? s / n : 10
    }
}

enum Raster {
    static func gray(_ w: Int, _ h: Int, _ t: CGAffineTransform, _ blur: Double, _ f: (CGContext) -> Void) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: w * h)
        b.withUnsafeMutableBytes { p in
            let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            c.concatenate(t); c.setFillColor(gray: 1, alpha: 1); c.setStrokeColor(gray: 1, alpha: 1); c.setLineCap(.round); c.setLineJoin(.round); f(c)
        }
        let k = UInt32(max(0, Int(blur * 2.4))) | 1
        if k >= 3 {
            var o = b
            b.withUnsafeMutableBytes { p in o.withUnsafeMutableBytes { q in
                var s = vImage_Buffer(data: p.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w), d = vImage_Buffer(data: q.baseAddress, height: UInt(h), width: UInt(w), rowBytes: w)
                vImageTentConvolve_Planar8(&s, &d, nil, 0, 0, k, k, 0, vImage_Flags(kvImageEdgeExtend))
            } }
            return o
        }
        return b
    }
    static func pack(_ r: [UInt8], _ g: [UInt8], _ b: [UInt8], _ w: Int, _ h: Int) -> CIImage {
        var o = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<w * h { o[i * 4] = r[i]; o[i * 4 + 1] = g[i]; o[i * 4 + 2] = b[i] }
        return CIImage(bitmapData: Data(o), bytesPerRow: w * 4, size: CGSize(width: w, height: h), format: .RGBA8, colorSpace: nil)
    }
    static func smooth(_ p: [V2], closed: Bool) -> CGPath {
        let m = CGMutablePath(); guard p.count > 1 else { return m }
        let n = p.count; func g(_ i: Int) -> V2 { closed ? p[(i % n + n) % n] : p[min(n - 1, max(0, i))] }
        m.move(to: p[0].cg)
        for i in 0..<(closed ? n : n - 1) { m.addCurve(to: g(i + 1).cg, control1: (g(i) + (g(i + 1) - g(i - 1)) / 6).cg, control2: (g(i + 1) - (g(i + 2) - g(i)) / 6).cg) }
        if closed { m.closeSubpath() }; return m
    }
    static func fill(_ c: CGContext, _ p: [V2], _ g: Double = 1) { guard p.count > 2 else { return }; c.setFillColor(gray: g, alpha: 1); c.addPath(smooth(p, closed: true)); c.fillPath(); c.setFillColor(gray: 1, alpha: 1) }
    static func poly(_ c: CGContext, _ p: [V2], _ w: Double, _ g: Double = 1) { guard p.count > 1 else { return }; c.setStrokeColor(gray: g, alpha: 1); c.setLineWidth(w); c.addPath(smooth(p, closed: false)); c.strokePath(); c.setStrokeColor(gray: 1, alpha: 1) }
    static func hull(_ pts: [V2]) -> [V2] {
        let p = pts.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }; guard p.count > 2 else { return p }
        func cr(_ o: V2, _ a: V2, _ b: V2) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var l: [V2] = [], u: [V2] = []
        for q in p { while l.count > 1 && cr(l[l.count - 2], l[l.count - 1], q) <= 0 { l.removeLast() }; l.append(q) }
        for q in p.reversed() { while u.count > 1 && cr(u[u.count - 2], u[u.count - 1], q) <= 0 { u.removeLast() }; u.append(q) }
        return l.dropLast() + u.dropLast()
    }
}

/// 每张脸的精细遮罩（七张 RGB 小图，共 21 个通道）
final class FaceTile {
    static let n = 640
    let rect: CGRect          // 分析图坐标
    let maps: [CIImage]       // A..G
    init(_ f: Face) {
        let n = FaceTile.n, half = f.ew * 2.6, ctr = f.at(0, -0.25), r = CGRect(x: ctr.x - half, y: ctr.y - half, width: half * 2, height: half * 2)
        rect = r; let k = Double(n) / r.width, e = f.ew
        let t = CGAffineTransform(translationX: -r.minX, y: -r.minY).concatenating(CGAffineTransform(scaleX: k, y: k))
        func pl(_ blurEw: Double, _ d: (CGContext) -> Void) -> [UInt8] { Raster.gray(n, n, t, blurEw * e * k, d) }
        func ell(_ c: CGContext, _ a: Double, _ b: Double, _ rx: Double, _ ry: Double, _ rot: Double = 0, _ g: Double = 1) {
            let p = f.at(a, b); c.saveGState(); c.translateBy(x: p.x, y: p.y); c.rotate(by: atan2(f.u.y, f.u.x) + rot)
            c.setFillColor(gray: g, alpha: 1); c.fillEllipse(in: CGRect(x: -rx * e, y: -ry * e, width: 2 * rx * e, height: 2 * ry * e)); c.restoreGState()
        }
        let eyes = [f.eyeL, f.eyeR].map { Raster.hull($0) }, brows = [f.browL, f.browR]
        func lid(_ ey: [V2], upper: Bool) -> [V2] { // 眼角到眼角，取上/下眼睑
            let s = ey.sorted { simd_dot($0, f.u) < simd_dot($1, f.u) }; guard let a = s.first, let b = s.last else { return [] }
            let mid = s.dropFirst().dropLast().filter { let q = simd_dot($0 - a, f.v) - simd_dot(b - a, f.v) * simd_dot($0 - a, f.u) / max(1e-6, simd_dot(b - a, f.u)); return upper ? q > 0 : q <= 0 }
            return [a] + mid + [b]
        }
        let ewL = f.eyeW(f.eyeL), ewR = f.eyeW(f.eyeR); let eyeSet = [(f.eyeL, ewL, -1.0, f.pupilL), (f.eyeR, ewR, 1.0, f.pupilR)]
        let oval: [V2] = f.contour + [f.at(1.02, 0.75), f.at(0.72, 1.3), f.at(0, 1.5), f.at(-0.72, 1.3), f.at(-1.02, 0.75)]
        let mouthL = f.outer.min { simd_dot($0, f.u) < simd_dot($1, f.u) } ?? f.c, mouthR = f.outer.max { simd_dot($0, f.u) < simd_dot($1, f.u) } ?? f.c
        let nl = f.nose.min { simd_dot($0, f.u) < simd_dot($1, f.u) } ?? f.at(-0.3, -0.7), nr = f.nose.max { simd_dot($0, f.u) < simd_dot($1, f.u) } ?? f.at(0.3, -0.7)
        let chinB = f.loc(f.chin).y
        // A 唇 / 口腔 / 眼睛
        let lips = pl(0.02) { c in Raster.fill(c, f.outer); if f.inner.count > 2 { Raster.fill(c, f.inner, 0) } }
        let mouth = pl(0.015) { c in Raster.fill(c, f.outer.map { centroid(f.outer) + ($0 - centroid(f.outer)) * 0.92 }) }
        let eye = pl(0.012) { c in eyes.forEach { Raster.fill(c, $0) } }
        // B 眉 / 眼影 / 眼线
        let brow = pl(0.035) { c in for b in brows { Raster.fill(c, Raster.hull(b)); let s = b.sorted { simd_dot($0, f.u) < simd_dot($1, f.u) }; if b.count > 1 { c.setLineWidth(e * 0.05); c.addPath(Raster.smooth(s, closed: false)); c.strokePath() } } }
        let shadow = pl(0.09) { c in for (ey, w, sd, _) in eyeSet { let u = lid(ey, upper: true); guard u.count > 1 else { continue }
            Raster.poly(c, u.map { $0 + f.v * (w * 0.2) + f.u * (sd * w * 0.06) }, w * 0.36); Raster.poly(c, [u[sd > 0 ? u.count - 1 : 0], u[sd > 0 ? u.count - 1 : 0] + f.u * (sd * w * 0.18) + f.v * (w * 0.14)], w * 0.2) } }
        let liner = pl(0.012) { c in for (ey, w, sd, _) in eyeSet { let u = lid(ey, upper: true); guard u.count > 2 else { continue }
            // 从内侧四分之一处起笔，由细到粗
            let o = sd > 0 ? Array(u) : Array(u.reversed()), L = o.count - 1; func at(_ t: Double) -> V2 { let x = t * Double(L), j = min(L - 1, Int(x)); return mix2(o[j], o[j + 1], x - Double(j)) }
            for k in 0..<12 { let a = 0.25 + 0.75 * Double(k) / 12, b = 0.25 + 0.75 * Double(k + 1) / 12; Raster.poly(c, [at(a), at(b)], w * (0.018 + 0.034 * a)) }
            Raster.poly(c, [o[L], o[L] + f.u * (sd * w * 0.12) + f.v * (w * 0.05)], w * 0.026) } }
        // C 腮红 / 修容 / 高光
        let blush = pl(0.27) { c in for s in [-1.0, 1.0] { ell(c, s * 0.76, -0.54, 0.36, 0.2, s * 0.45) } }
        let contour = pl(0.13) { c in
            let ct = f.contour.map { $0 + (f.at(0, -0.4) - $0) * 0.07 }; let m = ct.count
            if m > 8 { Raster.poly(c, Array(ct[1...(m / 2 - 2)]), e * 0.17); Raster.poly(c, Array(ct[(m / 2 + 2)..<(m - 1)]), e * 0.17) }
            for s in [-1.0, 1.0] { Raster.poly(c, [f.at(s * 0.17, 0.05), f.at(s * 0.13, -0.35)], e * 0.045, 0.75) } }
        let hi = pl(0.07) { c in Raster.poly(c, [f.at(0, 0.12), f.at(0, -0.48)], e * 0.07); ell(c, 0, 0.8, 0.28, 0.14, 0, 0.7); ell(c, 0, chinB + 0.2, 0.13, 0.08, 0, 0.8)
            for s in [-1.0, 1.0] { ell(c, s * 0.78, -0.3, 0.2, 0.06, s * 0.45) } }
        // D 黑眼圈 / 法令纹 / 抬头纹
        let dark = pl(0.05) { c in for (ey, w, _, _) in eyeSet { let l = lid(ey, upper: false); guard l.count > 1 else { continue }; Raster.poly(c, l.map { $0 - f.v * (w * 0.24) }, w * 0.27) }; eyes.forEach { Raster.fill(c, $0, 0) } }
        let naso = pl(0.05) { c in for (n0, m0, s) in [(nl, mouthL, -1.0), (nr, mouthR, 1.0)] { Raster.poly(c, [n0 + f.u * (s * e * 0.05) + f.v * (e * 0.1), mix2(n0, m0, 0.55) + f.u * (s * e * 0.2), m0 + f.u * (s * e * 0.17), m0 + f.u * (s * e * 0.13) - f.v * (e * 0.24)], e * 0.15) } }
        let fore = pl(0.1) { c in ell(c, 0, 0.9, 0.78, 0.34) }
        // E 脖子 / 虹膜 / 卧蚕
        let neck = pl(0.08) { c in ell(c, 0, chinB - 0.55, 0.85, 0.62); Raster.fill(c, oval, 0) }
        let iris = pl(0.015) { c in for (i, (_, w, _, p)) in eyeSet.enumerated() { c.saveGState(); c.addPath(Raster.smooth(eyes[i], closed: true)); c.clip(); let r = w * 0.2; c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)); c.restoreGState() } }
        let aeg = pl(0.02) { c in for (ey, w, _, _) in eyeSet { let l = lid(ey, upper: false); if l.count > 1 { Raster.poly(c, l.map { $0 - f.v * (w * 0.09) }, w * 0.09) } } }
        // F 脸部椭圆 / 五官保护 / 卧蚕阴影
        let face = pl(0.06) { c in Raster.fill(c, oval) }
        let prot = pl(0.03) { c in for (i, (_, w, _, _)) in eyeSet.enumerated() { Raster.fill(c, eyes[i]); c.setLineWidth(w * 0.2); c.addPath(Raster.smooth(eyes[i], closed: true)); c.strokePath()
                let (ey, _, sd, _) = eyeSet[i], u = lid(ey, upper: true); if u.count > 1 { let o = sd > 0 ? u.last! : u.first!; Raster.poly(c, [o, o + f.u * (sd * w * 0.3) + f.v * (w * 0.14)], w * 0.14) } } // 眼线尾
            for b in brows { Raster.fill(c, Raster.hull(b)); c.setLineWidth(e * 0.09); c.addPath(Raster.smooth(Raster.hull(b), closed: true)); c.strokePath() }
            Raster.fill(c, f.outer); c.setLineWidth(e * 0.06); c.addPath(Raster.smooth(f.outer, closed: true)); c.strokePath()
            let nb = f.nose.map { f.loc($0).y }.min() ?? -0.7; Raster.poly(c, [f.at(-0.15, nb + 0.03), f.at(0.15, nb + 0.03)], e * 0.13) }
        let aegS = pl(0.02) { c in for (ey, w, _, _) in eyeSet { let l = lid(ey, upper: false); if l.count > 1 { Raster.poly(c, l.map { $0 - f.v * (w * 0.19) }, w * 0.045) } } }
        // G 睫毛 / 发际线 / 眼周（提亮用）
        let lash = pl(0.045) { c in for (ey, w, sd, _) in eyeSet { let u = lid(ey, upper: true); guard u.count > 1 else { continue } // 睫毛所在的带状区域，外侧更宽
            Raster.poly(c, u.map { $0 + f.v * (w * 0.05) }, w * 0.2); let o = sd > 0 ? u.last! : u.first!; Raster.poly(c, [o + f.v * (w * 0.02), o + f.u * (sd * w * 0.2) + f.v * (w * 0.1)], w * 0.16)
            let d = lid(ey, upper: false); if d.count > 1 { Raster.poly(c, d.map { $0 - f.v * (w * 0.04) }, w * 0.1, 0.55) } } }
        let hl = pl(0.045) { c in Raster.poly(c, [f.at(-1.06, 0.72), f.at(-0.8, 1.22), f.at(-0.4, 1.42), f.at(0, 1.48), f.at(0.4, 1.42), f.at(0.8, 1.22), f.at(1.06, 0.72)], e * 0.1) }
        let around = pl(0.12) { c in for (i, (_, w, _, _)) in eyeSet.enumerated() { Raster.fill(c, eyes[i]); c.setLineWidth(w * 0.4); c.addPath(Raster.smooth(eyes[i], closed: true)); c.strokePath() } }
        maps = [(lips, mouth, eye), (brow, shadow, liner), (blush, contour, hi), (dark, naso, fore), (neck, iris, aeg), (face, prot, aegS), (lash, hl, around)].map { Raster.pack($0.0, $0.1, $0.2, n, n) }
    }
    func map(_ i: Int, _ s: Double) -> CIImage {
        maps[i].transformed(by: CGAffineTransform(scaleX: rect.width * s / Double(FaceTile.n), y: rect.height * s / Double(FaceTile.n)).concatenating(CGAffineTransform(translationX: rect.minX * s, y: rect.minY * s)))
    }
}
extension Analysis {
    /// 逐列向下，与上方天空的平均亮度和颜色比较：又暗又偏黄绿的部分是山、地面，不是云
    static func cutLand(_ s: inout [Float], _ Y: [Float], _ U: [Float], _ w: Int, _ h: Int) {
        let r = max(1, w / 300), my = box(Y, w, h, r), mu = box(U, w, h, r), a = Float(1) / Float(max(8, h / 14)); var out = [Bool](repeating: false, count: w * h)
        var ey = [Float](repeating: 0, count: w), eu = ey, ew = ey; let R = max(4, w / 10)
        for y in 0..<h {
            // 参考值取左右一段范围内的平均，单独一列不会跟着山体慢慢漂走
            var py = [Float](repeating: 0, count: w + 1), pu = py, pw = py; for x in 0..<w { py[x + 1] = py[x] + ey[x] * ew[x]; pu[x + 1] = pu[x] + eu[x] * ew[x]; pw[x + 1] = pw[x] + ew[x] }
            for x in 0..<w { let i = y * w + x; if s[i] <= 0 { continue }; let l = max(0, x - R), q = min(w, x + R + 1), t = pw[q] - pw[l]
                if t < 1 { ey[x] = my[i]; eu[x] = mu[i]; ew[x] = 1; continue }
                let dy = (py[q] - py[l]) / t - my[i], du = (pu[q] - pu[l]) / t - mu[i], v = dy + 3 * du
                if v > 0.2 && dy > 0.05 { out[i] = true } else if v < 0.12 { if ew[x] == 0 { ey[x] = my[i]; eu[x] = mu[i]; ew[x] = 1 } else { ey[x] += (my[i] - ey[x]) * a; eu[x] += (mu[i] - eu[x]) * a } } } }
        // 只剔除成片的部分，零星的云影保留
        let m = box(out.map { $0 ? 1 : 0 }, w, h, max(3, w / 80)); for i in 0..<w * h where s[i] > 0 && (out[i] ? m[i] > 0.35 : m[i] > 0.7) { s[i] = 0 }
    }
    /// 天空遮罩精修：补云洞和树缝，再按亮度在边界上求软边，避免光晕
    static func refineSky(_ s: inout [Float], _ Y: [Float], _ U: [Float], _ V: [Float], _ per: [Float], _ w: Int, _ h: Int) {
        let n = w * h; var sum: Float = 0, cnt: Float = 0; for i in 0..<n where s[i] > 0 { sum += Y[i]; cnt += 1 }; let floorY = max(0.42, min(0.72, sum / max(1, cnt) - 0.24)) // 比天空暗很多的远山不算
        func bright(_ i: Int) -> Bool { per[i] < 0.3 && Y[i] > floorY && abs(U[i]) < 0.16 && abs(V[i]) < 0.13 }
        // 1. 放宽条件继续生长（云的暗部、暖色晚霞）
        var st = (0..<n).filter { s[$0] > 0 }; while let i = st.popLast() { let x = i % w, y = i / w; for (a, b) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where a >= 0 && b >= 0 && a < w && b < h { let q = b * w + a; if s[q] == 0, abs(Y[q] - Y[i]) < 0.03, bright(q) { s[q] = 1; st.append(q) } } }
        // 2. 树缝：天空所在高度以内，亮度接近同一行附近天空的零散区域
        let rad = max(6, w / 14); let u0 = box((0..<n).map { s[$0] * U[$0] }, w, h, rad), m0 = box(s, w, h, rad), y0 = box((0..<n).map { s[$0] * Y[$0] }, w, h, rad)
        for i in 0..<n where s[i] == 0 && per[i] < 0.3 && m0[i] > 0.12 && Y[i] > y0[i] / m0[i] - 0.16 && Y[i] > floorY && abs(V[i]) < 0.13 && (y0[i] / m0[i] - Y[i]) + 3 * (u0[i] / m0[i] - U[i]) < 0.2 { s[i] = 1 }
        // 3. 被天空包围的小洞
        var seen = [Bool](repeating: false, count: n); for i0 in 0..<n where s[i0] == 0 && !seen[i0] && per[i0] < 0.3 { var c = [i0], k = 0, edge = false, ys: Float = 0; seen[i0] = true
            while k < c.count { let i = c[k]; k += 1; ys += Y[i]; let x = i % w, y = i / w; if y == h - 1 || per[i] >= 0.3 { edge = true }; for (a, b) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where a >= 0 && b >= 0 && a < w && b < h { let q = b * w + a; if s[q] == 0 && !seen[q] { seen[q] = true; c.append(q) } } }
            if !edge, c.count < n / 60, ys / Float(c.count) > floorY - 0.04 { for i in c { s[i] = 1 } } }
        cutLand(&s, Y, U, w, h)
        // 与主体不相连、又比天空暗且偏黄绿的小块是地面反光
        do { var my: Float = 0, mu: Float = 0, c0: Float = 0; for i in 0..<n where s[i] > 0 { my += Y[i]; mu += U[i]; c0 += 1 }; my /= max(1, c0); mu /= max(1, c0); var sn = [Bool](repeating: false, count: n)
            for i0 in 0..<n where s[i0] > 0 && !sn[i0] { var c = [i0], k = 0, yy: Float = 0, uu: Float = 0, top = false; sn[i0] = true
                while k < c.count { let i = c[k]; k += 1; yy += Y[i]; uu += U[i]; let x = i % w; if i < w { top = true }; for q in [i - 1, i + 1, i - w, i + w] where q >= 0 && q < n && !sn[q] && s[q] > 0 && abs(q % w - x) <= 1 { sn[q] = true; c.append(q) } }
                let m = Float(c.count); if !top, (my - yy / m) + 3 * (mu - uu / m) > 0.14 { for i in c { s[i] = 0 } } } }
        // 4. 边界软边：在附近天空与附近前景的亮度之间求比例
        let r2 = max(3, w / 90), ms = box(s, w, h, r2), ys = box((0..<n).map { s[$0] * Y[$0] }, w, h, r2), ya = box(Y, w, h, r2)
        for i in 0..<n where ms[i] > 0.02 && ms[i] < 0.98 { let a = ys[i] / ms[i], b = (ya[i] - ys[i]) / (1 - ms[i]); if a - b > 0.06 { s[i] = min(1, max(0, (Y[i] - b) / (a - b) * 1.15 - 0.05)) } else { s[i] = ms[i] }; if per[i] > 0.3 { s[i] = 0 } }
    }
}
