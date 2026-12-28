import Foundation
import CoreImage
import simd

/// 所有形变合成到一张位移图里，只重采样一次，避免多次变形让画面发软。
enum Op {
    case scale(c: V2, u: V2, rx: Double, ry: Double, kx: Double, ky: Double)
    case move(c: V2, u: V2, rx: Double, ry: Double, d: V2)
    case rot(c: V2, r: Double, a: Double)
    case limb(a: V2, b: V2, r: Double, k: Double)
    case stretch(y0: Double, y1: Double, k: Double, dn: Double)
    case rbf(p: [(V2, V2)], s: Double, box: CGRect)

    @inline(__always) func map(_ p: V2) -> V2 {
        switch self {
        case let .scale(c, u, rx, ry, kx, ky):
            let d = p - c, a = simd_dot(d, u), b = d.y * u.x - d.x * u.y, r2 = (a / rx) * (a / rx) + (b / ry) * (b / ry)
            if r2 >= 1 { return p }; let w = (1 - r2) * (1 - r2)
            return c + u * (a / (1 + kx * w)) + V2(-u.y, u.x) * (b / (1 + ky * w))
        case let .move(c, u, rx, ry, dd):
            let d = p - c, a = simd_dot(d, u), b = d.y * u.x - d.x * u.y, r2 = (a / rx) * (a / rx) + (b / ry) * (b / ry)
            if r2 >= 1 { return p }; let w = (1 - r2) * (1 - r2); return p - dd * w
        case let .rot(c, r, an):
            let d = p - c, r2 = simd_length_squared(d) / (r * r); if r2 >= 1 { return p }
            let w = (1 - r2) * (1 - r2), t = -an * w, s = sin(t), k = cos(t); return c + V2(d.x * k - d.y * s, d.x * s + d.y * k)
        case let .limb(a, b, r, k):
            let ab = b - a, L2 = simd_length_squared(ab); if L2 < 1 { return p }
            let t = simd_dot(p - a, ab) / L2; if t < -0.25 || t > 1.25 { return p }
            let q = a + ab * t, n = p - q, s = simd_length(n) / r; if s >= 1 { return p }
            let e = sstep(-0.25, 0.2, t) * (1 - sstep(0.8, 1.25, t)), w = (1 - s * s) * (1 - s * s) * e
            return q + n * (1 + k * w)
        case let .stretch(y0, y1, k, dn):
            var p = p; p.y += dn; let top = y0 + (y1 - y0) * (1 + k); if p.y <= y0 { return p }
            return V2(p.x, p.y < top ? y0 + (p.y - y0) / (1 + k) : p.y - (y1 - y0) * k)
        case let .rbf(pts, s, box):
            if !box.contains(p.cg) { return p }
            var a = V2.zero, w = 0.0; let q = 1 / (2 * s * s)
            for (c, d) in pts { let e = exp(-simd_length_squared(p - c) * q); a += d * e; w += e }
            return p - a / max(1, w)
        }
    }
}

enum Warp {
    static func ops(_ e: Edit, _ an: Analysis) -> [Op] {   // 顺序：输出 → 原图
        var o: [Op] = []; let S = V2(Double(an.size.width), Double(an.size.height)), long = max(S.x, S.y)
        // 手动液化（最外层，后画的先反算）
        for l in e.liquify.reversed() {
            let r = l.radius * long; let p = l.pts.map { V2($0.x * S.x, $0.y * S.y) }
            switch l.mode {
            case .push: for i in stride(from: p.count - 1, to: 0, by: -1) { var d = (p[i] - p[i - 1]) * l.strength; let m = r * 0.45; if d.len > m { d *= m / d.len }; o.append(.move(c: p[i], u: V2(1, 0), rx: r, ry: r, d: d)) }
            case .shrink, .bloat: for q in p.reversed() { let k = (l.mode == .bloat ? 1 : -1) * 0.1 * l.strength; o.append(.scale(c: q, u: V2(1, 0), rx: r, ry: r, kx: k, ky: k)) }
            }
        }
        if e.used(group: .body) || e.used(group: .hands) || e.used(group: .feet) { body(e, an, &o) }
        for (i, f) in an.faces.enumerated() { face(e, i, f, &o) }
        if e.used(.hairVolume, .hairTop) { for f in an.faces {
            let v = e[.hairVolume] / 100, t = e[.hairTop] / 100
            if v > 0 { o.append(.scale(c: f.at(0, 0.9), u: f.u, rx: f.ew * 3.2, ry: f.ew * 2.6, kx: 0.13 * v, ky: 0.07 * v)) }
            if t > 0 { o.append(.move(c: f.at(0, 2.05), u: f.u, rx: f.ew * 2.0, ry: f.ew * 1.0, d: f.v * (f.ew * 0.32 * t))) }
        } }
        return o
    }

