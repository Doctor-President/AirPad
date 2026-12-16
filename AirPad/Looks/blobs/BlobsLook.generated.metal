// GENERATED — do not edit. Source: AirPad/Looks/blobs/blobs.wgsl, by scripts/looks/gen_msl.sh (naga 31.0.1,
// --metal-version 2.4; [[user(fake0)]] → [[buffer(0)]]; 21 helpers made static).
// wgsl-sha256: c4aad819206f559d90ce9a91bf1ced9105c73fefac2a497c68288dea6dd1be17
// language: metal2.4
#include <metal_stdlib>
#include <simd/simd.h>

using metal::uint;

struct type_2 {
    metal::float4 inner[16];
};
struct U {
    type_2 v;
};
struct VOut {
    metal::float4 pos;
};
struct Lobe {
    float cov;
    float d;
    float r;
};

static float hash21_(
    metal::float2 p0_
) {
    metal::float2 p = {};
    p = metal::fract(p0_ * metal::float2(123.34, 345.45));
    metal::float2 _e7 = p;
    metal::float2 _e8 = p;
    metal::float2 _e9 = p;
    p = _e7 + metal::float2(metal::dot(_e8, _e9 + metal::float2(34.345)));
    float _e17 = p.x;
    float _e19 = p.y;
    return metal::fract(_e17 * _e19);
}

static float valueNoise(
    metal::float2 p_1
) {
    metal::float2 i_6 = metal::floor(p_1);
    metal::float2 f = metal::fract(p_1);
    metal::float2 w = (f * f) * (metal::float2(3.0) - (2.0 * f));
    float _e10 = hash21_(i_6);
    float _e15 = hash21_(i_6 + metal::float2(1.0, 0.0));
    float _e20 = hash21_(i_6 + metal::float2(0.0, 1.0));
    float _e25 = hash21_(i_6 + metal::float2(1.0, 1.0));
    return metal::mix(metal::mix(_e10, _e15, w.x), metal::mix(_e20, _e25, w.x), w.y);
}

static float fbm2_(
    metal::float2 p0_1
) {
    metal::float2 p_2 = {};
    float v = 0.0;
    float amp = 0.5;
    float norm = 0.0;
    int i = 0;
    p_2 = p0_1;
    uint2 loop_bound = uint2(4294967295u);
    bool loop_init = true;
    while(true) {
        if (metal::all(loop_bound == uint2(0u))) { break; }
        loop_bound -= uint2(loop_bound.y == 0u, 1u);
        if (!loop_init) {
            int _e28 = i;
            i = as_type<int>(as_type<uint>(_e28) + as_type<uint>(1));
        }
        loop_init = false;
        int _e10 = i;
        if (_e10 < 2) {
        } else {
            break;
        }
        {
            float _e13 = v;
            float _e14 = amp;
            metal::float2 _e15 = p_2;
            float _e16 = valueNoise(_e15);
            v = _e13 + (_e14 * _e16);
            float _e19 = norm;
            float _e20 = amp;
            norm = _e19 + _e20;
            metal::float2 _e22 = p_2;
            p_2 = _e22 * 2.0;
            float _e25 = amp;
            amp = _e25 * 0.5;
        }
    }
    float _e31 = v;
    float _e32 = norm;
    return _e31 / _e32;
}

static int naga_f2i32(float value) {
    return static_cast<int>(metal::clamp(value, -2147483600.0, 2147483500.0));
}

static int naga_mod(int lhs, int rhs) {
    int divisor = metal::select(rhs, 1, (lhs == (-2147483647 - 1) & rhs == -1) | (rhs == 0));
    return lhs - (lhs / divisor) * divisor;
}

