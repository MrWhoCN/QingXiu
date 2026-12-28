import SwiftUI
import Core

/// 空图库：告诉用户第一步做什么
struct EmptyLibrary: View { let m: AppModel; let hot: Bool; @State var float = false
    var body: some View { VStack(spacing: 18) {
        ZStack { ForEach(0..<3) { card($0) } }.frame(height: 150).animation(Motion.bouncy, value: hot)
        Text(hot ? "松开即可导入" : "把照片拖到这里").font(.system(size: 26, weight: .bold)).contentTransition(.opacity)
        Text("也可以拖整个文件夹。支持佳能、尼康、索尼、富士等相机的 RAW，以及 JPEG、HEIC、PNG、TIFF、WebP、AVIF、PSD 等格式。\n所有处理都在这台 Mac 上完成，原片永远不会被改动。").font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
        Button { m.importPanel() } label: { Label("选择照片", systemImage: "photo.badge.plus").font(.system(size: 14, weight: .semibold)).padding(.horizontal, 14).frame(height: 26) }.buttonStyle(.glassProminent).controlSize(.large)
    }.frame(maxWidth: .infinity, maxHeight: .infinity).onAppear { if !Motion.reduced { withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { float = true } } } }
}
extension EmptyLibrary {
    func card(_ i: Int) -> some View {
        let c: [Color] = [[.orange, .pink], [.blue, .teal], [.purple, .indigo]][i], icon = ["person.crop.rectangle", "mountain.2", "camera.macro"][i], d = Double(i - 1), spread = hot ? 74.0 : 54.0, lift = abs(d) * 8 + (float ? -4 : 4)
        return RoundedRectangle(cornerRadius: 14, style: .continuous).fill(LinearGradient(colors: c, startPoint: .topLeading, endPoint: .bottomTrailing)).opacity(0.9).frame(width: 92, height: 118)
            .overlay(Image(systemName: icon).font(.system(size: 28, weight: .light)).foregroundStyle(.white.opacity(0.9)))
            .rotationEffect(.degrees(d * (hot ? 16 : 10))).offset(x: d * spread, y: lift).shadow(color: .black.opacity(0.18), radius: 10, y: 6)
    }
}
struct Thumb: View { let m: AppModel; let it: Item; var h = 62.0; @State private var hover = false
    var body: some View { let on = m.cur == it.id, sel = m.sel.contains(it.id)
        Button { m.click(it.id, NSEvent.modifierFlags) } label: {
            ZStack(alignment: .bottomLeading) {
                if let t = m.thumbs[it.id] { Image(decorative: t, scale: 1).resizable().scaledToFill().frame(width: h * min(1.5, max(0.62, Double(t.width) / Double(t.height))), height: h).clipped().transition(.opacity) } else { Rectangle().fill(fill(0.08)).frame(width: h * 0.7, height: h).overlay { if m.unreadable.contains(it.id) { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) } else { ProgressView().controlSize(.mini) } } }
                badge.padding(4)
            }.clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous)).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(on ? accent : sel ? .white.opacity(0.85) : fill(0.1), lineWidth: on ? 3 : sel ? 2 : 0.5)).opacity(it.flag == .reject ? 0.4 : 1).scaleEffect(on ? 1.04 : hover ? 1.02 : 1).shadow(color: .black.opacity(on ? 0.25 : 0), radius: 5, y: 2)
        }.buttonStyle(.plain).onHover { x in animate(.easeOut(duration: 0.14)) { hover = x } }.animation(Motion.snappy, value: on).help(it.name).accessibilityLabel(it.name).accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).task(id: m.thumbs[it.id] == nil && !m.unreadable.contains(it.id)) { m.wantThumb(it.id) }
        .contextMenu { Button("标记为选中") { m.click(it.id, []); m.flag(.pick) }; Button("标记为排除") { m.click(it.id, []); m.flag(.reject) }; Divider(); Button("复制修图参数") { m.clip = it.edit; m.say("已复制修图参数", "doc.on.doc.fill") }; Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([it.url]) }; Divider(); Button("从图库移除") { m.click(it.id, []); m.removeSelected() } } }
    @ViewBuilder var badge: some View { let q = it.cull?.issues.first
        if it.flag != .none || it.rating > 0 || it.edited || it.cull?.best == true || q != nil { HStack(spacing: 3) { if it.flag == .pick { Image(systemName: "flag.fill").foregroundStyle(.green) } else if it.flag == .reject { Image(systemName: "xmark").foregroundStyle(.red) }; if it.rating > 0 { Text("★\(it.rating)").foregroundStyle(.yellow) }; if it.edited { Image(systemName: "wand.and.stars").foregroundStyle(.white) }; if it.cull?.best == true { Text("最佳").foregroundStyle(.green) }; if let q { Text(q).foregroundStyle(.orange) } }.font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2.5).background(.black.opacity(0.6), in: Capsule()) } }
}
/// 底部照片栏
struct Strip: View { @Bindable var m: AppModel
    var body: some View { VStack(spacing: 6) {
        HStack(spacing: 10) {
            Menu { ForEach(Filter.allCases, id: \.self) { f in Button((m.filter == f ? "✓ " : "") + f.rawValue) { animate { m.filter = f } } } } label: { HStack(spacing: 4) { Image(systemName: "line.3.horizontal.decrease"); Text(m.filter.rawValue) }.font(.system(size: 11.5, weight: .medium)) }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("筛选照片")
            Text("\(m.visible.count) 张" + (m.sel.count > 1 ? "，已选 \(m.sel.count)" : "")).font(.system(size: 11.5)).foregroundStyle(.secondary).contentTransition(.numericText())
            if m.visible.count > 1 { Button(m.sel.count == m.visible.count ? "取消全选" : "全选") { animate { m.sel = m.sel.count == m.visible.count ? Set([m.cur].compactMap { $0 }) : Set(m.visible.map(\.id)) } }.buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 11.5)) }
            if m.sel.count > 1 { Button { m.showSync = true } label: { Label("把当前效果用到这 \(m.sel.count) 张", systemImage: "square.on.square") }.buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 11.5, weight: .medium)).transition(.opacity); Button { m.showMerge = true } label: { Label("合成", systemImage: "square.stack.3d.up") }.buttonStyle(.plain).foregroundStyle(accent).font(.system(size: 11.5, weight: .medium)).help("HDR、全景接片、去路人、慢门、降噪、星轨").transition(.opacity) }
            Spacer()
            HStack(spacing: 2) { ForEach(1..<6) { n in let on = (m.item?.rating ?? 0) >= n; Button { animate(Motion.bouncy) { m.rate(n) } } label: { Image(systemName: on ? "star.fill" : "star").font(.system(size: 11)).foregroundStyle(on ? AnyShapeStyle(.yellow) : AnyShapeStyle(.tertiary)).frame(width: 15, height: 18).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("\(n) 星") } }
            Button { animate { m.flag(.pick) } } label: { Image(systemName: m.item?.flag == .pick ? "flag.fill" : "flag").foregroundStyle(m.item?.flag == .pick ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary)) }.buttonStyle(.plain).help("标记为选中 ⌘P").accessibilityLabel("标记选中"); Button { animate { m.flag(.reject) } } label: { Image(systemName: m.item?.flag == .reject ? "xmark.circle.fill" : "xmark.circle").foregroundStyle(m.item?.flag == .reject ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)) }.buttonStyle(.plain).help("排除 ⌥⌘X").accessibilityLabel("标记排除")
            Button { animate(Motion.smooth) { m.grid.toggle() } } label: { Image(systemName: m.grid ? "photo" : "square.grid.3x3").foregroundStyle(.secondary) }.buttonStyle(.plain).help("网格浏览 ⌘G").accessibilityLabel("网格浏览")
        }.frame(height: 18).padding(.horizontal, 6)
        ScrollViewReader { r in ScrollView(.horizontal, showsIndicators: false) { LazyHStack(spacing: 7) { ForEach(m.visible) { Thumb(m: m, it: $0).id($0.id) } }.padding(.horizontal, 6).padding(.vertical, 3) }.frame(height: 68).onChange(of: m.cur) { if let c = m.cur { withAnimation(Motion.smooth) { r.scrollTo(c, anchor: .center) } } } }
    }.padding(.horizontal, 8).padding(.top, 9).padding(.bottom, 7).glassPanel(20) }
}
struct GridView: View { let m: AppModel
    var body: some View { ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 16)], spacing: 16) { ForEach(m.visible) { it in VStack(spacing: 6) { Thumb(m: m, it: it, h: 170); Text(it.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }.simultaneousGesture(TapGesture(count: 2).onEnded { m.click(it.id, []); animate(Motion.smooth) { m.grid = false } }) } }.padding(.horizontal, 24).padding(.top, 14).padding(.bottom, 150).padding(.trailing, m.panel ? 336 : 0) }.background(.background) } }
