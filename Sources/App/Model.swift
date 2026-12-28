import SwiftUI
import Core
import CoreImage
import UniformTypeIdentifiers

enum Tool: Equatable { case none, crop, heal, liquify, brush, linear, radial, pick, white, target, curve, subject }
enum Tab: String, CaseIterable, Identifiable { case preset = "风格", light = "打光", portrait = "人像", scape = "风景", color = "调色", local = "局部", background = "背景", tools = "工具"
    var id: String { rawValue }
    var icon: String { switch self { case .preset: "sparkles"; case .light: "lightbulb.max"; case .portrait: "person.crop.circle"; case .scape: "mountain.2"; case .color: "slider.horizontal.3"; case .local: "circle.lefthalf.filled"; case .background: "person.and.background.dotted"; case .tools: "crop.rotate" } } }
enum Filter: String, CaseIterable { case all = "全部", picked = "已选中", unrejected = "未排除", rated = "有星级", edited = "已修", problem = "有问题", best = "组内最佳" }
/// 被浮动面板遮住的边缘宽度；照片默认放在剩下的空间里，放大后可以延伸到面板下面
struct Insets: Equatable { var top = 0.0, left = 0.0, bottom = 0.0, right = 0.0 }
struct Viewport: Equatable { var zoom = 1.0, pan = CGSize.zero, image = CGSize(width: 1, height: 1), view = CGSize(width: 1, height: 1), backing = 2.0, inset = Insets()
    var free: CGRect { CGRect(x: inset.left, y: inset.top, width: max(80, view.width - inset.left - inset.right), height: max(80, view.height - inset.top - inset.bottom)) }
    var fit: Double { min(free.width / image.width, free.height / image.height) * 0.97 }
    var frame: CGRect { let k = fit * zoom, w = image.width * k, h = image.height * k; return CGRect(x: free.midX - w / 2 + pan.width, y: free.midY - h / 2 + pan.height, width: w, height: h) } // 左上原点
    func norm(_ p: CGPoint) -> Pt { let f = frame; return Pt((p.x - f.minX) / f.width, 1 - (p.y - f.minY) / f.height) }
    func point(_ p: Pt) -> CGPoint { let f = frame; return CGPoint(x: f.minX + p.x * f.width, y: f.minY + (1 - p.y) * f.height) }
}
/// 一步操作：title 是这一步做了什么，edit 是操作之前的状态（撤销栈）或之后的状态（重做栈）
struct Step: Identifiable { let id = UUID(); let title: String; let edit: Edit; var group: UUID? = nil /* 同一次批量操作的标记，撤销时一起撤回 */ }
struct Toast: Equatable { var text: String, icon = "checkmark.circle.fill", undo = false; var id = UUID() }
struct RenderOut: @unchecked Sendable { var img: CIImage, orig: CIImage?, scope: ScopeData, thumb: CGImage?, full: CGSize, hist: CurveHist? }
enum HSLMode: String, CaseIterable { case hue = "色相", sat = "饱和", lum = "明度" }

/// 只认最新一次请求：过期的载入、分析直接跳过
final class Ticket: @unchecked Sendable { private let l = NSLock(); private var v = 0; var now: Int { l.withLock { v } }; func next() -> Int { l.withLock { v += 1; return v } } }
final class Stop: @unchecked Sendable { private let l = NSLock(); private var v = false; var stopped: Bool { l.withLock { v } }; func stop() { l.withLock { v = true } }; func reset() { l.withLock { v = false } } }
/// 多线程各填各的格子
final class Slots<T>: @unchecked Sendable { private let l = NSLock(); private var a: [T?]; init(_ n: Int) { a = Array(repeating: nil, count: n) }; func set(_ i: Int, _ v: T) { l.withLock { a[i] = v } }; var all: [T] { l.withLock { a.compactMap { $0 } } } }
/// 最近打开过的几张照片
final class EngineCache: @unchecked Sendable { private let l = NSLock(); private var a: [(UUID, Engine)] = []
    func get(_ id: UUID) -> Engine? { l.withLock { guard let i = a.firstIndex(where: { $0.0 == id }) else { return nil }; let x = a.remove(at: i); a.append(x); return x.1 } }
    func put(_ id: UUID, _ e: Engine) { l.withLock { a.removeAll { $0.0 == id }; a.append((id, e)); if a.count > 4 { a.removeFirst() } } }
    func drop(_ ids: Set<UUID>) { l.withLock { a.removeAll { ids.contains($0.0) } } }; func clear() { l.withLock { a = [] } }
    private var opening: UUID?; func begin(_ id: UUID?) { l.withLock { opening = id } }; func isOpening(_ id: UUID) -> Bool { l.withLock { opening == id } }
}
@MainActor @Observable final class AppModel {
    var items: [Item] = []
    var sel: Set<UUID> = []
    var cur: UUID?
    var filter = Filter.all
    var presets: [Preset] = []
    var tab = Tab.preset
    var tool = Tool.none { didSet { if oldValue != tool { live = []; if (oldValue == .crop) != (tool == .crop) { vp.zoom = 1; vp.pan = .zero }; layout(); request() } } }
    var person: Int? = nil
    var faceCount = 0
    var vp = Viewport()
    var compare = false
    var split = false
    var splitX = 0.5
    var brushMain = 0.02
    var brushHeal = 0.0 // 0 = 按人脸自动
    var brush: Double { get { tool == .heal ? healSize : brushMain } set { if tool == .heal { brushHeal = newValue } else { brushMain = newValue } } }
    var healSize: Double { get { if brushHeal > 0 { return brushHeal }; guard let a = engine?.photo.an, let f = a.faces.map({ $0.ew }).max() else { return 0.01 }; return min(0.03, max(0.004, f * 0.2 / max(a.size.width, a.size.height))) } set { brushHeal = newValue } }
    var liquifyMode = LiquifyStroke.Mode.push
    var liquifyPower = 50.0
    var brushErase = false
    var live: [Pt] = []
    var localID: UUID?
    var showMask = true
    var cursor: CGPoint?
    var loading = false
    var busy = ""            // 几秒内的小计算
    var job = ""             // 导入、导出、合成这类耗时任务，同一时间只做一件
    var progress: Double? = nil
    var toast: Toast?
    // 界面状态
    static let d = UserDefaults.standard
    var pro = AppModel.d.bool(forKey: "pro") { didSet { Self.d.set(pro, forKey: "pro"); if !pro, [.brush, .linear, .radial, .pick, .target, .curve, .subject].contains(tool) { tool = .none } } }
    var cards = (AppModel.d.dictionary(forKey: "cards") as? [String: Bool]) ?? [:] { didSet { Self.d.set(cards, forKey: "cards") } }
    var panel = true { didSet { layout() } }
    var strip = true { didSet { layout() } }
    var showScope = AppModel.d.object(forKey: "showScope") as? Bool ?? true { didSet { Self.d.set(showScope, forKey: "showScope") } }
    var query = ""
    var showWelcome = !AppModel.d.bool(forKey: "welcomed")
    var showKeys = false
    var showHistory = false
    // 预设预览、强度与建议
    var looks: [UUID: CGImage] = [:]
    @ObservationIgnored var lookEdits: [UUID: Edit] = [:]
    @ObservationIgnored var lookBase: [UUID: Edit] = [:]
    /// 这张照片按风景处理：自动识别，也可以手动切换
    var land = false
    @ObservationIgnored var landBy: [UUID: Bool] = [:]
    var showMerge = false
    var cropGrid = AppModel.d.integer(forKey: "cropGrid") { didSet { Self.d.set(cropGrid, forKey: "cropGrid") } }
    var peek: (UUID, Edit)?
    var active: UUID?
    var strength: (base: Edit, full: Edit, amt: Double)?
    var tips: [Suggestion] = []
    var tipsReady = false
    // 曲线
    var curveHist = CurveHist()
    var curveCh = 0
    @ObservationIgnored var curveOpen = false
    @ObservationIgnored var curveDrag: Int?
    var steps: [UUID: Int] = [:] // 触发历史列表刷新
    var scope = ScopeData()
    var scopeKind = ScopeData.Kind(rawValue: UserDefaults.standard.string(forKey: "scope") ?? "") ?? .histogram { didSet { UserDefaults.standard.set(scopeKind.rawValue, forKey: "scope"); request() } }
    var scopeBig = false
    var clipHi = false { didSet { request() } }
    var clipLo = false { didSet { request() } }
    var hslMode = HSLMode.sat
    var bands: [(Int, Double)] = []
    var showExport = false
    var grid = false
    var thumbs: [UUID: CGImage] = [:]
    var loadError: String? // 当前照片打不开的原因
    var unreadable: Set<UUID> = [] // 打不开的文件，缩略图显示警告
    var exportOpts = ExportOptions()
    var hotFolder: URL?
    var segState = Segmenter.State.ready // AI 识别模型是否可用
    var hotPreset: UUID?
    var clip: Edit?
    var syncParts: Set<Edit.Part> = [.light, .portrait, .tone, .color, .background]
    var showSync = false
    var focusSearch = 0
    @ObservationIgnored var engine: Engine?
    @ObservationIgnored var canvas: CanvasView?
    @ObservationIgnored var undo: [UUID: [Step]] = [:]
    @ObservationIgnored var redo: [UUID: [Step]] = [:]
    @ObservationIgnored let lq = DispatchQueue(label: "looks", qos: .utility)
    @ObservationIgnored var looksGen = 0
    @ObservationIgnored var looksTask: Task<Void, Never>?
    @ObservationIgnored var lastKey = ""
    @ObservationIgnored var lastTime = Date.distantPast
    @ObservationIgnored let rq = DispatchQueue(label: "render", qos: .userInteractive)
    @ObservationIgnored let wq = DispatchQueue(label: "work", qos: .userInitiated)
    @ObservationIgnored var gen = 0
    @ObservationIgnored let genNow = Ticket()
    @ObservationIgnored var shown = -1 // 画面上现在是第几次请求的结果
    @ObservationIgnored var rendering = false
    @ObservationIgnored var refine: Task<Void, Never>?
    @ObservationIgnored var saveTask: Task<Void, Never>?
    @ObservationIgnored let cache = EngineCache()
    @ObservationIgnored let ticket = Ticket()
    @ObservationIgnored let thumbTicket = Ticket()
    @ObservationIgnored let loadQ = DispatchQueue(label: "load", qos: .userInitiated)  // 只管打开照片，不和合成、修补排队
    @ObservationIgnored let saveQ = DispatchQueue(label: "save", qos: .utility)
    @ObservationIgnored let thumbQ = DispatchQueue(label: "thumb", qos: .utility, attributes: .concurrent)
    @ObservationIgnored var want: [UUID] = []
    @ObservationIgnored var wanting: Set<UUID> = []
    @ObservationIgnored var thumbOrder: [UUID] = []
    @ObservationIgnored var resolving: UUID?
    @ObservationIgnored var trash: (items: [(Int, Item)], undo: [UUID: [Step]], cur: UUID?)?
    @ObservationIgnored var toastAct: (() -> Void)?
    @ObservationIgnored var strokeNo = 0
    @ObservationIgnored var dirty: Set<UUID> = [] // 改过但缩略图还没更新的照片
    @ObservationIgnored let importStop = Stop()
    @ObservationIgnored var jobStop: Stop?
    @ObservationIgnored var hotTask: Task<Void, Never>?
    @ObservationIgnored var cancelled = false
    @ObservationIgnored lazy var tether = Tether(self)