static metal::float3 hsvQ(
    float h,
    float s,
    float v_1
) {
    metal::float3 c_1 = {};
    int i_7 = naga_f2i32(metal::floor(h * 6.0));
    float f_1 = (h * 6.0) - metal::floor(h * 6.0);
    float p_4 = v_1 * (1.0 - s);
    float q = v_1 * (1.0 - (f_1 * s));
    float t_5 = v_1 * (1.0 - ((1.0 - f_1) * s));
    c_1 = metal::float3(v_1, p_4, q);
    switch(naga_mod(as_type<int>(as_type<uint>(naga_mod(i_7, 6)) + as_type<uint>(6)), 6)) {
        case 0: {
            c_1 = metal::float3(v_1, t_5, p_4);
            break;
        }
        case 1: {
            c_1 = metal::float3(q, v_1, p_4);
            break;
        }
        case 2: {
            c_1 = metal::float3(p_4, v_1, t_5);
            break;
        }
        case 3: {
            c_1 = metal::float3(p_4, q, v_1);
            break;
        }
        case 4: {
            c_1 = metal::float3(t_5, p_4, v_1);
            break;
        }
        default: {
            c_1 = metal::float3(v_1, p_4, q);
            break;
        }
    }
    metal::float3 _e40 = c_1;
    return metal::floor(_e40 * 255.0) / metal::float3(255.0);
}

static metal::float3 familyColor(
    int i_1,
    float slot,
    float seed,
    float spread
) {
    float baseHue = {};
    float h_1 = {};
    baseHue = (slot / 7.0) + (seed * 0.05);
    float _e10 = baseHue;
    float _e11 = baseHue;
    baseHue = _e10 - metal::floor(_e11);
    float fan = spread * 0.34;
    float d = static_cast<float>(i_1) - 1.0;
    float _e19 = baseHue;
    h_1 = _e19 + (d * fan);
    float _e23 = h_1;
    float _e24 = h_1;
    h_1 = _e23 - metal::floor(_e24);
    float s_3 = 0.8 - (0.05 * static_cast<float>(naga_mod(i_1, 2)));
    float v_2 = 0.94 - (0.05 * metal::abs(d));
    float _e39 = h_1;
    metal::float3 _e40 = hsvQ(_e39, s_3, v_2);
    return _e40;
}

static metal::float3 lobeColor(
    int i_2,
    float slot_1,
    float seed_1,
    float spread_1
) {
    if (i_2 < 3) {
        metal::float3 _e6 = familyColor(i_2, slot_1, seed_1, spread_1);
        return _e6;
    }
    metal::float3 _e8 = familyColor(0, slot_1, seed_1, spread_1);
    metal::float3 _e10 = familyColor(2, slot_1, seed_1, spread_1);
    return 0.5 * (_e8 + _e10);
}

static metal::float3 blendColor(
    metal::float3 b,
    metal::float3 s_1,
    float m
) {
    if (m < 0.5) {
        return s_1;
    }
    if (m < 1.5) {
        return (b + s_1) - (b * s_1);
    }
    if (m < 2.5) {
        return metal::min(b + s_1, metal::float3(1.0));
    }
    if (m < 3.5) {
        return b * s_1;
    }
    if (m < 4.5) {
        return metal::mix((2.0 * b) * s_1, metal::float3(1.0) - ((2.0 * (metal::float3(1.0) - b)) * (metal::float3(1.0) - s_1)), metal::step(metal::float3(0.5), b));
    }
    if (m < 5.5) {
        metal::float3 dB = metal::select(metal::sqrt(b), ((((16.0 * b) - metal::float3(12.0)) * b) + metal::float3(4.0)) * b, b <= metal::float3(0.25));
        metal::float3 lo = b - (((metal::float3(1.0) - (2.0 * s_1)) * b) * (metal::float3(1.0) - b));
        metal::float3 hi = b + (((2.0 * s_1) - metal::float3(1.0)) * (dB - b));
        return metal::select(hi, lo, s_1 <= metal::float3(0.5));
    }
    if (m < 6.5) {
        return metal::min(metal::float3(1.0), b / metal::max(metal::float3(1.0) - s_1, metal::float3(0.0015)));
    }
    return metal::abs(b - s_1);
}

static metal::float2 U_res(
    constant U& u
) {
    metal::float4 _e3 = u.v.inner[0];
    return _e3.xy;
}

