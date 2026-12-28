import SwiftUI
import Core
import UniformTypeIdentifiers

struct PresetPanel: View { let m: AppModel; @State private var name = ""; @State private var parts: Set<Edit.Part> = [.portrait, .tone, .color]
    var body: some View { let smart = AppModel.isOne(m.active)
        HeroButton(title: smart ? "已处理" : m.land ? "一键风景" : "一键精修", icon: smart ? "checkmark" : "wand.and.stars", busy: m.busy.hasPrefix("正在分析")) { if smart { m.dropPreset() } else { m.oneTap() } }.help("先分析这张脸的皮肤和光线，再决定磨皮、祛斑和补光的力度；已经调过的曝光和颜色会保留")
        StrengthRow(m: m); SegmenterNotice(m: m)
        #if QXAI
        AICard(m: m)
        #endif
        ForEach(m.land ? ["风景", "调色", "我的"] : ["精修", "调色", "打光", "我的"], id: \.self) { g in if (Store.builtin + m.presets).contains(where: { $0.group == g }) { Card(m: m, title: g + (g == "我的" ? "预设" : ""), open: g != "打光") { LookGrid(m: m, groups: [g], cols: 2) } } }
        Card(m: m, title: "存为预设", icon: "plus.square") { TextField("预设名称", text: $name).textFieldStyle(.roundedBorder); PartPicker(parts: $parts); Button("保存当前效果") { m.addPreset(name.trimmingCharacters(in: .whitespaces), parts); m.say("已保存预设“\(name)”", "checkmark.circle.fill"); name = "" }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || parts.isEmpty) }
        NaturalRow(m: m); Caption("悬停可以预览，点按应用，再点一下取消。选中多张照片时，会同时作用于全部选中的照片。").padding(.horizontal, 4)
    } }
struct PartPicker: View { @Binding var parts: Set<Edit.Part>
    var body: some View { VStack(alignment: .leading, spacing: 4) { ForEach(Edit.Part.allCases, id: \.self) { p in Toggle(p.title, isOn: Binding(get: { parts.contains(p) }, set: { if $0 { parts.insert(p) } else { parts.remove(p) } })).font(.system(size: 12)) } }.frame(maxWidth: .infinity, alignment: .leading) } }
struct LightPanel: View { let m: AppModel
    var body: some View {
        HeroButton(title: "一键 AI 打光", icon: "lightbulb.max.fill", busy: false) { m.light(.auto) }
        Caption("识别头部朝向和现场光线方向，顺着原有光线补光，不改变皮肤纹理。").padding(.horizontal, 4)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) { ForEach(LightStyle.allCases.filter { $0 != .auto }) { s in Tile(title: s.title, on: m.edit.lightStyle == s) { m.light(s) } } }
        Card(m: m, title: "光源", icon: "sun.max", on: m.edit.used(group: .light), reset: { m.change("lightR", "重置打光") { $0.reset(group: .light); $0.lightStyle = nil } }, open: true) { LightPad(m: m); Caption("拖动太阳改变光从哪边来。"); ForEach(Spec.keys(.light), id: \.self) { PRow(m: m, p: $0) } }
    } }
