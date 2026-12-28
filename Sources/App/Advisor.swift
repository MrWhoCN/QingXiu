#if QXAI
import SwiftUI
import Core

/// AI 顾问：看照片给建议、生成天空和背景。默认关闭，开启前先说明会发出去什么
@MainActor @Observable final class AIDesk { static let shared = AIDesk(); private static let d = UserDefaults.standard
    struct Advice { var kind: AIKind, summary: String, tips: [Suggestion], near: Set<String> }
    struct Running { var id: UUID, title: String, paint: Bool, start = Date(), stop = Stop() }
    var on = d.bool(forKey: "ai.on") { didSet { Self.d.set(on, forKey: "ai.on"); if !on { running?.stop.stop() } } }
    var kind = AIKind(rawValue: d.string(forKey: "ai.kind") ?? "") ?? .chatgpt { didSet { Self.d.set(kind.rawValue, forKey: "ai.kind") } }
    var wish = ""
    var advice: [UUID: Advice] = [:]
    var failed: [UUID: String] = [:]
    var running: Running?
    var showAsk = false
    var showPaint = false
    var state: [AIKind: String] = [:]
    var made: [URL] = [] // 之前生成的图
    var scene = AIScene.sky
    var scenery = ""
    var showing = "" // 播放前后对比时，画面上方的提示
    @ObservationIgnored private var after: (() -> Void)?
    static let folder = Store.dir.appendingPathComponent("AI 生成")

    /// 没开启过就先问
    func need(_ go: @escaping () -> Void) { if on { go() } else { after = go; showAsk = true } }
    func answer(_ yes: Bool) { let g = after; after = nil; showAsk = false; if yes { on = true; Task { try? await Task.sleep(for: .milliseconds(350)); g?() } } } // 等上一个窗口收起来再开下一个
    func stop() { running?.stop.stop() }

    func look(_ m: AppModel) { need { [self] in
        guard running == nil, let en = m.engine, let id = m.cur, !m.edit.pending else { return }; let k = kind, now = m.edit, ph = en.photo, w = wish.trimmingCharacters(in: .whitespacesAndNewlines), help = Guide.text, r = Running(id: id, title: "\(k.rawValue) 正在看照片", paint: false)
        animate { running = r; failed[id] = nil }
        DispatchQueue.global(qos: .userInitiated).async { let o = Result { try AIBridge.advise(k, Engine(ph), now, wish: w, help: help) { r.stop.stopped } }
            Task { @MainActor in animate(Motion.smooth) { self.running = nil
                switch o { case .success(let a): self.advice[id] = Advice(kind: k, summary: a.summary, tips: a.tips, near: a.near); if m.cur != id { m.say("AI 已经看完“\(m.items.first { $0.id == id }?.name ?? "上一张")”，回到那张照片就能看到建议") }
                case .failure(let e): self.trouble(e, id, m) } } } } } }
    private func trouble(_ e: Error, _ id: UUID, _ m: AppModel) { if e as? AIError == .stopped { return }; failed[id] = e.localizedDescription; if m.cur != id || !m.panel { m.say(e.localizedDescription, "exclamationmark.triangle.fill") } }

