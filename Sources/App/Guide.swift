import SwiftUI
import Core

/// 每个参数的大白话说明：悬停提示、简洁模式的说明文字和功能搜索都用它
enum Guide {
    static let text: [P: String] = [
        // 打光
        .lightAmt: "新增一盏主灯的亮度，像影棚里打灯", .lightX: "灯在左边还是右边，也可以直接拖上面的小太阳", .lightY: "灯的高低，正常人像略高于头顶", .lightSoft: "越高光线越柔和，像阴天或大柔光箱", .lightWarm: "灯光偏暖黄还是偏冷白",
        .lightLift: "把人整体提亮，亮的地方少提、暗的地方多提", .lightFill: "只补暗部，减轻脸上的阴影", .lightEven: "减弱原来的强光、树影和阴阳脸", .lightRim: "给头发和肩膀加一圈光，让人从背景里跳出来", .lightBg: "把人以外的地方压暗，突出人物",
        // 皮肤
        .blemish: "去掉痘印、斑点，毛孔和纹理会保留", .darkCircle: "提亮眼下发青发暗的地方", .nasolabial: "减淡鼻翼到嘴角的纹路，不会完全抹平", .foreheadLines: "减淡额头横纹", .neckLines: "减淡脖子上的横纹",
        .smooth: "让皮肤明暗更匀，保留毛孔。30～50 最自然", .skinTexture: "往右皮肤更有质感，往左更柔和", .sculpt: "加强或减弱脸上的明暗起伏，影响立体感",
        .even: "减轻肤色斑驳，让脸、脖子颜色更接近", .whiten: "提亮肤色，越亮的地方提得越少，不会惨白", .rosy: "往右增加气色，往左减少泛红", .skinWarm: "只调皮肤的冷暖，不影响背景", .redness: "减轻红血丝、鼻翼和脸颊泛红", .oil: "减轻脸上的反光", .bodySkin: "以上效果作用到脖子、手臂、腿的比例",
        // 脸型
        .faceSmall: "整张脸等比缩小", .faceSlim: "收窄脸颊两侧", .faceNarrow: "整体变窄，更修长", .jaw: "收腮帮子，让下颌线更流畅", .cheekbone: "减少颧骨外扩", .temple: "填充凹陷的太阳穴", .chinLength: "往右下巴变长，往左变短", .forehead: "调整额头高度",
        .eyeSize: "放大眼睛，20～40 比较自然", .eyeHeight: "眼睛上下更开", .eyeWidth: "眼睛左右更长", .eyeDistance: "两眼之间的距离", .eyePosition: "眼睛整体上移或下移", .eyeTilt: "眼尾上扬或下垂",
        .noseWing: "收窄鼻翼", .noseBridge: "鼻梁变窄或变宽", .noseLength: "鼻子变短或变长", .noseTip: "鼻头变小或变大",
        .mouthSize: "嘴巴大小", .lipUpper: "上嘴唇厚薄", .lipLower: "下嘴唇厚薄", .mouthPosition: "嘴巴上移或下移，影响人中长短",
        .browPosition: "眉毛上移或下移", .browTilt: "眉尾上扬或下垂", .browDistance: "两眉之间的距离", .browThick: "眉毛粗细",
        .smile: "嘴角微微上扬，像在微笑", .smileLeft: "只调画面左侧嘴角，修正歪嘴笑", .smileRight: "只调画面右侧嘴角", .mouthClose: "嘴巴张开或合拢一点", .eyeOpen: "眼睛睁大一点，适合眯眼", .browRelax: "舒展皱着的眉头", .lift: "整体上提，改善松弛感",
        // 牙齿、眼睛
        .teethWhite: "牙齿变白，保留自然的牙色", .teethYellow: "只去黄，不改变亮度", .teethBright: "牙齿整体亮度",
        .eyeBright: "眼睛更有神", .scleraWhite: "提亮眼白", .scleraRed: "减轻眼白里的红血丝", .irisDetail: "让瞳孔纹理更清楚", .pupilSize: "放大黑眼珠", .catchlight: "在瞳孔里加一点反光", .aegyo: "眼下的卧蚕，显得更亲和", .irisColorAmt: "改变瞳孔颜色，像戴美瞳",
        // 妆容
        .lipstick: "给嘴唇上色，保留唇纹", .lipGloss: "嘴唇水润反光", .blush: "脸颊腮红", .brow: "加深原有眉毛，保留毛流", .eyeshadow: "上眼皮的眼影", .eyeliner: "顺着睫毛根部加深", .lashes: "加深加密原有睫毛", .contour: "压暗脸侧和鼻侧，让脸更立体", .highlight: "提亮鼻梁、额头和颧骨",
        // 头发
        .hairColor: "改变发色，保留发丝明暗", .hairShine: "头发更有光泽", .hairSmooth: "让头发更顺，减少毛躁", .hairShadow: "提亮头发暗部，看得清层次", .hairDark: "头发变黑", .hairVolume: "头发更蓬松", .hairTop: "头顶更高，显脸小", .hairline: "填补发际线稀疏处", .flyaway: "清理头部周围的碎发",
        // 手脚
        .handSmooth: "手部皮肤更细腻", .handWhiten: "手部提亮", .handRed: "减轻手指关节发红", .handVein: "减淡手背青筋和细纹", .fingerSlim: "手指变细", .fingerLong: "手指变长", .nailColorAmt: "给指甲上色",
        .footSmooth: "脚部皮肤更细腻", .footWhiten: "脚部提亮", .footRed: "减轻脚部发红", .ankleSlim: "脚踝变细", .footSlim: "脚变窄", .footSmall: "脚的大小",
        // 身体
        .bodySlim: "全身一起变瘦，背景线条不会弯", .headSmall: "头身比更好", .legLong: "拉长双腿，显高", .waist: "收腰", .hip: "收胯部", .armSlim: "手臂变细", .thighSlim: "大腿变细", .calfSlim: "小腿变细", .shoulder: "肩膀宽窄", .shoulderSquare: "肩线更平直", .neckLong: "脖子更修长", .neckSlim: "脖子变细",
        .wrinkle: "减轻衣服上的褶皱", .clothClarity: "衣服纹理更清楚或更柔和",
        // 风景
        .farClear: "只处理远处的雾，近景不变。往左可以加雾", .hazeTone: "远山和雾偏暖还是偏冷。去雾后还觉得蓝，就往右一点", .relief: "让山脊、云和地形一层一层分开", .nearPop: "近处的岩石、树木更扎实，不影响天空和远景",
        .sun: "受光面变亮变暖，背光面变暗变冷，像真的有太阳照进来", .sunX: "阳光从左边还是右边来，最好和照片原有的影子一致", .sunWarm: "往右像清晨傍晚，往左像阴天", .focus: "主体稍亮、四周稍暗，视线自然落到主体上",
        .skyDark: "越靠上越暗，像镜头前加了渐变灰镜", .cloud: "云的明暗更分明", .skyBlue: "往右更蓝，往左更素",
        .greenVivid: "草和树更鲜活，不会变成荧光绿", .greenTone: "往右偏青翠，往左偏嫩黄、像秋天",
        .calRH: "红色整体往品红或橙色偏，会影响所有含红的颜色，灰色不变", .calRS: "所有含红的颜色变浓或变淡", .calGH: "绿色整体往黄或青偏，草地和肤色都会变", .calGS: "所有含绿的颜色变浓或变淡", .calBH: "蓝色整体往青或紫偏，常用来做青橙色调", .calBS: "往右天空和绿叶一起变通透，风景常用", .calShadow: "暗部偏绿或偏品红时用它拉回来",
        .defringe: "去掉树枝、山脊边缘的紫边和绿边，并校正镜头色差",
        // 影调
        .temp: "照片偏黄就往左，偏蓝就往右", .tint: "照片偏绿就往右，偏紫就往左", .exposure: "整张照片的亮度，+1 等于亮一倍", .contrast: "亮的更亮、暗的更暗，画面更有力", .highlights: "只调最亮的部分，往左能找回天空和白衣服的细节", .shadows: "只调暗部，往右能看清阴影里的内容", .whites: "画面里最白的点有多白", .blacks: "画面里最黑的点有多黑，往左更扎实",
        .texture: "细小纹理的清晰程度，会自动避开皮肤", .clarity: "中等大小的轮廓对比，更通透有力，会自动避开皮肤", .dehaze: "去掉雾蒙蒙的感觉，往左可以加雾", .vibrance: "让淡的颜色更鲜艳，肤色基本不动", .saturation: "所有颜色一起变鲜艳或变灰",
        .sharpen: "让边缘更锐利，导出前看 100% 再调", .sharpenRadius: "锐化边缘的粗细", .sharpenMask: "越高越只锐化轮廓，不动平滑区域", .noiseLuma: "减少夜景、高感光照片的颗粒", .noiseColor: "减少暗部的彩色杂点",
        .vignette: "往左四角变暗，视线更集中", .grain: "加胶片颗粒", .grainSize: "颗粒粗细", .glow: "亮部带一层柔光，像加了柔焦镜", .fade: "黑色变灰，复古感",
        .bgBlur: "背景虚化，像用大光圈镜头拍的", .bgClean: "把杂乱的背景变简洁", .bgExposure: "只调背景亮度", .bgSaturation: "只调背景颜色浓淡",
    ]
    /// 口语里的别称，搜得到专业名称
    static let alias: [P: String] = [.farClear: "通透 去雾 灰蒙蒙 雾霾 加雾", .dehaze: "通透 雾霾 灰蒙蒙 去雾", .hazeTone: "去雾 发蓝 偏蓝", .relief: "层次 立体 山", .sun: "光影 阳光 打光 丁达尔 明暗", .focus: "主体 聚光 视线", .skyDark: "渐变镜 灰镜 过曝", .cloud: "云海 云彩", .greenVivid: "草地 树叶 绿色 树", .greenTone: "秋天 青翠 黄绿", .calRH: "三原色 校准 相机校准", .calGH: "三原色 校准", .calBH: "三原色 校准 青橙", .calBS: "三原色 校准 通透", .calRS: "三原色 校准", .calGS: "三原色 校准", .defringe: "色差 紫边 绿边", .faceSlim: "V脸 显瘦 脸大", .eyeSize: "大眼", .smooth: "皮肤 光滑 嫩肤", .blemish: "痘痘 痘印 雀斑 痣 去痘", .whiten: "变白 肤色 黑", .legLong: "增高 长腿", .bodySlim: "瘦 减肥 胖", .waist: "小蛮腰", .bgBlur: "模糊 景深 大光圈", .exposure: "亮度 太暗 太亮 变亮", .temp: "偏黄 偏蓝 冷 暖 白平衡", .highlights: "天空 过曝 死白", .shadows: "太黑 看不清", .sharpen: "清楚 糊", .noiseLuma: "噪点 夜景", .oil: "出油 反光 油光", .lipstick: "唇色", .smile: "表情", .hairline: "秃 发量", .teethWhite: "黄牙", .vibrance: "颜色 鲜艳 色彩", .lightLift: "人太暗 背光 逆光", .lightFill: "阴影 阴阳脸", .wrinkle: "皱 熨烫", .headSmall: "头大", .neckLong: "天鹅颈"]

