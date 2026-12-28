import CoreImage
import ImageIO
import UniformTypeIdentifiers
import CWebP

/// 各种照片格式的读取。系统能读的交给系统，其余（PSB、少见机型的 RAW）在这里补上。
enum Formats {
    static let readable: Set<String> = Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])
    /// 打开普通图片，返回摆正后的画面；透明部分铺白底
    static func open(_ url: URL) -> CIImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "psb" || ext == "psd", let c = Photoshop.read(url) { return CIImage(cgImage: c) }
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(s) > 0 else { return Photoshop.read(url).map { CIImage(cgImage: $0) } }
        let i = CGImageSourceGetPrimaryImageIndex(s), d = CGImageSourceCopyPropertiesAtIndex(s, i, nil) as? [CFString: Any] ?? [:], rgb = (d[kCGImagePropertyColorModel] as? String) == (kCGImagePropertyColorModelRGB as String), alpha = d[kCGImagePropertyHasAlpha] as? Bool ?? false
        var r: CIImage?
        if rgb, let c = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), !c.extent.isInfinite, c.extent.width > 0, c.colorSpace?.model != .indexed { r = c }
        else if let cg = CGImageSourceCreateImageAtIndex(s, i, nil), let c = toRGB(cg) { r = CIImage(cgImage: c).oriented(forExifOrientation: Int32(d[kCGImagePropertyOrientation] as? Int ?? 1)) } // CMYK、灰度、索引色统一转成 RGB
        guard let r else { return nil }
        return alpha ? r.composited(over: CIImage(color: .white).cropped(to: r.extent)) : r
    }
    static func toRGB(_ c: CGImage) -> CGImage? {
        guard let x = CGContext(data: nil, width: c.width, height: c.height, bitsPerComponent: 16, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: c.width, height: c.height); x.interpolationQuality = .none; x.draw(c, in: r); return x.makeImage()
    }
    /// RAW 文件里自带的最大一张 JPEG 预览。系统不认识的机型用它代替
    static func embedded(_ url: URL) -> CIImage? {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe), d.count > 1000 else { return nil }
        var at: [(Int, Int, Int)] = []
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            var i = 0; let n = b.count - 4; while i < n { guard let p = memchr(b.baseAddress! + i, 0xFF, n - i) else { break }; let j = b.baseAddress!.distance(to: UnsafeRawPointer(p)); i = j + 1
                if b[j + 1] == 0xD8, b[j + 2] == 0xFF, [0xE0, 0xE1, 0xDB, 0xC0, 0xC4, 0xEE, 0xE2].contains(b[j + 3]), let (w, h) = size(b, j + 2), w >= 160 { at.append((j, w, h)) } }
        }
        let o = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }?[kCGImagePropertyOrientation] as? Int
        for (j, _, _) in at.sorted(by: { $0.1 * $0.2 > $1.1 * $1.2 }).prefix(6) {
            guard let s = CGImageSourceCreateWithData(d.subdata(in: j..<d.count) as CFData, [kCGImageSourceTypeIdentifierHint: UTType.jpeg.identifier] as CFDictionary), let c = CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary), let r = c.colorSpace?.model == .rgb ? c : toRGB(c) else { continue }
            let own = (CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int; return CIImage(cgImage: r).oriented(forExifOrientation: Int32(own ?? o ?? 1))
        }
        return nil
    }
    /// 读 JPEG 段里的尺寸；传感器数据用的无损 JPEG（SOF3）不算预览
    private static func size(_ b: UnsafeRawBufferPointer, _ s: Int) -> (Int, Int)? {
        var i = s; for _ in 0..<64 { guard i + 9 < b.count, b[i] == 0xFF else { return nil }; let m = b[i + 1]; if m == 0xC0 || m == 0xC1 || m == 0xC2 { return (Int(b[i + 7]) << 8 | Int(b[i + 8]), Int(b[i + 5]) << 8 | Int(b[i + 6])) }; if m == 0xC3 || m == 0xDA || m == 0xD9 { return nil }; i += 2 + (Int(b[i + 2]) << 8 | Int(b[i + 3])) }; return nil
    }
    static func webp(_ cg: CGImage, _ q: Double, alpha: Bool, icc: Data?, exif: Data? = nil) -> Data? {
        let w = cg.width, h = cg.height; guard w <= 16383, h <= 16383 else { return nil }; var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let sp = cg.colorSpace, let x = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: sp, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }; x.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        if alpha { for i in 0..<w * h { let a = Int(px[i * 4 + 3]); if a > 0, a < 255 { for k in 0..<3 { px[i * 4 + k] = UInt8(min(255, (Int(px[i * 4 + k]) * 255 + a / 2) / a)) } } } } // WebP 存的是未预乘的颜色
        var p: UnsafePointer<UInt8>?, n = 0; guard qx_webp(px, Int32(w), Int32(h), Float(q * 100), alpha ? 1 : 0, &p, &n) == 1, let p else { return nil }; defer { qx_webp_free(p) }
        return wrap(Data(bytes: p, count: n), w, h, alpha, icc, exif)
    }
    /// 加上色彩描述和拍摄信息（VP8X 容器）
    private static func wrap(_ d: Data, _ w: Int, _ h: Int, _ alpha: Bool, _ icc: Data?, _ exif: Data?) -> Data {
        guard d.count > 12, icc != nil || exif != nil else { return d }
        func le(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(v >> ($0 * 8) & 255) }) }
        func chunk(_ t: String, _ b: Data) -> Data { var o = Data(t.utf8) + le(b.count, 4) + b; if b.count % 2 == 1 { o.append(0) }; return o }
        var i = 12, body = Data(), has = false; let b = [UInt8](d)
        while i + 8 <= b.count { let t = String(decoding: b[i..<i + 4], as: UTF8.self), n = Int(b[i + 4]) | Int(b[i + 5]) << 8 | Int(b[i + 6]) << 16 | Int(b[i + 7]) << 24, e = min(b.count, i + 8 + n + n % 2); if t != "VP8X" { body += Data(b[i..<e]); if t == "ALPH" { has = true } }; i = e }
        let flags = (icc != nil ? 0x20 : 0) | (alpha || has ? 0x10 : 0) | (exif != nil ? 0x08 : 0)
        var o = Data("WEBP".utf8) + chunk("VP8X", le(flags, 4) + le(w - 1, 3) + le(h - 1, 3)); if let icc { o += chunk("ICCP", icc) }; o += body; if let exif { o += chunk("EXIF", exif) }
        return Data("RIFF".utf8) + le(o.count, 4) + o
    }
}

