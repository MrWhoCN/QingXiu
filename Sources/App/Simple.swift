import SwiftUI
import Core

/// 右侧调整面板：上面切换模式与搜索，下面是内容
struct Inspector: View { @Bindable var m: AppModel; @FocusState private var find: Bool; @Namespace private var ns; @State private var fade = 1.0
    var key: String { m.query.isEmpty ? (m.pro ? m.tab.rawValue : "simple") : "find" }
    var body: some View { VStack(spacing: 0) {
        VStack(spacing: 9) {
            Segments(items: [(false, "简洁", "wand.and.stars"), (true, "专业", "slider.horizontal.3")], sel: m.pro) { m.pro = $0; m.query = ""; if !$0 { m.scheduleLooks(now: true) } }
            HStack(spacing: 6) { Image(systemName: "magnifyingglass").font(.system(size: 11.5)).foregroundStyle(.secondary); TextField("搜索功能，比如“黑眼圈”", text: $m.query).textFieldStyle(.plain).font(.system(size: 12.5)).focused($find).onExitCommand { m.query = ""; find = false }; if !m.query.isEmpty { Button { m.query = ""; find = false } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }.buttonStyle(.plain).accessibilityLabel("清除搜索") } }.padding(.horizontal, 10).frame(height: 29).background(fill(0.06), in: .rect(cornerRadius: 10, style: .continuous))
            if m.query.isEmpty, m.pro { tabs; if m.showScope { ScopePanel(m: m).transition(.opacity.combined(with: .move(edge: .top))) } }
        }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
        ScrollView { VStack(spacing: 8) {
            if !m.query.isEmpty { SearchResults(m: m) } else if !m.pro { SimplePanel(m: m) } else {
                switch m.tab { case .preset: PresetPanel(m: m); case .light: LightPanel(m: m); case .portrait: PortraitPanel(m: m); case .scape: ScapePanel(m: m); case .color: ColorPanel(m: m); case .local: LocalPanel(m: m); case .background: BackgroundPanel(m: m); case .tools: ToolPanel(m: m) } }
        }.padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 14).id(key).transition(.identity).opacity(fade).offset(y: (1 - fade) * 6) }.scrollIndicators(.never).scrollEdgeEffectStyle(.soft, for: .all).animation(nil, value: key).onChange(of: key) { fade = 0; withAnimation(.easeOut(duration: 0.22)) { fade = 1 } } // 旧面板立即消失，新面板淡入，不重叠
       .disabled(m.item == nil || m.loadError != nil).opacity(m.loadError != nil ? 0.45 : 1)
    }.glassPanel(24).clipShape(.rect(cornerRadius: 24, style: .continuous)).onChange(of: m.focusSearch) { find = true }.onChange(of: m.tab) { if m.tab == .preset || m.tab == .light || m.tab == .scape { m.scheduleLooks(now: true) } } }
    /// 专业模式的分类
    var tabs: some View { HStack(spacing: 0) { ForEach(Tab.allCases) { t in let on = m.tab == t
        Button { m.show(t) } label: { VStack(spacing: 3) { Image(systemName: t.icon).font(.system(size: 14.5, weight: on ? .semibold : .regular)).frame(height: 17); Text(t.rawValue).font(.system(size: 10, weight: on ? .semibold : .regular)) }.foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary)).frame(maxWidth: .infinity).frame(height: 42).background { if on { RoundedRectangle(cornerRadius: 11, style: .continuous).fill(accent.opacity(0.15)).matchedGeometryEffect(id: "tab", in: ns) } }.contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityLabel(t.rawValue).accessibilityAddTraits(on ? .isSelected : []) } } }
}
struct SearchResults: View { let m: AppModel
    var body: some View { let h = Guide.search(m.query, m); if h.isEmpty { VStack(spacing: 8) { Image(systemName: "magnifyingglass").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary); Text("没有找到“\(m.query)”").font(.system(size: 13, weight: .medium)); Caption("换个说法试试，比如“瘦脸”“天空”“去痘”。").multilineTextAlignment(.center) }.padding(.top, 40).frame(maxWidth: .infinity) }
        ForEach(h) { x in if let p = x.p { VStack(alignment: .leading, spacing: 3) { HStack { Text(x.path).font(.system(size: 10.5)).foregroundStyle(.tertiary); Spacer(); Button("在面板中显示") { m.reveal(p) }.buttonStyle(.plain).font(.system(size: 10.5)).foregroundStyle(accent) }.padding(.horizontal, 3); PRow(m: m, p: p, caption: true) }.padding(9).background(fill(0.04), in: .rect(cornerRadius: 12)) }
            else { Button { x.act?() } label: { HStack(spacing: 10) { Image(systemName: x.icon).font(.system(size: 14)).foregroundStyle(accent).frame(width: 22); Text(x.title).font(.system(size: 13, weight: .medium)); Spacer(); Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary) }.padding(.horizontal, 11).frame(height: 38).background(fill(0.05), in: .rect(cornerRadius: 12)).contentShape(Rectangle()) }.buttonStyle(Press()) } } }
}