    struct Hit: Identifiable { var id: String; var title: String, path: String, icon: String; var act: (() -> Void)?; var p: P? }
    @MainActor static func search(_ q: String, _ m: AppModel) -> [Hit] {
        let k = q.trimmingCharacters(in: .whitespaces).lowercased(); guard !k.isEmpty else { return [] }; var o: [(Int, Hit)] = []
        func score(_ t: String, _ more: String) -> Int? { let s = t.lowercased(); if s == k { return 0 }; if s.hasPrefix(k) { return 1 }; if s.contains(k) { return 2 }; return more.lowercased().contains(k) ? 3 : nil }
        for a in actions(m) { if let s = score(a.title, a.path) { o.append((s, a)) } }
        for p in P.allCases { let s = p.spec; if let r = score(s.title, (alias[p] ?? "") + " " + (text[p] ?? "") + " " + s.group.title + s.section) { o.append((r, Hit(id: p.rawValue, title: s.title, path: s.group.title + (s.section.isEmpty ? "" : " · " + s.section), icon: "slider.horizontal.3", act: nil, p: p))) } }
        return o.sorted { $0.0 < $1.0 }.prefix(14).map(\.1)
    }
    @MainActor static func actions(_ m: AppModel) -> [Hit] {
        func go(_ t: Tab, _ card: String? = nil, _ tool: Tool = .none) -> () -> Void { { m.pro = true; m.query = ""; m.show(t, card); if tool != .none { m.tool = tool } } }
        var l = [Hit(id: "a1", title: m.land ? "一键风景" : "一键精修", path: "自动 美颜 智能 修图 风景", icon: "wand.and.stars", act: { m.query = ""; m.oneTap() }), Hit(id: "b1", title: "自动白平衡", path: "偏色 偏蓝 偏黄 校色 颜色还原", icon: "thermometer.medium", act: { m.query = ""; m.autoWhite() }), Hit(id: "b2", title: "去除污点", path: "灰尘 脏点 传感器 黑点 天空", icon: "circle.dotted", act: { m.query = ""; m.removeDust() }), Hit(id: "b3", title: "多张合成", path: "HDR 全景 接片 堆栈 慢门 星轨 去路人 降噪 包围曝光", icon: "square.stack.3d.up", act: { m.query = ""; m.showMerge = true }), Hit(id: "b4", title: "风景调整", path: "风光 山 天空 云 植被", icon: "mountain.2", act: go(.scape)), Hit(id: "a2", title: "AI 打光", path: "补光 灯光 光线", icon: "lightbulb.max", act: go(.light)),
            Hit(id: "a3", title: "曲线", path: "对比 影调 RGB", icon: "point.topleft.down.to.point.bottomright.curvepath", act: go(.color, "曲线")), Hit(id: "a4", title: "混色器（HSL）", path: "单独调某种颜色 天空更蓝 绿色", icon: "paintpalette", act: go(.color, "混色器（HSL）")), Hit(id: "a5", title: "颜色分级", path: "色轮 电影感 阴影上色", icon: "circle.hexagongrid", act: go(.color, "颜色分级")),
            Hit(id: "a6", title: "追色与 LUT", path: "模仿 滤镜 参考图", icon: "photo.on.rectangle", act: go(.color, "AI 追色 / LUT")), Hit(id: "a7", title: "裁剪与拉直", path: "构图 旋转 歪了 比例 一寸 二寸", icon: "crop.rotate", act: go(.tools, "裁剪与透视", .crop)), Hit(id: "a8", title: "消除杂物", path: "路人 痘 去除 橡皮 擦除 消除笔", icon: "eraser", act: go(.tools, "消除笔", .heal)),
            Hit(id: "a9", title: "手动液化", path: "推 瘦 变形", icon: "hand.draw", act: go(.tools, "手动液化", .liquify)), Hit(id: "a10", title: "换背景", path: "证件照 底色 白底 蓝底 红底 抠图", icon: "person.and.background.dotted", act: go(.background, "更换背景")), Hit(id: "a11", title: "换天空", path: "蓝天 晚霞", icon: "cloud.sun", act: go(.background, "更换背景")),
            Hit(id: "a12", title: "局部调整", path: "蒙版 只调 画笔 渐变", icon: "circle.lefthalf.filled", act: go(.local)), Hit(id: "a13", title: "自动影调", path: "自动 曝光 亮度", icon: "wand.and.stars.inverse", act: { m.query = ""; m.autoTone() }), Hit(id: "a14", title: "白平衡吸管", path: "偏色 灰点 校色", icon: "eyedropper", act: go(.color, "白平衡与影调", .white)),
            Hit(id: "a15", title: "导出", path: "保存 分享 输出", icon: "square.and.arrow.up", act: { m.query = ""; m.showExport = true }), Hit(id: "a16", title: "恢复原图", path: "重置 还原 清空", icon: "arrow.counterclockwise", act: { m.query = ""; m.resetAll() })]
        #if QXAI
        l += [Hit(id: "c1", title: "让 AI 看看这张照片", path: "顾问 建议 分析 ChatGPT Claude 点评", icon: "bubble.left.and.text.bubble.right", act: { m.query = ""; AIDesk.shared.look(m) }), Hit(id: "c2", title: "AI 生成天空或背景", path: "生图 ChatGPT 换天空 换背景", icon: "sparkles", act: { m.query = ""; AIDesk.shared.openPaint(m) })]
        #endif
        return l
    }
}
extension Guide {
    static func icon(_ g: Core.Group) -> String { switch g { case .skin: "face.smiling"; case .reshape: "person.crop.square"; case .expression: "theatermasks"; case .teeth: "mouth"; case .eyes: "eye"; case .makeup: "paintbrush.pointed"; case .hair: "comb"; case .hands: "hand.raised"; case .feet: "shoe"; case .body: "figure.stand"; case .clothes: "tshirt"; default: "slider.horizontal.3" } }
}
extension Tool {
    /// 工具启用时，画面上方显示的名称和操作提示
    var hud: (String, String, String)? { switch self {
        case .none: nil
        case .crop: ("crop.rotate", "裁剪", "拖动边角调整范围，拖动中间移动画面")
        case .heal: ("eraser", "消除", "点一下斑点，或涂抹要去掉的东西，松开后自动填补")
        case .liquify: ("hand.draw", "液化", "按住并拖动，把轮廓推到想要的位置")
        case .brush: ("paintbrush.pointed", "画笔蒙版", "涂抹要单独调整的区域")
        case .linear: ("rectangle.lefthalf.filled", "线性渐变", "在画面上拖出渐变方向，拖圆点微调")
        case .radial: ("circle.dashed", "径向渐变", "拖中心移动，拖边缘改变大小")
        case .pick: ("eyedropper", "取色", "点一下要选取的颜色")
        case .white: ("eyedropper", "白平衡吸管", "点一处本来应该是灰色或白色的地方")
        case .subject: ("scope", "指定主体", "点一下想突出的地方，也可以按住拖动")
        case .target: ("scope", "画面调色", "按住某个颜色，向上拖增加，向下拖减少")
        case .curve: ("point.topleft.down.to.point.bottomright.curvepath", "画面调曲线", "按住某处，向上拖变亮，向下拖变暗") } }
}