struct SyncSheet: View { @Bindable var m: AppModel; @Environment(\.dismiss) var dismiss
    var body: some View { VStack(alignment: .leading, spacing: 14) { Label("把当前效果用到其他 \(max(0, m.sel.count - 1)) 张", systemImage: "square.on.square").font(.title3.weight(.semibold)); Caption("皮肤和打光会按每张照片各自的情况重新计算。消除、液化、画笔蒙版只属于单张照片，不会同步。"); PartPicker(parts: $m.syncParts).padding(12).background(fill(0.05), in: .rect(cornerRadius: 12))
        HStack { Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction); Button("应用到 \(max(0, m.sel.count - 1)) 张") { m.sync(); dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.glassProminent).disabled(m.sel.count < 2 || m.syncParts.isEmpty) } }.padding(22).frame(width: 380) } }

/// 历史记录与版本
struct HistoryPanel: View { @Bindable var m: AppModel
    var body: some View { let c = m.cur, u = c.flatMap { m.undo[$0] } ?? [], r = c.flatMap { m.redo[$0] } ?? [], _ = c.flatMap { m.steps[$0] }
        VStack(alignment: .leading, spacing: 10) {
            HStack { Text("版本").font(.system(size: 13, weight: .semibold)); Spacer(); Button { m.addVersion() } label: { Label("保存当前效果", systemImage: "plus") }.controlSize(.small) }
            if let vs = m.item?.versions, !vs.isEmpty { VStack(spacing: 3) { ForEach(vs) { v in HStack { Image(systemName: v.edit == m.edit ? "checkmark.circle.fill" : "square.on.square").foregroundStyle(v.edit == m.edit ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary)); Text(v.name); Spacer(); Text(v.date, format: .dateTime.hour().minute()).foregroundStyle(.tertiary); Button { animate { m.dropVersion(v) } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }.buttonStyle(.plain).foregroundStyle(.tertiary).accessibilityLabel("删除版本") }.font(.system(size: 12)).padding(.horizontal, 9).frame(height: 28).background(fill(0.05), in: .rect(cornerRadius: 8)).contentShape(Rectangle()).onTapGesture { m.useVersion(v) } } } } else { Caption("给同一张照片存几个不同的效果，随时切换比较。") }
            Divider(); Text("操作记录").font(.system(size: 13, weight: .semibold))
            ScrollViewReader { sr in ScrollView { VStack(spacing: 1) { row(0, "打开照片", "photo", u.count); ForEach(Array((u.map(\.title) + r.reversed().map(\.title)).enumerated()), id: \.offset) { i, t in row(i + 1, t, "slider.horizontal.3", u.count) } } }.frame(height: min(280, Double(u.count + r.count + 1) * 27 + 4)).onAppear { sr.scrollTo(u.count, anchor: .center) } }
            Button("恢复原图") { m.resetAll() }.controlSize(.small).disabled(m.edit == Edit())
        }.padding(16).frame(width: 290) }
    func row(_ i: Int, _ t: String, _ ic: String, _ now: Int) -> some View { Button { animate { m.jump(i) } } label: { HStack(spacing: 8) { Image(systemName: i == now ? "circle.inset.filled" : ic).font(.system(size: 10.5)).frame(width: 14).foregroundStyle(i == now ? AnyShapeStyle(accent) : AnyShapeStyle(.tertiary)); Text(t).font(.system(size: 12, weight: i == now ? .semibold : .regular)); Spacer() }.foregroundStyle(i > now ? .tertiary : .primary).padding(.horizontal, 8).frame(height: 26).background(i == now ? accent.opacity(0.14) : .clear, in: .rect(cornerRadius: 7)).contentShape(Rectangle()) }.buttonStyle(.plain).id(i) }
}
