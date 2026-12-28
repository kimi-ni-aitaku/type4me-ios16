#include <metal_stdlib>
using namespace metal;

struct SkyOrbUniforms {
    float time;
    float drift;
    float energy;
    float trail;
    float active;
    float processing;
    float cancelMix;
    float lockMix;
    float needsApp;
    float isDark;
    float pad0;
    float pad1;
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut skyOrbVertex(uint vid [[vertex_id]]) {
    float2 pos[3] = {
        float2(-1.0, -1.0),
        float2( 3.0, -1.0),
        float2(-1.0,  3.0)
    };
    VertexOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = pos[vid];
    return out;
}

// Smooth hash & quintic value noise for isotropic volumetric cumulus clouds.
static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

static inline float vnoise(float2 p) {
    float2 i = floor(p);
    float2 f = fract(p);
    // Quintic Hermite curve for C2-continuous zero-artifact cloud gradients.
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

static inline float fbm4(float2 p) {
    // 37-degree rotation matrix between octaves eliminates axial grid alignment.
    const float2x2 rot = float2x2(float2(0.80, 0.60), float2(-0.60, 0.80));
    float v = 0.0;
    float amp = 0.52;
    for (int i = 0; i < 4; ++i) {
        v += amp * vnoise(p);
        p = rot * p * 2.04 + float2(17.1, 31.7);
        amp *= 0.50;
    }
    return v;
}

static inline float2 rot2d(float2 p, float a) {
    float s = sin(a);
    float c = cos(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

fragment float4 skyOrbFragment(VertexOut in [[stage_in]],
                               constant SkyOrbUniforms& u [[buffer(0)]]) {
    float2 uv = in.uv;
    float dist = length(uv);
    float ang = atan2(uv.y, uv.x);

    // 1. Dynamic organic silhouette:
    //    - Rock-calm perfect circle at rest / silence
    //    - Bold ChatGPT-style radial swell (+24%) + fluid multi-harmonic edge undulation on speech
    float breath = (1.0 - u.needsApp) * 0.010 * sin(u.time * 1.65);
    float baseR = mix(0.64, 0.70, u.active) + u.energy * 0.135 + u.trail * 0.025 + breath;

    float morphAmp = u.energy * 0.052 + u.processing * 0.016;
    float ripple = 0.50 * sin(ang * 2.0 + u.time * 4.2)
                 + 0.32 * sin(ang * 3.0 - u.time * 5.7 + 1.25)
                 + 0.18 * cos(ang * 5.0 + u.time * 7.6 + 0.45);
    float r = clamp(baseR + morphAmp * ripple, 0.56, 0.89);

    // Crisp anti-aliased spherical edge mask
    float aa = 0.016;
    float orbMask = smoothstep(r + aa, r - aa, dist);

    // 2. Spherical hemisphere projection so clouds physically curve across the 3D dome
    float2 p = uv / max(r, 0.001);
    float d2 = dot(p, p);
    float z = sqrt(max(0.0, 1.0 - min(d2, 0.999)));
    float2 sp = p * (0.78 + 0.46 * (1.0 - z));

    // Gentle swirling eddy while AI is refining/polishing
    if (u.processing > 0.001) {
        float swirl = u.processing * (1.25 * (1.0 - clamp(length(p), 0.0, 1.0)) + u.time * 0.75);
        sp = rot2d(sp, swirl);
    }

    // 3. Two-stage domain-warped fBM cumulus clouds (OpenAI ChatGPT Voice aesthetic)
    float d = u.drift;
    float2 q = float2(
        fbm4(sp * 1.35 + float2(d * 0.32, -d * 0.21)),
        fbm4(sp * 1.35 + float2(5.2 - d * 0.24, 1.3 + d * 0.28))
    );
    float warp = 1.35 + u.energy * 0.80 + u.processing * 0.35;
    float2 w = float2(
        fbm4(sp * 1.65 + warp * q + float2(1.7 - d * 0.22, 9.2 + d * 0.26)),
        fbm4(sp * 1.65 + warp * q + float2(8.3 + d * 0.27, 2.8 - d * 0.19))
    );

    float2 cloudCoord = sp * 1.48 + 1.18 * w + float2(d * 0.14, -d * 0.09);
    float rawCloud = fbm4(cloudCoord);
    // Directional sunlight sample from upper-left creates soft volumetric cumulus shading
    float rawLit = fbm4(cloudCoord + float2(-0.14, 0.18));
    float billow = clamp((rawCloud - rawLit) * 2.2 + 0.5, 0.0, 1.0);

    // Sculpt soft billowing cumulus density (luminous milky veil, never harsh cutouts)
    float cloudDensity = smoothstep(0.26, 0.80, rawCloud + 0.12 * u.energy);
    // Soft diagonal atmospheric sweep: brighter pearl cloud cluster toward upper-left/center
    float sunBias = clamp(0.54 + 0.28 * p.y - 0.22 * p.x, 0.0, 1.0);
    cloudDensity = clamp(cloudDensity * (0.76 + 0.42 * sunBias) + 0.12 * u.energy * z, 0.0, 1.0);

    // 4. Official ChatGPT Cerulean-Periwinkle Sky & Pearl-White Cloud Palette
    float3 skyDeep   = mix(float3(0.46, 0.65, 0.99), float3(0.32, 0.53, 0.96), u.isDark);
    float3 skyMid    = mix(float3(0.68, 0.80, 1.00), float3(0.55, 0.72, 0.99), u.isDark);
    float3 skyLav    = mix(float3(0.75, 0.79, 0.99), float3(0.62, 0.68, 0.98), u.isDark);
    float3 cloudBase = float3(0.89, 0.94, 1.00);
    float3 cloudPeak = float3(0.99, 0.996, 1.00);

    // Smooth mood palette shifts (Cancel = warm rose dusk, Lock = mint aurora, NeedsApp = frosted mist)
    if (u.cancelMix > 0.001) {
        skyDeep   = mix(skyDeep,   float3(0.92, 0.30, 0.42), u.cancelMix);
        skyMid    = mix(skyMid,    float3(0.98, 0.52, 0.60), u.cancelMix);
        skyLav    = mix(skyLav,    float3(0.99, 0.66, 0.72), u.cancelMix);
        cloudBase = mix(cloudBase, float3(1.00, 0.89, 0.91), u.cancelMix);
    }
    if (u.lockMix > 0.001) {
        skyDeep   = mix(skyDeep,   float3(0.08, 0.70, 0.50), u.lockMix);
        skyMid    = mix(skyMid,    float3(0.28, 0.84, 0.66), u.lockMix);
        skyLav    = mix(skyLav,    float3(0.54, 0.92, 0.78), u.lockMix);
        cloudBase = mix(cloudBase, float3(0.90, 0.99, 0.96), u.lockMix);
    }
    if (u.needsApp > 0.001) {
        float3 mistDeep = mix(float3(0.78, 0.81, 0.86), float3(0.26, 0.28, 0.33), u.isDark);
        float3 mistMid  = mix(float3(0.88, 0.90, 0.94), float3(0.36, 0.39, 0.45), u.isDark);
        skyDeep   = mix(skyDeep,   mistDeep, u.needsApp);
        skyMid    = mix(skyMid,    mistMid,  u.needsApp);
        skyLav    = mix(skyLav,    mistMid,  u.needsApp);
        cloudBase = mix(cloudBase, mix(float3(0.95, 0.96, 0.98), float3(0.46, 0.49, 0.55), u.isDark), u.needsApp);
        cloudPeak = mix(cloudPeak, mix(float3(0.99, 0.99, 1.00), float3(0.56, 0.59, 0.66), u.isDark), u.needsApp);
    }

    // Compose sky dome gradient + volumetric clouds + 3D optical rim depth
    float3 sky = mix(skyDeep, skyMid, sunBias);
    sky = mix(sky, skyLav, smoothstep(0.0, 1.0, (-p.x * 0.5 - p.y * 0.5 + 0.5)) * 0.45);
    float3 cloudColor = mix(cloudBase, cloudPeak, smoothstep(0.32, 0.85, billow + 0.16 * u.energy));
    float3 orbRGB = mix(sky, cloudColor, cloudDensity);

    // Subtle spherical edge depth (classic OpenAI sky-blue glass marble perimeter)
    float rim = pow(1.0 - z, 2.2);
    orbRGB = mix(orbRGB, skyDeep * 0.96, rim * 0.28);

    // Top-left specular sky sheen + vocal core pearlescent bloom
    float spec = pow(max(0.0, dot(normalize(float3(p, z)), normalize(float3(-0.42, 0.52, 0.74)))), 10.0);
    orbRGB += float3(1.0) * spec * (0.14 + 0.12 * u.energy) * (1.0 - u.needsApp * 0.7);
    orbRGB += float3(0.96, 0.98, 1.0) * z * (0.16 * u.energy + 0.10 * u.processing * (0.5 + 0.5 * sin(u.time * 4.5)));

    // 5. Single Typeless-disciplined atmospheric outer halo (blooms generously on voice, zero quad clipping!)
    float outT = max(0.0, (dist - r) / max(1.0 - r, 0.001));
    float outerFade = smoothstep(1.0, 0.76, dist);
    float haloStrength = (1.0 - u.needsApp) * (0.08 + u.active * 0.06 + u.trail * 0.34 + u.energy * 0.20);
    float haloAlpha = exp(-outT * 3.2) * outerFade * haloStrength * (1.0 - orbMask);
    float3 haloRGB = mix(skyMid, skyDeep, 0.38);

    float totalAlpha = clamp(orbMask + haloAlpha, 0.0, 1.0);
    float3 premulRGB = orbRGB * orbMask + haloRGB * haloAlpha;
    return float4(premulRGB, totalAlpha);
}
