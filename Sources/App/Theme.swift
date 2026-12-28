import SwiftUI
import Core

// MARK: 颜色与动效
let accent = Color.accentColor
/// 控件底色：随浅色 / 深色外观自动变化
func fill(_ o: Double) -> Color { Color.primary.opacity(o) }
extension Color {
    init(_ c: RGB) { self.init(.sRGB, red: c.r, green: c.g, blue: c.b) }
}
extension RGB { init(_ c: Color) { let n = NSColor(c).usingColorSpace(.sRGB) ?? .gray; self.init(n.redComponent, n.greenComponent, n.blueComponent) } }

/// 统一的动效节奏；系统打开“减弱动态效果”时只保留淡入淡出
enum Motion {
    static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static var snappy: Animation { reduced ? .easeOut(duration: 0.12) : .snappy(duration: 0.28, extraBounce: 0.04) }
    static var smooth: Animation { reduced ? .easeOut(duration: 0.15) : .smooth(duration: 0.36) }
    static var bouncy: Animation { reduced ? .easeOut(duration: 0.12) : .bouncy(duration: 0.42, extraBounce: 0.08) }
    static func tick() { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
}
@MainActor func animate(_ a: Animation = Motion.snappy, _ f: () -> Void) { withAnimation(a, f) }

/// 浮在照片上的液态玻璃面板
struct GlassPanel: ViewModifier { var radius = 22.0; @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View { content.glassEffect(.regular.tint(scheme == .dark ? Color(nsColor: .controlBackgroundColor).opacity(0.5) : .white.opacity(0.35)), in: .rect(cornerRadius: radius)).shadow(color: .black.opacity(0.16), radius: 18, y: 6) } }
extension View {
    func glassPanel(_ r: Double = 22) -> some View { modifier(GlassPanel(radius: r)) }
    func glassCapsule() -> some View { glassEffect(.regular, in: .capsule).shadow(color: .black.opacity(0.14), radius: 12, y: 4) }
}

// MARK: 滑杆
/// 整条都能拖的滑杆：名称在左，数值在右，填充从零点开始。
/// 双击归零；按住 ⌥ 精细拖动；点数值可直接输入
struct Row: View {
    let title: String; var lo = -100.0, hi = 100.0, def = 0.0, digits = 0; let value: Double; var tint: LinearGradient? = nil; var hint = ""; let set: (Double) -> Void
    @State private var hover = false; @State private var start: Double?; @State private var editing = false; @State private var text = ""; @FocusState private var focus: Bool
    @Environment(\.isEnabled) private var enabled
    var fmt: String { value == 0 ? "0" : String(format: "%\(lo < 0 ? "+" : "").\(digits)f", value) }
    var body: some View {
        HStack(spacing: 6) {
            GeometryReader { g in let w = g.size.width, t = (value - lo) / (hi - lo), z = lo < 0 ? -lo / (hi - lo) : 0, active = start != nil
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(fill(hover || active ? 0.1 : 0.06))
                    if let tint { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint).opacity(hover || active ? 0.5 : 0.36) }
                    else { Rectangle().fill(accent.opacity(active ? 0.42 : 0.28)).frame(width: max(0, abs(t - z) * w)).offset(x: min(t, z) * w) }
                    if lo < 0 { Rectangle().fill(fill(0.22)).frame(width: 1, height: 8).offset(x: z * w - 0.5) }
                    Capsule().fill(value == def && !active ? fill(hover ? 0.5 : 0.3) : tint == nil ? accent : Color.white).frame(width: active ? 4 : 3, height: active ? 20 : 15).shadow(color: .black.opacity(tint == nil ? 0 : 0.4), radius: 1).offset(x: min(max(1.5, t * w - 1.5), w - 4.5))
                    HStack(spacing: 4) {
                        Text(title).font(.system(size: 12, weight: value == def ? .regular : .medium)).foregroundStyle(value == def ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)).lineLimit(1)
                        Spacer(minLength: 0)
                        if hover, value != def, !active { Button { animate { set(def) }; Motion.tick() } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.secondary).frame(width: 18, height: 18).contentShape(Rectangle()) }.buttonStyle(.plain).help("恢复默认").accessibilityLabel("重置\(title)").transition(.opacity.combined(with: .scale(scale: 0.6))) }
                    }.padding(.horizontal, 9)
                }.clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in drag(d, w, z) }.onEnded { _ in animate { start = nil }; rel = nil })
                .simultaneousGesture(TapGesture(count: 2).onEnded { animate { set(def) }; Motion.tick() })
            }.frame(height: 27)
            .accessibilityElement(children: .contain).accessibilityLabel(title).accessibilityValue(fmt).accessibilityAdjustableAction { d in let s = (hi - lo) / 20; set(max(lo, min(hi, value + (d == .increment ? s : -s)))) }
            Group {
                if editing { TextField("", text: $text).textFieldStyle(.plain).multilineTextAlignment(.trailing).focused($focus).onSubmit { commit() }.onExitCommand { editing = false }.onChange(of: focus) { if !focus { commit() } } }
                else { Text(fmt).foregroundStyle(value == def ? .tertiary : .primary).frame(maxWidth: .infinity, alignment: .trailing).contentShape(Rectangle()).onTapGesture { text = fmt.replacingOccurrences(of: "+", with: ""); editing = true; focus = true }.help("点按输入数值") }
            }.font(.system(size: 11.5).monospacedDigit()).frame(width: 36)
        }.onHover { h in animate(.easeOut(duration: 0.14)) { hover = h } }.help(hint).opacity(enabled ? 1 : 0.5)
    }
    @State private var fine: (Double, Double)?; @State private var rel: Double?
    func drag(_ d: DragGesture.Value, _ w: Double, _ z: Double) {
        if start == nil { let tw = min(w * 0.6, Double(title.count) * 12.5 + 12) // 点在名称上只是想看看，不能把数值跳过去；从名称开始拖就按移动的距离调
            if d.startLocation.x < tw, abs(d.startLocation.x - (value - lo) / (hi - lo) * w) > 10 { if abs(d.translation.width) < 3 { return }; rel = value - d.translation.width / w * (hi - lo) }
            animate(.easeOut(duration: 0.12)) { start = value } }
        var v: Double
        if NSEvent.modifierFlags.contains(.option) { if fine == nil { fine = (d.location.x, value) }; v = fine!.1 + (d.location.x - fine!.0) / w * (hi - lo) * 0.2 }
        else if let r = rel { v = r + d.translation.width / w * (hi - lo); if lo < 0, abs(v) < (hi - lo) * 0.015 { v = 0 } }
        else { fine = nil; let x = max(0, min(1, d.location.x / w)); v = lo + x * (hi - lo); if lo < 0, abs(x - z) < 0.02 { v = 0 } }
        let q = pow(10.0, Double(digits)); v = max(lo, min(hi, (v * q).rounded() / q)); if v == value { return }; if v == def || v == lo || v == hi { Motion.tick() }; set(v)
    }
    func commit() { if editing, let v = Double(text.replacingOccurrences(of: "+", with: "")), v.isFinite { let n = max(lo, min(hi, v)); if n != value { set(n) } }; editing = false }
}
struct PRow: View { let m: AppModel; let p: P; var name: String? = nil; var caption = false
    var body: some View { let s = p.spec, f = s.group.perPerson ? m.person : nil
        VStack(alignment: .leading, spacing: 2) {
            Row(title: name ?? s.title, lo: s.lo, hi: s.hi, def: s.def, digits: p == .exposure ? 2 : 0, value: m.edit.get(p, f), tint: tint, hint: Guide.text[p] ?? "") { v in m.change(p.rawValue) { $0.set(p, f, v) } }
            if caption, let t = Guide.text[p] { Text(t).font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(.leading, 9).fixedSize(horizontal: false, vertical: true) }
        } }
    static func h(_ d: Double) -> Color { Color(hue: d / 360, saturation: 0.78, brightness: 0.88) }
    var tint: LinearGradient? { let c: [Color]? = switch p { case .temp, .lightWarm, .skinWarm: [Color(red: 0.25, green: 0.52, blue: 1), .gray.opacity(0.35), Color(red: 1, green: 0.72, blue: 0.15)]; case .tint: [.green, .gray.opacity(0.35), .pink]; case .hazeTone, .sunWarm: [Color(red: 0.25, green: 0.52, blue: 1), .gray.opacity(0.35), Color(red: 1, green: 0.72, blue: 0.15)]
        case .calRH: [Self.h(330), Self.h(0), Self.h(28)]; case .calGH: [Self.h(68), Self.h(120), Self.h(168)]; case .calBH: [Self.h(188), Self.h(232), Self.h(276)]; case .calRS: [.gray.opacity(0.5), Self.h(0)]; case .calGS: [.gray.opacity(0.5), Self.h(120)]; case .calBS: [.gray.opacity(0.5), Self.h(228)]; case .calShadow: [Self.h(135), .gray.opacity(0.35), Self.h(315)]
        case .greenTone: [Self.h(62), Self.h(110), Self.h(158)]; case .skyBlue: [.gray.opacity(0.5), Self.h(212)]; default: nil }; return c.map { LinearGradient(colors: $0, startPoint: .leading, endPoint: .trailing) } }
}