static float U_scale(
    constant U& u
) {
    float _e4 = u.v.inner[0].z;
    return _e4;
}

static float U_time(
    constant U& u
) {
    float _e4 = u.v.inner[0].w;
    return _e4;
}

static Lobe cardLobe(
    int i_3,
    metal::float2 sp,
    metal::float2 size,
    float t,
    constant U& u
) {
    float px = 1.3;
    float py = 0.9;
    float radius = {};
    metal::float2 base = {};
    metal::float2 rest = {};
    metal::float2 relW = {};
    Lobe o_1 = {};
    float circleScale = u.v.inner[3].x;
    float blurScale = u.v.inner[3].y;
    float spreadScale = u.v.inner[3].z;
    float drift = u.v.inner[3].w;
    float undulation = u.v.inner[4].x;
    float warpScale = u.v.inner[4].y;
    metal::float4 _e37 = u.v.inner[4];
    metal::float2 anchor = _e37.zw;
    float centerY = u.v.inner[5].x;
    float shape = u.v.inner[1].y;
    float ph = u.v.inner[2].z;
    float lobeSize = u.v.inner[15][metal::min(i_3, 3)];
    float fi = static_cast<float>(i_3);
    float fx = (0.3 + (0.05 * fi)) * drift;
    float fy_1 = (0.25 + (0.05 * fi)) * drift;
    if (i_3 == 1) {
        px = 1.7;
        py = 1.1;
    }
    if (i_3 == 2) {
        px = 2.1;
        py = 0.7;
    }
    float seed_2 = ph + (fi * 1.7);
    float blurW = 40.0 * blurScale;
    radius = 90.0 * circleScale;
    base = metal::float2(((fi - 1.0) * 80.0) * spreadScale, centerY);
    rest = size * anchor;
    if (shape > 1.5) {
        float _e108 = u.v.inner[8].x;
        float colW = size.x * _e108;
        float _e114 = u.v.inner[8].y;
        radius = _e114 * colW;
        float _e120 = u.v.inner[8].z;
        float _e127 = u.v.inner[9].x;
        float gap = (_e120 * size.y) * (1.0 - _e127);
        float _e135 = u.v.inner[8].w;
        base = metal::float2((_e135 * colW) - (size.x * 0.5), (fi - 1.0) * gap);
        rest = size * 0.5;
    }
    float _e147 = radius;
    radius = _e147 * lobeSize;
    metal::float2 _e149 = rest;
    metal::float2 _e150 = base;
    float _e153 = px;
    float _e158 = py;
    metal::float2 c_6 = (_e149 + _e150) + (metal::float2(metal::sin((fx * t) + (ph * _e153)), metal::cos((fy_1 * t) + (ph * _e158))) * 30.0);
    metal::float2 rel = sp - c_6;
    relW = rel;
    if (undulation > 0.0) {
        float _e170 = radius;
        metal::float2 q_1 = rel / metal::float2(metal::max(_e170, 1.0));
        float freq = 1.0 / metal::max(warpScale, 0.05);
        float ts = t * 0.2;
        float _e185 = fbm2_((q_1 * freq) + metal::float2(seed_2 + ts, seed_2));
        float _e193 = fbm2_(((q_1 * freq) + metal::float2(seed_2, seed_2 - ts)) + metal::float2(19.3));
        metal::float2 warp = metal::float2(_e185, _e193) - metal::float2(0.5);
        float _e200 = radius;
        relW = rel + (warp * ((undulation * 0.4) * _e200));
    }
    metal::float2 _e204 = relW;
    float d_1 = metal::length(_e204);
    float _e208 = radius;
    float _e210 = radius;
    o_1.cov = 1.0 - metal::smoothstep(_e208 - blurW, _e210 + blurW, d_1);
    o_1.d = d_1;
    float _e217 = radius;
    o_1.r = _e217;
    Lobe _e218 = o_1;
    return _e218;
}