/// PSD / PSB。读：合成图（8、16、32 位，RGB、灰度、CMYK）。写：分层文件，可带“原图”图层。
enum Photoshop {
    struct Reader { let b: UnsafeRawBufferPointer; var i = 0
        mutating func u(_ n: Int) -> Int { guard n >= 0, i + n <= b.count else { i = b.count + 1; return 0 }; var v = 0; for k in 0..<n { v = v << 8 | Int(b[i + k]) }; i += n; return v }
        mutating func skip(_ n: Int) { i = n < 0 || n > b.count - i ? b.count + 1 : i + n }
        var ok: Bool { i <= b.count } }
    static func read(_ url: URL) -> CGImage? { guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }; return d.withUnsafeBytes { parse($0) } }
    static func parse(_ b: UnsafeRawBufferPointer) -> CGImage? {
        var r = Reader(b: b); guard b.count > 40, r.u(4) == 0x38425053 else { return nil }; let ver = r.u(2); guard ver == 1 || ver == 2 else { return nil }
        r.skip(6); let ch = r.u(2), H = r.u(4), W = r.u(4), depth = r.u(2), mode = r.u(2); guard W > 0, H > 0, W <= 300000, H <= 300000, [8, 16, 32].contains(depth) else { return nil }
        guard let n = [1: 1, 3: 3, 4: 4][mode], ch >= n else { return nil }; r.skip(r.u(4))
        var icc: Data?; let rl = r.u(4), end = r.i + rl; guard r.ok, end <= b.count else { return nil }
        while r.ok, r.i + 12 <= end { guard r.u(4) == 0x3842494D else { break }; let id = r.u(2), nl = r.u(1); r.skip(nl + (nl + 1) % 2); let s = r.u(4), at = r.i; r.skip(s + s % 2); if id == 1039, r.ok { icc = Data(b[at..<at + s]) } }
        r.i = end; r.skip(r.u(ver == 2 ? 8 : 4)); let comp = r.u(2), bps = depth / 8, row = W * bps; guard r.ok, comp <= 1 else { return nil }
        // 每个通道每一行的起始位置
        var at = [Int](), len = [Int](); at.reserveCapacity(n * H); len.reserveCapacity(n * H)
        if comp == 0 { for k in 0..<n * H { at.append(r.i + k * row); len.append(row) } } else { let all = ch * H; for _ in 0..<all { len.append(r.u(ver == 2 ? 4 : 2)) }; guard r.ok else { return nil }; var p = r.i; for k in 0..<n * H { at.append(p); p += len[k] } }
        guard let l = at.last, l + (len[n * H - 1]) <= b.count else { return nil }
        let bpr = row * n, buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bpr * H); buf.initialize(repeating: 0, count: bpr * H)
        nonisolated(unsafe) let src = b, out = buf; let starts = at, lens = len, flip: UInt8 = mode == 4 ? 255 : 0 // PSD 的 CMYK 是反相存储
        DispatchQueue.concurrentPerform(iterations: H) { y in
            withUnsafeTemporaryAllocation(of: UInt8.self, capacity: row) { t in
                for c in 0..<n { let s = starts[c * H + y], e = s + lens[c * H + y]
                    if comp == 0 { for k in 0..<row { t[k] = src[s + k] } } else { var i = s, o = 0; while i < e, o < row { let v = Int(Int8(bitPattern: src[i])); i += 1; if v >= 0 { for _ in 0...v where i < e && o < row { t[o] = src[i]; i += 1; o += 1 } } else if v != -128, i < e { let q = src[i]; i += 1; for _ in 0..<(1 - v) where o < row { t[o] = q; o += 1 } } }; while o < row { t[o] = 0; o += 1 } }
                    let q = out + y * bpr + c * bps; if bps == 1 { for x in 0..<W { q[x * n] = t[x] ^ flip } } else { for x in 0..<W { for k in 0..<bps { q[x * n * bps + k] = t[x * bps + k] ^ (bps == 2 ? flip : 0) } } } } }
        }
        let data = Data(bytesNoCopy: buf, count: bpr * H, deallocator: .custom { p, _ in p.assumingMemoryBound(to: UInt8.self).deallocate() })
        var cs = icc.flatMap { CGColorSpace(iccData: $0 as CFData) }; if cs?.numberOfComponents != n { cs = nil }
        let sp = cs ?? (n == 1 ? CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)! : n == 4 ? CGColorSpaceCreateDeviceCMYK() : CGColorSpace(name: depth == 32 ? CGColorSpace.linearSRGB : CGColorSpace.sRGB)!)
        var info = CGImageAlphaInfo.none.rawValue; if bps == 2 { info |= CGBitmapInfo.byteOrder16Big.rawValue } else if bps == 4 { info |= CGBitmapInfo.byteOrder32Big.rawValue | CGBitmapInfo.floatComponents.rawValue }
        guard let p = CGDataProvider(data: data as CFData), let i = CGImage(width: W, height: H, bitsPerComponent: depth, bitsPerPixel: depth * n, bytesPerRow: bpr, space: sp, bitmapInfo: CGBitmapInfo(rawValue: info), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return n == 3 ? i : Formats.toRGB(i)
    }
    static func pack(_ r: UnsafeBufferPointer<UInt8>, _ o: inout [UInt8]) {
        let n = r.count; var i = 0; while i < n { var j = i + 1; while j < n, r[j] == r[i], j - i < 128 { j += 1 }
            if j - i >= 3 { o.append(UInt8(truncatingIfNeeded: 1 - (j - i))); o.append(r[i]); i = j } else { var k = i; while k < n, k - i < 128 { if k + 2 < n, r[k] == r[k + 1], r[k] == r[k + 2] { break }; k += 1 }; o.append(UInt8(k - i - 1)); for q in i..<k { o.append(r[q]) }; i = k } }
    }
    /// 每个图层是一张 RGBA（未预乘）。layers 从下到上排列，merged 是合成图
    static func write(_ layers: [(name: String, px: [UInt8])], merged: [UInt8], _ W: Int, _ H: Int, alpha: Bool, dpi: Int, icc: Data?, big force: Bool = false) -> Data {
        let big = force || max(W, H) > 30000 || W * H * (layers.count + 1) * 4 > 1_900_000_000; var o = Data()
        func be(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> ((n - 1 - $0) * 8)) }) }
        /// 返回一个通道的（行长表，压缩数据）
        func plane(_ px: [UInt8], _ c: Int) -> (Data, Data) { let step = 64, cnt = (H + step - 1) / step; var parts = [([Int], [UInt8])](repeating: ([], []), count: cnt)
            px.withUnsafeBufferPointer { s in parts.withUnsafeMutableBufferPointer { out in nonisolated(unsafe) let s = s, out = out; DispatchQueue.concurrentPerform(iterations: cnt) { k in var rows = [Int](), d = [UInt8](); d.reserveCapacity(step * W); var t = [UInt8](repeating: 0, count: W); for y in k * step..<min(H, (k + 1) * step) { for x in 0..<W { t[x] = s[(y * W + x) * 4 + c] }; let b = d.count; t.withUnsafeBufferPointer { pack($0, &d) }; rows.append(d.count - b) }; out[k] = (rows, d) } } }
            var a = Data(), b = Data(); for (r, d) in parts { for n in r { a += be(n, big ? 4 : 2) }; b += Data(d) }; return (a, b) }
        func rgba(_ px: [UInt8], _ order: [Int]) -> [(Data, Data)] { order.map { plane(px, $0) } }
        let ch = alpha ? 4 : 3; o += Data("8BPS".utf8) + be(big ? 2 : 1, 2) + Data(count: 6) + be(ch, 2) + be(H, 4) + be(W, 4) + be(8, 2) + be(3, 2) + be(0, 4)
        func res(_ id: Int, _ d: Data) -> Data { Data("8BIM".utf8) + be(id, 2) + be(0, 2) + be(d.count, 4) + d + Data(count: d.count % 2) }
        var rs = res(1005, be(dpi << 16, 4) + be(1, 2) + be(1, 2) + be(dpi << 16, 4) + be(1, 2) + be(1, 2)); if let icc { rs += res(1039, icc) }; o += be(rs.count, 4) + rs
        var rec = Data(), img = Data(), lw = big ? 8 : 4
        for l in layers { rec += be(0, 4) + be(0, 4) + be(H, 4) + be(W, 4) + be(4, 2); let ps = rgba(l.px, [3, 0, 1, 2]); for (k, p) in ps.enumerated() { rec += be(k == 0 ? 0xFFFF : k - 1, 2) + be(2 + p.0.count + p.1.count, lw); img += be(1, 2) + p.0 + p.1 }
            let asc = Data("Layer".utf8), nm = be(asc.count, 1) + asc + Data(count: (4 - (asc.count + 1) % 4) % 4), u16 = Array(l.name.utf16); var uni = be(u16.count, 4); for c in u16 { uni += be(Int(c), 2) }; uni += Data(count: (4 - uni.count % 4) % 4)
            let extra = be(0, 4) + be(0, 4) + nm + Data("8BIMluni".utf8) + be(uni.count, 4) + uni; rec += Data("8BIMnorm".utf8) + be(255, 1) + be(0, 1) + be(0, 1) + be(0, 1) + be(extra.count, 4) + extra }
        var info = be(alpha ? -layers.count : layers.count, 2) + rec + img; if info.count % 2 == 1 { info.append(0) }; lw = big ? 8 : 4; let sec = be(info.count, lw) + info + be(0, 4); o += be(sec.count, lw) + sec
        let m = rgba(merged, alpha ? [0, 1, 2, 3] : [0, 1, 2]); o += be(1, 2); for p in m { o += p.0 }; for p in m { o += p.1 }; return o
    }
}
