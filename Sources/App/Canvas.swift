import SwiftUI
import MetalKit
import Core
import CoreImage

final class CanvasView: MTKView, MTKViewDelegate {
    unowned let m: AppModel; var img: CIImage?, orig: CIImage?, last: CGPoint = .zero, grab = "", grabRect: [Double] = [], grabPt = Pt(0, 0), space = false
    // 动画：视口移动与切换照片的淡入
    private var link: CADisplayLink?, from = Viewport(), to: Viewport?, t0 = 0.0, dur = 0.34, prev: CIImage?, prevFrame = CGRect.zero, fade0 = 0.0, fadeDur = 0.26; var fadeNext = false
    init(_ m: AppModel) { self.m = m; super.init(frame: .zero, device: GPU.device); delegate = self; isPaused = true; enableSetNeedsDisplay = false; framebufferOnly = false; colorPixelFormat = .bgr10a2Unorm
        (layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.displayP3); m.canvas = self }
    required init(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }; override var acceptsFirstResponder: Bool { true }
    func show(_ i: CIImage?, _ o: CIImage?, fade: Bool = false) {
        if (fade || fadeNext), let old = img, i != nil, !Motion.reduced { prev = old; prevFrame = drawnFrame; fade0 = CACurrentMediaTime(); start() }
        if !fade { fadeNext = false }; img = i; orig = o; redraw() }
    /// 自己安排重绘：同一轮事件里多次请求只画一次
    private var pending = false
    func redraw() { if pending { return }; pending = true; DispatchQueue.main.async { [weak self] in guard let s = self else { return }; s.pending = false; if s.window != nil { s.draw() } } }
    /// 按着 \ 或空格时切到别的软件，松开的消息收不到，要自己复位
    @objc private func resign() { space = false; if m.compare { m.compare = false; m.request() } }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil); if window != nil { NotificationCenter.default.addObserver(self, selector: #selector(resign), name: NSWindow.didResignKeyNotification, object: window); m.canvas = self; if img == nil { m.showThumb() }; redraw() } }
    private var drawnFrame = CGRect.zero
    private func start() { if link == nil { link = displayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in if self?.link != nil { self?.tick() } } } // 窗口被遮住时屏幕刷新回调会停，到点直接收尾
    @objc private func tick() { let now = CACurrentMediaTime(); var busy = false
        if let e = to { let k = min(1, (now - t0) / dur), s = 1 - pow(1 - k, 3.4); var v = e; v.image = m.vp.image; v.view = m.vp.view; v.backing = m.vp.backing; func mix(_ a: Double, _ b: Double) -> Double { a + (b - a) * s }
            v.zoom = exp(mix(log(from.zoom), log(e.zoom))); v.pan = CGSize(width: mix(from.pan.width, e.pan.width), height: mix(from.pan.height, e.pan.height)); v.inset = Insets(top: mix(from.inset.top, e.inset.top), left: mix(from.inset.left, e.inset.left), bottom: mix(from.inset.bottom, e.inset.bottom), right: mix(from.inset.right, e.inset.right)); m.vp = v; if k >= 1 { to = nil; m.request() } else { busy = true } }
        if prev != nil { if now - fade0 > fadeDur { prev = nil } else { busy = true } }
        redraw(); if !busy { link?.invalidate(); link = nil } }
    /// 平滑移动到目标视口
    func glide(_ f: (inout Viewport) -> Void) { var v = to ?? m.vp; v.image = m.vp.image; v.view = m.vp.view; v.backing = m.vp.backing; f(&v); if Motion.reduced || window == nil { m.vp = v; redraw(); m.request(); return }; from = m.vp; to = v; t0 = CACurrentMediaTime(); start() }
    func animate(inset i: Insets) { glide { $0.inset = i } }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); redraw() }
    /// 画布底色：跟随外观，或在设置里固定为黑、灰、白
    var backdrop: CIColor { let k = UserDefaults.standard.string(forKey: "backdrop") ?? "auto", dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua; let v: Double = switch k { case "black": 0; case "gray": 0.46; case "white": 1; default: dark ? 0.09 : 0.925 }; return CIColor(red: v, green: v, blue: v) }
    func mtkView(_ v: MTKView, drawableSizeWillChange s: CGSize) { Task { @MainActor in m.vp.view = bounds.size; m.vp.backing = Double(window?.backingScaleFactor ?? 2); redraw() } }
    func draw(in v: MTKView) {
        guard let d = currentDrawable, let cb = GPU.queue.makeCommandBuffer() else { return }; let k = d.texture.width > 0 && bounds.width > 0 ? Double(d.texture.width) / bounds.width : 2, W = Double(d.texture.width), H = Double(d.texture.height), R = CGRect(x: 0, y: 0, width: W, height: H)
        var out = CIImage(color: backdrop).cropped(to: R); drawnFrame = m.vp.frame
        func place(_ i: CIImage, _ fr: CGRect? = nil) -> CIImage { let f = fr ?? m.vp.frame, s = f.width * k / i.extent.width, t = CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY).concatenating(CGAffineTransform(scaleX: s, y: f.height * k / i.extent.height)).concatenating(CGAffineTransform(translationX: f.minX * k, y: H - f.maxY * k)); return (s > 2.5 ? i.samplingNearest() : i).transformed(by: t, highQualityDownsample: s < 0.8) }
        if let i = img { var p = place(m.compare ? orig ?? i : i); if m.split, !m.compare, let o = orig { let f = m.vp.frame, x = (f.minX + f.width * m.splitX) * k; p = place(o).cropped(to: CGRect(x: 0, y: 0, width: x, height: H)).composited(over: p) }; let full = p.composited(over: out).cropped(to: R)
            if let q = prev { let k = min(1, max(0, (CACurrentMediaTime() - fade0) / fadeDur)), a = k * k * (3 - 2 * k); out = place(q, prevFrame).composited(over: out).cropped(to: R).applyingFilter("CIDissolveTransition", parameters: ["inputTargetImage": full, "inputTime": a]).cropped(to: R) } else { out = full } }
        let dst = CIRenderDestination(width: d.texture.width, height: d.texture.height, pixelFormat: colorPixelFormat, commandBuffer: cb) { d.texture }; dst.colorSpace = CGColorSpace(name: CGColorSpace.displayP3); dst.isFlipped = true
        _ = try? GPU.screen.startTask(toRender: out, from: R, to: dst, at: .zero); cb.present(d); cb.commit()
    }
    // MARK: 鼠标
    func loc(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    override func updateTrackingAreas() { trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)) }
    override func mouseMoved(with e: NSEvent) { m.cursor = loc(e) }
    override func mouseExited(with e: NSEvent) { m.cursor = nil }
    override func scrollWheel(with e: NSEvent) { if e.modifierFlags.contains(.command) || !e.hasPreciseScrollingDeltas { zoom(1 + e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.06), loc(e)) } else if m.vp.zoom > 1.01 { pan(e.scrollingDeltaX, e.scrollingDeltaY) } }
    override func magnify(with e: NSEvent) { zoom(1 + e.magnification, loc(e)) }
    func pan(_ x: Double, _ y: Double) { to = nil; m.vp.pan.width += x; m.vp.pan.height += y; redraw() }
    func zoom(_ f: Double, _ p: CGPoint) { to = nil; let a = m.vp.norm(p); m.vp.zoom = max(0.2, min(32, m.vp.zoom * f)); let q = m.vp.point(a); m.vp.pan.width += p.x - q.x; m.vp.pan.height += p.y - q.y; redraw(); m.request() }
    func fit() { glide { $0.zoom = 1; $0.pan = .zero } }
    func actual(_ p: CGPoint) { glideZoom(1 / (m.vp.fit * m.vp.backing), at: m.vp.norm(p), to: p) }
    /// 缩放到指定倍数，并让画面上的 n 点停在 p 处
    func glideZoom(_ z: Double, at n: Pt, to p: CGPoint) { glide { v in v.zoom = max(0.2, min(32, z)); v.pan = .zero; let q = v.point(n); v.pan = CGSize(width: p.x - q.x, height: p.y - q.y) } }
    func step(_ f: Double) { let c = CGPoint(x: m.vp.free.midX, y: m.vp.free.midY); glideZoom((to ?? m.vp).zoom * f, at: m.vp.norm(c), to: c) }
    /// 放大到脸部；已经放大时回到整张
    func face() { guard let en = m.engine, let f = en.mainFace(m.person) else { m.say("没有识别到人脸", "person.crop.circle.badge.questionmark"); return }; if m.vp.zoom > 1.6 { fit(); return }
        let s = en.photo.src.size, n = Engine.toView(f.center, m.edit.crop, s), g = Engine.geometry(s, m.edit.crop), ew = f.ew * max(s.width, s.height) / max(g.out.width, g.out.height) * max(m.vp.image.width, m.vp.image.height) * m.vp.fit, c = CGPoint(x: m.vp.free.midX, y: m.vp.free.midY); glideZoom(max(1.2, min(m.vp.free.width / (ew * 3.1), m.vp.free.height / (ew * 3.9))), at: n, to: c) }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); let p = loc(e), n = m.vp.norm(p); last = p; grab = "pan"
        if e.clickCount == 2, m.tool == .none { m.vp.zoom > 1.01 ? fit() : actual(p); return }
        if m.split, m.tool == .none, abs(p.x - (m.vp.frame.minX + m.vp.frame.width * m.splitX)) < 12 { grab = "split"; return }
        if e.modifierFlags.contains(.option) || space { return }
        switch m.tool {
        case .heal, .liquify, .brush: grab = "paint"; m.strokeNo += 1; m.live = [n]
        case .pick: grab = "pick"; pick(n)
        case .subject: grab = "subject"; m.setSubject(n)
        case .white: grab = "wb"; m.pickWhite(n)
        case .target: grab = "target"; m.lastKey = ""; m.targetBegin(n)
        case .curve: grab = "curve"; m.cursor = p; m.curveBegin()
        case .crop: let r = m.edit.crop.rect; grabRect = r; grabPt = n; let tx = 14 / m.vp.frame.width, ty = 14 / m.vp.frame.height; var g = ""
            if n.y > r[1] - ty && n.y < r[1] + r[3] + ty { if abs(n.x - r[0]) < tx { g += "l" } else if abs(n.x - r[0] - r[2]) < tx { g += "r" } }; if n.x > r[0] - tx && n.x < r[0] + r[2] + tx { if abs(n.y - r[1]) < ty { g += "b" } else if abs(n.y - r[1] - r[3]) < ty { g += "t" } }
            grab = g.isEmpty ? "crop-move" : "crop-" + g
        case .linear, .radial: guard let l = m.edit.locals.first(where: { $0.id == m.localID }), let s = m.engine?.photo.src.size else { return }
            func d(_ q: Pt) -> Double { let c = m.vp.point(Engine.toView(q, m.edit.crop, s)); return hypot(c.x - p.x, c.y - p.y) }; grab = d(l.a) < 18 ? "a" : d(l.b) < 18 ? "b" : "new"; if grab == "new" { let q = m.imagePoint(n); m.local("pt") { $0.a = q; $0.b = Pt(q.x + 0.001, q.y + 0.001) }; grab = "b" }
        case .none: break }
    }
    override func mouseDragged(with e: NSEvent) {
        let p = loc(e), n = m.vp.norm(p); m.cursor = p; defer { last = p }
        switch grab {
        case "pan": pan(p.x - last.x, p.y - last.y)
        case "split": m.splitX = max(0, min(1, n.x)); redraw()
        case "paint": m.live.append(n)
        case "pick": pick(n)
        case "subject": m.setSubject(n)
        case "target": m.targetDrag(last.y - p.y)
        case "curve": m.curveMove(last.y - p.y)
        case "a": let q = m.imagePoint(n); m.local("pt") { let dx = q.x - $0.a.x, dy = q.y - $0.a.y; if $0.kind == .radial { $0.b = Pt($0.b.x + dx, $0.b.y + dy) }; $0.a = q }
        case "b": let q = m.imagePoint(n); m.local("pt") { $0.b = q }
        case let g where g.hasPrefix("crop-"): crop(String(g.dropFirst(5)), n)
        default: break }
    }
    override func mouseUp(with e: NSEvent) { if grab == "paint" { m.strokeEnd() }; grab = "" }
    func pick(_ n: Pt) { guard let i = img, n.x >= 0, n.y >= 0, n.x < 1, n.y < 1 else { return }; let x = i.extent.minX + n.x * i.extent.width, y = i.extent.minY + n.y * i.extent.height, s = 5.0
        let px = GPU.rgba8(i.transformed(by: CGAffineTransform(translationX: -x + s / 2, y: -y + s / 2)), 5, 5); var c = [0.0, 0, 0]; for k in 0..<25 { for j in 0..<3 { c[j] += Double(px[k * 4 + j]) / 25 / 255 } }; m.local("color") { $0.color = RGB(c[0], c[1], c[2]) } }
    func crop(_ g: String, _ n: Pt) {
        var r = grabRect; let dx = n.x - grabPt.x, dy = n.y - grabPt.y
        if g == "move" { r[0] = max(0, min(1 - r[2], r[0] + dx)); r[1] = max(0, min(1 - r[3], r[1] + dy)) } else {
            var x0 = r[0], y0 = r[1], x1 = r[0] + r[2], y1 = r[1] + r[3]; if g.contains("l") { x0 = max(0, min(x1 - 0.03, x0 + dx)) }; if g.contains("r") { x1 = min(1, max(x0 + 0.03, x1 + dx)) }; if g.contains("b") { y0 = max(0, min(y1 - 0.03, y0 + dy)) }; if g.contains("t") { y1 = min(1, max(y0 + 0.03, y1 + dy)) }
            if let a = m.edit.crop.ratio { let k = a / (m.vp.image.width / m.vp.image.height); var w = x1 - x0, h = y1 - y0; if g.contains("l") || g.contains("r") { h = w / k } else { w = h * k }
                let mh = g.contains("b") ? y1 : 1 - y0, mw = g.contains("l") ? x1 : 1 - x0; if h > mh { h = mh; w = h * k }; if w > mw { w = mw; h = w / k }; if g.contains("l") { x0 = x1 - w } else { x1 = x0 + w }; if g.contains("b") { y0 = y1 - h } else { y1 = y0 + h } }
            r = [x0, y0, x1 - x0, y1 - y0] }
        m.change("crop") { $0.crop.rect = r }
    }
    override func keyDown(with e: NSEvent) { if e.keyCode == 49 { space = true; NSCursor.openHand.set() } else if e.keyCode == 53, m.tool != .none { m.tool = .none } else if [123, 124].contains(Int(e.keyCode)), e.modifierFlags.isDisjoint(with: [.command, .option, .control]) { m.step(e.keyCode == 123 ? -1 : 1) } else if e.charactersIgnoringModifiers == "\\" { if !m.compare { m.compare = true; m.request() } } else { super.keyDown(with: e) } }
    override func keyUp(with e: NSEvent) { if e.keyCode == 49 { space = false; NSCursor.arrow.set() } else if e.charactersIgnoringModifiers == "\\" { m.compare = false; m.request() } else { super.keyUp(with: e) } }
}
struct CanvasHost: NSViewRepresentable { let m: AppModel; func makeNSView(context: Context) -> CanvasView { CanvasView(m) }; func updateNSView(_ v: CanvasView, context: Context) { _ = (m.compare, m.split, m.vp); v.redraw() } }