    /// 采用时记下当时的数值，撤回就回到那时
    private func put(_ m: AppModel, _ id: UUID, _ list: [Int], _ title: String, on: Bool) { guard m.cur == id, var a = advice[id] else { return }
        if on { for i in list { a.tips[i].was = Dictionary(uniqueKeysWithValues: a.tips[i].set.keys.map { ($0, m.edit[$0]) }) }; advice[id] = a }
        m.canvas?.fadeNext = true; m.lastKey = ""; m.change("aitip", title) { e in for i in list { on ? a.tips[i].apply(&e) : a.tips[i].revert(&e) } }; Motion.tick() }
    func toggle(_ m: AppModel, _ id: UUID, _ i: Int) { guard let t = advice[id]?.tips[i] else { return }; let was = t.applied(m.edit); put(m, id, [i], (was ? "取消：" : "AI：") + t.title, on: !was); if !was, small(m, id, t.id) { m.canvas?.face(); m.say("已放大到脸部，这处变化要近看", "plus.magnifyingglass") } }
    /// 只动脸部、现在看着整张照片：要放大才看得清
    private func small(_ m: AppModel, _ id: UUID, _ tip: String) -> Bool { advice[id]?.near.contains(tip) == true && m.vp.zoom < 1.6 && m.canvas != nil }
    /// 先显示这条建议采用前的样子，再变成采用后
    func play(_ m: AppModel, _ id: UUID, _ i: Int) { guard m.cur == id, showing.isEmpty, let t = advice[id]?.tips[i], t.applied(m.edit) else { return }; let zoom = small(m, id, t.id), key = UUID(); showing = "调整前"
        Task { if zoom { m.canvas?.face(); try? await Task.sleep(for: .milliseconds(700)) }; guard m.cur == id, m.peek == nil else { animate { showing = "" }; return }
            var b = m.edit; t.revert(&b); m.canvas?.fadeNext = true; m.peek = (key, b); m.request(); try? await Task.sleep(for: .milliseconds(1500)); guard m.peek?.0 == key else { animate { showing = "" }; return }
            animate { showing = "调整后" }; m.canvas?.fadeNext = true; m.peek = nil; m.request(); try? await Task.sleep(for: .milliseconds(1500)); animate { showing = "" } } }
    /// “曝光 0.55 → 0.25”
    static func note(_ t: Suggestion, _ e: Edit) -> String { let on = t.applied(e); func f(_ p: P, _ v: Double) -> String { p == .exposure ? String(format: "%.2f", v) : String(format: "%.0f", v) }; return t.set.sorted { $0.key.spec.title < $1.key.spec.title }.map { "\($0.key.spec.title) \(f($0.key, on ? t.was[$0.key] ?? 0 : e[$0.key])) → \(f($0.key, $0.value))" }.joined(separator: "　") }
    func all(_ m: AppModel, _ id: UUID) { guard let t = advice[id]?.tips else { return }; let left = t.indices.filter { !t[$0].applied(m.edit) }; left.isEmpty ? put(m, id, Array(t.indices), "取消 AI 建议", on: false) : put(m, id, left, "采用 AI 建议", on: true) }

    func openPaint(_ m: AppModel) { need { [self] in scene = m.engine?.photo.an.hasPerson == true && !m.land ? .background : .sky; refresh(); showPaint = true } }
    func refresh() { let l = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: [.contentModificationDateKey], options: .skipsHiddenFiles)) ?? []; made = l.sorted { $0.lastPathComponent.suffix(20) > $1.lastPathComponent.suffix(20) } }
    func paint(_ m: AppModel) { guard running == nil, let en = m.engine, let id = m.cur, !m.edit.pending else { return }; let s = scene, w = scenery, now = m.edit, ph = en.photo, r = Running(id: id, title: "ChatGPT 正在画\(s.rawValue)", paint: true); animate { running = r; failed[id] = nil }
        DispatchQueue.global(qos: .userInitiated).async { let o = Result { try AIBridge.paint(s, Engine(ph), now, wish: w, to: AIDesk.folder) { r.stop.stopped } }
            Task { @MainActor in animate(Motion.smooth) { self.running = nil }; self.refresh()
                switch o { case .success(let u): if m.cur == id { self.use(u, s, m); m.say("已换上 AI 生成的\(s.rawValue)", "sparkles", undo: true) } else { m.say("AI \(s.rawValue)画好了，在“AI 生成”窗口的“之前生成的”里可以用上") }
                case .failure(let e): self.trouble(e, id, m); if e as? AIError != .stopped { m.say(e.localizedDescription, "exclamationmark.triangle.fill") } } } } }
    func use(_ u: URL, _ s: AIScene, _ m: AppModel) { m.lastKey = ""; m.change("bgi", "AI \(s.rawValue)") { $0.bgMode = s == .sky ? .sky : .image; $0.bgImage = u.path } }
    func check() { for k in AIKind.allCases { state[k] = "正在检查…"; DispatchQueue.global().async { let p = AIBridge.problem(k)?.localizedDescription ?? "已登录，可以使用"; Task { @MainActor in self.state[k] = p } } } }
}

