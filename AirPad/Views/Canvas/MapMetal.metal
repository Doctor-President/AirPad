// 2d · stage 2 · 2.3–2.4 — the new Map (MapMetal.swift): one render pass, the ground (a full-screen triangle with today's
// dot lattice; 3.1: today's full ground, wells included), the orbs (one instanced quad each, placed from the MODEL's per-orb outputs:
// place, scale, alpha, defocus; the instance order is the order the orbs arrived on the Map = today's draw order) in the
// Flat look (2.4: today's `orbSpriteShader` Flat branches ported line for line, same uniform sources), and the titles
// (one instanced draw of MSDF glyph quads over every orb, as SpriteKit draws the title containers above the orbs).
// Layouts must match MapMetal.swift (all float4).

#include <metal_stdlib>
using namespace metal;

struct MMFrame {
    float4 view;     // view w, h (pt), camera x, y (world, y up)
    float4 cam;      // camera scale (world pt per view pt), px per pt, orb opacity, light (1) / dark (0)
    float4 ground;   // ground rgb, dot opacity
    float4 dot;      // dot rgb, dot radius (pt)
    float4 grid;     // dot period, ratio, LOD levels, 0
    float4 lt0;      // LIGHT: hue shift (turns), sat ×, val add, focus (base × strength)
    float4 lt1;      // LIGHT: OKLCH L offset, C ×, H rotate (rad), 0
    float4 lt2;      // LIGHT: the orbs' ground (focus fades toward it) rgb, 0
    float4 dk0;      // DARK: sat ×, val ×, rim, rim width (uv)
    float4 dk1;      // DARK: sphere, light dir x, y, spec
    float4 dk2;      // DARK: spec size (uv), glow, defocus val, defocus sat
    float4 dk3;      // DARK: AE inner glow opacity, glow size (uv), 0, 0
    float4 dk4;      // DARK: AE inner glow rgb, 0
    // 2.5 — the hover ring and the region pills
    float4 ring;     // hover ring: centre x, y (view pt), radius (pt), on (1) / off (0)
    float4 ringColor;// straight rgba (the scene's: light black 0.35, dark white 0.5), width in .. (2 pt fixed)
    float4 pillMat;  // the material's stand-in: tint rgb, tint amount
    float4 pillTune; // the tuner's tint rgb (dark, TestFlight / DEBUG), amount (0 = none, today)
    float4 pillInk;  // text rgb, text opacity
    float4 pillMisc; // atlas distance range (texels), atlas size (px per em), outline width (pt), blur (1) / flat (0)
    // 2d · stage 3 · 3.1 — the full ground (BackgroundGridNode's shader: wells mode C, the dot shrink, sheen, the dark
    // ripple, the Pro ground and its gradient)
    float4 ground2;  // the gradient's second stop rgb, 0
    float4 wells;    // mode (0 = dots on the lattice | 3 = relocation C), strength (pt), sign, dot shrink
    float4 wells2;   // mass range, ripple amount (0 = none), gradient direction x, y (y up; 0, 0 = one colour)
    float4 ripple;   // ripple colour rgb, 0
    float4 sheen;    // u_sh: amount (0 = off), softness, relief, colour
    float4 sheenL;   // u_sh_l: the light's direction xyz, falloff near the wells
    // 2d · stage 3 · 3.2 — Good Flow's orb stills
    float4 stills;   // a slice's cover (orb diameters across), the look's grain dial, region ring (3.3: 1 = on), DEBUG gate fault (5.1; 0)
    // 2d · stage 4 · 4.3 — the box (view pt; on when band.z > band.x)
    float4 band;     // x0, y0, x1, y1
    float4 bandFill; // straight rgba
    float4 bandEdge; // straight rgba, 1 pt inside the rectangle
    // 2d · stage 5 · 5.2 — the look (today's orbSpriteShader `u_fr_on`, `u_ground_color`, `u_gl_look`, `u_gl_arc`; MapLookInputs)
    float4 look;     // mode (0 Flat · 2 Glass · 3 Outline), the orbs' ground rgb (Glass's `u_ground_color`)
    float4 gl0;      // u_gl_look col 0 (Glass: caustic, size, colour, tint · Outline: ring pt, ring opacity, fill opacity, 0)
    float4 gl1;      // u_gl_look col 1 (Glass: lift, edge, inner shadow, dispersion)
    float4 gl2;      // u_gl_look col 2 (Glass: highlight size, intensity, centre xy)
    float4 gl3;      // u_gl_look col 3 (Glass: window, size, sharpness, lens)
    float4 ga0;      // u_gl_arc col 0 (top, bottom, half span, thickness)
    float4 ga1;      // u_gl_arc col 1 (softness, light dir xy, dim)
    float4 ga2;      // u_gl_arc col 2 (lens: magnification, spacing pt, dot radius pt, opacity)
    float4 ga3;      // u_gl_arc col 3 (lens: dot rgb, the coarser level's opacity)
};

struct MMOrb {
    float4 p0;       // place x, y (world), base radius (pt), drawn scale
    float4 fill;     // straight rgba (a = the meta orb's 0.55)
    float4 p2;       // alpha (the card's fade), defocus, title fade, slot
    float4 stroke;   // straight rgba (dark: white 0.12 / meta purple 0.7; light: alpha 0)
    float4 p4;       // stroke width (uv of the diameter), glyph count, Outline emphasis (5.2: 1 = the ring doubles), 0
    float4 p5;       // 3.2 — the still: tier (0 | 1 | 2), slice, landed (3.3: the land fade 0…1), reveal (0…1); landed × reveal = 0: Flat only
    float4 p6;       // 3.2 — the titles' ink over the still (3.3: TitleInkRule on its mean under the title), the entry's patina
    float4 p7;       // amend k · k.4g — the tier cross-fade: the still shown before (tier, slice), its weight (1 → 0; 0 = none), 0
};

struct MMGlyph {
    float4 plane;    // x0, y0, w, h (pt at the title's point size, y up, from the orb's centre, unscaled)
    float4 uv;       // atlas u0, v0, w, h (v = 0 at the atlas's top row)
    float4 ink;      // straight rgba
    float4 g3;       // owner instance, point size, atlas distance range (texels), atlas size (px per em)
};

constant float2 kCorner[4] = { float2(-1, -1), float2(1, -1), float2(-1, 1), float2(1, 1) };

static float2 toView(float2 world, constant MMFrame &F) {
    float2 d = (world - F.view.zw) / F.cam.x;
    return float2(d.x + F.view.x * 0.5, F.view.y * 0.5 - d.y);   // view pt, y down
}
static float4 toClip(float2 v, constant MMFrame &F) {
    return float4(v.x / F.view.x * 2.0 - 1.0, 1.0 - v.y / F.view.y * 2.0, 0.0, 1.0);
}

// MARK: ground — BackgroundGridNode's shader, ported line for line (2d · stage 3 · 3.1): three nested dot levels at ratio 5;
// mode C moves each dot's centre by the wells' field and shrinks it; the Pro ground (one colour or two stops along
// a direction); the sheen from the field's slope; the dark ripple from its B channel. 3.7c: the dots are drawn as dots
// (`mm_dot_v` / `mm_dot_f`, below) into a coverage target the ground reads with one load. The field is the shared builder's
// (MapWellsField, 40 × 80 RGBA8, row 0 = the bottom of the screen: sampled with SpriteKit's y-up v_tex_coord).
// No paper / grain on the ground (dead since live-51; 2d · 5.1 removed the slot). The ground is opaque on both Maps (the layer owns it).

struct MMGroundOut { float4 pos [[position]]; };
vertex MMGroundOut mm_ground_v(uint vid [[vertex_id]]) {
    float2 p = float2((vid << 1) & 2, vid & 2);
    MMGroundOut o; o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0); return o;
}
static float mmLevelOpacity(float screenPeriod, float targetPx) {
    float t = log2(screenPeriod / targetPx);
    return clamp(1.0 - abs(t) * 0.3, 0.0, 1.0);
}
// 2d · stage 3 · 3.7c — the ground cut: the dots drawn as dots. Was: every pixel of the layer tested 3 levels × the 9
// neighbouring cells (27 filtered field taps a pixel, 2878 × 2054 px at T's size). Now one instanced quad per lattice cell of
// each drawn level (the screen + 2 cells round it: a moved dot can reach in), its centre moved and its size shrunk by the
// wells in the VERTEX stage (one field tap per dot, at the cell centre's uv, exactly the per-pixel loop's maths), and the
// fragment measures the same round dot at the pixel. The coverage is max-combined in a Depth32Float target (depth compare
// greater, cleared to 0: the per-pixel `max` over neighbours and levels, exact in float), which the ground pass reads with
// one load. Exactness: the per-pixel loop saw only the 3 × 3 cells round a pixel; a dot can't reach past them while its
// level is drawn (moved ≤ 0.9 p + radius + feather 1.25 pt < 1.5 p for a period ≥ 5.95 pt, the faintest a level is drawn at),
// so every dot that touched a pixel then touches it now, and no other.

