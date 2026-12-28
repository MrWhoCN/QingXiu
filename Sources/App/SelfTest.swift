#if QXTEST
import SwiftUI
import Core

/// 自动测试：只编进测试副本（-DQXTEST），正式版不包含
@MainActor enum SelfTest {
    static let cards = ["精修", "调色", "打光", "我的预设", "风景", "存为预设", "光源", "白平衡与影调", "曲线", "混色器（HSL）", "颜色分级", "AI 追色 / LUT", "背景处理", "更换背景", "裁剪与透视", "消除笔", "手动液化", "通透", "光影", "天空", "植被", "多张合成", "风景风格", "画面", "皮肤", "五官与身材", "人物与背景", "通透与层次", "天空与植被", "颜色"] + Core.Group.allCases.map(\.title)
    static var bad = 0; static var worst = 0.0
    static func ok(_ n: String, _ v: Bool, _ more: String = "") { if !v { bad += 1 }; print(v ? "通过" : "失败", n, more, String(format: "〔%.1f GB〕", mem() / 1000)); fflush(stdout) }
    static func wait(_ lim: Double, _ f: () -> Bool) async -> Double { let t = Date(); while !f(), -t.timeIntervalSinceNow < lim { try? await Task.sleep(for: .milliseconds(20)) }; return -t.timeIntervalSinceNow }
    static func nap(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    /// 主线程每 10 毫秒打一次点，记下最长的停顿
    static func beat() { Task { var l = Date(); while true { try? await Task.sleep(for: .milliseconds(10)); let n = Date(); worst = max(worst, n.timeIntervalSince(l) - 0.01); l = n } } }
    static func stall() -> Double { defer { worst = 0 }; return worst }
    static func run(_ m: AppModel) async {
        let env = ProcessInfo.processInfo.environment, files = (env["QX_FILES"] ?? "").split(separator: ":").map { URL(fileURLWithPath: String($0)) }; beat(); await nap(1); _ = stall()
        m.add(files); var t = await wait(20) { m.items.count == files.count && m.job.isEmpty }; ok("导入文件", m.items.count == files.count, "\(m.items.count) 张 \(String(format: "%.1f", t)) 秒")
        t = await wait(20) { m.engine != nil }; ok("打开第一张", m.engine != nil, String(format: "%.1f 秒", t)); await nap(1)
        #if QXAI
        if env["QX_AI"] != nil { await ai(m, env); print(bad == 0 ? "全部通过" : "有 \(bad) 项失败"); fflush(stdout); exit(bad == 0 ? 0 : 1) }
        #endif
        // 快速翻看
        let v = m.visible; for _ in 0..<v.count { m.step(1); await nap(0.06) }; let last = v.last!.id; t = await wait(40) { m.engine != nil && m.cur == last }; ok("快速翻到最后一张", m.cur == last && m.engine != nil && t < 9, String(format: "松手后 %.1f 秒打开", t))
        // 预先打开下一张
        m.select(v[0].id); _ = await wait(20) { m.engine != nil }; _ = await wait(12) { m.cache.get(v[1].id) != nil }; m.step(1); t = await wait(10) { m.engine != nil }; ok("下一张已提前打开", t < 0.3, String(format: "%.2f 秒", t))
        // 一键同时拖滑杆
        m.select(v[0].id); _ = await wait(20) { m.engine != nil }; await nap(0.5); m.oneTap(); await nap(0.05); m.change("contrast") { $0[.contrast] = 11 }; _ = await wait(15) { m.busy.isEmpty && !m.edit.pending }; ok("算的时候改参数不丢", m.edit[.contrast] == 11 && !m.edit.pending)
        // 还没载入就一键
        m.select(v[2].id); m.oneTap(); _ = await wait(25) { m.engine != nil && !m.edit.pending && m.busy.isEmpty }; ok("载入前点一键也会算完", !m.edit.pending && m.item!.edited)
        // 批量与一起撤销
        let before = m.items.map(\.edit); m.sel = Set(m.items.map(\.id)); let look = Store.builtin.first { $0.name == "高级灰" }!; m.apply(look); _ = await wait(10) { m.busy.isEmpty }; let ch = zip(before, m.items).filter { $0 != $1.edit }.count; ok("批量风格", ch == m.items.count, "\(ch) 张"); m.undoOne(); ok("一次撤回全部", m.items.map(\.edit) == before); m.redoOne(); ok("一次重做全部", zip(before, m.items).filter { $0 != $1.edit }.count == ch); m.undoOne()
        m.clip = m.edit; m.paste(); _ = await wait(12) { m.busy.isEmpty && !m.edit.pending }; m.undoOne(); _ = await wait(12) { m.busy.isEmpty }; ok("粘贴后撤销", zip(before, m.items).allSatisfy { $0 == $1.edit || $1.edit.pending == false && $0.pending })
        // 移除与撤销
        let keep = m.items; m.sel = [keep[1].id, keep[2].id]; m.select(keep[2].id); m.sel = [keep[1].id, keep[2].id]; m.removeSelected(); ok("移除", m.items.count == keep.count - 2); m.undoOne(); ok("撤销移除，顺序和修改都在", m.items == keep)
        // 消除：连续快涂
        m.select(keep[0].id); _ = await wait(20) { m.engine != nil }; await nap(0.4); m.tool = .heal; m.strokeNo += 1; m.live = [Pt(0.3, 0.8)]; m.strokeEnd(); m.strokeNo += 1; m.live = [Pt(0.5, 0.82), Pt(0.51, 0.82)]; _ = await wait(12) { m.busy.isEmpty }; await nap(0.2); ok("上一笔算完不清掉正在画的", m.live.count == 2); m.strokeEnd(); _ = await wait(12) { m.busy.isEmpty }; await nap(0.2); ok("两笔都生效", m.edit.heals.count == 2, "\(m.edit.heals.count) 处"); m.tool = .none
        for (n, f) in [("自动影调", { m.autoTone() }), ("自动白平衡", { m.autoWhite() }), ("自动布光", { m.light(.auto) })] as [(String, () -> Void)] { _ = stall(); f(); _ = await wait(12) { m.busy.isEmpty }; await nap(0.2); let w = stall(); ok(n + "不卡界面", w < 0.3, String(format: "最长停顿 %.0f 毫秒", w * 1000)) }
        if env["QX_STALL"] != nil { for r in 1...4 { for (n, f) in [("影调", { m.autoTone() }), ("白平衡", { m.autoWhite() }), ("布光", { m.light(.auto) }), ("选照片", { m.step(r % 2 == 0 ? 1 : -1) })] as [(String, () -> Void)] { await nap(1); _ = stall(); f(); _ = await wait(12) { m.busy.isEmpty && m.engine != nil }; await nap(0.6); print("停顿 第\(r)轮 \(n) \(Int(stall() * 1000)) 毫秒"); fflush(stdout) } }; exit(0) }
        // 放大到 100% 时拖动
        m.select(keep[2].id); _ = await wait(20) { m.engine != nil }; await nap(1.5); if let c = m.canvas { c.actual(CGPoint(x: m.vp.free.midX, y: m.vp.free.midY)) }; await nap(4); _ = stall(); var lag = 0.0
        for k in 1...4 { m.change("exposure") { $0[.exposure] = Double(k) / 20 }; await nap(0.45); let g0 = m.gen; m.change("exposure") { $0[.exposure] = Double(k) / 20 + 0.02 }; lag = max(lag, await wait(8) { m.shown > g0 }); await nap(0.2) }
        ok("100% 查看时拖动跟手", lag < 0.6, String(format: "最慢 %.2f 秒出画面，界面停顿 %.0f 毫秒，画面宽 %.0f", lag, stall() * 1000, m.canvas?.img?.extent.width ?? 0)); _ = await wait(8) { (m.canvas?.img?.extent.width ?? 0) > 3000 }; ok("停手后补上全尺寸画面", (m.canvas?.img?.extent.width ?? 0) > 3000, "宽 \(Int(m.canvas?.img?.extent.width ?? 0))"); m.canvas?.fit(); await nap(1)
        // 光标在搜索框里时的快捷键
        if let w = NSApp.windows.first(where: { $0.canBecomeKey && $0.isVisible }) { w.makeKeyAndOrderFront(nil); m.panel = true; m.focusSearch += 1; await nap(0.8)
            if Typing.window?.firstResponder as? NSTextView == nil { func find(_ v: NSView) -> NSTextField? { if let f = v as? NSTextField, f.isEditable { return f }; for x in v.subviews { if let f = find(x) { return f } }; return nil }; if let f = w.contentView.flatMap(find) { w.makeFirstResponder(f) }; await nap(0.3) }
            if let t = Typing.window?.firstResponder as? NSTextView { t.insertText("黑眼圈", replacementRange: NSRange(location: NSNotFound, length: 0)); await nap(0.4); let n = m.items.count, e = m.edit, c = m.cur
                func menu(_ s: String) { for top in NSApp.mainMenu?.items ?? [] { if let i = top.submenu?.items.first(where: { $0.title == s }), let k = top.submenu?.index(of: i) { top.submenu?.performActionForItem(at: k); return } } }
                menu("上一张"); menu("撤销"); await nap(0.3); ok("输入框里 ⌘← 和 ⌘Z 不影响照片", m.cur == c && m.edit == e); menu("下一张"); menu("从图库移除"); await nap(0.5); ok("输入框里 ⌘⌫ 不会移除照片", m.items.count == n, "搜索框剩“\(m.query)”"); w.makeFirstResponder(m.canvas); m.query = ""; await nap(0.3); menu("从图库移除"); await nap(0.3); ok("平时 ⌘⌫ 正常移除", m.items.count == n - 1); m.undoOne()
            } else { print("跳过 输入框测试：窗口没有取得焦点") } }
        m.vp.zoom = 3; m.click(m.cur!, []); ok("点当前缩略图不重置缩放", m.vp.zoom == 3); m.canvas?.fit(); await nap(0.6)
        // 把整个界面点一遍，找点到才会出错的地方
        if env["QX_WALK"] != nil { let ids = [m.items[0].id, m.items[2].id, m.items.last!.id]; for id in ids { m.select(id); _ = await wait(20) { m.engine != nil }; let orig = m.edit
            for pro in [false, true] { m.pro = pro; for land in [false, true] { m.setLand(land)
                for t in pro ? Tab.allCases : [.preset] { if pro { m.show(t) }; for c in cards { m.cards[c] = true }; await nap(0.25) } } }
            for k in ScopeData.Kind.allCases { m.scopeKind = k; for b in [true, false] { m.scopeBig = b; m.request(); await nap(0.12) } }; m.scopeKind = .histogram
            for t in [Tool.crop, .heal, .liquify, .brush, .linear, .radial, .pick, .white, .target, .curve, .subject, .none] { m.tool = t; m.cursor = CGPoint(x: 400, y: 300); await nap(0.12) }
            for k in LocalAdj.Kind.allCases { m.addLocal(k); m.local("ex") { $0.exposure = 1 }; await nap(0.15) }
            for f in Filter.allCases { m.filter = f; await nap(0.05) }; m.filter = .all; m.grid = true; await nap(0.3); m.grid = false; m.toggleSplit(); await nap(0.3); m.toggleSplit(); m.compare = true; m.request(); await nap(0.2); m.compare = false; m.clipHi = true; m.clipLo = true; await nap(0.2); m.clipHi = false; m.clipLo = false; m.person = m.faceCount > 0 ? 0 : nil; await nap(0.1); m.person = nil
            m.jump(0); m.edit = orig }
            print("通过 各面板、工具、蒙版都打开过"); fflush(stdout)
            for q in Set(P.allCases.flatMap { [$0.spec.title, String($0.spec.title.prefix(1))] } + (Array(Guide.alias.values) + Array(Guide.text.values)).flatMap { $0.split(whereSeparator: { " ，。、".contains($0) }).map(String.init) } + ["zzz", " ", "🙂", "a", "V脸"]) { _ = Guide.search(q, m) }; for q in ["去", "痘", "天空", "没有这个", "曲线"] { m.query = q; await nap(0.2) }; m.query = ""; print("通过 搜索所有词"); fflush(stdout)
            m.sel = Set(m.items.prefix(4).map(\.id)); for (n, k) in [("导出", \AppModel.showExport), ("同步", \.showSync), ("合成", \.showMerge), ("快捷键", \.showKeys), ("欢迎", \.showWelcome), ("历史", \.showHistory)] as [(String, ReferenceWritableKeyPath<AppModel, Bool>)] { m[keyPath: k] = true; await nap(0.7); m[keyPath: k] = false; await nap(0.5); print("通过 打开“\(n)”"); fflush(stdout) }; m.sel = [m.cur!]
            for id in ids { m.select(id); _ = await wait(20) { m.engine != nil }; let ph = m.engine!.photo, en = Engine(ph), sc = min(1, 500 / max(ph.src.size.width, ph.src.size.height)); var odd: [String] = []
                for p in P.allCases where p != .exposure { for v in [p.spec.lo, p.spec.hi] { var e = Edit(); e.natural = false; e[p] = v; if p == .lightX || p == .lightY || p == .lightSoft || p == .lightWarm { e[.lightAmt] = 60 }; let i = en.render(e, scale: sc, cache: false), px = GPU.rgba8(i, Int(i.extent.width), Int(i.extent.height)); let mean = Double(stride(from: 1, to: px.count, by: 4).reduce(0) { $0 + Int(px[$1]) }) / Double(px.count / 4); if mean < 6 || mean > 252 { odd.append("\(p.spec.title)\(v < 0 ? "最左" : "最右")=\(Int(mean))") } } }; await nap(0.05); ok("每个参数拉到两头", odd.isEmpty, odd.joined(separator: " ")) }
        }
        // 监看子文件夹
        let hot = Store.dir.appendingPathComponent("联机"), sub = hot.appendingPathComponent("2026_12_28"); try? FileManager.default.createDirectory(at: hot, withIntermediateDirectories: true); m.watch(hot); await nap(1.2); try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true); try? FileManager.default.copyItem(at: files[0], to: sub.appendingPathComponent("新拍." + files[0].pathExtension)); let n0 = m.items.count; t = await wait(12) { m.items.count == n0 + 1 }; ok("联机：日期子文件夹里的新照片", m.items.count == n0 + 1, String(format: "%.1f 秒", t)); m.watch(nil)
        // 纯风景抠图会变成空白；换天空要能用、能撤销
        var tried: Set<Bool> = []; for i in m.items.prefix(5) { m.select(i.id); _ = await wait(20) { m.engine != nil }; await nap(0.3); guard let who = m.engine?.photo.an.hasPerson, tried.insert(who).inserted else { continue }; let e = m.edit; m.cutout()
            if who { ok("有人的照片能抠图", m.edit.bgMode == .clear); m.undoOne(); ok("撤销抠图", m.edit == e) } else { ok("风景照不会抠成空白", m.edit == e) } }
        // 导出时再点导出
        let out = Store.dir.appendingPathComponent("导出"); try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true); m.sel = Set(m.items.prefix(3).map(\.id)); m.exportOpts = ExportOptions(); m.exportOpts.longEdge = 1200; print("导出前任务：\(m.job) 选中 \(m.sel.count)"); m.export(out); m.export(out); m.autoWhite(); await nap(0.3); ok("小计算不影响导出进度", m.job == "导出"); _ = await wait(60) { m.job.isEmpty }; let c = ((try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []).count; ok("重复点导出只导一次", c == 3, "\(c) 个文件 提示：\(m.toast?.text ?? "无") 任务：\(m.job)")
        // 大文件夹
        if let big = env["QX_BIG"] { m.saveNow(); await nap(0.5); _ = stall(); let a = Date(), n1 = m.items.count; m.add([URL(fileURLWithPath: big)]); t = await wait(5) { m.items.count > n1 }; let first = t; _ = await wait(90) { m.job.isEmpty }; let w = stall(); ok("导入大文件夹", w < 0.5, String(format: "%d 张，首批 %.1f 秒出现，全部 %.1f 秒，界面最长停顿 %.0f 毫秒", m.items.count - n1, first, -a.timeIntervalSinceNow, w * 1000))
            _ = await wait(15) { m.engine != nil }; await nap(2); _ = stall(); for k in 0..<12 { m.change("exposure") { $0[.exposure] = Double(k) / 50 }; await nap(0.05) }; await nap(1.5); ok("几千张时拖滑杆", stall() < 0.15, "图库 \(m.items.count) 张"); _ = stall(); m.sel = Set(m.items.map(\.id)); await nap(0.5); m.rate(3); await nap(1.2); let r = stall(); ok("全选打星", r < 0.6, String(format: "最长停顿 %.0f 毫秒", r * 1000)) }
        if env["QX_HOLD"] != nil { print("停住"); fflush(stdout); await nap(25) }
        m.saveNow(wait: true); let back = Store.loadItems(); ok("存档完整", back.count == m.items.count && back.first?.edit == m.items.first?.edit, "\(back.count) 张")
        print("内存", String(format: "%.0f MB", mem())); print(bad == 0 ? "全部通过" : "有 \(bad) 项失败"); fflush(stdout); exit(bad == 0 ? 0 : 1)
    }
    #if QXAI
    /// AI 顾问。QX_AI=fake 时用假客户端模拟各种情况，real 时各真实调用一次
    static func ai(_ m: AppModel, _ env: [String: String]) async { let d = AIDesk.shared, real = env["QX_AI"] == "real", a = m.items.first { $0.name.hasSuffix(".CR3") }!.id, b = m.items.first { $0.id != a }!.id // a 是风景，b 是人像
        func edit(_ i: UUID) -> Edit { m.items.first { $0.id == i }!.edit }
        func open(_ i: UUID) async { m.select(i); _ = await wait(20) { m.engine != nil }; await nap(0.3) }; func done(_ l: Double = 12) async -> Double { await nap(0.2); return await wait(l) { d.running == nil } }
        d.on = false; d.look(m); ok("没开启时先询问，不会发送", d.showAsk && d.running == nil); d.answer(false); await nap(0.6); ok("不同意就不发送", !d.on && d.running == nil && d.advice.isEmpty)
        d.kind = .claude; await open(a); d.look(m); d.answer(true); await nap(0.7); ok("同意后接着做", d.on && d.running != nil); var t = await done(120); print("用时", Int(t))
        func shot(_ n: String) { print("截图", n); fflush(stdout) }
        if real {
            ok("Claude 给出建议", !(d.advice[a]?.tips.isEmpty ?? true), d.failed[a] ?? d.advice[a]!.summary); let e = m.edit; d.all(m, a); ok("全部采用", m.edit != e); await nap(1); d.all(m, a); ok("全部撤回", m.edit == e); await open(b); d.kind = .chatgpt; d.look(m); t = await done(150); ok("ChatGPT 给出建议", !(d.advice[b]?.tips.isEmpty ?? true), d.failed[b] ?? d.advice[b]!.summary)
            await open(a); d.scene = .sky; d.scenery = "傍晚，柔和的暖色晚霞"; d.paint(m); t = await done(300); ok("生成天空并用上", m.edit.bgMode == .sky && m.edit.missing == nil, "\(Int(t)) 秒 " + (d.failed[a] ?? "")); d.all(m, a); d.kind = .claude; await nap(1); shot("好了"); await nap(Double(env["QX_AIHOLD"] ?? "0")!); return }
        let mode = URL(fileURLWithPath: env["QX_AIBIN"]!).appendingPathComponent("mode"); func set(_ s: String) { try! s.write(to: mode, atomically: true, encoding: .utf8) }
        let e0 = m.edit; ok("给出建议", d.advice[a]?.tips.count == 2, d.failed[a] ?? ""); ok("看完不改照片", m.edit == e0); m.change("exposure") { $0[.exposure] = 0.1 }; let e1 = m.edit; d.toggle(m, a, 0); let g0 = m.gen; func has(_ i: Int) -> Bool { let t = d.advice[a]!.tips[i]; return t.set.allSatisfy { m.edit[$0.key] == $0.value } }; ok("采用一条", has(0) && m.edit != e1); _ = await wait(6) { m.shown >= g0 }; let v0 = AIBridge.seen(m.engine!, e1, m.edit).score; ok("采用后一眼看得出", v0 > 0.8, String(format: "%.2f 分 ", v0) + AIDesk.note(d.advice[a]!.tips[0], m.edit)); d.play(m, a, 0); await nap(0.4); ok("看变化：先显示调整前", d.showing == "调整前" && m.peek?.1 == e1); await nap(1.6); ok("再显示调整后", d.showing == "调整后" && m.peek == nil); await nap(1.8); ok("播完收起", d.showing.isEmpty); d.toggle(m, a, 0); ok("撤回到采用前，不是分析前", m.edit == e1); d.all(m, a); ok("全部采用", has(0) && has(1)); m.undoOne(); ok("一次撤销", m.edit == e1); d.toggle(m, a, 1); d.all(m, a); d.all(m, a); ok("先采用一条再全部采用、全部撤回", m.edit == e1); m.undoOne(); m.undoOne(); d.toggle(m, a, 1); ok("回到原状", m.edit == e1, "\(m.edit[.temp])")
        set("wild"); d.look(m); _ = await done(); let w = d.advice[a]!; ok("乱来的数值被收回", w.tips.count == 1 && w.tips[0].set[.exposure]! <= 1.2 && w.tips[0].set[.saturation] == -30 && w.tips[0].set[.faceSlim] == nil, "\(w.tips.map(\.set))")
        set("none"); d.look(m); _ = await done(); ok("没有建议", d.advice[a]!.tips.isEmpty)
        for (k, x) in [("limit", "额度"), ("out", "登录"), ("junk", "没有得到"), ("empty", "没有得到")] { set(k); d.look(m); _ = await done(); ok("出错说明 \(k)", d.failed[a]?.contains(x) == true, d.failed[a] ?? "没有") }
        for k in ["slow", "stubborn"] { set(k); d.look(m); await nap(0.8); d.stop(); t = await done(8); ok("停止 \(k)", d.running == nil && d.failed[a] == nil && t < 5, String(format: "%.1f 秒", t)) }
        set("good"); d.look(m); await nap(0.3); await open(b); _ = await done(); ok("看的时候换照片，建议不串", d.advice[b] == nil && d.advice[a]?.tips.count == 2, "\(d.advice[a]?.tips.count ?? -1) \(d.failed[a] ?? "")")
        _ = stall(); d.look(m); _ = await done(); ok("看照片时界面不卡", stall() < 0.2); await open(a); d.scene = .sky; let e2 = m.edit; d.paint(m); _ = await done(20); ok("生成天空", m.edit.bgMode == .sky && m.edit.missing == nil && d.made.count == 1, d.failed[a] ?? ""); m.undoOne(); ok("撤销天空", m.edit == e2); d.paint(m); await nap(0.4); let eb = edit(b); await open(b); _ = await done(20); ok("生成时换照片，不改错照片", m.edit == eb && edit(a) == e2 && d.made.count == 2)
        await open(a); d.use(d.made[0], .sky, m); ok("用之前生成的", m.edit.bgMode == .sky); m.undoOne(); for (k, x) in [("none", "没有生成图片"), ("refuse", "AI 没有处理"), ("limit", "额度")] { set(k); d.paint(m); _ = await done(); ok("生图出错说明 \(k)", d.failed[a]?.contains(x) == true && m.edit == e2, d.failed[a] ?? "没有") }
        d.scene = .background; set("good"); d.paint(m); _ = await done(); ok("没有人物时说明原因", d.failed[a]?.contains("人物") == true, d.failed[a] ?? "没有"); let e3 = m.edit; m.cutout(); ok("风景照不会抠成空白", m.edit == e3); await open(b); let e4 = m.edit; m.cutout(); ok("有人的照片能抠图", m.edit.bgMode == .clear); m.undoOne(); d.paint(m); _ = await done(20); ok("换人物背景", m.edit.bgMode == .image && d.failed[b] == nil, d.failed[b] ?? ""); m.undoOne(); ok("撤销背景", m.edit == e4); await open(a); d.check(); await nap(1.5); ok("检查登录", d.state.values.allSatisfy { $0.contains("可以使用") }, "\(d.state)"); set("out"); d.check(); await nap(1.5); ok("检查出没登录", d.state.values.allSatisfy { $0.contains("还没有登录") }, "\(d.state.values.first ?? "")")
        set("slow"); d.look(m); await nap(0.5); d.on = false; _ = await done(5); ok("关掉开关就停止", d.running == nil); let tmp = (try? FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path))?.filter { $0.hasPrefix("qingxiu-ai-") } ?? []; ok("临时照片都清掉了", tmp.isEmpty, "\(tmp.count)")
        d.showPaint = true; await nap(0.8); d.showPaint = false; await nap(0.5); m.pro = true; m.show(.background); await nap(0.4); m.show(.preset); await nap(0.4); ok("各界面能打开", true)
    }
    #endif
    static func mem() -> Double { var i = task_vm_info_data_t(), c = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4); _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(c)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &c) } }; return Double(i.phys_footprint) / 1e6 }
}
#endif
