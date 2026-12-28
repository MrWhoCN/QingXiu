import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision
import simd

/// 多张合成：包围曝光合成、全景接片、多张堆栈。结果写成 16 位 TIFF，可以继续修
public enum Merge {
    public enum Kind: String, CaseIterable, Sendable { case hdr = "HDR 合成", pano = "全景接片", clean = "去除路人", smooth = "慢门效果", night = "堆栈降噪", star = "星轨" }
    public enum Err: LocalizedError { case few, few3, same, align(Int), mixed, write
        public var errorDescription: String? { switch self { case .same: "这几张几乎是同一个画面，不需要接片。想降低噪点可以改用“堆栈降噪”"; case .few: "请至少选中 2 张照片"; case .few3: "去除路人至少需要 3 张同机位的照片，5 张以上效果最好"; case .align(let i): "第 \(i) 张和前一张对不上。全景需要相邻照片重叠三成左右，其他合成需要同一个机位。"; case .mixed: "这几张照片的尺寸或方向不同，无法合成"; case .write: "合成结果写入失败，请检查磁盘空间" } } }

    // MARK: 载入
    struct Frame { let url: URL, src: Source, meta: PhotoMeta }
    static func load(_ us: [URL]) throws -> [Frame] { try us.map { Frame(url: $0, src: try Source($0), meta: Source.meta($0)) } }
    /// 线性画面，统一到第一张的亮度基准之外不做任何调整
    static func image(_ f: Frame, _ scale: Double, like r: Frame? = nil) -> CIImage {
        var e = Edit(); if let r, f.src.isRaw, r.src.isRaw { e[.temp] = Source.slider(asShot: f.src.asShotTemp, kelvin: r.src.asShotTemp) } // 白平衡统一到参考张，接缝处不会变色
        return f.src.image(f.src.key(e, scale: scale))
    }
    static func small(_ i: CIImage, _ w: Int, _ h: Int) -> CIImage { i.clampedToExtent().transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY).concatenating(CGAffineTransform(scaleX: Double(w) / i.extent.width, y: Double(h) / i.extent.height)), highQualityDownsample: true).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)) }
    /// 对齐用的灰度图：拉平曝光差异，只留结构
    static func plate(_ i: CIImage, _ w: Int, _ h: Int) -> CGImage? {
        let px = GPU.rgba8(small(i, w, h), w, h); let Y = (0..<w * h).map { (Float(px[$0 * 4]) + 2 * Float(px[$0 * 4 + 1]) + Float(px[$0 * 4 + 2])) / 1020 }, m = Analysis.box(Y, w, h, max(4, w / 24)), s = Analysis.box((0..<w * h).map { abs(Y[$0] - m[$0]) }, w, h, max(4, w / 24))
        var o = [UInt8](repeating: 0, count: w * h * 4); for i in 0..<w * h { let v = UInt8(max(0, min(255, 128 + (Y[i] - m[i]) / (s[i] + 0.012) * 42))); o[i * 4] = v; o[i * 4 + 1] = v; o[i * 4 + 2] = v; o[i * 4 + 3] = 255 }
        return CGDataProvider(data: Data(o) as CFData).flatMap { CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: GPU.srgb, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent) }
    }
    /// 求把 b 变到 a 坐标系的单应矩阵（像素，左下原点，w×h 尺度）
    static func homography(_ b: CGImage, to a: CGImage) -> simd_double3x3? {
        let r = VNHomographicImageRegistrationRequest(targetedCGImage: b); do { try VNImageRequestHandler(cgImage: a).perform([r]) } catch { return nil }
        guard let m = r.results?.first?.warpTransform else { return nil }
        let d = simd_double3x3(SIMD3<Double>(m.columns.0), SIMD3<Double>(m.columns.1), SIMD3<Double>(m.columns.2)); return abs(d.determinant) > 1e-6 ? d : nil
    }
    static func shift(_ b: CGImage, to a: CGImage) -> simd_double3x3? { let t = VNTranslationalImageRegistrationRequest(targetedCGImage: b); try? VNImageRequestHandler(cgImage: a).perform([t]); return (t.results?.first?.alignmentTransform).map { simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3($0.tx, $0.ty, 1)) } }
    /// 画面里有内容的格子占比。月亮、黑夜里的一盏灯只占一小块，透视对齐会算出乱七八糟的形变
    static func filled(_ i: CIImage) -> Double { let W = 160, H = 120, p = GPU.rgba8(small(i, W, H), W, H); var c = 0; for cy in 0..<6 { for cx in 0..<8 { var lo = 255, hi = 0; for y in 0..<20 { for x in 0..<20 { let v = Int(p[((cy * 20 + y) * W + cx * 20 + x) * 4 + 1]); lo = min(lo, v); hi = max(hi, v) } }; if hi - lo > 14 { c += 1 } } }; return Double(c) / 48 }
    static func apply(_ m: simd_double3x3, _ p: V2) -> V2 { let q = m * SIMD3(p.x, p.y, 1); return V2(q.x / q.z, q.y / q.z) }
    static func warp(_ i: CIImage, _ m: simd_double3x3) -> CIImage {
        let e = i.extent; func c(_ x: Double, _ y: Double) -> CIVector { let q = apply(m, V2(x, y)); return CIVector(x: q.x, y: q.y) }
        return i.applyingFilter("CIPerspectiveTransform", parameters: ["inputBottomLeft": c(e.minX, e.minY), "inputBottomRight": c(e.maxX, e.minY), "inputTopLeft": c(e.minX, e.maxY), "inputTopRight": c(e.maxX, e.maxY)])
    }
    static func scaled(_ m: simd_double3x3, _ k: Double) -> simd_double3x3 { let s = simd_double3x3(diagonal: SIMD3(k, k, 1)), t = simd_double3x3(diagonal: SIMD3(1 / k, 1 / k, 1)); return s * m * t }
    /// 对齐是否可信：四角位移不能太离谱，重叠区里的结构要对得上
    static func score(_ a: CGImage, _ b: CGImage, _ m: simd_double3x3) -> Double {
        let W = a.width, H = a.height, r = CGRect(x: 0, y: 0, width: W, height: H), w = warp(CIImage(cgImage: b), m).composited(over: CIImage(color: .clear).cropped(to: r)).cropped(to: r); let p = GPU.rgba8(CIImage(cgImage: a), W, H), q = GPU.rgba8(w, W, H); var n = 0.0, sa = 0.0, sb = 0.0, aa = 0.0, bb = 0.0, ab = 0.0
        for i in stride(from: 0, to: W * H, by: 3) where q[i * 4 + 3] > 250 { let x = Double(p[i * 4]), y = Double(q[i * 4]); n += 1; sa += x; sb += y; aa += x * x; bb += y * y; ab += x * y }
        guard n > Double(W * H) / 60 else { return 0 }; let c = ab / n - sa / n * sb / n, v = max(1e-6, aa / n - sa / n * sa / n), u = max(1e-6, bb / n - sb / n * sb / n); return c / (v * u).squareRoot()
    }

    /// 原尺寸精修：小图上算出的对齐放大后会差几个像素，叠起来就糊了。在细节最多的地方取若干小块逐一比对，求出剩余偏差。返回把 b 修正到 a 的矩阵
    static func refine(_ a: CIImage, _ b: CIImage, _ ext: CGRect, affine: Bool = true) -> simd_double3x3? {
        let q = 1 / 8.0, w = Int(ext.width * q), h = Int(ext.height * q); guard w > 60, h > 60 else { return nil }; let A = GPU.rgba8(small(a, w, h), w, h), B = GPU.rgba8(small(b, w, h), w, h); func lum(_ p: [UInt8], _ i: Int) -> Float { Float(p[i * 4]) + 2 * Float(p[i * 4 + 1]) + Float(p[i * 4 + 2]) }
        var g = [Float](repeating: 0, count: w * h); for y in 1..<h - 1 { for x in 1..<w - 1 { let i = y * w + x; if A[i * 4 + 3] > 0, B[i * 4 + 3] > 0 { let gx = abs(lum(A, i + 1) - lum(A, i - 1)), gy = abs(lum(A, i + w) - lum(A, i - w)); g[i] = min(gx, 160) * 0.5 + min(gy, 160) * 0.5 + min(gx, gy) } } }; let e = Analysis.box(g, w, h, 9)
        let P = 160, R = 20, N = P + 2 * R, nx = 8, ny = 6, mg = Int(Double(N) * q / 2) + 2; var pts: [(Int, Int)] = []
        for cy in 0..<ny { for cx in 0..<nx { var best: Float = 6, at = (-1, -1); for y in stride(from: max(mg, cy * h / ny), to: min(h - mg, (cy + 1) * h / ny), by: 2) { for x in stride(from: max(mg, cx * w / nx), to: min(w - mg, (cx + 1) * w / nx), by: 2) where e[y * w + x] > best { best = e[y * w + x]; at = (x, y) } }; if at.0 >= 0 { pts.append(at) } } }
        struct Hit { var p: V2, d: V2, s: Double }; var tiles: [(V2, [Float], [Float])] = []
        for (x, y) in pts { let c = V2((Double(x) / q).rounded(), (ext.height - Double(y) / q).rounded()), t = CGAffineTransform(translationX: -(c.x - Double(N) / 2), y: -(c.y - Double(N) / 2)), pa = GPU.rgba8(a.transformed(by: t), N, N), pb = GPU.rgba8(b.transformed(by: t), N, N); tiles.append((c, (0..<N * N).map { lum(pa, $0) }, (0..<N * N).map { lum(pb, $0) })) }
        var hits = [Hit?](repeating: nil, count: tiles.count)
        hits.withUnsafeMutableBufferPointer { H in nonisolated(unsafe) let out = H; DispatchQueue.concurrentPerform(iterations: tiles.count) { k in let (c, a, b) = tiles[k]
            func ncc(_ dx: Int, _ dy: Int, _ st: Int) -> Double { var n: Float = 0, sa: Float = 0, sb: Float = 0, aa: Float = 0, bb: Float = 0, ab: Float = 0; for y in stride(from: R, to: R + P, by: st) { for x in stride(from: R, to: R + P, by: st) { let u = a[y * N + x] - 400, v = b[(y + dy) * N + x + dx] - 400; n += 1; sa += u; sb += v; aa += u * u; bb += v * v; ab += u * v } }; let va = aa / n - sa / n * sa / n, vb = bb / n - sb / n * sb / n; return va < 30 || vb < 30 ? 0 : Double((ab / n - sa / n * sb / n) / (va * vb).squareRoot()) }
            var m = (0.0, 0, 0); for dy in stride(from: -R + 1, through: R - 1, by: 2) { for dx in stride(from: -R + 1, through: R - 1, by: 2) { let s = ncc(dx, dy, 4); if s > m.0 { m = (s, dx, dy) } } }; guard m.0 > 0.5 else { return }; let (x0, y0) = (m.1, m.2); m.0 = 0
            for dy in max(-R + 1, y0 - 2)...min(R - 1, y0 + 2) { for dx in max(-R + 1, x0 - 2)...min(R - 1, x0 + 2) { let s = ncc(dx, dy, 2); if s > m.0 { m = (s, dx, dy) } } }; guard m.0 > 0.7, abs(m.1) < R - 1, abs(m.2) < R - 1 else { return }
            func sub(_ l: Double, _ c: Double, _ r: Double) -> Double { let d = l - 2 * c + r; return abs(d) < 1e-9 ? 0 : max(-0.5, min(0.5, 0.5 * (l - r) / d)) }
            let fx = Double(m.1) + sub(ncc(m.1 - 1, m.2, 1), ncc(m.1, m.2, 1), ncc(m.1 + 1, m.2, 1)), fy = Double(m.2) + sub(ncc(m.1, m.2 - 1, 1), ncc(m.1, m.2, 1), ncc(m.1, m.2 + 1, 1)); out[k] = Hit(p: c, d: V2(fx, -fy), s: m.0) } }
        var f = hits.compactMap { $0 }; Segmenter.dbg("精修 取样\(tiles.count) 命中\(f.count) " + f.prefix(8).map { String(format: "%.1f,%.1f", $0.d.x, $0.d.y) }.joined(separator: " ")); guard f.count >= 2 || (f.first?.s ?? 0) > 0.9 else { return nil }
        func med(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }; let c = V2(ext.midX, ext.midY), L = max(ext.width, ext.height) / 2
        var t = V2(med(f.map { $0.d.x }), med(f.map { $0.d.y })), X = SIMD3(t.x, 0.0, 0.0), Y = SIMD3(t.y, 0.0, 0.0); func at(_ p: V2) -> V2 { let v = SIMD3(1, (p.x - c.x) / L, (p.y - c.y) / L); return V2(simd_dot(X, v), simd_dot(Y, v)) }
        // 取样点铺得够开才拟合旋转和缩放，否则只修平移；动的东西会被当成离群点剔除
        let wide = f.count >= 8 && f.map({ $0.p.x }).max()! - f.map({ $0.p.x }).min()! > ext.width * 0.5 && f.map({ $0.p.y }).max()! - f.map({ $0.p.y }).min()! > ext.height * 0.3
        for lim in affine ? [12.0, 5.0, 2.5, 1.5] : [12.0, 6.0] { let g = f.filter { ($0.d - at($0.p)).len < lim }; guard g.count >= max(1, f.count / 3) else { break }
            if affine && wide && g.count >= 6 { var S = simd_double3x3(0), bx = SIMD3(0.0, 0, 0), by = bx; for h in g { let v = SIMD3(1, (h.p.x - c.x) / L, (h.p.y - c.y) / L); S += simd_double3x3(v * v.x, v * v.y, v * v.z); bx += v * h.d.x; by += v * h.d.y }; for i in 0..<3 { S[i][i] += 1e-4 }; X = S.inverse * bx; Y = S.inverse * by } else { t = V2(med(g.map { $0.d.x }), med(g.map { $0.d.y })); X = SIMD3(t.x, 0, 0); Y = SIMD3(t.y, 0, 0) } }
        f = f.filter { ($0.d - at($0.p)).len < (affine ? 1.5 : 5) }; Segmenter.dbg(String(format: "精修 可信%d 平移 %.2f %.2f", f.count, X.x, Y.x)); guard f.count >= min(3, max(1, hits.compactMap { $0 }.count / 2)) else { return nil }
        // a(p) 对应 b(p + d)：求 p → p + d 的逆
        let F = simd_double3x3(SIMD3(1 + X.y / L, Y.y / L, 0), SIMD3(X.z / L, 1 + Y.z / L, 0), SIMD3(X.x - X.y * c.x / L - X.z * c.y / L, Y.x - Y.y * c.x / L - Y.z * c.y / L, 1)); return F.inverse
    }

    // MARK: 入口
    /// 合成并写到 dir，返回文件地址。progress 0~1
    public static func run(_ k: Kind, _ us: [URL], to dir: URL, progress: @escaping (Double) -> Void) throws -> URL {
        guard us.count >= 2 else { throw Err.few }; let fs = try load(us); progress(0.05)
        let out: CIImage = k == .pano ? try panorama(fs, progress) : try stack(k, fs, progress)
        let base = us[0].deletingPathExtension().lastPathComponent, tag = [Kind.hdr: "HDR", .pano: "全景", .clean: "去路人", .smooth: "慢门", .night: "降噪", .star: "星轨"][k]!; try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var u = dir.appendingPathComponent("\(base)-\(tag).tif"), n = 1; while FileManager.default.fileExists(atPath: u.path) { n += 1; u = dir.appendingPathComponent("\(base)-\(tag)-\(n).tif") }
        try write(out, u, like: us[0]); progress(1); return u
    }
    static func write(_ i: CIImage, _ u: URL, like src: URL) throws {
        let cs = CGColorSpace(name: CGColorSpace.displayP3)!; guard let cg = GPU.ctx.createCGImage(i, from: i.extent.integral, format: .RGBA16, colorSpace: cs), let d = CGImageDestinationCreateWithURL(u as CFURL, UTType.tiff.identifier as CFString, 1, nil) else { throw Err.write }
        var p: [CFString: Any] = [:]; if let s = CGImageSourceCreateWithURL(src as CFURL, nil), let q = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] { for k in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary] { p[k] = q[k] }; if let t = q[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { p[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFModel: t[kCGImagePropertyTIFFModel] ?? "", kCGImagePropertyTIFFMake: t[kCGImagePropertyTIFFMake] ?? "", kCGImagePropertyTIFFCompression: 5] } }
        p[kCGImagePropertyOrientation] = 1; CGImageDestinationAddImage(d, cg, p as CFDictionary); if !CGImageDestinationFinalize(d) { throw Err.write }
    }

    // MARK: 同机位合成
    static func stack(_ k: Kind, _ fs: [Frame], _ progress: (Double) -> Void) throws -> CIImage {
        let S = fs[0].src.size; guard fs.allSatisfy({ abs($0.src.size.width - S.width) < 4 && abs($0.src.size.height - S.height) < 4 }) else { throw Err.mixed }
        if k == .clean, fs.count < 3 { throw Err.few3 }
        let long = max(S.width, S.height), sc = 1.0, ext = CGRect(x: 0, y: 0, width: S.width.rounded(), height: S.height.rounded()), ak = min(1, 1600 / long), aw = Int(S.width * ak), ah = Int(S.height * ak)
        // 参考张：HDR 用中间曝光，其余用中间一张
        let small = fs.map { image($0, ak, like: fs[0]) }, lum = small.map { i -> Double in let p = GPU.rgba8(Merge.small(i, 64, 64), 64, 64); return Double((0..<4096).reduce(0) { $0 + Int(p[$1 * 4 + 1]) }) / 4096 }
        let ref = k == .hdr ? lum.indices.sorted { lum[$0] < lum[$1] }[lum.count / 2] : fs.count / 2, plates = small.map { plate($0, aw, ah) }, sparse = filled(small[ref]) < 0.3; guard let pr = plates[ref] else { throw Err.align(ref + 1) }
        var ims: [CIImage] = [], safe = ext; let base = GPU.bake(image(fs[ref], sc, like: fs[0]).cropped(to: ext), ext)
        for i in fs.indices { if i == ref { ims.append(base); continue }; var im = GPU.bake(image(fs[i], sc, like: fs[0]).cropped(to: ext), ext)
            do { guard let p = plates[i] else { throw Err.align(i + 1) }; let id = matrix_identity_double3x3, s0 = score(pr, p, id); var m = id, best = s0
                if k != .star, let q = sparse ? shift(p, to: pr) : homography(p, to: pr) { let s1 = score(pr, p, q), c = [V2(0, 0), V2(Double(aw), 0), V2(0, Double(ah)), V2(Double(aw), Double(ah))].map { (apply(q, $0) - $0).len }.max()!; if s1 > s0 + 0.004, c < Double(max(aw, ah)) * 0.12 { m = q; best = s1 } }
                if best < 0.25, k != .star { throw Err.align(i + 1) }
                var T = m == id ? id : scaled(m, S.width * sc / Double(aw)); if k != .star, let r = refine(base, m == id ? im : GPU.bake(warp(im, T).composited(over: CIImage(color: .clear).cropped(to: ext)).cropped(to: ext), ext), ext, affine: !sparse) { T = r * T }
                if T != id { im = warp(im, T).composited(over: im).cropped(to: ext); let q = [V2(0, 0), V2(ext.width, 0), V2(0, ext.height), V2(ext.width, ext.height)].map { apply(T, $0) }; let x0 = max(q[0].x, q[2].x, 0), x1 = min(q[1].x, q[3].x, ext.width), y0 = max(q[0].y, q[1].y, 0), y1 = min(q[2].y, q[3].y, ext.height); if x1 > x0, y1 > y0 { safe = safe.intersection(CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) } } }
            ims.append(GPU.bake(im, ext)); progress(0.1 + 0.4 * Double(i + 1) / Double(fs.count)) }
        // 手持会有位移：四周只有部分照片拍到的窄边裁掉，不留错位的线
        func trim(_ i: CIImage) -> CIImage { let r = safe.insetBy(dx: safe.width < ext.width ? 2 : 0, dy: safe.height < ext.height ? 2 : 0), c = CGRect(x: r.minX.rounded(.up), y: r.minY.rounded(.up), width: r.maxX.rounded(.down) - r.minX.rounded(.up), height: r.maxY.rounded(.down) - r.minY.rounded(.up)); return c.width * c.height < ext.width * ext.height * 0.6 || c == ext ? i : i.cropped(to: c).transformed(by: CGAffineTransform(translationX: -c.minX, y: -c.minY)) }
        func mean(_ a: [CIImage]) -> CIImage { var o = a[0]; for i in 1..<a.count { o = Kernels.run("mixK", ext, [(o, .same), (a[i], .same)], [1.0 / Double(i + 1)]); if i % 3 == 0 { o = GPU.bake(o, ext) } }; return o }
        switch k {
        case .star: var o = ims[0]; for i in ims.dropFirst() { o = GPU.bake(Kernels.run("maxK", ext, [(o, .same), (i, .same)]), ext) }; return finish(o, fs[ref])
        case .smooth: return trim(finish(mean(ims), fs[ref]))
        case .night: // 平均降噪：和参考张差别大的像素（动的东西）用参考张
            var o = ims[ref], n = 1.0; for i in ims.indices where i != ref { n += 1; o = GPU.bake(Kernels.run("nightK", ext, [(o, .same), (ims[i], .same), (ims[ref].blur(3), .same), (ims[i].blur(3), .same)], [1.0 / n]), ext) }; return trim(finish(o, fs[ref]))
        case .clean: // 中位数：每个位置取多数照片里都出现的内容，走动的人会消失
            var a = ims; if a.count % 2 == 0 { a.removeLast() }; if a.count > 5 { let s = Double(a.count) / 5; a = (0..<5).map { a[Int(Double($0) * s)] } }
            return trim(finish(a.count == 3 ? Kernels.run("med3", ext, a.map { ($0, .same) }) : Kernels.run("med5", ext, a.map { ($0, .same) }), fs[ref]))
        case .hdr: let o = merge(ims, ref, ext, fs[ref].src.isRaw); progress(0.9); return trim(o)
        case .pano: return ims[0]
        }
    }
    /// RAW 解码后是线性场景亮度，写成文件前过一道和单张照片相同的影调过渡
    static func finish(_ i: CIImage, _ f: Frame) -> CIImage { f.src.isRaw ? Kernels.run("toneK", i.extent, [(i, .same), (Kernels.gamma(i), .same), (CIImage(color: .black).cropped(to: i.extent), .same)], [Kernels.f4(1, 1, 1, 0), Kernels.f4(0), Kernels.f4(0, 1, 0, 0)]) : i }
    /// 先按曝光倍数把几张还原成同一套场景亮度，再把过大的明暗跨度温和地收进屏幕范围：局部对比不变，不会发灰、没有光晕
    static func merge(_ ims: [CIImage], _ ref: Int, _ ext: CGRect, _ raw: Bool) -> CIImage {
        let w = 240, h = max(8, Int(240 * ext.height / ext.width)), px = ims.map { i -> [Float] in var f = [Float](repeating: 0, count: w * h * 4); GPU.ctx.render(small(i, w, h), toBitmap: &f, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: GPU.work); return f }
        var g = [Double](repeating: 1, count: ims.count); for i in ims.indices where i != ref { var v: [Double] = []; for (lo, hi) in [(0.04, 0.8), (0.008, 0.95)] where v.count < 60 { v = (0..<w * h).compactMap { let a = Double(px[ref][$0 * 4 + 1]), b = Double(px[i][$0 * 4 + 1]); return a > lo && a < hi && b > lo && b < hi ? b / a : nil } }; v.sort(); if !v.isEmpty { g[i] = v[v.count / 2] } }
        let dark = g.indices.min { g[$0] < g[$1] }!, bright = g.indices.max { g[$0] < g[$1] }!; var acc = CIImage(color: .clear).cropped(to: ext), top = g.max()!
        top = max(top, 1); for i in ims.indices { acc = GPU.bake(Kernels.run("hdrAdd", ext, [(acc, .same), (ims[i], .same)], [Kernels.f4(g[i], top, i == dark ? 1 : 0, i == bright ? 1 : 0)]), ext) }
        let r = GPU.bake(Kernels.run("unpre", ext, [(acc, .same)]), ext), L = max(ext.width, ext.height), lg = Kernels.run("hdrLog", ext, [(r, .same)]); return Kernels.run("hdrMap", ext, [(r, .same), (Kernels.guided(lg, L * 0.022, 0.0009), .same)])
    }

    // MARK: 全景
    static func panorama(_ all: [Frame], _ progress: (Double) -> Void) throws -> CIImage {
        var fs = all; let S = fs[0].src.size; var n = fs.count; let total = Double(n) * S.width * S.height; var sc = min(1, (120e6 / total).squareRoot()); let ak = min(1, 2400 / max(S.width, S.height))
        // 先投到圆柱面：相机左右转动时，相邻两张之间只剩平移，接得直
        func focal(_ f: Frame, _ W: Double) -> Double { let mm = f.meta.focal > 0 ? f.meta.focal : 35; return mm / 36 * max(W, W * f.src.size.height / f.src.size.width) }
        func cyl(_ f: Frame, _ k: Double) -> CIImage { let i0 = image(f, k, like: all[0]), i = GPU.bake(i0, i0.extent) /* 先解码好，否则每个图块都会重新解码整张 RAW */, e = i.extent, F = focal(f, e.width), hw = (F * atan(e.width / 2 / F)).rounded(.down); let r = CGRect(x: 0, y: 0, width: hw * 2, height: e.height); return Kernels.run("cylK", r, [(i, .all)], [CIVector(x: e.width / 2, y: e.height / 2), CIVector(x: hw, y: e.height / 2), F]) }
        var sm: [CIImage] = [], pl: [CGImage] = []; for f in fs { let c = cyl(f, ak), b = GPU.bake(c, c.extent); sm.append(b); guard let p = plate(b.composited(over: CIImage(color: .black)).cropped(to: b.extent), Int(b.extent.width), Int(b.extent.height)) else { throw Err.align(sm.count) }; pl.append(p) }
        progress(0.2)
        // 相邻两张配准；每张都换算到第一张的坐标
        var M = [matrix_identity_double3x3]; for i in 1..<n { guard let m = pair(pl[i - 1], pl[i]) else { throw Err.align(i + 1) }; M.append(M[i - 1] * m); progress(0.2 + 0.2 * Double(i) / Double(n)) }
        // 同一个画面连拍了几张时只留一张，重复的帮不上忙，还会在画面中间留下接缝
        do { let W = Double(pl[0].width), H = Double(pl[0].height), c = V2(W / 2, H / 2); var keep = [0]; for i in 1..<n { let d = apply(M[i], c) - apply(M[keep.last!], c); if abs(d.x) > W * 0.1 || abs(d.y) > H * 0.1 { keep.append(i) } }; guard keep.count > 1 else { throw Err.same }; if keep.count < n { fs = keep.map { fs[$0] }; sm = keep.map { sm[$0] }; pl = keep.map { pl[$0] }; M = keep.map { M[$0] }; n = keep.count } }
        // 摆正：以照片里真实的地平线为准；认不出地平线时，当作每张都端平了拍。不能用首尾中心连线，拍的时候俯仰变了就会整个歪掉
        do { var a: [Double] = []; for i in 0..<n { let o = apply(M[i], V2(Double(pl[0].width) / 2, Double(pl[0].height) / 2)), x = apply(M[i], V2(Double(pl[0].width) / 2 + 100, Double(pl[0].height) / 2)), r = atan2(x.y - o.y, x.x - o.x); let q = VNDetectHorizonRequest(); if let cg = GPU.ctx.createCGImage(sm[i].composited(over: CIImage(color: .black)).cropped(to: sm[i].extent), from: sm[i].extent, format: .RGBA8, colorSpace: GPU.srgb) { try? VNImageRequestHandler(cgImage: cg).perform([q]) }; let h = q.results?.first.map { Double($0.angle) } ?? 0; a.append(r + (abs(h) < 0.2 ? h : 0)); Segmenter.dbg(String(format: "全景 第%d张 转角 %.2f° 地平线 %.2f°", i + 1, r * 57.3, h * 57.3)) }
            a.sort(); let t = -(a.count % 2 == 1 ? a[a.count / 2] : (a[a.count / 2 - 1] + a[a.count / 2]) / 2), R = simd_double3x3(SIMD3(cos(t), sin(t), 0), SIMD3(-sin(t), cos(t), 0), SIMD3(0, 0, 1)); M = M.map { R * $0 } }
        // 曝光补偿：让重叠区亮度一致
        var gain = [1.0]; for i in 1..<n { gain.append(gain[i - 1] * overlapGain(sm[i - 1], sm[i], M[i - 1].inverse * M[i])) }; let gm = pow(gain.reduce(1, *), 1 / Double(n)); gain = gain.map { $0 / gm }
        do { var q: [V2] = []; for i in 0..<n { let e = sm[i].extent; q += [V2(0, 0), V2(e.width, 0), V2(0, e.height), V2(e.width, e.height)].map { apply(M[i], $0) } }; let w = q.map { $0.x }.max()! - q.map { $0.x }.min()!, h = q.map { $0.y }.max()! - q.map { $0.y }.min()!; sc = min(sc, 16000 * ak / max(w, h)) } // 成片长边不超过 16000 像素
        let fw = cyl(fs[0], sc).extent, k = fw.width / sm[0].extent.width; var boxes: [CGRect] = []; func full(_ i: Int) -> simd_double3x3 { scaled(M[i], k) }
        for i in 0..<n { let q = [V2(0, 0), V2(fw.width, 0), V2(0, fw.height), V2(fw.width, fw.height)].map { apply(full(i), $0) }; boxes.append(CGRect(x: q.map { $0.x }.min()!, y: q.map { $0.y }.min()!, width: q.map { $0.x }.max()! - q.map { $0.x }.min()!, height: q.map { $0.y }.max()! - q.map { $0.y }.min()!)) }
        var u = boxes[0]; for b in boxes { u = u.union(b) }; u = u.integral; guard u.width < 40000, u.height < 40000, u.width * u.height < 300e6 else { throw Err.align(n) }
        let sh = simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(-u.minX, -u.minY, 1)), ext = CGRect(x: 0, y: 0, width: u.width, height: u.height)
        // 每张按离边缘的远近给权重；低频用宽过渡、细节用窄过渡，接缝处不会重影也没有色块
        let band = max(ext.width, ext.height) * 0.006, none = CIImage(color: .clear).cropped(to: ext); var acc: CIImage?
        for i in 0..<n { autoreleasepool { let c = cyl(fs[i], sc), e = c.extent, im = GPU.bake(Kernels.run("gainK", e, [(c, .same)], [gain[i], CIVector(x: e.width, y: e.height)]), e), one0 = GPU.bake(warp(im, sh * full(i)).composited(over: none).cropped(to: ext), ext), one = acc.flatMap { refine($0, one0, ext, affine: false) }.map { GPU.bake(warp(im, $0 * sh * full(i)).composited(over: none).cropped(to: ext), ext) } ?? one0
            acc = acc.map { GPU.bake(blend($0, one, ext, band), ext) } ?? one }; progress(0.45 + 0.5 * Double(i + 1) / Double(n)) }
        let o = acc!, r = inner(o, ext); return finish(Kernels.run("unpre", ext, [(o, .same)]).cropped(to: r).transformed(by: CGAffineTransform(translationX: -r.minX, y: -r.minY)), fs[0])
    }
    static func pair(_ a: CGImage, _ b: CGImage) -> simd_double3x3? {
        // 先用平移大致定位，再做单应精修；两种都试，取重叠区最吻合的
        var c: [(simd_double3x3, Double)] = []; let t = VNTranslationalImageRegistrationRequest(targetedCGImage: b); try? VNImageRequestHandler(cgImage: a).perform([t])
        if let v = t.results?.first?.alignmentTransform { let m = simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(v.tx, v.ty, 1)); c.append((m, score(a, b, m))) }
        if let h = homography(b, to: a) { let q = apply(h, V2(Double(a.width) / 2, Double(a.height) / 2)); if q.x.isFinite { c.append((h, score(a, b, h))) } }
        if let r = search(a, b) { c.append((r, score(a, b, r))) }
        guard let best = c.max(by: { $0.1 < $1.1 }), best.1 > 0.3 else { return nil }; return best.0
    }
    /// 兜底：缩小后穷举平移，适合纹理重复或曝光差异大的情况
    static func search(_ a: CGImage, _ b: CGImage) -> simd_double3x3? {
        let k = 160 / Double(max(a.width, a.height)), w = Int(Double(a.width) * k), h = Int(Double(a.height) * k), A = GPU.rgba8(CIImage(cgImage: a).fit(CGSize(width: w, height: h)), w, h), B = GPU.rgba8(CIImage(cgImage: b).fit(CGSize(width: w, height: h)), w, h); var best = (0.0, 0, 0)
        func ncc(_ dx: Int, _ dy: Int) -> Double { var n = 0.0, ab = 0.0, aa = 0.0, bb = 0.0; for y in max(0, dy)..<min(h, h + dy) { for x in max(0, dx)..<min(w, w + dx) { let p = Double(A[(y * w + x) * 4]) - 128, q = Double(B[((y - dy) * w + x - dx) * 4]) - 128; n += 1; ab += p * q; aa += p * p; bb += q * q } }; return n > Double(w * h) / 8 ? ab / max(1, (aa * bb).squareRoot()) : 0 }
        for dy in stride(from: -h / 4, through: h / 4, by: 1) { for dx in stride(from: -w * 5 / 6, through: w * 5 / 6, by: 1) { let s = ncc(dx, dy); if s > best.0 { best = (s, dx, dy) } } }
        guard best.0 > 0.25 else { return nil }; return simd_double3x3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(Double(best.1) / k, -Double(best.2) / k, 1))
    }
    static func overlapGain(_ a: CIImage, _ b: CIImage, _ m: simd_double3x3) -> Double {
        let W = Int(a.extent.width), H = Int(a.extent.height), r = CGRect(x: 0, y: 0, width: W, height: H), p = GPU.rgba8(a.composited(over: CIImage(color: .clear).cropped(to: r)), W, H), q = GPU.rgba8(warp(b, m).composited(over: CIImage(color: .clear).cropped(to: r)).cropped(to: r), W, H); var v: [Double] = []
        for i in stride(from: 0, to: W * H, by: 7) where q[i * 4 + 3] > 250 && p[i * 4 + 3] > 250 { let x = Double(p[i * 4 + 1]) / 255, y = Double(q[i * 4 + 1]) / 255; if x > 0.1, x < 0.85, y > 0.1, y < 0.85 { v.append(pow(x / y, 2.2)) } }; v.sort(); return v.count > 80 ? min(3, max(0.33, v[v.count / 2])) : 1
    }
    /// 两张（带透明度）叠到一起：低频宽过渡，高频窄过渡
    static func blend(_ a: CIImage, _ b: CIImage, _ ext: CGRect, _ band: Double) -> CIImage {
        let w = Kernels.run("seamW", ext, [(a, .same), (b, .same)]), soft = GPU.bake(w.blur(band * 5), ext, linear: false), hard = GPU.bake(w.blur(max(1.5, band * 0.12)), ext, linear: false), la = GPU.bake(a.blur(band * 0.7), ext), lb = GPU.bake(b.blur(band * 0.7), ext)
        return Kernels.run("seamK", ext, [(a, .same), (b, .same), (la, .same), (lb, .same), (soft, .same), (hard, .same)])
    }
    /// 自动裁掉四周空白：从整幅开始，哪条边空白多就收哪条
    static func inner(_ i: CIImage, _ ext: CGRect) -> CGRect {
        let k = 600 / max(ext.width, ext.height), w = max(8, Int(ext.width * k)), h = max(8, Int(ext.height * k)), p = GPU.rgba8(Kernels.run("covK", ext, [(i, .same)]).fit(CGSize(width: w, height: h)), w, h, space: nil); func ok(_ x: Int, _ y: Int) -> Bool { p[(y * w + x) * 4] > 250 }
        var x0 = 0, x1 = w - 1, y0 = 0, y1 = h - 1; while x1 - x0 > w / 4, y1 - y0 > h / 4 { let t = (x0...x1).filter { !ok($0, y0) }.count, b = (x0...x1).filter { !ok($0, y1) }.count, l = (y0...y1).filter { !ok(x0, $0) }.count, r = (y0...y1).filter { !ok(x1, $0) }.count; let a = [Double(t) / Double(x1 - x0), Double(b) / Double(x1 - x0), Double(l) / Double(y1 - y0), Double(r) / Double(y1 - y0)], j = a.indices.max { a[$0] < a[$1] }!; if a[j] == 0 { break }; switch j { case 0: y0 += 1; case 1: y1 -= 1; case 2: x0 += 1; default: x1 -= 1 } }
        return CGRect(x: Double(x0 + 1) / k, y: ext.height - Double(y1) / k, width: Double(x1 - x0 - 1) / k, height: Double(y1 - y0 - 1) / k).integral.intersection(ext)
    }
}