/// 拖动太阳决定光源方向
struct LightPad: View { let m: AppModel
    var body: some View { GeometryReader { g in let W = g.size.width, H = g.size.height, r = min(W, H) / 2 - 6, c = CGPoint(x: W / 2, y: H / 2), x = m.edit[.lightX] / 100, y = m.edit[.lightY] / 100, amt = max(0.25, m.edit[.lightAmt] / 100)
        ZStack { Circle().fill(RadialGradient(colors: [Color(white: 0.55 + 0.42 * amt), Color(white: 0.42), Color(white: 0.16)], center: UnitPoint(x: 0.5 + x * 0.36, y: 0.5 - y * 0.36), startRadius: 2, endRadius: r * 1.5)).frame(width: r * 1.45, height: r * 1.45).shadow(color: .black.opacity(0.3), radius: 8, x: -x * 6, y: y * 6 + 3)
            Circle().strokeBorder(fill(0.16), style: StrokeStyle(lineWidth: 1, dash: [3, 4])).frame(width: 2 * r, height: 2 * r)
            Image(systemName: "sun.max.fill").font(.system(size: 20)).foregroundStyle(.white, .yellow).shadow(color: .yellow.opacity(0.8), radius: 8).position(x: c.x + x * r, y: c.y - y * r).animation(Motion.snappy, value: m.edit.lightStyle) }
        .frame(width: W, height: H).contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { d in var a = (d.location.x - c.x) / r, b = -(d.location.y - c.y) / r; let l = hypot(a, b); if l > 1 { a /= l; b /= l }; m.change("lightpad", "光源方向") { $0[.lightX] = (a * 100).rounded(); $0[.lightY] = (b * 100).rounded(); if $0[.lightAmt] == 0 { $0[.lightAmt] = 40 } } })
    }.frame(height: 140).accessibilityLabel("光源方向") } }