/// 画布上的辅助图形：画笔、裁剪框、渐变手柄
struct Overlays: View {
    let m: AppModel
    var body: some View {
        Canvas { c, size in
            let vp = m.vp, f = vp.frame, w = GraphicsContext.Shading.color(.white.opacity(0.9))
            if m.split && !m.compare { let x = f.minX + f.width * m.splitX, y = f.midY; c.stroke(Path { $0.move(to: CGPoint(x: x, y: f.minY)); $0.addLine(to: CGPoint(x: x, y: f.maxY)) }, with: .color(.black.opacity(0.35)), lineWidth: 3); c.stroke(Path { $0.move(to: CGPoint(x: x, y: f.minY)); $0.addLine(to: CGPoint(x: x, y: f.maxY)) }, with: w, lineWidth: 1.6)
                c.fill(Path(ellipseIn: CGRect(x: x - 15, y: y - 15, width: 30, height: 30)), with: .color(.white)); c.draw(Text(Image(systemName: "chevron.left.chevron.right")).font(.system(size: 11, weight: .bold)).foregroundStyle(.black.opacity(0.7)), at: CGPoint(x: x, y: y))
                for (t, d) in [("原图", -30.0), ("效果", 30.0)] { let r = CGRect(x: x + d - 19, y: f.minY + 12, width: 38, height: 21); c.fill(Path(roundedRect: r, cornerRadius: 10.5), with: .color(.black.opacity(0.5))); c.draw(Text(t).font(.system(size: 11, weight: .medium)).foregroundStyle(.white), at: CGPoint(x: r.midX, y: r.midY)) } }
            switch m.tool {
            case .heal, .liquify, .brush:
                let r = m.brush * max(f.width, f.height)
                if !m.live.isEmpty { var p = Path(); let q = m.live.map(vp.point); p.move(to: q[0]); q.dropFirst().forEach { p.addLine(to: $0) }; if q.count == 1 { p.addLine(to: CGPoint(x: q[0].x + 0.1, y: q[0].y)) }; c.stroke(p, with: .color(accent.opacity(0.4)), style: StrokeStyle(lineWidth: r * 2, lineCap: .round, lineJoin: .round)) }
                if let p = m.cursor { let o = Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)); c.stroke(o, with: .color(.black.opacity(0.5)), lineWidth: 2.5); c.stroke(o, with: w, lineWidth: 1) }
            case .crop:
                let r = m.edit.crop.rect, a = vp.point(Pt(r[0], r[1] + r[3])), b = vp.point(Pt(r[0] + r[2], r[1])), q = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
                var o = Path(f); o.addRect(q); c.fill(o, with: .color(.black.opacity(0.6)), style: FillStyle(eoFill: true)); c.stroke(Path(q), with: w, lineWidth: 1.5)
                func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) { c.stroke(Path { $0.move(to: CGPoint(x: q.minX + q.width * x0, y: q.minY + q.height * y0)); $0.addLine(to: CGPoint(x: q.minX + q.width * x1, y: q.minY + q.height * y1)) }, with: .color(.white.opacity(0.4)), lineWidth: 0.7) }
                switch m.cropGrid { case 0, 1: for t in m.cropGrid == 0 ? [1.0 / 3, 2.0 / 3] : [0.382, 0.618] { line(t, 0, t, 1); line(0, t, 1, t) }; case 2: line(0, 0, 1, 1); line(1, 0, 0, 1); line(0.5, 0, 0.5, 1); line(0, 0.5, 1, 0.5); default: break }
                for p in [CGPoint(x: q.minX, y: q.minY), CGPoint(x: q.maxX, y: q.minY), CGPoint(x: q.minX, y: q.maxY), CGPoint(x: q.maxX, y: q.maxY)] { c.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: w) }
            case .subject: if let q = m.edit.focusAt, let s = m.engine?.photo.src.size { let a = vp.point(Engine.toView(q, m.edit.crop, s)); for (r, o) in [(26.0, 0.9), (44, 0.45)] { c.stroke(Path(ellipseIn: CGRect(x: a.x - r, y: a.y - r, width: 2 * r, height: 2 * r)), with: .color(.white.opacity(o)), lineWidth: 1.5) }; c.fill(Path(ellipseIn: CGRect(x: a.x - 5, y: a.y - 5, width: 10, height: 10)), with: .color(accent)) }
            case .linear, .radial:
                if let l = m.edit.locals.first(where: { $0.id == m.localID }), let s = m.engine?.photo.src.size { let a = vp.point(Engine.toView(l.a, m.edit.crop, s)), b = vp.point(Engine.toView(l.b, m.edit.crop, s))
                    if m.tool == .linear { c.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: w, lineWidth: 1.2) } else { let x = abs(b.x - a.x), y = abs(b.y - a.y); c.stroke(Path(ellipseIn: CGRect(x: a.x - x, y: a.y - y, width: 2 * x, height: 2 * y)), with: w, lineWidth: 1.2) }
                    for (p, k) in [(a, 7.0), (b, 5.0)] { c.fill(Path(ellipseIn: CGRect(x: p.x - k, y: p.y - k, width: 2 * k, height: 2 * k)), with: .color(accent)); c.stroke(Path(ellipseIn: CGRect(x: p.x - k, y: p.y - k, width: 2 * k, height: 2 * k)), with: w, lineWidth: 1.2) } }
            case .white, .target, .curve: if let p = m.cursor, let q = m.scope.color(vp.norm(p)) { let r = CGRect(x: p.x + 14, y: p.y + 14, width: 26, height: 26); c.fill(Path(roundedRect: r, cornerRadius: 5), with: .color(Color(.sRGB, red: Double(q.0) / 255, green: Double(q.1) / 255, blue: Double(q.2) / 255))); c.stroke(Path(roundedRect: r, cornerRadius: 5), with: w, lineWidth: 1) }
            default: break }
        }.allowsHitTesting(false)
    }
}
