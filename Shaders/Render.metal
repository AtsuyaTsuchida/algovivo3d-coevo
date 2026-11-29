#include <metal_stdlib>
#include "Types.h"
using namespace metal;

// The same five passes as the WebGL renderer of algovivo3d (src/render/Renderer.js):
// ground grid, projected shadow, muscle ribbons, translucent body, surface wireframe.

// ---------------------------------------------------------------- body

struct BodyOut {
    float4 position [[position]];
    float3 normal;
    float3 world;
};

vertex BodyOut body_vs(uint vid [[vertex_id]],
                       const device packed_float3 *pos [[buffer(0)]],
                       const device packed_float3 *nrm [[buffer(1)]],
                       constant Uniforms &u [[buffer(2)]]) {
    BodyOut o;
    float3 p = pos[vid];
    o.position = u.viewProj * float4(p, 1.0);
    o.normal = nrm[vid];
    o.world = p;
    return o;
}

fragment float4 body_fs(BodyOut in [[stage_in]], bool front [[front_facing]],
                        constant Uniforms &u [[buffer(0)]]) {
    float3 n = normalize(in.normal);
    if (!front) n = -n;
    float3 v = normalize(u.eye - in.world);
    float3 h = normalize(u.lightDir + v);
    float diff = max(dot(n, u.lightDir), 0.0);
    float amb = 0.42 + 0.22 * n.y;
    float spec = pow(max(dot(n, h), 0.0), 48.0) * 0.4;
    float rim = pow(1.0 - max(dot(n, v), 0.0), 3.0) * 0.4;
    float3 c = u.color.rgb * (amb + 0.7 * diff) + spec + rim * float3(0.45, 0.6, 0.95);
    return float4(c, u.color.a);
}

// ---------------------------------------------------------------- muscles

struct MuscleOut {
    float4 position [[position]];
    float act;
};

vertex MuscleOut muscle_vs(uint vid [[vertex_id]],
                           const device packed_float3 *pos [[buffer(0)]],
                           const device float *act [[buffer(1)]],
                           constant Uniforms &u [[buffer(2)]]) {
    MuscleOut o;
    o.position = u.viewProj * float4(float3(pos[vid]), 1.0);
    o.act = act[vid];
    return o;
}

fragment float4 muscle_fs(MuscleOut in [[stage_in]]) {
    // relaxed muscles are pale, contracted muscles glow red
    float3 relaxed = float3(0.58, 0.42, 0.48);
    float3 tense = float3(1.0, 0.22, 0.28);
    return float4(mix(relaxed, tense, clamp(in.act, 0.0, 1.0)), 1.0);
}

// ---------------------------------------------------------------- ground

struct FloorOut {
    float4 position [[position]];
    float2 xz;
};

vertex FloorOut floor_vs(uint vid [[vertex_id]], constant Uniforms &u [[buffer(0)]]) {
    const float2 quad[6] = { {-1, -1}, {1, -1}, {1, 1}, {-1, -1}, {1, 1}, {-1, 1} };
    FloorOut o;
    o.xz = quad[vid] * u.extent;
    o.position = u.viewProj * float4(o.xz.x, 0.0, o.xz.y, 1.0);
    return o;
}

static float grid(float2 p, float step, float width) {
    float2 g = abs(fract(p / step - 0.5) - 0.5) * step;
    float2 d = fwidth(p) * width;
    float2 l = smoothstep(d, float2(0.0), g);
    return max(l.x, l.y);
}

fragment float4 floor_fs(FloorOut in [[stage_in]], constant Uniforms &u [[buffer(0)]]) {
    float fine = grid(in.xz, 0.25, 1.0) * 0.35;
    float coarse = grid(in.xz, 1.0, 1.2) * 0.6;
    float3 base = float3(0.13, 0.14, 0.17);
    float3 line = float3(0.33, 0.36, 0.44);
    float3 c = mix(base, line, max(fine, coarse));
    float fade = smoothstep(14.0, 3.0, length(in.xz - u.eye.xz));
    return float4(mix(u.background, c, fade), 1.0);
}

// ---------------------------------------------------------------- shadow and lines

vertex float4 shadow_vs(uint vid [[vertex_id]],
                        const device packed_float3 *pos [[buffer(0)]],
                        constant Uniforms &u [[buffer(2)]]) {
    // project onto the ground plane along the light direction
    float3 a = pos[vid];
    float3 p = a - u.lightDir * (a.y / u.lightDir.y);
    return u.viewProj * float4(p.x, 0.002, p.z, 1.0);
}

fragment float4 shadow_fs(constant Uniforms &u [[buffer(0)]]) {
    return float4(0.0, 0.0, 0.0, u.alpha);
}

vertex float4 flat_vs(uint vid [[vertex_id]],
                      const device packed_float3 *pos [[buffer(0)]],
                      constant Uniforms &u [[buffer(2)]]) {
    return u.viewProj * float4(float3(pos[vid]), 1.0);
}

fragment float4 flat_fs(constant Uniforms &u [[buffer(0)]]) {
    return u.color;
}