static Lobe heroLobe(
    int i_4,
    metal::float2 sp_1,
    metal::float2 size_1,
    float t_1,
    constant U& u
) {
    float baseX = {};
    Lobe o_2 = {};
    float circleScale_1 = u.v.inner[3].x;
    float blurScale_1 = u.v.inner[3].y;
    float spreadScale_1 = u.v.inner[3].z;
    float undulation_1 = u.v.inner[4].x;
    float centerY_1 = u.v.inner[5].x;
    float ph_1 = u.v.inner[2].z;
    float lobeSize_1 = u.v.inner[15][metal::min(i_4, 3)];
    float fi_1 = static_cast<float>(i_4);
    float seed_3 = ph_1 + (fi_1 * 1.7);
    float baseSize = (180.0 * circleScale_1) * lobeSize_1;
    baseX = ((fi_1 - 1.0) * 80.0) * spreadScale_1;
    if (i_4 == 3) {
        baseX = -30.0 * spreadScale_1;
    }
    float breathe = 0.2 + (fi_1 * 0.03);
    float buoy = 0.1 + (fi_1 * 0.02);
    float dfx = 0.3 + (fi_1 * 0.05);
    float dfy = 0.25 + (fi_1 * 0.05);
    float r0_ = (baseSize * (1.0 + (0.1 * metal::sin((breathe * t_1) + seed_3)))) * 0.5;
    float _e84 = baseX;
    float dx = _e84 + (metal::sin((dfx * t_1) + (seed_3 * 1.3)) * 30.0);
    float dy = (metal::cos((dfy * t_1) + (seed_3 * 0.9)) * 30.0) + (metal::sin((buoy * t_1) + seed_3) * 45.0);
    metal::float2 c_7 = (size_1 * 0.5) + metal::float2(dx, dy + centerY_1);
    metal::float2 rel_1 = sp_1 - c_7;
    float d_2 = metal::length(rel_1);
    float th = metal::atan2(rel_1.y, rel_1.x);
    float deform = ((0.14 * metal::sin(((2.0 * th) + ((0.15 + (fi_1 * 0.03)) * t_1)) + seed_3)) + (0.09 * metal::sin((((3.0 * th) + ((0.22 + (fi_1 * 0.03)) * t_1)) + seed_3) + 0.9))) + (0.06 * metal::sin((((5.0 * th) + ((0.31 + (fi_1 * 0.03)) * t_1)) + seed_3) + 1.8));
    float br = r0_ * (1.0 + (undulation_1 * deform));
    float blurW_1 = 40.0 * blurScale_1;
    o_2.cov = 1.0 - metal::smoothstep(br - blurW_1, br + blurW_1, d_2);
    o_2.d = d_2;
    o_2.r = r0_;
    Lobe _e173 = o_2;
    return _e173;
}