struct MMDotLevel {
    float4 a;   // first cell x, y (integers: world cell indices), columns, level (0 | 1 | 2)
};
struct MMDotOut {
    float4 pos [[position]];
    float2 moved [[flat]];   // the dot's centre (world)
    float r [[flat]];        // its radius (world): baseR × shrink
    float a [[flat]];        // its level's opacity
};
vertex MMDotOut mm_dot_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                         constant MMDotLevel &Lv [[buffer(1)]], texture2d<float> field [[texture(0)]]) {
    constexpr sampler fs(filter::linear, address::clamp_to_edge);
    uint cols = uint(Lv.a.z);
    float2 cell = float2(Lv.a.x + float(iid % cols), Lv.a.y + float(iid / cols));
    float cs = F.cam.x;
    float2 vp = F.view.xy;
    float2 camPos = F.view.zw;
    float p1 = F.grid.x, p0 = p1 / F.grid.y, p2 = p1 * F.grid.y;
    int L = int(Lv.a.w);
    float p = L == 0 ? p0 : (L == 2 ? p2 : p1);
    float a = mmLevelOpacity(p / cs, 60.0);
    float baseR = F.dot.w * cs, feather = 0.75 * cs;
    float2 cc = (cell + 0.5) * p;                                       // cell centre, world
    float2 moved = cc;
    float shrink = 1.0;
    if (F.wells.x > 2.5) {   // mode C, as the per-pixel loop
        float massRange = F.wells2.x;
        float kBase = F.wells.y * cs;
        float maxOff = 0.9 * p;
        float2 ccUV = ((cc - camPos) / cs) / vp + float2(0.5);
        float2 pull = (field.sample(fs, ccUV, level(0)).rg - float2(0.5)) * (2.0 * massRange);
        float pullLen = length(pull);
        float off = pullLen * kBase;
        float k = off > maxOff ? kBase * (maxOff / off) : kBase;
        moved = cc - pull * (k * F.wells.z);
        shrink = clamp(1.0 - F.wells.w * pullLen, 0.15, 1.0);
    }
    float r = baseR * shrink;
    // The quad: the dot's reach (radius + feather) + one pixel, in view pt round the moved centre.
    float ext = (r + feather) / cs + 1.0 / F.cam.y;
    float2 c = toView(moved, F);
    float2 corner = kCorner[vid];
    MMDotOut o;
    o.pos = a > 0.0 ? toClip(c + float2(corner.x, -corner.y) * ext, F) : float4(-2.0, -2.0, 0.0, 1.0);
    o.moved = moved; o.r = r; o.a = a;
    return o;
}
struct MMDotCov { float d [[depth(any)]]; };
fragment MMDotCov mm_dot_f(MMDotOut in [[stage_in]], constant MMFrame &F [[buffer(0)]]) {
    float2 pt = in.pos.xy / F.cam.y;                                    // view pt (as mm_ground_f)
    float2 vp = F.view.xy;
    float2 screenOffset = float2(pt.x - vp.x * 0.5, vp.y * 0.5 - pt.y);
    float cs = F.cam.x;
    float2 camPos = F.view.zw;
    float2 worldPos = camPos + screenOffset * cs;
    float feather = 0.75 * cs;
    float d = length(worldPos - in.moved) - in.r;
    MMDotCov o;
    o.d = (1.0 - smoothstep(0.0, feather, d)) * in.a;
    return o;
}

// 2d · stage 5 · 5.4 — the ground without its dots for the looks that rebuild it under their bodies (Riso, Wash: today's
// `groundRebuildGLSL`, `mmLookGround` below): mm_ground_f's own colour / gradient, sheen and ripple maths, line for line, in
// three helpers. Design §2b asked for ONE copy (mm_ground_f calling them too); that factoring moved 2 of the 58 ground
// stills by 1/255 at one pixel each on the Mac (three forms tried: the compiler schedules the inlined maths differently), so
// by the stage's rule ("byte-identical or revert") mm_ground_f keeps its own text and these are its copy. KEEP THEM EQUAL:
// a change to mm_ground_f's colour, gradient, sheen or ripple maths must be made here too.
// The Pro-editable ground: one colour, or two stops across the screen along the direction.
static float3 mmGroundColour(float2 screenOffset, float2 vp, constant MMFrame &F) {
    float3 G = F.ground.rgb;
    float2 gd = F.wells2.zw;
    if (dot(gd, gd) > 0.0) {
        float ext = abs(vp.x * gd.x) + abs(vp.y * gd.y);
        G = mix(F.ground.rgb, F.ground2.rgb, clamp(0.5 + dot(screenOffset, gd) / ext, 0.0, 1.0));
    }
    return G;
}
// SHEEN — the wells' pull is the slope of the sheet: a soft specular hit where it faces the light, measured against
// the flat sheet's own value, fading going down into the wells, screen-blended in the ground's own hue (mode 3 only).
static float3 mmGroundSheen(float3 G, float4 Fd, constant MMFrame &F, float massRange) {
    if (F.sheen.x > 0.0 && F.wells.x > 2.5) {
        float2 shPull = (Fd.rg - float2(0.5)) * (2.0 * massRange);
        float2 grad = -shPull * 0.35 * F.sheen.z;
        float depth = clamp(length(shPull), 0.0, 1.0);
        float3 N = normalize(float3(grad, 1.0));
        float3 H = normalize(F.sheenL.xyz + float3(0.0, 0.0, 1.0));
        float shp = exp2(mix(8.0, 2.5, F.sheen.y));
        float flatSpec = pow(H.z, shp);
        float spec = max(pow(max(dot(N, H), 0.0), shp) - flatSpec, 0.0) / max(1.0 - flatSpec, 0.001);
        float mask = 1.0 - smoothstep(1.0 - F.sheenL.w, 1.0, depth);
        float3 tint = G / max(max(G.r, G.g), max(G.b, 0.001));
        float3 shCol = mix(float3(1.0), tint, F.sheen.w);
        float shK = clamp(spec * mask * F.sheen.x, 0.0, 1.0);
        G = float3(1.0) - (float3(1.0) - G) * (float3(1.0) - shCol * shK);
    }
    return G;
}
/// 5.4 — the dark mass-field ripple (B = the baked ripple value), Normal over what is under it.
static float3 mmRipple(float3 under, float4 Fd, constant MMFrame &F) {
    return mix(under, float3(Fd.b) * F.ripple.rgb, F.wells2.y);
}

fragment float4 mm_ground_f(MMGroundOut in [[stage_in]], constant MMFrame &F [[buffer(0)]],
                            texture2d<float> field [[texture(0)]], depth2d<float> dots [[texture(1)]]) {
    constexpr sampler fs(filter::linear, address::clamp_to_edge);
    float2 pt = in.pos.xy / F.cam.y;                                    // view pt
    float2 vp = F.view.xy;                                              // u_viewport_size
    float2 screenOffset = float2(pt.x - vp.x * 0.5, vp.y * 0.5 - pt.y);  // pt from the centre, y up
    float2 tc = screenOffset / vp + 0.5;                                // SpriteKit's v_tex_coord (y up)
    float massRange = F.wells2.x;
    // 3.7c — the dots' coverage: the max over every dot of every drawn level (was 3 levels × 9 cells per pixel, here).
    float coverage = dots.read(uint2(in.pos.xy));
    float alpha = clamp(coverage * F.ground.w, 0.0, 1.0);
    // The (Pro-editable) ground: one colour, or two stops across the screen along the direction.
    float3 G = F.ground.rgb;
    float2 gd = F.wells2.zw;
    if (dot(gd, gd) > 0.0) {
        float ext = abs(vp.x * gd.x) + abs(vp.y * gd.y);
        G = mix(F.ground.rgb, F.ground2.rgb, clamp(0.5 + dot(screenOffset, gd) / ext, 0.0, 1.0));
    }
    // SHEEN — the wells' pull is the slope of the sheet: a soft specular hit where it faces the light, measured against
    // the flat sheet's own value, fading going down into the wells, screen-blended in the ground's own hue (mode 3 only).
    float4 Fd = field.sample(fs, tc);
    if (F.sheen.x > 0.0 && F.wells.x > 2.5) {
        float2 shPull = (Fd.rg - float2(0.5)) * (2.0 * massRange);
        float2 grad = -shPull * 0.35 * F.sheen.z;
        float depth = clamp(length(shPull), 0.0, 1.0);
        float3 N = normalize(float3(grad, 1.0));
        float3 H = normalize(F.sheenL.xyz + float3(0.0, 0.0, 1.0));
        float shp = exp2(mix(8.0, 2.5, F.sheen.y));
        float flatSpec = pow(H.z, shp);
        float spec = max(pow(max(dot(N, H), 0.0), shp) - flatSpec, 0.0) / max(1.0 - flatSpec, 0.001);
        float mask = 1.0 - smoothstep(1.0 - F.sheenL.w, 1.0, depth);
        float3 tint = G / max(max(G.r, G.g), max(G.b, 0.001));
        float3 shCol = mix(float3(1.0), tint, F.sheen.w);
        float shK = clamp(spec * mask * F.sheen.x, 0.0, 1.0);
        G = float3(1.0) - (float3(1.0) - G) * (float3(1.0) - shCol * shK);
    }
    float3 groundDots = G * (1.0 - alpha) + F.dot.rgb * alpha;
    if (F.wells2.y > 0.0) {   // the dark mass-field ripple (B = the baked ripple value), Normal over ground ▸ dots
        return float4(mix(groundDots, float3(Fd.b) * F.ripple.rgb, F.wells2.y), 1.0);
    }
    return float4(groundDots, 1.0);
}

// MARK: 2d · stage 3 · 3.1b — the wells' field on the GPU (New only): `MapWellsField.build`'s per-texel loop, line for line,
// as a 40 × 80 pass (one fragment per texel) from the CPU's packed set (≤ 48 orbs: place px from the centre, y up, weight,
// reach). Same arithmetic in float (the CPU's is double) with precise sqrt / pow, the same 8-bit encode (truncation: floor,
// written as k / 255 so the unorm store keeps k). Parity with the CPU's bytes is ±1 LSB (`-MapWellsSelfTest` row (1b)).
// Texel (i, j) is row j of the texture from its first row, as the CPU's byte row j: fx = (i + ½) / 40, fy = (j + ½) / 80.

