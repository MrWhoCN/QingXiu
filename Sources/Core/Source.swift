import Foundation
import CoreImage
import ImageIO
import Metal
import UniformTypeIdentifiers

public enum GPU {
    public static let device = MTLCreateSystemDefaultDevice()!
    public static let queue = device.makeCommandQueue()!
    public static let work = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
    public static let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
    /// 系统在着色器尚未编译好时会改用“通用着色器”顶替，参数较多的核在那条路径上会算错（整幅变成黑底红块）。
    /// 必须在首次使用 Core Image 之前关闭；应用入口与命令行工具都会先调用它。
    public static let setup: Void = { setenv("CI_ENABLE_UBER_SHADER", "0", 1); setenv("CI_ASYNC_KERNEL_COMPILE", "0", 1) }()
    public static let ctx: CIContext = { _ = setup; return makeCtx() }()
    /// 只用于 RAW 解码：缓存传感器解码结果，拖动曝光、色温时不用重新解码
    public static let rawCtx: CIContext = { _ = setup; return CIContext(mtlCommandQueue: queue, options: [.workingColorSpace: work, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: true, .name: "qingxiu-raw"]) }()
    /// 只用于把画面画到屏幕上：和后台计算分开，界面不用等它们
    public static let screen: CIContext = { _ = setup; return makeCtx() }()
    static func makeCtx() -> CIContext { let o: [CIContextOption: Any] = [.workingColorSpace: work, .workingFormat: CIFormat.RGBAh, .cacheIntermediates: false, .name: "qingxiu"]; return CIContext(mtlCommandQueue: queue, options: o) }
    /// 渲染成半浮点纹理，作为后续阶段的缓存
    public static func bake(_ img: CIImage, _ rect: CGRect, linear: Bool = true, with c: CIContext? = nil) -> CIImage {
        let r = rect.integral
        // 显卡贴图单边最多 16384 像素。超宽的全景分块固化再拼起来，否则固化失败，后面每一步都会把前面全部重算，等于卡死
        if r.width > 16384 || r.height > 16384 { var o: CIImage?; let S = 8192.0, m = 4.0 // 相邻两块多留几像素重叠，缩放时不会露缝
            for y in stride(from: r.minY, to: r.maxY, by: S) { for x in stride(from: r.minX, to: r.maxX, by: S) { let b = bake(img, CGRect(x: x - m, y: y - m, width: S + 2 * m, height: S + 2 * m).intersection(r), linear: linear, with: c); o = o.map { b.composited(over: $0) } ?? b } }; return (o ?? img).cropped(to: r) }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: max(1, Int(r.width)), height: max(1, Int(r.height)), mipmapped: false)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]; d.storageMode = .private
        guard let t = device.makeTexture(descriptor: d) else { return img }
        let dst = CIRenderDestination(mtlTexture: t, commandBuffer: nil); dst.colorSpace = linear ? work : nil; dst.isFlipped = false
        // 大图分 4 条渲染：临时缓冲少一大截，速度不变
        let bands = r.width * r.height > 12e6 ? 4 : 1, bh = (r.height / Double(bands)).rounded(.up)
        do { for k in 0..<bands { let y = Double(k) * bh, h = min(bh, r.height - y); if h <= 0 { break }; try autoreleasepool { _ = try (c ?? ctx).startTask(toRender: img, from: CGRect(x: r.minX, y: r.minY + y, width: r.width, height: h), to: dst, at: CGPoint(x: 0, y: y)).waitUntilCompleted() } } } catch { FileHandle.standardError.write("渲染失败：\(error)\n".data(using: .utf8)!) }
        let out = CIImage(mtlTexture: t, options: [.colorSpace: linear ? work : NSNull()])!
        return out.transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY))
    }
    public static func rgba8(_ img: CIImage, _ w: Int, _ h: Int, space: CGColorSpace? = srgb) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: w * h * 4)
        ctx.render(img, toBitmap: &b, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: space)
        return b // 第 0 行为图像顶部
    }
}