    static func face(_ e: Edit, _ i: Int, _ f: Face, _ o: inout [Op]) {
        func g(_ p: P) -> Double { e.get(p, i) / 100 }
        let E = f.ew, u = f.u, v = f.v
        // 五官（输出侧先算五官，再算脸型）
        for (ey, pu, sd) in [(f.eyeL, f.pupilL, -1.0), (f.eyeR, f.pupilR, 1.0)] {
            let c = centroid(ey), w = f.eyeW(ey)
            if g(.pupilSize) != 0 { let k = 0.24 * g(.pupilSize); o.append(.scale(c: pu, u: u, rx: w * 0.42, ry: w * 0.42, kx: k, ky: k)) }
            let s = 0.34 * g(.eyeSize), kx = s + 0.26 * g(.eyeWidth), ky = s + 0.36 * g(.eyeHeight) + 0.45 * g(.eyeOpen)
            if kx != 0 || ky != 0 { o.append(.scale(c: c, u: u, rx: w * 1.15, ry: w * 0.85, kx: kx, ky: ky)) }
            if g(.eyeTilt) != 0 { o.append(.rot(c: c, r: w * 1.0, a: sd * 0.16 * g(.eyeTilt))) }
            let d = u * (sd * 0.07 * E * g(.eyeDistance)) + v * (0.07 * E * g(.eyePosition)); if d != .zero { o.append(.move(c: c, u: u, rx: w * 1.25, ry: w * 0.95, d: d)) }
        }
        for (b, sd) in [(f.browL, -1.0), (f.browR, 1.0)] where !b.isEmpty {
            let c = centroid(b), w = max(E * 0.4, f.eyeW(b)), inner = c - u * (sd * w * 0.4)
            if g(.browThick) != 0 { o.append(.scale(c: c, u: u, rx: w * 0.85, ry: E * 0.22, kx: 0, ky: 0.4 * g(.browThick))) }
            if g(.browTilt) != 0 { o.append(.rot(c: c, r: w * 0.9, a: sd * 0.2 * g(.browTilt))) }
            let d = u * (sd * 0.07 * E * g(.browDistance)) + v * (0.09 * E * g(.browPosition)); if d != .zero { o.append(.move(c: c + v * (E * 0.07), u: u, rx: w * 0.95, ry: E * 0.27, d: d)) }
            if g(.browRelax) != 0 { o.append(.move(c: inner, u: u, rx: E * 0.32, ry: E * 0.28, d: (u * sd * 0.05 + v * 0.05) * (E * g(.browRelax)))) }
        }
        if !f.nose.isEmpty {
            let nb = f.nose.min { simd_dot($0, v) < simd_dot($1, v) }!, by = f.loc(nb).y, base = f.at(0, by + 0.08), tip = f.at(0, by + 0.2)
            if g(.noseWing) != 0 { o.append(.scale(c: base, u: u, rx: E * 0.55, ry: E * 0.34, kx: -0.24 * g(.noseWing), ky: 0)) }
            if g(.noseBridge) != 0 { o.append(.scale(c: f.at(0, by * 0.42), u: u, rx: E * 0.32, ry: E * 0.5, kx: 0.26 * g(.noseBridge), ky: 0)) }
            if g(.noseTip) != 0 { let k = 0.2 * g(.noseTip); o.append(.scale(c: tip, u: u, rx: E * 0.32, ry: E * 0.28, kx: k, ky: k)) }
            if g(.noseLength) != 0 { o.append(.move(c: tip, u: u, rx: E * 0.5, ry: E * 0.42, d: v * (-0.08 * E * g(.noseLength)))) }
        }
        let m = centroid(f.outer), ml = f.outer.min { simd_dot($0, u) < simd_dot($1, u) }!, mr = f.outer.max { simd_dot($0, u) < simd_dot($1, u) }!, mw = max(E * 0.3, simd_dot(mr - ml, u))
        let mt = f.outer.max { simd_dot($0, v) < simd_dot($1, v) }!, mb = f.outer.min { simd_dot($0, v) < simd_dot($1, v) }!
        if g(.mouthSize) != 0 { let k = 0.2 * g(.mouthSize); o.append(.scale(c: m, u: u, rx: mw * 0.95, ry: mw * 0.6, kx: k, ky: k)) }
        if g(.mouthClose) != 0 { o.append(.scale(c: m, u: u, rx: mw * 0.8, ry: mw * 0.5, kx: 0, ky: 0.28 * g(.mouthClose))) }
        let ctr = f.loc(m).x
        if g(.lipUpper) != 0 { o.append(.move(c: f.at(ctr, f.loc(mt).y), u: u, rx: mw * 0.6, ry: E * 0.2, d: v * (0.055 * E * g(.lipUpper)))) }
        if g(.lipLower) != 0 { o.append(.move(c: f.at(ctr, f.loc(mb).y), u: u, rx: mw * 0.55, ry: E * 0.22, d: v * (-0.065 * E * g(.lipLower)))) }
        if g(.mouthPosition) != 0 { o.append(.move(c: m, u: u, rx: mw * 0.95, ry: E * 0.42, d: v * (0.08 * E * g(.mouthPosition)))) }
        for (c, sd, a) in [(ml, -1.0, g(.smile) + g(.smileLeft)), (mr, 1.0, g(.smile) + g(.smileRight))] where a != 0 {
            o.append(.move(c: c, u: u, rx: E * 0.38, ry: E * 0.36, d: (u * (sd * 0.055) + v * 0.1) * (E * a)))
            if a > 0 { o.append(.move(c: c + u * (sd * E * 0.18) + v * (E * 0.42), u: u, rx: E * 0.36, ry: E * 0.3, d: v * (0.035 * E * a))) }
        }
        // 脸型：轮廓点位移场
        let n = f.contour.count; var pts: [(V2, V2)] = []; var any = false
        func ga(_ s: Double, _ c: Double, _ w: Double) -> Double { let a = min(abs(s - c), abs(s - (1 - c))) / w; return exp(-0.5 * a * a) }
        for (k, p) in f.contour.enumerated() {
            let s = Double(k) / Double(max(1, n - 1)), l = f.loc(p); var d = V2.zero
            d.x -= l.x * (0.17 * g(.faceSlim) * ga(s, 0.27, 0.11) + 0.11 * g(.faceNarrow) * (1 - ga(s, 0.5, 0.1)) + 0.15 * g(.jaw) * ga(s, 0.34, 0.07) + 0.12 * g(.cheekbone) * ga(s, 0.12, 0.08) + 0.05 * g(.lift) * ga(s, 0.3, 0.1))
            d.y += 0.07 * g(.jaw) * ga(s, 0.34, 0.07) + 0.1 * g(.lift) * ga(s, 0.28, 0.12) - 0.2 * g(.chinLength) * ga(s, 0.5, 0.075)
            d -= (l - V2(0, -0.2)) * (0.09 * g(.faceSmall)); if d != .zero { any = true }
            pts.append((p + u * (d.x * E) + v * (d.y * E), u * (d.x * E) + v * (d.y * E)))
        }
        for (a, b) in [(-1.02, 0.7), (-0.75, 1.25), (0.0, 1.5), (0.75, 1.25), (1.02, 0.7)] {
            var d = V2(0, 0); if b < 1 { d.x += (a > 0 ? 1 : -1) * 0.1 * g(.temple); d.x -= a * 0.08 * g(.faceNarrow) } else { d.y += 0.16 * g(.forehead) }
            d -= (V2(a, b) - V2(0, -0.2)) * (0.07 * g(.faceSmall)); if d != .zero { any = true }
            pts.append((f.at(a + d.x, b + d.y), u * (d.x * E) + v * (d.y * E)))
        }
        if any {
            for c in [f.pupilL, f.pupilR, f.at(0, -0.6), f.at(-0.25, -0.6), f.at(0.25, -0.6), ml, ml, mr, mr, ml, mr, m, m, mt, mb] { pts.append((c, .zero)) }
            let c = f.at(0, -0.2), r = E * 3; o.append(.rbf(p: pts, s: E * 0.3, box: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)))
        }
    }

    static func body(_ e: Edit, _ an: Analysis, _ o: inout [Op]) {
        func g(_ p: P) -> Double { e[p] / 100 }
        // 长腿先处理（整幅画面按行移动，画面内所有人一致）
        if g(.legLong) > 0 {
            var hips: [Double] = [], ank: [Double] = []
            for b in an.bodies { if let h = b["hL"] ?? b["hR"] ?? b["root"], let a = b["aL"] ?? b["aR"] ?? b["kL"] ?? b["kR"], h.y > a.y { hips.append(h.y); ank.append(b["aL"] == nil && b["aR"] == nil ? 0 : a.y) } }
            if let h = hips.max(), let a = ank.min(), h > a {
                // 优先向上伸展；头顶空间不够时改为向下，仍不够就减小幅度，保证头脚都在画面内
                let H = Double(an.size.height), span = an.personSpan() ?? (H * 0.95, 0), up = max(0, H - span.0) * 0.8, down = a > 0 ? max(0, span.1) * 0.7 : 0
                let want = (h - a) * 0.2 * g(.legLong), u = min(want, up), d = min(want - u, down); if u + d > 0.5 { o.append(.stretch(y0: a, y1: h, k: (u + d) / (h - a), dn: d)) }
            }
        }
        for h in an.hands {
            let s = h.scale
            for f in Hand.fingers { let p = f.compactMap { h.pts[$0] }; guard p.count == 4 else { continue }
                if g(.fingerSlim) != 0 { for i in 0..<3 { let hw = an.halfWidth(mix2(p[i], p[i + 1], 0.5), simd_normalize((p[i + 1] - p[i]).perp), cap: s * 0.5); o.append(.limb(a: p[i], b: p[i + 1], r: min(s * 0.75, hw * 1.8), k: 0.5 * g(.fingerSlim))) } }
                if g(.fingerLong) != 0 { let ax = p[3] - p[1], L = max(1, ax.len); o.append(.move(c: p[3], u: ax / L, rx: L * 1.0, ry: s * 0.6, d: ax * (0.16 * g(.fingerLong)))) }
            }
        }
        for b in an.bodies {
            let sL = b["sL"], sR = b["sR"], hL = b["hL"], hR = b["hR"]
            let sw = sL != nil && sR != nil ? (sL! - sR!).len : 0
            func limb(_ x: String, _ y: String, _ k: Double, _ cap: Double) {
                guard k != 0, let p = b[x], let q = b[y], (q - p).len > 4 else { return }
                let L = (q - p).len, hw = an.halfWidth(mix2(p, q, 0.5), simd_normalize((q - p).perp), cap: L * cap); o.append(.limb(a: p, b: q, r: hw * 2.1, k: k))
            }
            let all = g(.bodySlim) * 0.8
            for s in ["L", "R"] {
                limb("s" + s, "e" + s, 0.26 * (g(.armSlim) + all), 0.42); limb("e" + s, "w" + s, 0.22 * (g(.armSlim) + all), 0.36)
                limb("h" + s, "k" + s, 0.24 * (g(.thighSlim) + all), 0.42); limb("k" + s, "a" + s, 0.24 * (g(.calfSlim) + all), 0.32)
                if let k = b["k" + s], let a = b["a" + s] {
                    let L = (a - k).len, d = (a - k) / max(1, L)
                    if g(.ankleSlim) != 0 { let hw = an.halfWidth(a - d * (L * 0.08), d.perp, cap: L * 0.2); o.append(.limb(a: a - d * (L * 0.25), b: a + d * (L * 0.05), r: hw * 2.2, k: 0.28 * g(.ankleSlim))) }
                    let fc = a + d * (L * 0.16)
                    if g(.footSlim) != 0 || g(.footSmall) != 0 { o.append(.scale(c: fc, u: d.perp, rx: L * 0.5, ry: L * 0.32, kx: 0.2 * g(.footSmall) - 0.24 * g(.footSlim), ky: 0.2 * g(.footSmall))) }
                }
            }
            if let hL, let hR, let nk = b["neck"] {
                let hc = (hL + hR) / 2, sp = nk - hc, T = max(1, sp.len), ax = V2(sp.y, -sp.x) / T
                let wc = hc + sp * 0.36, ww = an.halfWidth(wc, ax, cap: T * 0.6), hw = an.halfWidth(hc, ax, cap: T * 0.6)
                let kw = 0.24 * (g(.waist) + all), kh = 0.2 * g(.hip) + 0.16 * all
                if kw != 0 { o.append(.scale(c: wc, u: ax, rx: ww * 2.1, ry: T * 0.42, kx: -kw, ky: 0)) }
                if kh != 0 { o.append(.scale(c: hc, u: ax, rx: hw * 2.1, ry: T * 0.36, kx: -kh, ky: 0)) }
            }
            if let sL, let sR, sw > 4 {
                let c = (sL + sR) / 2; var u = (sR - sL) / sw; if u.x < 0 { u = -u }; let v = V2(-u.y, u.x)
                for s in [sL, sR] { let sd = simd_dot(s - c, u) > 0 ? 1.0 : -1.0
                    let d = u * (sd * sw * (0.07 * g(.shoulder) - 0.04 * all)); if d != .zero { o.append(.move(c: s, u: u, rx: sw * 0.42, ry: sw * 0.5, d: d)) }
                    if g(.shoulderSquare) > 0 { o.append(.move(c: mix2(s, c, 0.42) + v * (sw * 0.12), u: u, rx: sw * 0.24, ry: sw * 0.2, d: v * (-0.055 * sw * g(.shoulderSquare)))); o.append(.move(c: s + v * (sw * 0.06), u: u, rx: sw * 0.22, ry: sw * 0.2, d: v * (0.04 * sw * g(.shoulderSquare)))) }
                }
                if let f = an.faces.min(by: { ($0.c - c).len < ($1.c - c).len }), (f.c - c).len < sw * 2 {
                    let nc = mix2(f.chin, c, 0.45)
                    if g(.neckSlim) != 0 { o.append(.scale(c: nc, u: u, rx: an.halfWidth(nc, u, cap: sw * 0.4) * 2, ry: sw * 0.35, kx: -0.24 * g(.neckSlim), ky: 0)) }
                    if g(.neckLong) > 0 { o.append(.move(c: f.at(0, 0), u: f.u, rx: f.ew * 4.2, ry: f.ew * 4.2, d: v * (0.17 * f.ew * g(.neckLong)))) }
                }
            }
        }
        if g(.headSmall) != 0 { for f in an.faces { let k = -0.13 * g(.headSmall); o.append(.scale(c: f.at(0, -0.9), u: f.u, rx: f.ew * 4.2, ry: f.ew * 4.6, kx: k, ky: k)) } }
    }

    /// 位移图：RG = 归一化位移
    static func field(_ ops: [Op], _ size: CGSize) -> (CIImage, Double)? {
        if ops.isEmpty { return nil }
        let k = 640 / max(size.width, size.height), w = max(4, Int(size.width * k)), h = max(4, Int(size.height * k)); let W = Double(size.width), H = Double(size.height)
        var b = [Float](repeating: 0, count: w * h * 4); var rows = [Double](repeating: 0, count: h)
        b.withUnsafeMutableBufferPointer { bp in rows.withUnsafeMutableBufferPointer { rp in
            let q = UnsafeSendable(bp.baseAddress!), rq = UnsafeSendable(rp.baseAddress!)
            DispatchQueue.concurrentPerform(iterations: h) { y in
                var mx = 0.0
                for x in 0..<w {
                    let p0 = V2((Double(x) + 0.5) / Double(w) * W, (Double(h - 1 - y) + 0.5) / Double(h) * H); var p = p0
                    for o in ops { p = o.map(p) }
                    let d = V2((p.x - p0.x) / W, (p.y - p0.y) / H), i = (y * w + x) * 4; mx = max(mx, max(abs(d.x), abs(d.y)))
                    q.p[i] = Float(d.x); q.p[i + 1] = Float(d.y); q.p[i + 3] = 1
                }
                rq.p[y] = mx
            }
        } }
        let img = b.withUnsafeBytes { CIImage(bitmapData: Data($0), bytesPerRow: w * 16, size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: nil) }
        return (img, rows.max() ?? 0)
    }
}
