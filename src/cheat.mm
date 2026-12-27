
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#include <cmath>
#include <cstring>
#include <vector>
#include <random>
#include <atomic>
#include "ue4.h"
#include "offsets.h"
#include "mem.h"
#include "scan.h"
#include "overlay.h"

@interface Bridge : NSObject
- (void)tick:(CADisplayLink*)l;
@end

static std::atomic<UWorld*> g_world{nullptr};
static APlayerController* g_pc = nullptr;
static Overlay* g_overlay = nullptr;
static CADisplayLink* g_link = nullptr;
static bool g_esp = cfg::kEspEnabled;
static bool g_aim = cfg::kAimEnabled;
static bool g_recoil = cfg::kNoRecoil;
static double g_aimStart = 0;
static double g_releaseAt = 0;
static std::mt19937 g_rng{12345};
static std::atomic<bool> g_searching{false};
static double g_nextScan = 0;

#pragma mark - 世界 / 控制器

static bool readActorArray(UWorld* w, uintptr_t& data, int32_t& num) {
    uintptr_t lvl = 0;
    if (!vmRead((uintptr_t)w + off::kPersistentLevel, &lvl) || !dtPtr(lvl)) return false;
    uintptr_t d = 0; int32_t n = 0;
    if (!vmRead(lvl + off::kLevelActors, &d)) return false;
    if (!vmRead(lvl + off::kLevelActors + 8, &n)) return false;
    if (!dtPtr(d) || n < 1 || n > 50000) return false;
    data = d; num = n;
    return true;
}

static bool sanePlayerController(uintptr_t a) {
    uintptr_t cam = 0;
    if (!vmRead(a + off::kCamMgr, &cam) || !dtPtr(cam)) return false;
    float fov = 0.f;
    if (!vmRead(cam + off::kCamCache + off::kPov + off::kPovFOV, &fov)) return false;
    if (!(fov > 10.f && fov < 170.f)) return false;
    FRotator r{};
    if (!vmRead(a + off::kCtrlRot, &r)) return false;
    if (!std::isfinite(r.pitch) || !std::isfinite(r.yaw)) return false;
    return true;
}

static void refreshWorld() {
    UWorld* w = g_world.load();
    if (!w) {
        double now = CACurrentMediaTime();
        if (now >= g_nextScan && !g_searching.exchange(true)) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                void* found = findGWorld();
                if (found) g_world.store((UWorld*)found);
                else g_nextScan = CACurrentMediaTime() + 5.0;
                g_searching.store(false);
            });
        }
        return;
    }
    if (g_pc) {
        if (sanePlayerController((uintptr_t)g_pc)) return;
        g_pc = nullptr;
    }
    uintptr_t data = 0; int32_t num = 0;
    if (!readActorArray(w, data, num)) return;
    int n = num < cfg::kMaxActors ? num : cfg::kMaxActors;
    for (int i = 0; i < n; ++i) {
        uintptr_t a = 0;
        if (!vmRead(data + (uintptr_t)i * 8, &a) || !dtPtr(a)) continue;
        if (sanePlayerController(a)) { g_pc = (APlayerController*)a; break; }
    }
}

// USceneComponent::ComponentToWorld (FTransform) 的平移分量：运行时在几个候选偏移里找
static bool compTranslation(uintptr_t comp, FVector& out) {
    static const int cands[] = {0x1B0, 0x1A0, 0x1C0, 0x190, 0x1D0, 0x170, 0x1E0};
    for (int cw : cands) {
        float q[4] = {0,0,0,0}, t[3] = {0,0,0};
        if (!vmReadBytes(comp + (uintptr_t)cw, q, sizeof(q))) continue;
        if (!vmReadBytes(comp + (uintptr_t)cw + 16, t, sizeof(t))) continue;
        float n = q[0]*q[0] + q[1]*q[1] + q[2]*q[2] + q[3]*q[3];
        if (!(n > 0.5f && n < 1.5f)) continue;
        if (!std::isfinite(t[0]) || !std::isfinite(t[1]) || !std::isfinite(t[2])) continue;
        if (fabsf(t[0]) > 1e7f || fabsf(t[1]) > 1e7f || fabsf(t[2]) > 1e7f) continue;
        out.x = t[0]; out.y = t[1]; out.z = t[2];
        return true;
    }
    return false;
}