// MARK: 卡片与按钮
/// 可折叠分组；展开状态会记住
struct Card<C: View>: View {
    let m: AppModel; let title: String; var icon: String? = nil; var on = false; var reset: (() -> Void)? = nil; var open = false; @ViewBuilder let content: () -> C
    @State private var hover = false
    var isOpen: Bool { m.cards[title] ?? open }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button { animate(Motion.smooth) { m.cards[title] = !isOpen } } label: {
                    HStack(spacing: 7) { if let icon { Image(systemName: icon).font(.system(size: 11.5)).foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary)).frame(width: 16) }
                        Text(title).font(.system(size: 13, weight: .semibold)); if on { Circle().fill(accent).frame(width: 5, height: 5).transition(.scale) }; Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(isOpen ? 90 : 0)) }.frame(height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(title)
                if on, let reset { Button { animate { reset() } } label: { Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .medium)).frame(width: 20, height: 20).contentShape(Rectangle()) }.buttonStyle(.plain).foregroundStyle(.secondary).help("重置\(title)").accessibilityLabel("重置\(title)").transition(.opacity) }
            }
            if isOpen { VStack(alignment: .leading, spacing: 5) { content() }.padding(.bottom, 6).transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: -6)), removal: .opacity)) }
        }.padding(.horizontal, 11).padding(.vertical, 3).background(fill(hover ? 0.055 : 0.04), in: .rect(cornerRadius: 14, style: .continuous)).clipShape(.rect(cornerRadius: 14, style: .continuous)).onHover { h in animate(.easeOut(duration: 0.15)) { hover = h } }.animation(Motion.snappy, value: on)
    }
}
struct Caption: View { let t: String; init(_ t: String) { self.t = t }; var body: some View { Text(t).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading) } }
/// 面板里最重要的那个按钮
struct HeroButton: View { let title: String; let icon: String; var busy = false; let act: () -> Void; @State private var n = 0
    var body: some View { Button { n += 1; act() } label: { HStack(spacing: 8) { if busy { ProgressView().controlSize(.small).tint(.white) } else { Image(systemName: icon).symbolEffect(.bounce, value: n) }; Text(title) }.font(.system(size: 14.5, weight: .semibold)).frame(maxWidth: .infinity).frame(height: 30) }.buttonStyle(.glassProminent).controlSize(.large).buttonBorderShape(.roundedRectangle(radius: 14)).disabled(busy) } }