static metal::float4 field(
    metal::float2 sp_2,
    metal::float2 size_2,
    float t_2,
    constant U& u
) {
    metal::float3 acc = metal::float3(0.0);
    float accA = 0.0;
    metal::float3 bl = metal::float3(0.0);
    float blA = 0.0;
    int i_5 = 0;
    Lobe L = {};
    bool local = {};
    metal::float3 base_1 = {};
    float _e7 = u.v.inner[1].z;
    int count = naga_f2i32(_e7);
    float shape_1 = u.v.inner[1].y;
    float slot_2 = u.v.inner[2].x;
    float seed_4 = u.v.inner[2].y;
    float spread_2 = u.v.inner[2].w;
    float _e33 = u.v.inner[5].y;
    float _e38 = u.v.inner[1].x;
    float bloom = (_e38 > 0.5) ? _e33 : 0.0;
    uint2 loop_bound_1 = uint2(4294967295u);
    bool loop_init_1 = true;
    while(true) {
        if (metal::all(loop_bound_1 == uint2(0u))) { break; }
        loop_bound_1 -= uint2(loop_bound_1.y == 0u, 1u);
        if (!loop_init_1) {
            int _e149 = i_5;
            i_5 = as_type<int>(as_type<uint>(_e149) + as_type<uint>(1));
        }
        loop_init_1 = false;
        int _e55 = i_5;
        if (_e55 < 4) {
        } else {
            break;
        }
        {
            int _e58 = i_5;
            if (_e58 >= count) {
                break;
            }
            L = Lobe {};
            if (shape_1 > 0.5) {
                local = shape_1 < 1.5;
            } else {
                local = false;
            }
            bool _e69 = local;
            if (_e69) {
                int _e70 = i_5;
                Lobe _e71 = heroLobe(_e70, sp_2, size_2, t_2, u);
                L = _e71;
            } else {
                int _e72 = i_5;
                Lobe _e73 = cardLobe(_e72, sp_2, size_2, t_2, u);
                L = _e73;
            }
            int _e74 = i_5;
            metal::float3 _e75 = lobeColor(_e74, slot_2, seed_4, spread_2);
            float _e77 = L.cov;
            int _e81 = i_5;
            float _e83 = u.v.inner[14][_e81];
            float a_1 = _e77 * _e83;
            int _e88 = i_5;
            float mode = u.v.inner[13][_e88];
            base_1 = metal::float3(0.0);
            float _e94 = accA;
            if (_e94 > 0.0001) {
                metal::float3 _e97 = acc;
                float _e98 = accA;
                base_1 = _e97 / metal::float3(_e98);
            }
            metal::float3 _e101 = base_1;
            metal::float3 _e102 = blendColor(_e101, _e75, mode);
            float _e103 = accA;
            metal::float3 srcEff = metal::mix(_e75, _e102, _e103);
            metal::float3 _e106 = acc;
            acc = (srcEff * a_1) + (_e106 * (1.0 - a_1));
            float _e111 = accA;
            accA = a_1 + (_e111 * (1.0 - a_1));
            if (bloom > 0.0) {
                float _e119 = L.d;
                float _e121 = L.r;
                float glowOut = metal::max(0.0, _e119 - _e121);
                float _e127 = L.r;
                float halo = metal::exp(-(glowOut) / metal::max(1.0, _e127 * 0.7));
                int _e139 = i_5;
                float _e141 = u.v.inner[14][_e139];
                float amt = ((bloom * 0.75) * _e141) * halo;
                metal::float3 _e144 = bl;
                bl = _e144 + (_e75 * amt);
                float _e147 = blA;
                blA = _e147 + amt;
            }
        }
    }
    metal::float3 _e152 = acc;
    metal::float3 _e153 = bl;
    float _e160 = accA;
    float _e161 = blA;
    return metal::float4(metal::clamp(_e152 + _e153, metal::float3(0.0), metal::float3(1.0)), metal::clamp(_e160 + _e161, 0.0, 1.0));
}

static metal::float4 glassField(
    metal::float2 sp_3,
    metal::float2 ribPos,
    metal::float2 size_3,
    float t_3,
    float strength,
    constant U& u
) {
    metal::float3 c_2 = {};
    float a = {};
    float _e9 = u.v.inner[9].y;
    float W = metal::max(_e9, 1.0);
    float _e16 = u.v.inner[9].z;
    float ribs = metal::max(_e16, 1.0);
    float _e23 = u.v.inner[9].w;
    float refraction = _e23 * strength;
    metal::float4 _e28 = u.v.inner[11];
    metal::float2 tilt = _e28.xy * strength;
    float _e35 = u.v.inner[12].x;
    float voidAmt = _e35 * strength;
    float slit = u.v.inner[12].y;
    float _e46 = u.v.inner[12].z;
    float grain = _e46 * strength;
    float x = ribPos.x / W;
    float tt = metal::fract(x * ribs);
    float uu = tt - 0.5;
    float lens = (uu / metal::sqrt(1.0 - ((3.6 * uu) * uu))) * 0.32;
    float o_3 = (((lens * refraction) / ribs) * 3.0) * W;
    float edge = metal::abs(2.0 * uu);
    float transmit = metal::mix(1.0, metal::pow(edge, slit), voidAmt);
    metal::float4 _e78 = field((sp_3 + metal::float2(o_3, 0.0)) + tilt, size_3, t_3, u);
    c_2 = _e78.xyz * transmit;
    a = _e78.w * transmit;
    float _e88 = hash21_(metal::floor(ribPos * 3.0));
    float n = _e88 - 0.5;
    metal::float3 _e91 = c_2;
    c_2 = metal::max(_e91 + metal::float3(n * grain), metal::float3(0.0));
    metal::float3 _e98 = c_2;
    c_2 = metal::clamp(_e98, metal::float3(0.0), metal::float3(1.0));
    float _e104 = a;
    float _e106 = c_2.x;
    float _e108 = c_2.y;
    float _e110 = c_2.z;
    a = metal::clamp(metal::max(_e104, metal::max(_e106, metal::max(_e108, _e110))), 0.0, 1.0);
    metal::float3 _e117 = c_2;
    float _e118 = a;
    return metal::float4(_e117, _e118);
}