/// 简洁模式：从上到下四步走完
struct SimplePanel: View { let m: AppModel
    static let quick: [(String, String, [(P, String?)])] = [("画面", "sun.max", [(.exposure, "亮度"), (.temp, "冷暖"), (.contrast, "对比"), (.vibrance, "鲜艳")]), ("皮肤", "face.smiling", [(.smooth, "磨皮"), (.blemish, "祛痘祛斑"), (.whiten, "美白"), (.darkCircle, "黑眼圈")]), ("五官与身材", "person", [(.faceSlim, "瘦脸"), (.eyeSize, "大眼"), (.teethWhite, "白牙"), (.bodySlim, "瘦身")]), ("人物与背景", "person.and.background.dotted", [(.lightLift, "人物提亮"), (.bgBlur, "背景虚化")])]
    static let scape: [(String, String, [(P, String?)])] = [("通透与层次", "aqi.medium", [(.farClear, "通透"), (.relief, "层次"), (.nearPop, "前景清晰"), (.hazeTone, "远景冷暖")]), ("光影", "sun.max", [(.exposure, "亮度"), (.sun, "加阳光"), (.sunX, "光从哪边来"), (.focus, "突出主体")]), ("天空与植被", "cloud.sun", [(.skyDark, "天空压暗"), (.cloud, "云层立体"), (.greenVivid, "绿色鲜活"), (.greenTone, "绿色冷暖")]), ("颜色", "paintpalette", [(.temp, "冷暖"), (.vibrance, "鲜艳")])]
    var body: some View { let smart = AppModel.isOne(m.active), name = m.land ? "一键风景" : "一键精修"
        Segments(items: [(false, "人像", "person"), (true, "风景", "mountain.2")], sel: m.land, h: 22) { m.setLand($0) }.help("软件会自动识别，也可以手动切换")
        step(1, name, smart || m.edit.used(group: m.land ? .scape : .skin))
        HeroButton(title: smart ? "已处理" : name, icon: smart ? "checkmark" : m.land ? "mountain.2.fill" : "wand.and.stars", busy: m.busy.hasPrefix("正在分析") || (m.loading && smart)) { if smart { m.dropPreset() } else { m.oneTap() } }.help(smart ? "再点一下取消" : m.land ? "先还原颜色和通透，再顺着原有光线塑造明暗" : "先分析皮肤和光线，再决定磨皮、祛斑和补光的力度")
        if smart { StrengthRow(m: m) } else { Caption(m.land ? "自动去雾、还原颜色，再加上自然的光影层次。" : "自动分析皮肤和光线，磨皮、祛斑、补光一步完成。") }
        SegmenterNotice(m: m)
        if !m.tips.isEmpty { VStack(alignment: .leading, spacing: 7) { HStack(spacing: 6) { Image(systemName: "sparkles").foregroundStyle(accent); Text("针对这张照片的建议").font(.system(size: 12, weight: .semibold)) }; ForEach(m.tips) { TipRow(m: m, t: $0) } }.padding(11).background(accent.opacity(0.08), in: .rect(cornerRadius: 14, style: .continuous)).transition(.opacity.combined(with: .scale(scale: 0.97))) }
        else if m.loadError != nil { EmptyView() }
        else if !m.tipsReady, m.item != nil { VStack(alignment: .leading, spacing: 7) { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("正在看这张照片…").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary) }; ForEach(0..<3) { _ in HStack(spacing: 9) { Circle().fill(fill(0.07)).frame(width: 18, height: 18); VStack(alignment: .leading, spacing: 5) { Capsule().fill(fill(0.08)).frame(width: 84, height: 8); Capsule().fill(fill(0.05)).frame(width: 138, height: 7) }; Spacer() }.frame(height: 30) } }.padding(11).background(fill(0.04), in: .rect(cornerRadius: 14, style: .continuous)) } // 占位高度与建议卡片相当，加载完不会把下面的按钮推走
        else if m.item != nil { HStack(spacing: 7) { Image(systemName: "checkmark.seal").foregroundStyle(.green); Text("这张照片没有明显问题").font(.system(size: 12)).foregroundStyle(.secondary); Spacer() }.padding(11).background(fill(0.04), in: .rect(cornerRadius: 14, style: .continuous)) }
        #if QXAI
        AICard(m: m)
        #endif
        step(2, "选个风格", m.active != nil && !smart)
        LookGrid(m: m, groups: [m.land ? "风景" : "调色", "我的"], cols: 3, plain: true); if m.active != nil, !smart { StrengthRow(m: m) }
        step(3, "按需微调", false)
        ForEach(m.land ? Self.scape : Self.quick, id: \.0) { t, ic, ps in Card(m: m, title: t, icon: ic, on: ps.contains { m.edit[$0.0] != $0.0.spec.def }, reset: { m.change("resetq", "重置\(t)") { e in for (p, _) in ps { e[p] = p.spec.def } } }, open: ["画面", "皮肤", "通透与层次", "光影"].contains(t)) { ForEach(ps, id: \.0) { PRow(m: m, p: $0.0, name: $0.1) } } }
        HStack(spacing: 7) { Tile(title: "裁剪", icon: "crop.rotate", on: m.tool == .crop, h: 34) { m.tool = m.tool == .crop ? .none : .crop }; Tile(title: "消除", icon: "eraser", on: m.tool == .heal, h: 34) { m.tool = m.tool == .heal ? .none : .heal }; Menu { BgMenu(m: m) } label: { HStack(spacing: 5) { Image(systemName: "person.and.background.dotted").font(.system(size: 11)); Text("换背景") }.font(.system(size: 12)).frame(maxWidth: .infinity).frame(height: 34).background(m.edit.bgMode != .none ? AnyShapeStyle(accent) : AnyShapeStyle(fill(0.07)), in: .rect(cornerRadius: 9)).foregroundStyle(m.edit.bgMode != .none ? .white : .primary) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden) }
        if m.land { HStack(spacing: 7) { Tile(title: "白平衡", icon: "thermometer.medium", h: 34) { m.autoWhite() }.help("自动白平衡"); Tile(title: "去污点", icon: "circle.dotted", h: 34) { m.removeDust() }; Tile(title: "合成…", icon: "square.stack.3d.up", h: 34) { m.showMerge = true } } }
        NaturalRow(m: m)
        step(4, "导出成片", false)
        Button { m.showExport = true } label: { Label("导出…", systemImage: "square.and.arrow.up").font(.system(size: 13, weight: .medium)).frame(maxWidth: .infinity).frame(height: 26) }.buttonStyle(.glass).controlSize(.large).buttonBorderShape(.roundedRectangle(radius: 13))
        Button { animate(Motion.smooth) { m.pro = true } } label: { HStack(spacing: 4) { Text("需要曲线、HSL、局部蒙版？切换到专业模式"); Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)) }.font(.system(size: 11)).foregroundStyle(.secondary) }.buttonStyle(.plain).padding(.top, 4)
    }
    func step(_ n: Int, _ t: String, _ done: Bool) -> some View { HStack(spacing: 8) { ZStack { Circle().fill(done ? accent : fill(0.1)); if done { Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold)).foregroundStyle(.white).transition(.scale) } else { Text("\(n)").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary) } }.frame(width: 20, height: 20); Text(t).font(.system(size: 14, weight: .semibold)); Spacer() }.padding(.top, n == 1 ? 2 : 10).padding(.horizontal, 2).animation(Motion.bouncy, value: done) }
}
struct TipRow: View { let m: AppModel; let t: Suggestion; var act: (() -> Void)? = nil; var note = "", look: (() -> Void)? = nil
    var body: some View { let on = t.applied(m.edit); HStack(spacing: 9) { Image(systemName: t.icon).font(.system(size: 13)).foregroundStyle(.secondary).frame(width: 18); VStack(alignment: .leading, spacing: 1) { Text(t.title).font(.system(size: 12.5, weight: .medium)); Text(t.why).font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !note.isEmpty { Text(note).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(on ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary)).fixedSize(horizontal: false, vertical: true) }
            if on, let look { Button("看变化", action: look).buttonStyle(.plain).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(accent).help("先显示调整前，再变成调整后") } }; Spacer(minLength: 4)
        Button { animate { if let act { act() } else { m.toggle(t) } } } label: { HStack(spacing: 3) { if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).transition(.scale) }; Text(on ? "已处理" : t.action) }.font(.system(size: 11.5, weight: .semibold)).padding(.horizontal, 10).frame(height: 24).background(on ? AnyShapeStyle(accent) : AnyShapeStyle(fill(0.1)), in: .capsule).foregroundStyle(on ? .white : accent) }.buttonStyle(Press()).help(on ? "再点一下撤回" : t.why) } }
}
/// 应用预设后的整体强度
struct StrengthRow: View { let m: AppModel
    var body: some View { if let s = m.strength { VStack(alignment: .leading, spacing: 4) { Row(title: "整体强度", lo: 0, hi: 150, def: 100, value: (s.amt * 100).rounded(), hint: "一起加强或减弱刚才应用的效果") { m.setStrength($0 / 100) }; HStack { Caption(s.amt > 1.2 ? "力度偏重，注意看看是否自然。" : "觉得过了就往左收一点。"); Button("取消效果") { animate { m.dropPreset() } }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(accent).fixedSize() } }.transition(.opacity.combined(with: .move(edge: .top))) } }
}
struct NaturalRow: View { let m: AppModel
    var body: some View { VStack(alignment: .leading, spacing: 3) { Toggle(isOn: Binding(get: { m.edit.naturalOn }, set: { v in m.change("natural") { $0.natural = v ? nil : false } })) { HStack { Label("自然保护", systemImage: "leaf").font(.system(size: 12.5, weight: .medium)); Spacer() } }.toggleStyle(.switch).controlSize(.small); Text(m.edit.heavy.map { m.edit.naturalOn ? "“\($0.spec.title)”拉得较高，已自动收敛。" : "“\($0.spec.title)”偏重，容易看出修过。" } ?? "力度过高或叠加太多时自动收敛，避免一眼看出修过。").font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity) }.frame(maxWidth: .infinity, alignment: .leading).padding(11).background(fill(0.04), in: .rect(cornerRadius: 14, style: .continuous)) }
}
/// 预设小样：用当前照片实时生成；悬停时大图直接预览
struct LookGrid: View { let m: AppModel; let groups: [String]; var cols = 2; var plain = false
    var body: some View { let l = groups.flatMap { g in (Store.builtin + m.presets).filter { $0.group == g } }; LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: cols), spacing: 9) { if plain { PlainCell(m: m, h: 92) }; ForEach(l) { LookCell(m: m, p: $0, h: cols == 3 ? 92 : 128) } }.onDisappear { m.hoverLook(nil) } }
}
struct LookCell: View { let m: AppModel; let p: Preset; let h: Double; @State private var hover = false
    var body: some View { let on = m.active == p.id
        Button { on ? m.dropPreset() : m.apply(p) } label: { VStack(spacing: 5) {
            ZStack { if let i = m.looks[p.id] { Color.clear.overlay(Image(decorative: i, scale: 1).resizable().scaledToFill()).transition(.opacity) } else { Rectangle().fill(fill(0.07)); if m.item != nil, m.loadError == nil { ProgressView().controlSize(.mini) } } }.frame(maxWidth: .infinity).frame(height: h).clipShape(.rect(cornerRadius: 11, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(on ? accent : fill(hover ? 0.3 : 0.08), lineWidth: on ? 2.5 : 1)).overlay(alignment: .topTrailing) { if on { Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(.white, accent).padding(5).transition(.scale.combined(with: .opacity)) } }.shadow(color: .black.opacity(hover ? 0.2 : 0), radius: 6, y: 3)
            Text(p.name).font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1).foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.primary)) }.scaleEffect(hover && !Motion.reduced ? 1.025 : 1).contentShape(Rectangle())
        }.buttonStyle(Press()).onHover { x in animate(Motion.snappy) { hover = x }; m.hoverLook(x ? p : nil) }.animation(Motion.snappy, value: on).accessibilityLabel(p.name).accessibilityAddTraits(on ? .isSelected : []).help(on ? "再点一下取消" : "悬停预览，点按应用").contextMenu { if !p.builtin { Button("删除预设", role: .destructive) { m.deletePreset(p) } } } }
}
/// 第一格“原色”：不加风格
struct PlainCell: View { let m: AppModel; let h: Double
    var body: some View { let on = m.active == nil || AppModel.isOne(m.active), t = m.cur.flatMap { m.thumbs[$0] }
        Button { m.plainLook() } label: { VStack(spacing: 5) { ZStack { if let t, on { Color.clear.overlay(Image(decorative: t, scale: 1).resizable().scaledToFill()) } else { Rectangle().fill(fill(0.07)); Image(systemName: "circle.slash").font(.system(size: 20, weight: .light)).foregroundStyle(.secondary) } }.frame(maxWidth: .infinity).frame(height: h).clipShape(.rect(cornerRadius: 11, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(on ? accent : fill(0.08), lineWidth: on ? 2.5 : 1)); Text("原色").font(.system(size: 11.5, weight: on ? .semibold : .regular)).foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.primary)) }.contentShape(Rectangle()) }.buttonStyle(Press()).help("不加风格，保留照片本来的颜色").accessibilityLabel("原色").accessibilityAddTraits(on ? .isSelected : []) }
}
struct BgMenu: View { let m: AppModel
    @ViewBuilder var ai: some View {
        #if QXAI
        Button("AI 生成天空或背景…") { AIDesk.shared.openPaint(m) }
        #endif
    }
    var body: some View { Section("证件照底色") { ForEach([("蓝底", UInt32(0x438EDB)), ("白底", 0xFFFFFF), ("红底", 0xD9001B)], id: \.0) { n, c in Button(n) { m.change("bgc", "换成\(n)") { $0.bgMode = .color; $0.bgColor = RGB(hex: c) } } } }; Button("透明（抠图）") { m.cutout() }; Button("换成图片…") { m.pickBg(.image) }; Button("只换天空…") { m.pickBg(.sky) }; ai; if m.edit.bgMode != .none { Divider(); Button("还原背景") { m.change("bg0", "还原背景") { $0.bgMode = .none } } } }
}
struct SegmenterNotice: View { let m: AppModel
    var body: some View { switch m.segState {
        case .missing, .downloading, .failed: VStack(alignment: .leading, spacing: 7) { Caption("安装 AI 识别模型后，头发、皮肤和衣服的边界会准确很多，修图更自然。模型由苹果提供，约 60 MB，照片只在本机处理。")
            if m.segState == .downloading { HStack(spacing: 6) { ProgressView().controlSize(.small); Text("正在下载…").font(.caption) } } else { Button("下载 AI 识别模型") { m.downloadSegmenter() }.controlSize(.small) } }.padding(11).frame(maxWidth: .infinity, alignment: .leading).background(.orange.opacity(0.1), in: .rect(cornerRadius: 12))
        default: EmptyView() } }
}
