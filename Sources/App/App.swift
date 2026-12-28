import SwiftUI
import Core

@main struct QingXiuApp: App {
    @State private var m: AppModel; @NSApplicationDelegateAdaptor(Del.self) var del; @AppStorage("look") private var look = "auto"
    init() { GPU.setup; let a = AppModel(); _m = State(initialValue: a); Del.m = a; DispatchQueue.global(qos: .userInitiated).async { Kernels.warmUp() } }
    var body: some Scene {
        Window("轻修", id: "main") { Root(m: m).frame(minWidth: 1060, minHeight: 680).preferredColorScheme(look == "dark" ? .dark : look == "light" ? .light : nil) }.defaultSize(width: 1440, height: 900).windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) { Button("导入照片…") { m.importPanel() }.keyboardShortcut("o"); Button("导出…") { m.showExport = true }.keyboardShortcut("e").disabled(m.items.isEmpty) }
            CommandGroup(replacing: .undoRedo) { Button("撤销") { Typing.on { $0.undoManager?.undo() } ?? (Typing.sheet ? () : m.undoOne()) }.keyboardShortcut("z"); Button("重做") { Typing.on { $0.undoManager?.redo() } ?? (Typing.sheet ? () : m.redoOne()) }.keyboardShortcut("z", modifiers: [.command, .shift]); Button("历史记录") { m.showHistory.toggle() }.keyboardShortcut("y") }
            CommandGroup(after: .textEditing) { Button("搜索功能") { animate { m.panel = true }; m.focusSearch += 1 }.keyboardShortcut("f") }
            CommandMenu("照片") {
                Button("上一张") { Typing.on { $0.moveToBeginningOfLine(nil) } ?? m.step(-1) }.keyboardShortcut(.leftArrow, modifiers: .command); Button("下一张") { Typing.on { $0.moveToEndOfLine(nil) } ?? m.step(1) }.keyboardShortcut(.rightArrow, modifiers: .command); Divider()
                Button(m.land ? "一键风景" : "一键精修") { m.oneTap() }.keyboardShortcut(.return, modifiers: .command); Button("自动影调") { m.autoTone() }.keyboardShortcut("u"); Button("自动白平衡") { m.autoWhite() }.keyboardShortcut("u", modifiers: [.command, .shift]); Button("去除污点") { m.removeDust() }; Button("多张合成…") { m.showMerge = true }.keyboardShortcut("m", modifiers: [.command, .shift]); Divider()
                Button("复制修图参数") { m.clip = m.edit; m.say("已复制修图参数", "doc.on.doc.fill") }.keyboardShortcut("c", modifiers: [.command, .shift]); Button("粘贴修图参数") { m.paste() }.keyboardShortcut("v", modifiers: [.command, .shift]).disabled(m.clip == nil); Button("同步到选中照片…") { m.showSync = true }.keyboardShortcut("s", modifiers: [.command, .shift]); Button("保存为新版本") { m.addVersion() }.keyboardShortcut("s", modifiers: [.command, .option]); Divider()
                Button("标记为选中") { m.flag(.pick) }.keyboardShortcut("p", modifiers: .command); Button("标记为排除") { m.flag(.reject) }.keyboardShortcut("x", modifiers: [.command, .option]); ForEach(1..<6) { n in Button("\(n) 星") { m.rate(n) }.keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command) }; Divider()
                Button("恢复原图") { if !Typing.sheet { m.resetAll() } }.keyboardShortcut("r", modifiers: [.command, .shift]); Button("从图库移除") { Typing.on { $0.deleteToBeginningOfLine(nil) } ?? (Typing.sheet ? () : m.removeSelected()) }.keyboardShortcut(.delete, modifiers: .command) }
            CommandMenu("画面") { Button("适合窗口") { m.canvas?.fit() }.keyboardShortcut("0"); Button("实际像素") { if let c = m.canvas { c.actual(CGPoint(x: m.vp.free.midX, y: m.vp.free.midY)) } }.keyboardShortcut("1", modifiers: [.command, .option]); Button("放大") { m.canvas?.step(1.5) }.keyboardShortcut("="); Button("缩小") { m.canvas?.step(1 / 1.5) }.keyboardShortcut("-"); Button("放大到脸部") { m.canvas?.face() }.keyboardShortcut("3", modifiers: [.command, .option]); Divider()
                Button("左右对比") { m.toggleSplit() }.keyboardShortcut("d"); Button("显示溢出提示") { let v = !(m.clipHi && m.clipLo); m.clipHi = v; m.clipLo = v }.keyboardShortcut("j"); Divider()
                Button(m.pro ? "切换到简洁模式" : "切换到专业模式") { animate(Motion.smooth) { m.pro.toggle() } }.keyboardShortcut("m", modifiers: [.command, .option]); Button(m.panel ? "隐藏调整面板" : "显示调整面板") { animate(Motion.smooth) { m.panel.toggle() } }.keyboardShortcut("i", modifiers: [.command, .option]); Button(m.strip ? "隐藏照片栏" : "显示照片栏") { animate(Motion.smooth) { m.strip.toggle() } }.keyboardShortcut("b", modifiers: [.command, .option]); Button("网格浏览") { animate(Motion.smooth) { m.grid.toggle() } }.keyboardShortcut("g"); Divider(); ForEach(ScopeData.Kind.allCases, id: \.self) { k in Button("示波器：" + k.rawValue) { m.scopeKind = k; m.showScope = true } } }
            CommandGroup(replacing: .help) { Button("快捷键与手势") { m.showKeys = true }.keyboardShortcut("/"); Button("欢迎使用轻修") { m.showWelcome = true } }
        }
        Settings { SettingsView(m: m) }
    }
}
/// 光标在输入框里时，⌘Z、⌘⌫、⌘← 应该改文字，而不是撤销修图、移除照片
@MainActor enum Typing {
    static var window: NSWindow? {
        #if QXTEST
        return NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.canBecomeKey } // 锁屏时没有焦点窗口，自测用可见的窗口代替
        #else
        return NSApp.keyWindow
        #endif
    }
    static func on(_ f: (NSTextView) -> Void) -> Void? { guard let t = window?.firstResponder as? NSTextView else { return nil }; f(t); return () }
    /// 正开着导出、合成等对话框
    static var sheet: Bool { NSApp.keyWindow?.sheetParent != nil }
}
final class Del: NSObject, NSApplicationDelegate { nonisolated(unsafe) static var m: AppModel?
    func applicationDidFinishLaunching(_ n: Notification) { NSApp.setActivationPolicy(.regular); NSApp.activate(); MainActor.assumeIsolated { single() }
        #if QXTEST
        Task { @MainActor in if let m = Del.m { await SelfTest.run(m) } }
        #endif
    }
    /// 两个副本共用一个图库，同时打开会互相覆盖修图记录
    @MainActor func single() {
        let env = ProcessInfo.processInfo.environment; if env["QX_HOME"] != nil, env["QX_GUARD"] == nil { return }
        let me = NSRunningApplication.current, others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "").filter { $0.processIdentifier != me.processIdentifier }; guard !others.isEmpty else { return }
        let a = NSAlert(); a.messageText = "另一个轻修正在运行"; a.informativeText = "两个窗口共用同一个图库，同时使用会互相覆盖修图记录。要关闭另一个，继续使用这个版本吗？修图记录会先自动保存。"; a.addButton(withTitle: "关闭另一个并继续"); a.addButton(withTitle: "退出")
        guard env["QX_GUARD"] == "yes" || a.runModal() == .alertFirstButtonReturn else { NSApp.terminate(nil); return }; others.forEach { $0.terminate() }; let end = Date().addingTimeInterval(6); while others.contains(where: { !$0.isTerminated }), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
        if others.contains(where: { !$0.isTerminated }) { let b = NSAlert(); b.messageText = "另一个轻修没有关闭"; b.informativeText = "请手动退出它，再重新打开这个版本。"; b.runModal(); NSApp.terminate(nil); return }; Del.m?.reload() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { MainActor.assumeIsolated { Del.m?.job.isEmpty ?? true } } // 关掉窗口时还在导出就继续做完
    func applicationShouldTerminate(_ s: NSApplication) -> NSApplication.TerminateReply { MainActor.assumeIsolated { guard let j = Del.m?.job, !j.isEmpty, j != "导入" else { return .terminateNow }
        let a = NSAlert(); a.messageText = "正在\(j)，还没有完成"; a.informativeText = "现在退出，没做完的部分会丢掉。已经导出的照片不受影响。"; a.addButton(withTitle: "继续等待"); a.addButton(withTitle: "仍然退出"); return a.runModal() == .alertFirstButtonReturn ? .terminateCancel : .terminateNow } }
    func applicationDidBecomeActive(_ n: Notification) { MainActor.assumeIsolated { if Del.m?.unreadable.isEmpty == false { Del.m?.unreadable = [] } } } // 可能刚接上硬盘，重新读一次缩略图
    func applicationWillTerminate(_ n: Notification) {
        #if QXAI
        AIBridge.quit()
        #endif
        MainActor.assumeIsolated { Del.m?.saveNow(wait: true) } }
    func application(_ a: NSApplication, open u: [URL]) { MainActor.assumeIsolated { Del.m?.add(u) } }
}