struct PortraitPanel: View { let m: AppModel
    var body: some View {
        SegmenterNotice(m: m)
        if m.faceCount > 1 { ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 6) { Chip(t: "全部人物", icon: "person.2", on: m.person == nil) { m.person = nil }; ForEach(0..<m.faceCount, id: \.self) { i in Chip(t: "人物 \(i + 1)", on: m.person == i) { m.person = i } } } } }
        if m.engine != nil && m.faceCount == 0 { Caption("这张照片没有识别到人脸，面部相关功能不会生效。").padding(.horizontal, 4) }
        ForEach(Group.portrait) { g in Card(m: m, title: g.title, icon: Guide.icon(g), on: m.edit.used(group: g), reset: { m.change("reset" + g.rawValue, "重置\(g.title)") { $0.reset(group: g) } }, open: g == .skin) { sections(g) } }
    }
    @ViewBuilder func sections(_ g: Core.Group) -> some View { let ks = Spec.keys(g), ss = ks.reduce(into: [String]()) { if !$0.contains($1.spec.section) { $0.append($1.spec.section) } }
        ForEach(ss, id: \.self) { s in if !s.isEmpty { Text(s).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).padding(.top, 5) }
            ForEach(ks.filter { $0.spec.section == s }, id: \.self) { p in PRow(m: m, p: p); swatch(p) } } }
    @ViewBuilder func swatch(_ p: P) -> some View { let e = m.edit; switch p {
        case .lipstick: sw([0xB4525A, 0xA63D40, 0xC76B62, 0xB8705F, 0x8E2F3C, 0xD07A80], e.lipColor) { $0.lipColor = $1 }
        case .blush: sw([0xE59088, 0xE8A08C, 0xDB8494, 0xC98270], e.blushColor) { $0.blushColor = $1 }
        case .eyeshadow: sw([0xA8705E, 0x8C5A48, 0xB07A86, 0xA08060], e.shadowColor) { $0.shadowColor = $1 }
        case .brow: sw([0x4A3528, 0x2E2622, 0x6B4C38, 0x3A3A3C], e.browColor) { $0.browColor = $1 }
        case .irisColorAmt: sw([0xA07C4C, 0x6E4E33, 0x6B7F8C, 0x72795A], e.irisColor) { $0.irisColor = $1 }
        case .hairColor: sw([0x6B3A24, 0x3B2A22, 0x8A5A38, 0xB08A5C, 0x5A2A34, 0x4A4E58], e.hairTint) { $0.hairTint = $1 }
        case .nailColorAmt: sw([0xD9536B, 0xB23A48, 0xE8B4A8, 0x8C3A4A], e.nailColor) { $0.nailColor = $1 }
        default: EmptyView() } }
    func sw(_ c: [UInt32], _ cur: RGB, _ f: @escaping (inout Edit, RGB) -> Void) -> some View { Swatches(colors: c, cur: cur) { v in m.change("swatch") { f(&$0, v) } }.padding(.leading, 6).padding(.top, 2).padding(.bottom, 5) }
}
struct ColorPanel: View { let m: AppModel; static let names = ["红", "橙", "黄", "绿", "青", "蓝", "紫", "洋红"], hue = [0.0, 30, 60, 120, 180, 225, 270, 315]
    var body: some View {
        Card(m: m, title: "白平衡与影调", on: m.edit.used(group: .tone), reset: { m.change("rtone") { $0.reset(group: .tone) } }, open: true) {
            HStack(spacing: 6) { Button { m.autoTone() } label: { Label("自动影调", systemImage: "wand.and.stars") }.help("按人脸和画面亮度自动调整曝光与影调"); Button { m.autoWhite() } label: { Label("自动白平衡", systemImage: "thermometer.medium") }.help("还原景物本来的颜色 ⇧⌘U"); Button { m.tool = m.tool == .white ? .none : .white } label: { Image(systemName: m.tool == .white ? "xmark" : "eyedropper").accessibilityLabel("白平衡吸管") }.help("点画面里本应是灰色或白色的地方")
                Menu("预设") { Button(m.item?.isRaw == true ? "原照设定" : "原图") { m.change("wbp") { $0[.temp] = 0; $0[.tint] = 0 } }; ForEach(Self.wbs, id: \.0) { n, k, t in Button(n) { wb(k, t) } } }.fixedSize() }.controlSize(.small)
            ForEach(Spec.keys(.tone), id: \.self) { p in PRow(m: m, p: p); if p == .temp, m.item?.isRaw == true { Text(m.engine.map { "\(Int(Source.kelvin(asShot: $0.photo.src.asShotTemp, slider: m.edit[.temp]).rounded())) K" } ?? "— K").font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing) } } }
        grp(.presence, true)
        Card(m: m, title: "曲线", on: !m.edit.curves.isIdentity, reset: { m.change("cr", "重置曲线") { $0.curves = Curves() } }) { CurveEditor(m: m); HStack(spacing: 5) { ForEach(Self.curves, id: \.0) { n, p in Tile(title: n, on: m.edit.curves.rgb == p && p.count > 2, h: 24) { m.lastKey = ""; animate { m.change("cvp", "曲线：\(n)") { $0.curves.rgb = p } } } } } }
        Card(m: m, title: "混色器（HSL）", on: m.edit.mono || (m.edit.hslH + m.edit.hslS + m.edit.hslL).contains { $0 != 0 }, reset: { m.change("hr") { let z = [Double](repeating: 0, count: 8); $0.hslH = z; $0.hslS = z; $0.hslL = z; $0.mono = false } }) {
            HStack(spacing: 6) { Segments(items: HSLMode.allCases.map { ($0, $0.rawValue, nil) }, sel: m.hslMode, h: 21) { m.hslMode = $0 }
                Button { m.tool = m.tool == .target ? .none : .target } label: { Image(systemName: "scope") }.buttonStyle(.bordered).tint(m.tool == .target ? accent : nil).help("在画面上按住颜色上下拖动，直接调整它").accessibilityLabel("画面拖动调色") }.controlSize(.small)
            if m.tool == .target { Text("在画面上按住某个颜色，向上增加、向下减少\(m.hslMode.rawValue)。").font(.caption).foregroundStyle(accent) }
            ForEach(0..<8) { i in Row(title: Self.names[i], value: arr[i], tint: bandTint(i)) { v in m.change("h\(m.hslMode.rawValue)\(i)") { switch m.hslMode { case .hue: $0.hslH[i] = v; case .sat: $0.hslS[i] = v; case .lum: $0.hslL[i] = v } } } }
            Toggle("黑白（用“明度”调各色深浅）", isOn: Binding(get: { m.edit.mono }, set: { v in m.change("mono") { $0.mono = v }; if v { m.hslMode = .lum } })).font(.system(size: 12)) }
        Card(m: m, title: "颜色分级", on: m.edit.grading != Grading(), reset: { m.change("gr") { $0.grading = Grading() } }) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) { WheelPad(m: m, title: "阴影", k: \.shadow); WheelPad(m: m, title: "中间调", k: \.mid); WheelPad(m: m, title: "高光", k: \.high); WheelPad(m: m, title: "全局", k: \.global) }
            Row(title: "混合", lo: 0, def: 50, value: m.edit.grading.blend) { v in m.change("gbl") { $0.grading.blend = v } }; Row(title: "平衡", value: m.edit.grading.balance) { v in m.change("gba") { $0.grading.balance = v } } }
        Card(m: m, title: "AI 追色 / LUT", on: m.edit.match != nil || m.edit.lutPath != nil, reset: { m.change("mr") { $0.match = nil; $0.lutPath = nil } }) {
            Button(m.edit.match == nil ? "选择参考图…" : "追色参考：\(m.edit.match!.name)") { pickRef() }.controlSize(.small)
            if m.edit.match != nil { Row(title: "追色强度", lo: 0, def: 80, value: m.edit.matchAmt) { v in m.change("ma") { $0.matchAmt = v } } }
            Button(m.edit.lutPath.map { "LUT：" + URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? "载入 .cube LUT…") { pickLUT() }.controlSize(.small)
            if m.edit.lutPath != nil { Row(title: "LUT 强度", lo: 0, def: 100, value: m.edit.lutAmt) { v in m.change("la") { $0.lutAmt = v } } } }
        grp(.detail, false); grp(.effects, false)
        if m.item?.isRaw == true || m.edit.lensCorrection == false { Toggle("镜头校正", isOn: Binding(get: { m.edit.lensCorrection }, set: { v in m.change("lens") { $0.lensCorrection = v } })).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading) }
    }
    func grp(_ g: Core.Group, _ o: Bool) -> some View { Card(m: m, title: g.title, on: m.edit.used(group: g), reset: { m.change("r" + g.rawValue) { $0.reset(group: g) } }, open: o) { let ks = Spec.keys(g), ss = ks.reduce(into: [String]()) { if !$0.contains($1.spec.section) { $0.append($1.spec.section) } }; ForEach(ss, id: \.self) { s in if !s.isEmpty { HStack { Text(s).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.secondary); Spacer(); if s == "三原色", ks.contains(where: { $0.spec.section == s && m.edit[$0] != 0 }) { Button("复位") { m.change("rcal", "重置三原色") { e in for p in ks where p.spec.section == s { e[p] = 0 } } }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(accent) } }.padding(.top, 7) }; ForEach(ks.filter { $0.spec.section == s }, id: \.self) { PRow(m: m, p: $0) } } } }
    var arr: [Double] { switch m.hslMode { case .hue: m.edit.hslH; case .sat: m.edit.hslS; case .lum: m.edit.hslL } }
    func bandTint(_ i: Int) -> LinearGradient { let h = Self.hue[i] / 360; func c(_ h: Double, _ s: Double, _ b: Double) -> Color { Color(hue: (h + 1).truncatingRemainder(dividingBy: 1), saturation: s, brightness: b) }
        let cs: [Color] = switch m.hslMode { case .hue: [c(h - 0.083, 0.7, 0.85), c(h, 0.7, 0.85), c(h + 0.083, 0.7, 0.85)]; case .sat: [c(h, 0, 0.5), c(h, 0.85, 0.9)]; case .lum: [c(h, 0.75, 0.2), c(h, 0.7, 0.75), c(h, 0.25, 1)] }; return LinearGradient(colors: cs, startPoint: .leading, endPoint: .trailing) }
    static let curves: [(String, [Pt])] = [("线性", [Pt(0, 0), Pt(1, 1)]), ("中对比", [Pt(0, 0), Pt(0.25, 0.215), Pt(0.75, 0.79), Pt(1, 1)]), ("强对比", [Pt(0, 0), Pt(0.25, 0.18), Pt(0.75, 0.83), Pt(1, 1)]), ("哑光", [Pt(0, 0.07), Pt(0.25, 0.25), Pt(0.75, 0.77), Pt(1, 0.96)])]
    static let wbs: [(String, Double, Double)] = [("日光", 5500, 10), ("阴天", 6500, 10), ("阴影", 7500, 10), ("钨丝灯", 2850, 0), ("荧光灯", 3800, 21), ("闪光灯", 5500, 0)]
    func wb(_ k: Double, _ t: Double) { guard let s = m.engine?.photo.src else { return }; m.lastKey = ""; m.change("wbp") { if s.isRaw { $0[.temp] = Source.slider(asShot: s.asShotTemp, kelvin: k).rounded(); $0[.tint] = max(-100, min(100, (t - s.asShotTint) / 0.6)).rounded() } else { $0[.temp] = max(-100, min(100, (1e6 / 5500 - 1e6 / k) / 1.9)).rounded(); $0[.tint] = 0 } } }
    func pickRef() { let p = NSOpenPanel(); p.message = "选择想要模仿色调的参考图"; guard p.runModal() == .OK, let u = p.url else { return }; m.busy = "分析参考图"; m.wq.async { let r = Source.thumb(u, 1200).map { cg -> ColorMatch in let i = CIImage(cgImage: cg); return ColorMatch(image: i, analysis: Analysis.run(image: i), name: u.deletingPathExtension().lastPathComponent) }; Task { @MainActor in m.busy = ""; if let r { m.change("match") { $0.match = r } } else { m.say("无法读取参考图", "exclamationmark.triangle.fill") } } } }
    func pickLUT() { let p = NSOpenPanel(); p.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]; guard p.runModal() == .OK, let u = p.url else { return }; if LUT.load(u.path) == nil { m.say("这个 LUT 文件无法识别（只支持 3D .cube）", "exclamationmark.triangle.fill") } else { m.change("lut") { $0.lutPath = u.path } } }
}
struct LocalPanel: View { @Bindable var m: AppModel
    var body: some View {
        Caption("选一个区域，只调整那里。软件会自动识别人物、皮肤、头发和天空。").padding(.horizontal, 4)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) { ForEach(LocalAdj.Kind.allCases, id: \.self) { k in Tile(title: k.title) { m.addLocal(k) } } }
        ForEach(m.edit.locals) { l in HStack { Button { m.change("lon", "显示或隐藏蒙版") { if let i = $0.locals.firstIndex(where: { $0.id == l.id }) { $0.locals[i].on.toggle() } } } label: { Image(systemName: l.on ? "eye" : "eye.slash") }.buttonStyle(.plain); Text(l.name).font(.system(size: 12)); Spacer(); Button { m.lastKey = ""; m.change("ldel", "删除蒙版") { $0.locals.removeAll { $0.id == l.id } }; if m.localID == l.id { m.localID = nil; m.tool = .none } } label: { Image(systemName: "trash") }.buttonStyle(.plain).accessibilityLabel("删除蒙版").foregroundStyle(.secondary) }
            .padding(.horizontal, 11).frame(height: 34).background(m.localID == l.id ? accent.opacity(0.18) : fill(0.05), in: .rect(cornerRadius: 11, style: .continuous)).contentShape(Rectangle()).onTapGesture { animate { m.localID = l.id }; m.localTool() } }
        if let l = m.edit.locals.first(where: { $0.id == m.localID }) { Card(m: m, title: l.name + "调整", open: true) {
            HStack { Toggle("显示蒙版", isOn: Binding(get: { m.showMask }, set: { m.showMask = $0; m.request() })); Toggle("反选", isOn: Binding(get: { l.invert }, set: { v in m.local("inv") { $0.invert = v } })) }.font(.system(size: 12))
            if l.kind == .brush { Row(title: "画笔大小", lo: 0.2, hi: 12, def: 2, digits: 1, value: m.brushMain * 100) { m.brushMain = $0 / 100 }; Toggle("橡皮擦", isOn: $m.brushErase).font(.system(size: 12)).toggleStyle(.switch).controlSize(.mini) }
            if l.kind == .luma { Row(title: "最暗", lo: 0, value: l.lo * 100) { v in m.local("lo") { $0.lo = v / 100 } }; Row(title: "最亮", lo: 0, value: l.hi * 100) { v in m.local("hi") { $0.hi = v / 100 } } }
            if l.kind == .color { HStack { Circle().fill(Color(l.color)).frame(width: 18); Text("在画面上点击取色").font(.caption).foregroundStyle(.secondary) } }
            if [.brush, .radial, .luma, .color].contains(l.kind) { Row(title: "羽化", lo: 0, def: 15, value: l.feather * 100) { v in m.local("fe") { $0.feather = v / 100 } } }
            Row(title: "曝光", lo: -4, hi: 4, digits: 2, value: l.exposure) { v in m.local("ex") { $0.exposure = v } }
            ForEach(fields, id: \.0) { n, k in Row(title: n, lo: n == "模糊" ? 0 : -100, value: l[keyPath: k]) { v in m.local(n) { $0[keyPath: k] = v } } } } }
    }
    var fields: [(String, WritableKeyPath<LocalAdj, Double>)] { [("对比度", \.contrast), ("高光", \.highlights), ("阴影", \.shadows), ("色温", \.temp), ("色调", \.tint), ("饱和度", \.saturation), ("色相", \.hue), ("清晰度", \.clarity), ("模糊", \.blur)] }
}
struct BackgroundPanel: View { let m: AppModel
    var body: some View {
        Card(m: m, title: "背景处理", on: m.edit.used(group: .background), reset: { m.change("bgr") { $0.reset(group: .background) } }, open: true) { ForEach(Spec.keys(.background), id: \.self) { PRow(m: m, p: $0) } }
        Card(m: m, title: "更换背景", on: m.edit.bgMode != .none, reset: { m.change("bgm") { $0.bgMode = .none } }, open: true) {
            Caption("纯色底"); Swatches(colors: [0x438EDB, 0xFFFFFF, 0xD9001B, 0x2A5CAA, 0xE8E4DC, 0x8E9196], cur: m.edit.bgMode == .color ? m.edit.bgColor : RGB(-1, 0, 0)) { c in m.change("bgc", "更换底色") { $0.bgMode = .color; $0.bgColor = c } }
            HStack(spacing: 6) { Tile(title: "图片…", icon: "photo", on: m.edit.bgMode == .image) { m.pickBg(.image) }; Tile(title: "天空…", icon: "cloud.sun", on: m.edit.bgMode == .sky) { m.pickBg(.sky) }; Tile(title: "透明", icon: "checkerboard.rectangle", on: m.edit.bgMode == .clear) { m.cutout() } }
            #if QXAI
            Tile(title: "AI 生成天空或背景…", icon: "sparkles") { AIDesk.shared.openPaint(m) }
            #endif
            if m.edit.bgMode == .clear { Caption("导出时选 PNG、WebP、TIFF 或 PSD 才能保留透明背景，选 JPEG 会变成白底。") }
            if m.edit.bgMode != .none { Button("还原背景") { m.change("bg0", "还原背景") { $0.bgMode = .none } }.controlSize(.small) } }
    }
}
struct ToolPanel: View { @Bindable var m: AppModel; static let ratios: [(String, Double?)] = [("自由", nil), ("1:1", 1), ("2:3", 2.0 / 3), ("3:2", 1.5), ("3:4", 0.75), ("4:3", 4.0 / 3), ("4:5", 0.8), ("5:7", 5.0 / 7), ("9:16", 9.0 / 16), ("16:9", 16.0 / 9), ("21:9", 21.0 / 9), ("宽幅", 65.0 / 24), ("一寸", 25.0 / 35), ("二寸", 35.0 / 49)]
    var body: some View { let c = m.edit.crop
        Card(m: m, title: "裁剪与透视", on: !c.isIdentity, reset: { m.change("cropR") { $0.crop = Crop() } }, open: true) {
            HStack(spacing: 6) { Tile(title: m.tool == .crop ? "完成裁剪" : "开始裁剪", icon: "crop", on: m.tool == .crop) { m.tool = m.tool == .crop ? .none : .crop }; Tile(title: "自动拉直", icon: "level") { m.level() } }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: 4), spacing: 5) { ForEach(Self.ratios, id: \.0) { n, r in Tile(title: n, on: c.ratio == r && (r != nil || m.tool == .crop), h: 26) { ratio(r) } } }
            HStack(spacing: 6) { Text("参考线").font(.system(size: 11.5)).foregroundStyle(.secondary); Segments(items: [(0, "三分", nil), (1, "黄金", nil), (2, "对角", nil), (3, "无", nil)], sel: m.cropGrid, h: 20) { m.cropGrid = $0 } }
            HStack(spacing: 6) { Tile(title: "左转", icon: "rotate.left") { turn(1) }; Tile(title: "右转", icon: "rotate.right") { turn(-1) }; Tile(title: "翻转", icon: "arrow.left.and.right.righttriangle.left.righttriangle.right", on: c.flipH) { m.change("flip", "水平翻转") { $0.crop.flipH.toggle() } } }
            Row(title: "拉直", lo: -45, hi: 45, digits: 1, value: c.angle) { v in m.change("ang") { $0.crop.angle = v } }; Row(title: "垂直透视", value: c.perspV) { v in m.change("pv") { $0.crop.perspV = v } }; Row(title: "水平透视", value: c.perspH) { v in m.change("ph") { $0.crop.perspH = v } } }
        Card(m: m, title: "消除笔", on: !m.edit.heals.isEmpty, reset: { m.change("healR") { $0.heals = [] } }, open: true) { Tile(title: m.tool == .heal ? "完成" : "使用消除笔", icon: "eraser", on: m.tool == .heal) { m.tool = m.tool == .heal ? .none : .heal }; Row(title: "画笔大小", lo: 0.2, hi: 15, def: 1, digits: 1, value: m.healSize * 100) { m.healSize = $0 / 100 }; Caption("点一下痘印、碎发，或涂抹杂物、路人。松开后自动填补，圈进来的五官和发际线会保留。"); if !m.edit.heals.isEmpty { Caption("已消除 \(m.edit.heals.count) 处") } }
        Card(m: m, title: "手动液化", on: !m.edit.liquify.isEmpty, reset: { m.change("liqR") { $0.liquify = [] } }, open: true) { HStack(spacing: 6) { ForEach([(LiquifyStroke.Mode.push, "推移", "hand.draw"), (.shrink, "收缩", "arrow.down.right.and.arrow.up.left"), (.bloat, "膨胀", "arrow.up.left.and.arrow.down.right")], id: \.1) { k, t, i in let on = m.tool == .liquify && m.liquifyMode == k; Tile(title: t, icon: i, on: on) { if on { m.tool = .none } else { m.liquifyMode = k; m.tool = .liquify } } } }; size; Row(title: "力度", lo: 0, def: 50, value: m.liquifyPower) { m.liquifyPower = $0 } }
    }
    var size: some View { Row(title: "画笔大小", lo: 0.2, hi: 15, def: 2, digits: 1, value: m.brushMain * 100) { m.brushMain = $0 / 100 } }
    func turn(_ d: Int) { m.change("turn") { $0.crop.quarter = (($0.crop.quarter + d) % 4 + 4) % 4; $0.crop.rect = [0, 0, 1, 1]; if let r = $0.crop.ratio { $0.crop.ratio = 1 / r } }; if let r = m.edit.crop.ratio { ratio(r) } }
    func ratio(_ r: Double?) { m.tool = .crop; guard let s = m.engine?.photo.src.size else { return }; m.change("ratio") { e in e.crop.ratio = r; guard let r else { return }; let q = e.crop.quarter % 2 == 0, a = q ? s.width / s.height : s.height / s.width, k = r / a; let w = min(1, k), h = min(1, 1 / k); e.crop.rect = [(1 - w) / 2, (1 - h) / 2, w, h] } }
}
