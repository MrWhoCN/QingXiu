import SwiftUI
import Core

/// 直方图 / 波形 / RGB 分量 / 矢量。直方图可以直接左右拖动来调黑色、阴影、曝光、高光、白色。
struct ScopePanel: View {
    @Bindable var m: AppModel; @State private var hover: Int?; @State private var start: (Int, Double)?
    static let zones: [(P, Double, Double)] = [(.blacks, 0, 0.1), (.shadows, 0.1, 0.3), (.exposure, 0.3, 0.7), (.highlights, 0.7, 0.9), (.whites, 0.9, 1)]
    var height: Double { m.scopeBig ? (m.scopeKind == .vector ? 270 : 210) : (m.scopeKind == .vector ? 170 : 104) }
    var body: some View { VStack(spacing: 5) {
        HStack(spacing: 6) { Segments(items: ScopeData.Kind.allCases.map { ($0, $0.rawValue, nil) }, sel: m.scopeKind, h: 19) { m.scopeKind = $0; m.request() }; Button { animate(Motion.smooth) { m.scopeBig.toggle() }; m.request() } label: { Image(systemName: m.scopeBig ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").font(.system(size: 10)) }.buttonStyle(.plain).foregroundStyle(.secondary).help("放大或缩小示波器").accessibilityLabel("放大示波器") }
        ZStack { Rectangle().fill(Color(white: 0.09)); switch m.scopeKind { case .histogram: histogram; case .vector: vector; default: wave } }.frame(height: height).clipShape(.rect(cornerRadius: 11, style: .continuous))
        HStack(spacing: 8) { readout; Spacer(minLength: 0); if m.scopeKind == .histogram, let h = hover ?? start?.0 { let p = Self.zones[h].0; Text("\(p.spec.title) \(m.edit[p] == 0 ? "0" : String(format: p == .exposure ? "%+.2f" : "%+.0f", m.edit[p]))").foregroundStyle(accent) } else if m.scope.clipHiPct > 0.05 || m.scope.clipLoPct > 0.05 { Text("溢出 亮 \(pct(m.scope.clipHiPct)) 暗 \(pct(m.scope.clipLoPct))").foregroundStyle(.secondary) } }.font(.system(size: 10.5).monospacedDigit()).frame(height: 13)
    } }
    func pct(_ v: Double) -> String { v < 0.05 ? "0%" : String(format: "%.1f%%", v) }
    @ViewBuilder var readout: some View { if let c = m.cursor, let q = m.scope.color(m.vp.norm(c)) { HStack(spacing: 7) { Text("R \(q.0)").foregroundStyle(.red); Text("G \(q.1)").foregroundStyle(.green); Text("B \(q.2)").foregroundStyle(.blue) } } else { Text("移到画面上可读取 RGB").foregroundStyle(.tertiary) } }

    var histogram: some View { GeometryReader { g in let W = g.size.width, H = g.size.height, s = m.scope
        ZStack(alignment: .top) {
            Canvas { c, _ in
                if let h = start?.0 ?? hover { let z = Self.zones[h]; c.fill(Path(CGRect(x: z.1 * W, y: 0, width: (z.2 - z.1) * W, height: H)), with: .color(.white.opacity(0.1))) }
                for i in 1..<4 { let x = W * Double(i) / 4; c.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: H)) }, with: .color(.white.opacity(0.07))) }
                func path(_ a: [Float]) -> Path { Path { p in p.move(to: CGPoint(x: 0, y: H)); for (i, v) in a.enumerated() { p.addLine(to: CGPoint(x: Double(i) / 255 * W, y: H * (1 - Double(v) * 0.94))) }; p.addLine(to: CGPoint(x: W, y: H)); p.closeSubpath() } }
                var d = c; d.blendMode = .plusLighter; d.fill(path(s.r), with: .color(Color(red: 0.62, green: 0.13, blue: 0.13))); d.fill(path(s.g), with: .color(Color(red: 0.12, green: 0.52, blue: 0.16))); d.fill(path(s.b), with: .color(Color(red: 0.14, green: 0.24, blue: 0.68)))
                c.stroke(path(s.l), with: .color(.white.opacity(0.45)), lineWidth: 0.8)
            }.contentShape(Rectangle())
            .onContinuousHover { p in if case .active(let q) = p { hover = zone(q.x / W) } else { hover = nil } }
            .gesture(DragGesture(minimumDistance: 1).onChanged { d in guard m.item != nil else { return }; if start == nil { let z = zone(d.startLocation.x / W); start = (z, m.edit[Self.zones[z].0]); m.lastKey = "" }
                let p = Self.zones[start!.0].0, q = p.spec, v = start!.1 + d.translation.width / W * (p == .exposure ? 5 : 220); m.change("hist" + p.rawValue) { $0[p] = max(q.lo, min(q.hi, p == .exposure ? (v * 100).rounded() / 100 : v.rounded())) } }.onEnded { _ in start = nil })
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { t in let p = Self.zones[zone(t.location.x / W)].0; m.change("histR") { $0[p] = 0 } })
            .help("左右拖动调整对应影调，双击归零").accessibilityLabel("直方图")
            HStack { tri(s.clipLo, m.clipLo, "暗部溢出提示") { m.clipLo.toggle() }; Spacer(); tri(s.clipHi, m.clipHi, "高光溢出提示") { m.clipHi.toggle() } }.padding(4)
        } } }
    func zone(_ x: Double) -> Int { Self.zones.firstIndex { x < $0.2 } ?? 4 }
    /// 三角颜色表示哪个通道溢出：全部为白，单通道显示对应颜色
    func tri(_ c: [Bool], _ on: Bool, _ t: String, _ act: @escaping () -> Void) -> some View { let any = c.contains(true); return Button(action: act) { Image(systemName: "triangle.fill").font(.system(size: 9)).foregroundStyle(any ? Color(red: c[0] ? 1 : 0.15, green: c[1] ? 1 : 0.15, blue: c[2] ? 1 : 0.15) : .white.opacity(0.22)).padding(4).background(on ? .white.opacity(0.28) : .clear, in: RoundedRectangle(cornerRadius: 4)) }.buttonStyle(.plain).help(t + "（⌘J 同时开关）").accessibilityLabel(t) }

    var wave: some View { GeometryReader { g in ZStack { if let i = m.scope.image { Image(decorative: i, scale: 1).resizable().interpolation(.high) }
        Canvas { c, s in for i in 0...4 { let y = 1 + (s.height - 2) * Double(i) / 4; c.stroke(Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: s.width, y: y)) }, with: .color(.white.opacity(i % 4 == 0 ? 0.28 : 0.12)), lineWidth: 0.7); if i < 4 { c.draw(Text("\(100 - i * 25)").font(.system(size: 8)).foregroundStyle(.white.opacity(0.5)), at: CGPoint(x: 11, y: y + 6)) } } } } } }
    var vector: some View { GeometryReader { g in let S = min(g.size.width, g.size.height); ZStack { if let i = m.scope.image { Image(decorative: i, scale: 1).resizable().interpolation(.high).clipShape(Circle()) }
        Canvas { c, s in let o = CGPoint(x: S / 2, y: S / 2), R = S / 2 - 1; for k in [1.0, 0.5] { c.stroke(Path(ellipseIn: CGRect(x: o.x - R * k, y: o.y - R * k, width: 2 * R * k, height: 2 * R * k)), with: .color(.white.opacity(0.18)), lineWidth: 0.7) }
            func pt(_ r: Double, _ g: Double, _ b: Double, _ k: Double) -> CGPoint { let y = 0.2126 * r + 0.7152 * g + 0.0722 * b, u = (b - y) / 1.8556, v = (r - y) / 1.5748; return CGPoint(x: o.x + u * k * S, y: o.y - v * k * S) }
            for (n, r, g, b) in [("红", 1.0, 0.0, 0.0), ("黄", 1, 1, 0), ("绿", 0, 1, 0), ("青", 0, 1, 1), ("蓝", 0, 0, 1), ("洋红", 1, 0, 1)] { let q = pt(r, g, b, 0.75), d = hypot(q.x - o.x, q.y - o.y), t = min(1, (R - 9) / d); c.draw(Text(n).font(.system(size: 8.5)).foregroundStyle(Color(red: r * 0.7 + 0.3, green: g * 0.7 + 0.3, blue: b * 0.7 + 0.3)), at: CGPoint(x: o.x + (q.x - o.x) * t, y: o.y + (q.y - o.y) * t)) }
            let a = 123.0 / 180 * .pi; c.stroke(Path { $0.move(to: o); $0.addLine(to: CGPoint(x: o.x + cos(a) * R, y: o.y - sin(a) * R)) }, with: .color(accent.opacity(0.85)), style: StrokeStyle(lineWidth: 1, dash: [4, 3])); c.draw(Text("肤色线").font(.system(size: 8.5)).foregroundStyle(accent), at: CGPoint(x: o.x + cos(a) * R * 0.72 - 20, y: o.y - sin(a) * R * 0.72)) } }.frame(width: S, height: S).frame(maxWidth: .infinity) } }
}