struct Root: View { @Bindable var m: AppModel; @State private var drop = false
    var body: some View {
        ZStack {
            CanvasHost(m: m).ignoresSafeArea(); Overlays(m: m).ignoresSafeArea()
            if m.items.isEmpty { EmptyLibrary(m: m, hot: drop).transition(.opacity) } else if m.grid { GridView(m: m).transition(.opacity.combined(with: .scale(scale: 0.98))) }
            if let e = m.loadError, !m.grid { LoadError(m: m, why: e).transition(.opacity) }
            Floating(m: m)
            if drop, !m.items.isEmpty { RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(accent, style: StrokeStyle(lineWidth: 3, dash: [10, 7])).padding(14).ignoresSafeArea().overlay(Label("松开即可导入", systemImage: "arrow.down.circle.fill").font(.title3.weight(.semibold)).padding(.horizontal, 22).padding(.vertical, 14).glassCapsule()).allowsHitTesting(false).transition(.opacity) }
        }
        .toolbar { TopTools(m: m) }.toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .navigationTitle(m.item?.name ?? "轻修").navigationSubtitle(m.item.map(Self.info) ?? "")
        .dropDestination(for: URL.self) { u, _ in m.add(u); return true } isTargeted: { h in animate(Motion.snappy) { drop = h } }
        .sheet(isPresented: $m.showExport) { ExportSheet(m: m) }.sheet(isPresented: $m.showSync) { SyncSheet(m: m) }.sheet(isPresented: $m.showWelcome) { WelcomeSheet(m: m) }.sheet(isPresented: $m.showMerge) { MergeSheet(m: m) }.sheet(isPresented: $m.showKeys) { KeysSheet() }
        #if QXAI
        .modifier(AISheets(m: m))
        #endif
        .onAppear { m.layout() }.onChange(of: m.items.isEmpty) { m.layout() }
    }
    static func info(_ i: Item) -> String { let t = i.meta; return [t.camera.replacingOccurrences(of: "Canon ", with: ""), t.focal > 0 ? "\(Int(t.focal))mm" : "", t.aperture > 0 ? "f/\(String(format: "%g", t.aperture))" : "", t.shutter > 0 ? (t.shutter < 1 ? "1/\(Int((1 / t.shutter).rounded()))s" : "\(t.shutter)s") : "", t.iso > 0 ? "ISO \(t.iso)" : ""].filter { !$0.isEmpty }.joined(separator: "　") }
}
/// 照片打不开时，说明原因和下一步
struct LoadError: View { let m: AppModel; let why: String
    var body: some View { VStack(spacing: 12) { Image(systemName: "photo.badge.exclamationmark").font(.system(size: 44, weight: .light)).foregroundStyle(.secondary); Text("无法打开“\(m.item?.name ?? "")”").font(.system(size: 19, weight: .semibold)); Text(why).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        HStack(spacing: 10) { Button("重试") { if let c = m.cur { m.select(c) } }.buttonStyle(.glassProminent); Button("在访达中显示") { if let u = m.item?.url { NSWorkspace.shared.activateFileViewerSelecting([u]) } }.buttonStyle(.glass); Button("从图库移除") { m.removeSelected() }.buttonStyle(.glass) }.padding(.top, 4) }.padding(.trailing, m.panel ? 336 : 0).padding(.bottom, 110) }
}
/// 系统工具栏：左边管照片，右边管修图
struct TopTools: ToolbarContent { let m: AppModel
    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button { m.importPanel() } label: { Label("导入", systemImage: "plus") }.help("导入照片或文件夹 ⌘O")
            Button { m.cull() } label: { Label("AI 选片", systemImage: "sparkle.magnifyingglass") }.disabled(m.items.isEmpty || !m.job.isEmpty).help("找出闭眼、模糊的照片，并在相似照片里挑出最好的一张")
            Menu { Button("监看文件夹（EOS Utility 等）…") { if let u = folder("选择相机软件保存照片的文件夹") { m.watch(u) } }; Button("USB 直连相机…") { if let u = folder("照片将保存到这个文件夹") { m.watch(u); m.tether.start(u) } }
                Menu("新照片自动套用") { Button((m.hotPreset == nil ? "✓ " : "") + "不套用") { m.hotPreset = nil }; ForEach(Store.builtin + m.presets) { p in Button((m.hotPreset == p.id ? "✓ " : "") + p.name) { m.hotPreset = p.id } } }
                if m.hotFolder != nil { Divider(); Button("停止联机") { m.tether.stop(); m.watch(nil) } } } label: { Label(m.hotFolder == nil ? "联机拍摄" : "联机中", systemImage: m.hotFolder == nil ? "camera" : "camera.fill") }.help("边拍边修：相机拍下的照片自动进来")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { m.undoOne() } label: { Label("撤销", systemImage: "arrow.uturn.backward") }.disabled(!m.canUndo).help("撤销 ⌘Z"); Button { m.redoOne() } label: { Label("重做", systemImage: "arrow.uturn.forward") }.disabled(!m.canRedo).help("重做 ⇧⌘Z")
            Button { m.showHistory.toggle() } label: { Label("历史记录", systemImage: "clock.arrow.circlepath") }.disabled(m.item == nil).help("查看每一步操作，保存不同版本 ⌘Y").popover(isPresented: Binding(get: { m.showHistory }, set: { m.showHistory = $0 }), arrowEdge: .bottom) { HistoryPanel(m: m) }
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItemGroup(placement: .primaryAction) {
            Button { animate(Motion.smooth) { m.panel.toggle() } } label: { Label("调整面板", systemImage: "sidebar.trailing") }.help("显示或隐藏调整面板 ⌥⌘I")
        }
        ToolbarSpacer(.fixed, placement: .primaryAction)
        ToolbarItem(placement: .primaryAction) { Button { m.showExport = true } label: { Label("导出", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon) }.buttonStyle(.glassProminent).disabled(m.items.isEmpty).help("导出成片 ⌘E") }
    }
}
/// 浮在照片上的所有控件
struct Floating: View { @Bindable var m: AppModel
    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(spacing: 10) {
                VStack(spacing: 8) { if let h = m.tool.hud { ToolHUD(m: m, icon: h.0, name: h.1, hint: h.2).transition(.move(edge: .top).combined(with: .opacity)) }; Status(m: m) }.frame(maxWidth: .infinity).padding(.top, 4)
                Spacer(minLength: 0)
                if !m.items.isEmpty { if !m.grid, m.loadError == nil { ViewBar(m: m).transition(.opacity) }; if m.strip { Strip(m: m).transition(.move(edge: .bottom).combined(with: .opacity)) } }
            }.padding(.trailing, m.panel && !m.items.isEmpty ? 336 : 0).padding(.horizontal, 12).padding(.bottom, 12)
            if m.panel, !m.items.isEmpty { Inspector(m: m).frame(width: 324).padding(.trailing, 12).padding(.bottom, 12).transition(.move(edge: .trailing).combined(with: .opacity)) }
        }.animation(Motion.smooth, value: m.tool).animation(Motion.smooth, value: m.items.isEmpty)
    }
}
/// 顶部状态：进度与提示，像灵动岛一样伸缩
struct Status: View { let m: AppModel
    var body: some View { VStack(spacing: 8) {
        if !m.job.isEmpty { HStack(spacing: 10) { if let p = m.progress { ProgressView(value: p).progressViewStyle(.circular).controlSize(.small) } else { ProgressView().controlSize(.small) }; Text(m.job + (m.progress.map { "　\(Int($0 * 100))%" } ?? "…")).font(.system(size: 12.5, weight: .medium)).monospacedDigit().contentTransition(.numericText()); if ["导出", "导入", "AI 选片"].contains(m.job) { Button("停止") { m.stopJob() }.buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 12.5)) } }.padding(.horizontal, 16).frame(height: 36).glassCapsule().transition(.scale(scale: 0.7).combined(with: .opacity)) }
        if !m.busy.isEmpty { HStack(spacing: 9) { ProgressView().controlSize(.small); Text(m.busy + "…").font(.system(size: 12.5, weight: .medium)) }.padding(.horizontal, 16).frame(height: 36).glassCapsule().transition(.scale(scale: 0.7).combined(with: .opacity)) }
        #if QXAI
        AIStatus(m: m)
        #endif
        if m.loading, m.busy.isEmpty { HStack(spacing: 9) { ProgressView().controlSize(.small); Text("正在打开照片…").font(.system(size: 12.5, weight: .medium)) }.padding(.horizontal, 16).frame(height: 36).glassCapsule().transition(.scale(scale: 0.7).combined(with: .opacity)) }
        if let p = m.peek, let n = (Store.builtin + m.presets).first(where: { $0.id == p.0 })?.name { Text("预览：\(n)").font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 16).frame(height: 32).glassCapsule().transition(.opacity) }
        if let t = m.toast { HStack(spacing: 8) { Image(systemName: t.icon).foregroundStyle(t.icon.hasPrefix("excl") ? .orange : accent); Text(t.text).lineLimit(2); if t.undo { Button("撤销") { m.toastUndo() }.buttonStyle(.plain).foregroundStyle(accent).fontWeight(.semibold) } }.font(.system(size: 12.5)).padding(.horizontal, 16).padding(.vertical, 9).glassCapsule().transition(.scale(scale: 0.75, anchor: .top).combined(with: .opacity)).id(t.id) }
    }.animation(Motion.bouncy, value: m.busy.isEmpty).animation(Motion.bouncy, value: m.job.isEmpty).animation(Motion.bouncy, value: m.loading).animation(Motion.snappy, value: m.peek?.0) }
}
/// 工具启用时的提示条：说明怎么用、调画笔大小、退出
struct ToolHUD: View { @Bindable var m: AppModel; let icon: String, name: String, hint: String
    var brush: Bool { [.heal, .liquify, .brush].contains(m.tool) }
    var body: some View { HStack(spacing: 12) {
        Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(accent).symbolEffect(.pulse, options: .repeat(2), value: m.tool)
        VStack(alignment: .leading, spacing: 1) { Text(name).font(.system(size: 12.5, weight: .semibold)); Text(hint).font(.system(size: 11)).foregroundStyle(.secondary) }
        if brush { Divider().frame(height: 22); Image(systemName: "circle.fill").font(.system(size: 5)).foregroundStyle(.secondary); Slider(value: Binding(get: { sqrt(m.brush / 0.15) }, set: { m.brush = max(0.002, $0 * $0 * 0.15) })).frame(width: 110).controlSize(.small).help("画笔大小"); Image(systemName: "circle.fill").font(.system(size: 13)).foregroundStyle(.secondary) }
        if m.tool == .liquify { Picker("", selection: $m.liquifyMode) { Text("推").tag(LiquifyStroke.Mode.push); Text("缩").tag(LiquifyStroke.Mode.shrink); Text("胀").tag(LiquifyStroke.Mode.bloat) }.pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small) }
        if m.tool == .brush { Toggle("擦除", isOn: $m.brushErase).toggleStyle(.button).controlSize(.small) }
        if m.tool == .crop { Divider().frame(height: 22); Button { m.level() } label: { Label("自动拉直", systemImage: "level") }.controlSize(.small).help("按画面里的直线扶正") }
        Button("完成") { animate { m.tool = .none } }.buttonStyle(.glassProminent).controlSize(.small).keyboardShortcut(.defaultAction).help("按 Esc 也可以退出")
    }.padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 8).glassPanel(20).fixedSize() }
}
/// 画面控制：对比、缩放、看脸
struct ViewBar: View { @Bindable var m: AppModel; @State private var held = false
    var pct: Int { Int((m.vp.fit * m.vp.zoom * m.vp.backing * 100).rounded()) }
    var body: some View { HStack(spacing: 2) {
        HStack(spacing: 5) { Image(systemName: held ? "eye.fill" : "eye"); Text("按住看原图") }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 11).frame(height: 28).background(held ? AnyShapeStyle(accent) : AnyShapeStyle(.clear), in: .capsule).foregroundStyle(held ? .white : .primary).contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in if !held { animate { held = true }; m.compare = true; m.request() } }.onEnded { _ in animate { held = false }; m.compare = false; m.request() }).help("按住看原图，快捷键 \\").accessibilityLabel("按住看原图")
        item("rectangle.split.2x1", "左右对比", m.split) { m.toggleSplit() }
        Divider().frame(height: 18).padding(.horizontal, 5)
        item("minus.magnifyingglass", "缩小", false) { m.canvas?.step(1 / 1.5) }
        Menu { Button("适合窗口") { m.canvas?.fit() }; ForEach([50, 100, 200], id: \.self) { p in Button("\(p)%") { if let c = m.canvas { let q = CGPoint(x: m.vp.free.midX, y: m.vp.free.midY); c.glideZoom(Double(p) / 100 / (m.vp.fit * m.vp.backing), at: m.vp.norm(q), to: q) } } } } label: { Text(m.vp.image.width > 1 ? "\(pct)%" : "—").lineLimit(1).font(.system(size: 12, weight: .medium)).monospacedDigit() }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 46).help("显示比例")
        item("plus.magnifyingglass", "放大", false) { m.canvas?.step(1.5) }
        item("arrow.up.left.and.arrow.down.right", "适合窗口", false) { m.canvas?.fit() }
        if m.faceCount > 0 { item("face.smiling", "放大到脸部，检查细节", m.vp.zoom > 1.6) { m.canvas?.face() } }
        if m.clipHi || m.clipLo { Divider().frame(height: 18).padding(.horizontal, 5); item("exclamationmark.triangle.fill", "关闭溢出提示", true) { m.clipHi = false; m.clipLo = false } }
    }.padding(4).glassCapsule().onChange(of: m.compare) { if !m.compare { held = false } } }
    func item(_ i: String, _ t: String, _ on: Bool, _ act: @escaping () -> Void) -> some View { Button(action: act) { Image(systemName: i).font(.system(size: 12.5, weight: .medium)).frame(width: 30, height: 28).background(on ? AnyShapeStyle(accent) : AnyShapeStyle(.clear), in: .capsule).foregroundStyle(on ? .white : .primary).contentShape(Rectangle()) }.buttonStyle(Press()).help(t).accessibilityLabel(t).animation(Motion.snappy, value: on) }
}
@MainActor func folder(_ msg: String, key: String = "", prompt: String = "选择") -> URL? { let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true; p.message = msg; p.prompt = prompt
    if !key.isEmpty, let d = UserDefaults.standard.string(forKey: key), FileManager.default.fileExists(atPath: d) { p.directoryURL = URL(fileURLWithPath: d) }
    guard p.runModal() == .OK, let u = p.url else { return nil }; if !key.isEmpty { UserDefaults.standard.set(u.path, forKey: key) }; return u }