struct MMFieldU {
    float4 a;   // view w, h (pt), 1 / mass range, the falloff exponent (1 + falloff × 4)
    float4 b;   // mass range, ripple K, 1 / ripple gamma, dark (1 = bake the ripple into B; 0 = B stays 128)
    int4 n;     // packed orbs, 0, 0, 0
};
fragment float4 mm_field_f(MMGroundOut in [[stage_in]], constant MMFieldU &U [[buffer(0)]],
                           constant float4 *orbs [[buffer(1)]]) {
    float2 vp = U.a.xy;
    float fragPx = (in.pos.x / 40.0 - 0.5) * vp.x;
    float fragPy = (in.pos.y / 80.0 - 0.5) * vp.y;
    float px = 0.0, py = 0.0;
    for (int k = 0; k < U.n.x; k++) {
        float4 o = orbs[k];                                  // x, y (px from the centre), weight, reach
        if (!(o.z > 0.001)) continue;
        float dx = fragPx - o.x, dy = fragPy - o.y;          // FRAGMENT − orb, px = AWAY
        float dist = precise::sqrt(dx * dx + dy * dy);
        if (dist > o.w || dist < 1e-3) continue;
        float f = precise::pow(max(0.0, 1.0 - dist / o.w), U.a.w);
        px += (dx / dist) * f * o.z; py += (dy / dist) * f * o.z;
    }
    float ex = min(1.0, max(-1.0, px * U.a.z)), ey = min(1.0, max(-1.0, py * U.a.z));
    float r = floor((0.5 + ex * 0.5) * 255.0), g = floor((0.5 + ey * 0.5) * 255.0), b = 128.0;
    if (U.b.w > 0.5) {
        float magN = precise::sqrt(ex * ex + ey * ey);
        float u = min(1.0, max(0.0, magN * U.b.x / U.b.y));
        float R = precise::pow(1.0 - u, U.b.z);
        b = floor(min(255.0, max(0.0, R * 255.0)));
    }
    return float4(r, g, b, 128.0) / 255.0;
}

// MARK: orbs — a disc of radius base × scale (world) at the model's place, in the Flat look

struct MMOrbOut {
    float4 pos [[position]];
    float2 p;       // the sprite's uv − 0.5 (SpriteKit's v_tex_coord − 0.5: y up, R = 0.5 at the edge)
    float aa;       // the edge feather (uv): 1 pt of the on-screen diameter, clamped (the scene's updateOrbEdgeAA)
    float4 fill;
    float4 stroke;
    float sw;
    float defocus;
    float alpha;
    float still [[flat]];    // 3.2 — reveal × landed (0 = Flat, exactly today's quad and maths)
    float tier [[flat]];
    float slice [[flat]];
    float patina [[flat]];
    float ptUV [[flat]];     // 3.3 — one pt in uv of the diameter (the region ring's width)
    float emph [[flat]];     // 5.2 — Outline: the selected / focused orb's ring doubles (today's a_geom.x = 2)
    float xTier [[flat]];    // k.4g — the tier cross-fade: the still shown before, its slice, its weight (0 = none)
    float xSlice [[flat]];
    float xw [[flat]];
};
vertex MMOrbOut mm_orb_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                         const device MMOrb *orbs [[buffer(1)]]) {
    MMOrb o = orbs[iid];
    float r = o.p0.z * o.p0.w / max(F.cam.x, 0.0001);                // on-screen radius (pt)
    float2 c = toView(o.p0.xy, F);
    float2 corner = kCorner[vid];
    MMOrbOut out;
    float still = o.p5.z * o.p5.w;
    if (still > 0.0) {   // 3.2 — a still: the quad grows to the slice's cover (its soft edge reaches 0.62 D)
        float k = F.stills.x;
        out.pos = (o.p2.x > 0.0) ? toClip(c + float2(corner.x, -corner.y) * (r * k), F) : float4(-2.0, -2.0, 0.0, 1.0);
        out.p = corner * (0.5 * k);
    } else {
        out.pos = (o.p2.x > 0.0) ? toClip(c + float2(corner.x, -corner.y) * r, F) : float4(-2.0, -2.0, 0.0, 1.0);
        out.p = corner * 0.5;
    }
    out.aa = clamp(1.0 / max(2.0 * r, 0.5), 0.0003, 0.06);
    out.fill = o.fill; out.stroke = o.stroke; out.sw = o.p4.x; out.defocus = o.p2.y; out.alpha = o.p2.x;
    out.still = still; out.tier = o.p5.x; out.slice = o.p5.y; out.patina = o.p6.w;
    out.ptUV = 1.0 / max(2.0 * r, 0.5);
    out.emph = o.p4.z;
    out.xTier = o.p7.x; out.xSlice = o.p7.y; out.xw = o.p7.z;
    return out;
}

