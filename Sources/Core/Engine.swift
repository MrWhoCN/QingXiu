import Foundation
import CoreImage
import simd

public final class Photo {
    public let src: Source; public let an: Analysis
    /// 画面里最吸引视线的区域（0~1），用来突出主体
    var saliency: CIImage? { lk.withLock { sal0 } }
    var ca: SIMD2<Double> { lk.withLock { ca0 } }
    var salCenter: Pt? { lk.withLock { cen0 } }
    var stats: ColorMatch { lk.withLock { st0 } }
    // 几个引擎会在不同线程共用同一张照片，按需计算的内容必须排队
    private let lk = NSRecursiveLock(); private lazy var sal0 = an.saliency(); private lazy var ca0 = measureCA(); private lazy var cen0 = sal0.map(center)
    private lazy var st0 = ColorMatch(image: src.image(Source.RawKey(scale: min(1, 512 / max(src.size.width, src.size.height)))), analysis: an)
    public init(_ url: URL, analysis: Analysis? = nil) throws { src = try Source(url); an = analysis ?? Analysis.run(src) }
}

public struct Overlay { public var maskID: UUID? = nil; public init(maskID: UUID? = nil) { self.maskID = maskID } }

/// 渲染一张照片。流程：解码 → 消除 → 皮肤/手脚/衣物/头发/五官妆容 → 形变 → 背景与天空 → 调色 → 局部 → 细节效果 → 换底 → 裁剪
public final class Engine {
    var faceGoal: Double? // 一键精修：整体曝光收回后，人脸应达到的亮度
    lazy var normals = NormalMap(photo.an); var probe: LightProbe?
    public func debugNormals() -> CIImage { let s = min(1, 700 / photo.an.size.width); return normals.image(CGSize(width: photo.an.size.width * s, height: photo.an.size.height * s), s) }
    public let photo: Photo
    private var baseCA = false
    private var baseKey: Source.RawKey?, base: CIImage?
    private var retKey: Int?, ret: CIImage?
    private var fieldKey: Int?, field: (CIImage, Double)?
    var colorIn: CIImage? // 进入曲线之前的画面，供曲线面板统计直方图
    var canopy = false // 白平衡：林荫绿光
    var airCache: (Int, Double)?, hazeCache: (Int, CIVector)?
    private var strokeCache: [Int: CIImage] = [:]
    private var cubeCache: (ColorMatch, Data)?
    private var curveCache: (Curves, CIImage)?
    public init(_ p: Photo) { photo = p }
    /// 切换到别的照片时释放中间画面；100% 查看过的大图每张会占几百 MB
    public func trim() { baseKey = nil; base = nil; retKey = nil; ret = nil; colorIn = nil; strokeCache = [:] }

    static func retouchHash(_ e: Edit) -> Int {
        var h = Hasher(); h.combine(e.heals)
        for g in [Group.skin, .teeth, .eyes, .makeup, .hair, .hands, .feet, .clothes] { for p in Spec.keys(g) { h.combine(e.v[p]); for k in e.faceV.keys.sorted() { h.combine(k); h.combine(e.faceV[k]?[p]) } } }
        for c in [e.lipColor, e.blushColor, e.shadowColor, e.browColor, e.irisColor, e.hairTint, e.nailColor] { h.combine(c) }
        return h.finalize()
    }

    /// 大图逐阶段固化：否则后一阶段每次取样都会把前面全部重算，叠加多项时耗时成倍增长
    static func fix(_ i: CIImage, _ ext: CGRect) -> CIImage { ext.width * ext.height > 9e6 ? GPU.bake(i, ext).cropped(to: ext) : i }
    /// 返回最终画面（原点在 0,0）。cache=true 时缓存中间阶段，用于交互预览。stop 返回 true 时中途放弃，结果作废
    public func render(_ e0: Edit, scale: Double, cache: Bool, crop: Bool = true, original: Bool = false, overlay: Overlay = Overlay(), stop: (() -> Bool)? = nil) -> CIImage {
        let e = e0.guarded()
        let src = photo.src, size = CGSize(width: (src.size.width * scale).rounded(), height: (src.size.height * scale).rounded()), ext = CGRect(origin: .zero, size: size)
        if original { var z = Edit(); z.lensCorrection = e.lensCorrection; let k = src.key(z, scale: scale); return cropped(tone(src.image(k), z, ext, raw: src.isRaw), crop ? e.crop : Crop(), size) }
        let k = src.key(e, scale: scale); var b: CIImage
        let ca = e[.defringe] > 0; if cache { if baseKey != k || baseCA != ca { base = GPU.bake(source(k, e), ext, with: src.isRaw ? GPU.rawCtx : nil); baseKey = k; baseCA = ca; retKey = nil }; b = base! } else { b = autoreleasepool { Engine.fix(source(k, e), ext) } }
        if stop?() == true { return b }
        let rh = Engine.retouchHash(e) ^ k.hashValue
        if cache { if retKey != rh { let r = retouch(b, e, ext); ret = r === b ? b : GPU.bake(r, ext); retKey = rh }; b = ret! } else { b = autoreleasepool { let r = retouch(b, e, ext); return r === b ? b : Engine.fix(r, ext) } }
        func st(_ f: (CIImage) -> CIImage) { if stop?() == true { return }; autoreleasepool { let r = f(b); if r !== b { b = Engine.fix(r, ext) } } } // 全尺寸的中间画面每张约 360 MB，用完立刻释放
        var m1 = photo.an.m1.fit(size), m2 = photo.an.m2.fit(size); let anS = photo.an.size
        st { relight($0, e, m1, ext) }
        if stop?() == true { return b }
        // 形变
        var fh = Hasher(); for g in [Group.reshape, .expression, .eyes, .body, .hands, .feet, .hair] { for p in Spec.keys(g) { fh.combine(e.v[p]); for k in e.faceV.keys.sorted() { fh.combine(k); fh.combine(e.faceV[k]?[p]) } } }; fh.combine(e.liquify); let fk = fh.finalize()
        if fieldKey != fk { field = Warp.field(Warp.ops(e, photo.an), anS); fieldKey = fk }
        if let (f, mx) = field, mx > 1e-5 {
            let g = mx * max(size.width, size.height) + 4, fi = f.fit(size), sz = CIVector(x: size.width, y: size.height)
            let pm = guardMask(e, m1, mx, ext)
            b = autoreleasepool { Engine.fix(Kernels.run("warpK", ext, [(b.clampedToExtent(), .grow(g)), (fi, .same), (pm, .same)], [sz, 1.0]), ext) }
            m1 = Kernels.run("warpK", ext, [(m1.clampedToExtent(), .grow(g)), (fi, .same), (pm, .same)], [sz, 0.0]); m2 = Kernels.run("warpK", ext, [(m2.clampedToExtent(), .grow(g)), (fi, .same), (pm, .same)], [sz, 0.0])
        }
        let long = max(size.width, size.height)
        st { background($0, e, m1, m2, ext, long) }
        st { noise($0, e, ext, long) }
        st { tone($0, e, ext, raw: src.isRaw, mask: m1) }; st { primaries($0, e) }; if stop?() == true { return b }; autoreleasepool { scape(&b, e, m1, m2, ext, long, fix: { stop?() == true ? $0 : Engine.fix($0, ext) }) }; st { presence($0, e, m1, ext, long) }; if cache { colorIn = b }; st { color($0, e, ext) }
        for l in e.locals where l.on { st { local($0, l, m1, m2, ext, long) } }
        st { defringe($0, e, long) }; st { sharpen($0, e, m1, ext, long) }
        st { replaceBg($0, e, m1, ext, long) }
        if let id = overlay.maskID, let l = e.locals.first(where: { $0.id == id }) { b = Kernels.run("maskTint", ext, [(b, .same), (mask(l, b, m1, m2, ext), .same)]) }
        let c = crop ? e.crop : Crop(); b = effects(b, e, Engine.geometry(size, c).pre(ext), ext, long)
        if e.bgMode == .clear, photo.an.mw > 0 { b = Kernels.run("cutK", ext, [(b, .same), (m1, .same)]) }
        return cropped(b, c, size)
    }