    init() {
        Store.backup(); items = Store.loadItems(); presets = Store.loadPresets()
        if let d = UserDefaults.standard.data(forKey: "export"), let o = try? JSONDecoder().decode(ExportOptions.self, from: d) { exportOpts = o }
        if let s = ProcessInfo.processInfo.environment["QX_OPEN"] { add(s.split(separator: ":").map { URL(fileURLWithPath: String($0)) }) } else if let f = items.first { select(f.id) }
        if let s = ProcessInfo.processInfo.environment["QX_WATCH"] { watch(URL(fileURLWithPath: s)) }
        Task { let s = await Segmenter.state(); segState = s } // 顺便预热模型
        if !items.isEmpty { let ids = Set(items.map { $0.id.uuidString + ".jpg" }), d = thumbDir; thumbQ.async { for n in (try? FileManager.default.contentsOfDirectory(atPath: d.path)) ?? [] where n.hasSuffix(".jpg") && !ids.contains(n) { try? FileManager.default.removeItem(at: d.appendingPathComponent(n)) } } } // 清掉已移除照片的缩略图缓存
    }
    /// 从磁盘重新载入图库
    func reload() { saveTask?.cancel(); items = Store.loadItems(); presets = Store.loadPresets(); cache.clear(); undo = [:]; redo = [:]; thumbs = [:]; if let f = items.first { select(f.id) } else { cur = nil; engine = nil; canvas?.show(nil, nil) } }
    /// 用户点按钮后才下载；完成后重新识别当前照片
    func downloadSegmenter() {
        segState = .downloading
        Task { do { try await Segmenter.download() } catch { segState = .failed(error.localizedDescription); say("下载失败：\(error.localizedDescription)", "exclamationmark.triangle.fill"); return }
            segState = await Segmenter.state(); if segState == .ready { say("AI 识别模型已就绪"); cache.clear(); if let c = cur { select(c) } } }
    }
    // MARK: 当前照片
    var index: Int? { cur.flatMap { c in items.firstIndex { $0.id == c } } }
    var item: Item? { index.map { items[$0] } }
    var edit: Edit { get { item?.edit ?? Edit() } set { if let i = index { items[i].edit = newValue; request(); save() } } }
    /// 修改当前参数；同一滑块的连续拖动合并为一步撤销。title 显示在历史记录里
    func change(_ key: String, _ title: String? = nil, _ f: (inout Edit) -> Void) {
        guard let c = cur else { return }; let now = Date(), old = edit; var e = old; f(&e); if e == old { return }
        if key != lastKey || now.timeIntervalSince(lastTime) > 1.2 { undo[c, default: []].append(Step(title: title ?? Self.title(key), edit: old)); if undo[c]!.count > 100 { undo[c]!.removeFirst() }; redo[c] = []; steps[c, default: 0] += 1 }
        if key != "strength" && key != "preset" { strength = nil; if key != "crop" { active = nil } }
        peek = nil; trash = nil; lastKey = key; lastTime = now; edit = e; scheduleLooks(); if e.pending, let en = engine { resolveLater(en) }
    }
    static func title(_ k: String) -> String { if let p = P(rawValue: k) { return p.spec.title }
        let t: [(String, String)] = [("hist", "直方图调整"), ("wh", "颜色分级"), ("wl", "颜色分级"), ("gbl", "分级混合"), ("gba", "分级平衡"), ("curve", "曲线"), ("cvp", "曲线预设"), ("cr", "复位曲线"), ("target", "画面调色"), ("h色相", "混色器色相"), ("h饱和", "混色器饱和"), ("h明度", "混色器明度"), ("hr", "复位混色器"), ("mono", "黑白"), ("gr", "复位颜色分级"), ("lightpad", "光源方向"), ("light", "打光"), ("swatch", "颜色"), ("crop", "裁剪"), ("ang", "拉直"), ("pv", "垂直透视"), ("ph", "水平透视"), ("turn", "旋转"), ("flip", "翻转"), ("ratio", "裁剪比例"), ("heal", "消除"), ("liq", "液化"), ("brush", "画笔蒙版"), ("local", "局部调整"), ("lon", "蒙版开关"), ("ldel", "删除蒙版"), ("bg", "背景"), ("wb", "白平衡"), ("auto", "自动影调"), ("match", "追色"), ("ma", "追色强度"), ("mr", "取消追色"), ("lut", "LUT"), ("la", "LUT 强度"), ("lens", "镜头校正"), ("paste", "粘贴参数"), ("strength", "效果强度"), ("natural", "自然保护")]
        if k.hasPrefix("hist"), let p = P(rawValue: String(k.dropFirst(4))) { return p.spec.title }; if k.hasPrefix("reset") || k.hasPrefix("r") { return "重置" }
        return t.first { k.hasPrefix($0.0) }?.1 ?? "调整" }
    var canUndo: Bool { guard let c = cur else { return false }; _ = steps[c]; return !(undo[c]?.isEmpty ?? true) }
    var canRedo: Bool { guard let c = cur else { return false }; _ = steps[c]; return !(redo[c]?.isEmpty ?? true) }
    func paste() { guard let c = clip else { return }; let ps: Set<Edit.Part> = [.light, .portrait, .tone, .color, .background]; lastKey = ""; let was = cur.flatMap { steps[$0] }; change("paste", "粘贴参数") { $0.copy(ps, from: c) }; let n = batch(ps, c, linked: cur.flatMap { steps[$0] } != was); say(n > 0 ? "已粘贴到 \(n + 1) 张" : "已粘贴修图参数", "doc.on.clipboard.fill", undo: true) }
    func undoOne() { if trash != nil { restore(); return }; guard let c = cur, let s = undo[c]?.popLast() else { return }; redo[c, default: []].append(Step(title: s.title, edit: edit, group: s.group)); if let g = s.group { others(g, from: \.undo, to: \.redo, c) }; jumped(s.edit, c) }
    func redoOne() { guard let c = cur, let s = redo[c]?.popLast() else { return }; undo[c, default: []].append(Step(title: s.title, edit: edit, group: s.group)); if let g = s.group { others(g, from: \.redo, to: \.undo, c) }; jumped(s.edit, c) }
    /// 批量操作一起撤回或重做；之后又单独改过的照片保持不动
    private func others(_ g: UUID, from a: ReferenceWritableKeyPath<AppModel, [UUID: [Step]]>, to b: ReferenceWritableKeyPath<AppModel, [UUID: [Step]]>, _ c: UUID) { var ids: Set<UUID> = []
        for i in items.indices where items[i].id != c { let id = items[i].id; guard let s = self[keyPath: a][id]?.last, s.group == g else { continue }; self[keyPath: a][id]!.removeLast(); self[keyPath: b][id, default: []].append(Step(title: s.title, edit: items[i].edit, group: g)); items[i].edit = s.edit; ids.insert(id) }; if !ids.isEmpty { say("同时处理的 \(ids.count) 张也已一起还原", "arrow.uturn.backward"); refreshThumbs(ids) } }
    private func jumped(_ e: Edit, _ c: UUID) { edit = e; lastKey = ""; strength = nil; active = nil; steps[c, default: 0] += 1; scheduleLooks(); if e.pending, let en = engine { resolveLater(en) } }
    /// 历史记录里跳到第 n 步之后（0 = 最初状态）
    func jump(_ n: Int) { guard let c = cur else { return }; while (undo[c]?.count ?? 0) > n { undoOne() }; while (undo[c]?.count ?? 0) < n, !(redo[c]?.isEmpty ?? true) { redoOne() } }
    func resetAll() { lastKey = ""; change("resetAll", "恢复原图") { let n = $0.natural; $0 = Edit(); $0.natural = n }; say("已恢复原图", "arrow.counterclockwise.circle.fill", undo: true) }
    // MARK: 版本
    func addVersion() { guard let i = index else { return }; let n = items[i].versions.count + 1; items[i].versions.append(Version("版本 \(n)", edit)); save(); say("已保存为“版本 \(n)”", "square.on.square") }
    func useVersion(_ v: Version) { lastKey = ""; change("version", "切换到“\(v.name)”") { $0 = v.edit } }
    func dropVersion(_ v: Version) { if let i = index { items[i].versions.removeAll { $0.id == v.id }; save() } }
    func save() { saveTask?.cancel(); saveTask = Task { try? await Task.sleep(for: .seconds(0.6)); if !Task.isCancelled { saveNow() } } }
    /// 在后台写盘，图库很大时界面也不会卡；退出时 wait 为 true，写完才走
    func saveNow(wait: Bool = false) { saveTask?.cancel(); let s = items; if wait { saveQ.sync { try? Store.save(s) }; return }
        saveQ.async { do { try Store.save(s) } catch { let t = error.localizedDescription; Task { @MainActor in self.say("保存修图记录失败：\(t)", "exclamationmark.triangle.fill") } } } }
    func say(_ s: String, _ icon: String = "checkmark.circle.fill", undo: Bool = false, act: (() -> Void)? = nil) { let t = Toast(text: s, icon: icon, undo: undo || act != nil); toastAct = act; animate(Motion.bouncy) { toast = t }; Task { try? await Task.sleep(for: .seconds(act != nil ? 9 : undo ? 5 : 3.2)); if toast?.id == t.id { animate(Motion.smooth) { toast = nil } } } }
    func toastUndo() { if let a = toastAct { a() } else { undoOne() }; animate { toast = nil } }
    /// 根据面板是否显示，算出照片可用的空间
    func layout() { let i = Insets(top: tool.hud != nil ? 116 : 60, left: 16, bottom: items.isEmpty ? 16 : strip ? 172 : 64, right: panel ? 352 : 16); if vp.inset != i { canvas?.animate(inset: i) ?? { vp.inset = i }() } }
    func show(_ t: Tab, _ card: String? = nil) { animate(Motion.smooth) { panel = true; tab = t; if let card { cards[card] = true } }; if t != .local { tool = .none } else { localTool() } }
    /// 光标所在位置的亮度，对应曲线横轴（0~1）
    func cursorTone(_ ch: Int) -> Double? { guard tool == .curve || tool == .none, curveOpen, let c = cursor, vp.frame.contains(c), let q = scope.color(vp.norm(c)) else { return nil }; let v = [0.2126 * Double(q.0) + 0.7152 * Double(q.1) + 0.0722 * Double(q.2), Double(q.0), Double(q.1), Double(q.2)][ch] / 255
        // 屏幕上看到的是曲线之后的亮度，反查出曲线之前的位置
        let e = CurveMath.eval(ch == 0 ? edit.curves.rgb : [edit.curves.r, edit.curves.g, edit.curves.b][ch - 1]); let i = e.indices.min { abs(e[$0] - v) < abs(e[$1] - v) } ?? Int(v * 255); return Double(i) / 255 }