// HSV + OKLab helpers (the orb sprite shader's, float for float).
static float3 rgb2hsv(float3 c) {
    float4 K = float4(0.0, -1.0/3.0, 2.0/3.0, -1.0);
    float4 p = mix(float4(c.bg, K.wz), float4(c.gb, K.xy), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float dv = q.x - min(q.w, q.y);
    float e = 1.0e-10;
    return float3(abs(q.z + (q.w - q.y) / (6.0 * dv + e)), dv / (q.x + e), q.x);
}
static float3 hsv2rgb(float3 c) {
    float4 K = float4(1.0, 2.0/3.0, 1.0/3.0, 3.0);
    float3 p = abs(fract(c.xxx + K.xyz) * 6.0 - K.www);
    return c.z * mix(K.xxx, clamp(p - K.xxx, 0.0, 1.0), c.y);
}
static float s2l(float v) { return v > 0.04045 ? pow((v + 0.055) / 1.055, 2.4) : v / 12.92; }
static float l2s(float v) { return v > 0.0031308 ? 1.055 * pow(v, 1.0/2.4) - 0.055 : 12.92 * v; }
static float3 lin2oklab(float3 c) {
    float l = 0.4122214708*c.r + 0.5363325363*c.g + 0.0514459929*c.b;
    float m = 0.2119034982*c.r + 0.6806995451*c.g + 0.1073969566*c.b;
    float s = 0.0883024619*c.r + 0.2817188376*c.g + 0.6299787005*c.b;
    float l_ = pow(max(l, 0.0), 1.0/3.0), m_ = pow(max(m, 0.0), 1.0/3.0), s_ = pow(max(s, 0.0), 1.0/3.0);
    return float3(0.2104542553*l_ + 0.7936177850*m_ - 0.0040720468*s_,
                  1.9779984951*l_ - 2.4285922050*m_ + 0.4505937099*s_,
                  0.0259040371*l_ + 0.7827717662*m_ - 0.8086757660*s_);
}
static float3 oklab2lin(float3 lab) {
    float l_ = lab.x + 0.3963377774*lab.y + 0.2158037573*lab.z;
    float m_ = lab.x - 0.1055613458*lab.y - 0.0638541728*lab.z;
    float s_ = lab.x - 0.0894841775*lab.y - 1.2914855480*lab.z;
    float l = l_*l_*l_, m = m_*m_*m_, s = s_*s_*s_;
    return float3( 4.0767416621*l - 3.3077115913*m + 0.2309699292*s,
                  -1.2684380046*l + 2.6097574011*m - 0.3413193965*s,
                  -0.0041960863*l - 0.7034186147*m + 1.7076147010*s);
}
static float3 palette(float3 col, float3 lch) {
    float3 lab = lin2oklab(float3(s2l(col.r), s2l(col.g), s2l(col.b)));
    float L = clamp(lab.x + lch.x, 0.0, 1.0);
    float C = max(0.0, length(lab.yz) * lch.y);
    float H = atan2(lab.z, lab.y) + lch.z;
    float3 lin = oklab2lin(float3(L, C * cos(H), C * sin(H)));
    return clamp(float3(l2s(lin.r), l2s(lin.g), l2s(lin.b)), 0.0, 1.0);
}

static float mmHash(float2 p) {   // GoodFlow.metal's ihash (the look's grain), per screen pixel
    uint2 q = uint2(int2(p)) * uint2(1597334673u, 3812015801u);
    uint n = (q.x ^ q.y) * 1597334673u;
    return float(n) * (1.0 / 4294967295.0);
}
// 2d · stage 5 · 5.2 — Glass and Outline: today's `orbSpriteShader` u_fr_on 2 and 3 branches line for line, in their own
// function so Flat (`mm_orb_f` below, the hot path) is the 5.1 text unchanged. Same set-up as Flat; the light branch is Flat's
// (baseCol = its colour before the clamp); the dark branch stops after the sat / val / focus band (today: Outline's colour,
// Glass's baseCol). A Good Flow still on the orb draws Flat (5.5: the plain orbs wear Flat under "Orbs" ≠ Flat).
static float4 mmOrbLook(MMOrbOut in, constant MMFrame &F) {
    float2 p = in.p;
    float d = length(p);
    float R = 0.5;
    float aa = in.aa, sw = in.sw;
    float disc = 1.0 - smoothstep(R - aa, R, d);
    float ring = clamp(smoothstep(R - sw - aa, R - sw, d) - smoothstep(R - aa, R, d), 0.0, 1.0);
    float3 fillRGB = in.fill.rgb;
    float D = in.defocus;
    float mode = F.look.x;          // today's u_fr_on: 2 Glass, 3 Outline
    float3 baseCol = fillRGB;
    if (F.cam.w > 0.5) {
        float3 hsv = rgb2hsv(fillRGB);
        hsv.x = fract(hsv.x + F.lt0.x);
        hsv.y = clamp(hsv.y * F.lt0.y, 0.0, 1.0);
        hsv.z = mix(hsv.z, 1.0, F.lt0.z);
        float3 col = hsv2rgb(hsv);
        col = palette(col, F.lt1.xyz);
        col = mix(col, F.lt2.rgb, clamp(F.lt0.w * D, 0.0, 1.0));
        fillRGB = clamp(col, 0.0, 1.0);
        baseCol = col;
    } else {
        float3 hsv = rgb2hsv(fillRGB);
        hsv.y = clamp(hsv.y * F.dk0.x, 0.0, 1.0);
        hsv.z = clamp(hsv.z * F.dk0.y, 0.0, 1.0);
        hsv.y = clamp(hsv.y * (1.0 - F.dk2.w * D), 0.0, 1.0);
        hsv.z = clamp(hsv.z * (1.0 - F.dk2.z * D), 0.0, 1.0);
        float3 col = hsv2rgb(hsv);
        baseCol = col;
        if (mode > 2.5) fillRGB = clamp(col, 0.0, 1.0);   // OUTLINE: the ring + faint fill below, in this colour
    }
    float glOn = 0.0; float3 glC = float3(0.0); float glT = 1.0;
    if (mode > 1.5 && mode < 2.5) {
        // 2d · stage 5 · 5.2 — GLASS, today's `orbSpriteShader` u_fr_on 2 branch line for line (live-40 … 52): the ground
        // shows through the body (transmittance glT), tint, frosted lift, the lens dots, inner shadow, highlight + glint,
        // the thin edge, the rim arcs, caustic, window. lk = F.gl0–3 (`u_gl_look`), A = F.ga0–3 (`u_gl_arc`), the ground =
        // F.look.yzw (`u_ground_color`), D = the defocus, F.dk2.z = `u_defocus_val`.
        float3 col = baseCol;
        float4 lk_a = F.gl0; float4 lk_b = F.gl1; float4 lk_c = F.gl2;
        float rr = clamp(d / R, 0.0, 1.0);
        float pl = length(p);
        float2 dir = pl > 0.0001 ? p / pl : float2(0.0, 1.0);
        float gDim = 1.0 - F.dk2.z * D;
        float4 A0 = F.ga0; float4 A1 = F.ga1;
        float tw = lk_a.w * gDim * mix(0.4, 1.0, rr * rr);
        glT = (1.0 - A1.w) * (1.0 - tw) * (1.0 - lk_b.x);
        glC = (col * tw) * (1.0 - lk_b.x) + float3(lk_b.x);
        float4 lk_d = F.gl3;
        if (lk_d.w > 0.0) {
            float4 A2 = F.ga2; float4 A3 = F.ga3;
            float lM = max(A2.x, 1.0);
            float rs = rr / lM + (1.25 - 1.0 / lM) * rr * rr * rr;
            float2 sq = dir * (rs * R) / max(aa, 0.000001);
            float2 qf = sq / max(A2.y, 0.5);
            float2 qc = qf / 5.0;
            float fwf = max(fwidth(qf.x), fwidth(qf.y));
            float fwc = fwf / 5.0;
            float dF = length(fract(qf + 0.5) - 0.5) * A2.y;
            float dC = length(fract(qc + 0.5) - 0.5) * A2.y * 5.0;
            float fpt = max(fwf * A2.y, 0.0001);
            float cF = (1.0 - smoothstep(A2.z - fpt, A2.z + fpt, dF)) * A2.w * (1.0 - smoothstep(0.35, 0.6, fwf));
            float cC = (1.0 - smoothstep(A2.z - fpt, A2.z + fpt, dC)) * A3.w * (1.0 - smoothstep(0.35, 0.6, fwc));
            float dA = clamp(max(cF, cC), 0.0, 1.0);
            glC += lk_d.w * F.look.yzw * glT;
            glT *= 1.0 - lk_d.w;
            float kD = lk_d.w * dA;
            glC = glC * (1.0 - kD) + mix(A3.rgb, col, 0.5 * tw) * kD;
            glT *= 1.0 - kD;
        }
        float2 hc = lk_c.zw;
        float2 ld = normalize(hc + float2(0.0001));
        float ldd = dot(dir, ld);
        float lit = ldd * 0.5 + 0.5;
        float aaR = 2.0 * aa;
        float shK = 1.0 - lk_b.z * smoothstep(0.6, 0.97, rr) * mix(1.0, 0.35, lit);
        glC *= shK; glT *= shK;
        float3 gc = float3(0.0);
        float hs = smoothstep(lk_c.x, 0.0, distance(p, hc));
        gc += float3(lk_c.y * hs * hs * gDim);
        float rimBand = smoothstep(0.9 - 4.0 * aaR, 1.0 - 2.0 * aaR, rr);
        float glint = pow(max(ldd, 0.0), 6.0) + 0.35 * pow(max(-ldd, 0.0), 6.0);
        gc += float3(lk_c.y * 1.3 * rimBand * glint * gDim);
        float ew = 1.0 - 2.5 * aaR;
        float sh = lk_b.w * 3.0 * aaR;
        float3 eL = float3(smoothstep(ew - aaR + sh, ew + sh, rr),
                           smoothstep(ew - aaR, ew, rr),
                           smoothstep(ew - aaR - sh, ew - sh, rr));
        gc += lk_b.y * mix(0.5, 1.0, lit) * gDim * eL * mix(col, float3(1.0), 0.7);
        float ca = clamp(dot(dir, A1.yz), -1.0, 1.0);
        float tTop = acos(ca);
        float tBot = 3.14159265 - tTop;
        float hSpan = max(A0.z, 0.01);
        float a0e = hSpan * (1.0 - clamp(A1.x, 0.0, 1.0));
        float angTop = 1.0 - smoothstep(a0e, hSpan + 0.0001, tTop);
        float angBot = 1.0 - smoothstep(a0e, hSpan + 0.0001, tBot);
        float th = max(A0.w, 2.0 * aaR);
        float3 rad = float3(smoothstep(1.0 - th + sh, 1.0 - aaR + sh, rr),
                            smoothstep(1.0 - th, 1.0 - aaR, rr),
                            smoothstep(1.0 - th - sh, 1.0 - aaR - sh, rr));
        rad = rad * rad;
        gc += gDim * rad * (A0.x * angTop * mix(col, float3(1.0), 0.8) + A0.y * angBot * mix(col, float3(1.0), 0.45));
        if (lk_a.x > 0.0) {
            float2 qn = p / R;
            float cw = max(lk_a.y, 0.02);
            float cSoft = 0.06 + 0.45 * cw;
            float cOut = 1.0 - smoothstep(0.97 - cSoft, 0.97, length(qn));
            float cIn = 1.0 - smoothstep(0.97 - cSoft, 0.97, length(qn - ld * cw));
            float cres = clamp(cOut - cIn, 0.0, 1.0);
            gc += mix(col, float3(1.0), lk_a.z) * (cres * lk_a.x * gDim);
        }
        if (lk_d.x > 0.0) {
            float wsz = max(lk_d.y, 0.02);
            float2 wq = abs((p - hc) / R) - float2(wsz, wsz * 0.72) + wsz * 0.3;   // sdRoundBox((p − hc) / R, (wsz, 0.72 wsz), 0.3 wsz)
            float sdw = min(max(wq.x, wq.y), 0.0) + length(max(wq, 0.0)) - wsz * 0.3;
            float wEdge = mix(0.02 + 0.15 * wsz, 1.2 * aa / R, clamp(lk_d.z, 0.0, 1.0));
            gc += float3(lk_d.x * (1.0 - smoothstep(-wEdge, wEdge, sdw)) * gDim);
        }
        glC += gc;
        glOn = 1.0;
    }
    float fa = disc * in.fill.a;
    float sa = ring * in.stroke.a;
    float outA = sa + fa * (1.0 - sa);
    float3 outRGB = in.stroke.rgb * sa + fillRGB * fa * (1.0 - sa);
    if (glOn > 0.5) {   // Glass: the background shows through (transmittance glT)
        outA = sa + disc * (1.0 - glT) * (1.0 - sa);
        outRGB = in.stroke.rgb * sa + clamp(glC, 0.0, 1.0) * disc * (1.0 - sa);
    }
    if (mode > 2.5) {
        // OUTLINE (both grounds): a ring of F.gl0.x pt on screen (aa = 1 pt in uv), doubled on the emphasised orb, at
        // F.gl0.y opacity over a fill of the same colour at F.gl0.z; the light Map's ring is the territory colour itself.
        float4 lk_a = F.gl0;
        float olW = lk_a.x * aa * (in.emph > 0.5 ? 2.0 : 1.0);
        float olRing = clamp(smoothstep(R - olW - aa, R - olW, d) - smoothstep(R - aa, R, d), 0.0, 1.0);
        float rA = olRing * lk_a.y;
        outA = (rA + disc * lk_a.z * (1.0 - rA)) * in.fill.a;
        float3 olC = F.cam.w > 0.5 ? in.fill.rgb : fillRGB;
        outRGB = olC * outA;
    }
    outRGB *= 1.0 + F.stills.w;   // 5.7f — the gate's DEBUG fault (L3; 0 in every proof and in Release)
    return float4(outRGB, outA) * F.cam.z * in.alpha;   // × the light Map's per-look opacity (1 for both) × the card's fade
}
fragment float4 mm_orb_f(MMOrbOut in [[stage_in]], constant MMFrame &F [[buffer(0)]],
                         texture2d_array<float> st0 [[texture(1)]], texture2d_array<float> st1 [[texture(2)]],
                         texture2d_array<float> st2 [[texture(3)]]) {
    if (F.look.x > 1.5 && in.still <= 0.0) return mmOrbLook(in, F);   // 5.2 — Glass / Outline (Flat below is 5.1's text)
    float2 p = in.p;
    float d = length(p);              // sdRoundBox(p, 0.5, 0.5) + 0.5 with the corner radius held at 0.5 = a circle
    float R = 0.5;
    float aa = in.aa, sw = in.sw;
    float disc = 1.0 - smoothstep(R - aa, R, d);
    float ring = clamp(smoothstep(R - sw - aa, R - sw, d) - smoothstep(R - aa, R, d), 0.0, 1.0);
    float3 fillRGB = in.fill.rgb;
    float D = in.defocus;
    if (F.cam.w > 0.5) {
        // LIGHT (Brief AT, locked): AE hue / sat / value translate → OKLCH palette → focus fade toward the ground.
        float3 hsv = rgb2hsv(fillRGB);
        hsv.x = fract(hsv.x + F.lt0.x);
        hsv.y = clamp(hsv.y * F.lt0.y * (1.0 + F.stills.w), 0.0, 1.0);   // stills.w: 5.1's DEBUG gate fault (0)
        hsv.z = mix(hsv.z, 1.0, F.lt0.z);
        float3 col = hsv2rgb(hsv);
        col = palette(col, F.lt1.xyz);
        col = mix(col, F.lt2.rgb, clamp(F.lt0.w * D, 0.0, 1.0));
        fillRGB = clamp(col, 0.0, 1.0);
    } else {
        // DARK: sat / val → the focus band → sphere shade, rim, specular, inner glow (baked off) → T's AE inner glow.
        float3 hsv = rgb2hsv(fillRGB);
        hsv.y = clamp(hsv.y * F.dk0.x * (1.0 + F.stills.w), 0.0, 1.0);   // stills.w: 5.1's DEBUG gate fault (0)
        hsv.z = clamp(hsv.z * F.dk0.y, 0.0, 1.0);
        hsv.y = clamp(hsv.y * (1.0 - F.dk2.w * D), 0.0, 1.0);
        hsv.z = clamp(hsv.z * (1.0 - F.dk2.z * D), 0.0, 1.0);
        float3 col = hsv2rgb(hsv);
        float2 ldir = normalize(F.dk1.yz);
        float shade = dot(normalize(p + float2(1e-4)), ldir);
        col *= (1.0 + F.dk1.x * shade);
        float rim = smoothstep(R - F.dk0.w, R, d);
        float3 rimCol = hsv2rgb(float3(hsv.x, hsv.y * 0.5, min(1.0, hsv.z + 0.4)));
        col += F.dk0.z * rim * rimCol;
        float2 specP = ldir * (R * 0.55);
        float spec = smoothstep(F.dk2.x, 0.0, distance(p, specP));
        col += F.dk1.w * spec;
        float glowFall = 1.0 - smoothstep(0.0, R, length(p));
        float3 glowCol = hsv2rgb(float3(hsv.x, hsv.y, 1.0));
        col += F.dk2.y * glowFall * glowCol;
        float edgeIn = clamp((R - d) / max(F.dk3.y, 1e-4), 0.0, 1.0);
        float gf = 1.0 - edgeIn; gf = gf * gf * (3.0 - 2.0 * gf);
        float gDim = 1.0 - F.dk2.z * D;
        col = mix(col, F.dk4.rgb, F.dk3.x * gf * gDim);
        fillRGB = clamp(col, 0.0, 1.0);
    }
    float fa = disc * in.fill.a;
    float sa = ring * in.stroke.a;
    float outA = sa + fa * (1.0 - sa);
    float3 outRGB = in.stroke.rgb * sa + fillRGB * fa * (1.0 - sa);   // premultiplied, stroke over fill
    float4 flatOut = float4(outRGB, outA) * F.cam.z * in.alpha;        // × the orb opacity (light 0.6) × the card's fade
    if (in.still <= 0.0) return flatOut;
    // 3.2 — Good Flow's still (the slot's centre, `F.stills.x` D across; row 0 = its top), opaque to 0.52 D and gone by
    // 0.62 D, the look's grain added per SCREEN pixel (the still is drawn without it), blended over Flat by reveal ×
    // landed. Not × the light orbs' opacity: the picture is the orb.
    constexpr sampler ss(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float k = F.stills.x;
    float2 uv = float2(p.x / k + 0.5, 0.5 - p.y / k);
    int sl = int(in.slice + 0.5);
    float3 c = in.tier < 0.5 ? st0.sample(ss, uv, sl).rgb : (in.tier < 1.5 ? st1.sample(ss, uv, sl).rgb : st2.sample(ss, uv, sl).rgb);
    if (in.xw > 0.0) {   // k.4g — a tier change: the still shown before, fading out over 0.12 s (C3)
        int xs = int(in.xSlice + 0.5);
        float3 cOld = in.xTier < 0.5 ? st0.sample(ss, uv, xs).rgb : (in.xTier < 1.5 ? st1.sample(ss, uv, xs).rgb : st2.sample(ss, uv, xs).rgb);
        c = mix(c, cOld, in.xw);
    }
    float gr = mmHash(in.pos.xy) - 0.5;
    c += gr * F.stills.y * 0.10 * (1.0 + 0.8 * in.patina) * (0.3 + 0.7 * dot(c, float3(0.33)));
    float a = 1.0 - smoothstep(0.52, 0.62, d);
    float4 stillOut = float4(clamp(c, 0.0, 1.0) * a, a) * in.alpha;
    float4 outC = mix(flatOut, stillOut, in.still);
    if (F.stills.z > 0.5) {
        // 3.3 — the region ring: a 2 pt stroke centred on the orb's edge (0.5 D) in its Flat fill colour (its region
        // colour as the Flat look draws it), over the blend, alpha = reveal × landed (nothing before its still shows).
        float hw = in.ptUV, aaR = in.ptUV / max(F.cam.y, 1.0);
        float rk = 1.0 - smoothstep(hw - aaR * 0.5, hw + aaR * 0.5, abs(d - R));
        float ra = rk * in.still * in.alpha;
        outC = float4(fillRGB * ra, ra) + outC * (1.0 - ra);
    }
    return outC;
}

// MARK: titles — MSDF glyph quads, one instanced draw (above every orb, as the title containers draw)

struct MMGlyphOut {
    float4 pos [[position]];
    float2 uv;
    float4 ink;
    float pxRange;
    float alpha;
};
vertex MMGlyphOut mm_title_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                             const device MMOrb *orbs [[buffer(1)]], const device MMGlyph *glyphs [[buffer(2)]]) {
    MMGlyph g = glyphs[iid];
    MMOrb o = orbs[int(g.g3.x)];
    float w2s = o.p0.w / max(F.cam.x, 0.0001);                       // view pt per title pt (the orb's scale / camera)
    float fade = o.p2.z * (o.p2.x > 0.0 ? 1.0 : 0.0);                // the LOD fade (a hidden orb hides its title)
    float2 corner = (kCorner[vid] + 1.0) * 0.5;                       // 0…1
    float2 q = g.plane.xy + corner * g.plane.zw;                      // pt, y up
    float2 c = toView(o.p0.xy, F);
    MMGlyphOut out;
    out.pos = fade > 0.0 ? toClip(c + float2(q.x, -q.y) * w2s, F) : float4(-2.0, -2.0, 0.0, 1.0);
    out.uv = g.uv.xy + float2(corner.x, 1.0 - corner.y) * g.uv.zw;
    // 3.3 — over a still the glyph cross-fades from its Flat ink to the still's ink by its owner's landed × reveal
    float still = o.p5.z * o.p5.w;
    out.ink = still > 0.0 ? float4(mix(g.ink.rgb, o.p6.rgb, still), g.ink.a) : g.ink;
    out.pxRange = max(1.0, g.g3.z * g.g3.y * w2s * F.cam.y / g.g3.w);
    out.alpha = fade;
    return out;
}
static float median3(float3 m) { return max(min(m.r, m.g), min(max(m.r, m.g), m.b)); }
fragment float4 mm_glyph_f(MMGlyphOut in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float sd = median3(atlas.sample(s, in.uv).rgb);
    float opacity = clamp(in.pxRange * (sd - 0.5) + 0.5, 0.0, 1.0);
    float a = in.ink.a * opacity * in.alpha;
    return float4(in.ink.rgb * a, a);
}

// MARK: 2.5 — the hover ring (the scene's ring node: screen space, 2 pt stroke, radius = the model's, centre = the model's)

struct MMRingOut { float4 pos [[position]]; float2 lp; };
vertex MMRingOut mm_ring_v(uint vid [[vertex_id]], constant MMFrame &F [[buffer(0)]]) {
    float ext = F.ring.z + 2.0;
    float2 lp = kCorner[vid] * ext;
    MMRingOut o;
    o.pos = F.ring.w > 0.5 ? toClip(F.ring.xy + lp, F) : float4(-2.0, -2.0, 0.0, 1.0);
    o.lp = lp;
    return o;
}
fragment float4 mm_ring_f(MMRingOut in [[stage_in]], constant MMFrame &F [[buffer(0)]]) {
    float d = abs(length(in.lp) - F.ring.z);                 // SKShapeNode strokes centred on the path: 1 pt each side
    float aa = 1.0 / F.cam.y;
    float k = 1.0 - smoothstep(1.0 - aa * 0.5, 1.0 + aa * 0.5, d);
    float a = k * F.ringColor.a;
    return float4(F.ringColor.rgb * a, a);
}

// MARK: 2d · stage 4 · 4.0 — the rings (today's selection / focus outlines; 4.1: halos and the landing ripple): one
// instanced quad each. A ring on an orb reads the orb's drawn place, scale and alpha from the ORB BUFFER by its instance
// (as the titles do), so it follows its orb with no CPU work per frame and hides with it; its radius and stroke width are
// in the orb's own space (today's SKShapeNode child of the sprite: × the drawn scale ÷ the camera), its alpha × the orb's
// (SpriteKit multiplies a parent's alpha into its children). A world ring (owner −1: the landing ripple) has its centre,
// radius and width in world points.

// 2d close-out · ruling 6 — the halo's edge ramp, in pixels of the orb's own space (fitted to today's halo; see mm_rings_v).
constant float MM_HALO_FEATHER = 2.0;
struct MMRing {
    float4 p0;       // owner instance (−1 = a world ring), kind (0 sel, 1 focus, 2 halo, 3 ripple), radius, stroke width (the orb's space; world: world pt)
    float4 color;    // straight rgba
    float4 w;        // a world ring's centre x, y (world), 0, 0
};
struct MMRingIOut { float4 pos [[position]]; float2 lp; float r; float hw; float4 color; float fe; };
vertex MMRingIOut mm_rings_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                             const device MMOrb *orbs [[buffer(1)]], const device MMRing *rings [[buffer(3)]]) {
    MMRing g = rings[iid];
    float s = 1.0 / max(F.cam.x, 0.0001), a = 1.0;
    float2 c;
    int k = int(g.p0.x);
    if (k >= 0) {
        MMOrb o = orbs[k];
        s *= o.p0.w;
        c = toView(o.p0.xy, F);
        a = o.p2.x;
    } else {
        c = toView(g.w.xy, F);
    }
    float r = g.p0.z * s, hw = 0.5 * g.p0.w * s;
    if (g.p0.y > 3.5) { hw = 0.5 * g.p0.w; r -= hw; }   // 2d · stage 6 · 6.3 — the contrast stroke: width in screen pt, inside the edge
    // 2d close-out · ruling 6 (T, 12-06: the newcomer halo takes today's soft edge) — today's halo is an SKShapeNode stroke
    // drawn inside the orb's sprite, so its anti-aliased edge (about one pixel of the orb's own space) is magnified with the
    // orb: a ramp of ~1.5 pt on the iPhone Sim and ~2.5 pt on the Mac at the zoom cell (stage-7 log, `ring_fit.py`). The
    // halo (kind 2) gets that ramp: MM_HALO_FEATHER pixels of the orb's space × the orb's on-screen scale; every other ring
    // keeps the one-pixel edge.
    float fe = (k >= 0 && g.p0.y > 1.5 && g.p0.y < 2.5) ? max(1.0, MM_HALO_FEATHER * s) / F.cam.y : 1.0 / F.cam.y;
    float ext = r + hw + 2.0 + fe;
    float2 lp = kCorner[vid] * ext;
    MMRingIOut out;
    out.fe = fe;
    out.pos = (a > 0.0 && g.color.a > 0.0) ? toClip(c + lp, F) : float4(-2.0, -2.0, 0.0, 1.0);
    out.lp = lp; out.r = r; out.hw = hw;
    out.color = float4(g.color.rgb, g.color.a * a);
    return out;
}
fragment float4 mm_rings_f(MMRingIOut in [[stage_in]], constant MMFrame &F [[buffer(0)]]) {
    float d = abs(length(in.lp) - in.r);                     // stroked centred on the path (SKShapeNode's)
    float aa = in.fe;                                        // one pixel; a halo: today's magnified feather (close-out · 6)
    float k = 1.0 - smoothstep(in.hw - aa * 0.5, in.hw + aa * 0.5, d);
    float a = k * in.color.a;
    return float4(in.color.rgb * a, a);
}

