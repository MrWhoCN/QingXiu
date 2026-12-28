import Foundation
import CoreGraphics

/// 面板分组。人像部分与商业修图软件常见的十个分组一致。
public enum Group: String, CaseIterable, Codable, Identifiable {
    case light
    case skin, reshape, expression, teeth, eyes, makeup, hair, hands, feet, body
    case clothes, tone, presence, detail, effects, background, scape
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .light: "AI 打光"; case .skin: "皮肤调整"; case .reshape: "面部重塑"; case .expression: "表情管理"
        case .teeth: "牙齿美化"; case .eyes: "眼睛增强"; case .makeup: "妆容调整"
        case .hair: "头发调整"; case .hands: "手部美化"; case .feet: "脚部美化"
        case .body: "全身美型"; case .clothes: "衣物处理"
        case .tone: "基础调色"; case .presence: "质感与色彩"; case .detail: "锐化降噪"
        case .effects: "效果"; case .background: "背景处理"; case .scape: "风景"
        }
    }
    public static let portrait: [Group] = [.skin, .reshape, .expression, .teeth, .eyes, .makeup, .hair, .hands, .feet, .body, .clothes]
    /// 可按人物单独设置的分组
    public var perPerson: Bool { [.skin, .reshape, .expression, .teeth, .eyes, .makeup].contains(self) }
}

public enum P: String, CaseIterable, Codable, CodingKeyRepresentable {
    // 打光
    case lightAmt, lightX, lightY, lightSoft, lightFill, lightEven, lightLift, lightWarm, lightRim, lightBg
    // 皮肤
    case blemish, smooth, skinTexture, even, whiten, rosy, skinWarm, redness, oil, sculpt
    case darkCircle, nasolabial, foreheadLines, neckLines, bodySkin
    // 面部重塑
    case faceSmall, faceSlim, faceNarrow, jaw, cheekbone, temple, chinLength, forehead
    case eyeSize, eyeHeight, eyeWidth, eyeDistance, eyePosition, eyeTilt
    case noseWing, noseBridge, noseLength, noseTip
    case mouthSize, lipUpper, lipLower, mouthPosition
    case browPosition, browTilt, browDistance, browThick
    // 表情
    case smile, smileLeft, smileRight, eyeOpen, browRelax, lift, mouthClose
    // 牙齿
    case teethWhite, teethYellow, teethBright
    // 眼睛
    case eyeBright, scleraWhite, scleraRed, irisDetail, irisColorAmt, pupilSize, catchlight, aegyo
    // 妆容
    case lipstick, lipGloss, blush, brow, eyeshadow, eyeliner, lashes, contour, highlight
    // 头发
    case hairColor, hairShine, hairSmooth, hairShadow, hairDark, hairVolume, hairTop, hairline, flyaway
    // 手
    case handSmooth, handWhiten, handRed, handVein, fingerSlim, fingerLong, nailColorAmt
    // 脚
    case footSmooth, footWhiten, footRed, ankleSlim, footSlim, footSmall
    // 全身
    case bodySlim, waist, hip, shoulder, shoulderSquare, neckSlim, neckLong, armSlim, thighSlim, calfSlim, legLong, headSmall
    // 衣物
    case wrinkle, clothClarity
    // 基础调色
    case exposure, temp, tint, contrast, highlights, shadows, whites, blacks
    // 质感
    case texture, clarity, dehaze, vibrance, saturation
    case calRH, calRS, calGH, calGS, calBH, calBS, calShadow
    // 风景
    case farClear, hazeTone, relief, nearPop, sun, sunX, sunWarm, focus, skyDark, cloud, skyBlue, greenVivid, greenTone
    // 细节
    case sharpen, sharpenRadius, sharpenMask, noiseLuma, noiseColor, defringe
    // 效果
    case vignette, grain, grainSize, glow, fade
    // 背景
    case bgBlur, bgClean, bgExposure, bgSaturation

    public var codingKey: any CodingKey { StrKey(stringValue: rawValue)! }
    public init?<T: CodingKey>(codingKey: T) { self.init(rawValue: codingKey.stringValue) }
    public var spec: Spec { Spec.table[self]! }
}
struct StrKey: CodingKey { var stringValue: String; var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }; init?(intValue: Int) { nil } }