static metal::float4 glassedField(
    metal::float2 p_3,
    metal::float2 size_4,
    float t_4,
    constant U& u
) {
    float fy = {};
    float k = 0.0;
    float mode_1 = u.v.inner[1].w;
    if (mode_1 > 1.5) {
        metal::float4 _e13 = u.v.inner[11];
        metal::float4 _e16 = field(p_3 + _e13.xy, size_4, t_4, u);
        return _e16;
    }
    if (mode_1 < 0.5) {
        metal::float4 _e19 = field(p_3, size_4, t_4, u);
        return _e19;
    }
    metal::float4 _e23 = u.v.inner[11];
    float _e30 = u.v.inner[10].x;
    metal::float2 ribPos_1 = (_e30 > 0.5) ? p_3 : (p_3 + _e23.zw);
    float fadeStart = u.v.inner[10].y;
    float fadeEnd = u.v.inner[10].z;
    fy = p_3.y / metal::max(size_4.y, 1.0);
    float _e54 = u.v.inner[10].w;
    if (_e54 > 0.5) {
        fy = p_3.x / metal::max(size_4.x, 1.0);
    }
    if (fadeStart < 0.999) {
        float _e69 = fy;
        k = metal::smoothstep(fadeStart, metal::max(fadeEnd, fadeStart + 0.001), _e69);
    }
    float _e71 = k;
    if (_e71 >= 1.0) {
        metal::float4 _e74 = field(p_3, size_4, t_4, u);
        return _e74;
    }
    float _e75 = k;
    metal::float4 _e78 = glassField(p_3, ribPos_1, size_4, t_4, 1.0 - _e75, u);
    return _e78;
}

static metal::float3 overlayB(
    metal::float3 b_1,
    metal::float3 s_2
) {
    return metal::mix((2.0 * b_1) * s_2, metal::float3(1.0) - ((2.0 * (metal::float3(1.0) - b_1)) * (metal::float3(1.0) - s_2)), metal::step(metal::float3(0.5), b_1));
}

static metal::float3 srgbToLinear(
    metal::float3 c_3
) {
    return metal::select(metal::pow((c_3 + metal::float3(0.055)) / metal::float3(1.055), metal::float3(2.4)), c_3 / metal::float3(12.92), c_3 <= metal::float3(0.04045));
}

static metal::float3 linearToSrgb(
    metal::float3 c_4
) {
    metal::float3 k_1 = metal::max(c_4, metal::float3(0.0));
    return metal::select((1.055 * metal::pow(k_1, metal::float3(0.41666666))) - metal::float3(0.055), k_1 * 12.92, k_1 <= metal::float3(0.0031308));
}