public struct PhotoMeta: Codable, Hashable {
    public var camera = "", lens = "", iso = 0, shutter = 0.0, aperture = 0.0, focal = 0.0, date: Date? = nil, width = 0, height = 0
}

/// 原片。RAW 使用系统 RAW 引擎解码传感器数据（佳能 CR2 / CR3 / CRW 等）。
public final class Source {
    public static let rawExt: Set<String> = ["cr2", "cr3", "crw", "nef", "nefx", "nrw", "arw", "axr", "sr2", "srf", "raf", "rw2", "raw", "rwl", "orf", "ori", "pef", "ptx", "dng", "gpr", "3fr", "fff", "iiq", "cap", "mos", "mef", "srw", "x3f", "mrw", "erf", "dcr", "kdc", "dxo"]
    public static let imgExt: Set<String> = ["jpg", "jpeg", "jpe", "jfif", "png", "tif", "tiff", "heic", "heif", "hif", "heics", "avif", "avci", "webp", "jxl", "psd", "psb", "jp2", "j2k", "jpf", "jpx", "exr", "hdr", "tga", "bmp", "dib", "gif", "mpo", "pbm", "pgm", "ppm"]
    public static func supported(_ u: URL) -> Bool { let e = u.pathExtension.lowercased(); return rawExt.contains(e) || imgExt.contains(e) }
    /// 用户明确指定的文件：扩展名不认识时再看文件内容
    public static func openable(_ u: URL) -> Bool { supported(u) || CGImageSourceCreateWithURL(u as CFURL, nil).flatMap { CGImageSourceGetType($0) as String? }.flatMap { UTType($0) }?.conforms(to: .image) == true }

    public let url: URL, isRaw: Bool
    public let note: String?                   // 打开时需要告诉用户的情况
    public let size: CGSize                    // 摆正后的像素尺寸
    public let asShotTemp: Double, asShotTint: Double
    private let flat: CIImage?
    private var raw: CIRAWFilter?, nlDef: Float = 0, ncDef: Float = 0; private let lock = NSLock()
    public let baseEV: Double                  // 让默认亮度与机内 JPG 一致的基准曝光
    public enum Err: LocalizedError { case unreadable(String), rawUnsupported(String)
        public var errorDescription: String? { switch self { case .unreadable: "文件可能已经损坏，或者不是有效的图片。"; case .rawUnsupported: "系统暂时不支持这个机型的 RAW，文件里也没有可用的预览图。" } } }

