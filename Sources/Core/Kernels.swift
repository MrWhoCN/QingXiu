import Foundation
import CoreImage

public enum Kernels {
    /// 每个着色器单独编译。系统按“参数形状”缓存着色器程序，同一段源码里形状相同的两个着色器会被认成同一个，
    /// 后用的那个会错用前一个的编译结果（整幅变黑或错色）。scripts/collide.sh 负责检查有没有再次撞号。
    static let table: [String: CIKernel] = {
        let full = source.replacingOccurrences(of: "SALT", with: ProcessInfo.processInfo.environment["QX_SALT"] ?? "0.0"), parts = full.components(separatedBy: "[[stitchable]]"), head = parts[0]
        let list = parts.dropFirst().enumerated().map { (i, t) in (i, "constant float QX_ID_\(i) = \(i).0;\n" + head + "[[stitchable]]" + t + (i < parts.count - 2 ? "\n}}" : "")) }; let out = Collector()
        DispatchQueue.concurrentPerform(iterations: list.count) { i in
            do { for k in try CIKernel.kernels(withMetalString: list[i].1) { out.add(k) } } catch { fatalError("着色器编译失败: \(error)") } }
        return out.d
    }()
    final class Collector: @unchecked Sendable { var d: [String: CIKernel] = [:]; let l = NSLock(); func add(_ k: CIKernel) { l.lock(); d[k.name] = k; l.unlock() } }
    public static func warmUp() { _ = table }
    enum ROI { case same, grow(Double), all }
    /// images 先于 args 传入
    static func run(_ n: String, _ ext: CGRect, _ imgs: [(CIImage, ROI)], _ args: [Any] = []) -> CIImage {
        let ex = imgs.map { $0.0.extent }, ro = imgs.map { $0.1 }
        let k = table[n]!
        let r: CIImage?
        if let ck = k as? CIColorKernel { r = ck.apply(extent: ext, arguments: imgs.map { $0.0 as Any } + args) }
        else {
            r = k.apply(extent: ext, roiCallback: { i, rect in
                guard Int(i) < ro.count else { return rect }
                switch ro[Int(i)] { case .same: return rect; case .grow(let g): return rect.insetBy(dx: -g, dy: -g); case .all: return ex[Int(i)] }
            }, arguments: imgs.map { $0.0 as Any } + args)
        }
        return r ?? imgs[0].0
    }
    static func f4(_ a: Double, _ b: Double = 0, _ c: Double = 0, _ d: Double = 0) -> CIVector { CIVector(x: a, y: b, z: c, w: d) }
    static func jbu(mask: CIImage, guideSmall: CIImage, guide: CIImage) -> CIImage {
        let e = guide.extent, st = e.width / mask.extent.width
        return run("jbu", e, [(mask.fit(e.size), .all), (guideSmall.fit(e.size), .all), (guide, .same)], [st])
    }
    static func gamma(_ i: CIImage) -> CIImage { run("toG", i.extent, [(i, .same)]) }
    static func linear(_ i: CIImage) -> CIImage { run("toL", i.extent, [(i, .same)]) }
    /// 自引导滤波：平滑小起伏，保留强边缘
    static func guided(_ g: CIImage, _ r: Double, _ eps: Double) -> CIImage {
        let e = g.extent
        if max(e.width, e.height) > 12000, r > 40 { // 超宽全景：大半径在缩小图上算系数，再放大应用；否则中间画面超过显卡上限，会反复拆分重算
            let f = min(16, r / 16), se = CGRect(x: 0, y: 0, width: (e.width / f).rounded(), height: max(4, (e.height / f).rounded())), q = r * se.width / e.width
            let s = GPU.bake(g.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).clampedToExtent().transformed(by: CGAffineTransform(scaleX: se.width / e.width, y: se.height / e.height), highQualityDownsample: true).cropped(to: se), se, linear: false)
            let m = s.blur(q), A = run("gfA", se, [(m, .same), (run("sq", se, [(s, .same)]).blur(q), .same)], [eps]), B = run("gfB", se, [(m, .same), (A, .same)])
            func up(_ i: CIImage) -> CIImage { GPU.bake(i.blur(q), se, linear: false).fit(e.size).transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY)) }
            return run("gfOut", e, [(g, .same), (up(A), .same), (up(B), .same)])
        }
        let m = g.blur(r), sq = run("sq", e, [(g, .same)]).blur(r)
        // 系数与均值分开存成不透明图：放进 alpha 通道会被模糊滤镜以不同精度处理
        let A = run("gfA", e, [(m, .same), (sq, .same)], [eps]), B = run("gfB", e, [(m, .same), (A, .same)]).blur(r)
        return run("gfOut", e, [(g, .same), (A.blur(r), .same), (B, .same)])
    }

    static let source = """
#include <CoreImage/CoreImage.h>
using namespace metal;
constant float3 LW = float3(0.2289, 0.6917, 0.0793);
static inline float3 G(float3 c){ return pow(max(c,SALT), float3(1.0/2.2)); }
static inline float3 Li(float3 c){ return pow(max(c,0.0), float3(2.2)); }
static inline float lum(float3 c){ return dot(c, LW); }
static inline float3 rgb2hsv(float3 c){
  float4 K=float4(0,-1.0/3.0,2.0/3.0,-1); float4 p=mix(float4(c.bg,K.wz),float4(c.gb,K.xy),step(c.b,c.g));
  float4 q=mix(float4(p.xyw,c.r),float4(c.r,p.yzx),step(p.x,c.r)); float d=q.x-min(q.w,q.y);
  return float3(abs(q.z+(q.w-q.y)/(6.0*d+1e-6)), d/(q.x+1e-6), q.x); }
static inline float3 hsv2rgb(float3 c){ float3 p=abs(fract(c.xxx+float3(1,2.0/3.0,1.0/3.0))*6.0-3.0); return c.z*mix(float3(1),saturate(p-1.0),c.y); }
static inline float hash(float2 p){ float3 q=fract(float3(p.xyx)*0.1031); q+=dot(q,q.yzx+33.33); return fract((q.x+q.y)*q.z); }
#define S(i) i.sample(i.transform(d.coord()))
#define SO(i,o) i.sample(i.transform(d.coord()+(o)))
// 用目标色替换色相，保留原有明暗细节
static inline float3 tintTo(float3 g, float3 t, float keep){ float l=lum(g), tl=max(lum(t),0.02); float3 r=t*(l/tl); return mix(r, t+(l-tl), 1.0-keep); }

extern "C" { namespace coreimage {
[[stitchable]] float4 toG(sample_t s){ return float4(G(s.rgb),1); }
[[stitchable]] float4 toL(sample_t s){ return float4(Li(s.rgb),1); }
[[stitchable]] float4 sq(sample_t s){ float l=lum(s.rgb); return float4(l*l,0,0,1); }
[[stitchable]] float4 gfA(sample_t m, sample_t q, float eps){ float l=lum(m.rgb); float v=max(q.r-l*l-0.0001,0.0); float a=v/(v+eps); return float4(a,a,a,1); }
[[stitchable]] float4 gfB(sample_t m, sample_t a){ return float4(m.rgb*(1-a.r),1); }
[[stitchable]] float4 gfOut(sample_t g, sample_t a, sample_t b){ return float4(g.rgb*a.r+b.rgb,1); }
[[stitchable]] float4 jbu(sampler m, sampler gs, sampler g, float st, destination d){
  float3 c=G(S(g).rgb); float4 a=0; float w=0;
  for(int y=-2;y<=2;y++) for(int x=-2;x<=2;x++){ float2 o=float2(x,y)*st; float3 e=G(SO(gs,o).rgb)-c; float k=exp(-dot(o,o)/(2.9*st*st)-dot(e,e)/0.006)+1e-5; a+=SO(m,o)*k; w+=k; }
  return float4((a/w).rgb,1); }
[[stitchable]] float4 mulMask(sample_t a, sample_t m, float ch){ float k = ch<0.5?m.r:(ch<1.5?m.g:m.b); return float4(a.rgb*k,1); }
[[stitchable]] float4 fillK(sample_t g, sample_t b, sample_t m){ return float4(mix(b.rgb,g.rgb,smoothstep(0.7,0.97,m.r)),1); }
[[stitchable]] float4 toneM(sample_t m1, sample_t a){ float k=m1.g*(1.0-0.9*max(a.r,max(a.g,a.b))); return float4(k,k,k,1); }
[[stitchable]] float4 cleanK(sample_t g, sample_t b, sample_t m){ float r=lum(g.rgb)/max(lum(b.rgb),0.03), rd=(g.r-g.g)-(b.r-b.g); float w=smoothstep(0.8,0.98,m.r)*smoothstep(0.78,0.92,r)*(1.0-smoothstep(0.05,0.11,rd)); return float4(w,w,w,1); }
// 比周围肤色暗很多的像素（眼线、睫毛、眉、鼻孔、发丝）不算皮肤；按全分辨率判断
[[stitchable]] float4 darkGuard(sample_t m, sample_t s, sample_t b){ float r=lum(s.rgb)/max(lum(b.rgb),0.03); float k=m.r*smoothstep(0.4,0.6,r); return float4(k,k,k,1); }
// 亮点在镜头里会散成更醒目的光斑：按亮度加权
[[stitchable]] float4 bokehW(sample_t s, sample_t inv){ float l=lum(max(s.rgb,0.0)); float w=inv.r*(1.0+5.0*smoothstep(0.5,1.1,l)); return float4(min(s.rgb,4.0)*w,1); }
[[stitchable]] float4 bokehA(sample_t s, sample_t inv){ float l=lum(max(s.rgb,0.0)); float w=inv.r*(1.0+5.0*smoothstep(0.5,1.1,l)); return float4(w,w,w,1); }
// 按景深在清晰与三级虚化之间过渡：feet=(脚的位置,视平线,是否看得到脚)
[[stitchable]] float4 depthK(sample_t s, sample_t a, sample_t b, sample_t c, float4 f, destination d){ float t=1.0; if(f.z>0.5){ float y=d.coord().y; t=y>=f.y?1.0:saturate(abs(y-f.x)/max(f.y-f.x,1.0)); } float k=t*3.0; float3 o=k<1.0?mix(s.rgb,a.rgb,k):(k<2.0?mix(a.rgb,b.rgb,k-1.0):mix(b.rgb,c.rgb,k-2.0)); return float4(o,1); }
[[stitchable]] float4 divMask(sample_t a, sample_t w, sample_t fb){ return w.r>0.02?float4(a.rgb/w.r,1):fb; }

// ---- 消除笔：按偏移图取像素，再用环带低频差做亮度衔接
[[stitchable]] float4 healPick(sampler s, sampler o, float2 sz, destination d){ float4 f=S(o); float4 c=S(s); if(f.b<=0.001&&f.a<=0.001) return float4(0,0,0,0); float3 p=SO(s,f.xy*sz).rgb; return float4(p,1); }
[[stitchable]] float4 healDiff(sample_t s, sample_t p, sample_t o){ float r=(o.a>0.5&&o.b<0.01)?1.0:0.0; return float4((s.rgb-p.rgb)*r,1); }
[[stitchable]] float4 healRing(sample_t o){ float r=(o.a>0.5&&o.b<0.01)?1.0:0.0; return float4(r,r,r,1); }
[[stitchable]] float4 healMix(sample_t s, sample_t p, sample_t o, sample_t df, sample_t dw){ float3 k=dw.r>0.004?df.rgb/dw.r:float3(0); return float4(mix(s.rgb,max(p.rgb+k*0.9,0.0),o.b),1); }

// ---- 皮肤：m=遮罩  a1=(祛斑,磨皮,统一) a2=(美白,红润,冷暖)+0.5 a3=(祛红,祛油,质感+0.5) a4=(立体+0.5)
[[stitchable]] float4 skinK(sample_t g0, sample_t s1, sample_t s2, sample_t gd, sample_t B, sample_t s3, sample_t mk, sample_t mc, sample_t a1, sample_t a2, sample_t a3, sample_t a4){
  float m=mk.r, mt=max(mc.r,m); if(mt<0.004) return g0; // m=磨皮范围（避开五官） mt=调色范围（含眉毛，避免眉边留下原来的颜色）
  float3 g=g0.rgb, hi=g-s1.rgb, mid=s1.rgb-gd.rgb, low=gd.rgb;
  // 瑕疵：明显比四周暗或红的小块。滑杆越大门槛越低；普通的明暗起伏不算
  float l2=max(lum(s2.rgb),0.05), dk=(l2-lum(s1.rgb))/l2, rd=((s1.r-s1.g)-(s2.r-s2.g))/l2, th=mix(0.075,0.022,a1.r);
  float bw=saturate(max(smoothstep(th,th*2.1,dk), smoothstep(th*0.62,th*1.5,rd)))*smoothstep(0.0,0.15,a1.r)*smoothstep(0.55,0.95,m);
  bw*=1.0-smoothstep(0.02,0.06,(l2-lum(s3.rgb))/l2); // 周围一大片都暗，是笑纹、下颌等结构阴影，不是斑点
  mid*=1.0-bw; low=mix(low, s2.rgb, bw*0.9); hi*=1.0-0.35*bw; // 纹理层基本保留，补过的地方不会发糊
  // 磨皮＝加深减淡：只收敛小而浅的起伏，幅度越大越像结构，越不动；毛孔层不参与
  float ml=lum(mid), a=a1.g; mid*=1.0-a*(ml<0.0?0.82:0.6)*exp(-ml*ml/0.0036);
  float df=lum(s3.rgb)-lum(low); low+=df*a*0.62*exp(-df*df/0.0016);
  hi*=1.0-0.22*saturate(a*2.0-1.0); float strand=smoothstep(0.03,0.09,abs(lum(hi))); // 发际线、碎发等强细节不参与质感调整
  // 肤色统一：只动颜色。差别大的多半是腮红等妆容，保留
  float ll=lum(low), bl=lum(B.rgb); float3 lc=low-ll, bc=B.rgb-bl, dc=bc-lc; low=ll+lc+dc*a1.b*0.6*exp(-dot(dc,dc)/0.0045)+(bl-ll)*a1.b*0.06;
  // 红血丝：红度超过局部均值的部分
  float ex=max(0.0,(low.r-low.g)-(B.r-B.g)-0.004)*a3.r; low+=float3(-0.55,0.4,0.3)*ex;
  // 油光：高于均值且偏白的高光
  float tx=(a3.b-0.5)*2.0; tx*=tx<0.0?0.58:0.75; float3 c=mix(g, low+mid+hi*(1.0+tx*(1.0-strand)), m);
  float mb=max(m, mt*step(bl+0.02,ll)*smoothstep(0.0,0.06,ll-bl)); // 压亮斑时把眉尾等保护区里的皮肤一起带上，避免留下白边
  float o=max(0.0,lum(c)-bl-0.07)*a3.g*mb; float3 hue=mix(B.rgb,float3(bl),0.45*smoothstep(0.55,0.9,lum(c))); c=mix(c-o*0.8, hue*(lum(c)/max(bl,0.05)), saturate(o*5.0)*0.25); // 亮处本来就偏白，补色要收着
  float sc=(a4.r-0.5)*2.0; c+=(ll-bl)*sc*(sc>0.0?0.5*(1.0-0.8*smoothstep(0.72,0.95,ll)):0.38)*(sc>0.0?m:mb);
  // 过亮而失去颜色的光斑：被压低后补回肤色，否则会发灰
  float hk=smoothstep(0.05,0.22,ll-bl)*saturate(a1.b*0.5+max(-sc,0.0)*0.8+a3.g*0.8)*0.5*mb; c=mix(c, hue*(lum(c)/max(bl,0.05)), hk);
  // 美白：按曲线提亮，越接近白提得越少，同时略减黄
  float w=(a2.r-0.5)*2.0, l=lum(c); if(w>0.0){ float t=l+w*0.4*l*(1.0-l)*(1.0-smoothstep(0.7,0.95,l)); c=c*(t/max(l,0.02)); l=t; c=mix(c,float3(l),w*0.12)+float3(0.0,0.0,0.010)*w*(1.0-smoothstep(0.7,0.92,l)); } else c+=w*0.5*l*(1.0-l);
  // 红润：正值加一点血色；负值是减少泛红，不是加绿
  float ro=(a2.g-0.5)*2.0; if(ro>0.0) c+=ro*float3(0.022,-0.010,0.002); else { float rr=max(0.0,c.r-c.g); c=mix(c,float3(lum(c)),-ro*0.30)+float3(-0.10,0.0,0.10)*rr*(-ro); }
  float wa=(a2.b-0.5)*2.0; c+=wa*float3(0.020,0.001,-0.030)*(1.0-0.5*smoothstep(0.75,0.95,lum(c)));
  return float4(mix(g,c,mt),1); }

// ---- 衣物：压掉中频明暗（褶皱），保留织物纹理
[[stitchable]] float4 clothK(sample_t g, sample_t s1, sample_t gd, sample_t mk, float wr, float cl){ float m=mk.r; float3 hi=g.rgb-s1.rgb, mid=s1.rgb-gd.rgb;
  return float4(mix(g.rgb, gd.rgb+mid*(1.0-0.92*wr)+hi*(1.0+cl*1.2), m),1); }

// ---- 头发
[[stitchable]] float4 hairK(sample_t g0, sample_t s1, sample_t gd, sample_t mk, float4 p, float4 q, float4 t){ // p=(染发,光泽,柔顺,提亮) q=(加深)
  float m=mk.b; if(m<0.004) return g0; float3 g=g0.rgb;
  g=mix(g, s1.rgb*0.55+gd.rgb*0.45+(g-s1.rgb)*0.3, p.z*0.75);
  float l=lum(g), bl=lum(gd.rgb);
  g*=1.0-q.x*0.45; g+=p.w*0.3*(1.0-smoothstep(0.0,0.5,l))*(0.12+l);
  if(p.x>0){ float x=lum(g); float tl=lum(t.rgb); float3 d=t.rgb*(0.25+1.25*x/max(0.18,bl*0.6+0.12)); d=mix(d, t.rgb*(x/max(tl,0.05)),0.55); g=mix(g, d, p.x*0.72); }
  g+=p.y*max(0.0,l-bl)*1.5+p.y*0.05*smoothstep(0.02,0.12,l-bl);
  return float4(mix(g0.rgb,max(g,0.0),m),1); }
[[stitchable]] float4 flyK(sample_t g, sample_t cl, sample_t ring, float a){ return float4(mix(g.rgb,cl.rgb,saturate(ring.r*a)),1); }
[[stitchable]] float4 ringK(sample_t dil, sample_t m1, sample_t reg){ return float4(saturate(dil.b*1.6)*(1.0-smoothstep(0.35,0.75,m1.b))*(1.0-smoothstep(0.1,0.6,m1.g))*reg.r,0,0,1); }

// ---- 脸部细节与妆容（工作在 gamma 空间）
[[stitchable]] float4 faceK(sampler im, sampler lo, sampler big, sampler A, sampler B, sampler C, sampler D, sampler E, sampler F, sampler H, sampler M,
   float4 u1, float4 u2, float4 u3, float4 u4, float4 u5, float4 u6, float4 u7, float4 lipC, float4 blC, float4 esC, float4 brC, float4 irC, float4 skC, float4 pup, float4 hrC, destination d){
  // u1=(黑眼圈,法令纹,抬头纹,颈纹) u2=(牙白,牙黄,牙亮,亮眼) u3=(眼白,血丝,瞳孔清晰,美瞳) u4=(眼神光,卧蚕,口红,唇光) u5=(腮红,眉,眼影,眼线) u6=(睫毛,修容,高光,发际线) u7=(眼宽)
  float3 g=S(im).rgb; float4 f0=S(F); if(S(C).a<0.5&&f0.a<0.5) return float4(g,1); float3 l=S(lo).rgb, b=S(big).rgb; float4 a=S(A),bb=S(B),c=S(C),e=S(D),n=S(E),f=S(F),h=S(H); float sk=S(M).g; float L=lum(g);
  // 皱纹：只抬起比周围暗的中频
  float wr=sk*saturate(e.g*u1.y+e.b*u1.z*(1.0-f.g)+n.r*u1.w); float3 dl=max(0.0,b-l)*1.0; g+=dl*wr*0.95; g=mix(g, g-(l-b)*0.35, wr*0.6);
  // 黑眼圈
  float dc=e.r*u1.x*sk; float df=max(0.0,min(skC.a,lum(b)+0.12)-lum(b)); g+=dc*df*0.5; g=mix(g, g-(b-lum(b))+(skC.rgb-lum(skC.rgb))*(lum(b)/max(skC.a,0.05)), dc*0.38);
  // 牙齿：口腔内偏亮、低饱和
  L=lum(g); float mx=max(g.r,max(g.g,g.b)), mn=min(g.r,min(g.g,g.b)); float sat=(mx-mn)/max(mx,0.01); float th=a.g*smoothstep(0.26,0.46,L)*(1.0-smoothstep(0.1,0.19,(g.r-g.g)/max(mx,0.01))); a.r*=1.0-th;
  g=mix(g, float3(L)+(g-L)*0.25, th*u2.y*0.85); g=mix(g, g+float3(-0.004,0.0,0.03), th*u2.y); g+=th*u2.x*0.5*g*(1.0-g)+th*u2.x*0.02; g*=1.0+th*u2.z*0.3;
  // 眼睛
  float ir=n.g, sc=a.b*(1.0-smoothstep(0.1,0.6,ir)); L=lum(g); mx=max(g.r,max(g.g,g.b)); mn=min(g.r,min(g.g,g.b)); sat=(mx-mn)/max(mx,0.01);
  float scw=sc*smoothstep(0.22,0.42,L)*(1.0-smoothstep(0.35,0.6,sat));
  g=mix(g,float3(L)+(g-L)*0.3,scw*u3.y*0.9); g+=scw*u3.x*0.28*g*(1.0-g); g+=h.b*u2.w*0.22*g*(1.0-g)*1.6; g+=(g-l)*a.b*(u2.w*0.7);
  g+=(g-l)*ir*u3.z*0.6; g+=ir*u3.z*0.1*g*(1.0-g);
  if(u3.w>0){ float r1=length(d.coord()-pup.xy), r2=length(d.coord()-pup.zw), r=min(r1,r2)/(u7.x*0.2); float ring=smoothstep(0.32,0.5,r)*(1.0-smoothstep(0.75,1.05,r)); float il=lum(g); float3 ic=irC.rgb*(il*1.7+0.05)+(g-il)*0.5; g=mix(g,ic,ir*ring*u3.w*0.62*(1.0-smoothstep(0.5,0.8,il))); }
  if(u4.x>0){ float rr=u7.x*0.045; float2 o=float2(-0.055,0.075)*u7.x; float q=min(length(d.coord()-pup.xy-o),length(d.coord()-pup.zw-o)); g=mix(g,float3(0.97),(1.0-smoothstep(rr*0.7,rr*1.25,q))*a.b*u4.x*0.9); }
  g+=n.b*u4.y*0.09-f.b*u4.y*0.075;
  // 妆容
  float lb=lum(b); float tl=lum(lipC.rgb), lg=lum(g); float3 lc=mix(lg,lg-(lb-tl)*0.42,step(tl,lb))+(lipC.rgb-tl)*0.76*smoothstep(0.0,0.3,lg)*(1.0-0.55*smoothstep(0.62,0.95,lg)); g=mix(g,lc,a.r*u4.z*0.74); L=lum(g); float sp=smoothstep(0.02,0.14,lum(g)-lum(b)); g+=a.r*u4.w*(sp*0.32+0.03);
  { float lb2=lum(g); float3 bt=float3(lb2)*0.985+(g-lb2)*0.7+(blC.rgb-lum(blC.rgb))*0.62*smoothstep(0.05,0.6,lb2)+float3(0,0,0.012); g=mix(g, bt, c.r*sk*u5.x*0.5); } // 腮红只改颜色，不压暗
  { float bd=smoothstep(0.03,0.22,lum(b)-lum(l)+0.05); float3 bt=l*0.45+brC.rgb*(0.25+0.25*lum(b))+(g-l)*1.25; g=mix(g, min(g,bt), bb.r*u5.y*(0.08+0.62*bd)); } // 眉：沿原有眉色加深，保留毛流
  g=mix(g, g*mix(float3(1),esC.rgb*1.25,0.85), bb.g*(1.0-a.b)*u5.z*0.6);
  { float dk0=smoothstep(0.02,0.2,lum(b)-lum(l)); g=mix(g, float3(0.07,0.055,0.055), bb.b*u5.w*(0.22+0.6*dk0)); // 眼线：顺着已有的睫毛根部加深
    float ld=lum(l)-lum(g), la=h.r*u6.x*(1.0-a.b*0.7); g-=la*max(0.0,ld)*1.9; g*=1.0-la*0.42*smoothstep(0.03,0.2,lum(b)-lum(g)); g=max(g,0.0); } // 睫毛：加深加密原有的毛流，不凭空画线
  g*=mix(float3(1),float3(0.80,0.69,0.62),c.g*sk*u6.y*0.85); g+=c.b*(1.0-f.g)*sk*u6.z*0.42*g*(1.05-g);
  g=mix(g, hrC.rgb*(0.55+0.9*lum(g)), h.g*u6.w*0.62*smoothstep(0.1,0.5,hrC.a));
  return float4(max(g,0.0),1); } // 不截断：RAW 高光大于 1 的部分留给后面的影调处理
[[stitchable]] float4 nailK(sample_t g, sample_t r, sample_t m1, float4 c, float a){ float l=lum(g.rgb); float3 t=c.rgb*(0.3+0.72*l)+0.25*smoothstep(0.78,0.97,l); return float4(mix(g.rgb,t,r.b*a*0.88*smoothstep(0.2,0.6,m1.r)),1); }

// ---- 变形：双三次采样
[[stitchable]] float4 warpK(sampler s, sampler f, sampler pm, float2 sz, float hq, destination d){
  float2 o=S(f).xy*sz*S(pm).r; // pm：人物及其附近为 1，向外平滑降到 0，背景线条保持笔直
  if(dot(o,o)<1e-4) return S(s); float2 p=d.coord()+o; if(hq<0.5) return s.sample(s.transform(p));
  float2 b=floor(p-0.5)+0.5, t=p-b; float2 w0=t*(-0.5+t*(1.0-0.5*t)), w1=1.0+t*t*(-2.5+1.5*t), w2=t*(0.5+t*(2.0-1.5*t)), w3=t*t*(-0.5+0.5*t);
  float2 w12=w1+w2, p12=b+w2/w12, p0=b-1.0, p3=b+2.0; float4 r=0; float k=0;
  #define T(x,y,w) { float ww=(w); r+=s.sample(s.transform(float2(x,y)))*ww; k+=ww; }
  T(p12.x,p0.y,w12.x*w0.y) T(p0.x,p12.y,w0.x*w12.y) T(p12.x,p12.y,w12.x*w12.y) T(p3.x,p12.y,w3.x*w12.y) T(p12.x,p3.y,w12.x*w3.y)
  return float4(max(r.rgb/k,0.0),1); }

// ---- 重新打光（线性）：只改变大范围明暗，不碰纹理
[[stitchable]] float4 relightK(sample_t s, sample_t nr, sample_t lo, sample_t m, sample_t mb, float4 L, float4 p, float4 q, float4 fc, float4 z, destination dst){
  // L=(方向,包裹) p=(主光,补光,冷暖,轮廓) q=(背景,原光gx,gy,减弱原光) fc=(脸中心,瞳距,提亮) z=(脸部当前亮度,后续还会加的曝光,0,0)
  float3 c=max(s.rgb,0.0); float w=smoothstep(0.05,0.95,m.r); float3 n=normalize(nr.rgb*2.0-1.0); float bl=lum(lo.rgb), yl=max(pow(max(bl,0.0),2.2),1e-4);
  float d=saturate((dot(n,L.xyz)+L.w)/(1.0+L.w)); float2 r=(dst.coord()-fc.xy)/fc.z; float dist=length(r*float2(1.0,0.8)); float focus=exp(-dist*dist/22.0);
  float st=log2(yl/max(z.x,1e-3)); // 比脸部平均亮度高 / 低多少档
  float lit=smoothstep(0.1,1.1,st);  // 已经受光的部分
  float key=p.x*2.1*(d-0.62)*(0.4+0.6*focus); key*=key>0.0?1.0-0.75*lit:1.0;
  float lift=fc.w*1.25*(0.6+0.4*exp(-dist*dist/16.0)); lift*=lift>0.0?1.0-0.8*lit:1.0; // 整个人一起提，亮处少提
  float fill=p.y*0.95*(1.0-smoothstep(-1.6,0.1,st))*smoothstep(0.0,0.08,bl)*(1.0-0.65*m.b); // 暗部补光，头发少补，保持乌黑
  float even=-q.w*(q.y*n.x+q.z*n.y)*exp(-dist*dist/6.0)*0.8 - q.w*0.55*max(0.0,st-0.35)*(1.0-m.b); // 减弱原有明暗和光斑
  float ev=key+lift+fill+even; ev=1.4*tanh(ev/1.4);
  if(ev>0.0){ float room=max(0.0,log2(0.62/(yl*exp2(z.y)))); ev=room>1e-3?room*(1.0-exp(-ev/room)):0.0; } else ev*=smoothstep(0.02,0.25,bl); // 离过亮越近，能加的越少
  float3 wm=mix(float3(1),float3(1.055,1.0,0.925),p.z); wm/=dot(wm,LW);
  float3 o=c*exp2(ev*w)*mix(float3(1),wm,w*saturate(d*1.2)*saturate(p.x*2.0)*(1.0-0.5*lit));
  // 轮廓光：沿背对主光的一侧；带一半中性色，避免头发边缘发橙
  float2 bk=-L.xy/max(length(L.xy),1e-3); float side=smoothstep(-0.1,0.7,dot(n.xy,bk)+n.y*0.35); float band=saturate((1.0-mb.r)*2.0)*w*side*(1.0-0.8*smoothstep(0.35,0.75,bl)); o+=mix(o,float3(lum(o)),0.5)*p.w*band*1.1+p.w*band*0.018;
  o*=exp2(-q.x*1.0*(1.0-w)*smoothstep(1.0,9.0,dist)*(1.0-z.z*smoothstep(0.7,0.98,lum(c)))); // JPEG 已经死白的天空不压，否则会变成一片平灰
  float mx=max(o.r,max(o.g,o.b)), m0=max(c.r,max(c.g,c.b)), lim=max(0.82,m0); if(mx>lim){ float t=lim+(1.02-min(lim,1.0))*(1.0-exp(-(mx-lim)/0.25)); o*=max(t,m0)/mx; }
  return float4(o,1); }

// ---- 影调（线性输入输出）
[[stitchable]] float4 toneK(sample_t s, sample_t bs, sample_t mk, float4 wb, float4 p, float4 q){ // wb=(rgb,ev) p=(对比,高光,阴影,白) q=(黑,RAW肩部,褪色,RAW解码时已加的曝光)
  float3 c=max(s.rgb,0.0)*wb.rgb*exp2(wb.w); float bl=pow(max(lum(Li(bs.rgb)*wb.rgb)*exp2(wb.w),0.0),1.0/2.2);
  float m0=max(c.r,max(c.g,c.b))*exp2(-q.w), hm=p.y<0?smoothstep(0.5,1.08,bl):smoothstep(0.38,1.0,bl), sm=1.0-smoothstep(0.02,0.58,bl); float3 ob=Li(bs.rgb); float dead=q.y>0.5?0.45*smoothstep(0.86,1.0,bl):0.9*smoothstep(0.82,0.98,clamp(min(ob.r,min(ob.g,ob.b)),min(s.r,min(s.g,s.b))-0.03,min(s.r,min(s.g,s.b))+0.03)); // 平滑处用底图、边缘处贴着本像素：既没有断层也没有灰边。 // 用平滑过的原图判断：逐像素会放大天空的色阶，出现断层，不能按加完曝光的亮度。JPEG 里已经死白的地方没有细节可找，压了只会变平灰
  float ks=p.y<0?1.0-smoothstep(0.1,0.7,mk.g)*(q.y>0.5?0.45:0.72):1.0; // 受光的皮肤只轻轻压：压多了会发灰，像蒙了一层粉
  c*=exp2(p.y*(p.y<0?1.15*(1.0-dead)*ks:1.5)*hm+p.z*1.9*sm);
  float sh=q.y>0.5?1.0:saturate(wb.w*3.0); // RAW 总是需要高光过渡；JPEG 只在加曝光时
  if(sh>0.0){ float m=max(c.r,max(c.g,c.b)), k0=q.y>0.5?0.8:0.88; if(m>k0){ float a=1.0-k0, mn=min(c.r,min(c.g,c.b)); // 只压缩最亮和最暗通道，中间通道按比例取：色相不变，肤色高光不会发黄
    float Mx=k0+a*(1.0-exp(-(m-k0)/(a*1.6))), Mn=mn>k0?k0+a*(1.0-exp(-(mn-k0)/(a*1.6))):mn; float3 hp=m-mn>1e-4?Mn+(c-mn)*((Mx-Mn)/(m-mn)):float3(Mx); c=mix(c, mix(hp,float3(Mx),saturate((m-1.0)*0.24)), sh);
    } if(q.y>0.5&&c.b>c.g&&c.g>c.r) c.g+=smoothstep(0.6,1.3,m0)*0.42*(c.b-c.g)*saturate((c.g-c.r)/max(c.b-c.r,1e-4)*2.5); } // 明亮的蓝天视觉上会发紫，绿色向蓝色靠拢抵消；按压缩前的亮度判断
  float3 g=min(G(c),1.6);
  g+=p.w*0.22*g*g*(p.w>0?1.0:g); float3 iv=saturate(1.0-g); g+=q.x*0.2*iv*iv*iv*(q.x<0?1.0:0.9); g=max(g,0.0);
  float k=p.x; if(k>0){ float3 x=saturate(g); g+=k*0.95*x*(1.0-x)*(2.0*x-1.0); } else { float3 x=saturate(g); g+=k*1.05*x*(1.0-x)*(2.0*x-1.0); }
  g=mix(g, g*0.86+0.09, q.z);
  return float4(Li(g),s.a); }
[[stitchable]] float4 presK(sample_t s, sample_t b1, sample_t b2, sample_t mk, float4 p0){ float sk=mk.g; float4 p=float4(p0.x*(p0.x>0?1.0-0.65*sk:1.0-0.3*sk), p0.y*(1.0-0.55*sk), 0, p0.w); // 皮肤上自动减弱，避免显脏发橙
 // 纹理,清晰度
  float3 g=G(s.rgb); float l=lum(g), l1=lum(b1.rgb), l2=lum(b2.rgb); float mt=1.0-pow(abs(2.0*saturate(l)-1.0),3.0);
  float dd=(l-l1)*p.x*1.5+(l1-l2)*p.y*1.15*mt+(l-l1)*max(p.y,0.0)*0.55; g*=max(0.0,1.0+dd/max(l,0.06)); 
  return float4(Li(g),1); }

[[stitchable]] float4 colorK(sampler s, sampler cv, float4 p, float4 h1, float4 h2, float4 s1, float4 s2, float4 l1, float4 l2, float4 gs, float4 gm, float4 gh, float4 gg, float4 gp, destination d){ // p=(自然饱和,饱和,曲线开,0)
  float4 px=S(s); float3 g=saturate(G(px.rgb));
  if(p.z>0.5){ float3 t=g*255.0+0.5; g=float3(cv.sample(cv.transform(float2(t.r,0.5))).r, cv.sample(cv.transform(float2(t.g,0.5))).g, cv.sample(cv.transform(float2(t.b,0.5))).b); }
  float l=lum(g); float mx=max(g.r,max(g.g,g.b)), mn=min(g.r,min(g.g,g.b)), st=mx-mn;
  float skin=saturate(1.0-abs(rgb2hsv(g).x-0.06)*14.0); float vb=p.x*(1.0-smoothstep(0.0,0.75,st))*(1.0-0.82*skin*step(0.0,p.x)); g=l+(g-l)*max(0.0,1.0+vb+p.y*(p.y>0?1.0-0.35*skin:1.0));
  float3 v=rgb2hsv(saturate(g)); float hd=v.x*360.0; const float ct[9]={0,30,60,120,180,225,270,315,360}; float hh[9]={h1.x,h1.y,h1.z,h1.w,h2.x,h2.y,h2.z,h2.w,h1.x}, ss[9]={s1.x,s1.y,s1.z,s1.w,s2.x,s2.y,s2.z,s2.w,s1.x}, ll[9]={l1.x,l1.y,l1.z,l1.w,l2.x,l2.y,l2.z,l2.w,l1.x};
  float ah=0,as=0,al=0; for(int i=0;i<8;i++) if(hd>=ct[i]&&hd<=ct[i+1]){ float t=smoothstep(0.0,1.0,(hd-ct[i])/(ct[i+1]-ct[i])); ah=mix(hh[i],hh[i+1],t); as=mix(ss[i],ss[i+1],t); al=mix(ll[i],ll[i+1],t); break; }
  float cw=smoothstep(0.03,0.2,v.y); if(ah!=0||as!=0||al!=0){ float l0=lum(g); float3 r=hsv2rgb(float3(fract(v.x+ah*cw*30.0/360.0+1.0),v.y,v.z)); float lr=lum(r); r=lr+(r-lr)*max(0.0,1.0+as*cw); r*=(l0/max(lum(r),0.004)); r*=1.0+al*0.55*cw; g=saturate(r); }
  if(gp.z>0.5) g=float3(lum(g));
  l=pow(saturate(lum(g)),exp2(-gp.x)); float bw=0.25+0.5*gp.y; float ws=1.0-smoothstep(0.0,bw,l), wh=smoothstep(1.0-bw,1.0,l), wm=max(0.0,1.0-ws-wh); g+=gg.rgb+gg.a; g+=ws*(gs.rgb+gs.a)+wm*(gm.rgb+gm.a)+wh*(gh.rgb+gh.a);
  return float4(Li(saturate(g)),1); }

[[stitchable]] float4 clipK(sample_t s, float2 on){ // 高光溢出红，暗部溢出蓝（按 sRGB 判断）
  float3 c=s.rgb; float3 q=float3(1.2249*c.r-0.2247*c.g, -0.0420*c.r+1.0419*c.g, -0.0197*c.r-0.0786*c.g+1.0979*c.b);
  if(on.x>0.5&&max(q.r,max(q.g,q.b))>=0.991) return float4(1.0,0.03,0.03,1); if(on.y>0.5&&min(q.r,min(q.g,q.b))<=0.0004) return float4(0.03,0.12,1.0,1); return s; }

// ---- 背景
[[stitchable]] float4 coreM(sample_t m){ float k=smoothstep(0.9,1.0,m.r); return float4(k,k,k,1); }
// 换背景：先减去透进来的旧背景，再把发丝和边缘上残留的旧背景颜色换回人物自身的颜色，只保留明暗
[[stitchable]] float4 bgFill(sample_t s, sample_t m, sample_t be, sample_t nb, sample_t inn, sample_t nr, float raw){ float a=smoothstep(0.06,0.94,m.r); float3 f=(s.rgb-(1.0-a)*be.rgb)/max(a,0.12); f=mix(s.rgb,clamp(f, s.rgb*0.35, s.rgb*2.2+0.02),1.0-a);
  float edge=max(1.0-a, 1.0-smoothstep(0.55,0.98,nr.r)); float3 own=inn.rgb*(max(lum(f),0.0)/max(lum(inn.rgb),0.004)); float like=length(f/max(lum(f),0.01)-inn.rgb/max(lum(inn.rgb),0.01)); f=mix(f, own, edge*smoothstep(0.15,0.7,like)*0.9); f*=mix(1.0,min(1.0,(lum(inn.rgb)*1.9+0.03)/max(lum(f),1e-3)),edge*0.7);
  return float4(raw>0.5?f:mix(nb.rgb,f,a),1); }
[[stitchable]] float4 cutK(sample_t s, sample_t m){ float a=smoothstep(0.06,0.94,m.r); return float4(max(s.rgb,0.0)*a,a); }
[[stitchable]] float4 bgAdj(sample_t s, sample_t bl, sample_t cl, sample_t m, float4 p){ float k=1.0-smoothstep(0.05,0.85,m.r); float3 b=mix(s.rgb,bl.rgb,p.x>0?1.0:0.0); b=mix(b,cl.rgb,p.y); b*=exp2(p.z*1.6); b=mix(float3(lum(b)),b,1.0+p.w); return float4(mix(s.rgb,max(b,0.0),k),1); }
[[stitchable]] float4 skyLand(sample_t m){ float v=(1.0-saturate(m.g))*(1.0-smoothstep(0.05,0.4,m.r)); return float4(v,v,v,1); }
[[stitchable]] float4 skyEdge(sample_t be, sample_t ld, sample_t s, sample_t l){ float e=saturate(4.0*s.r*l.r); return float4(e*smoothstep(0.70,0.90,lum(ld.rgb)/max(lum(be.rgb),1e-3)),e,0,1); }
// 换天空：整片新天空的明暗先向现场靠拢一半（bw、nw 是很大范围的平均）；隐在雾里的山脊附近，再向原来的雾色靠拢，否则雾的边缘像在发光
[[stitchable]] float4 skyK(sample_t s, sample_t m, sample_t be, sample_t nb, sample_t eg, sample_t ln, sample_t nl, sample_t bw, sample_t nw, sample_t ld, sample_t ne){ float a=smoothstep(0.04,0.92,m.g)*(1.0-smoothstep(0.2,0.7,m.r)); float3 f=max((s.rgb-a*be.rgb)/max(1.0-a,0.2),s.rgb*0.12); f=max(f,min(s.rgb,ld.rgb*0.85)*smoothstep(0.03,0.2,ne.r)); f=mix(s.rgb,min(f,s.rgb),smoothstep(0.0,0.25,a)); // 分离出的地面颜色不会比旁边的地面暗很多，山脊不留黑线
  float g=clamp(sqrt(max(lum(bw.rgb),1e-3)/max(lum(nw.rgb),1e-3)),0.75,1.7), hz=eg.r/max(eg.g,1e-4)*smoothstep(0.0005,0.01,eg.g), k=hz*smoothstep(0.02,0.42,ln.r)*0.85;
  float3 n=nb.rgb*g; float t=max(n.r,max(n.g,n.b)); if(t>0.75) n*=(0.75+0.25*(1.0-exp(-(t-0.75)/0.25)))/t; n*=mix(float3(1.0),clamp(be.rgb/max(nl.rgb*g,1e-3),0.35,3.0),k); return float4(mix(f,n,a),1); }

// ---- 风景
[[stitchable]] float4 shTint(sample_t s, float k){ float3 g=G(s.rgb); float l=lum(g), w=(1.0-smoothstep(0.05,0.6,l))*smoothstep(0.0,0.06,l); g+=k*w*float3(0.035,-0.03,0.035); return float4(Li(max(g,0.0)),1); }
// 雾的模型：看到的颜色 = 景物 × 透过率 + 雾光 × (1 − 透过率)。H 是当地雾的颜色（明度归一），la 是雾光亮度
[[stitchable]] float4 hzA(sample_t s, float la, float w0){ float3 g=G(s.rgb); float w=saturate(min(g.r,min(g.g,g.b))/la); w=pow(w,6.0)+w0*0.0004; return float4(g*w,1); }
[[stitchable]] float4 hzB(sample_t s, float2 la){ float3 g=G(s.rgb); float w=saturate(min(g.r,min(g.g,g.b))/la.x); w=pow(w,6.0)+la.y*0.0004; return float4(w,w,w,1); }
// 雾只会偏蓝或偏暖，不会偏绿：把绿—品红方向的偏差压到很小，并在证据不足的地方退回整幅画面的雾色
[[stitchable]] float4 hzN(sample_t a, sample_t b, float3 gl){ float3 h=a.rgb/max(b.r,1e-5); h/=max(lum(h),1e-3); h=mix(gl,h,smoothstep(0.004,0.08,b.r)); float bw=clamp((h.b-h.r)*0.5,-0.10,0.13), gm=clamp(h.g-(h.r+h.b)*0.5,-0.012,0.012); h=float3(1.0-bw,1.0+gm,1.0+bw); return float4(h/lum(h),1); }
[[stitchable]] float4 hzD(sample_t s, sample_t h, float la){ float3 r=G(s.rgb)/max(h.rgb*la,0.05); float d=saturate(min(r.r,min(r.g,r.b))); return float4(d,d,d,1); }
// 以亮度为引导的平滑：结果的边缘跟随照片本身的边缘，山脊不会有亮边
[[stitchable]] float4 gpA(sample_t s, sample_t p){ float i=lum(G(s.rgb)); return float4(i,p.r,i*p.r,1); }
[[stitchable]] float4 gpB(sample_t s, float z){ float i=lum(G(s.rgb)); return float4(i*i+z,0,0,1); }
[[stitchable]] float4 gpC(sample_t m, sample_t q, float2 ep){ float a=clamp((m.b-m.r*m.g)/max(q.r-m.r*m.r+ep.x,1e-5),-1.5,3.0); return float4(a,m.g-a*m.r,ep.y,1); }
[[stitchable]] float4 gpD(sample_t ab, sample_t s, float2 r){ float v=clamp(ab.r*lum(G(s.rgb))+ab.g,r.x,r.y); return float4(v,v,v,1); }
[[stitchable]] float4 hazeK(sample_t s, sample_t dk, sample_t h, sample_t m1, sample_t m2, float4 p, float la){ // p=(去雾,远景通透,远景冷暖,0)
  float3 g=G(s.rgb), H=h.rgb, A=H*la; float d=saturate(dk.r), sky=m2.g*(1.0-m1.r), far=smoothstep(0.2,0.66,d), blue=smoothstep(0.0,0.05,H.b-H.r);
  float P=(max(p.x,0.0)+max(p.y,0.0)*far)*(1.0-0.5*sky)*(1.0-0.6*m1.g);
  float3 o=g; if(P>0.0){
    float t=max(0.24,1.0-0.84*d*min(P,1.2)); float3 r=g/max(A,0.05); float rl=dot(r,LW); float3 q=mix(r*(1.0-(1.0-rl)/t)/max(rl,0.02), 1.0-(1.0-r)/t, 0.42), fl=r*0.3; q=0.5*(q+fl+sqrt((q-fl)*(q-fl)+0.0016));
    float kn=saturate(P*d*1.5)*0.72*blue*(1.0-0.9*sky); float3 N=mix(H,float3(1),kn); N/=lum(N); // 雾带来的蓝色随去雾一起减掉，天空本身的蓝保留
    o=q*N*la; o*=pow(max(lum(g),0.02)/max(lum(o),0.02),0.34); float l=lum(o); o=max(l+(o-l)*(1.0+0.22*min(P,1.0)*d*(1.0-sky)),0.0);
  }
  if(p.x<0.0) o=mix(o,A,-p.x*(0.2+0.45*d)); if(p.y<0.0) o=mix(o,A,-p.y*0.8*smoothstep(0.12,0.62,d)*(1.0-0.5*sky));
  if(p.z!=0.0){ float w=p.z*mix(smoothstep(0.15,0.6,d),0.35,sky); float l=lum(o); o*=float3(1.0+0.13*w,1.0+0.012*w,1.0-0.17*w); o*=l/max(lum(o),1e-3); }
  return float4(Li(o),1); }
// 层次与质感、天空、植被
[[stitchable]] float4 scapeK(sample_t s, sample_t f1, sample_t g1, sample_t g2, sample_t dk, sample_t m1, sample_t m2, float4 p, float4 q, float4 v, float H0, destination dst){ // p=(层次,前景,0,0) q=(压暗,云层,蓝度,0) v=(鲜活,冷暖)
  float3 g=G(s.rgb); float l=lum(g), a=lum(f1.rgb), b=lum(g1.rgb), c=lum(g2.rgb), d=saturate(dk.r), sky=m2.g*(1.0-m1.r), land=1.0-sky, sk=1.0-0.8*m1.g, far=smoothstep(0.2,0.66,d), near=1.0-smoothstep(0.25,0.6,d);
  float dd=((b-c)*1.7+(l-b)*0.75)*p.x*(1.0+0.9*far)*land*sk + ((l-a)*1.25+(l-b)*0.8)*p.y*near*land*sk + ((b-c)*2.6+(l-b)*1.3)*q.y*sky;
  dd/=1.0+abs(dd)*(dd>0?4.5:3.0); g*=max(0.0,1.0+dd/max(l,0.07));
  if(q.x!=0.0) g*=exp2(-q.x*land*(1.0-m1.r)*far*smoothstep(q.w-0.12,1.0,dst.coord().y/H0)*0.3); // 渐变灰镜也会压到远处的山顶，这样山脊边缘才接得上
  if(sky>0.0){ float y=dst.coord().y/H0; l=lum(g); float lo=smoothstep(q.w,1.0,y), kd=q.x*(sky*(0.2+0.95*lo)); g*=exp2(-kd*(1.0-0.55*smoothstep(-0.03,0.07,l-c)*step(0.0,q.x))*0.55); if(kd>0.0){ float n=lum(g); float st=max(g.r,max(g.g,g.b))-min(g.r,min(g.g,g.b)); g=n+(g-n)*(1.0+1.1*kd*(1.0-smoothstep(0.12,0.38,st))); } // 越靠上越暗，像用了渐变灰镜；压暗时保住颜色
    if(q.z!=0.0){ l=lum(g); float w=q.z*sky*(1.0-0.75*smoothstep(0.78,0.98,l)); float3 ch=g-l; g=l+ch*(1.0+(q.z>0?1.1:1.0)*w)+max(w,0.0)*float3(-0.05,0.0,0.055); g*=l/max(lum(g),1e-3); } }
  if(v.x!=0.0||v.y!=0.0){ g=saturate(g); float3 hs=rgb2hsv(g); float hd=hs.x*360.0, gw=smoothstep(48.0,78.0,hd)*(1.0-smoothstep(158.0,196.0,hd))*smoothstep(0.05,0.2,hs.y)*land*(1.0-m1.r*0.85); if(gw>0.0){ l=lum(g);
      float nh=hd+(v.y>0?(1.0-smoothstep(110.0,165.0,hd))*19.0:-(smoothstep(58.0,100.0,hd))*21.0)*abs(v.y)*gw; nh+=max(v.x,0.0)*gw*(1.0-smoothstep(85.0,125.0,hd))*9.0; float ns=hs.y*(1.0+v.x*gw*(v.x>0?0.52*(1.0-smoothstep(0.35,0.75,hs.y)):0.7)); float3 r=hsv2rgb(float3(fract(nh/360.0),saturate(ns),hs.z)); g=r*(l*(1.0+0.1*max(v.x,0.0)*gw)/max(lum(r),1e-3)); } }
  return float4(Li(max(g,0.0)),1); }
// 造光：照片里本来的受光面再亮一点、暖一点，背光面再暗一点、冷一点；来光一侧整体更亮，雾也被照亮
[[stitchable]] float4 sunN(sampler s, float2 l, destination d){ float2 c=d.coord(); float2 r=float2(0); float k[3]={2.0,4.5,9.0}; float w[3]={0.4,0.35,0.25}; for(int i=0;i<3;i++){ float e=k[i]; r+=w[i]*float2(s.sample(s.transform(c+float2(e,0))).r-s.sample(s.transform(c-float2(e,0))).r, s.sample(s.transform(c+float2(0,e))).r-s.sample(s.transform(c-float2(0,e))).r); } float sh=-(r.x*l.x+r.y*0.35)*l.y; return float4(0.5+0.5*sh/(1.0+abs(sh)),0,0,1); }
[[stitchable]] float4 sunK(sample_t s, sample_t g1, sample_t g2, sample_t sh, sample_t dk, sample_t sal, sample_t m1, sample_t m2, float4 p, float2 sz, destination d){ // p=(造光,方向,冷暖,突出主体)
  float3 c=s.rgb, g=G(c); float l=lum(g), sky=m2.g*(1.0-m1.r), land=1.0-sky, dd=saturate(dk.r), far=smoothstep(0.2,0.66,dd), x=d.coord().x/sz.x*2.0-1.0, side=p.y*x, body=1.0-0.75*m1.r;
  float D=(lum(g1.rgb)-lum(g2.rgb))+(sh.r-0.5)*0.16, u=D*(1.0+1.2*far), lit=smoothstep(0.004,0.13,u)*land*land*body*(1.0-0.85*smoothstep(0.5,0.78,l))*(1.0-0.55*far), dim=smoothstep(0.004,0.13,-u)*land*body;
  float ev=p.x*(lit*(0.95+0.45*side)-dim*(0.55-0.2*side)+side*0.30*(land+0.35*sky)+(0.5+0.5*side)*far*0.13*land), wt=p.x*saturate(lit*0.9+max(side,0.0)*0.22+(0.5+0.5*side)*far*0.3), ct=p.x*saturate(dim*0.8+max(-side,0.0)*0.12)*land;
  float f=sal.r-0.33; ev+=p.w*(f>0?f*1.55:f*1.35)*(1.0-0.5*sky); wt+=p.w*max(f,0.0)*0.35*land;
  ev*=ev>0?1.0-smoothstep(0.55,0.95,l):smoothstep(0.01,0.14,l); c*=exp2(ev); float3 k=float3(1.0+0.16*wt*p.z,1.0+0.03*wt*p.z,1.0-0.20*wt*p.z)*float3(1.0-0.07*ct*p.z,1.0-0.005*ct*p.z,1.0+0.09*ct*p.z); k/=dot(k,LW); return float4(c*k,1); }
[[stitchable]] float4 dustK(sample_t a, sample_t b, sample_t c){ float x=lum(a.rgb), y=lum(b.rgb), z=lum(c.rgb); return float4(y-x,z-y,y,1); }
// 横向色差：红、蓝通道以画面中心缩放一点点，和绿通道对齐
[[stitchable]] float4 caK(sampler s, float2 c, float2 k, destination d){ float2 p=d.coord()-c; return float4(s.sample(s.transform(c+p*(1.0+k.x))).r, s.sample(s.transform(d.coord())).g, s.sample(s.transform(c+p*(1.0+k.y))).b, 1); }
// 去紫边：高反差边缘上的紫、绿色边，用周围较宽范围的颜色替代，只动颜色不动明暗
[[stitchable]] float4 fringeK(sample_t s, sample_t b, sample_t w, float k){ float3 g=G(s.rgb); float l=lum(g), ed=smoothstep(0.03,0.16,abs(l-lum(G(w.rgb)))+abs(lum(G(b.rgb))-lum(G(w.rgb)))); float3 c=g-l, o=G(w.rgb); o-=lum(o); float pu=min(c.r,c.b)-c.g, gr=c.g-max(c.r,c.b), po=min(o.r,o.b)-o.g, go=o.g-max(o.r,o.b); float up=l-lum(G(w.rgb)), gf=smoothstep(0.008,0.04,gr-max(go,0.0)*1.6)*(1.0-smoothstep(0.1,0.17,gr))*smoothstep(-0.02,0.035,up); float a=saturate(max(smoothstep(0.012,0.06,pu-max(po,0.0)*0.8),gf)); return float4(Li(max(l+mix(c,o*0.6,a*saturate(ed*1.4)*saturate(k*1.3)),0.0)),1); }

// ---- 多张合成
[[stitchable]] float4 cylK(sampler s, float2 c, float2 h, float F, destination d){ float2 p=d.coord()-h; float t=p.x/F; float2 q=float2(tan(t)*F, p.y/cos(t))+c; if(q.x<1.0||q.y<1.0||q.x>c.x*2.0-1.0||q.y>c.y*2.0-1.0) return float4(0); return float4(s.sample(s.transform(q)).rgb,1); }
[[stitchable]] float4 gainK(sample_t s, float g, float2 z, destination d){ float2 p=d.coord()/z, e=min(p,1.0-p)*2.0; float w=s.a>0.99?max(0.004,e.x*smoothstep(0.0,0.2,e.y)):0.0; return float4(max(s.rgb,0.0)*g*w,w); }
[[stitchable]] float4 seamW(sample_t a, sample_t b){ float w=a.a>=b.a?1.0:0.0; return float4(w,w,w,1); }
[[stitchable]] float4 seamK(sample_t a, sample_t b, sample_t la, sample_t lb, sample_t so, sample_t ha){ if(a.a<0.002) return b; if(b.a<0.002) return a; float3 ca=a.rgb/a.a, cb=b.rgb/b.a, xa=la.rgb/max(la.a,1e-4), xb=lb.rgb/max(lb.a,1e-4); float3 o=mix(xb,xa,so.r)+mix(cb-xb,ca-xa,ha.r); float m=max(a.a,b.a); return float4(max(o,0.0)*m,m); }
[[stitchable]] float4 covK(sample_t s){ float v=s.a>0.0015?1.0:0.0; return float4(v,v,v,1); }
[[stitchable]] float4 unpre(sample_t s){ return float4(s.rgb/max(s.a,1e-4),1); }
[[stitchable]] float4 maxK(sample_t a, sample_t b){ return float4(max(a.rgb,b.rgb),1); }
[[stitchable]] float4 med3(sample_t a, sample_t b, sample_t c){ float x=lum(a.rgb),y=lum(b.rgb),z=lum(c.rgb); return float4((x>y)==(x<z)?a.rgb:((y>x)==(y<z)?b.rgb:c.rgb),1); }
[[stitchable]] float4 med5(sample_t a, sample_t b, sample_t c, sample_t d, sample_t e){ float3 v[5]={a.rgb,b.rgb,c.rgb,d.rgb,e.rgb}; for(int i=0;i<4;i++) for(int j=0;j<4-i;j++) if(lum(v[j])>lum(v[j+1])){ float3 t=v[j]; v[j]=v[j+1]; v[j+1]=t; } return float4((v[1]+v[2]*2.0+v[3])*0.25,1); }
[[stitchable]] float4 nightK(sample_t o, sample_t i, sample_t rb, sample_t ib, float k){ float d=length(G(rb.rgb)-G(ib.rgb)); return float4(mix(o.rgb,i.rgb,k*(1.0-smoothstep(0.05,0.14,d))),1); }
[[stitchable]] float4 hdrAdd(sample_t o, sample_t i, float4 p){ float3 c=max(i.rgb,0.0); float m=max(c.r,max(c.g,c.b)); float w=(1.0-smoothstep(0.62,0.9,m)*(p.z>0.5?0.9995:1.0))*(p.w>0.5?1.0:smoothstep(0.001,0.02,m))*p.x/p.y+1e-6; return float4(o.rgb+c/p.x*w,o.a+w); }
[[stitchable]] float4 hdrLog(sample_t s){ float v=(log2(max(lum(s.rgb),0.0009))+10.2)/14.0; return float4(v,v,v,1); }
// 亮部和暗部向中间收，中间调不动；用平滑后的亮度决定收多少，细节对比保持原样
[[stitchable]] float4 hdrMap(sample_t s, sample_t b){ float v=b.r*14.0-10.2, h=-1.0, d=-4.2; float n=v>h?h+(v-h)*0.5:(v<d?d+(v-d)*0.62:v); float3 c=max(s.rgb,0.0)*exp2(n-v); float m=max(c.r,max(c.g,c.b)); if(m>0.7){ float t=0.7+0.3*(1.0-exp(-(m-0.7)/0.3)); c=mix(c*(t/m),float3(t),saturate((m-1.0)*0.25)); } return float4(c,1); }

// ---- 局部调整
[[stitchable]] float4 localK(sample_t s, sample_t bl, sample_t m, float4 p, float4 q, float4 r){ // p=(曝光,对比,高光,阴影) q=(色温,色调,饱和,清晰) r=(模糊,色相)
  float3 c=s.rgb; if(r.x>0) c=mix(c,bl.rgb,1.0); c*=exp2(p.x)*float3(exp2(q.x*0.35),exp2(-q.y*0.25),exp2(-q.x*0.35)); float3 g=G(c); float l=lum(g), b=lum(G(bl.rgb));
  g*=exp2((p.z*1.2*smoothstep(0.4,1.0,l)+p.w*1.4*(1.0-smoothstep(0.0,0.55,l)))/2.2); g+=p.y*(g-0.45)*0.6; g+=(l-b)*q.w*1.1; l=lum(g); g=l+(g-l)*max(0.0,1.0+q.z);
  if(r.y!=0){ float3 v=rgb2hsv(saturate(g)); v.x=fract(v.x+r.y*0.5+1.0); g=hsv2rgb(v); }
  return float4(mix(s.rgb,Li(g),saturate(m.r)),1); }
[[stitchable]] float4 pickM(sample_t m1, sample_t m2, float k, float inv){ float v=k<0.5?m1.r:(k<1.5?1.0-m1.r:(k<2.5?m1.g:(k<3.5?m1.b:(k<4.5?m2.r:m2.g*(1.0-m1.r))))); v=smoothstep(0.1,0.9,v); return float4(inv>0.5?1.0-v:v,0,0,1); }
[[stitchable]] float4 rangeM(sample_t s, float4 p, float4 c, float inv){ float3 g=saturate(G(s.rgb)); float v; if(c.a<0.5){ float l=lum(g); v=smoothstep(p.x-p.z,p.x,l)*(1.0-smoothstep(p.y,p.y+p.z,l)); } else { float3 a=g-lum(g), b=c.rgb-lum(c.rgb); v=1.0-smoothstep(p.z*0.35,p.z*0.35+0.12,length(a-b)); } return float4(inv>0.5?1.0-v:v,0,0,1); }
[[stitchable]] float4 linM(float2 a, float2 b, float inv, destination d){ float2 v=b-a; float t=1.0-saturate(dot(d.coord()-a,v)/max(dot(v,v),1.0)); t=t*t*(3-2*t); return float4(inv>0.5?1.0-t:t,0,0,1); }
[[stitchable]] float4 radM(float2 c, float2 r, float fe, float inv, destination d){ float t=1.0-smoothstep(1.0-fe,1.0,length((d.coord()-c)/max(r,1.0))); return float4(inv>0.5?1.0-t:t,0,0,1); }
[[stitchable]] float4 subM(sample_t m, sample_t bl){ return float4(m.r*(1.0-smoothstep(0.0,1.0,bl.r)),0,0,1); }

// ---- 细节与效果
[[stitchable]] float4 sharpK(sample_t s, sample_t b, sample_t e, sample_t m1, float a0, float mk){ float a=a0*(1.0-0.5*m1.g); float3 g=G(s.rgb), bb=G(b.rgb); float dl=lum(g)-lum(bb); float w=mix(1.0,smoothstep(0.004,0.05+0.05*mk,abs(lum(g)-lum(G(e.rgb)))),mk); return float4(Li(g+clamp(dl*a*2.2*w,-0.16,0.16)),1); }
[[stitchable]] float4 nrK(sample_t g, sample_t gf, sample_t cb, float a, float c){ float l=mix(lum(g.rgb),lum(gf.rgb),a); float3 ch=mix(g.rgb-lum(g.rgb),cb.rgb-lum(cb.rgb),c); return float4(l+ch,1); }
[[stitchable]] float4 fxK(sampler s, sampler gl, float4 p, float4 r, destination d){ // p=(暗角,颗粒,粒径px,柔光) r=裁剪矩形
  float3 c=S(s).rgb; if(p.w>0){ float3 g=S(gl).rgb; c=mix(c,1.0-(1.0-saturate(c))*(1.0-saturate(g)*0.65),p.w); }
  float2 q=(d.coord()-r.xy)/r.zw*2.0-1.0; float v=smoothstep(0.35,1.55,length(q)); c*=p.x>0?1.0-p.x*0.85*v:1.0-p.x*1.1*v;
  if(p.y>0){ float2 x=d.coord()/max(p.z,0.5); float2 i=floor(x), f=fract(x); f=f*f*(3-2*f); float n=mix(mix(hash(i),hash(i+float2(1,0)),f.x),mix(hash(i+float2(0,1)),hash(i+1.0),f.x),f.y)-0.5; float3 g=G(c); float l=lum(g); g+=n*p.y*0.3*(0.35+0.65*(1.0-abs(2.0*l-1.0))); c=Li(g); }
  return float4(c,1); }
[[stitchable]] float4 mixK(sample_t a, sample_t b, float k){ return float4(mix(a.rgb,b.rgb,k),1); }
[[stitchable]] float4 maskTint(sample_t s, sample_t m){ return float4(mix(s.rgb,s.rgb*0.35+float3(0.6,0.02,0.05),saturate(m.r)*0.6),1); }
}}
"""
}
extension Kernels {
    /// 只在遮罩内取像素的模糊
    static func channel(_ m: CIImage, _ c: Int) -> CIImage { let v = f4(c == 0 ? 1 : 0, c == 1 ? 1 : 0, c == 2 ? 1 : 0); return m.applyingFilter("CIColorMatrix", parameters: ["inputRVector": v, "inputGVector": v, "inputBVector": v]) }
    static func maskedBlur(_ g: CIImage, _ mk: CIImage, _ s: Double, _ fb: CIImage, ch: Double = 0) -> CIImage {
        let e = g.extent; return run("divMask", e, [(run("mulMask", e, [(g, .same), (mk, .same)], [ch]).blur(s), .same), (channel(mk, Int(ch)).blur(s), .same), (fb, .same)])
    }
}