public struct Spec {
    public let title: String, group: Group, lo: Double, hi: Double, def: Double, section: String
    static let table: [P: Spec] = {
        var t: [P: Spec] = [:]
        func a(_ g: Group, _ section: String, _ items: [(P, String, Bool)]) {
            for (p, n, bi) in items { t[p] = Spec(title: n, group: g, lo: bi ? -100 : 0, hi: 100, def: 0, section: section) }
        }
        a(.light, "主光", [(.lightAmt, "主光强度", false), (.lightX, "左右方向", true), (.lightY, "上下高度", true), (.lightSoft, "柔和度", false), (.lightWarm, "光线冷暖", true)])
        a(.light, "辅助", [(.lightLift, "人物提亮", true), (.lightFill, "暗部补光", false), (.lightEven, "减弱原有明暗", false), (.lightRim, "轮廓光", false), (.lightBg, "压暗背景", false)])
        t[.lightSoft] = Spec(title: "柔和度", group: .light, lo: 0, hi: 100, def: 60, section: "主光"); t[.lightY] = Spec(title: "上下高度", group: .light, lo: -100, hi: 100, def: 35, section: "主光")
        a(.skin, "祛瑕疵", [(.blemish, "祛斑祛痘", false), (.darkCircle, "祛黑眼圈", false), (.nasolabial, "祛法令纹", false),
                          (.foreheadLines, "祛抬头纹", false), (.neckLines, "祛颈纹", false)])
        a(.skin, "磨皮", [(.smooth, "中性灰磨皮", false), (.skinTexture, "皮肤质感", true), (.sculpt, "光影立体", true)])
        a(.skin, "肤色", [(.even, "肤色统一", false), (.whiten, "美白", true), (.rosy, "红润", true), (.skinWarm, "肤色冷暖", true),
                        (.redness, "祛红血丝", false), (.oil, "祛油光", false), (.bodySkin, "身体皮肤强度", false)])
        t[.bodySkin] = Spec(title: "身体皮肤强度", group: .skin, lo: 0, hi: 100, def: 80, section: "肤色")
        a(.reshape, "脸型", [(.faceSmall, "小脸", true), (.faceSlim, "瘦脸", true), (.faceNarrow, "窄脸", true), (.jaw, "收下颌角", true),
                           (.cheekbone, "收颧骨", true), (.temple, "太阳穴丰满", true), (.chinLength, "下巴长短", true), (.forehead, "额头高低", true)])
        a(.reshape, "眼睛", [(.eyeSize, "大小", true), (.eyeHeight, "眼高", true), (.eyeWidth, "眼宽", true), (.eyeDistance, "眼距", true),
                           (.eyePosition, "上下位置", true), (.eyeTilt, "倾斜", true)])
        a(.reshape, "鼻子", [(.noseWing, "瘦鼻翼", true), (.noseBridge, "鼻梁宽窄", true), (.noseLength, "长短", true), (.noseTip, "鼻头大小", true)])
        a(.reshape, "嘴巴", [(.mouthSize, "大小", true), (.lipUpper, "上唇厚度", true), (.lipLower, "下唇厚度", true), (.mouthPosition, "上下位置", true)])
        a(.reshape, "眉毛", [(.browPosition, "上下位置", true), (.browTilt, "倾斜", true), (.browDistance, "眉间距", true), (.browThick, "粗细", true)])
        a(.expression, "", [(.smile, "微笑", true), (.smileLeft, "左嘴角", true), (.smileRight, "右嘴角", true), (.mouthClose, "嘴巴开合", true),
                            (.eyeOpen, "睁眼", true), (.browRelax, "眉头舒展", false), (.lift, "面部提拉", false)])
        a(.teeth, "", [(.teethWhite, "牙齿美白", false), (.teethYellow, "祛牙黄", false), (.teethBright, "提亮", true)])
        a(.eyes, "", [(.eyeBright, "亮眼", false), (.scleraWhite, "眼白提亮", false), (.scleraRed, "祛眼白血丝", false),
                      (.irisDetail, "瞳孔清晰", false), (.pupilSize, "放大瞳孔", false), (.catchlight, "眼神光", false),
                      (.aegyo, "卧蚕", false), (.irisColorAmt, "美瞳", false)])
        a(.makeup, "", [(.lipstick, "口红", false), (.lipGloss, "唇部光泽", false), (.blush, "腮红", false), (.brow, "眉毛", false),
                        (.eyeshadow, "眼影", false), (.eyeliner, "眼线", false), (.lashes, "睫毛", false), (.contour, "修容", false), (.highlight, "高光", false)])
        a(.hair, "", [(.hairColor, "染发", false), (.hairShine, "光泽", false), (.hairSmooth, "柔顺", false), (.hairShadow, "暗部提亮", false),
                      (.hairDark, "加深", false), (.hairVolume, "发量蓬松", false), (.hairTop, "颅顶增高", false), (.hairline, "发际线填充", false), (.flyaway, "祛碎发", false)])
        a(.hands, "", [(.handSmooth, "手部磨皮", false), (.handWhiten, "手部美白", false), (.handRed, "祛红", false), (.handVein, "祛青筋细纹", false),
                       (.fingerSlim, "手指纤细", true), (.fingerLong, "手指修长", true), (.nailColorAmt, "美甲", false)])
        a(.feet, "", [(.footSmooth, "脚部磨皮", false), (.footWhiten, "脚部美白", false), (.footRed, "祛红", false),
                      (.ankleSlim, "瘦脚踝", true), (.footSlim, "脚部纤细", true), (.footSmall, "脚部大小", true)])
        a(.body, "整体", [(.bodySlim, "整体瘦身", true), (.headSmall, "小头", true), (.legLong, "长腿", false)])
        a(.body, "局部", [(.waist, "瘦腰", true), (.hip, "瘦胯", true), (.armSlim, "瘦手臂", true), (.thighSlim, "瘦大腿", true), (.calfSlim, "瘦小腿", true)])
        a(.body, "肩颈", [(.shoulder, "肩宽", true), (.shoulderSquare, "直角肩", false), (.neckLong, "天鹅颈", false), (.neckSlim, "瘦脖子", true)])
        a(.clothes, "", [(.wrinkle, "衣服祛褶皱", false), (.clothClarity, "衣物质感", true)])
        a(.tone, "白平衡", [(.temp, "色温", true), (.tint, "色调", true)])
        a(.tone, "影调", [(.exposure, "曝光", true), (.contrast, "对比度", true), (.highlights, "高光", true), (.shadows, "阴影", true), (.whites, "白色", true), (.blacks, "黑色", true)])
        t[.exposure] = Spec(title: "曝光", group: .tone, lo: -5, hi: 5, def: 0, section: "影调")
        a(.presence, "", [(.texture, "纹理", true), (.clarity, "清晰度", true), (.dehaze, "去雾", true), (.vibrance, "自然饱和度", true), (.saturation, "饱和度", true)])
        a(.presence, "三原色", [(.calRH, "红原色 色相", true), (.calRS, "红原色 饱和度", true), (.calGH, "绿原色 色相", true), (.calGS, "绿原色 饱和度", true), (.calBH, "蓝原色 色相", true), (.calBS, "蓝原色 饱和度", true), (.calShadow, "阴影色调", true)])
        a(.scape, "通透", [(.farClear, "远景通透", true), (.hazeTone, "远景冷暖", true), (.relief, "层次立体", false), (.nearPop, "前景质感", false)])
        a(.scape, "光影", [(.sun, "造光", false), (.sunX, "光线方向", true), (.sunWarm, "光线冷暖", true), (.focus, "突出主体", false)])
        a(.scape, "天空", [(.skyDark, "天空压暗", true), (.cloud, "云层立体", false), (.skyBlue, "天空蓝度", true)])
        a(.scape, "植被", [(.greenVivid, "植被鲜活", true), (.greenTone, "植被冷暖", true)])
        t[.sunX] = Spec(title: "光线方向", group: .scape, lo: -100, hi: 100, def: -60, section: "光影"); t[.sunWarm] = Spec(title: "光线冷暖", group: .scape, lo: -100, hi: 100, def: 30, section: "光影")
        a(.detail, "", [(.sharpen, "锐化", false), (.sharpenRadius, "锐化半径", false), (.sharpenMask, "锐化蒙版", false), (.noiseLuma, "明度降噪", false), (.noiseColor, "色彩降噪", false), (.defringe, "去紫边", false)])
        t[.sharpenRadius] = Spec(title: "锐化半径", group: .detail, lo: 0, hi: 100, def: 30, section: "")
        a(.effects, "", [(.vignette, "暗角", true), (.grain, "颗粒", false), (.grainSize, "颗粒大小", false), (.glow, "柔光", false), (.fade, "褪色", false)])
        t[.grainSize] = Spec(title: "颗粒大小", group: .effects, lo: 0, hi: 100, def: 25, section: "")
        a(.background, "", [(.bgBlur, "背景虚化", false), (.bgClean, "背景净化", false), (.bgExposure, "背景亮度", true), (.bgSaturation, "背景饱和度", true)])
        return t
    }()
    public static func keys(_ g: Group) -> [P] { P.allCases.filter { table[$0]!.group == g } }
}

