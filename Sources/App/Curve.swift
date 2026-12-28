import SwiftUI
import Core

/// 曲线编辑器。背景是照片真实的直方图：
/// 实心部分是进入曲线之前的分布，和横轴一一对应；细线是经过曲线之后的结果
struct CurveEditor: View { let m: AppModel; @State private var ch = 0; @State private var drag: Int?; @State private var sel: Int?; @State private var at: CGPoint?
    @Environment(\.colorScheme) private var scheme
    var keyp: WritableKeyPath<Curves, [Pt]> { [\Curves.rgb, \.r, \.g, \.b][ch] }
    static let tones: [Color] = [.primary, Color(red: 0.96, green: 0.3, blue: 0.3), Color(red: 0.25, green: 0.78, blue: 0.35), Color(red: 0.3, green: 0.52, blue: 1)]
    var body: some View { let pts = m.edit.curves[keyPath: keyp]
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Segments(items: [(0, "RGB", nil), (1, "红", nil), (2, "绿", nil), (3, "蓝", nil)], sel: ch) { ch = $0; sel = nil }
                Button { animate { m.curveCh = ch; m.tool = m.tool == .curve ? .none : .curve } } label: { Image(systemName: "hand.point.up.left.and.text").font(.system(size: 12)).frame(width: 28, height: 28).background(m.tool == .curve ? AnyShapeStyle(accent) : AnyShapeStyle(fill(0.07)), in: .rect(cornerRadius: 9)).foregroundStyle(m.tool == .curve ? .white : .primary) }.buttonStyle(Press()).help("在照片上按住某处上下拖动，直接调这个亮度的曲线").accessibilityLabel("画面拖动调曲线")
            }
            GeometryReader { g in plot(g.size, pts) }.frame(height: 206)
            HStack(spacing: 6) {
                if let i = sel ?? drag, i < pts.count { Text("输入 \(Int(pts[i].x * 255))　输出 \(Int(pts[i].y * 255))").monospacedDigit().foregroundStyle(.secondary); if i > 0, i < pts.count - 1 { Button("删除此点") { remove(i) }.buttonStyle(.plain).foregroundStyle(accent) } }
                else if let p = at { Text("亮度 \(Int(p.x * 255)) → \(Int(CurveMath.eval(pts)[max(0, min(255, Int(p.x * 255)))] * 255))").monospacedDigit().foregroundStyle(.secondary) }
                else { Text("点一下加点，拖动调整，双击删除").foregroundStyle(.tertiary) }
                Spacer(); if pts != [Pt(0, 0), Pt(1, 1)] { Button("复位") { sel = nil; animate { m.change("curveR", "复位曲线") { $0.curves[keyPath: keyp] = [Pt(0, 0), Pt(1, 1)] } } }.buttonStyle(.plain).foregroundStyle(accent) }
            }.font(.system(size: 11)).frame(height: 15)
        }.onChange(of: ch) { m.curveCh = ch }.onAppear { m.curveOpen = true; m.request() }.onDisappear { m.curveOpen = false; if m.tool == .curve { m.tool = .none } } }

    func plot(_ s: CGSize, _ pts: [Pt]) -> some View { let W = s.width, H = s.height, h = m.curveHist, col = Self.tones[ch], eval = CurveMath.eval(pts)
        return ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(scheme == .dark ? Color(white: 0.09) : fill(0.05))
            Canvas { c, _ in
                func area(_ a: [Float]) -> Path { Path { p in p.move(to: CGPoint(x: 0, y: H)); for i in 0..<256 { p.addLine(to: CGPoint(x: Double(i) / 255 * W, y: H * (1 - Double(a[i]) * 0.9))) }; p.addLine(to: CGPoint(x: W, y: H)); p.closeSubpath() } }
                func line(_ a: [Float]) -> Path { Path { p in for i in 0..<256 { let q = CGPoint(x: Double(i) / 255 * W, y: H * (1 - Double(a[i]) * 0.9)); i == 0 ? p.move(to: q) : p.addLine(to: q) } } }
                // 网格：四等分，外加对角线参考
                for i in 1..<4 { let t = Double(i) / 4; c.stroke(Path { $0.move(to: CGPoint(x: W * t, y: 0)); $0.addLine(to: CGPoint(x: W * t, y: H)); $0.move(to: CGPoint(x: 0, y: H * t)); $0.addLine(to: CGPoint(x: W, y: H * t)) }, with: .color(.primary.opacity(0.07)), lineWidth: 0.8) }
                if ch == 0 {
                    c.fill(area(h.l), with: .linearGradient(Gradient(colors: [.primary.opacity(0.30), .primary.opacity(0.10)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: H)))
                    var d = c; d.opacity = 0.55; for (a, k) in [(h.r, 1), (h.g, 2), (h.b, 3)] { d.stroke(line(a), with: .color(Self.tones[k].opacity(0.75)), lineWidth: 0.8) }
                } else { let a = h.mapped([h.r, h.g, h.b][ch - 1], through: m.edit.curves.rgb); c.fill(area(a), with: .linearGradient(Gradient(colors: [col.opacity(0.5), col.opacity(0.14)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: H))) }
                // 曲线之后的分布
                if pts != [Pt(0, 0), Pt(1, 1)] { let src = ch == 0 ? h.l : h.mapped([h.r, h.g, h.b][ch - 1], through: m.edit.curves.rgb); c.stroke(line(h.mapped(src, through: pts).map { min(1, $0) }), with: .color(col.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [3, 2.5])) }
                c.stroke(Path { $0.move(to: CGPoint(x: 0, y: H)); $0.addLine(to: CGPoint(x: W, y: 0)) }, with: .color(.primary.opacity(0.14)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                // 光标在照片上时，标出那里的亮度
                if let v = m.cursorTone(ch) { let x = v * W; c.stroke(Path { $0.move(to: CGPoint(x: x, y: 0)); $0.addLine(to: CGPoint(x: x, y: H)) }, with: .color(accent.opacity(0.8)), lineWidth: 1); let y = (1 - eval[max(0, min(255, Int(v * 255)))]) * H; c.fill(Path(ellipseIn: CGRect(x: x - 3.5, y: y - 3.5, width: 7, height: 7)), with: .color(accent)) }
                let cv = Path { p in for (i, y) in eval.enumerated() { let q = CGPoint(x: Double(i) / 255 * W, y: (1 - y) * H); i == 0 ? p.move(to: q) : p.addLine(to: q) } }
                c.stroke(cv, with: .color(.black.opacity(0.18)), lineWidth: 3.4); c.stroke(cv, with: .color(col), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                for (i, q) in pts.enumerated() { let on = i == drag || i == sel, r = on ? 6.5 : 4.8, o = CGPoint(x: q.x * W, y: (1 - q.y) * H), e = Path(ellipseIn: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r)); c.fill(e, with: .color(on ? accent : Color(nsColor: .windowBackgroundColor))); c.stroke(e, with: .color(on ? .white : col), lineWidth: 1.8) }
            }.clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }.contentShape(Rectangle())
        .onContinuousHover { p in if case .active(let q) = p { at = CGPoint(x: max(0, min(1, q.x / W)), y: 1 - q.y / H) } else { at = nil } }
        .gesture(DragGesture(minimumDistance: 0).onChanged { d in move(d.location, W, H) }.onEnded { d in
            if let i = drag, i > 0, i < m.edit.curves[keyPath: keyp].count - 1, d.location.x < -24 || d.location.x > W + 24 || d.location.y < -24 || d.location.y > H + 24 { remove(i) }; animate { sel = drag; drag = nil } })
        .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { t in let a = m.edit.curves[keyPath: keyp]; if let i = hit(a, t.location, W, H), i > 0, i < a.count - 1 { remove(i) } })
        .accessibilityLabel("曲线").help("实心是照片原本的亮度分布，虚线是调整之后的分布")
    }
    func hit(_ a: [Pt], _ p: CGPoint, _ W: Double, _ H: Double) -> Int? { a.indices.filter { hypot(a[$0].x * W - p.x, (1 - a[$0].y) * H - p.y) < 14 }.min { hypot(a[$0].x * W - p.x, (1 - a[$0].y) * H - p.y) < hypot(a[$1].x * W - p.x, (1 - a[$1].y) * H - p.y) } }
    func remove(_ i: Int) { sel = nil; m.lastKey = ""; m.change("curve\(ch)", "删除曲线点") { if i < $0.curves[keyPath: keyp].count { $0.curves[keyPath: keyp].remove(at: i) } }; Motion.tick() }
    func move(_ p: CGPoint, _ W: Double, _ H: Double) { let q = Pt(max(0, min(1, p.x / W)), max(0, min(1, 1 - p.y / H)))
        m.change("curve\(ch)", "曲线") { e in var a = e.curves[keyPath: keyp]
            if drag == nil { if let i = hit(a, p, W, H) { drag = i } else { let i = a.firstIndex { $0.x > q.x } ?? a.count; a.insert(q, at: i); drag = i; Motion.tick() }; sel = nil }
            if let i = drag, i < a.count { let lo = i > 0 ? a[i - 1].x + 0.012 : 0, hi = i < a.count - 1 ? a[i + 1].x - 0.012 : 1; a[i] = Pt(max(lo, min(hi, q.x)), q.y) }; e.curves[keyPath: keyp] = a } }
}
