import SwiftUI
import Core

/// 专业模式的风景面板：先还原通透和颜色，再塑造光影
struct ScapePanel: View { let m: AppModel
    var body: some View { let on = m.active == AppModel.scape.id
        HeroButton(title: on ? "已处理" : "一键风景", icon: on ? "checkmark" : "mountain.2.fill", busy: m.busy.hasPrefix("正在分析")) { if on { m.dropPreset() } else { m.apply(AppModel.scape) } }.help("先还原颜色和通透，再顺着原有光线塑造明暗。力度由这张照片的雾、天空和光线决定")
        StrengthRow(m: m); SegmenterNotice(m: m)
        HStack(spacing: 6) { Tile(title: "白平衡", icon: "thermometer.medium") { m.autoWhite() }.help("自动白平衡"); Tile(title: "拉直", icon: "level") { m.level() }.help("自动拉直"); Tile(title: "去污点", icon: "circle.dotted") { m.removeDust() }.help("自动找出天空里的灰尘并去掉") }
        sec("通透", "aqi.medium", open: true, extra: [.dehaze]) { EmptyView() }
        sec("光影", "sun.max", open: true) { HStack(spacing: 6) { Tile(title: m.tool == .subject ? "完成" : "点选主体", icon: "scope", on: m.tool == .subject) { m.tool = m.tool == .subject ? .none : .subject }; if m.edit.focusAt != nil { Tile(title: "自动判断") { m.change("subject", "自动判断主体") { $0.focusAt = nil } } } } }
        sec("天空", "cloud.sun", open: true) { HStack(spacing: 6) { Tile(title: "换天空…", icon: "photo", on: m.edit.bgMode == .sky) { m.pickBg(.sky) }; if m.edit.bgMode == .sky { Tile(title: "还原") { m.change("bg0", "还原天空") { $0.bgMode = .none } } } } }
        sec("植被", "leaf", open: true) { EmptyView() }
        Card(m: m, title: "多张合成", icon: "square.stack.3d.up", open: false) { Caption("HDR、全景接片、去路人、慢门、堆栈降噪、星轨。先在底部选中多张照片。"); Button("打开合成…") { m.showMerge = true }.controlSize(.small) }
        Card(m: m, title: "风景风格", icon: "sparkles", open: true) { LookGrid(m: m, groups: ["风景"], cols: 2) }
        NaturalRow(m: m)
    }
    func sec<V: View>(_ t: String, _ icon: String, open: Bool, extra: [P] = [], @ViewBuilder more: @escaping () -> V) -> some View {
        let ps = Spec.keys(.scape).filter { $0.spec.section == t } + extra
        return Card(m: m, title: t, icon: icon, on: ps.contains { m.edit[$0] != $0.spec.def }, reset: { m.change("rs" + t, "重置\(t)") { e in for p in ps { e[p] = p.spec.def }; if t == "光影" { e.focusAt = nil } } }, open: open) { ForEach(ps, id: \.self) { p in PRow(m: m, p: p, name: p == .dehaze ? "整体去雾" : nil) }; more() }
    }
}
/// 多张合成
struct MergeSheet: View { let m: AppModel; @Environment(\.dismiss) var dismiss; @State private var k = Merge.Kind.hdr
    static let info: [Merge.Kind: (String, String)] = [.hdr: ("sun.max.trianglebadge.exclamationmark", "同一机位、不同曝光的几张，亮部暗部都保留"), .pano: ("pano", "左右转动相机连拍的几张，相邻重叠三成左右"), .clean: ("person.2.slash", "同一机位连拍 3 张以上，走动的人会消失"), .smooth: ("water.waves", "同一机位连拍多张，水流和云变柔顺"), .night: ("moon.stars", "高感光连拍多张，噪点明显减少"), .star: ("sparkles", "同一机位连拍的星空，连成星轨")]
    var body: some View { let n = m.sel.count, need = k == .clean ? 3 : 2
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) { Text("多张合成").font(.title2.weight(.bold)); Text(n > 1 ? "已选中 \(n) 张，按拍摄时间排序" : "先在底部照片栏按住 ⌘ 或 ⇧ 选中多张照片").font(.system(size: 12.5)).foregroundStyle(n > 1 ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange)) }
            HStack(spacing: 6) { ForEach(m.items.filter { m.sel.contains($0.id) }.prefix(8)) { i in if let t = m.thumbs[i.id] { Image(decorative: t, scale: 1).resizable().scaledToFill().frame(width: 50, height: 50).clipShape(.rect(cornerRadius: 8)) } }; if n > 8 { Text("+\(n - 8)").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary) } }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) { ForEach(Merge.Kind.allCases, id: \.self) { x in let on = k == x, f = Self.info[x]!
                Button { animate { k = x } } label: { HStack(alignment: .top, spacing: 11) { Image(systemName: f.0).font(.system(size: 17)).foregroundStyle(on ? AnyShapeStyle(accent) : AnyShapeStyle(.secondary)).frame(width: 26); VStack(alignment: .leading, spacing: 2) { Text(x.rawValue).font(.system(size: 13, weight: .semibold)); Text(f.1).font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true) }; Spacer(minLength: 0) }.padding(12).frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading).background(on ? accent.opacity(0.1) : fill(0.04), in: .rect(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? accent : fill(0.07), lineWidth: on ? 2 : 1)).contentShape(Rectangle()) }.buttonStyle(Press()).accessibilityLabel(x.rawValue).accessibilityAddTraits(on ? .isSelected : []) } }
            HStack(spacing: 6) { Image(systemName: "folder").foregroundStyle(.secondary); Text("保存到“\(m.mergeDir.lastPathComponent)”，16 位 TIFF，原片不变").foregroundStyle(.secondary); Button("更改…") { if let u = folder("选择合成结果保存的位置") { m.mergeDir = u } }.buttonStyle(.plain).foregroundStyle(accent) }.font(.system(size: 11.5))
            HStack { Button("取消") { dismiss() }.keyboardShortcut(.cancelAction); Spacer(); if n > 1, n < need { Text("至少需要 \(need) 张").font(.system(size: 11.5)).foregroundStyle(.orange) }; Button("开始合成") { dismiss(); m.merge(k) }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction).disabled(n < need || !m.job.isEmpty) }.controlSize(.large)
        }.padding(22).frame(width: 520) }
}