public struct RGB: Codable, Hashable {
    public var r, g, b: Double
    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    public init(hex: UInt32) { self.init(Double(hex >> 16 & 255) / 255, Double(hex >> 8 & 255) / 255, Double(hex & 255) / 255) }
}
public struct Pt: Codable, Hashable { public var x, y: Double; public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public var cg: CGPoint { CGPoint(x: x, y: y) } }

/// 曲线控制点，0...1
public struct Curves: Codable, Hashable {
    public var rgb: [Pt] = [Pt(0, 0), Pt(1, 1)], r: [Pt] = [Pt(0, 0), Pt(1, 1)], g: [Pt] = [Pt(0, 0), Pt(1, 1)], b: [Pt] = [Pt(0, 0), Pt(1, 1)]
    public init() {}
    public var isIdentity: Bool { self == Curves() }
}
public struct Grading: Codable, Hashable { // 色轮：h 0...360, s 0...100, l -100...100
    public struct Wheel: Codable, Hashable { public var h = 0.0, s = 0.0, l = 0.0; public init(h: Double = 0, s: Double = 0, l: Double = 0) { self.h = h; self.s = s; self.l = l } }
    public var shadow = Wheel(), mid = Wheel(), high = Wheel(), global = Wheel()
    public var balance = 0.0, blend = 50.0 // 平衡 -100...100（正值偏向高光），混合 0...100
    public init() {}
}