    /// 形变的作用范围。长腿要整幅画面一起拉伸、手动液化由用户决定位置，这两种不限制
    func guardMask(_ e: Edit, _ m1: CIImage, _ mx: Double, _ ext: CGRect) -> CIImage {
        let full = CIImage(color: .white).cropped(to: ext); if e[.legLong] > 0 || !e.liquify.isEmpty || photo.an.mw == 0 { return full }
        let L = 512.0, k = L / max(ext.width, ext.height), sm = CGRect(x: 0, y: 0, width: (ext.width * k).rounded(), height: (ext.height * k).rounded()), d = max(3, mx * L * 1.3 + 4) // 过渡带要宽于最大位移，才不会挤压
        let m = Kernels.channel(m1, 0).fit(sm.size).clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: d]).applyingGaussianBlur(sigma: d * 0.75).cropped(to: sm)
        return GPU.bake(m, sm, linear: false).fit(ext.size)
    }

    // MARK: 修饰
    func retouch(_ inp: CIImage, _ e: Edit, _ ext: CGRect) -> CIImage {
        var b = inp; let an = photo.an, s = ext.width / an.size.width
        b = healAll(b, e.heals, ext)
        let faces = an.faces, skinOn = e.used(.blemish, .smooth, .skinTexture, .even, .whiten, .rosy, .skinWarm, .redness, .oil, .sculpt)
        let handOn = !an.hands.isEmpty && e.used(.handSmooth, .handWhiten, .handRed, .handVein), footOn = !an.bodies.isEmpty && e.used(.footSmooth, .footWhiten, .footRed)
        let hairOn = !faces.isEmpty && e.used(.hairColor, .hairShine, .hairSmooth, .hairShadow, .hairDark, .flyaway), clothOn = e.used(.wrinkle, .clothClarity), nailOn = !an.hands.isEmpty && e.used(.nailColorAmt)
        let ps = Spec.keys(.teeth) + Spec.keys(.eyes).filter { $0 != .pupilSize } + Spec.keys(.makeup) + [.darkCircle, .nasolabial, .foreheadLines, .neckLines, .hairline]
        let faceOn = !faces.isEmpty && ps.contains { e.used($0) }
        guard skinOn || handOn || footOn || hairOn || clothOn || faceOn || nailOn else { return b }
        var g = autoreleasepool { Engine.fix(Kernels.gamma(b), ext) }; let size = ext.size, m1 = an.m1.fit(size), m2 = an.m2.fit(size)
        let ew = (faces.isEmpty ? max(an.size.width, an.size.height) * 0.05 : faces.map { $0.ew }.sorted()[faces.count / 2]) * s
        if clothOn { let cm = Kernels.channel(m2, 0), fl = Kernels.run("fillK", ext, [(g, .same), (Kernels.maskedBlur(g, cm, ew * 0.2, g), .same), (cm, .same)]), gd = Kernels.guided(fl, ew * 0.5, 0.022), s1 = fl.blur(max(0.7, ew * 0.012)); g = Kernels.run("clothK", ext, [(g, .same), (s1, .same), (gd, .same), (m2, .same)], [e[.wrinkle] / 100, e[.clothClarity] / 100]); g = Engine.fix(g, ext) }
        if skinOn {
            // 皮肤遮罩去掉五官
            var prot = CIImage(color: .black).cropped(to: ext); for t in an.tiles { prot = Kernels.run("mulMask", t.map(5, s).extent, [(CIImage(color: .white).cropped(to: t.map(5, s).extent), .same), (t.map(5, s), .same)], [1.0]).applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: prot]).cropped(to: ext) }
            let mk = Kernels.run("subM", ext, [(m1.applyingFilter("CIColorMatrix", parameters: ["inputRVector": Kernels.f4(0, 1), "inputGVector": Kernels.f4(0), "inputBVector": Kernels.f4(0)]), .same), (prot, .same)])
            var lip = CIImage(color: .clear).cropped(to: ext); for t in an.tiles { lip = t.map(0, s).composited(over: lip).cropped(to: ext) }
            let mc = Kernels.run("toneM", ext, [(m1, .same), (lip, .same)])
            g = autoreleasepool { skin(g, mk, mc, ew, ext, amounts(e, [(.blemish, 0), (.smooth, 0), (.even, 0)], size), amounts(e, [(.whiten, 1), (.rosy, 1), (.skinWarm, 1)], size), amounts(e, [(.redness, 0), (.oil, 0), (.skinTexture, 1)], size), amounts(e, [(.sculpt, 1)], size)) }
        }
        func flat(_ a: Double, _ b: Double = 0, _ c: Double = 0) -> CIImage { CIImage(color: CIColor(red: a, green: b, blue: c, colorSpace: GPU.work) ?? .black).cropped(to: ext) }
        func regionSkin(_ ch: Double) -> CIImage { let r = Kernels.run("mulMask", ext, [(m1.applyingFilter("CIColorMatrix", parameters: ["inputRVector": Kernels.f4(0, 1), "inputGVector": Kernels.f4(0), "inputBVector": Kernels.f4(0)]), .same), (an.region.fit(size), .same)], [ch]); return r }
        if handOn { let hs = an.hands.map { $0.scale }.max()! * s * 1.4, hm = Kernels.run("mulMask", ext, [(Kernels.channel(m1, 1), .same), (an.region.fit(size), .same)], [0.0]); g = skin(g, hm, hm, hs, ext, flat(e[.handVein] / 100, max(e[.handSmooth], e[.handVein] * 0.8) / 100, e[.handVein] / 200), flat(0.5 + e[.handWhiten] / 200, 0.5, 0.5), flat(e[.handRed] / 100, 0, 0.5), flat(0.5)) }
        if footOn { let fm = regionSkin(1); g = skin(g, fm, fm, ew, ext, flat(e[.footSmooth] / 150, e[.footSmooth] / 100, e[.footSmooth] / 200), flat(0.5 + e[.footWhiten] / 200, 0.5, 0.5), flat(e[.footRed] / 100, 0, 0.5), flat(0.5)) }
        if nailOn { let c = e.nailColor; g = Kernels.run("nailK", ext, [(g, .same), (an.region.fit(size), .same), (m1, .same)], [Kernels.f4(c.r, c.g, c.b), e[.nailColorAmt] / 100]) }
        if hairOn { g = autoreleasepool { Engine.fix(hair(g, e, m1, ew, ext, s), ext) } }
        if faceOn { let lo = g.blur(max(0.6, ew * 0.02)), big = g.blur(ew * 0.13); let l2 = Engine.fix(lo, ext), b2 = Engine.fix(big, ext); for i in faces.indices { g = face(g, l2, b2, e, i, s, ext) } }
        return Kernels.linear(g)
    }
    /// 每人一套强度：按离哪张脸更近来分配，边界平滑过渡；脸部以外乘“身体皮肤强度”
    func amounts(_ e: Edit, _ ps: [(P, Double)], _ size: CGSize) -> CIImage {
        let an = photo.an, w = 96, h = max(4, Int(96 * size.height / size.width)); var f = [Float](repeating: 0, count: w * h * 4)
        for y in 0..<h { for x in 0..<w {
            let p = V2((Double(x) + 0.5) / Double(w) * an.size.width, (1 - (Double(y) + 0.5) / Double(h)) * an.size.height); var ws: [Double] = [], fw = an.faces.isEmpty ? 1.0 : 0.0, t = 0.0
            for f in an.faces { let l = f.loc(p), d = (l.x * l.x + pow(l.y > 0 ? l.y : l.y * 0.45, 2)).squareRoot(); let q = 1 / pow(0.3 + d, 8); ws.append(q); t += q; fw = max(fw, 1 - sstep(1.7, 2.6, (l.x * l.x + (l.y + 0.2) * (l.y + 0.2)).squareRoot())) }
            let body = fw + (1 - fw) * e[.bodySkin] / 100
            for (c, (pp, signed)) in ps.enumerated() { var v = 0.0; if ws.isEmpty { v = e[pp] } else { for (i, q) in ws.enumerated() { v += e.get(pp, i) * q / t } }; v *= body / 100; f[(y * w + x) * 4 + c] = Float(signed > 0 ? v * 0.5 + 0.5 : v) }
            f[(y * w + x) * 4 + 3] = 1
        } }
        return CIImage(bitmapData: f.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil).fit(size)
    }
    func skin(_ g: CIImage, _ mk0: CIImage, _ mc: CIImage, _ ew: Double, _ ext: CGRect, _ a1: CIImage, _ a2: CIImage, _ a3: CIImage, _ a4: CIImage) -> CIImage {
        let mk = autoreleasepool { Engine.fix(Kernels.run("darkGuard", ext, [(mk0, .same), (g.blur(max(0.5, ew * 0.008)), .same), (Kernels.maskedBlur(g, mk0, ew * 0.42, g), .same)]), ext) }
        // 模糊只在皮肤内进行，避免头发、背景颜色渗入
        func nb(_ s: Double, _ fb: CIImage) -> CIImage { Kernels.maskedBlur(g, mk, s, fb) }
        // 先用附近肤色填满皮肤以外的区域，再分频，这样边缘不会出现亮边或暗边
        let B0 = autoreleasepool { Engine.fix(nb(ew * 0.42, g), ext) }, fl0 = Kernels.run("fillK", ext, [(g, .same), (nb(ew * 0.12, B0), .same), (mk, .same)]), fl = Engine.fix(fl0, ext)
        let s1 = fl.blur(max(0.7, ew * 0.018)), cw = Kernels.run("cleanK", ext, [(g, .same), (B0, .same), (mk, .same)]), s2 = Kernels.maskedBlur(g, cw, ew * 0.1, nb(ew * 0.16, B0)), gd = Kernels.guided(fl, ew * 0.1, 0.0035), B = B0
        return Engine.fix(Kernels.run("skinK", ext, [g, s1, s2, gd, B, nb(ew * 0.1, B0), mk, mc, a1, a2, a3, a4].map { ($0, .same) }), ext)
    }
    func hair(_ g0: CIImage, _ e: Edit, _ m1: CIImage, _ ew: Double, _ ext: CGRect, _ s: Double) -> CIImage {
        var g = g0; let c = e.hairTint
        if e.used(.hairColor, .hairShine, .hairSmooth, .hairShadow, .hairDark) { g = Kernels.run("hairK", ext, [(g, .same), (g.blur(max(0.8, ew * 0.022)), .same), (Kernels.guided(g, ew * 0.12, 0.004), .same), (m1, .same)], [Kernels.f4(e[.hairColor] / 100, e[.hairShine] / 100, e[.hairSmooth] / 100, e[.hairShadow] / 100), Kernels.f4(e[.hairDark] / 100), Kernels.f4(c.r, c.g, c.b)]) }
        if e.used(.flyaway) { // 发区外圈：闭运算 + 开运算去掉细丝
            let r = max(2, ew * 0.05), a = e[.flyaway] / 100
            func mo(_ i: CIImage, _ n: String, _ r: Double) -> CIImage { i.clampedToExtent().applyingFilter(n, parameters: [kCIInputRadiusKey: r]).cropped(to: ext) }
            var cl = mo(mo(g, "CIMorphologyMaximum", r), "CIMorphologyMinimum", r); cl = mo(mo(cl, "CIMorphologyMinimum", r), "CIMorphologyMaximum", r).blur(r * 0.5)
            let dil = mo(m1, "CIMorphologyMaximum", ew * 0.34).blur(ew * 0.06)
            var reg = CIImage(color: .black).cropped(to: ext); for f in photo.an.faces { let c = f.at(0, 0.6) * s; reg = Kernels.run("radM", ext, [], [CIVector(x: c.x, y: c.y), CIVector(x: f.ew * s * 2.8, y: f.ew * s * 3.4), 0.35, 0.0]).applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: reg]).cropped(to: ext) }
            g = Kernels.run("flyK", ext, [(g, .same), (cl, .same), (Kernels.run("ringK", ext, [(dil, .same), (m1, .same), (reg, .same)]), .same)], [a])
        }
        return g
    }
    func face(_ g: CIImage, _ lo: CIImage, _ big: CIImage, _ e: Edit, _ i: Int, _ s: Double, _ ext: CGRect) -> CIImage {
        let f = photo.an.faces[i], t = photo.an.tiles[i]; func v(_ p: P) -> Double { e.get(p, i) / 100 }
        let r = CGRect(x: t.rect.minX * s, y: t.rect.minY * s, width: t.rect.width * s, height: t.rect.height * s).intersection(ext).integral.intersection(ext); if r.isEmpty { return g }   // 整幅计算：局部渲染再叠加会让 Core Image 裁掉其余区域
        func c4(_ c: RGB) -> CIVector { Kernels.f4(c.r, c.g, c.b) }
        let y = f.skinYCC, sk = Kernels.f4(y.x + y.z / 0.713, y.x - (0.299 * y.z / 0.713 + 0.114 * y.y / 0.564) / 0.587, y.x + y.y / 0.564, y.x), w = (f.eyeW(f.eyeL) + f.eyeW(f.eyeR)) / 2 * s
        let hc = photo.an.hairColor(i)
        return Kernels.run("faceK", ext, [(g, .same), (lo, .same), (big, .same)] + (0..<7).map { (t.map($0, s), .same) } + [(photo.an.m1.fit(ext.size), .same)], [
            Kernels.f4(v(.darkCircle), v(.nasolabial), v(.foreheadLines), v(.neckLines)), Kernels.f4(v(.teethWhite), v(.teethYellow), v(.teethBright), v(.eyeBright)),
            Kernels.f4(v(.scleraWhite), v(.scleraRed), v(.irisDetail), v(.irisColorAmt)), Kernels.f4(f.eyesClosed ? 0 : v(.catchlight), v(.aegyo), v(.lipstick), v(.lipGloss)),
            Kernels.f4(v(.blush), v(.brow), v(.eyeshadow), v(.eyeliner)), Kernels.f4(v(.lashes), v(.contour), v(.highlight), e[.hairline] / 100), Kernels.f4(w),
            c4(e.lipColor), c4(e.blushColor), c4(e.shadowColor), c4(e.browColor), c4(e.irisColor), sk, Kernels.f4(f.pupilL.x * s, f.pupilL.y * s, f.pupilR.x * s, f.pupilR.y * s), hc])
    }
    /// 每处只渲染自己的一小块并固化；否则多处叠加时取样会层层递归，全尺寸导出极慢
    func healAll(_ inp: CIImage, _ hs: [Heal], _ ext: CGRect) -> CIImage {
        var b = inp; for (i, h) in hs.enumerated() {
            let r = CGRect(x: h.rect[0] * ext.width, y: h.rect[1] * ext.height, width: h.rect[2] * ext.width, height: h.rect[3] * ext.height).insetBy(dx: -2, dy: -2).integral.intersection(ext); if r.isEmpty { continue }
            b = GPU.bake(heal(b, h, ext).cropped(to: r), r).cropped(to: r).composited(over: b); if i % 12 == 11 { b = GPU.bake(b, ext) } }
        return b
    }
    func heal(_ b: CIImage, _ h: Heal, _ ext: CGRect) -> CIImage {
        let r = CGRect(x: h.rect[0] * ext.width, y: h.rect[1] * ext.height, width: h.rect[2] * ext.width, height: h.rect[3] * ext.height)
        let raw = CIImage(bitmapData: h.offsets, bytesPerRow: h.gw * 16, size: CGSize(width: h.gw, height: h.gh), format: .RGBAf, colorSpace: nil)
        let t = CGAffineTransform(scaleX: r.width / Double(h.gw), y: r.height / Double(h.gh)).concatenating(CGAffineTransform(translationX: r.minX, y: r.minY))
        let near = raw.samplingNearest().transformed(by: t), lin = raw.transformed(by: t)
        let p = Kernels.run("healPick", ext, [(b, .grow(max(r.width, r.height))), (near, .same)], [CIVector(x: ext.width, y: ext.height)])
        let sg = max(1.5, min(r.width, r.height) * 0.07), df = Kernels.run("healDiff", ext, [(b, .same), (p, .same), (near, .same)]).blur(sg), dw = Kernels.run("healRing", ext, [(near, .same)]).blur(sg)
        return Kernels.run("healMix", ext, [(b, .same), (p, .same), (lin, .same), (df, .same), (dw, .same)])
    }

    // MARK: 调色
    static func wb(_ t: Double, _ n: Double) -> (Double, Double, Double) { let r = exp2(t * 0.55 + n * 0.12), g = exp2(-n * 0.3), b = exp2(-t * 0.55 + n * 0.12), l = 0.2289 * r + 0.6917 * g + 0.0793 * b; return (r / l, g / l, b / l) }
    func tone(_ b: CIImage, _ e: Edit, _ ext: CGRect, raw: Bool, mask: CIImage? = nil) -> CIImage {
        if !raw && !e.used(group: .tone) && !e.used(.fade) { return b }
        let w = raw ? (1, 1, 1) : Engine.wb(e[.temp] / 100, e[.tint] / 100), ev = raw ? 0 : e[.exposure]
        let bs = e.used(.highlights, .shadows) ? Kernels.guided(Kernels.gamma(b), max(ext.width, ext.height) * 0.012, 0.012) : Kernels.gamma(b)
        return Kernels.run("toneK", ext, [(b, .same), (bs, .same), (mask ?? CIImage(color: .black).cropped(to: ext), .same)], [Kernels.f4(w.0, w.1, w.2, ev), Kernels.f4(e[.contrast] / 100, e[.highlights] / 100, e[.shadows] / 100, e[.whites] / 100), Kernels.f4(e[.blacks] / 100, raw ? 1 : 0, e[.fade] / 100, raw ? e[.exposure] : 0)])
    }
    func presence(_ b: CIImage, _ e: Edit, _ m1: CIImage, _ ext: CGRect, _ long: Double) -> CIImage {
        guard e.used(.texture, .clarity) else { return b }; let g = Kernels.gamma(b)
        return Kernels.run("presK", ext, [(b, .same), (g.blur(long * 0.0016), .same), (Kernels.guided(g, long * 0.018, 0.02), .same), (m1, .same)], [Kernels.f4(e[.texture] / 100, e[.clarity] / 100)])
    }
    static func hs(_ h: Double, _ s: Double, _ l: Double) -> CIVector { // 色轮 → 偏移
        let a = h / 180 * .pi, k = s / 100 * 0.17; let r = cos(a) * k, g = cos(a - 2.0944) * k, b = cos(a + 2.0944) * k; return f(r, g, b, l / 100 * 0.18) }
    static func f(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> CIVector { CIVector(x: a, y: b, z: c, w: d) }
    func color(_ inp: CIImage, _ e: Edit, _ ext: CGRect) -> CIImage {
        var b = inp
        if let m = e.match, e.matchAmt > 0 {
            if cubeCache?.0 != m { cubeCache = (m, m.cube(from: photo.stats)) }
            b = Kernels.run("mixK", ext, [(b, .same), (LUT.apply(b, 33, cubeCache!.1), .same)], [e.matchAmt / 100])
        }
        let hsl = (e.hslH + e.hslS + e.hslL).contains { $0 != 0 }
        if e.used(.vibrance, .saturation) || hsl || !e.curves.isIdentity || e.grading != Grading() || e.mono {
            if curveCache?.0 != e.curves { curveCache = (e.curves, CurveMath.image(e.curves)) }
            func q(_ a: [Double], _ i: Int) -> CIVector { Engine.f(a[i] / 100, a[i + 1] / 100, a[i + 2] / 100, a[i + 3] / 100) }; let g = e.grading
            b = Kernels.run("colorK", ext, [(b, .same), (curveCache!.1, .all)], [Kernels.f4(e[.vibrance] / 100, e[.saturation] / 100, e.curves.isIdentity ? 0 : 1), q(e.hslH, 0), q(e.hslH, 4), q(e.hslS, 0), q(e.hslS, 4), q(e.hslL, 0), q(e.hslL, 4), Engine.hs(g.shadow.h, g.shadow.s, g.shadow.l), Engine.hs(g.mid.h, g.mid.s, g.mid.l), Engine.hs(g.high.h, g.high.s, g.high.l), Engine.hs(g.global.h, g.global.s, g.global.l), Kernels.f4(g.balance / 100, g.blend / 100, e.mono ? 1 : 0)])
        }
        if let p = e.lutPath, e.lutAmt > 0, let (n, d) = LUT.load(p) { b = Kernels.run("mixK", ext, [(b, .same), (LUT.apply(b, n, d), .same)], [e.lutAmt / 100]) }
        return b
    }
    func noise(_ b: CIImage, _ e: Edit, _ ext: CGRect, _ long: Double) -> CIImage { // RAW 已在解码时降噪，这里补一道
        let k = photo.src.isRaw ? 0.5 : 1.0, a = e[.noiseLuma] / 100 * k, c = e[.noiseColor] / 100 * k; if a == 0 && c == 0 { return b }
        let g = Kernels.gamma(b), px = max(1, long / 3000)
        return Kernels.linear(Kernels.run("nrK", ext, [(g, .same), (Kernels.guided(g, px * 2, 0.0004 + 0.0025 * a), .same), (Kernels.guided(g, px * 7, 0.01), .same)], [a, c]))
    }
    func sharpen(_ b: CIImage, _ e: Edit, _ m1: CIImage, _ ext: CGRect, _ long: Double) -> CIImage {
        guard e[.sharpen] > 0 else { return b }; let r = (0.5 + e[.sharpenRadius] / 100 * 2.2) * max(0.45, long / 6000)
        return Kernels.run("sharpK", ext, [(b, .same), (b.blur(max(0.4, r)), .same), (b.blur(max(1.2, r * 3)), .same), (m1, .same)], [e[.sharpen] / 100, e[.sharpenMask] / 100])
    }
    func effects(_ b: CIImage, _ e: Edit, _ r: CGRect, _ ext: CGRect, _ long: Double) -> CIImage {
        guard e.used(.vignette, .grain, .glow) else { return b }
        let gl = e.used(.glow) ? b.blur(long * 0.012) : b
        return Kernels.run("fxK", ext, [(b, .same), (gl, .same)], [Kernels.f4(-e[.vignette] / 100, e[.grain] / 100, (0.8 + e[.grainSize] / 25) * long / 3000, e[.glow] / 100), Engine.f(r.minX, r.minY, r.width, r.height)])
    }
    // MARK: 背景
    func background(_ inp: CIImage, _ e: Edit, _ m1: CIImage, _ m2: CIImage, _ ext: CGRect, _ long: Double) -> CIImage {
        var b = inp
        if e.bgMode == .sky, let p = e.bgImage, let i = Engine.fill(p, ext, top: true) {
            func both(_ a: CIImage, _ c: CIImage) -> CIImage { c.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: a.applyingFilter("CIColorMatrix", parameters: ["inputGVector": Kernels.f4(0), "inputBVector": Kernels.f4(0)])]) }
            // 大范围的平均都在小图上算好再放大：结果一样，全尺寸时快几十倍
            let q = min(1, 1000 / long), l = long * q, se = CGRect(x: 0, y: 0, width: max(8, (ext.width * q).rounded()), height: max(8, (ext.height * q).rounded()))
            func small(_ x: CIImage) -> CIImage { GPU.bake(q > 0.99 ? x : x.clampedToExtent().transformed(by: CGAffineTransform(scaleX: se.width / ext.width, y: se.height / ext.height), highQualityDownsample: true).cropped(to: se), se) }; func up(_ x: CIImage) -> CIImage { GPU.bake(x, se).fit(ext.size) }
            let bs = small(b), ns = small(i), ms = small(both(m1, m2)), sm = Kernels.channel(ms, 1), r = l * 0.004, w = l * 0.05
            // 交界处几乎没有明暗台阶，说明山脊隐在雾里；人物边缘不参与判断
            let land = GPU.bake(Kernels.run("skyLand", se, [(ms, .same)]), se), ld = GPU.bake(Kernels.maskedBlur(bs, land, r, bs), se), near = GPU.bake(land.blur(r), se), edge = Kernels.run("skyEdge", se, [(Kernels.maskedBlur(bs, sm, r, bs), .same), (ld, .same), (sm.blur(r), .same), (near, .same)]).blur(w)
            b = Kernels.run("skyK", ext, [(b, .same), (both(m1, m2), .same), (up(Kernels.maskedBlur(bs, sm, l * 0.012, bs)), .same), (i, .same), (up(edge), .same), (up(land.blur(w)), .same), (up(ns.blur(l * 0.04)), .same), (up(Kernels.maskedBlur(bs, sm, l * 0.2, bs)), .same), (up(ns.blur(l * 0.2)), .same), (up(ld), .same), (up(near), .same)]) }
        guard e.used(.bgBlur, .bgClean, .bgExposure, .bgSaturation) else { return b }
        // 只用背景像素做模糊，人物边缘不会发晕
        // 镜头式虚化：圆形光斑、亮点更醒目；半径大时先缩小再算，速度快且结果一致
        func bokeh(_ s: Double) -> CIImage {
            let inv = m1.applyingFilter("CIColorMatrix", parameters: ["inputRVector": Kernels.f4(-5), "inputGVector": Kernels.f4(0), "inputBVector": Kernels.f4(0), "inputBiasVector": Kernels.f4(1)]).applyingFilter("CIColorClamp"), k = min(1, 14 / max(1, s)), sm = CGRect(x: 0, y: 0, width: max(8, (ext.width * k).rounded()), height: max(8, (ext.height * k).rounded()))
            func small(_ i: CIImage) -> CIImage { k > 0.99 ? i : i.clampedToExtent().transformed(by: CGAffineTransform(scaleX: sm.width / ext.width, y: sm.height / ext.height), highQualityDownsample: true).cropped(to: sm) }
            func disc(_ i: CIImage) -> CIImage { GPU.bake(small(i).clampedToExtent().applyingFilter("CIDiscBlur", parameters: [kCIInputRadiusKey: max(0.5, s * k)]).applyingGaussianBlur(sigma: max(0.5, s * k * 0.12)).cropped(to: sm), sm) }
            let r = Kernels.run("divMask", sm, [(disc(Kernels.run("bokehW", ext, [(b, .same), (inv, .same)])), .same), (disc(Kernels.run("bokehA", ext, [(b, .same), (inv, .same)])), .same), (small(b).blur(max(1, s * k)), .same)])
            return k > 0.99 ? r : GPU.bake(r, sm).fit(ext.size) }
        /// 看得到脚时，脚边地面保持清楚，越远越虚
        func lens(_ s: Double) -> CIImage {
            let an = photo.an, H = Double(an.size.height), sc = ext.height / H; var f = Kernels.f4(0)
            if let sp = an.personSpan(), sp.1 > H * 0.02, let bd = an.bodies.first(where: { $0["aL"] != nil || $0["aR"] != nil }), let nk = bd["neck"], let hp = bd["root"] ?? bd["hL"] ?? bd["hR"] { let foot = min(bd["aL"]?.y ?? 1e9, bd["aR"]?.y ?? 1e9), eye = hp.y + (nk.y - hp.y) * 0.6; if eye - foot > H * 0.12 { f = Kernels.f4(max(sp.1, foot - (eye - foot) * 0.08) * sc, eye * sc, 1) } }
            if f.z < 0.5 { return bokeh(s) }; return Kernels.run("depthK", ext, [(b, .same), (bokeh(max(0.8, s * 0.33)), .same), (bokeh(max(1, s * 0.66)), .same), (bokeh(s), .same)], [f]) }

        let bl = e.used(.bgBlur) ? lens(max(0.5, e[.bgBlur] / 100 * long * 0.022)) : b, cl = e.used(.bgClean) ? { let inv = m1.applyingFilter("CIColorMatrix", parameters: ["inputRVector": Kernels.f4(-5), "inputGVector": Kernels.f4(0), "inputBVector": Kernels.f4(0), "inputBiasVector": Kernels.f4(1)]).applyingFilter("CIColorClamp"); return Kernels.maskedBlur(b, inv, long * 0.012, Kernels.maskedBlur(b, inv, long * 0.06, b)) }() : b
        return Kernels.run("bgAdj", ext, [(b, .same), (bl, .same), (cl, .same), (m1, .same)], [Kernels.f4(e[.bgBlur] / 100, e[.bgClean] / 100, e[.bgExposure] / 100, e[.bgSaturation] / 100)])
    }
    static func fill(_ path: String, _ ext: CGRect, top: Bool = false) -> CIImage? {
        guard let i = CIImage(contentsOf: URL(fileURLWithPath: path), options: [.applyOrientationProperty: true]) else { return nil }
        let e = i.extent, s = max(ext.width / e.width, ext.height * (top ? 0.75 : 1) / e.height), w = e.width * s, h = e.height * s
        return i.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: s, y: s)).concatenating(CGAffineTransform(translationX: (ext.width - w) / 2, y: top ? ext.height - h : (ext.height - h) / 2))).clampedToExtent().cropped(to: ext)
    }
    func replaceBg(_ b: CIImage, _ e: Edit, _ m1: CIImage, _ ext: CGRect, _ long: Double) -> CIImage {
        var nb: CIImage; switch e.bgMode {
        case .color: nb = CIImage(color: CIColor(red: e.bgColor.r, green: e.bgColor.g, blue: e.bgColor.b, colorSpace: GPU.srgb)!).cropped(to: ext)
        case .image: guard let p = e.bgImage, let i = Engine.fill(p, ext) else { return b }; nb = i
        case .clear: guard photo.an.mw > 0 else { return b }; nb = b // 透明底：这里只清理边缘颜色，透明度在最后加
        default: return b }
        let inv = m1.applyingFilter("CIColorMatrix", parameters: ["inputRVector": Kernels.f4(-1.1), "inputGVector": Kernels.f4(0), "inputBVector": Kernels.f4(0), "inputBiasVector": Kernels.f4(1)]).applyingFilter("CIColorClamp")
        let be = Kernels.maskedBlur(b, inv, long * 0.012, b), core = Kernels.run("coreM", ext, [(m1, .same)]), inner = Kernels.maskedBlur(b, core, long * 0.008, Kernels.maskedBlur(b, core, long * 0.03, b)), near = Kernels.channel(m1, 0).blur(max(1, long * 0.0016))
        return Kernels.run("bgFill", ext, [(b, .same), (m1, .same), (be, .same), (nb, .same), (inner, .same), (near, .same)], [e.bgMode == .clear ? 1.0 : 0.0])
    }
    // MARK: 局部
    func mask(_ l: LocalAdj, _ b: CIImage, _ m1: CIImage, _ m2: CIImage, _ ext: CGRect) -> CIImage {
        let inv = l.invert ? 1.0 : 0.0, W = ext.width, H = ext.height
        switch l.kind {
        case .person, .background, .skin, .hair, .clothes, .sky:
            let k: Double = [.person: 0, .background: 1, .skin: 2, .hair: 3, .clothes: 4, .sky: 5][l.kind]!; return Kernels.run("pickM", ext, [(m1, .same), (m2, .same)], [k, inv])
        case .linear: return Kernels.run("linM", ext, [], [CIVector(x: l.a.x * W, y: l.a.y * H), CIVector(x: l.b.x * W, y: l.b.y * H), inv])
        case .radial: return Kernels.run("radM", ext, [], [CIVector(x: l.a.x * W, y: l.a.y * H), CIVector(x: max(4, abs(l.b.x - l.a.x) * W), y: max(4, abs(l.b.y - l.a.y) * H)), max(0.05, l.feather * 3), inv])
        case .luma, .color: let L = max(W, H); return Kernels.run("rangeM", ext, [(b, .same)], [Kernels.f4(l.lo, l.hi, max(0.02, l.feather)), Kernels.f4(l.color.r, l.color.g, l.color.b, l.kind == .color ? 1 : 0), inv]).clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: L * 0.0014]).applyingGaussianBlur(sigma: L * 0.0012).cropped(to: ext)
        case .brush:
            var h = Hasher(); h.combine(l.strokes); h.combine(l.invert); let k = h.finalize(); if let c = strokeCache[k] { return c.fit(ext.size) }
            let i = Engine.brush(l.strokes, ext.size, feather: l.feather, invert: l.invert); if strokeCache.count > 24 { strokeCache.removeAll() }; strokeCache[k] = i; return i.fit(ext.size)
        }
    }
    static func brush(_ ss: [Stroke], _ size: CGSize, feather: Double, invert: Bool) -> CIImage {
        let s = 1280 / max(size.width, size.height), w = Int(size.width * s), h = Int(size.height * s), L = Double(max(w, h)); let r = ss.map { $0.radius }.max() ?? 0.01
        var g = Raster.gray(w, h, .identity, r * L * 0.35) { c in for st in ss { let p = st.pts.map { V2($0.x * Double(w), $0.y * Double(h)) }, q = st.radius * L, k = st.erase ? 0.0 : 1.0; if p.count == 1 { c.setFillColor(gray: k, alpha: 1); c.fillEllipse(in: CGRect(x: p[0].x - q, y: p[0].y - q, width: 2 * q, height: 2 * q)) } else { Raster.poly(c, p, q * 2, k) } } }
        if invert { for i in g.indices { g[i] = 255 - g[i] } }; let z = [UInt8](repeating: 0, count: w * h); return Raster.pack(g, z, z, w, h)
    }
    func local(_ b: CIImage, _ l: LocalAdj, _ m1: CIImage, _ m2: CIImage, _ ext: CGRect, _ long: Double) -> CIImage {
        let bl = l.blur > 0 ? b.blur(l.blur / 100 * long * 0.015) : (l.clarity != 0 ? b.blur(long * 0.01) : b)
        return Kernels.run("localK", ext, [(b, .same), (bl, .same), (mask(l, b, m1, m2, ext), .same)], [Engine.f(l.exposure, l.contrast / 100, l.highlights / 100, l.shadows / 100), Engine.f(l.temp / 100, l.tint / 100, l.saturation / 100, l.clarity / 100), Kernels.f4(l.blur, l.hue / 100)])
    }
    // MARK: 裁剪
    public struct Geo { public var t: CGAffineTransform; public var out: CGRect
        func pre(_ e: CGRect) -> CGRect { out.applying(CGAffineTransform(translationX: 0, y: 0)).applying(t.inverted()).intersection(e) } }
    /// t：原图坐标 → 裁剪前坐标；out：裁剪框
    public static func geometry(_ size: CGSize, _ c: Crop) -> Geo {
        let q = ((c.quarter % 4) + 4) % 4, W = size.width, H = size.height, rw = q % 2 == 0 ? W : H, rh = q % 2 == 0 ? H : W
        var t = CGAffineTransform(translationX: -W / 2, y: -H / 2); if c.flipH { t = t.concatenating(CGAffineTransform(scaleX: -1, y: 1)) }
        t = t.concatenating(CGAffineTransform(rotationAngle: Double(q) * .pi / 2)); let a = c.angle * .pi / 180, z = abs(cos(a)) + abs(sin(a)) * max(rw / rh, rh / rw)
        t = t.concatenating(CGAffineTransform(rotationAngle: a)).concatenating(CGAffineTransform(scaleX: z, y: z)).concatenating(CGAffineTransform(translationX: rw / 2, y: rh / 2))
        return Geo(t: t, out: CGRect(x: c.rect[0] * rw, y: c.rect[1] * rh, width: max(8, c.rect[2] * rw), height: max(8, c.rect[3] * rh)).integral)
    }
    func cropped(_ b: CIImage, _ c: Crop, _ size: CGSize) -> CIImage {
        if c.isIdentity { return b }; var i = b; let W = size.width, H = size.height
        if c.perspV != 0 || c.perspH != 0 { let v = c.perspV / 100 * 0.18, h = c.perspH / 100 * 0.18, tv = max(0, v) * W, bv = max(0, -v) * W, lh = max(0, -h) * H, rh = max(0, h) * H
            i = i.applyingFilter("CIPerspectiveTransform", parameters: ["inputTopLeft": CIVector(x: -tv, y: H + lh), "inputTopRight": CIVector(x: W + tv, y: H + rh), "inputBottomLeft": CIVector(x: -bv, y: -lh), "inputBottomRight": CIVector(x: W + bv, y: -rh)]) }
        let g = Engine.geometry(size, c); return i.clampedToExtent().transformed(by: g.t, highQualityDownsample: false).cropped(to: g.out).transformed(by: CGAffineTransform(translationX: -g.out.minX, y: -g.out.minY))
    }
    /// 画面上的点（形变后）→ 原图上的点，供消除笔使用
    public func unwarp(_ p: Pt, _ e: Edit) -> Pt { var q = V2(p.x * photo.an.size.width, p.y * photo.an.size.height); for o in Warp.ops(e, photo.an) { q = o.map(q) }; return Pt(q.x / photo.an.size.width, q.y / photo.an.size.height) }
    public func makeHeal(_ e: Edit, _ s: [Stroke]) -> Heal? {
        let scale = min(1, 2560 / max(photo.src.size.width, photo.src.size.height)), size = CGSize(width: (photo.src.size.width * scale).rounded(), height: (photo.src.size.height * scale).rounded())
        let b = healAll(photo.src.image(Source.RawKey(scale: scale)), e.heals, CGRect(origin: .zero, size: size))
        return Inpaint.heal(b, s.map { Stroke(pts: $0.pts.map { unwarp($0, e) }, radius: $0.radius) })
    }
}
extension Analysis {
    func hairColor(_ i: Int) -> CIVector { // 发际线填充用色，w>0 表示取到了头发
        return hairCols[i] ?? CIVector(x: 0.12, y: 0.09, z: 0.08, w: 0) }
}