    var visible: [Item] { items.filter { i in switch filter { case .all: true; case .picked: i.flag == .pick; case .unrejected: i.flag != .reject; case .rated: i.rating > 0; case .edited: i.edited; case .problem: !(i.cull?.issues.isEmpty ?? true); case .best: i.cull?.best ?? false } } }
    func click(_ id: UUID, _ m: NSEvent.ModifierFlags) {
        if m.contains(.command) { if sel.contains(id), sel.count > 1 { sel.remove(id) } else { sel.insert(id) }; return }
        if m.contains(.shift), let c = cur { let v = visible; if let a = v.firstIndex(where: { $0.id == c }), let b = v.firstIndex(where: { $0.id == id }) { sel = Set(v[min(a, b)...max(a, b)].map(\.id)) }; return }
        sel = [id]; if id == cur, engine != nil || loading { return } // 点的就是正在看的这张：不重置缩放和工具
        select(id)
    }
    func step(_ d: Int) { let v = visible; guard !v.isEmpty else { return }; let i = v.firstIndex { $0.id == cur } ?? 0; let n = v[max(0, min(v.count - 1, i + d))].id; if n == cur, loadError == nil { return }; sel = [n]; select(n) }
    func select(_ id: UUID) {
        guard let it = items.first(where: { $0.id == id }) else { return }
        if let old = engine, cur != id { rq.async { old.trim() } }
        cur = id; if !sel.contains(id) { sel = [id] }; person = nil; localID = nil; tool = .none; vp.zoom = 1; vp.pan = .zero; compare = false; lastKey = ""; let g = ticket.next(); engine = nil; loadError = nil; faceCount = 0; strength = nil; active = nil; peek = nil; tips = []; tipsReady = false; looks = [:]; lookEdits = [:]; lookBase = [:]; layout()
        if let e = cache.get(id) { loading = false; ready(e); return }
        loading = true; let url = it.url, k = ticket, box = cache
        if thumbs[id] == nil { keepThumb(id, Source.thumb(thumbDir.appendingPathComponent(id.uuidString + ".jpg"), 256)) }; showThumb()
        scope = ScopeData()
        loadQ.async { guard k.now == g else { return } // 快速翻看时，中间经过的照片不解码
            while box.isOpening(id), k.now == g { Thread.sleep(forTimeInterval: 0.02) } // 正好在提前打开这一张，等它就行，不重复解码
            guard k.now == g else { return }
            let r = Result { if let e = box.get(id) { return e }; let e = Engine(try Photo(url)); e.warm(); box.put(id, e); return e }
            Task { @MainActor in guard g == k.now else { return }; self.loading = false
                switch r { case .success(let e): self.ready(e); self.preload(g)
                case .failure(let x): self.canvas?.show(nil, nil); animate { self.loadError = FileManager.default.fileExists(atPath: url.path) ? x.localizedDescription : "找不到原片。如果照片在移动硬盘上，请先接上硬盘，再点“重试”。" } } } }
    }
    /// 当前这张停留一会儿后，提前打开下一张，翻过去时不用等
    func preload(_ g: Int) { Task { try? await Task.sleep(for: .seconds(1.2)); let v = visible; guard ticket.now == g, let i = v.firstIndex(where: { $0.id == cur }), i + 1 < v.count else { return }; let n = v[i + 1].id, u = v[i + 1].url, k = ticket, box = cache
        DispatchQueue.global(qos: .utility).async { guard k.now == g, box.get(n) == nil else { return }; box.begin(n); defer { box.begin(nil) }; guard let p = try? Photo(u) else { return }; let e = Engine(p); e.warm(); box.put(n, e) } } }
    /// 解码期间先显示这张照片的缩略图，不停留在上一张
    func showThumb() { guard let c = cur, let t = thumbs[c] else { canvas?.show(nil, nil); return }; let i = CIImage(cgImage: t).transformed(by: CGAffineTransform(scaleX: 8, y: 8)); vp.image = i.extent.size; canvas?.show(i, nil, fade: true) }
    func ready(_ e: Engine) { engine = e; faceCount = e.photo.an.faces.count; if let c = cur { let v = landBy[c] ?? e.photo.an.isLandscape; if v != land { animate(Motion.smooth) { land = v } } }; if edit.pending { resolveLater(e) }; canvas?.fadeNext = true; request(); advise(e); scheduleLooks(now: true); if let n = edit.missing { say("找不到这张照片用到的\(n)，暂时按原背景显示", "exclamationmark.triangle.fill") } else if let n = e.photo.src.note { say(n, "info.circle.fill") } }
    /// 照片载入前就点了一键，或来自批量同步：载入后在后台算出具体力度
    func resolveLater(_ e: Engine) { guard let c = cur, resolving != c else { return }; resolving = c; let q = edit; busy = q.pendingScape == true || (q.pendingSmart == true && e.photo.an.isLandscape) ? "正在分析风景" : "正在分析这张脸"
        let ph = e.photo; wq.async { var r = q; Engine(ph).resolve(&r); let done = r; Task { @MainActor in self.busy = ""; self.resolving = nil; guard let i = self.items.firstIndex(where: { $0.id == c }) else { return }
            if self.items[i].edit != q { if self.cur == c, self.items[i].edit.pending, let en = self.engine { self.resolveLater(en) }; return } // 算的时候又改了参数：按新的重算，不能丢掉
            self.items[i].edit = done; self.save(); if self.cur == c { if self.strength != nil { self.strength!.full = done }; self.request(); self.scheduleLooks(now: true) } } } }
    /// 后台分析这张照片，给出建议
    func advise(_ e: Engine) { let c = cur, ph = e.photo, g = ticket.now, k = ticket; lq.async { guard k.now == g else { return }; let s = Engine(ph).suggestions(); Task { @MainActor in guard self.cur == c else { return }; animate(Motion.bouncy) { self.tips = s; self.tipsReady = true } } } }
    /// 用当前照片生成每个预设的小样；参数停下来一会儿后才更新
    func scheduleLooks(now: Bool = false) { looksTask?.cancel(); looksTask = Task { if !now { try? await Task.sleep(for: .seconds(1.6)) }; if !Task.isCancelled { makeLooks() } } }
    func makeLooks() {
        guard let c = cur, let en = engine, !pro || tab == .preset || tab == .light else { return }; let show = pro ? nil : [land ? "风景" : "调色", "我的"], list = (Store.builtin + presets).filter { show?.contains($0.group) ?? true }.map { ($0, baseFor($0)) }.filter { lookBase[$0.0.id] != $0.1 }; if list.isEmpty { return }
        looksGen += 1; let g = looksGen, ph = en.photo
        lq.async { let e2 = Engine(ph), S = ph.src.size, L = max(S.width, S.height), face = e2.mainFace()
            for (p, base) in list { autoreleasepool { guard DispatchQueue.main.sync(execute: { self.looksGen == g }) else { return }
                var e = Self.applied(p, to: base); e2.resolve(&e); let close = p.group != "调色" && p.group != "风景" && face != nil && face!.ew * L > 1, ew = face.map { $0.ew * L } ?? 0
                // 精修和打光看脸，调色看全图
                var shown = e; shown.crop = Crop(); let r: CGRect; if close, let f = face { let R = ew * 2.7; r = CGRect(x: f.center.x * S.width - R, y: f.center.y * S.height - R * 1.12, width: 2 * R, height: 2.24 * R) } else { let w = min(S.width, S.height / 1.12), h = w * 1.12, cx = face.map { $0.center.x * S.width } ?? S.width / 2, cy = face.map { $0.center.y * S.height } ?? S.height / 2; r = CGRect(x: max(0, min(S.width - w, cx - w / 2)), y: max(0, min(S.height - h, cy - h * 0.62)), width: w, height: h) }
                let k = min(1, 230 / r.width), i = e2.render(shown, scale: k, cache: false), q = r.applying(CGAffineTransform(scaleX: k, y: k)).intersection(i.extent).integral
                guard q.width > 8, let cg = GPU.ctx.createCGImage(i, from: q, format: .RGBA8, colorSpace: GPU.srgb) else { return }; let done = e
                Task { @MainActor in if self.looksGen == g, self.cur == c { animate(Motion.smooth) { self.looks[p.id] = cg }; self.lookEdits[p.id] = done; self.lookBase[p.id] = base } } } } }
    }
    /// 悬停在预设上时，照片直接显示效果；移开恢复
    func hoverLook(_ p: Preset?) { if let p, active != p.id, let e = lookEdits[p.id], lookBase[p.id] == baseFor(p) { peek = (p.id, e) } else if peek == nil { return } else { peek = nil }; request() }

