// Good Flow 1 · the uniforms shared by GoodFlow.metal and Swift (through GoodFlow-Bridging-Header.h).
// Carried from the Good Flow spike (ws-good-flow-spike 235688a0, GFShared.h): one field per bench uniform the Flow path
// reads (`u` prefix dropped), simd types so C and MSL agree on layout. The Map's structs stay in the spike: the Map gets
// Good Flow with the Metal port (decisions 11-28).
#ifndef GoodFlowShared_h
#define GoodFlowShared_h

#include <simd/simd.h>

typedef struct {
    // slot geometry (pixels)
    simd_float2 res;        // the slot's size in pixels
    simd_float2 org;        // the slot's top-left corner in the render target (Metal, y down)
    simd_float2 ctr;        // the field's centre offset from the slot's centre (GL convention, y up, pixels)
    simd_float2 fade;
    simd_float2 fadeV;
    simd_float2 tankH;
    simd_float2 grid;       // always (1, 1)
    simd_float3 back;       // the page the foot fades into (linear)
    simd_float3 surf;       // the slot's surface (linear)
    float zoom, maskR, maskR2, rot;
    float glassAmt, medium, tdrift, flute, pt, fadeB, lens;
    float time, liveT;
    // entry (the eight signals + the derived rotation above)
    float hue, mass, parts, conn, tempo, amp, patina, seed;
    // look dials the Flow path reads
    float soft, rim, fringe, spread, grain, light, power, size, lsoft, bodyl, gmix, contrast, sat;
    float stir, detail, stretch, lines, lineop, fsoft, flow;
    // ints
    int slot, mask, tank, glass, theme, shape, ground, look, fall, lblend, live, sheet;
    int grainOn;            // 1 = the bench's final grain term
    int flat;               // 1 = the flat control (writes pow(surf, 1/2.2), no shader work)
    // The two-pass variants (B, BD75, BD50). One pass (A) leaves fwScale 1, r1 unused.
    float fwScale;
    simd_float4 r1;         // pass-1 picture: (x0, y1, s, 0) in the slot's y-up pixels, and its scale
    simd_float2 r1Size;     // pass-1 picture size in texels
    // The POOL TABLE (spike round 2, outcome 5): the six pools' (centre-x, centre-y, radius) hash values, worked out on
    // the CPU (GoodFlowPools), so every GPU draws the same entry the same way. The spike's in-shader hash is not carried.
    simd_float4 pool[6];
    // Good Flow 1, outcome 5: the dark ground's tint. paperT = mix(paper0, the bench's paper, tint): tint 1 = the bench
    // (the spike's DeepFix paper), tint 0 = paper0, worked out on the CPU so the band's ground equals AirPad's page.
    simd_float3 paper0;
    float tint;
    // Good Flow 1, outcome 4: frame-fit (design-refs/good-flow-1/frame-fit.md, "lay out"). lay[i].xy moves pool i's
    // centre in field space (CPU, GoodFlowFrameFit); fitOn 0 skips the add, so dial 0 is today's arithmetic exactly.
    simd_float4 lay[6];
    int fitOn;
} GFUniforms;

#endif
