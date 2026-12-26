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
    float isBright;
};

static inline float3 bvToRgb(float bv) {
    float t = clamp(bv, -0.4, 2.0);
    if (t < 0.0) { float u = (t + 0.4) / 0.4; return float3(0.60 + 0.36 * u, 0.76 + 0.22 * u, 1.0); }
    if (t < 0.4) { float u = t / 0.4; return float3(0.94 + 0.06 * u, 0.96 + 0.03 * u, 1.0 - 0.06 * u); }
    if (t < 1.0) { float u = (t - 0.4) / 0.6; return float3(1.0, 0.96 - 0.14 * u, 0.90 - 0.30 * u); }
    float u = min(1.0, t - 1.0);
    return float3(1.0, 0.82 - 0.28 * u, 0.60 - 0.32 * u);
}

vertex VertexOut starVertex(uint vid [[vertex_id]], constant PackedStar* stars [[buffer(0)]], constant SkyUniforms& u [[buffer(1)]]) {
    VertexOut out;
    PackedStar st = stars[vid];

    // Show rich deep starfield immediately at wide FOV, scaling smoothly to mag 13 when zoomed in
    float magLimit = clamp(7.8 + (85.0 - u.fovDeg) * 0.085, 7.2, 13.0);
    if (st.mag > magLimit) {
        out.position = float4(2, 2, 2, 1); out.pointSize = 0; out.color = 0; out.alpha = 0; out.isBright = 0;
        return out;
    }

    float3 enu = u.eqToEnu * float3(st.eqPos);
    if (enu.z < u.minZ) {
        out.position = float4(2, 2, 2, 1); out.pointSize = 0; out.color = 0; out.alpha = 0; out.isBright = 0;
        return out;
    }

    float cz = dot(enu, u.camFwd);
    if (cz < -0.35) {
        out.position = float4(2, 2, 2, 1); out.pointSize = 0; out.color = 0; out.alpha = 0; out.isBright = 0;
        return out;
    }

    float k = 2.0 / (1.0 + cz);
    float sx = u.width * 0.5 + dot(enu, u.camRight) * k * u.scale;
    float sy = u.height * 0.5 - dot(enu, u.camUp) * k * u.scale;
    out.position = float4((sx / u.width) * 2.0 - 1.0, 1.0 - (sy / u.height) * 2.0, 0.0, 1.0);

    float fade = smoothstep(magLimit, magLimit - 2.0, st.mag);
    float gDim = enu.z < 0.0 ? 0.20 : 1.0;

    // Bright stars get lush optical bloom sprites; faint stars remain razor-sharp pinpricks
    float brightBoost = smoothstep(2.8, -1.2, st.mag);
    float baseSz = clamp(3.3 - st.mag * 0.30, 1.05, 5.2);
    out.pointSize = (baseSz + brightBoost * 13.5) * u.dpr;
    out.color = bvToRgb(st.bv);
    out.alpha = clamp((1.05 - st.mag * 0.095) * fade * gDim, 0.06, 1.0);
    out.isBright = brightBoost;
    return out;
}

fragment float4 starFragment(VertexOut in [[stage_in]], float2 pt [[point_coord]]) {
    float2 d = pt - float2(0.5);
    float r2 = dot(d, d);
    if (r2 > 0.25) discard_fragment();

    float coreSharp = mix(18.0, 48.0, in.isBright);
    float core = exp(-r2 * coreSharp);
    float halo = exp(-r2 * mix(10.0, 6.0, in.isBright)) * mix(0.32, 0.62, in.isBright);
    float3 col = mix(in.color, float3(1.0), core * 0.65);
    float a = clamp((core + halo) * in.alpha, 0.0, 1.0);
    return float4(col, a);
}