static metal::float3 picture(
    metal::float2 fragPx,
    constant U& u
) {
    metal::float3 c_5 = {};
    float _e1 = U_scale(u);
    float scale = metal::max(_e1, 0.01);
    metal::float2 p_5 = fragPx / metal::float2(scale);
    metal::float2 _e6 = U_res(u);
    metal::float2 size_5 = _e6 / metal::float2(scale);
    float _e9 = U_time(u);
    float _e14 = u.v.inner[1].x;
    bool dark = _e14 > 0.5;
    metal::float4 _e20 = u.v.inner[6];
    metal::float3 ground = _e20.xyz;
    metal::float4 _e22 = glassedField(p_5, size_5, _e9, u);
    if (!(dark)) {
        float _e28 = u.v.inner[7].z;
        metal::float4 s_4 = _e22 * _e28;
        float _e34 = u.v.inner[6].w;
        if (_e34 > 0.5) {
            return metal::max(metal::float3(0.0), (s_4.xyz + ground) - metal::float3(s_4.w));
        }
        return s_4.xyz + (ground * (1.0 - s_4.w));
    }
    c_5 = _e22.xyz + (ground * (1.0 - _e22.w));
    float gs = u.v.inner[5].w;
    if (gs > 0.0) {
        float r = metal::length(p_5 - (size_5 * 0.5));
        float _e74 = u.v.inner[7].x;
        float r0_1 = size_5.x * _e74;
        float _e81 = u.v.inner[7].y;
        float r1_ = metal::max(size_5.x * _e81, r0_1 + 0.001);
        float g = metal::clamp((r - r0_1) / (r1_ - r0_1), 0.0, 1.0);
        float ga = (1.0 - (0.15 * g)) * gs;
        metal::float3 _e100 = linearToSrgb(metal::float3((g * g) * g));
        metal::float3 _e101 = c_5;
        metal::float3 _e105 = c_5;
        metal::float3 _e106 = overlayB(_e105, _e100);
        c_5 = (_e101 * (1.0 - ga)) + (_e106 * ga);
    }
    float vig = u.v.inner[5].z;
    if (vig > 0.0) {
        float r_1 = metal::length(p_5 - (size_5 * 0.5));
        float g_1 = metal::clamp((r_1 - (size_5.x * 0.2)) / (size_5.x * 0.5), 0.0, 1.0);
        float va = vig * g_1;
        metal::float3 _e132 = c_5;
        c_5 = _e132 * (1.0 - va);
    }
    metal::float3 _e136 = c_5;
    return metal::clamp(_e136, metal::float3(0.0), metal::float3(1.0));
}

struct blobs_vsInput {
};
struct blobs_vsOutput {
    metal::float4 pos [[position]];
};
vertex blobs_vsOutput blobs_vs(
  uint vid [[vertex_id]]
) {
    VOut o = {};
    float x_1 = (vid == 1u) ? 3.0 : -1.0;
    float y = (vid == 2u) ? 3.0 : -1.0;
    o.pos = metal::float4(x_1, y, 0.0, 1.0);
    VOut _e16 = o;
    const auto _tmp = _e16;
    return blobs_vsOutput { _tmp.pos };
}


struct blobs_fsInput {
};
struct blobs_fsOutput {
    metal::float4 member_1 [[color(0)]];
};
fragment blobs_fsOutput blobs_fs(
  metal::float4 pos [[position]]
, constant U& u [[buffer(0)]]
) {
    const VOut vin = { pos };
    metal::float3 c = {};
    metal::float3 _e3 = picture(vin.pos.xy, u);
    c = _e3;
    float _e9 = u.v.inner[12].w;
    if (_e9 > 0.5) {
        metal::float3 _e12 = c;
        metal::float3 _e13 = srgbToLinear(_e12);
        metal::float3x3 m_1 = metal::float3x3(metal::float3(0.8224621, 0.0331941, 0.0170827), metal::float3(0.177538, 0.9668058, 0.0723974), metal::float3(0.0, 0.0, 0.9105199));
        metal::float3 _e28 = linearToSrgb(m_1 * _e13);
        c = _e28;
    }
    metal::float3 _e29 = c;
    return blobs_fsOutput { metal::float4(_e29, 1.0) };
}