static bool worldToScreen(const FVector& p, const FVector& org, const FRotator& rot,
                          float fov, FVector2D& out) {
    float yr = rot.yaw * (float)M_PI / 180.f;
    float pr = rot.pitch * (float)M_PI / 180.f;
    float cy = cosf(yr), sy = sinf(yr), cp = cosf(pr), sp = sinf(pr);
    float dX = p.x - org.x, dY = p.y - org.y, dZ = p.z - org.z;
    float fwd   = dX * (cp * cy) + dY * (cp * sy) + dZ * sp;
    if (fwd <= 0.1f) return false;
    float right = dX * (-sy) + dY * cy;
    float up    = dX * (-sp * cy) + dY * (-sp * sy) + dZ * cp;
    CGSize s = g_overlay ? g_overlay.size : CGSizeMake(1, 1);
    float aspect = s.height > 0 ? (float)(s.width / s.height) : 1.f;
    float tanH = tanf(0.5f * fov * (float)M_PI / 180.f);
    out.x = (0.5f + (right / (fwd * tanH * aspect)) * 0.5f) * (float)s.width;
    out.y = (0.5f - (up / (fwd * tanH)) * 0.5f) * (float)s.height;
    return true;
}

static void setStatus(NSString* s) {
    if (!g_overlay) return;
    g_overlay.boxLayer.path = NULL;
    g_overlay.lineLayer.path = NULL;
    g_overlay.textLayer.string = s;
    g_overlay.textLayer.frame = CGRectMake(8, 40, 320, 40);
}

#pragma mark - 每帧

