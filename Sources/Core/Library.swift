import Foundation
import CoreImage
import AppKit
import UniformTypeIdentifiers

// MARK: 目录
public struct CullInfo: Codable, Hashable {
    public var faces = 0, closed = 0, sharp = 0.0, bright = 0.5, score = 0.0, hash: UInt64 = 0, group = 0, best = false
    public var issues: [String] { var r: [String] = []; if closed > 0 { r.append("闭眼") }; if sharp < CullInfo.blurLimit { r.append("模糊") }; if bright < 0.10 { r.append("过暗") } else if bright > 0.90 { r.append("过亮") }; return r }
    public static let blurLimit = 3.2
    public init() {}
}
public enum Flag: Int, Codable { case reject = -1, none = 0, pick = 1 }

public struct Item: Codable, Identifiable, Hashable {
    public var id = UUID(), path: String, edit = Edit(), rating = 0, flag = Flag.none, cull: CullInfo? = nil, meta = PhotoMeta(), added = Date(), versions: [Version] = []
    public var url: URL { URL(fileURLWithPath: path) }; public var name: String { url.lastPathComponent }
    public var isRaw: Bool { Source.rawExt.contains(url.pathExtension.lowercased()) }
    public var edited: Bool { edit != Edit() }
    public init(url: URL) { path = url.path; meta = Source.meta(url) }
    // 字段缺失时用默认值，旧目录文件也能打开
    public init(from d: Decoder) throws { let c = try d.container(keyedBy: CodingKeys.self); path = try c.decode(String.self, forKey: .path); id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID(); edit = (try? c.decode(Edit.self, forKey: .edit)) ?? Edit(); rating = (try? c.decode(Int.self, forKey: .rating)) ?? 0; flag = (try? c.decode(Flag.self, forKey: .flag)) ?? .none; cull = try? c.decode(CullInfo.self, forKey: .cull); meta = (try? c.decode(PhotoMeta.self, forKey: .meta)) ?? PhotoMeta(); added = (try? c.decode(Date.self, forKey: .added)) ?? Date(); versions = (try? c.decode([Version].self, forKey: .versions)) ?? [] }
}
public struct Preset: Codable, Identifiable, Hashable {
    public var id = UUID(), name: String, group: String, parts: Set<Edit.Part>, edit: Edit, builtin = false
    public init(_ name: String, _ group: String, _ parts: Set<Edit.Part>, _ e: Edit, builtin: Bool = false) { self.name = name; self.group = group; self.parts = parts; edit = e; self.builtin = builtin }
}