    // MARK: 渲染调度：只渲染最新参数，拖动时用预览尺寸，停下后补清晰
    func request(fine: Bool = false) { gen = genNow.next(); pump(fine) }
    func pump(_ fine: Bool) {
        guard !rendering, let en = engine, let c = cur else { return }
        rendering = true; let g = gen, crop = tool == .crop, peeking = peek != nil, wantHist = curveOpen; var e = peek?.1 ?? edit; if crop { e.crop.rect = [0, 0, 1, 1] }
        let s = en.photo.src.size, long = max(s.width, s.height), pv = min(1, (e.used(group: .scape) || e[.dehaze] != 0 ? 1600 : 2200) / long), px = Double(vp.fit * vp.zoom * vp.backing) * Double(max(vp.image.width, vp.image.height)) / Double(long)
        let scale = fine && px > pv * 1.1 ? min(1, px > 0.6 ? 1 : 0.6) : pv, needOrig = compare || split, mask = showMask && tab == .local ? localID : nil, kind = scopeKind, big = scopeBig, ch = clipHi, cl = clipLo
        let now = genNow, stale = { @Sendable in fine && now.now != g } // 精细渲染要一两秒，期间又动了滑杆就立刻放弃，先响应手上的操作
        rq.async {
            let o = autoreleasepool { () -> RenderOut? in
                let r = en.render(e, scale: scale, cache: true, overlay: Overlay(maskID: mask), stop: stale); if stale() { return nil }; let b = GPU.bake(r, r.extent); if stale() { return nil }
                var z: CIImage?; if needOrig { var q = e; q.liquify = []; let w = en.render(q, scale: scale, cache: false, original: true); z = GPU.bake(w, w.extent) }
                let sd = ScopeData(b, kind, long: big ? 720 : 520); var t: CGImage?; let k = 256 / max(b.extent.width, b.extent.height), sm = b.transformed(by: CGAffineTransform(scaleX: k, y: k)), w = max(1, Int(b.extent.width * k)), hh = max(1, Int(b.extent.height * k))
                if fine && mask == nil && !crop && !peeking { t = GPU.ctx.createCGImage(sm, from: CGRect(x: 0, y: 0, width: w, height: hh)) }
                return RenderOut(img: Engine.clipOverlay(b, hi: ch, lo: cl), orig: z, scope: sd, thumb: t, full: CGSize(width: r.extent.width / scale, height: r.extent.height / scale), hist: wantHist ? en.curveHistogram() : nil) }
            Task { @MainActor in self.rendering = false; self.shown = g
                if let o, self.cur == c { if self.vp.image != o.full { self.vp.image = o.full }; self.scope = o.scope; if let h = o.hist { self.curveHist = h }; self.canvas?.show(o.img, o.orig); if let t = o.thumb { self.keepThumb(c, t); self.saveThumb(c, t) } }
                if self.gen != g { self.pump(false) } else if !fine { self.refine?.cancel(); self.refine = Task { try? await Task.sleep(for: .seconds(0.28)); if !Task.isCancelled, self.gen == g { self.pump(true) } } } }
        }
    }