/// 等宽小按钮：选中时填充强调色
struct Tile: View { let title: String; var icon: String? = nil; var on = false; var h = 30.0; let act: () -> Void; @State private var hover = false
    var body: some View { Button(action: act) { HStack(spacing: 5) { if let icon { Image(systemName: icon).font(.system(size: 11)) }; Text(title).lineLimit(1).minimumScaleFactor(0.8) }.font(.system(size: 12, weight: on ? .semibold : .regular)).frame(maxWidth: .infinity).frame(height: h).background(on ? AnyShapeStyle(accent) : AnyShapeStyle(fill(hover ? 0.13 : 0.07)), in: .rect(cornerRadius: 9, style: .continuous)).foregroundStyle(on ? .white : .primary).contentShape(Rectangle()) }.buttonStyle(Press()).onHover { h in animate(.easeOut(duration: 0.12)) { hover = h } }.animation(Motion.snappy, value: on) } }
/// 按下时轻微缩小
struct Press: ButtonStyle { func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed && !Motion.reduced ? 0.96 : 1).opacity(c.isPressed ? 0.85 : 1).animation(.snappy(duration: 0.16), value: c.isPressed) } }
struct Chip: View { let t: String; var icon: String? = nil; let on: Bool; let act: () -> Void
    var body: some View { Button(action: act) { HStack(spacing: 4) { if let icon { Image(systemName: icon) }; Text(t) }.font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize().padding(.horizontal, 11).frame(height: 26).background(on ? AnyShapeStyle(accent) : AnyShapeStyle(fill(0.08)), in: Capsule()).foregroundStyle(on ? .white : .primary) }.buttonStyle(Press()).animation(Motion.snappy, value: on) } }