/// engine 本身不会触发界面刷新，所以要靠 tipsReady 和 loading 判断照片是否载入完
extension AppModel { var aiReady: Bool { let t = tipsReady, l = loading; return t || (!l && engine != nil) } }
/// 面板里的 AI 顾问
struct AICard: View { let m: AppModel; @Bindable private var d = AIDesk.shared
    var body: some View { if let id = m.cur, m.loadError == nil { let a = d.advice[id], mine = d.running?.id == id && d.running?.paint == false
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) { Image(systemName: "bubble.left.and.text.bubble.right").foregroundStyle(accent); Text("AI 顾问").font(.system(size: 12, weight: .semibold)); Spacer()
                Menu { ForEach(AIKind.allCases, id: \.self) { k in Button((d.kind == k ? "✓ " : "") + k.rawValue) { d.kind = k } } } label: { HStack(spacing: 3) { Text(d.kind.rawValue); Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold)) }.font(.system(size: 11.5)).foregroundStyle(.secondary) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().disabled(d.running != nil).help("选择让哪个 AI 来看") }
            if let a, !mine { Text(a.summary).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if a.tips.isEmpty { Caption("不需要再调整。") }
                ForEach(Array(a.tips.enumerated()), id: \.element.id) { i, t in TipRow(m: m, t: t, act: { d.toggle(m, id, i) }, note: AIDesk.note(t, m.edit), look: { d.play(m, id, i) }) }
                if a.tips.count > 1 { Tile(title: a.tips.allSatisfy { $0.applied(m.edit) } ? "全部撤回" : "全部采用", icon: "checkmark.circle", h: 28) { animate { d.all(m, id) } } } }
            TextField("想要什么感觉？比如“清冷一点”，可不填", text: $d.wish).textFieldStyle(.plain).font(.system(size: 12)).padding(.horizontal, 9).frame(height: 28).background(fill(0.06), in: .rect(cornerRadius: 9, style: .continuous)).onSubmit { d.look(m) }
            if mine, let r = d.running { HStack(spacing: 8) { ProgressView().controlSize(.small); Clock(r: r); Spacer(); Button("停止") { d.stop() }.buttonStyle(.plain).foregroundStyle(accent) }.font(.system(size: 12)).frame(height: 30) }
            else { Tile(title: a == nil ? "让 \(d.kind.rawValue) 看看这张照片" : "再看一次", icon: "sparkles", h: 30) { d.look(m) }.disabled(d.running != nil || !m.aiReady).opacity(d.running != nil || !m.aiReady ? 0.5 : 1) }
            if let e = d.failed[id], !mine { HStack(alignment: .top, spacing: 6) { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.system(size: 11)); Caption(e).textSelection(.enabled) } }
            Text("会把缩小的照片发给 \(d.kind.company)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }.padding(11).background(fill(0.04), in: .rect(cornerRadius: 14, style: .continuous)) } }
}
struct Clock: View { let r: AIDesk.Running; var body: some View { TimelineView(.periodic(from: r.start, by: 1)) { t in Text("\(r.title)　\(max(0, Int(t.date.timeIntervalSince(r.start)))) 秒").monospacedDigit() } } }
/// 画面上方的进度
struct AIStatus: View { let m: AppModel; private let d = AIDesk.shared
    var body: some View { if !d.showing.isEmpty { Text(d.showing).font(.system(size: 12.5, weight: .semibold)).contentTransition(.opacity).padding(.horizontal, 16).frame(height: 32).glassCapsule().transition(.opacity) }
        if let r = d.running, r.paint || r.id != m.cur || !m.panel { HStack(spacing: 10) { ProgressView().controlSize(.small); Clock(r: r); Button("停止") { d.stop() }.buttonStyle(.plain).foregroundStyle(accent) }.font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 16).frame(height: 36).glassCapsule().transition(.scale(scale: 0.7).combined(with: .opacity)) } }
}
struct AISheets: ViewModifier { let m: AppModel; @Bindable private var d = AIDesk.shared
    func body(content: Content) -> some View { content.sheet(isPresented: $d.showAsk) { AskSheet() }.sheet(isPresented: $d.showPaint) { PaintSheet(m: m) } }
}
/// 第一次使用前的说明
struct AskSheet: View { private let d = AIDesk.shared
    static let facts: [(String, String, String)] = [("photo.badge.arrow.down", "只发缩小的照片", "长边不超过 1280 像素，不带位置、时间和相机信息。原片不会离开这台 Mac。"), ("person.fill.viewfinder", "看照片时，人脸也会发出去", "生成天空和背景时，会先把人物涂成灰色，头发边缘可能有少量残留。拍的是客户时，请先征得对方同意。"), ("person.badge.key", "用你自己的账号", "通过这台 Mac 上已登录的 Codex 或 Claude Code 发送，用的是你的套餐额度。轻修不接触密码。"), ("hand.raised", "点了才会发送", "平时修图、导出仍然只在本机进行。随时可以在设置里关闭。")]
    var body: some View { VStack(alignment: .leading, spacing: 18) {
        VStack(alignment: .leading, spacing: 5) { Text("开启 AI 顾问？").font(.title2.weight(.bold)); Text("照片会发给你选择的 AI：ChatGPT（OpenAI）或 Claude（Anthropic）。").font(.system(size: 13)).foregroundStyle(.secondary) }
        ForEach(Self.facts, id: \.1) { i, t, s in HStack(alignment: .top, spacing: 12) { Image(systemName: i).font(.system(size: 17)).foregroundStyle(accent).frame(width: 26); VStack(alignment: .leading, spacing: 2) { Text(t).font(.system(size: 13, weight: .semibold)); Text(s).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) } } }
        HStack { Spacer(); Button("暂不开启") { d.answer(false) }.keyboardShortcut(.cancelAction); Button("同意并开启") { d.answer(true) }.buttonStyle(.glassProminent) } }.padding(26).frame(width: 440).interactiveDismissDisabled() }
}
struct PaintSheet: View { let m: AppModel; @Bindable private var d = AIDesk.shared; @Environment(\.dismiss) private var dismiss
    static let ideas: [AIScene: [String]] = [.sky: ["晴天，淡淡的薄云", "雨后，云层有层次", "傍晚，柔和的暖色晚霞", "清晨，淡雾"], .background: ["虚化的绿色树林", "浅灰色影棚", "傍晚的海边", "安静的城市街道"]]
    var body: some View { let old = d.made.filter { $0.lastPathComponent.hasPrefix(d.scene.rawValue) }
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) { Text("AI 生成").font(.title2.weight(.bold)); Text("ChatGPT 会参考这张照片的光线和视角来画，人物和前景保留原片。").font(.system(size: 12.5)).foregroundStyle(.secondary) }
            Segments(items: [(AIScene.sky, "换天空", "cloud.sun"), (.background, "换人物背景", "person.and.background.dotted")], sel: d.scene) { d.scene = $0 }
            TextField("描述想要的\(d.scene.rawValue)，不填就由 AI 决定", text: $d.scenery, axis: .vertical).lineLimit(2...4).textFieldStyle(.plain).font(.system(size: 13)).padding(10).background(fill(0.06), in: .rect(cornerRadius: 10, style: .continuous))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) { ForEach(Self.ideas[d.scene]!, id: \.self) { t in Tile(title: t, on: d.scenery == t, h: 28) { d.scenery = t } } }
            if !old.isEmpty { Text("之前生成的").font(.system(size: 12, weight: .semibold)); ScrollView(.horizontal) { HStack(spacing: 8) { ForEach(old.prefix(20), id: \.self) { u in Button { d.use(u, d.scene, m); dismiss() } label: { MadeThumb(u: u) }.buttonStyle(Press()).help("点一下直接使用，不消耗额度").contextMenu { Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([u]) } } } } }.scrollIndicators(.never) }
            Caption("大约需要 1 分钟，消耗的额度比看照片多几倍。图片约 1500 像素宽，适合天空和虚化的背景，放很大看不如原片清晰。发布时请按平台要求标明用了 AI。")
            HStack { Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction); Button("开始生成") { d.paint(m); dismiss() }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(d.running != nil || !m.aiReady) }
        }.padding(24).frame(width: 460) }
}
struct MadeThumb: View { let u: URL; @State private var i: CGImage?
    var body: some View { ZStack { if let i { Image(decorative: i, scale: 1).resizable().scaledToFill() } else { Rectangle().fill(fill(0.07)) } }.frame(width: 108, height: 72).clipShape(.rect(cornerRadius: 9, style: .continuous)).task(id: u) { let u = u; i = await Task.detached { guard let s = CGImageSourceCreateWithURL(u as CFURL, nil) else { return nil }; return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 240] as CFDictionary) }.value } }
}
struct AISettings: View { @Bindable private var d = AIDesk.shared
    var body: some View { Section("AI 顾问") {
        Toggle("允许把照片发给 AI", isOn: $d.on); Text("开启后，点“让 AI 看看”会把缩小的照片（长边不超过 1280 像素，不含拍摄信息）发给 OpenAI 或 Anthropic。生成背景时会先把人物涂灰。关闭后不会发送任何内容。").font(.caption).foregroundStyle(.secondary)
        Picker("看照片用", selection: $d.kind) { ForEach(AIKind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented)
        ForEach(AIKind.allCases, id: \.self) { k in LabeledContent("\(k.rawValue)（\(k.client)）") { Text(d.state[k] ?? "—").multilineTextAlignment(.trailing).textSelection(.enabled) } }
        HStack { Button("重新检查") { d.check() }; Button("打开生成的图片") { try? FileManager.default.createDirectory(at: AIDesk.folder, withIntermediateDirectories: true); NSWorkspace.shared.open(AIDesk.folder) } } }.onAppear { if d.state.isEmpty { d.check() } } }
}
#endif