// MARK: 2d · stage 4 · 4.3 — the box: a translucent rectangle with a 1 pt edge, in view points.

struct MMBandOut { float4 pos [[position]]; float2 vp; };
vertex MMBandOut mm_band_v(uint vid [[vertex_id]], constant MMFrame &F [[buffer(0)]]) {
    float2 c = (kCorner[vid] + 1.0) * 0.5;
    float2 vp = mix(F.band.xy, F.band.zw, c);
    MMBandOut o;
    o.pos = toClip(vp, F);
    o.vp = vp;
    return o;
}
fragment float4 mm_band_f(MMBandOut in [[stage_in]], constant MMFrame &F [[buffer(0)]]) {
    float d = min(min(in.vp.x - F.band.x, F.band.z - in.vp.x), min(in.vp.y - F.band.y, F.band.w - in.vp.y));
    float4 c = d < 1.0 ? F.bandEdge : F.bandFill;
    return float4(c.rgb * c.a, c.a);
}

// MARK: 2.5 — the region pills (today's TerritoryLabelPill: a capsule of glass = the blurred Map + the material's tint,
// the territory outline, a soft shadow, the name in bold caps; text and material on their own alphas)

struct MMPill {
    float4 p0;       // centre x, y (view pt), half width, half height (pt)
    float4 p1;       // text alpha (lod × declutter), material alpha (material × declutter), 0, 0
    float4 stroke;   // outline rgb, opacity
};
struct MMPillOut {
    float4 pos [[position]];
    float2 lp;
    float2 hs;
    float4 stroke;
    float mat;
    float solid;     // 2d · stage 6 · 6.3 — an opaque pill (Reduce Transparency / Increase Contrast)
};
vertex MMPillOut mm_pill_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                           const device MMPill *pills [[buffer(1)]]) {
    MMPill l = pills[iid];
    float2 hs = l.p0.zw;
    float2 lp = kCorner[vid] * (hs + 8.0);                    // room for the shadow (radius 4, y + 1) and the outline
    MMPillOut o;
    o.pos = l.p1.y > 0.001 ? toClip(l.p0.xy + lp, F) : float4(-2.0, -2.0, 0.0, 1.0);
    o.lp = lp; o.hs = hs; o.stroke = l.stroke; o.mat = l.p1.y; o.solid = l.p1.z;
    return o;
}
static float mmCapsule(float2 lp, float2 hs) {
    float r = hs.y;
    float2 q = abs(lp) - hs + r;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r;  // pt, < 0 inside
}
fragment float4 mm_pill_f(MMPillOut in [[stage_in]], constant MMFrame &F [[buffer(0)]],
                          texture2d<float> blur [[texture(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float aa = 1.0 / F.cam.y;
    float d = mmCapsule(in.lp, in.hs);
    float inside = 1.0 - smoothstep(-aa, 0.0, d);
    // shadow: black 0.25, radius 4, 1 pt down (SwiftUI's .shadow), outside the capsule
    float ds = mmCapsule(in.lp - float2(0.0, 1.0), in.hs);
    float sh = 0.25 * (1.0 - smoothstep(-2.0, 4.0, ds)) * (1.0 - inside);
    float3 under = F.pillMat.rgb;
    if (F.pillMisc.w > 0.5) {
        float2 uv = in.pos.xy / float2(blur.get_width() * 2.0, blur.get_height() * 2.0);
        under = blur.sample(s, uv).rgb;
    }
    float3 fill = mix(under, F.pillMat.rgb, F.pillMisc.w > 0.5 ? F.pillMat.a : 1.0);
    fill = mix(fill, F.pillTune.rgb, F.pillTune.a);
    float flatA = F.pillMisc.w > 0.5 ? 1.0 : (in.solid > 0.5 ? 1.0 : 0.62);   // 6.3 — the solid pill: opaque
    float4 c = float4(fill * inside * flatA, inside * flatA);
    c = c + float4(0.0, 0.0, 0.0, sh) * (1.0 - c.a);
    float hw = F.pillMisc.z * 0.5;                            // the outline, centred on the edge
    float sk = 1.0 - smoothstep(hw - aa * 0.5, hw + aa * 0.5, abs(d));
    float sa = sk * in.stroke.a;
    c = float4(in.stroke.rgb * sa, sa) + c * (1.0 - sa);
    return c * in.mat;
}
vertex MMGlyphOut mm_pilltext_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                                const device MMPill *pills [[buffer(1)]], const device MMGlyph *glyphs [[buffer(2)]]) {
    MMGlyph g = glyphs[iid];
    MMPill l = pills[int(g.g3.x)];
    float a = l.p1.x;
    float2 corner = (kCorner[vid] + 1.0) * 0.5;
    float2 q = g.plane.xy + corner * g.plane.zw;               // pt, y up, from the pill's centre
    MMGlyphOut o;
    o.pos = a > 0.001 ? toClip(l.p0.xy + float2(q.x, -q.y), F) : float4(-2.0, -2.0, 0.0, 1.0);
    o.uv = g.uv.xy + float2(corner.x, 1.0 - corner.y) * g.uv.zw;
    o.ink = float4(F.pillInk.rgb, F.pillInk.a);
    o.pxRange = max(1.0, F.pillMisc.x * g.g3.y * F.cam.y / F.pillMisc.y);
    o.alpha = a;
    return o;
}

// MARK: 2.5 — the pills' blur: dual Kawase on a half-size copy of the pass (½ → ¼ → ⅛ → ¼ → ½)

struct MMBlurOut { float4 pos [[position]]; float2 uv; };
vertex MMBlurOut mm_blur_v(uint vid [[vertex_id]]) {
    float2 p = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    MMBlurOut o; o.pos = float4(p, 0.0, 1.0); o.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5); return o;
}
fragment float4 mm_kawase_down_f(MMBlurOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float2 &h [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float4 c = src.sample(s, uv) * 4.0;
    c += src.sample(s, uv - h); c += src.sample(s, uv + h);
    c += src.sample(s, uv + float2(h.x, -h.y)); c += src.sample(s, uv - float2(h.x, -h.y));
    return c / 8.0;
}
fragment float4 mm_kawase_up_f(MMBlurOut in [[stage_in]], texture2d<float> src [[texture(0)]], constant float2 &h [[buffer(0)]]) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    float4 c = src.sample(s, uv + float2(-h.x * 2.0, 0.0));
    c += src.sample(s, uv + float2(-h.x, h.y)) * 2.0;
    c += src.sample(s, uv + float2(0.0, h.y * 2.0));
    c += src.sample(s, uv + float2(h.x, h.y)) * 2.0;
    c += src.sample(s, uv + float2(h.x * 2.0, 0.0));
    c += src.sample(s, uv + float2(h.x, -h.y)) * 2.0;
    c += src.sample(s, uv + float2(0.0, -h.y * 2.0));
    c += src.sample(s, uv + float2(-h.x, -h.y)) * 2.0;
    return c / 12.0;
}

// MARK: 2d · stage 5 · 5.3 — the study looks: Aura (today's `auraShader`, the Eclipse branch left out) and Gradient (today's
// `makeStudy2Shader` legacy source, mode 6), line for line. One quad per orb at the look's extent (r × a_au_b.w), in the orbs'
// instance order (today's draw order), premultiplied over (today's sprites: SKBlendMode.alpha). The per-orb stops come from
// `MMLookOrb` (today's a_au_a / b / c / r, rebuilt only on a style change); u_au / u_s2 = `MMLookU.m0–m3` (MapLookInputs).
// gl_FragCoord: SpriteKit's (today's stills) is Metal's own, top-left (`x.y` = 0; probed: `-MapLookFragFlip 1` = y up reads
// 1.2–2.6 mean vs 0.15–0.17); the noise texture holds StudyNoise's bytes, row j = the data's row j (probed: the other order,
// `-MapLookNoiseFlip 1`, reads 16–20).

struct MMLookU {
    float4 m0, m1, m2, m3;   // u_au / u_s2 columns 0–3
    float4 x;                // u_time, gl_FragCoord y up (1) / Metal's top-left (0, today's), noise rows flipped (1), the target's height (px)
};
struct MMLookOrb { float4 a, b, c, r; };   // today's a_au_a (stop A, seed), a_au_b (stop B, extent), a_au_c, a_au_r (rim)
struct MMLookOut {
    float4 pos [[position]];
    float2 p;                // v_tex_coord − 0.5 over the extent quad (y up)
    float4 a [[flat]];
    float4 b [[flat]];
    float4 c [[flat]];
    float4 r [[flat]];
    float alpha [[flat]];
};
vertex MMLookOut mm_look_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                           const device MMOrb *orbs [[buffer(1)]], const device MMLookOrb *lk [[buffer(3)]]) {
    MMOrb o = orbs[iid];
    MMLookOrb l = lk[iid];
    float r = o.p0.z * o.p0.w / max(F.cam.x, 0.0001) * l.b.w;   // the sprite: the orb's on-screen radius × its extent
    float2 c = toView(o.p0.xy, F);
    float2 corner = kCorner[vid];
    MMLookOut out;
    out.pos = (o.p2.x > 0.0) ? toClip(c + float2(corner.x, -corner.y) * r, F) : float4(-2.0, -2.0, 0.0, 1.0);
    out.p = corner * 0.5;
    out.a = l.a; out.b = l.b; out.c = l.c; out.r = l.r;
    out.alpha = o.p2.x;
    return out;
}
/// SpriteKit's gl_FragCoord from Metal's [[position]] (both at pixel centres).
static float2 mmSKFragCoord(float4 pos, constant MMLookU &U) {
    return U.x.y > 0.5 ? float2(pos.x, U.x.w - pos.y) : pos.xy;
}
static float mmStHash(float2 p) { float3 p3 = fract(float3(p.xyx) * 0.1031); p3 += dot(p3, p3.yzx + 33.33); return fract((p3.x + p3.y) * p3.z); }
static float2 mmStUV(float2 p, constant MMLookU &U) {
    float2 uv = (fract((p + float2(4.0)) * 0.01) * 1024.0 + float2(0.5)) / 1025.0;
    return U.x.z > 0.5 ? float2(uv.x, 1.0 - uv.y) : uv;
}
static float mmStNV(float4 t) { return dot(t.rg, float2(1.0, 1.0 / 255.0)); }
static float3 mmStRamp(float3 a, float3 b, float3 c, float t) {
    t = clamp(t, 0.0, 1.0);
    return mix(mix(a, b, smoothstep(0.0, 0.55, t)), c, smoothstep(0.45, 1.0, t));
}
static float mmStDisk(float d, float s) { return 1.0 - smoothstep(1.0 - s, 1.0 + s, d); }