struct Swatches: View { let colors: [UInt32]; let cur: RGB; let set: (RGB) -> Void
    var body: some View { HStack(spacing: 7) { ForEach(colors, id: \.self) { h in let c = RGB(hex: h), on = c == cur; Button { animate { set(c) } } label: { Circle().fill(Color(c)).frame(width: 20, height: 20).overlay(Circle().stroke(fill(0.15), lineWidth: 1)).padding(2.5).overlay(Circle().stroke(on ? accent : .clear, lineWidth: 2)).scaleEffect(on ? 1.06 : 1) }.buttonStyle(Press()).accessibilityLabel("颜色 \(String(h, radix: 16))") }
        ColorPicker("", selection: Binding(get: { Color(cur) }, set: { set(RGB($0)) }), supportsOpacity: false).labelsHidden().help("自定义颜色") } }
}
/// 分段切换：选中底块会滑动过去
struct Segments<T: Hashable>: View { let items: [(T, String, String?)]; let sel: T; var h = 26.0; let set: (T) -> Void; @Namespace private var ns
    var body: some View { HStack(spacing: 2) { ForEach(items, id: \.0) { v, t, i in let on = v == sel
        Button { animate { set(v) } } label: { HStack(spacing: 4) { if let i { Image(systemName: i).font(.system(size: 11)) }; Text(t) }.font(.system(size: 12, weight: on ? .semibold : .regular)).foregroundStyle(on ? .primary : .secondary).frame(maxWidth: .infinity).frame(height: h).background { if on { RoundedRectangle(cornerRadius: h / 2.6, style: .continuous).fill(Color(nsColor: .controlBackgroundColor).opacity(0.9)).shadow(color: .black.opacity(0.16), radius: 2, y: 1).matchedGeometryEffect(id: "pill", in: ns) } }.contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : []) } }
        .padding(2.5).background(fill(0.07), in: .rect(cornerRadius: h / 2.6 + 2.5, style: .continuous)) }
}
struct MiniSlider: View { let v: Double; let set: (Double) -> Void
    var body: some View { GeometryReader { g in let W = g.size.width, x = (v + 100) / 200 * W; ZStack(alignment: .leading) { Capsule().fill(LinearGradient(colors: [.black, .gray, .white], startPoint: .leading, endPoint: .trailing)).frame(height: 5).overlay(Capsule().stroke(fill(0.12), lineWidth: 0.5)); Circle().fill(.white).shadow(color: .black.opacity(0.35), radius: 1.5, y: 0.5).frame(width: 12, height: 12).offset(x: x - 6) }.frame(maxHeight: .infinity).contentShape(Rectangle()).gesture(DragGesture(minimumDistance: 0).onChanged { d in let q = max(-100, min(100, d.location.x / W * 200 - 100)); set(abs(q) < 4 ? 0 : q.rounded()) }) }.frame(height: 16).padding(.horizontal, 6) } }
