#include <metal_stdlib>
using namespace metal;

struct PackedStar {
    packed_float3 eqPos;
    float mag;
    float bv;
};

struct SkyUniforms {
    float3x3 eqToEnu;
    float3 camFwd;
    float3 camRight;
    float3 camUp;
    float scale;
    float width;
    float height;
    float dpr;
    float fovDeg;
    float minZ;
};

struct VertexOut {
    float4 position [[position]];
    float pointSize [[point_size]];
    float3 color;
    float alpha;
};

static inline float3 bvToRgb(float bv) {
    float t = clamp(bv, -0.4, 2.0);
    if (t < 0.0) { float u = (t + 0.4) / 0.4; return float3(0.62 + 0.38 * u, 0.74 + 0.26 * u, 1.0); }
    if (t < 0.4) { float u = t / 0.4; return float3(0.92 + 0.08 * u, 0.95 + 0.04 * u, 1.0 - 0.08 * u); }
    if (t < 1.0) { float u = (t - 0.4) / 0.6; return float3(1.0, 0.99 - 0.16 * u, 0.92 - 0.34 * u); }
    float u = min(1.0, t - 1.0);
    return float3(1.0, 0.83 - 0.28 * u, 0.58 - 0.28 * u);
}

vertex VertexOut starVertex(uint vid [[vertex_id]], constant PackedStar* stars [[buffer(0)]], constant SkyUniforms& u [[buffer(1)]]) {
    VertexOut out;
    PackedStar st = stars[vid];
    float magLimit = clamp(6.0 + (85.0 - u.fovDeg) * 0.085, 5.5, 12.5);
    if (st.mag > magLimit) { out.position = float4(2,2,2,1); out.pointSize = 0; out.color = 0; out.alpha = 0; return out; }
    float3 enu = u.eqToEnu * float3(st.eqPos);
    if (enu.z < u.minZ) { out.position = float4(2,2,2,1); out.pointSize = 0; out.color = 0; out.alpha = 0; return out; }
    float cz = dot(enu, u.camFwd);
    if (cz < -0.35) { out.position = float4(2,2,2,1); out.pointSize = 0; out.color = 0; out.alpha = 0; return out; }
    float k = 2.0 / (1.0 + cz);
    float sx = u.width * 0.5 + dot(enu, u.camRight) * k * u.scale;
    float sy = u.height * 0.5 - dot(enu, u.camUp) * k * u.scale;
    out.position = float4((sx / u.width) * 2.0 - 1.0, 1.0 - (sy / u.height) * 2.0, 0.0, 1.0);
    float fade = smoothstep(magLimit, magLimit - 1.6, st.mag);
    float gDim = enu.z < 0.0 ? 0.22 : 1.0;
    out.pointSize = clamp((3.4 - st.mag * 0.30) * u.dpr, 1.1 * u.dpr, 8.5 * u.dpr);
    out.color = bvToRgb(st.bv);
    out.alpha = clamp((1.08 - st.mag * 0.085) * fade * gDim, 0.07, 1.0);
    return out;
}

fragment float4 starFragment(VertexOut in [[stage_in]], float2 pt [[point_coord]]) {
    float2 d = pt - float2(0.5);
    float r2 = dot(d, d);
    if (r2 > 0.25) discard_fragment();
    float core = exp(-r2 * 14.0);
    float halo = smoothstep(0.25, 0.0, r2) * 0.42;
    return float4(in.color * (0.85 + core * 0.45), (core + halo) * in.alpha);
}