fragment float4 mm_aura_f(MMLookOut in [[stage_in]], constant MMFrame &F [[buffer(0)]], constant MMLookU &U [[buffer(2)]],
                          texture2d<float> noise [[texture(0)]]) {
    constexpr sampler ns(filter::linear, address::clamp_to_edge);
    float4 P0 = U.m0; float4 P1 = U.m1; float4 P2 = U.m2; float4 P3 = U.m3;
    float scale = max(P2.y, 1.0);
    float ext = in.b.w;
    float rPt = 1.0 / (max(fwidth(in.p.x), 0.000001) * 2.0 * ext * scale);   // the orb's radius on screen, pt
    float lod = P2.x > 0.5 ? 0.0 : (P2.w > 0.0 ? smoothstep(P2.w - 3.0, P2.w + 3.0, rPt) : 1.0);
    float spread = P0.x; float warp = P0.y * lod; float s = P0.z; float reachK = P0.w;
    float rimK = P1.x; float fringe = P1.y; float grain = P1.z;
    float3 bg = P3.rgb;
    float2 q = in.p * (2.0 * ext);   // orb radii, y up (this sprite's own extent)
    float d = length(q);
    float reach = max(reachK, 0.02);
    float3 A = in.a.rgb; float3 B = in.b.rgb; float3 C = in.c.rgb; float3 R = in.r.rgb;
    float seed = in.a.w;

    float2 w = q * 0.62 + float2(seed * 13.1, seed * 7.7);
    float2 dr = U.x.x * float2(0.05, 0.032) * P2.z;
    float2 n = float2(0.0);
    if (lod > 0.0) { n = float2(mmStNV(noise.sample(ns, mmStUV(w + dr, U))), mmStNV(noise.sample(ns, mmStUV(w * 1.15 + float2(5.2, 1.3) - dr, U)))) - float2(0.4); }
    float2 qw = q + warp * n * 1.8;
    float ang = seed * 6.2831853;
    float2 dir = float2(cos(ang), sin(ang));
    float t = dot(qw, dir) * 0.5 * spread + 0.5;
    t += 0.3 * warp * sin(dot(qw, float2(-dir.y, dir.x)) * 1.9 + seed * 11.0);

    // halo (dark ground: added)
    float hd = max(d - 1.0, 0.0) / reach;
    float h = reachK < 0.005 ? 0.0 : exp(-hd * hd * 1.5);
    float3 hc = mix(R, (A + B + C) / 3.0, 0.45); float hk = 1.0;
    float3 halo = hc * h * 0.55 * hk;

    float3 body = mmStRamp(A, B, C, t);
    float rb = smoothstep(0.62, 1.02, d);
    body = mix(body, R, rb * rb * rimK);
    float z = sqrt(max(0.0, 1.0 - min(d * d, 1.0)));
    body *= 0.9 + 0.14 * z;
    // chromatic rim: the edge at three radii, one per channel
    float f = fringe * 0.045;
    float3 a3 = float3(mmStDisk(d * (1.0 - f), s), mmStDisk(d, s), mmStDisk(d * (1.0 + f), s));
    float3 col = mix(bg + halo, body, a3);
    float am = max(a3.r, max(a3.g, a3.b));

    // the study's grain, 1 pt cells on screen (the ground's share is the grid's)
    float2 gp = floor(mmSKFragCoord(in.pos, U) / scale);
    float g = mmStHash(gp * 1.37 + 3.1) - 0.5;
    float g2 = mmStHash(gp.yx * 0.91 + 7.7) - 0.5;
    col += (float3(g) + float3(g2, -g2, g2) * 0.25) * grain * 0.1 * am;

    float3 outRGB = max(clamp(col, 0.0, 1.0) - bg * (1.0 - am), float3(0.0)) * (1.0 + F.stills.w);   // 5.7f — the gate's DEBUG fault (L3)
    return float4(outRGB, am) * step(d, ext) * in.alpha;   // × the card's fade (SpriteKit applies the node's alpha)
}

