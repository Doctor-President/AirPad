// 2d · stage 2 · 2.3–2.4 — the new Map (MapMetal.swift): one render pass, the ground (a full-screen triangle with today's
// dot lattice, warp mode 0: no wells yet), the orbs (one instanced quad each, placed from the MODEL's per-orb outputs:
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
};

struct MMOrb {
    float4 p0;       // place x, y (world), base radius (pt), drawn scale
    float4 fill;     // straight rgba (a = the meta orb's 0.55)
    float4 p2;       // alpha (the card's fade), defocus, title fade, slot
    float4 stroke;   // straight rgba (dark: white 0.12 / meta purple 0.7; light: alpha 0)
    float4 p4;       // stroke width (uv of the diameter), 0, 0, 0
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

// MARK: ground — BackgroundGridNode's dot lattice, mode 0 (no warp): three nested levels at ratio 5.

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
};
vertex MMOrbOut mm_orb_v(uint vid [[vertex_id]], uint iid [[instance_id]], constant MMFrame &F [[buffer(0)]],
                         const device MMOrb *orbs [[buffer(1)]]) {
    MMOrb o = orbs[iid];
    float r = o.p0.z * o.p0.w / max(F.cam.x, 0.0001);                // on-screen radius (pt)
    float2 c = toView(o.p0.xy, F);
    float2 corner = kCorner[vid];
    MMOrbOut out;
    out.pos = (o.p2.x > 0.0) ? toClip(c + float2(corner.x, -corner.y) * r, F) : float4(-2.0, -2.0, 0.0, 1.0);
    out.p = corner * 0.5;
    out.aa = clamp(1.0 / max(2.0 * r, 0.5), 0.0003, 0.06);
    out.fill = o.fill; out.stroke = o.stroke; out.sw = o.p4.x; out.defocus = o.p2.y; out.alpha = o.p2.x;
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

fragment float4 mm_orb_f(MMOrbOut in [[stage_in]], constant MMFrame &F [[buffer(0)]]) {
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
        hsv.y = clamp(hsv.y * F.lt0.y, 0.0, 1.0);
        hsv.z = mix(hsv.z, 1.0, F.lt0.z);
        float3 col = hsv2rgb(hsv);
        col = palette(col, F.lt1.xyz);
        col = mix(col, F.lt2.rgb, clamp(F.lt0.w * D, 0.0, 1.0));
        fillRGB = clamp(col, 0.0, 1.0);
    } else {
        // DARK: sat / val → the focus band → sphere shade, rim, specular, inner glow (baked off) → T's AE inner glow.
        float3 hsv = rgb2hsv(fillRGB);
        hsv.y = clamp(hsv.y * F.dk0.x, 0.0, 1.0);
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
    return float4(outRGB, outA) * F.cam.z * in.alpha;                  // × the orb opacity (light 0.6) × the card's fade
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
    out.ink = g.ink;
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
