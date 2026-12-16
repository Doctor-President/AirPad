// AirPad · the Today blobs look — THE source (blob pilot, 2026-12-16).
//
// One WGSL file for two renderers:
//   - the app: `scripts/looks/gen_msl.sh` turns this file into `BlobsLook.generated.metal` with naga (version pinned in
//     the script) at build time; `BlobLookRenderer` draws it with Metal into Display P3 (cards as stills, the entry view
//     and the Mac's hovered card live);
//   - the Lab: Ops `design-refs/lab/looks/blobs/` holds a byte-identical copy that the Lab's WebGPU module runs.
// The dials and their slots are in `blobs.json` (same keys in the app, the Lab and the copy-values text). Nothing about
// the picture lives anywhere else: the lobes' layout, the entry's colour family, each lobe's blend mode, the dark glow and
// vignette, the light paper transfer and the fluted glass are all below.
//
// Ported from BlobField.metal + NodeGradientLayer (SwiftUI) as of a5dab256, which drew T's approved look (10-18 values,
// pixel-equal to live-27). Differences by construction: f32 everywhere (was half), the SwiftUI layers above the field
// (dark radial glow as overlay, vignette as multiply, light paper as plus-darker) are now maths in this pass.
//
// Coordinates: the fragment's position is in pixels, origin top-left, y down (Metal and WebGPU agree). `p` = points.

struct U { v: array<vec4<f32>, 16> };
@group(0) @binding(0) var<uniform> u: U;

struct VOut { @builtin(position) pos: vec4<f32> };

@vertex
fn blobs_vs(@builtin(vertex_index) vid: u32) -> VOut {
    // One full-screen triangle.
    let x = select(-1.0, 3.0, vid == 1u);
    let y = select(-1.0, 3.0, vid == 2u);
    var o: VOut;
    o.pos = vec4<f32>(x, y, 0.0, 1.0);
    return o;
}

// ---------------------------------------------------------------------------------------------------------------------
// helpers

fn hash21(p0: vec2<f32>) -> f32 {
    var p = fract(p0 * vec2<f32>(123.34, 345.45));
    p = p + dot(p, p + 34.345);
    return fract(p.x * p.y);
}