public enum Store {
    public static let dir: URL = { let u = ProcessInfo.processInfo.environment["QX_HOME"].map { URL(fileURLWithPath: $0) } ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("QingXiu"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }()
    static var catalog: URL { dir.appendingPathComponent("catalog.json") }
    static var presets: URL { dir.appendingPathComponent("presets.json") }
    /// 旧版本存档缺少的字段用默认值补齐，升级后修图记录不会丢
    static func upgrade(_ d: Data) -> Data {
        guard let base = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(Edit())) as? [String: Any], var a = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return d }
        func merge(_ b: [String: Any], _ o: [String: Any]) -> [String: Any] { b.merging(o) { x, y in if let p = x as? [String: Any], let q = y as? [String: Any] { return merge(p, q) }; return y } }
        let known = Set(P.allCases.map(\.rawValue)), mask = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(LocalAdj(kind: .brush)))) as? [String: Any] ?? [:]
        func fix(_ e: [String: Any]) -> [String: Any] { var m = merge(base, e)
            if let l = m["locals"] as? [[String: Any]] { m["locals"] = l.map { merge(mask, $0) } } // 蒙版也会增加新参数
            if let v = m["v"] as? [String: Any] { m["v"] = v.filter { known.contains($0.key) } }; if let f = m["faceV"] as? [String: [String: Any]] { m["faceV"] = f.mapValues { $0.filter { known.contains($0.key) } } }; return m } // 更新版本才有的参数忽略掉，不连累其他修改
        for i in a.indices { if let e = a[i]["edit"] as? [String: Any] { a[i]["edit"] = fix(e) }; if let v = a[i]["versions"] as? [[String: Any]] { a[i]["versions"] = v.map { x in var y = x; if let e = x["edit"] as? [String: Any] { y["edit"] = fix(e) }; return y } } }; return (try? JSONSerialization.data(withJSONObject: a)) ?? d
    }
    public static func loadItems() -> [Item] {
        guard let d = try? Data(contentsOf: catalog) else { return [] }
        if let r = try? JSONDecoder().decode([Item].self, from: upgrade(d)) { if lost(d, r) { keep("部分未识别") }; return r }
        // 读不懂时先备份，绝不静默覆盖用户的修图记录
        keep("损坏"); return []
    }
    private static func keep(_ why: String) { try? FileManager.default.copyItem(at: catalog, to: dir.appendingPathComponent("catalog-\(why)备份-\(Int(Date().timeIntervalSince1970)).json")) }
    /// 存档里有修改或版本，读出来却没有
    private static func lost(_ d: Data, _ r: [Item]) -> Bool { guard let a = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]], a.count == r.count else { return true }
        return zip(a, r).contains { x, y in ((x["versions"] as? [Any])?.count ?? 0) != y.versions.count || (y.edit == Edit() && !(((x["edit"] as? [String: Any])?["v"] as? [String: Any]) ?? [:]).isEmpty) } }
    /// 每天第一次打开时备份一份图库，保留最近 10 份
    public static func backup() { let f = FileManager.default, b = dir.appendingPathComponent("备份"), t = DateFormatter(); t.dateFormat = "yyyyMMdd"; let u = b.appendingPathComponent("catalog-\(t.string(from: Date())).json"); guard f.fileExists(atPath: catalog.path), !f.fileExists(atPath: u.path) else { return }
        try? f.createDirectory(at: b, withIntermediateDirectories: true); try? f.copyItem(at: catalog, to: u); let all = ((try? f.contentsOfDirectory(atPath: b.path)) ?? []).filter { $0.hasPrefix("catalog-") }.sorted(); for n in all.dropLast(10) { try? f.removeItem(at: b.appendingPathComponent(n)) } }
    public static func save(_ i: [Item]) throws { try JSONEncoder().encode(i).write(to: catalog, options: .atomic) }
    public static func loadPresets() -> [Preset] { (try? JSONDecoder().decode([Preset].self, from: upgrade(Data(contentsOf: presets)))) ?? [] }
    public static func save(presets p: [Preset]) throws { try JSONEncoder().encode(p).write(to: presets, options: .atomic) }

    /// 内置预设：数值按商用精修的克制幅度设定
    public static let builtin: [Preset] = {
        func e(_ d: [P: Double], _ f: (inout Edit) -> Void = { _ in }) -> Edit { var x = Edit(); for (k, v) in d { x[k] = v }; f(&x); return x }
        func light(_ s: LightStyle) -> Edit { e([:]) { $0.lightStyle = s; $0.pendingLight = s } }
        let base: [P: Double] = [.blemish: 50, .smooth: 35, .even: 25, .darkCircle: 35, .nasolabial: 20, .whiten: 6, .eyeBright: 18, .teethWhite: 25, .redness: 25]
        func m(_ d: [P: Double]) -> [P: Double] { base.merging(d) { $1 } }
        return [
            Preset("商业自然", "精修", [.portrait], e(base), builtin: true),
            Preset("轻透裸肌", "精修", [.portrait], e(m([.smooth: 25, .skinTexture: 12, .whiten: 10, .rosy: 8])), builtin: true),
            Preset("质感男士", "精修", [.portrait], e([.blemish: 40, .smooth: 18, .even: 18, .oil: 35, .skinTexture: 15, .darkCircle: 30, .eyeBright: 10]), builtin: true),
            Preset("婚纱柔美", "精修", [.portrait], e(m([.smooth: 45, .even: 35, .whiten: 14, .rosy: 10, .lipstick: 18, .blush: 14, .flyaway: 40, .faceSlim: 12])), builtin: true),
            Preset("证件照", "精修", [.portrait, .background], e(m([.smooth: 38, .flyaway: 55, .oil: 35, .wrinkle: 30])) { $0.bgMode = .color }, builtin: true),
            Preset("儿童", "精修", [.portrait], e([.blemish: 30, .smooth: 12, .even: 18, .rosy: 8, .eyeBright: 15]), builtin: true),
            Preset("AI 自动打光", "打光", [.light], light(.auto), builtin: true), Preset("自然补光", "打光", [.light], light(.soft), builtin: true),
            Preset("伦勃朗光", "打光", [.light], light(.rembrandt), builtin: true), Preset("窗光", "打光", [.light], light(.window), builtin: true),
            Preset("通透自然", "风景", [.tone, .color], e([.farClear: 14, .contrast: 6, .vibrance: 8, .relief: 8]), builtin: true),
            Preset("青绿山水", "风景", [.tone, .color], e([.greenTone: 38, .greenVivid: 12, .vibrance: 4, .calBH: -22, .contrast: 5, .hazeTone: -6]) { $0.grading.shadow = .init(h: 186, s: 12, l: 0); $0.hslS[1] = -10 }, builtin: true),
            Preset("云雾晨曦", "风景", [.tone, .color], e([.farClear: -22, .hazeTone: 26, .sun: 16, .sunWarm: 22, .temp: 6, .fade: 6, .contrast: -6]) { $0.grading.high = .init(h: 38, s: 14, l: 0); $0.grading.shadow = .init(h: 215, s: 10, l: 0) }, builtin: true),
            Preset("金色阳光", "风景", [.tone, .color], e([.temp: 10, .sun: 26, .sunWarm: 40, .hazeTone: 34, .greenTone: -22, .vibrance: 6, .contrast: 6]) { $0.grading.high = .init(h: 42, s: 18, l: 0); $0.grading.shadow = .init(h: 222, s: 8, l: 0) }, builtin: true),
            Preset("浓郁风光", "风景", [.tone, .color], e([.vibrance: 18, .calBS: 30, .calRS: 10, .contrast: 12, .clarity: 8, .greenVivid: 10, .skyBlue: 16, .blacks: -6]), builtin: true),
            Preset("冷峻高山", "风景", [.tone, .color], e([.temp: -12, .hazeTone: -14, .greenVivid: -34, .greenTone: 14, .contrast: 12, .relief: 14, .saturation: -8]) { $0.grading.shadow = .init(h: 212, s: 14, l: 0) }, builtin: true),
            Preset("胶片山野", "风景", [.tone, .color], e([.greenTone: -34, .greenVivid: -24, .fade: 10, .grain: 12, .contrast: 4, .temp: 5, .calRH: 14]) { $0.grading.shadow = .init(h: 170, s: 10, l: 0); $0.grading.high = .init(h: 40, s: 9, l: 0) }, builtin: true),
            Preset("水墨黑白", "风景", [.tone, .color], e([.relief: 18, .contrast: 14, .farClear: -8]) { $0.mono = true; $0.hslL[3] = 12; $0.hslL[5] = -14 }, builtin: true),
            Preset("一键风景", "一键", [.tone], e([:]) { $0.pendingScape = true }, builtin: true),
            Preset("一键商业精修", "一键", [.light, .portrait], e(base) { $0.lightStyle = .auto; $0.pendingLight = .auto; $0.pendingSmart = true }, builtin: true),
            Preset("清透日系", "调色", [.tone, .color], e([.exposure: 0.25, .contrast: -10, .highlights: -20, .shadows: 25, .vibrance: 8, .saturation: -6, .temp: -4, .fade: 10]) { $0.hslS[3] = -15; $0.hslL[1] = 8 }, builtin: true),
            Preset("电影青橙", "调色", [.tone, .color], e([.contrast: 12, .highlights: -20, .shadows: 8, .vibrance: 6]) { $0.grading.shadow = .init(h: 195, s: 22, l: 0); $0.grading.high = .init(h: 38, s: 16, l: 0); $0.hslS[3] = -20 }, builtin: true),
            Preset("暖调胶片", "调色", [.tone, .color], e([.contrast: 8, .temp: 10, .highlights: -18, .fade: 16, .grain: 14, .saturation: -6]) { $0.grading.shadow = .init(h: 225, s: 8, l: 4) }, builtin: true),
            Preset("奶油暖肤", "调色", [.tone, .color], e([.exposure: 0.12, .contrast: -6, .temp: 8, .highlights: -14, .shadows: 14, .saturation: -4, .fade: 6]) { $0.hslL[1] = 10; $0.hslS[1] = -6; $0.grading.high = .init(h: 42, s: 7, l: 0) }, builtin: true),
            Preset("冷白肤", "调色", [.tone, .color], e([.exposure: 0.15, .temp: -6, .tint: 3, .highlights: -16, .shadows: 10, .vibrance: 4]) { $0.hslL[1] = 12; $0.hslS[1] = -14; $0.hslS[2] = -12 }, builtin: true),
            Preset("港风复古", "调色", [.tone, .color], e([.contrast: 14, .temp: 6, .tint: -3, .highlights: -22, .shadows: -6, .fade: 12, .grain: 18, .saturation: 4]) { $0.grading.shadow = .init(h: 165, s: 12, l: 0); $0.grading.high = .init(h: 48, s: 9, l: 0) }, builtin: true),
            Preset("高级灰", "调色", [.tone, .color], e([.contrast: 5, .saturation: -28, .highlights: -15, .shadows: 12, .clarity: 6]), builtin: true),
            Preset("经典黑白", "调色", [.tone, .color], e([.saturation: -100, .contrast: 18, .clarity: 10, .highlights: -10]), builtin: true),
        ]
    }()
}