fragment float4 mm_study2_f(MMLookOut in [[stage_in]], constant MMFrame &F [[buffer(0)]], constant MMLookU &U [[buffer(2)]]) {
    float4 P0 = U.m0; float4 P1 = U.m1; float4 P2 = U.m2;
    float spread = P0.x; float warp = P0.y; float s = P0.z; float reachK = P0.w;
    float rimK = P1.x; float fringe = P1.y; float grain = P1.z;
    float scale = max(P2.y, 1.0);
    float ext = in.b.w;
    float2 q = in.p * (2.0 * ext);   // orb radii, y up
    float d = length(q);
    float3 A = in.a.rgb; float3 B = in.b.rgb; float3 C = in.c.rgb;
    float seed = in.a.w;
    float2 pt = mmSKFragCoord(in.pos, U) / scale;      // on-screen points (the study's pt)
    float g = mmStHash(floor(pt) * 1.37 + 3.1) - 0.5;
    // ---- the study's EASY looks: no fbm. Stops arrive sorted dark -> light. ---- (5.3: Gradient, mode 6; Riso is 5.4's)
    float ang = seed * 6.2831853; float2 dir = float2(cos(ang), sin(ang)); float2 per = float2(-dir.y, dir.x);
    float tt = dot(q, dir) * 0.5 * spread + 0.5 + 0.22 * warp * sin(dot(q, per) * 2.2 + seed * 11.0);
    float z = sqrt(max(0.0, 1.0 - min(d * d, 1.0)));
    float3 nrm = float3(q, z); float nl = dot(nrm, normalize(float3(-0.45, 0.55, 0.7)));   // light from upper left
    float3 body = mmStRamp(A, B, C, tt);
    body *= mix(1.0, 0.78 + 0.34 * max(nl, 0.0), rimK);
    float2 sq = q - float2(-0.35, 0.42); body = mix(body, float3(1.0), exp(-dot(sq, sq) * 7.0) * reachK * 0.35);
    float rl = exp(-pow((d - 0.965) / 0.025, 2.0)); body = mix(body, mix(body, float3(1.0), 0.6), rl * fringe);
    float a = mmStDisk(d, s);
    float4 outc = float4(clamp(body + float3(g) * grain * 0.06, 0.0, 1.0) * a, a);
    outc.rgb *= 1.0 + F.stills.w;   // 5.7f — the gate's DEBUG fault (L3)
    return outc * step(d, ext) * in.alpha;
}