static void tick() {
    refreshWorld();
    if (!g_overlay) return;

    UWorld* w = g_world.load();
    if (!w) { setStatus(@"DT: scanning world..."); return; }
    if (!g_pc) { setStatus(@"DT: world ok, no controller yet"); return; }

    uintptr_t cam = 0;
    if (!vmRead((uintptr_t)g_pc + off::kCamMgr, &cam) || !dtPtr(cam)) return;
    uintptr_t pov = cam + off::kCamCache + off::kPov;
    FVector org{0,0,0}; FRotator rot{0,0,0}; float fov = 60.f;
    if (!vmRead(pov, &org)) return;
    if (!vmRead(pov + off::kPovRot, &rot)) return;
    if (!vmRead(pov + off::kPovFOV, &fov) || !(fov > 10.f && fov < 170.f)) fov = 60.f;

    uintptr_t data = 0; int32_t num = 0;
    if (!readActorArray(w, data, num)) return;
    uintptr_t mePawn = 0;
    vmRead((uintptr_t)g_pc + off::kPawn, &mePawn);

    struct Enemy { FVector pos; float dist; };
    std::vector<Enemy> es;
    int n = num < cfg::kMaxActors ? num : cfg::kMaxActors;
    for (int i = 0; i < n; ++i) {
        uintptr_t a = 0;
        if (!vmRead(data + (uintptr_t)i * 8, &a) || !dtPtr(a) || a == mePawn) continue;
        uintptr_t mesh = 0;
        if (!vmRead(a + off::kMesh, &mesh) || !dtPtr(mesh)) continue;   // 只留人形角色
        uintptr_t root = 0;
        if (!vmRead(a + off::kRootComponent, &root) || !dtPtr(root)) root = mesh;
        FVector p{};
        if (!compTranslation(root, p) && !compTranslation(mesh, p)) continue;
        float dx = p.x - org.x, dy = p.y - org.y, dz = p.z - org.z;
        float dist = sqrtf(dx*dx + dy*dy + dz*dz);
        if (dist < 1.f || dist > cfg::kMaxDist) continue;
        es.push_back({p, dist});
    }

    // ---- ESP ----
    if (g_esp) {
        UIBezierPath* boxes = [UIBezierPath bezierPath];
        UIBezierPath* lines = [UIBezierPath bezierPath];
        NSMutableString* txt = [NSMutableString string];
        CGSize s = g_overlay.size;
        for (auto& e : es) {
            FVector2D sc;
            if (!worldToScreen(e.pos, org, rot, fov, sc)) continue;
            float h = 120.f * cfg::kEspBoxScale * (1000.f / fmaxf(e.dist, 200.f));
            if (h < 4.f) h = 4.f;
            [boxes appendPath:[UIBezierPath bezierPathWithRect:
                                CGRectMake(sc.x - h * 0.3f, sc.y - h, h * 0.6f, h)]];
            [lines moveToPoint:CGPointMake(sc.x, sc.y)];
            [lines addLineToPoint:CGPointMake(s.width * 0.5f, s.height * 0.5f)];
            [txt appendFormat:@"%.0fm\n", e.dist];
        }
        g_overlay.boxLayer.path = boxes.CGPath;
        g_overlay.lineLayer.path = lines.CGPath;
        g_overlay.textLayer.string = txt;
        g_overlay.textLayer.frame = CGRectMake(8, 40, 200, 600);
    }

    // ---- 自瞄 ----
    if (g_aim && !es.empty()) {
        double now = CACurrentMediaTime();
        if (g_releaseAt == 0) g_releaseAt = now + cfg::kReleaseEvery;
        if (now > g_releaseAt) g_releaseAt = now + cfg::kReleaseEvery + (g_rng() % 1000) / 1000.0 * 15.0;
        bool released = now > g_releaseAt - cfg::kReleaseLen;
        if (!released) {
            CGSize s = g_overlay.size;
            float bestD = 1e9f; FVector bestPos{0,0,0}; bool has = false;
            for (auto& e : es) {
                FVector2D sc;
                if (!worldToScreen(e.pos, org, rot, fov, sc)) continue;
                float dx = sc.x - (float)s.width * 0.5f;
                float dy = sc.y - (float)s.height * 0.5f;
                float d = sqrtf(dx*dx + dy*dy);
                if (d < bestD) { bestD = d; bestPos = e.pos; has = true; }
            }
            if (has && bestD <= cfg::kAimFovPx) {
                if (g_aimStart == 0) g_aimStart = now;
                double wait = cfg::kReactMin + (g_rng() % 1000) / 1000.0 * (cfg::kReactMax - cfg::kReactMin);
                if (now - g_aimStart >= wait) {
                    float dx = bestPos.x - org.x, dy = bestPos.y - org.y, dz = bestPos.z - org.z;
                    float yaw = atan2f(dy, dx) * 180.f / (float)M_PI;
                    float pitch = atan2f(dz, sqrtf(dx*dx + dy*dy)) * 180.f / (float)M_PI;
                    FRotator r{};
                    if (vmRead((uintptr_t)g_pc + off::kCtrlRot, &r)) {
                        float dyaw = yaw - r.yaw;
                        while (dyaw > 180.f) dyaw -= 360.f;
                        while (dyaw < -180.f) dyaw += 360.f;
                        r.yaw += dyaw * cfg::kAimSpeed;
                        r.pitch += (pitch - r.pitch) * cfg::kAimSpeed;
                        std::uniform_real_distribution<float> jd(-cfg::kJitterDeg, cfg::kJitterDeg);
                        r.yaw += jd(g_rng);
                        vmWrite((uintptr_t)g_pc + off::kCtrlRot, r);
                    }
                }
            } else {
                g_aimStart = 0;
            }
        }
    }

    // ---- 无后坐 ----
    if (g_recoil) {
        FRotator r{};
        if (vmRead((uintptr_t)g_pc + off::kCtrlRot, &r)) {
            r.pitch -= 0.4f;
            vmWrite((uintptr_t)g_pc + off::kCtrlRot, r);
        }
    }
}

#pragma mark - 入口

__attribute__((constructor)) static void start() {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        UIWindow* host = nil;
        for (UIWindow* w in [UIApplication sharedApplication].windows) {
            if (w.rootViewController && w.rootViewController.view) { host = w; break; }
        }
        if (!host) return;
        g_overlay = [[Overlay alloc] initWithFrame:host.bounds];
        g_overlay.backgroundColor = [UIColor clearColor];
        g_overlay.userInteractionEnabled = NO;
        g_overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [host.rootViewController.view addSubview:g_overlay];
        [g_overlay ensureForSize:host.bounds.size];

        static Bridge* bridge = nil;
        bridge = [Bridge new];
        g_link = [CADisplayLink displayLinkWithTarget:bridge selector:@selector(tick:)];
        [g_link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    });
}

@implementation Bridge
- (void)tick:(CADisplayLink*)l { (void)l; tick(); }
@end