public struct Stroke: Codable, Hashable { // 归一化坐标（左下原点）；radius 相对图像长边
    public var pts: [Pt]; public var radius: Double; public var erase: Bool
    public init(pts: [Pt], radius: Double, erase: Bool = false) { self.pts = pts; self.radius = radius; self.erase = erase }
}
public struct LiquifyStroke: Codable, Hashable {
    public enum Mode: String, Codable, CaseIterable { case push, shrink, bloat }
    public var mode: Mode; public var pts: [Pt]; public var radius: Double; public var strength: Double
    public init(mode: Mode, pts: [Pt], radius: Double, strength: Double) { self.mode = mode; self.pts = pts; self.radius = radius; self.strength = strength }
}
/// 消除笔结果：保存“从哪里取像素”的偏移图，与分辨率和调色无关。
public struct Heal: Codable, Hashable, Identifiable {
    public var id = UUID()
    public var rect: [Double]          // 归一化 x,y,w,h
    public var gw: Int, gh: Int
    public var offsets: Data           // Float32 (dx,dy,alpha) * gw*gh，归一化偏移
}

public struct LocalAdj: Codable, Hashable, Identifiable {
    public enum Kind: String, Codable, CaseIterable {
        case person, background, skin, hair, clothes, sky, brush, linear, radial, luma, color
        public var title: String {
            switch self { case .person: "人物"; case .background: "背景"; case .skin: "皮肤"; case .hair: "头发"; case .clothes: "衣服"; case .sky: "天空"
            case .brush: "画笔"; case .linear: "线性渐变"; case .radial: "径向渐变"; case .luma: "亮度范围"; case .color: "颜色范围" }
        }
    }
    public var id = UUID(); public var kind: Kind; public var name: String
    public var on = true, invert = false
    public var a = Pt(0.5, 0.9), b = Pt(0.5, 0.5)       // 线性起止；径向：中心 a、半径点 b
    public var strokes: [Stroke] = []
    public var lo = 0.0, hi = 0.4, feather = 0.15; public var color = RGB(0.5, 0.5, 0.5)
    public var exposure = 0.0, contrast = 0.0, highlights = 0.0, shadows = 0.0, temp = 0.0, tint = 0.0, saturation = 0.0, clarity = 0.0, blur = 0.0, hue = 0.0
    public init(kind: Kind) { self.kind = kind; name = kind.title }
}

public struct Crop: Codable, Hashable {
    public var rect: [Double] = [0, 0, 1, 1]  // 归一化，左下原点，在旋正后的画面中
    public var angle = 0.0                     // 度
    public var quarter = 0                     // 90° 次数（逆时针）
    public var flipH = false
    public var perspV = 0.0, perspH = 0.0
    public var ratio: Double? = nil
    public init() {}
    public var isIdentity: Bool { self == Crop() }
}
public enum BgMode: String, Codable { case none, color, image, sky, clear }

