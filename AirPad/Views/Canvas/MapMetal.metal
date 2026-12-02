// 2d · stage 2 · 2.3 — the new Map (MapMetal.swift): one render pass, the ground (a full-screen triangle with today's dot
// lattice, warp mode 0: no wells yet) and the orbs (one instanced quad each, placed from the MODEL's per-orb outputs:
// place, scale, alpha, defocus; the instance order is the order the orbs arrived on the Map = today's draw order).
// Layouts must match MapMetal.swift (all float4).

#include <metal_stdlib>
using namespace metal;

struct MMFrame {
    float4 view;     // view w, h (pt), camera x, y (world, y up)
    float4 cam;      // camera scale (world pt per view pt), px per pt, orb opacity, 0
    float4 ground;   // ground rgb, dot opacity
    float4 dot;      // dot rgb, dot radius (pt)
    float4 grid;     // dot period, ratio, LOD levels, 0
};

struct MMOrb {
    float4 p0;       // place x, y (world), base radius (pt), drawn scale
    float4 fill;     // straight rgba (a = the meta orb's 0.55)
    float4 p2;       // alpha (the card's fade), defocus, title fade, slot
};

constant float2 kCorner[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };

static float2 toView(float2 world, constant MMFrame &F) {
    float2 d = (world - F.view.zw) / F.cam.x;
    return float2(d.x + F.view.x * 0.5, F.view.y * 0.5 - d.y);   // view pt, y down
}
static float4 toClip(float2 v, constant MMFrame &F) {
    return float4(v.x / F.view.x * 2.0 - 1.0, 1.0 - v.y / F.view.y * 2.0, 0.0, 1.0);
}

// MARK: ground — BackgroundGridNode's dot lattice, modes 0 (no warp): three nested levels at ratio 5.

struct MMGroundOut { float4 pos [[position]]; };
vertex MMGroundOut mm_ground_v(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    MMGroundOut o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); return o;
}
static float mmLevelOpacity(float screenPeriod, float targetPx) {
    float t = log2(screenPeriod / targetPx);
    return clamp(1.0 - abs(t) * 0.3, 0.0, 1.0);
}
fragment float4 mm_ground_f(MMGroundOut in [[stage_in]], constant MMFrame &F [[buffer(0)]]) {
    float2 pt = in.pos.xy / F.cam.y;                                    // view pt
    float2 screenOffset = float2(pt.x - F.view.x * 0.5, F.view.y * 0.5 - pt.y);
    float cs = F.cam.x;
    float2 worldPos = F.view.zw + screenOffset * cs;
    float baseR = F.dot.w * cs, feather = 0.75 * cs;
    float p1 = F.grid.x, p0 = p1 / F.grid.y, p2 = p1 * F.grid.y;
    float a0 = mmLevelOpacity(p0 / cs, 60.0), a1 = mmLevelOpacity(p1 / cs, 60.0), a2 = mmLevelOpacity(p2 / cs, 60.0);
    float d0 = length(worldPos - (floor(worldPos / p0) + 0.5) * p0) - baseR;
    float d1 = length(worldPos - (floor(worldPos / p1) + 0.5) * p1) - baseR;
    float d2 = length(worldPos - (floor(worldPos / p2) + 0.5) * p2) - baseR;
    float c0 = (1.0 - smoothstep(0.0, feather, d0)) * a0 * step(2.5, F.grid.z);
    float c1 = (1.0 - smoothstep(0.0, feather, d1)) * a1;
    float c2 = (1.0 - smoothstep(0.0, feather, d2)) * a2 * step(1.5, F.grid.z);
    float alpha = clamp(max(c1, max(c0, c2)) * F.ground.w, 0.0, 1.0);
    return float4(F.ground.rgb * (1.0 - alpha) + F.dot.rgb * alpha, 1.0);
}

// MARK: orbs — a disc of radius base × scale (world), at the model's place; plain fill (2.3)

struct MMOrbOut {
    float4 pos [[position]];
    float2 lp;      // pt from the orb's centre (view)
    float r;        // on-screen radius (pt)
    float4 fill;    // straight
    float alpha;
};
vertex MMOrbOut mm_orb_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                         const device MMOrb *orbs [[buffer(1)]]) {
    MMOrb o = orbs[iid];
    float r = o.p0.z * o.p0.w / max(F.cam.x, 0.0001);
    float ext = r + 2.0;
    float2 c = toView(o.p0.xy, F);
    float2 lp = kCorner[vid] * ext;
    MMOrbOut out;
    out.pos = (o.p2.x > 0.0) ? toClip(c + lp, F) : float4(-2.0, -2.0, 0.0, 1.0);
    out.lp = lp; out.r = r; out.fill = o.fill; out.alpha = o.p2.x;
    return out;
}
fragment float4 mm_orb_f(MMOrbOut in [[stage_in]], constant MMFrame &F [[buffer(0)]]) {
    float d = length(in.lp);
    float aa = 1.0 / F.cam.y;                       // one pixel, in pt
    float disc = 1.0 - smoothstep(in.r - aa, in.r, d);
    float a = disc * in.fill.a * in.alpha * F.cam.z;
    return float4(in.fill.rgb * a, a);              // premultiplied
}