    public init(_ url: URL) throws {
        self.url = url; var i: CIImage?, msg: String?
        if Source.rawExt.contains(url.pathExtension.lowercased()) {
            if let f = CIRAWFilter(imageURL: url), f.nativeSize.width > 0, let o = f.outputImage, o.extent.width > 0 {
                isRaw = true; note = nil; size = CGSize(width: o.extent.width.rounded(), height: o.extent.height.rounded())
                asShotTemp = Double(f.neutralTemperature); asShotTint = Double(f.neutralTint); flat = nil; baseEV = Source.matchCamera(url, f); return
            }
            i = Formats.embedded(url); if i == nil { throw Err.rawUnsupported(url.lastPathComponent) } // 系统还不支持的机型：退回机内预览，至少能修能导出
            msg = "系统还不支持这个机型的 RAW，已改用机内预览打开，可调范围会小一些"
        } else { i = Formats.open(url) }
        guard let i, !i.extent.isInfinite, i.extent.width > 0 else { throw Err.unreadable(url.lastPathComponent) }
        isRaw = false; note = msg; flat = i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY))
        size = i.extent.size; asShotTemp = 5500; asShotTint = 0; baseEV = 0
    }
    /// 用内嵌的机内预览估算基准曝光：比较中间调像素的亮度差，取中位数，迭代到一致。没有内嵌预览时不调整。
    static func matchCamera(_ url: URL, _ f: CIRAWFilter) -> Double {
        guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let t = CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 512] as CFDictionary), t.width > 60, t.height > 60 else { return 0 }
        let W = 96, H = 96, box = CGRect(x: 0, y: 0, width: W, height: H)
        func lum(_ i: CIImage) -> [Float] {
            let e = i.extent, m = i.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: Double(H) / e.height, kCIInputAspectRatioKey: (Double(W) / e.width) / (Double(H) / e.height)]).clampedToExtent()
            var b = [Float](repeating: 0, count: W * H * 4); GPU.ctx.render(m, toBitmap: &b, rowBytes: W * 16, bounds: box, format: .RGBAf, colorSpace: GPU.work)
            return (0..<W * H).map { 0.229 * b[$0 * 4] + 0.692 * b[$0 * 4 + 1] + 0.079 * b[$0 * 4 + 2] }
        }
        let cam = lum(CIImage(cgImage: t)), n = max(f.nativeSize.width, f.nativeSize.height)
        // 预览带黑边（机内裁切比例）时两者构图不同，不能逐点比较
        let e = f.outputImage?.extent ?? .zero; guard e.height > 0, abs(e.width / e.height - Double(t.width) / Double(t.height)) < 0.03 else { return 0 }
        f.scaleFactor = Float(min(1, 512 / n)); f.extendedDynamicRangeAmount = 1; var ev = 0.0
        for _ in 0..<4 {
            f.exposure = Float(ev); guard let o = f.outputImage else { return 0 }; let r = lum(o)
            var d = [Double](); for i in cam.indices where cam[i] > 0.04 && cam[i] < 0.75 && r[i] > 0.002 { d.append(log2(Double(cam[i] / r[i]))) }
            guard d.count > W * H / 50 else { return 0 }; d.sort(); let m = d[d.count / 2]; ev = min(1.2, max(-1.2, ev + m)); if abs(m) < 0.03 { break }
        }
        // 有些设备（大疆等）的 DNG 本身反差就很大，照着预览提亮会把天空和灯光烧掉：烧掉的面积不能比预览多
        if ev > 0.1, url.pathExtension.lowercased() == "dng" { func hot(_ a: [Float]) -> Double { Double(a.filter { $0 > 0.93 }.count) / Double(a.count) }; let lim = hot(cam) + 0.01; for _ in 0..<5 { f.exposure = Float(ev); guard let o = f.outputImage, hot(lum(o)) > lim else { break }; ev *= 0.6 }; if ev < 0.08 { ev = 0 } }
        return ev
    }
    /// 影响解码的参数；变化时才需要重新解码
    public struct RawKey: Hashable { var ev = 0.0, temp = 0.0, tint = 0.0, nl = 0.0, nc = 0.0, lens = true, scale = 1.0 }
    public func key(_ e: Edit, scale: Double) -> RawKey {
        isRaw ? RawKey(ev: e[.exposure], temp: e[.temp], tint: e[.tint], nl: e[.noiseLuma], nc: e[.noiseColor], lens: e.lensCorrection, scale: scale) : RawKey(scale: scale)
    }
    /// 色温滑杆 → 开尔文（按 mired 等距移动，向右变暖）
    public static func kelvin(asShot: Double, slider: Double) -> Double { min(50000, max(2000, 1e6 / max(20, 1e6 / asShot - slider * 1.3))) }
    public static func slider(asShot: Double, kelvin: Double) -> Double { min(100, max(-100, (1e6 / asShot - 1e6 / kelvin) / 1.3)) }

    public func image(_ k: RawKey) -> CIImage {
        if let flat {
            if k.scale >= 0.999 { return flat }
            return flat.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k.scale]).norm(to: size, k.scale)
        }
        lock.lock(); defer { lock.unlock() }
        if raw == nil { raw = CIRAWFilter(imageURL: url); nlDef = raw?.luminanceNoiseReductionAmount ?? 0; ncDef = raw?.colorNoiseReductionAmount ?? 0 }
        guard let f = raw else { return CIImage.black } // 解码器是复用的，下面每个参数都必须重新设置
        f.scaleFactor = Float(k.scale)
        f.exposure = Float(k.ev + baseEV)
        f.neutralTemperature = Float(Source.kelvin(asShot: asShotTemp, slider: k.temp))
        f.neutralTint = Float(asShotTint + k.tint * 0.6)
        f.extendedDynamicRangeAmount = 1            // 保留 1.0 以上的高光，供“高光”滑杆找回
        if f.isHighlightRecoverySupported { f.isHighlightRecoveryEnabled = true }
        if f.isLensCorrectionSupported { f.isLensCorrectionEnabled = k.lens }
        if f.isLuminanceNoiseReductionSupported { f.luminanceNoiseReductionAmount = k.nl > 0 ? Float(k.nl / 100) : nlDef }
        if f.isColorNoiseReductionSupported { f.colorNoiseReductionAmount = k.nc > 0 ? Float(max(0.5, k.nc / 100)) : ncDef }
        guard let o = f.outputImage else { return CIImage.black }
        return o.norm(to: size, k.scale)
    }
    public static func meta(_ url: URL) -> PhotoMeta {
        var m = PhotoMeta()
        guard let s = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary), let d = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] else { return m }
        m.width = d[kCGImagePropertyPixelWidth] as? Int ?? 0; m.height = d[kCGImagePropertyPixelHeight] as? Int ?? 0
        if let t = d[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { m.camera = (t[kCGImagePropertyTIFFModel] as? String ?? "").trimmingCharacters(in: .whitespaces) }
        if let x = d[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            m.iso = (x[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first ?? x[kCGImagePropertyExifRecommendedExposureIndex] as? Int ?? x[kCGImagePropertyExifISOSpeed] as? Int ?? 0
            m.shutter = x[kCGImagePropertyExifExposureTime] as? Double ?? 0; m.aperture = x[kCGImagePropertyExifFNumber] as? Double ?? 0
            m.focal = x[kCGImagePropertyExifFocalLength] as? Double ?? 0; m.lens = x[kCGImagePropertyExifLensModel] as? String ?? ""
            if let s = x[kCGImagePropertyExifDateTimeOriginal] as? String { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy:MM:dd HH:mm:ss"; m.date = f.date(from: s) }
        }
        return m
    }
    /// 缩略图：RAW 直接取内嵌预览，速度快
    public static func thumb(_ url: URL, _ px: Int) -> CGImage? {
        let e = url.pathExtension.lowercased(), own = e == "psb" || e == "psd"
        if !own, let s = CGImageSourceCreateWithURL(url as CFURL, nil), let t = CGImageSourceCreateThumbnailAtIndex(s, CGImageSourceGetPrimaryImageIndex(s), [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: px] as CFDictionary) { return t }
        guard let i = own ? Formats.open(url) : Formats.embedded(url) else { return nil }; let k = min(1, Double(px) / max(i.extent.width, i.extent.height)), o = i.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k]); return GPU.ctx.createCGImage(o, from: o.extent.integral, format: .RGBA8, colorSpace: GPU.srgb)
    }
}
extension CIImage {
    /// 平移到原点并对齐到 size*scale，避免缩放误差产生缝隙
    func norm(to size: CGSize, _ scale: Double) -> CIImage {
        let w = (size.width * scale).rounded(), h = (size.height * scale).rounded(), e = extent
        return transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: w / e.width, y: h / e.height)))
            .clampedToExtent().cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }
    func fit(_ size: CGSize) -> CIImage {
        let e = extent
        return transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).concatenating(CGAffineTransform(scaleX: size.width / e.width, y: size.height / e.height))).clampedToExtent().cropped(to: CGRect(origin: .zero, size: size))
    }
    func blur(_ s: Double) -> CIImage { s < 0.3 ? self : clampedToExtent().applyingGaussianBlur(sigma: s).cropped(to: extent) }
}