public struct Edit: Codable, Hashable {
    public var v: [P: Double] = [:]
    public var faceV: [String: [P: Double]] = [:]   // 键为人物序号
    public var hslH = [Double](repeating: 0, count: 8), hslS = [Double](repeating: 0, count: 8), hslL = [Double](repeating: 0, count: 8)
    public var curves = Curves(), grading = Grading(), mono = false
    public var lipColor = RGB(hex: 0xB4525A), blushColor = RGB(hex: 0xE59088), shadowColor = RGB(hex: 0xA8705E), browColor = RGB(hex: 0x4A3528)
    public var irisColor = RGB(hex: 0xA07C4C), hairTint = RGB(hex: 0x6B3A24), nailColor = RGB(hex: 0xD9536B)
    public var lutPath: String? = nil, lutAmt = 100.0
    public var match: ColorMatch? = nil, matchAmt = 80.0
    public var bgMode = BgMode.none, bgColor = RGB(hex: 0x438EDB), bgImage: String? = nil
    public var lensCorrection = true, lightStyle: LightStyle? = nil
    /// 批量同步后等待按每张照片各自的光线重新计算
    public var pendingLight: LightStyle? = nil
    public var pendingScape: Bool? = nil // 一键风景：载入照片后按这张照片的情况决定力度
    public var focusAt: Pt? = nil // 突出主体的位置；nil 表示自动判断
    public var natural: Bool? = nil // 自然保护，默认开启
    public var pendingSmart: Bool? = nil // 一键精修：载入照片后按这张脸的情况决定各项强度
    public var heals: [Heal] = [], liquify: [LiquifyStroke] = [], locals: [LocalAdj] = []
    public var crop = Crop()
    public init() {}

    public subscript(p: P) -> Double {
        get { v[p] ?? p.spec.def }
        set { guard newValue.isFinite else { return }; if newValue == p.spec.def { v[p] = nil } else { v[p] = newValue } }
    }
    public func get(_ p: P, _ face: Int?) -> Double { if let f = face, let x = faceV[String(f)]?[p] { return x }; return self[p] }
    public mutating func set(_ p: P, _ face: Int?, _ x: Double) {
        if let f = face { faceV[String(f), default: [:]][p] = x } else { self[p] = x; for k in faceV.keys { faceV[k]?[p] = nil } }
    }
    /// 任一人物用到该参数
    public func used(_ ps: P...) -> Bool { ps.contains { p in v[p] != nil && v[p] != 0 || faceV.values.contains { ($0[p] ?? 0) != 0 } } }
    public func used(group g: Group) -> Bool { Spec.keys(g).contains { v[$0] != nil } || faceV.values.contains { d in Spec.keys(g).contains { d[$0] != nil } } }
    /// 还有要等照片载入后才能决定的内容
    public var pending: Bool { pendingLight != nil || pendingSmart == true || pendingScape == true }
    public mutating func reset(group g: Group) { for p in Spec.keys(g) { v[p] = nil; for k in faceV.keys { faceV[k]?[p] = nil } } }

    /// 批量同步 / 预设：只复制所选部分。逐张相关的内容（消除、液化、画笔、裁剪、单人设置）默认不带。
    public enum Part: String, CaseIterable, Codable { case light, portrait, tone, color, locals, background, crop
        public var title: String { switch self { case .light: "AI 打光"; case .portrait: "人像美化"; case .tone: "影调与细节"; case .color: "色彩（HSL/曲线/LUT/追色）"; case .locals: "智能局部调整"; case .background: "背景"; case .crop: "裁剪" } } }
    public mutating func copy(_ parts: Set<Part>, from s: Edit) {
        func grp(_ gs: [Group]) { for g in gs { for p in Spec.keys(g) { v[p] = s.v[p]; for k in faceV.keys { faceV[k]?[p] = nil } } } }
        if parts.contains(.light) { grp([.light]); lightStyle = s.lightStyle; pendingLight = s.lightStyle }
        if parts.contains(.portrait) { grp(Group.portrait); pendingSmart = s.pendingSmart; lipColor = s.lipColor; blushColor = s.blushColor; shadowColor = s.shadowColor; browColor = s.browColor; irisColor = s.irisColor; hairTint = s.hairTint; nailColor = s.nailColor }
        if parts.contains(.tone) { grp([.tone, .presence, .scape, .detail, .effects]); pendingScape = s.pendingScape; lensCorrection = s.lensCorrection }
        if parts.contains(.color) { hslH = s.hslH; hslS = s.hslS; hslL = s.hslL; curves = s.curves; grading = s.grading; mono = s.mono; lutPath = s.lutPath; lutAmt = s.lutAmt; match = s.match; matchAmt = s.matchAmt }
        if parts.contains(.locals) { locals = s.locals.filter { $0.kind != .brush } }
        if parts.contains(.background) { grp([.background]); bgMode = s.bgMode; bgColor = s.bgColor; bgImage = s.bgImage }
        if parts.contains(.crop) { crop = s.crop }
    }
}