/// 圆形色轮：角度是色相，离圆心越远饱和度越高；双击归零
struct WheelPad: View { let m: AppModel; let title: String; let k: WritableKeyPath<Grading, Grading.Wheel>
    var body: some View { let w = m.edit.grading[keyPath: k]; VStack(spacing: 3) { Text(title).font(.system(size: 11)).foregroundStyle(w == .init() ? .secondary : .primary)
        GeometryReader { g in let R = min(g.size.width, g.size.height) / 2, a = w.h / 180 * .pi, r = pow(w.s / 100, 1 / 1.7) * (R - 5)
            ZStack { Circle().fill(AngularGradient(colors: (0...12).map { Color(hue: 1 - Double($0) / 12, saturation: 0.75, brightness: 0.85) }, center: .center)).overlay(Circle().fill(RadialGradient(colors: [Color(white: 0.8), Color(white: 0.8).opacity(0)], center: .center, startRadius: 0, endRadius: R)))
                Circle().stroke(.white, lineWidth: 2.5).background(Circle().fill(w.s > 0 ? Color(hue: w.h / 360, saturation: w.s / 100, brightness: 0.95) : .gray)).frame(width: 13, height: 13).shadow(color: .black.opacity(0.4), radius: 2, y: 1).offset(x: cos(a) * r, y: -sin(a) * r) }
            .frame(width: 2 * R, height: 2 * R).frame(maxWidth: .infinity).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in let x = d.location.x - g.size.width / 2, y = g.size.height / 2 - d.location.y; var h = atan2(y, x) * 180 / .pi; if h < 0 { h += 360 }; m.change("wh" + title) { $0.grading[keyPath: k].h = h.rounded(); $0.grading[keyPath: k].s = (pow((min(100, hypot(x, y) / (R - 5) * 100).rounded()) / 100, 1.7) * 100).rounded() } })
            .simultaneousGesture(TapGesture(count: 2).onEnded { m.change("whr" + title) { $0.grading[keyPath: k] = .init() } })
        }.frame(height: 88).accessibilityElement().accessibilityLabel(title + "色轮").accessibilityValue("色相 \(Int(w.h)) 饱和 \(Int(w.s))")
        MiniSlider(v: w.l) { v in m.change("wl" + title) { $0.grading[keyPath: k].l = v } }.accessibilityLabel(title + "明度")
        Text("\(Int(w.h))°  \(Int(w.s))  \(Int(w.l))").font(.system(size: 9.5).monospacedDigit()).foregroundStyle(.secondary) } } }