// MARK: 2d · stage 5 · 5.4 — Riso (today's `makeStudy2Shader` mode 5 with `risoGroundGLSL`) and Wash (today's `makeWashShader`
// with a `GroundVariant`), line for line. Both rebuild the ground WITHOUT its dots under the body (`mmLookGround`: mm_ground_f's
// own maths through `mmGroundColour` + `mmGroundSheen`, + the ripple, + today's "dark, no ripple: bg") and go out premultiplied with alpha = the
// cover, so over plain ground the alpha blend gives the look's colour for any cover and the dots under the body are gone.
// The ground variants are function constants chosen by today's rule (`MapLookInputs.groundVariant`): the field is read when
// the ripple or the sheen draws; the sheen is computed only when it can move a pixel by more than 1.5 / 255; the gradient
// when the ground has one. Riso is its own function (today: the mode-5 branch of the study-2 shader; the Gradient pipeline,
// mode 6, is 5.3's `mm_study2_f`, untouched). Today's unused locals in the riso path (z, nrm, nl, rPt, lod, g, aq) are left out.

constant bool mmGF [[function_constant(0)]];   // the ground rebuild reads the field (ripple or sheen)
constant bool mmGS [[function_constant(1)]];   // ... computes the sheen
constant bool mmGG [[function_constant(2)]];   // ... the two-stop gradient

/// The ground without its dots at this pixel (today's `groundRebuildGLSL`): `bg` = the look's dark-Map ground, drawn where
/// the dark grid draws dots only (no ripple).
static float3 mmLookGround(float4 pos, constant MMFrame &F, texture2d<float> field, float3 bg) {
    constexpr sampler fs(filter::linear, address::clamp_to_edge);
    float2 pt = pos.xy / F.cam.y;                                       // view pt (as mm_ground_f)
    float2 vp = F.view.xy;
    float2 screenOffset = float2(pt.x - vp.x * 0.5, vp.y * 0.5 - pt.y);
    float2 tc = screenOffset / vp + 0.5;                                // the grid's v_tex_coord (today's `suv`)
    float3 G = mmGG ? mmGroundColour(screenOffset, vp, F) : F.ground.rgb;
    float4 Fd = mmGF ? field.sample(fs, tc) : float4(0.5);
    if (mmGS) { G = mmGroundSheen(G, Fd, F, F.wells2.x); }
    if (mmGF && F.wells2.y > 0.0) { G = mmRipple(G, Fd, F); }          // the dark ripple
    else if (F.cam.w < 0.5) { G = bg; }                                 // dark, no ripple: the grid draws dots only
    return G;
}
/// today's `s2Noise` / `waNoise`: one octave of value noise (4 hashes)
static float mmStNoise(float2 p) {
    float2 i = floor(p); float2 f = fract(p); float2 u = f * f * (3.0 - 2.0 * f);
    return mix(mix(mmStHash(i), mmStHash(i + float2(1.0, 0.0)), u.x), mix(mmStHash(i + float2(0.0, 1.0)), mmStHash(i + float2(1.0, 1.0)), u.x), u.y);
}

fragment float4 mm_riso_f(MMLookOut in [[stage_in]], constant MMFrame &F [[buffer(0)]], constant MMLookU &U [[buffer(2)]],
                          texture2d<float> field [[texture(1)]]) {
    float4 P0 = U.m0; float4 P1 = U.m1; float4 P2 = U.m2; float4 P3 = U.m3;
    float warp = P0.y; float s = P0.z; float reachK = P0.w; float spread = P0.x;
    float rimK = P1.x; float fringe = P1.y; float grain = P1.z;
    float scale = max(P2.y, 1.0); bool dark = P2.z > 0.5;
    float3 bg = P3.rgb;
    float ext = in.b.w;
    float2 q = in.p * (2.0 * ext);   // orb radii, y up
    float d = length(q);
    float3 A = in.a.rgb; float3 B = in.b.rgb; float3 C = in.c.rgb;
    float seed = in.a.w;
    float2 pt = mmSKFragCoord(in.pos, U) / scale;      // on-screen points (the study's pt)
    float ang = seed * 6.2831853; float2 dir = float2(cos(ang), sin(ang)); float2 per = float2(-dir.y, dir.x);
    float tt = dot(q, dir) * 0.5 * spread + 0.5 + 0.22 * warp * sin(dot(q, per) * 2.2 + seed * 11.0);
    float cut = smoothstep(0.5 - 0.04 - s * 2.0, 0.5 + 0.04 + s * 2.0, tt);
    float2 off = float2(0.7, -0.6) * fringe * 0.04;
    float c1 = mmStDisk(d, s); float c2 = mmStDisk(length(q + off), s) * cut * reachK;
    float sp = mmStNoise(pt * 0.9 + float2(seed * 31.0));   // one octave (4 hashes): the study's own cells everywhere
    float spk = 1.0 - grain * 0.5 * smoothstep(0.55, 0.85, sp);
    c1 *= rimK * spk; c2 *= rimK * spk;
    float3 i1 = B; float3 i2 = dark ? C : A;
    float3 G = mmLookGround(in.pos, F, field, bg);
    // full cover from the rim's mid-point in; the result over plain ground doesn't depend on the cover
    float cover = min(1.0, 2.0 * max(mmStDisk(d, s), mmStDisk(length(q + off), s) * cut));
    float4 outc;
    if (dark) {   // screen
        float3 sc = float3(1.0) - (float3(1.0) - i1 * c1) * (float3(1.0) - i2 * c2 * 0.85);
        outc = float4(sc + G * (cover - sc), cover);
    } else {      // multiply
        float3 mul = (float3(1.0) - (float3(1.0) - i1) * c1 * 0.92) * (float3(1.0) - (float3(1.0) - i2) * c2 * 0.85);
        cover = max(cover, 1.0 - min(mul.r, min(mul.g, mul.b)));   // keeps G·(mul − 1 + a) ≥ 0
        outc = float4(G * (mul - float3(1.0) + cover), cover);
    }
    outc.rgb *= 1.0 + F.stills.w;   // 5.7f — the gate's DEBUG fault (L3)
    return outc * step(d, ext) * in.alpha;   // nothing beyond the study's bound; × the card's fade
}

fragment float4 mm_wash_f(MMLookOut in [[stage_in]], constant MMFrame &F [[buffer(0)]], constant MMLookU &U [[buffer(2)]],
                          texture2d<float> noise [[texture(0)]], texture2d<float> field [[texture(1)]]) {
    constexpr sampler ns(filter::linear, address::clamp_to_edge);
    float4 P0 = U.m0; float4 P1 = U.m1; float4 P2 = U.m2;
    float spread = P0.x; float warp = P0.y; float s = P0.z; float bleed = P0.w;
    float pooling = P1.x; float misreg = P1.y; float paper = P1.z;
    float scale = max(P2.y, 1.0);
    float ext = in.b.w;
    float2 q = in.p * (2.0 * ext);   // orb radii, y up
    float d = length(q);
    float rPt = 1.0 / (max(fwidth(in.p.x), 0.000001) * 2.0 * ext * scale);   // the orb's radius on screen, pt
    // live-48 level of detail (as Aura): under ~28 pt radius no bleed and no granulation, faded over 6 pt.
    float lod = P2.x > 0.5 ? 0.0 : (P2.w > 0.0 ? smoothstep(P2.w - 3.0, P2.w + 3.0, rPt) : 1.0);
    float3 A = in.a.rgb; float3 B = in.b.rgb; float3 C = in.c.rgb;
    float seed = in.a.w;

    float2 w = q * 0.62 + float2(seed * 13.1, seed * 7.7);
    float2 n = float2(mmStNV(noise.sample(ns, mmStUV(w, U))), mmStNV(noise.sample(ns, mmStUV(w * 1.15 + float2(5.2, 1.3), U)))) - float2(0.4);
    float2 qw = q + warp * n * 1.8;
    float ang = seed * 6.2831853;
    float2 dir = float2(cos(ang), sin(ang));
    float t = dot(qw, dir) * 0.5 * spread + 0.5;
    t += 0.3 * warp * sin(dot(qw, float2(-dir.y, dir.x)) * 1.9 + seed * 11.0);

    float3 pig = mix(mmStRamp(A, B, C, t), float3(1.0), 0.14);
    float e = 0.0; float gran = 0.0;
    if (lod > 0.0) {
        // (cos, sin) of the angle = q / |q| (the study's atan → cos / sin, without the trig)
        e = mmStNV(noise.sample(ns, mmStUV(q / max(d, 0.000001) * 2.2 + float2(seed * 9.0) + q * 0.8, U))) - 0.42;
        gran = mmStNoise(q * rPt * 0.55 + float2(seed * 40.0)) - 0.5;
    }
    float rr = 1.0 + bleed * lod * 0.11 * e;
    float dn = d / rr;
    float2 off = float2(0.75, -0.55) * misreg * 0.035;
    float3 cov = float3(mmStDisk(length(q + off) / rr, s), mmStDisk(dn, s), mmStDisk(length(q - off) / rr, s));
    float pq = (dn - 0.975) / max(0.035, s * 0.9);
    float pool = exp(-pq * pq) * pooling;
    float bloom = 0.88 + 0.3 * n.x;
    float dens = (0.6 * bloom + 0.5 * pool) * (1.0 - paper * 0.45 * gran * lod);
    float3 absorb = clamp((float3(1.0) - pig) * dens, 0.0, 1.0);
    float3 bg = U.m3.rgb;   // the dark-Map fallback of the shared ground (Wash draws on the light Map only)
    float3 G = mmLookGround(in.pos, F, field, bg);
    float3 mul = float3(1.0) - absorb * cov;   // the study's multiply, unchanged
    // full cover from the rim's mid-point in; the result over plain ground doesn't depend on the cover
    float cover = min(1.0, 2.0 * max(cov.r, max(cov.g, cov.b)));
    cover = max(cover, 1.0 - min(mul.r, min(mul.g, mul.b)));   // keeps G·(mul − 1 + a) ≥ 0
    return float4(G * (mul - float3(1.0) + cover) * (1.0 + F.stills.w), cover) * in.alpha;   // 5.7f — × the gate's DEBUG fault (L3). today: no bound step (the sprite is the extent); × the card's fade
}