// MARK: AI 选片
public enum Culling {
    public static func analyze(_ url: URL) -> CullInfo? {
        guard let cg = Source.thumb(url, 1600) else { return nil }
        let a = Analysis.run(image: CIImage(cgImage: cg), quick: true); var c = CullInfo()
        // 太小的背景人脸不参与闭眼判断
        let big = a.faces.map { $0.fw }.max() ?? 0, fs = a.faces.filter { $0.fw > big * 0.4 }
        c.faces = a.faces.count; c.closed = fs.filter { $0.eyesClosed }.count; c.sharp = a.sharpness; c.bright = a.brightness
        let q = fs.isEmpty ? 0.5 : fs.map { $0.quality }.reduce(0, +) / Double(fs.count)
        c.score = 40 * q + 25 * min(1, a.sharpness / 12) + 25 * (a.aesthetics + 1) / 2 + 10 * (1 - abs(a.brightness - 0.5) * 2) - Double(c.closed) * 25; c.hash = dhash(cg); return c
    }
    static func dhash(_ cg: CGImage) -> UInt64 {
        var px = [UInt8](repeating: 0, count: 72); let c = CGContext(data: &px, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!; c.interpolationQuality = .medium; c.draw(cg, in: CGRect(x: 0, y: 0, width: 9, height: 8))
        var h: UInt64 = 0; for y in 0..<8 { for x in 0..<8 { h = h << 1 | (px[y * 9 + x] > px[y * 9 + x + 1] ? 1 : 0) } }; return h
    }
    /// 相似分组（画面接近且拍摄时间相近），每组选出最佳
    public static func group(_ items: inout [Item]) {
        var g = 0, last: (UInt64, Date?)?, members: [Int] = []
        func close(_ m: [Int], _ items: inout [Item]) { guard let b = m.max(by: { items[$0].cull!.score < items[$1].cull!.score }) else { return }; for i in m { items[i].cull!.best = i == b } }
        for i in items.indices where items[i].cull != nil { let c = items[i].cull!, d = items[i].meta.date
            let near = last.map { (c.hash ^ $0.0).nonzeroBitCount <= 14 && ($0.1 == nil || d == nil || abs(d!.timeIntervalSince($0.1!)) < 180) } ?? false
            if !near { close(members, &items); members = []; g += 1 }; items[i].cull!.group = g; members.append(i); last = (c.hash, d) }
        close(members, &items)
    }
}

// MARK: 导出
extension Preset {
    /// 把预设用到已有的修改上。风格类叠加在现有影调上，不会冲掉已经校正好的曝光、白平衡和通透度
    public func over(_ base: Edit) -> Edit {
        var e = base; guard group == "调色" || group == "风景" else { e.copy(parts, from: edit); return e }
        e.copy(parts.subtracting([.tone]), from: edit); if parts.contains(.tone) { for g in [Group.tone, .presence, .scape, .detail] { for k in Spec.keys(g) where k != .sunX { let s = k.spec; e[k] = max(s.lo, min(s.hi, base[k] + edit[k] - s.def)) } }; for k in Spec.keys(.effects) where edit[k] != k.spec.def { e[k] = edit[k] } }; return e
    }
}
public struct ExportOptions: Codable, Hashable {
    public enum Format: String, Codable, CaseIterable { case jpeg = "JPEG", heic = "HEIC", webp = "WebP", avif = "AVIF", png = "PNG", png16 = "PNG 16 位", tiff8 = "TIFF 8 位", tiff = "TIFF 16 位", psd = "PSD 分层", jp2 = "JPEG 2000", bmp = "BMP", pdf = "PDF"
        public var ext: String { switch self { case .jpeg: "jpg"; case .heic: "heic"; case .webp: "webp"; case .avif: "avif"; case .png, .png16: "png"; case .tiff, .tiff8: "tif"; case .psd: "psd"; case .jp2: "jp2"; case .bmp: "bmp"; case .pdf: "pdf" } }
        var type: UTType? { switch self { case .webp, .psd: nil; case .avif: UTType("public.avif"); case .jp2: UTType("public.jpeg-2000"); default: UTType(filenameExtension: ext) } }
        /// 有损格式才有画质和大小上限
        public var lossy: Bool { [.jpeg, .heic, .webp, .avif, .jp2, .pdf].contains(self) }
        public var alpha: Bool { ![.jpeg, .jp2, .bmp, .pdf].contains(self) }
        var deep: Bool { self == .tiff || self == .png16 }
        public var note: String { switch self { case .jpeg: "通用，任何设备都能打开"; case .heic: "同画质下比 JPEG 小约一半，适合苹果设备"; case .webp: "网页和电商常用，体积小"; case .avif: "体积最小，较新的浏览器和系统支持"; case .png: "无损，支持透明背景"; case .png16: "无损，层次更多，文件较大"; case .tiff8: "无损，印刷厂通用"; case .tiff: "无损，层次最多，适合继续调色"; case .psd: "“修图”和“原图”分成两层，可在 Photoshop 里继续改"; case .jp2: "存档和出版使用"; case .bmp: "旧设备使用，不压缩"; case .pdf: "方便打印和发送" } } }
    public enum Space: String, Codable, CaseIterable { case srgb = "sRGB", p3 = "Display P3", adobe = "Adobe RGB" }
    public var format = Format.jpeg, quality = 0.92, longEdge = 0, space = Space.srgb, maxKB = 0
    public var naming = "{原名}", dpi = 300, sharpen = 0.0, keepExif = true
    public var watermark = "", wmSize = 2.5, wmOpacity = 0.6, wmPos = 8 // 九宫格 0...8，左上起
    public var onlyPicked = false
    public init() {}
}
public enum Exporter {
    public nonisolated(unsafe) static var forceLarge = false // 测试用：强制写成 PSB
    public enum Err: LocalizedError { case render, write(String), tooBig, asset(String); public var errorDescription: String? { switch self { case .render: "渲染失败"; case .write(let n): "无法写入 \(n)"; case .asset(let n): "找不到这张照片用到的\(n)。请接上存放它的硬盘，或重新选择一次"; case .tooBig: "WebP 的长边不能超过 16383 像素，请缩小尺寸或换一种格式" } } }
    static func space(_ s: ExportOptions.Space) -> CGColorSpace { CGColorSpace(name: s == .srgb ? CGColorSpace.sRGB : s == .p3 ? CGColorSpace.displayP3 : CGColorSpace.adobeRGB1998)! }
    static func fileName(_ it: Item, _ o: ExportOptions, _ i: Int) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyyMMdd"; var n = o.naming.isEmpty ? "{原名}" : o.naming
        for (k, v) in ["{原名}": it.url.deletingPathExtension().lastPathComponent, "{序号}": String(format: "%04d", i + 1), "{日期}": f.string(from: it.meta.date ?? Date())] { n = n.replacingOccurrences(of: k, with: v) }
        return n.replacingOccurrences(of: "/", with: "-")
    }
    /// 导出一张。永不覆盖已有文件（包括原片），重名时自动加编号。
    @discardableResult public static func export(_ it: Item, _ o: ExportOptions, to dir: URL, index: Int, photo: Photo? = nil) throws -> URL {
        guard FileManager.default.isWritableFile(atPath: dir.path) else { throw NSError(domain: "QingXiu", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法写入文件夹“\(dir.lastPathComponent)”，请检查权限或换一个位置"]) }
        let en = Engine(try photo ?? Photo(it.url)); var e = it.edit; en.resolve(&e); if let m = e.missing { throw Err.asset(m) } // 不能悄悄导出一张没换背景的照片
        var img = en.render(e, scale: 1, cache: false)
        let L = max(img.extent.width, img.extent.height); if o.longEdge > 0, Double(o.longEdge) < L { let k = Double(o.longEdge) / L; img = img.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k]).cropped(to: CGRect(x: 0, y: 0, width: (img.extent.width * k).rounded(.down), height: (img.extent.height * k).rounded(.down))) }
        if o.sharpen > 0 { img = img.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [kCIInputSharpnessKey: o.sharpen / 100 * 0.8, kCIInputRadiusKey: 1.2]).cropped(to: img.extent) }
        if !o.watermark.isEmpty { img = watermark(img, o) }
        let cs = space(o.space), deep = o.format.deep, clear = e.bgMode == .clear && o.format.alpha && en.photo.an.mw > 0; if e.bgMode == .clear, !o.format.alpha { img = img.composited(over: CIImage(color: .white).cropped(to: img.extent)) }
        guard var cg = GPU.ctx.createCGImage(img, from: img.extent.integral, format: deep ? .RGBA16 : .RGBA8, colorSpace: cs, deferred: false) else { throw Err.render }
        if !clear, let p = cg.dataProvider, let q = CGImage(width: cg.width, height: cg.height, bitsPerComponent: cg.bitsPerComponent, bitsPerPixel: cg.bitsPerPixel, bytesPerRow: cg.bytesPerRow, space: cs, bitmapInfo: CGBitmapInfo(rawValue: (cg.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue) | CGImageAlphaInfo.noneSkipLast.rawValue), provider: p, decode: nil, shouldInterpolate: false, intent: .defaultIntent) { cg = q } // 不透明的图不写多余的透明通道
        let ext = o.format.ext
        let base = fileName(it, o, index); var url = dir.appendingPathComponent(base + "." + ext), n = 1; while FileManager.default.fileExists(atPath: url.path) { n += 1; url = dir.appendingPathComponent("\(base)-\(n).\(ext)") }
        var props: [CFString: Any] = [:]
        if o.keepExif, let s = CGImageSourceCreateWithURL(it.url as CFURL, nil), let d = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any] {
            for k in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary] { if let v = d[k] { props[k] = v } }
            if var t = d[kCGImagePropertyTIFFDictionary] as? [CFString: Any] { t[kCGImagePropertyTIFFOrientation] = 1; t[kCGImagePropertyTIFFSoftware] = "轻修"; for k in [kCGImagePropertyTIFFCompression, kCGImagePropertyTIFFPhotometricInterpretation] { t[k] = nil }; props[kCGImagePropertyTIFFDictionary] = t }
            if var x = props[kCGImagePropertyExifDictionary] as? [CFString: Any] { x[kCGImagePropertyExifPixelXDimension] = cg.width; x[kCGImagePropertyExifPixelYDimension] = cg.height; props[kCGImagePropertyExifDictionary] = x }
        }
        props[kCGImagePropertyOrientation] = 1; props[kCGImagePropertyDPIWidth] = o.dpi; props[kCGImagePropertyDPIHeight] = o.dpi
        if o.format == .tiff || o.format == .tiff8 { var t = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]; t[kCGImagePropertyTIFFCompression] = 5; props[kCGImagePropertyTIFFDictionary] = t }
        let icc = cs.copyICCData() as Data?
        if o.format == .psd { var g = Edit(); g.crop = e.crop; g.lensCorrection = e.lensCorrection // 原图层只做相同的裁剪，方便在 Photoshop 里降低修图层的不透明度
            let W = cg.width, H = cg.height; var before = en.render(g, scale: 1, cache: false); if before.extent.integral.size != CGSize(width: W, height: H) { before = before.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: Double(H) / before.extent.height, kCIInputAspectRatioKey: (Double(W) / before.extent.width) / (Double(H) / before.extent.height)]) }
            func px(_ i: CIImage) -> [UInt8] { var b = [UInt8](repeating: 0, count: W * H * 4); GPU.ctx.render(i, toBitmap: &b, rowBytes: W * 4, bounds: CGRect(x: 0, y: 0, width: W, height: H), format: .RGBA8, colorSpace: cs); if clear { for i in 0..<W * H { let a = Int(b[i * 4 + 3]); if a > 0, a < 255 { for k in 0..<3 { b[i * 4 + k] = UInt8(min(255, (Int(b[i * 4 + k]) * 255 + a / 2) / a)) } } } }; return b }
            let top = px(img), under = px(before.cropped(to: CGRect(x: 0, y: 0, width: W, height: H))), d = Photoshop.write(clear ? [("修图", top)] : [("原图", under), ("修图", top)], merged: top, W, H, alpha: clear, dpi: o.dpi, icc: icc, big: forceLarge); if d.starts(with: Data([0x38, 0x42, 0x50, 0x53, 0, 2])) { url = url.deletingPathExtension().appendingPathExtension("psb") }
            try d.write(to: url, options: .withoutOverwriting); return url }
        func encode(_ q: Double) throws -> Data {
            if o.format == .webp { guard let d = Formats.webp(cg, q, alpha: clear, icc: icc, exif: o.keepExif ? exif(props) : nil) else { throw max(cg.width, cg.height) > 16383 ? Err.tooBig : Err.write(url.lastPathComponent) }; return d }
            guard let ut = o.format.type else { throw Err.write(url.lastPathComponent) }; let d = NSMutableData(); guard let w = CGImageDestinationCreateWithData(d, ut.identifier as CFString, 1, nil) else { throw Err.write(url.lastPathComponent) }
            var p = props; p[kCGImageDestinationLossyCompressionQuality] = q; CGImageDestinationAddImage(w, cg, p as CFDictionary); guard CGImageDestinationFinalize(w) else { throw Err.write(url.lastPathComponent) }; return d as Data }
        var data = try encode(o.quality)
        if o.maxKB > 0, o.format.lossy, data.count > o.maxKB * 1024 { var lo = 0.2, hi = o.quality, best: Data?; for _ in 0..<6 { let m = (lo + hi) / 2, d = try encode(m); if d.count <= o.maxKB * 1024 { best = d; lo = m } else { hi = m } }; data = try best ?? encode(0.2) }
        try data.write(to: url, options: .withoutOverwriting); return url
    }
    /// 把拍摄信息整理成 WebP 用的 EXIF 数据：借一张 1 像素的 TIFF 由系统写出
    static func exif(_ props: [CFString: Any]) -> Data? {
        let d = NSMutableData(); guard let x = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: GPU.srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), let c = x.makeImage(), let w = CGImageDestinationCreateWithData(d, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(w, c, props as CFDictionary); guard CGImageDestinationFinalize(w) else { return nil }; let b = [UInt8](d as Data); var i = 2
        while i + 10 < b.count, b[i] == 0xFF { let n = Int(b[i + 2]) << 8 | Int(b[i + 3]); if b[i + 1] == 0xE1, b[i + 4] == 0x45, b[i + 5] == 0x78 { return Data(b[(i + 10)..<min(b.count, i + 2 + n)]) }; i += 2 + n }; return nil
    }
    static func watermark(_ i: CIImage, _ o: ExportOptions) -> CIImage {
        let W = i.extent.width, H = i.extent.height, fs = max(8, max(W, H) * o.wmSize / 100), pad = fs * 1.1
        let s = NSAttributedString(string: o.watermark, attributes: [.font: NSFont.systemFont(ofSize: fs, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(o.wmOpacity)]), z = s.size(), w = Int(z.width.rounded(.up)) + 8, h = Int(z.height.rounded(.up)) + 8
        guard let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return i }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r); let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(o.wmOpacity * 0.5); sh.shadowBlurRadius = fs * 0.08; sh.set(); s.draw(at: NSPoint(x: 4, y: 4)); NSGraphicsContext.restoreGraphicsState()
        guard let cg = r.cgImage else { return i }; let c = Double(o.wmPos % 3), v = Double(2 - o.wmPos / 3), x = pad + (W - Double(w) - 2 * pad) * c / 2, y = pad + (H - Double(h) - 2 * pad) * v / 2
        return CIImage(cgImage: cg).transformed(by: CGAffineTransform(translationX: x.rounded(), y: y.rounded())).composited(over: i).cropped(to: i.extent)
    }
}
extension Edit {
    /// 用到的外部素材已经不在原处
    public var missing: String? { if bgMode == .image || bgMode == .sky, let p = bgImage, !FileManager.default.fileExists(atPath: p) { return "\(bgMode == .sky ? "天空" : "背景")图片“\((p as NSString).lastPathComponent)”" }; if let p = lutPath, lutAmt > 0, !FileManager.default.fileExists(atPath: p) { return " LUT“\((p as NSString).lastPathComponent)”" }; return nil }
}
extension Engine {
    public static func toImage(_ p: Pt, _ c: Crop, _ size: CGSize) -> Pt { // 裁剪后画面的归一化点 → 原图归一化点
        let g = geometry(size, c), q = CGPoint(x: g.out.minX + p.x * g.out.width, y: g.out.minY + p.y * g.out.height).applying(g.t.inverted()); return Pt(q.x / size.width, q.y / size.height) }
    public static func toView(_ p: Pt, _ c: Crop, _ size: CGSize) -> Pt { let g = geometry(size, c), q = CGPoint(x: p.x * size.width, y: p.y * size.height).applying(g.t); return Pt((q.x - g.out.minX) / g.out.width, (q.y - g.out.minY) / g.out.height) }
}