fn valueNoise(p: vec2<f32>) -> f32 {
    let i = floor(p);
    let f = fract(p);
    let w = f * f * (3.0 - 2.0 * f);
    let a = hash21(i);
    let b = hash21(i + vec2<f32>(1.0, 0.0));
    let c = hash21(i + vec2<f32>(0.0, 1.0));
    let d = hash21(i + vec2<f32>(1.0, 1.0));
    return mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

fn fbm2(p0: vec2<f32>) -> f32 {
    var p = p0;
    var v = 0.0;
    var amp = 0.5;
    var norm = 0.0;
    for (var i = 0; i < 2; i = i + 1) {
        v = v + amp * valueNoise(p);
        norm = norm + amp;
        p = p * 2.0;
        amp = amp * 0.5;
    }
    return v / norm;
}

// HSV → RGB, then quantised to 8 bits per channel exactly as the app's hex round trip did (Int(c × 255) / 255).
fn hsvQ(h: f32, s: f32, v: f32) -> vec3<f32> {
    let i = i32(floor(h * 6.0));
    let f = h * 6.0 - floor(h * 6.0);
    let p = v * (1.0 - s);
    let q = v * (1.0 - f * s);
    let t = v * (1.0 - (1.0 - f) * s);
    var c = vec3<f32>(v, p, q);
    switch (((i % 6) + 6) % 6) {
        case 0: { c = vec3<f32>(v, t, p); }
        case 1: { c = vec3<f32>(q, v, p); }
        case 2: { c = vec3<f32>(p, v, t); }
        case 3: { c = vec3<f32>(p, q, v); }
        case 4: { c = vec3<f32>(t, p, v); }
        default: { c = vec3<f32>(v, p, q); }
    }
    return floor(c * 255.0) / 255.0;
}

// The entry's colour family (T device-final 2026-09-14: three variants of ONE hue). slot 0…6, seed 0…1, spread 0…1.
fn familyColor(i: i32, slot: f32, seed: f32, spread: f32) -> vec3<f32> {
    var baseHue = slot / 7.0 + seed * 0.05;
    baseHue = baseHue - floor(baseHue);
    let fan = spread * 0.34;
    let d = f32(i) - 1.0;
    var h = baseHue + d * fan;
    h = h - floor(h);
    let s = 0.80 - 0.05 * f32(i % 2);
    let v = 0.94 - 0.05 * abs(d);
    return hsvQ(h, s, v);
}

fn lobeColor(i: i32, slot: f32, seed: f32, spread: f32) -> vec3<f32> {
    if (i < 3) { return familyColor(i, slot, seed, spread); }
    // The hero's 4th lobe: halfway between the outer two (no new hue).
    return 0.5 * (familyColor(0, slot, seed, spread) + familyColor(2, slot, seed, spread));
}

// Per-lobe blend modes (separable, on straight colour; b = what is beneath, s = this lobe).
// 0 normal · 1 screen · 2 add · 3 multiply · 4 overlay · 5 soft light (W3C) · 6 colour dodge · 7 difference
fn blendColor(b: vec3<f32>, s: vec3<f32>, m: f32) -> vec3<f32> {
    if (m < 0.5) { return s; }
    if (m < 1.5) { return b + s - b * s; }
    if (m < 2.5) { return min(b + s, vec3<f32>(1.0)); }
    if (m < 3.5) { return b * s; }
    if (m < 4.5) { return mix(2.0 * b * s, 1.0 - 2.0 * (1.0 - b) * (1.0 - s), step(vec3<f32>(0.5), b)); }
    if (m < 5.5) {
        let dB = select(sqrt(b), ((16.0 * b - 12.0) * b + 4.0) * b, b <= vec3<f32>(0.25));
        let lo = b - (1.0 - 2.0 * s) * b * (1.0 - b);
        let hi = b + (2.0 * s - 1.0) * (dB - b);
        return select(hi, lo, s <= vec3<f32>(0.5));
    }
    if (m < 6.5) { return min(vec3<f32>(1.0), b / max(1.0 - s, vec3<f32>(0.0015))); }
    return abs(b - s);
}

// ---------------------------------------------------------------------------------------------------------------------
// the uniforms, by name (slots in blobs.json › uniforms)

fn U_res() -> vec2<f32> { return u.v[0].xy; }
fn U_scale() -> f32 { return u.v[0].z; }
fn U_time() -> f32 { return u.v[0].w; }

// ---------------------------------------------------------------------------------------------------------------------
// one lobe: its centre, radius and coverage at `sp` (points)

struct Lobe { cov: f32, d: f32, r: f32 };

fn cardLobe(i: i32, sp: vec2<f32>, size: vec2<f32>, t: f32) -> Lobe {
    let circleScale = u.v[3].x;
    let blurScale = u.v[3].y;
    let spreadScale = u.v[3].z;
    let drift = u.v[3].w;
    let undulation = u.v[4].x;
    let warpScale = u.v[4].y;
    let anchor = u.v[4].zw;
    let centerY = u.v[5].x;
    let shape = u.v[1].y;
    let ph = u.v[2].z;
    let lobeSize = u.v[15][min(i, 3)];

    let fi = f32(i);
    let fx = (0.30 + 0.05 * fi) * drift;
    let fy = (0.25 + 0.05 * fi) * drift;
    var px = 1.3;
    var py = 0.9;
    if (i == 1) { px = 1.7; py = 1.1; }
    if (i == 2) { px = 2.1; py = 0.7; }
    let seed = ph + fi * 1.7;
    let blurW = 40.0 * blurScale;

    var radius = 0.5 * 180.0 * circleScale;
    var base = vec2<f32>((fi - 1.0) * 80.0 * spreadScale, centerY);
    var rest = size * anchor;
    if (shape > 1.5) {
        // distributed down a left column (the vertical card)
        let colW = size.x * u.v[8].x;
        radius = u.v[8].y * colW;
        let gap = u.v[8].z * size.y * (1.0 - u.v[9].x);
        base = vec2<f32>(u.v[8].w * colW - size.x * 0.5, (fi - 1.0) * gap);
        rest = size * 0.5;
    }
    radius = radius * lobeSize;
    let c = rest + base + vec2<f32>(sin(fx * t + ph * px), cos(fy * t + ph * py)) * 30.0;

    let rel = sp - c;
    var relW = rel;
    if (undulation > 0.0) {
        let q = rel / max(radius, 1.0);
        let freq = 1.0 / max(warpScale, 0.05);
        let ts = t * 0.20;
        let warp = vec2<f32>(fbm2(q * freq + vec2<f32>(seed + ts, seed)),
                             fbm2(q * freq + vec2<f32>(seed, seed - ts) + 19.3)) - 0.5;
        relW = rel + warp * (undulation * 0.40 * radius);
    }
    let d = length(relW);
    var o: Lobe;
    o.cov = 1.0 - smoothstep(radius - blurW, radius + blurW, d);
    o.d = d;
    o.r = radius;
    return o;
}

fn heroLobe(i: i32, sp: vec2<f32>, size: vec2<f32>, t: f32) -> Lobe {
    let circleScale = u.v[3].x;
    let blurScale = u.v[3].y;
    let spreadScale = u.v[3].z;
    let undulation = u.v[4].x;
    let centerY = u.v[5].x;
    let ph = u.v[2].z;
    let lobeSize = u.v[15][min(i, 3)];

    let fi = f32(i);
    let seed = ph + fi * 1.7;
    let baseSize = 180.0 * circleScale * lobeSize;
    var baseX = (fi - 1.0) * 80.0 * spreadScale;
    if (i == 3) { baseX = -30.0 * spreadScale; }
    let breathe = 0.20 + fi * 0.03;
    let buoy = 0.10 + fi * 0.02;
    let dfx = 0.30 + fi * 0.05;
    let dfy = 0.25 + fi * 0.05;
    let r0 = baseSize * (1.0 + 0.10 * sin(breathe * t + seed)) * 0.5;
    let dx = baseX + sin(dfx * t + seed * 1.3) * 30.0;
    let dy = cos(dfy * t + seed * 0.9) * 30.0 + sin(buoy * t + seed) * 45.0;
    let c = size * 0.5 + vec2<f32>(dx, dy + centerY);
    let rel = sp - c;
    let d = length(rel);
    let th = atan2(rel.y, rel.x);
    let deform = 0.14 * sin(2.0 * th + (0.15 + fi * 0.03) * t + seed)
               + 0.09 * sin(3.0 * th + (0.22 + fi * 0.03) * t + seed + 0.9)
               + 0.06 * sin(5.0 * th + (0.31 + fi * 0.03) * t + seed + 1.8);
    let br = r0 * (1.0 + undulation * deform);
    let blurW = 40.0 * blurScale;
    var o: Lobe;
    o.cov = 1.0 - smoothstep(br - blurW, br + blurW, d);
    o.d = d;
    o.r = r0;
    return o;
}

// The colour field alone (premultiplied, straight sRGB-encoded values): every lobe composited in order with its own
// blend mode, plus the dark bloom.
fn field(sp: vec2<f32>, size: vec2<f32>, t: f32) -> vec4<f32> {
    let count = i32(u.v[1].z);
    let shape = u.v[1].y;
    let slot = u.v[2].x;
    let seed = u.v[2].y;
    let spread = u.v[2].w;
    let bloom = select(0.0, u.v[5].y, u.v[1].x > 0.5);   // the bloom is dark only
    var acc = vec3<f32>(0.0);
    var accA = 0.0;
    var bl = vec3<f32>(0.0);
    var blA = 0.0;
    for (var i = 0; i < 4; i = i + 1) {
        if (i >= count) { break; }
        var L: Lobe;
        if (shape > 0.5 && shape < 1.5) { L = heroLobe(i, sp, size, t); } else { L = cardLobe(i, sp, size, t); }
        let col = lobeColor(i, slot, seed, spread);
        let a = L.cov * u.v[14][i];
        let mode = u.v[13][i];
        // AE-correct: the mode applies only where something lies beneath (fades to plain source by its coverage).
        var base = vec3<f32>(0.0);
        if (accA > 1e-4) { base = acc / accA; }
        let srcEff = mix(col, blendColor(base, col, mode), accA);
        acc = srcEff * a + acc * (1.0 - a);
        accA = a + accA * (1.0 - a);
        if (bloom > 0.0) {
            let glowOut = max(0.0, L.d - L.r);
            let halo = exp(-glowOut / max(1.0, L.r * 0.70));
            let amt = bloom * 0.75 * u.v[14][i] * halo;
            bl = bl + col * amt;
            blA = blA + amt;
        }
    }
    return vec4<f32>(clamp(acc + bl, vec3<f32>(0.0), vec3<f32>(1.0)), clamp(accA + blA, 0.0, 1.0));
}

// ---------------------------------------------------------------------------------------------------------------------
// the fluted glass (T's 10-07 bake): reeded glass over a void; the field is seen through slivers at the rib edges

fn glassField(sp: vec2<f32>, ribPos: vec2<f32>, size: vec2<f32>, t: f32, strength: f32) -> vec4<f32> {
    let W = max(u.v[9].y, 1.0);
    let ribs = max(u.v[9].z, 1.0);
    let refraction = u.v[9].w * strength;
    let tilt = u.v[11].xy * strength;
    let voidAmt = u.v[12].x * strength;
    let slit = u.v[12].y;
    let grain = u.v[12].z * strength;
    let x = ribPos.x / W;
    let tt = fract(x * ribs);
    let uu = tt - 0.5;
    let lens = uu / sqrt(1.0 - 3.6 * uu * uu) * 0.32;
    let o = lens * refraction / ribs * 3.0 * W;
    let edge = abs(2.0 * uu);
    let transmit = mix(1.0, pow(edge, slit), voidAmt);
    let cG = field(sp + vec2<f32>(o, 0.0) + tilt, size, t);
    var c = cG.rgb * transmit;
    var a = cG.a * transmit;
    let n = hash21(floor(ribPos * 3.0)) - 0.5;
    c = max(c + n * grain, vec3<f32>(0.0));
    c = clamp(c, vec3<f32>(0.0), vec3<f32>(1.0));
    a = clamp(max(a, max(c.r, max(c.g, c.b))), 0.0, 1.0);
    return vec4<f32>(c, a);
}

fn glassedField(p: vec2<f32>, size: vec2<f32>, t: f32) -> vec4<f32> {
    let mode = u.v[1].w;
    if (mode > 1.5) { return field(p + u.v[11].xy, size, t); }            // tilt only
    if (mode < 0.5) { return field(p, size, t); }                         // no glass
    let ribPos = select(p + u.v[11].zw, p, u.v[10].x > 0.5);             // ribs ride with the card, or the window
    let fadeStart = u.v[10].y;
    let fadeEnd = u.v[10].z;
    var fy = p.y / max(size.y, 1.0);
    if (u.v[10].w > 0.5) { fy = p.x / max(size.x, 1.0); }
    var k = 0.0;
    if (fadeStart < 0.999) { k = smoothstep(fadeStart, max(fadeEnd, fadeStart + 0.001), fy); }
    if (k >= 1.0) { return field(p, size, t); }
    return glassField(p, ribPos, size, t, 1.0 - k);
}

// ---------------------------------------------------------------------------------------------------------------------
// the picture: ground, field, then the dark glow + vignette, or the light paper transfer

fn overlayB(b: vec3<f32>, s: vec3<f32>) -> vec3<f32> {
    return mix(2.0 * b * s, 1.0 - 2.0 * (1.0 - b) * (1.0 - s), step(vec3<f32>(0.5), b));
}

fn srgbToLinear(c: vec3<f32>) -> vec3<f32> {
    return select(pow((c + 0.055) / 1.055, vec3<f32>(2.4)), c / 12.92, c <= vec3<f32>(0.04045));
}
fn linearToSrgb(c: vec3<f32>) -> vec3<f32> {
    let k = max(c, vec3<f32>(0.0));
    return select(1.055 * pow(k, vec3<f32>(1.0 / 2.4)) - 0.055, k * 12.92, k <= vec3<f32>(0.0031308));
}

fn picture(fragPx: vec2<f32>) -> vec3<f32> {
    let scale = max(U_scale(), 0.01);
    let p = fragPx / scale;
    let size = U_res() / scale;
    let t = U_time();
    let dark = u.v[1].x > 0.5;
    let ground = u.v[6].xyz;
    let f = glassedField(p, size, t);
    if (!dark) {
        // light: the bare field over the paper. 0 = source-over, 1 = plus-darker (Cucumber Water, the ruled light path)
        let s = f * u.v[7].z;
        if (u.v[6].w > 0.5) {
            return max(vec3<f32>(0.0), s.rgb + ground - vec3<f32>(s.a));
        }
        return s.rgb + ground * (1.0 - s.a);
    }
    var c = f.rgb + ground * (1.0 - f.a);
    // the dark radial glow: black → white @0.85 from glowStart → glowEnd × the width, composited as overlay
    let gs = u.v[5].w;
    if (gs > 0.0) {
        let r = length(p - size * 0.5);
        let r0 = size.x * u.v[7].x;
        let r1 = max(size.x * u.v[7].y, r0 + 0.001);
        let g = clamp((r - r0) / (r1 - r0), 0.0, 1.0);
        // SwiftUI interpolates the stops perceptually (OKLab: lightness L = g, so linear luminance g³) and alpha linearly
        // (1 → 0.85). Measured against the old field with the lobes off (blob pilot rig page 2): mean 1.1/255.
        let ga = (1.0 - 0.15 * g) * gs;
        let gc = linearToSrgb(vec3<f32>(g * g * g));
        c = c * (1.0 - ga) + overlayB(c, gc) * ga;
    }
    // vignette: clear → black @vignette from 0.20 → 0.70 × the width, multiplied
    let vig = u.v[5].z;
    if (vig > 0.0) {
        let r = length(p - size * 0.5);
        let g = clamp((r - size.x * 0.20) / (size.x * 0.50), 0.0, 1.0);
        let va = vig * g;
        c = c * (1.0 - va);
    }
    return clamp(c, vec3<f32>(0.0), vec3<f32>(1.0));
}

@fragment
fn blobs_fs(vin: VOut) -> @location(0) vec4<f32> {
    var c = picture(vin.pos.xy);
    if (u.v[12].w > 0.5) {
        // Display P3 out: the same colour, re-expressed (sRGB primaries → P3 primaries, same transfer curve)
        let l = srgbToLinear(c);
        let m = mat3x3<f32>(vec3<f32>(0.8224621, 0.0331941, 0.0170827),
                            vec3<f32>(0.1775380, 0.9668058, 0.0723974),
                            vec3<f32>(0.0, 0.0, 0.9105199));
        c = linearToSrgb(m * l);
    }
    return vec4<f32>(c, 1.0);
}