    // MARK: 导入与缩略图
    var thumbDir: URL { let u = Store.dir.appendingPathComponent("thumbs"); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true); return u }
    func saveThumb(_ id: UUID, _ c: CGImage) { let u = thumbDir.appendingPathComponent(id.uuidString + ".jpg"); thumbQ.async { try? NSBitmapImageRep(cgImage: c).representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: u) } }
    /// 缩略图看到哪读到哪：几千张的图库打开也不慢，内存里最多留 700 张
    func keepThumb(_ id: UUID, _ t: CGImage?) { guard let t else { return }; thumbs[id] = t; thumbOrder.removeAll { $0 == id }; thumbOrder.append(id); while thumbOrder.count > 700 { let o = thumbOrder.removeFirst(); if o != cur { thumbs[o] = nil } } }
    func wantThumb(_ id: UUID) { guard thumbs[id] == nil, !unreadable.contains(id), !wanting.contains(id) else { return }; want.removeAll { $0 == id }; want.append(id); if want.count > 300 { want.removeFirst(want.count - 300) }; pumpThumbs() }
    func pumpThumbs() {
        while wanting.count < 4, let id = want.popLast() { guard let it = items.first(where: { $0.id == id }) else { continue }; wanting.insert(id); let c = thumbDir.appendingPathComponent(id.uuidString + ".jpg"), u = it.url
            thumbQ.async { let hit = Source.thumb(c, 256), t = hit ?? Source.thumb(u, 256); if hit == nil, let t { try? NSBitmapImageRep(cgImage: t).representation(using: .jpeg, properties: [.compressionFactor: 0.8])?.write(to: c) }
                Task { @MainActor in self.wanting.remove(id); if let t { if self.thumbs[id] == nil { self.keepThumb(id, t) } } else { self.unreadable.insert(id) }; self.pumpThumbs() } } }
    }
    func importPanel() { let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.canChooseFiles = true; p.message = "选择照片或文件夹"; p.prompt = "导入"; if p.runModal() == .OK { add(p.urls) } }
    /// 导入。整个文件夹也在后台读，边读边出现，界面不卡
    func add(_ urls: [URL], select go: Bool = true, then: (([UUID]) -> Void)? = nil) {
        let have = Set(items.map(\.path)), quiet = !job.isEmpty || !go /* 联机进来的照片不占进度条，也不挡导出 */, k = importStop; k.reset(); if !quiet { job = "导入"; progress = nil }
        DispatchQueue.global(qos: .userInitiated).async {
            var fs: [URL] = []; for u in urls { var d: ObjCBool = false; guard FileManager.default.fileExists(atPath: u.path, isDirectory: &d) else { continue }
                if d.boolValue { let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants]); while let f = e?.nextObject() as? URL { if Source.supported(f) { fs.append(f) } } } else if Source.openable(u) { fs.append(u) } }
            var seen = have; let all = fs, new = fs.filter { seen.insert($0.path).inserted }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }; var ids: [UUID] = [], i = 0
            while i < new.count, !k.stopped { let part = Array(new[i..<min(new.count, i + (i == 0 ? 12 : 96))]), box = Slots<Item>(part.count); DispatchQueue.concurrentPerform(iterations: part.count) { j in box.set(j, autoreleasepool { Item(url: part[j]) }) }
                let got = box.all; ids += got.map(\.id); i += part.count; let first = i == part.count, p = Double(i) / Double(new.count)
                DispatchQueue.main.sync { MainActor.assumeIsolated { self.items += got; if !quiet { self.progress = p }; if first, go, let f = got.first?.id { self.sel = [f]; self.select(f) } } } }
            let done = ids; DispatchQueue.main.async { MainActor.assumeIsolated { if !quiet { self.job = ""; self.progress = nil }; self.save()
                if all.isEmpty { self.say(urls.isEmpty ? "没有找到照片" : "没有找到能打开的照片", "exclamationmark.triangle.fill") } else if new.isEmpty { self.say("这些照片已在图库中") } else if done.count > 1 { self.say("已导入 \(done.count) 张") }
                if go, done.isEmpty, let f = self.items.first(where: { $0.path == all.first?.path })?.id { self.sel = [f]; self.select(f) }; then?(done) } } }
    }
    func removeSelected() { let s = sel, out = items.enumerated().filter { s.contains($0.element.id) }.map { ($0.offset, $0.element) }; guard !out.isEmpty else { return }
        let was = cur; items.removeAll { s.contains($0.id) }; cache.drop(s); sel = []; saveNow(); if let f = visible.first { select(f.id) } else { cur = nil; engine = nil; loadError = nil; canvas?.show(nil, nil) }
        trash = (out, undo.filter { s.contains($0.key) }, was); for i in s { undo[i] = nil; redo[i] = nil }; say("已从图库移除 \(out.count) 张，原片未删除", "trash", act: { [weak self] in self?.restore() }) }
    /// 撤销移除：照片和修图记录放回原来的位置
    func restore() { guard let t = trash else { return }; trash = nil; for (i, it) in t.items where !items.contains(where: { $0.id == it.id }) { items.insert(it, at: min(i, items.count)) }; undo.merge(t.undo) { a, _ in a }; saveNow(); sel = Set(t.items.map(\.1.id)); if let c = t.cur ?? t.items.first?.1.id { select(c) }; sel = Set(t.items.map(\.1.id)); say("已放回 \(t.items.count) 张", "arrow.uturn.backward") }
    func rate(_ r: Int) { for i in items.indices where sel.contains(items[i].id) { items[i].rating = items[i].rating == r ? 0 : r }; save() }
    func flag(_ f: Flag) { for i in items.indices where sel.contains(items[i].id) { items[i].flag = items[i].flag == f ? .none : f }; save() }

    // MARK: 预设与同步
    /// 同类预设互相替换，不同类（如精修 + 调色）叠加
    func baseFor(_ p: Preset) -> Edit { if Self.isOne(active), ["调色", "风景"].contains(p.group) { return edit }; guard let s = strength, let a = (Store.builtin + presets).first(where: { $0.id == active }) else { return edit }; return a.parts.isDisjoint(with: p.parts) ? edit : s.base }
    /// 调色风格建立在已有的曝光、明暗和白平衡之上，不会把校正好的亮度冲掉
    nonisolated static func applied(_ p: Preset, to base: Edit) -> Edit { p.over(base) }
    /// 应用预设。小样生成时已经算好了结果，点下去立即生效；之后可以用“强度”整体增减
    func apply(_ p: Preset) {
        guard let c = cur else { return }; lastKey = ""; let base = baseFor(p); peek = nil
        func finish(_ full: Edit) { let was = steps[c]; change("preset", p.name) { $0 = full }; strength = (base, full, 1); active = p.id; let n = batch(p, linked: steps[c] != was); if n > 0 { say("已应用“\(p.name)”，并同步到其他 \(n) 张", undo: true) } }
        if let e = lookEdits[p.id], lookBase[p.id] == base { finish(e); return }
        let e = Self.applied(p, to: base); guard let en = engine else { finish(e); return }
        if e.pending { let old = edit, q = e; busy = e.pendingScape == true ? "正在分析风景" : "正在分析这张脸"; let ph = en.photo; wq.async { var r = q; Engine(ph).resolve(&r); let done = r; Task { @MainActor in self.busy = ""; if self.cur == c, self.edit == old { finish(done) } } } } else { finish(e) }
    }
    func setStrength(_ t: Double) { guard let s = strength else { return }; strength!.amt = t; change("strength") { $0 = Edit.blend(s.base, s.full, t) } }
    /// 取消当前预设，回到应用之前
    func dropPreset() { guard let s = strength else { return }; lastKey = ""; change("undoPreset", "取消预设") { $0 = s.base }; strength = nil; active = nil }
    static var smart: Preset { Store.builtin.first { $0.name == "一键商业精修" }! }
    static var scape: Preset { Store.builtin.first { $0.name == "一键风景" }! }
    var one: Preset { land ? Self.scape : Self.smart }
    static func isOne(_ id: UUID?) -> Bool { id != nil && (id == smart.id || id == scape.id) }
    func oneTap() { apply(one) }
    func setLand(_ v: Bool) { guard let c = cur, land != v else { return }; landBy[c] = v; animate(Motion.smooth) { land = v }; scheduleLooks(now: true) }
    func toggle(_ t: Suggestion) { lastKey = ""; let on = t.applied(edit); if !on, !t.dust.isEmpty { heal(t.dust, t.title); return }; change("tip" + t.id, (on ? "取消：" : "") + t.title) { on ? t.revert(&$0) : t.apply(&$0) }; Motion.tick() }
    @discardableResult func batch(_ p0: Preset, linked: Bool = false) -> Int { let p = Self.isOne(p0.id) ? Self.smart : p0 /* 批量一键：每张照片各自判断是人像还是风景 */; return spread(p.name, linked) { $0 = Self.applied(p, to: $0) } }
    @discardableResult func batch(_ parts: Set<Edit.Part>, _ from: Edit, linked: Bool = false) -> Int { spread("批量同步", linked) { $0.copy(parts, from: from) } }
    /// 改其他选中的照片，和当前这张刚做的一步绑在一起，⌘Z 一次全部撤回
    private func spread(_ title: String, _ linked: Bool, _ f: (inout Edit) -> Void) -> Int { let g = UUID(); var ids: Set<UUID> = []
        for i in items.indices where sel.contains(items[i].id) && items[i].id != cur { let id = items[i].id, old = items[i].edit; f(&items[i].edit); if items[i].edit == old { continue }; undo[id, default: []].append(Step(title: title, edit: old, group: g)); redo[id] = []; ids.insert(id) }
        guard !ids.isEmpty else { return 0 }; if let c = cur { if linked, undo[c]?.isEmpty == false { undo[c]![undo[c]!.count - 1].group = g } else { undo[c, default: []].append(Step(title: title, edit: edit, group: g)); steps[c, default: 0] += 1 } }; lastKey = ""; save(); refreshThumbs(ids); return ids.count }
    func sync() { let n = batch(syncParts, edit); n > 0 ? say("已同步到 \(n) 张；打光会按每张照片各自的光线重新计算", undo: true) : say("其他选中的照片已经是这个效果，或者还没有选中多张") }
    func addPreset(_ name: String, _ parts: Set<Edit.Part>) { var e = Edit(); e.copy(parts, from: edit); presets.append(Preset(name, "我的", parts, e)); savePresets(); scheduleLooks(now: true) }
    func deletePreset(_ p: Preset) { presets.removeAll { $0.id == p.id }; savePresets() }
    func savePresets() { do { try Store.save(presets: presets) } catch { say("预设保存失败：\(error.localizedDescription)") } }
    /// 批量改动后，后台更新缩略图
    func refreshThumbs(_ ids: Set<UUID>) { dirty.formUnion(ids); let list = items.filter { dirty.contains($0.id) && $0.id != cur }, k = thumbTicket, g = k.next() // 又改了一次就放弃上一轮，不会越积越多
        DispatchQueue.global(qos: .utility).async { for it in list { if k.now != g { return }; autoreleasepool { guard let ph = try? Photo(it.url) else { return }; let en = Engine(ph); var e = it.edit; en.resolve(&e); let r = en.render(e, scale: min(1, 256 / max(ph.src.size.width, ph.src.size.height)), cache: false); if let c = GPU.ctx.createCGImage(r, from: r.extent) { Task { @MainActor in guard self.items.first(where: { $0.id == it.id })?.edit == it.edit else { return }; self.dirty.remove(it.id); self.keepThumb(it.id, c); self.saveThumb(it.id, c) } } } } } }
    /// 在后台算好再写入；算的时候又动过别的参数也不会被覆盖
    private func work(_ label: String, _ f: @escaping @Sendable (Engine, inout Edit) -> Bool, _ done: @escaping (Edit?) -> Void) { guard let ph = engine?.photo, let c = cur else { return }; let q = edit; busy = label; wq.async { var r = q; let ok = f(Engine(ph), &r), out = ok ? r : nil; Task { @MainActor in self.busy = ""; guard self.cur == c else { return }; done(out) } } }
    func light(_ s: LightStyle) { guard engine != nil else { return }; if faceCount == 0 { say("没有识别到人脸，无法自动布光", "person.crop.circle.badge.questionmark"); return }
        work("正在布光") { en, e in en.applyLight(s, to: &e); return e.lightStyle != nil } _: { r in guard let r else { self.say("没有识别到人脸，无法自动布光", "person.crop.circle.badge.questionmark"); return }; self.lastKey = ""; self.change("light", s.title) { e in for p in Spec.keys(.light) { e[p] = r[p] }; e.lightStyle = r.lightStyle } } }

    // MARK: AI 选片
    func cull() { guard free() else { return }
        let list = items.filter { $0.cull == nil }.map { ($0.id, $0.url) }; if list.isEmpty { Culling.group(&items); say("全部照片已分析过"); return }
        job = "AI 选片"; progress = 0; cancelled = false; let q = OperationQueue(), k = Stop(); jobStop = k; q.maxConcurrentOperationCount = 3; var done = 0, got: [UUID: CullInfo] = [:], last = Date()
        for (id, u) in list { q.addOperation { let r = k.stopped ? nil : autoreleasepool { Culling.analyze(u) }
            Task { @MainActor in done += 1; if let r { got[id] = r }; let end = done == list.count
                if end || Date().timeIntervalSince(last) > 0.4 { last = Date(); if !got.isEmpty { for i in self.items.indices { if let c = got[self.items[i].id] { self.items[i].cull = c } }; got = [:] }; self.progress = Double(done) / Double(list.count) } // 攒一批再刷新，几千张时界面不卡
                if end { Culling.group(&self.items); self.job = ""; self.progress = nil; self.saveNow(); let bad = self.items.filter { !($0.cull?.issues.isEmpty ?? true) }.count, g = Set(self.items.compactMap { $0.cull?.group }).count; self.say(k.stopped ? "已停止，分析过的结果会保留" : "分析完成：\(g) 组，\(bad) 张有闭眼、模糊或曝光问题") } } } }
    }
    /// 耗时任务一次只做一件
    func free() -> Bool { if job.isEmpty { return true }; say("正在\(job)，等它完成后再试", "hourglass"); return false }
    func stopJob() { cancelled = true; importStop.stop(); jobStop?.stop() }
    // MARK: 导出
    func export(_ dir: URL) { guard free() else { return }
        UserDefaults.standard.set(try? JSONEncoder().encode(exportOpts), forKey: "export"); saveNow()
        var list = items.filter { sel.contains($0.id) }; if exportOpts.onlyPicked { list = items.filter { $0.flag == .pick } }; guard !list.isEmpty else { say("没有要导出的照片"); return }
        let o = exportOpts; job = "导出"; progress = 0; cancelled = false
        DispatchQueue.global(qos: .userInitiated).async { var errs: [String] = [], ok = 0
            for (i, it) in list.enumerated() { if DispatchQueue.main.sync(execute: { self.cancelled }) { break }
                autoreleasepool { do { try Exporter.export(it, o, to: dir, index: i); ok += 1 } catch { errs.append("\(it.name)：\(error.localizedDescription)") } }
                let p = Double(i + 1) / Double(list.count); Task { @MainActor in self.progress = p } }
            let n = ok, er = errs; Task { @MainActor in self.job = ""; self.progress = nil
                if er.isEmpty { self.say(n < list.count ? "已停止，导出了 \(n) 张" : "已导出 \(n) 张到“\(dir.lastPathComponent)”"); if n > 0, Self.d.object(forKey: "openAfter") as? Bool ?? true, ProcessInfo.processInfo.environment["QX_HOME"] == nil { NSWorkspace.shared.open(dir) } } else { let a = NSAlert(); a.messageText = "导出完成 \(n) 张，失败 \(er.count) 张"; a.informativeText = er.prefix(12).joined(separator: "\n"); a.runModal() } } }
    }
    // MARK: 边拍边修
    func watch(_ u: URL?) {
        hotTask?.cancel(); hotFolder = u; guard let u else { say("已停止监看"); return }; say("正在监看“\(u.lastPathComponent)”，新照片会自动导入")
        hotTask = Task { let old = Set(await Self.scan(u).keys); var size: [String: Int] = [:], taken: Set<String> = []
            while !Task.isCancelled { let t = Date(), now = await Self.scan(u); var fresh: [URL] = []
                for (n, z) in now where !old.contains(n) && !taken.contains(n) && z > 0 { if size[n] == z { fresh.append(URL(fileURLWithPath: n)); taken.insert(n) } else { size[n] = z } } // 大小连续两次不变才算写完
                if Task.isCancelled { return }; if !fresh.isEmpty { incoming(fresh.sorted { $0.path < $1.path }) }; try? await Task.sleep(for: .seconds(max(1, -t.timeIntervalSinceNow * 4))) } }
    }
    /// 列出文件夹里的照片和大小，包括子文件夹：佳能 EOS Utility 默认会按日期另建文件夹
    nonisolated static func scan(_ u: URL) async -> [String: Int] { await Task.detached(priority: .utility) { var o: [String: Int] = [:]; let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]); while let f = e?.nextObject() as? URL { if (e?.level ?? 0) > 3 { e?.skipDescendants(); continue }; if Source.supported(f) { o[f.path] = (try? f.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 } }; return o }.value }
    func incoming(_ f: [URL]) {
        let pre = (Store.builtin + presets).first { $0.id == hotPreset }
        add(f, select: false) { ids in if let p = pre { for i in self.items.indices where ids.contains(self.items[i].id) { self.items[i].edit = Self.applied(p, to: self.items[i].edit) }; self.save() }; if let l = ids.last { self.sel = [l]; self.select(l) } }
    }

    // MARK: 调色辅助
    /// 自动白平衡：还原景物本来的颜色
    func autoWhite() { guard let en = engine, let c = cur else { return }; busy = "正在判断光线颜色"; wq.async { var q = Edit(); let ok = Engine(en.photo).autoWhite(&q), t = q[.temp], i = q[.tint]; Task { @MainActor in self.busy = ""; guard self.cur == c else { return }
        if !ok { self.say("这张照片里没有可靠的灰色参考，请用白平衡吸管", "eyedropper"); return }; if abs(t) < 3, abs(i) < 3, abs(self.edit[.temp]) < 3, abs(self.edit[.tint]) < 3 { self.say("颜色已经准确，不需要调整"); return }
        self.lastKey = ""; animate { self.change("wb", "自动白平衡") { $0[.temp] = t; $0[.tint] = i } }; self.say(t > 4 ? "已校正，画面变暖了一些" : t < -4 ? "已校正，画面变冷了一些" : "已校正白平衡", "thermometer.medium", undo: true) } } }
    /// 找出并去掉传感器灰尘
    func removeDust() { guard let en = engine, let c = cur else { return }; busy = "正在找污点"; wq.async { let d = Engine(en.photo).dustSpots().map { Stroke(pts: [$0.p], radius: $0.r) }; Task { @MainActor in self.busy = ""; guard self.cur == c else { return }; d.isEmpty ? self.say("没有发现污点") : self.heal(d, "去除 \(d.count) 个污点") } } }
    func heal(_ s: [Stroke], _ title: String) { guard let en = engine, let c = cur else { return }; let e = edit; busy = "正在去除污点"; wq.async { let h = Engine(en.photo).makeHeal(e, s); Task { @MainActor in self.busy = ""; guard self.cur == c else { return }; if let h { self.lastKey = ""; self.change("dust", title) { $0.heals.append(h) }; self.say("已处理 \(s.count) 处", "sparkles", undo: true) } else { self.say("这些污点无法自动修补，请用消除笔", "exclamationmark.triangle.fill") } } } }
    func setSubject(_ n: Pt) { guard n.x >= 0, n.y >= 0, n.x <= 1, n.y <= 1 else { return }; let p = imagePoint(n); change("subject", "指定主体") { $0.focusAt = p; if $0[.focus] == 0 { $0[.focus] = 45 } } }
    // MARK: 多张合成
    var mergeDir: URL { get { if ProcessInfo.processInfo.environment["QX_HOME"] != nil { return Store.dir.appendingPathComponent("合成") }; if let s = Self.d.string(forKey: "mergeDir") { return URL(fileURLWithPath: s) }; return FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("轻修合成") } set { Self.d.set(newValue.path, forKey: "mergeDir") } }
    func merge(_ k: Merge.Kind) { guard free() else { return }
        let list = items.filter { sel.contains($0.id) }.sorted { ($0.meta.date ?? .distantPast, $0.name) < ($1.meta.date ?? .distantPast, $1.name) }.map(\.url), dir = mergeDir; guard list.count > 1 else { say("请先选中要合成的照片（⌘ 或 ⇧ 点选）", "square.stack.3d.up"); return }
        job = k.rawValue; progress = 0; DispatchQueue.global(qos: .userInitiated).async { let r = Result { try Merge.run(k, list, to: dir) { p in Task { @MainActor in self.progress = p } } }; Task { @MainActor in self.job = ""; self.progress = nil
            switch r { case .success(let u): self.add([u]) { _ in self.say("合成完成，已放进图库", "square.stack.3d.up.fill") }; case .failure(let x): let a = NSAlert(); a.messageText = "没有合成成功"; a.informativeText = x.localizedDescription; a.runModal() } } } }
    func autoTone() { work("正在看明暗") { en, e in en.autoTone(&e); return true } _: { r in guard let r else { return }; self.lastKey = ""; self.change("auto") { e in for p in Spec.keys(.tone) + [.vibrance] { e[p] = r[p] } } } }
    func pickWhite(_ n: Pt) { guard let en = engine else { return }; let p = en.unwarp(imagePoint(n), edit)
        work("正在校正") { en, e in en.pickWhite(&e, at: p) } _: { r in guard let r else { self.say("这里太暗或已过曝，请点一处中性灰或白色"); return }; self.lastKey = ""; self.change("wb") { $0[.temp] = r[.temp]; $0[.tint] = r[.tint] }; self.tool = .none; self.say("白平衡已校正", undo: true) } }
    /// 画面拖动调色：按光标下的色相分配到相邻两个色段
    func targetBegin(_ n: Pt) { bands = []; guard let c = scope.color(n) else { return }; let r = Double(c.0) / 255, g = Double(c.1) / 255, b = Double(c.2) / 255, mx = max(r, g, b), d = mx - min(r, g, b); guard d > 0.02 else { say("这里几乎没有颜色"); return }
        var h = mx == r ? (g - b) / d : mx == g ? 2 + (b - r) / d : 4 + (r - g) / d; h = (h < 0 ? h + 6 : h) * 60; let ct = [0.0, 30, 60, 120, 180, 225, 270, 315, 360]; for i in 0..<8 where h >= ct[i] && h <= ct[i + 1] { let t = (h - ct[i]) / (ct[i + 1] - ct[i]); bands = [(i, 1 - t), ((i + 1) % 8, t)] } }
    func targetDrag(_ dy: Double) { guard !bands.isEmpty else { return }; change("target") { e in for (i, w) in bands where w > 0.05 { let d = dy * w * 0.5; func up(_ a: inout [Double]) { a[i] = max(-100, min(100, a[i] + d)) }; switch hslMode { case .hue: up(&e.hslH); case .sat: up(&e.hslS); case .lum: up(&e.hslL) } } } }

    // MARK: 画面拖动曲线
    func curveBegin() { curveDrag = nil; guard let t = cursorTone(curveCh) else { return }; lastKey = ""; let k: WritableKeyPath<Curves, [Pt]> = [\Curves.rgb, \.r, \.g, \.b][curveCh]
        change("curve\(curveCh)", "曲线") { e in var a = e.curves[keyPath: k]; if let i = a.firstIndex(where: { abs($0.x - t) < 0.05 }) { curveDrag = i } else { let y = CurveMath.eval(a)[max(0, min(255, Int(t * 255)))], i = a.firstIndex { $0.x > t } ?? a.count; a.insert(Pt(t, y), at: i); curveDrag = i; e.curves[keyPath: k] = a } } }
    func curveMove(_ dy: Double) { guard let i = curveDrag else { return }; let k: WritableKeyPath<Curves, [Pt]> = [\Curves.rgb, \.r, \.g, \.b][curveCh]; change("curve\(curveCh)", "曲线") { if i < $0.curves[keyPath: k].count { $0.curves[keyPath: k][i].y = max(0, min(1, $0.curves[keyPath: k][i].y + dy / 420)) } } }

    /// 打开左右对比时，分界线放在当前可见画面的正中
    func toggleSplit() { split.toggle(); if split { splitX = max(0.05, min(0.95, vp.norm(CGPoint(x: vp.free.midX, y: vp.free.midY)).x)) }; request() }
    /// 去掉调色风格，保留曝光、白平衡和人像
    func plainLook() { if let a = active, !Self.isOne(a) { dropPreset() } }

    // MARK: 背景与拉直
    func pickBg(_ k: BgMode) { let p = NSOpenPanel(); p.message = k == .sky ? "选择天空素材" : "选择背景图片"; p.prompt = "使用"; guard p.runModal() == .OK, let u = p.url else { return }; guard Source.openable(u) else { say("这个文件不是能打开的图片", "exclamationmark.triangle.fill"); return }; lastKey = ""; change("bgi", k == .sky ? "更换天空" : "更换背景") { $0.bgMode = k; $0.bgImage = u.path } }
    func cutout() { guard let en = engine else { return }; if !en.photo.an.hasPerson { say("没有识别到人物，无法去除背景", "person.crop.circle.badge.questionmark"); return }; lastKey = ""; change("bgc", "透明背景") { $0.bgMode = .clear } }
    /// 按画面里的直线自动扶正
    func level() { guard let en = engine, let c = cur else { return }; busy = "正在找水平线"; wq.async { let a = Engine(en.photo).horizon(); Task { @MainActor in self.busy = ""; guard self.cur == c else { return }; guard let a else { self.say("没有找到可靠的直线，请手动拖动“拉直”", "level"); return }
        if abs(self.edit.crop.angle - a) < 0.15 { self.say("画面已经是平的", "level") } else { self.lastKey = ""; self.change("ang", "自动拉直") { $0.crop.angle = (a * 10).rounded() / 10 }; self.say(String(format: "已旋转 %.1f°", a), "level", undo: true) } } } }
    /// 从搜索结果跳到参数所在的面板
    func reveal(_ p: P) { let g = p.spec.group; pro = true; query = ""; let t: Tab = Core.Group.portrait.contains(g) ? .portrait : g == .light ? .light : g == .background ? .background : g == .scape ? .scape : .color; show(t, t == .portrait ? g.title : g == .scape ? p.spec.section : g == .tone ? "白平衡与影调" : g == .light ? "光源" : g == .background ? "背景处理" : g.title) }

    // MARK: 画布工具
    func imagePoint(_ v: Pt) -> Pt { Engine.toImage(v, edit.crop, engine?.photo.src.size ?? CGSize(width: 1, height: 1)) }
    func brushRadius() -> Double { let c = edit.crop, s = engine?.photo.src.size ?? CGSize(width: 1, height: 1), g = Engine.geometry(s, c); return brush * max(g.out.width, g.out.height) / max(s.width, s.height) }
    func strokeEnd() {
        let pts = live.map(imagePoint), r = brushRadius(); guard let en = engine, !pts.isEmpty else { live = []; return }
        switch tool {
        case .heal: let e = edit, c = cur, k = strokeNo; busy = "正在消除"; wq.async { let h = Engine(en.photo).makeHeal(e, [Stroke(pts: pts, radius: r)]); Task { @MainActor in self.busy = ""; if self.strokeNo == k { self.live = [] } /* 已经在画下一笔就别动它 */; guard self.cur == c else { return }; if let h { self.lastKey = ""; self.change("heal") { $0.heals.append(h) } } else { self.say("这一处无法自动修补，请换小一点的画笔") } } }; return
        case .liquify: lastKey = ""; change("liquify") { $0.liquify.append(LiquifyStroke(mode: liquifyMode, pts: pts, radius: r, strength: liquifyPower / 100)) }
        case .brush: if let id = localID { lastKey = ""; change("brush") { if let i = $0.locals.firstIndex(where: { $0.id == id }) { $0.locals[i].strokes.append(Stroke(pts: pts, radius: r, erase: brushErase)) } } }
        default: break }; live = []
    }
    func addLocal(_ k: LocalAdj.Kind) { var l = LocalAdj(kind: k); if k == .radial { l.a = Pt(0.5, 0.5); l.b = Pt(0.7, 0.7) } else if k == .linear { l.a = Pt(0.5, 1); l.b = Pt(0.5, 0.55) }; lastKey = ""; change("local", "新建蒙版：\(k.title)") { $0.locals.append(l) }; localID = l.id; localTool() }
    func localTool() { guard let l = edit.locals.first(where: { $0.id == localID }) else { tool = .none; return }; tool = l.kind == .brush ? .brush : l.kind == .linear ? .linear : l.kind == .radial ? .radial : l.kind == .color ? .pick : .none; request() }
    func local(_ key: String, _ f: (inout LocalAdj) -> Void) { let n = ["ex": "曝光", "fe": "羽化", "pt": "位置", "inv": "反选", "lo": "亮度范围", "hi": "亮度范围", "color": "取色"][key] ?? key; change("local" + key, "蒙版：\(n)") { e in if let i = e.locals.firstIndex(where: { $0.id == localID }) { f(&e.locals[i]) } } }
}
