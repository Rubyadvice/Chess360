// Procedural material library for Chess360 Analysis Mode.
//
// Two halves share one noise toolkit:
//   1. `bakeSurface` — a compute kernel that bakes heavy, static surfaces (wood, marble,
//      slate, felt, leather, paper, brushed brass) into albedo / normal / roughness
//      textures once per theme. SceneKit samples those every frame at no extra cost.
//   2. `[[ stitchable ]]` SwiftUI shaders — the light per-frame pass for instruments,
//      glass, chalk and ink, driven by the shared gyroscope LightingUniforms.
//
// Baked noise is periodic (lattice wraps), so table textures tile seamlessly.
// Live shaders keep colour / lighting math in `half`; GGX distribution terms stay in
// `float` because their small denominators underflow half precision.

#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// MARK: - Noise

namespace noise {

inline uint mix32(uint x) {
    x ^= x >> 16; x *= 0x7feb352du;
    x ^= x >> 15; x *= 0x846ca68bu;
    x ^= x >> 16;
    return x;
}

inline float hash(int2 p, uint seed) {
    uint h = mix32(uint(p.x) * 0x8da6b343u ^ mix32(uint(p.y) * 0xd8163841u ^ seed));
    return float(h) * (1.0 / 4294967296.0);
}

inline int2 wrap(int2 i, int2 period) {
    return int2(((i.x % period.x) + period.x) % period.x, ((i.y % period.y) + period.y) % period.y);
}

inline int2 lattice(float2 scale) { return int2(max(round(scale), float2(1.0))); }

inline float gradientDot(int2 cell, int2 period, uint seed, float2 offset) {
    float angle = hash(wrap(cell, period), seed) * 6.2831853;
    return dot(float2(cos(angle), sin(angle)), offset);
}

/// Periodic gradient noise in roughly [-1, 1]; `period` is in lattice cells.
inline float perlin(float2 p, int2 period, uint seed) {
    float2 base = floor(p);
    float2 f = p - base;
    int2 i = int2(base);
    float2 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = gradientDot(i, period, seed, f);
    float b = gradientDot(i + int2(1, 0), period, seed, f - float2(1, 0));
    float c = gradientDot(i + int2(0, 1), period, seed, f - float2(0, 1));
    float d = gradientDot(i + int2(1, 1), period, seed, f - float2(1, 1));
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y) * 1.41421356;
}

inline float fbm(float2 p, int2 period, uint seed, int octaves) {
    float sum = 0.0, amplitude = 0.5, norm = 0.0;
    for (int o = 0; o < octaves; ++o) {
        sum += amplitude * perlin(p, period, seed + uint(o) * 1013u);
        norm += amplitude;
        p *= 2.0; period *= 2; amplitude *= 0.5;
    }
    return sum / norm;
}

/// Ridged fBm: 1 - |n| squared, so zero crossings become sharp mineral veins.
inline float ridged(float2 p, int2 period, uint seed, int octaves) {
    float sum = 0.0, amplitude = 0.5, norm = 0.0;
    for (int o = 0; o < octaves; ++o) {
        float r = 1.0 - abs(perlin(p, period, seed + uint(o) * 2027u));
        sum += amplitude * r * r;
        norm += amplitude;
        p *= 2.0; period *= 2; amplitude *= 0.5;
    }
    return sum / norm;
}

/// Periodic cellular noise: returns (F1, F2).
inline float2 voronoi(float2 p, int2 period, uint seed) {
    float2 base = floor(p);
    int2 i = int2(base);
    float2 f = p - base;
    float f1 = 8.0, f2 = 8.0;
    for (int y = -1; y <= 1; ++y) {
        for (int x = -1; x <= 1; ++x) {
            int2 cell = wrap(i + int2(x, y), period);
            float2 jitter = float2(hash(cell, seed), hash(cell, seed + 77u));
            float dist = length(float2(x, y) + jitter - f);
            if (dist < f1) { f2 = f1; f1 = dist; }
            else if (dist < f2) { f2 = dist; }
        }
    }
    return float2(f1, f2);
}

/// Cheap value noise in [0, 1] for live (per-frame) shaders.
inline float value(float2 p, uint seed) {
    float2 base = floor(p);
    float2 f = p - base;
    int2 i = int2(base);
    float2 u = f * f * (3.0 - 2.0 * f);
    float a = hash(i, seed), b = hash(i + int2(1, 0), seed);
    float c = hash(i + int2(0, 1), seed), d = hash(i + int2(1, 1), seed);
    return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

} // namespace noise

// MARK: - Baked surfaces

/// Mirrors `GPUMaterialDesc` in MaterialBaker.swift (five float4s).
struct MaterialDesc {
    float4 colorA;   // early wood / base / ground colour (sRGB)
    float4 colorB;   // late wood / secondary tone
    float4 colorC;   // pores, veins, grooves, patina
    float4 params0;  // kind, scale, figure, roughness
    float4 params1;  // seed, pore amount, bump strength, tone variation
};

/// Mirrors `GPUBakeParams`.
struct BakeParams {
    MaterialDesc primary;
    MaterialDesc secondary;
    float4 layout;   // mode (0 single, 1 checkerboard), output (0 albedo, 1 normal, 2 roughness), seam width, squares per side
};

struct SurfaceSample {
    float3 albedo;
    float height;
    float roughness;
};

namespace surface {

using namespace noise;

/// Plank wood: domain-warped cathedral arches, stretched streaks, directional micro-pores.
SurfaceSample wood(float2 uv, MaterialDesc m) {
    uint seed = uint(m.params1.x);
    float planks = max(round(m.params0.y), 1.0);
    int ip = int(planks);
    float figure = m.params0.z;
    float py = uv.y * planks;
    float plank = floor(py);
    float ly = py - plank;
    uint ps = seed + uint(plank) * 7919u;
    float shift = hash(int2(int(plank), 3), seed);

    float warp = fbm(float2(uv.x * 3.0, uv.y * planks * 2.0), int2(3, ip * 2), ps, 4);
    float c = ly - 0.5 + 0.10 * warp;
    float arch = 0.5 + 0.5 * cos(6.2831853 * (uv.x + shift));
    float r = abs(c) * (2.5 + 4.0 * figure) + arch * figure * 1.4 + warp * 0.45;
    float rings = pow(0.5 + 0.5 * sin(r * 6.2831853), 2.2);
    float streak = fbm(float2(uv.x * 2.0, uv.y * planks * 18.0), int2(2, ip * 18), ps + 11u, 3) * 0.5 + 0.5;
    float poreNoise = perlin(float2(uv.x * 10.0, uv.y * planks * 60.0), int2(10, ip * 60), ps + 29u) * 0.5 + 0.5;
    float pores = smoothstep(0.62, 0.86, poreNoise) * m.params1.y;
    float tone = 1.0 + (hash(int2(int(plank), 9), seed) - 0.5) * m.params1.w;

    float3 color = mix(m.colorA.rgb, m.colorB.rgb, saturate(rings * 0.85 + (streak - 0.5) * 0.5)) * tone;
    color = mix(color, m.colorC.rgb, pores);
    float height = rings * 0.12 + streak * 0.10 - pores * 0.8;
    if (planks > 1.5) {
        float seam = 1.0 - smoothstep(0.0, 0.0016 * planks, min(ly, 1.0 - ly));
        color *= 1.0 - 0.55 * seam;
        height -= seam * 1.2;
    }
    SurfaceSample s;
    s.albedo = saturate(color);
    s.height = height;
    s.roughness = m.params0.w * (1.0 + 0.35 * pores);
    return s;
}

/// Polished marble: ridged fBm raised to a high power for sharp veins over a warped cloud.
SurfaceSample marble(float2 uv, MaterialDesc m) {
    uint seed = uint(m.params1.x);
    float scale = max(round(m.params0.y), 1.0);
    int2 period = lattice(float2(scale));
    float2 p = uv * scale;
    float2 warp = float2(fbm(p, period, seed, 5), fbm(p + 5.2, period, seed + 5u, 5));
    float vein = pow(ridged(p + warp * m.params0.z * 1.8, period, seed + 9u, 5), 7.0);
    float fine = pow(ridged(p * 2.0 + warp * 2.5, period * 2, seed + 21u, 4), 12.0);
    float cloud = fbm(p + warp, period, seed + 33u, 4) * 0.5 + 0.5;
    float3 color = mix(m.colorA.rgb, m.colorB.rgb, cloud);
    color = mix(color, m.colorC.rgb, saturate(vein * 1.1 + fine * 0.45));
    SurfaceSample s;
    s.albedo = saturate(color);
    s.height = cloud * 0.04 - (vein + fine) * 0.05;
    s.roughness = m.params0.w + vein * 0.04;
    return s;
}

/// Honed slate: stratified layers plus matte micro-grain.
SurfaceSample slate(float2 uv, MaterialDesc m) {
    uint seed = uint(m.params1.x);
    float scale = max(round(m.params0.y), 1.0);
    float layers = fbm(float2(uv.x * scale, uv.y * scale * 6.0), lattice(float2(scale, scale * 6.0)), seed, 5) * 0.5 + 0.5;
    float grain = perlin(uv * scale * 40.0, lattice(float2(scale * 40.0)), seed + 3u);
    float speck = smoothstep(0.80, 0.95, noise::hash(int2(uv * scale * 180.0), seed + 7u));
    float3 color = mix(m.colorB.rgb, m.colorA.rgb, layers);
    color = mix(color, m.colorC.rgb, speck * 0.6) * (1.0 + grain * 0.05);
    SurfaceSample s;
    s.albedo = saturate(color);
    s.height = layers * 0.3 + grain * 0.25;
    s.roughness = m.params0.w + grain * 0.05;
    return s;
}

/// Felt / baize / velvet: crossed micro-fibre weave with soft mottling.
SurfaceSample felt(float2 uv, MaterialDesc m) {
    uint seed = uint(m.params1.x);
    float scale = max(round(m.params0.y), 1.0);
    float weaveA = perlin(float2(uv.x * scale * 40.0, uv.y * scale * 10.0), lattice(float2(scale * 40.0, scale * 10.0)), seed);
    float weaveB = perlin(float2(uv.x * scale * 12.0, uv.y * scale * 44.0), lattice(float2(scale * 12.0, scale * 44.0)), seed + 3u);
    float fibers = 0.5 + 0.25 * (weaveA + weaveB);
    float mottle = fbm(uv * scale, lattice(float2(scale)), seed + 7u, 4) * 0.5 + 0.5;
    float3 color = mix(m.colorB.rgb, m.colorA.rgb, mottle) * (0.92 + 0.16 * fibers);
    SurfaceSample s;
    s.albedo = saturate(color);
    s.height = fibers * 0.5;
    s.roughness = m.params0.w;
    return s;
}

/// Full-grain leather: Voronoi pebble grain, large creases, darker grooves.
SurfaceSample leather(float2 uv, MaterialDesc m) {
    uint seed = uint(m.params1.x);
    float scale = max(round(m.params0.y), 1.0);
    float2 cells = voronoi(uv * scale, lattice(float2(scale)), seed);
    float groove = 1.0 - smoothstep(0.0, 0.28, cells.y - cells.x);
    float pebble = smoothstep(0.0, 0.9, 1.0 - cells.x);
    float creaseScale = max(round(scale * 0.08), 1.0);
    float crease = pow(ridged(uv * creaseScale, lattice(float2(creaseScale)), seed + 5u, 3), 6.0) * m.params0.z;
    float cloud = fbm(uv * 4.0, int2(4), seed + 3u, 4) * 0.5 + 0.5;
    float3 color = mix(m.colorA.rgb, m.colorB.rgb, cloud);
    color = mix(color, m.colorC.rgb, saturate(groove * 0.55 + crease * 0.35));
    SurfaceSample s;
    s.albedo = saturate(color);
    s.height = pebble * 0.6 - groove * 0.5 - crease * 0.6;
    s.roughness = m.params0.w + groove * 0.15;
    return s;
}

/// Cream cotton paper: cross-hatched cellulose fibres and specks.
SurfaceSample paper(float2 uv, MaterialDesc m) {
    uint seed = uint(m.params1.x);
    float scale = max(round(m.params0.y), 1.0);
    float f1 = perlin(float2(uv.x * scale * 60.0, uv.y * scale * 8.0), lattice(float2(scale * 60.0, scale * 8.0)), seed);
    float f2 = perlin(float2(uv.x * scale * 8.0, uv.y * scale * 60.0), lattice(float2(scale * 8.0, scale * 60.0)), seed + 1u);
    float body = fbm(uv * scale * 3.0, lattice(float2(scale * 3.0)), seed + 2u, 4);
    float speck = smoothstep(0.985, 0.999, noise::hash(int2(uv * scale * 300.0), seed + 3u));
    float3 color = mix(m.colorA.rgb, m.colorB.rgb, body * 0.5 + 0.5);
    color = mix(color, m.colorC.rgb, saturate(abs(f1) * 0.35 + abs(f2) * 0.35)) * (1.0 - speck * 0.3);
    SurfaceSample s;
    s.albedo = saturate(color);
    s.height = (f1 + f2) * 0.25 + body * 0.2;
    s.roughness = m.params0.w;
    return s;
}

/// Brushed brass, linear (bezels) or radial (dials); colour is the metal's F0.
SurfaceSample brass(float2 uv, MaterialDesc m, bool radial) {
    uint seed = uint(m.params1.x);
    float scale = max(round(m.params0.y), 1.0);
    float2 q = uv;
    if (radial) {
        float2 d = uv - 0.5;
        q = float2(atan2(d.y, d.x) / 6.2831853 + 0.5, length(d) * 2.0);
    }
    float streak = fbm(float2(q.x * scale, q.y * scale * 90.0), lattice(float2(scale, scale * 90.0)), seed, 3);
    float fine = perlin(float2(q.x * scale * 4.0, q.y * scale * 400.0), lattice(float2(scale * 4.0, scale * 400.0)), seed + 1u);
    float patina = smoothstep(0.55, 0.85, fbm(uv * scale * 2.0, lattice(float2(scale * 2.0)), seed + 2u, 4) * 0.5 + 0.5) * m.params1.y;
    float3 color = mix(m.colorB.rgb, m.colorA.rgb, saturate(streak * 0.5 + 0.5 + fine * 0.15));
    color = mix(color, m.colorC.rgb, patina);
    SurfaceSample s;
    s.albedo = saturate(color);
    s.height = streak * 0.2 + fine * 0.1;
    s.roughness = m.params0.w + abs(fine) * 0.08 + patina * 0.4;
    return s;
}

SurfaceSample evaluate(float2 uv, MaterialDesc m) {
    switch (int(m.params0.x)) {
    case 0: return wood(uv, m);
    case 1: return marble(uv, m);
    case 2: return slate(uv, m);
    case 3: return felt(uv, m);
    case 4: return leather(uv, m);
    case 5: return paper(uv, m);
    case 6: return brass(uv, m, false);
    default: return brass(uv, m, true);
    }
}

/// Single tiling surface, or an 8×8 checkerboard of two materials with inlay seams.
SurfaceSample evaluateLayout(float2 uv, constant BakeParams &bp) {
    if (bp.layout.x < 0.5)
        return evaluate(fract(uv), bp.primary);
    float squares = bp.layout.w;
    float2 g = uv * squares;
    float2 cellBase = floor(g);
    int2 cell = int2(cellBase);
    float2 local = g - cellBase;
    // Texture origin is the a8 corner, which is a light square.
    bool dark = ((cell.x + cell.y) & 1) == 1;
    MaterialDesc m = dark ? bp.secondary : bp.primary;
    float2 offset = float2(noise::hash(cell, 101u), noise::hash(cell, 202u));
    SurfaceSample s = evaluate(fract(local * 0.5 + offset), m);
    float edge = min(min(local.x, 1.0 - local.x), min(local.y, 1.0 - local.y));
    float seam = 1.0 - smoothstep(0.0, bp.layout.z, edge);
    s.albedo *= 1.0 - 0.45 * seam;   // ambient occlusion along the inlay seams
    s.height -= seam * 0.9;
    return s;
}

} // namespace surface

kernel void bakeSurface(texture2d<float, access::write> output [[texture(0)]],
                        constant BakeParams &bp [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    uint width = output.get_width(), height = output.get_height();
    if (gid.x >= width || gid.y >= height)
        return;
    float2 size = float2(width, height);
    float2 uv = (float2(gid) + 0.5) / size;
    int mode = int(bp.layout.y);
    if (mode == 1) {
        float2 e = 1.0 / size;
        float hl = surface::evaluateLayout(uv - float2(e.x, 0.0), bp).height;
        float hr = surface::evaluateLayout(uv + float2(e.x, 0.0), bp).height;
        float hu = surface::evaluateLayout(uv - float2(0.0, e.y), bp).height;
        float hd = surface::evaluateLayout(uv + float2(0.0, e.y), bp).height;
        float strength = bp.primary.params1.z * (float(width) / 1024.0);
        float3 n = normalize(float3((hl - hr) * strength, (hd - hu) * strength, 1.0));
        output.write(float4(n * 0.5 + 0.5, 1.0), gid);
    } else if (mode == 2) {
        float r = saturate(surface::evaluateLayout(uv, bp).roughness);
        output.write(float4(r, r, r, 1.0), gid);
    } else {
        output.write(float4(surface::evaluateLayout(uv, bp).albedo, 1.0), gid);
    }
}

// MARK: - Live lighting helpers

namespace lit {

inline half3 toLinear(half3 c) { return pow(max(c, half3(0.0h)), half3(2.2h)); }

/// Soft filmic shoulder, then display gamma.
inline half3 toDisplay(half3 c) {
    half3 mapped = 1.0h - exp(-c * 1.35h);
    return pow(max(mapped, half3(0.0h)), half3(1.0h / 2.2h));
}

inline half luminance(half3 c) { return dot(c, half3(0.2126h, 0.7152h, 0.0722h)); }

// Distribution terms stay in float: alpha² ≈ 1e-5 underflows half.
inline float ggx(float NdotH, float alpha) {
    float a2 = alpha * alpha;
    float d = NdotH * NdotH * (a2 - 1.0) + 1.0;
    return a2 / (M_PI_F * d * d + 1e-7);
}

inline float anisotropicGGX(float3 H, float3 N, float3 T, float3 B, float ax, float ay) {
    float th = dot(T, H) / ax, bh = dot(B, H) / ay, nh = dot(N, H);
    float d = th * th + bh * bh + nh * nh;
    return 1.0 / (M_PI_F * ax * ay * d * d + 1e-7);
}

inline float smith(float NdotV, float NdotL, float alpha) {
    float k = alpha * 0.5;
    return (NdotV / (NdotV * (1.0 - k) + k)) * (NdotL / (NdotL * (1.0 - k) + k));
}

inline half3 schlick(half3 f0, half cosTheta) {
    return f0 + (1.0h - f0) * pow(1.0h - cosTheta, 5.0h);
}

/// Charlie sheen distribution for cloth (velvet, baize).
inline float charlie(float NdotH, float roughness) {
    float inv = 1.0 / max(roughness, 0.07);
    float sin2 = max(1.0 - NdotH * NdotH, 1e-4);
    return (2.0 + inv) * pow(sin2, inv * 0.5) / (2.0 * M_PI_F);
}

/// Light vector toward the lamp. Positions arrive in view space (y down);
/// lighting runs in a y-up frame with z out of the screen.
inline float3 lampVector(float2 position, float3 lampPos) {
    return normalize(float3(lampPos.x - position.x, position.y - lampPos.y, lampPos.z));
}

/// Lamp pool falloff so surfaces dim away from the study lamp.
inline half lampFalloff(float2 position, float3 lampPos) {
    float d = length(lampPos.xy - position) / (lampPos.z * 1.25);
    return half(1.0 / (1.0 + d * d));
}

/// A dim study environment: warm lamp reflection, dark room, cool fill.
inline half3 environment(float3 r, float3 L, half3 lamp, half3 ambient) {
    half up = half(saturate(r.y * 0.5 + 0.5));
    half3 room = mix(ambient * 0.5h, ambient * 1.8h + lamp * 0.06h, up);
    half blob = half(pow(saturate(dot(r, L)), 18.0));
    return room + lamp * blob * 1.2h;
}

/// Diamond knurl height: 0 in the grooves, 1 on the pyramid peaks.
inline float knurl(float2 p, float pitch) {
    float a = abs(fract((p.x + p.y) / pitch) - 0.5);
    float b = abs(fract((p.x - p.y) / pitch) - 0.5);
    return min(a, b) * 2.0;
}

inline float sdRoundRect(float2 p, float2 halfSize, float radius) {
    float2 q = abs(p) - halfSize + radius;
    return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - radius;
}

} // namespace lit

// MARK: - Live SwiftUI shaders

/// Lighting pass over a baked swatch (wood, leather, paper, felt...). The surface normal
/// comes from the luminance gradient of the baked albedo.
/// material = (roughness, metallic, sheen, clear coat); specular = (F0 rgb, bump).
[[ stitchable ]] half4 surfaceLight(float2 position, SwiftUI::Layer layer,
                                    float3 lampPos, float3 lampColor, float3 ambient,
                                    float4 material, float4 specular) {
    half4 base = layer.sample(position);
    if (base.a < 0.002h)
        return base;
    half3 albedo = lit::toLinear(base.rgb / base.a);
    float hl = lit::luminance(layer.sample(position - float2(1.0, 0.0)).rgb);
    float hr = lit::luminance(layer.sample(position + float2(1.0, 0.0)).rgb);
    float hu = lit::luminance(layer.sample(position - float2(0.0, 1.0)).rgb);
    float hd = lit::luminance(layer.sample(position + float2(0.0, 1.0)).rgb);
    float bump = specular.w;
    float3 N = normalize(float3((hl - hr) * bump, (hd - hu) * bump, 1.0));
    float3 V = float3(0.0, 0.0, 1.0);
    float3 L = lit::lampVector(position, lampPos);
    float3 H = normalize(L + V);
    float NdotL = saturate(dot(N, L)), NdotV = saturate(N.z), NdotH = saturate(dot(N, H));
    half VdotH = half(saturate(dot(V, H)));

    float roughness = clamp(material.x, 0.04, 1.0);
    float alpha = roughness * roughness;
    half metallic = half(material.y);
    half3 lamp = half3(lampColor) * lit::lampFalloff(position, lampPos);
    half3 amb = half3(ambient);

    half3 f0 = mix(half3(0.04h), half3(specular.xyz), metallic);
    half3 F = lit::schlick(f0, VdotH);
    half spec = half(min(lit::ggx(NdotH, alpha) * lit::smith(NdotV, NdotL, alpha) / max(4.0 * NdotV * NdotL, 1e-3) * NdotL, 30.0));
    half3 color = albedo * (1.0h - metallic) * (lamp * half(NdotL) + amb);
    color += F * spec * lamp;
    color += lit::environment(reflect(-V, N), L, lamp, amb) * F * mix(0.2h, 1.0h, metallic) * half(1.0 - roughness * 0.6);

    if (material.w > 0.0) {   // varnish / clear coat lobe
        half Fc = lit::schlick(half3(0.04h), VdotH).x * half(material.w);
        half coat = half(min(lit::ggx(NdotH, 0.0036) * NdotL * 0.25, 30.0));
        color = color * (1.0h - Fc) + lamp * coat * Fc;
    }
    if (material.z > 0.0) {   // Charlie sheen for cloth
        float vis = 1.0 / (4.0 * (NdotL + NdotV - NdotL * NdotV) + 1e-4);
        half sheen = half(lit::charlie(NdotH, roughness) * vis * NdotL * material.z);
        color += mix(albedo, half3(1.0h), 0.35h) * sheen * lamp;
    }
    return half4(lit::toDisplay(color) * base.a, base.a);
}

/// Machined brass: anisotropic GGX along the brushing direction, optional diamond knurl
/// with bronze patina in the grooves, and a bevelled rim.
/// style = (mode: 0 linear plate / 1 radial dial, knurl pitch in points (0 = none), patina, roughness)
[[ stitchable ]] half4 brushedBrass(float2 position, half4 color, float4 bounds,
                                    float3 lampPos, float3 lampColor, float3 ambient, float4 style, float shine) {
    if (color.a < 0.002h)
        return color;
    float2 local = position - bounds.xy;
    float2 size = bounds.zw;
    float2 center = size * 0.5;
    float2 tangent2;
    float2 slope = float2(0.0);
    float streak;
    float knurlMask = 0.0;

    if (style.x < 0.5) {
        tangent2 = float2(1.0, 0.0);
        streak = noise::value(float2(local.x * 0.015, local.y * 1.7), 3u) * 0.6
               + noise::value(float2(local.x * 0.05, local.y * 5.3), 5u) * 0.4;
        float2 toEdge = float2(local.x < center.x ? -1.0 : 1.0, local.y < center.y ? -1.0 : 1.0);
        float ex = min(local.x, size.x - local.x), ey = min(local.y, size.y - local.y);
        float2 dir = ex < ey ? float2(toEdge.x, 0.0) : float2(0.0, toEdge.y);
        slope += dir * (1.0 - smoothstep(0.0, 3.0, min(ex, ey))) * 0.9;
    } else {
        float2 d = local - center;
        float r = max(length(d), 1e-3);
        float radius = min(size.x, size.y) * 0.5;
        float angle = atan2(d.y, d.x);
        tangent2 = float2(-sin(angle), cos(angle));
        streak = noise::value(float2(r * 1.5, angle * 6.0), 3u) * 0.6
               + noise::value(float2(r * 4.1, angle * 19.0), 5u) * 0.4;
        slope += d / r * smoothstep(radius - 4.0, radius, r) * 0.9;
    }

    float pitch = style.y;
    if (pitch > 0.5) {
        // Diamond knurl: two crossed groove families; pyramid heights by finite difference.
        float2 kp = local;
        if (style.x >= 0.5) {
            float2 d = local - center;
            kp = float2(atan2(d.y, d.x) * min(size.x, size.y) * 0.5, length(d));
        }
        float h0 = lit::knurl(kp, pitch);
        float hx = lit::knurl(kp + float2(0.5, 0.0), pitch) - lit::knurl(kp - float2(0.5, 0.0), pitch);
        float hy = lit::knurl(kp + float2(0.0, 0.5), pitch) - lit::knurl(kp - float2(0.0, 0.5), pitch);
        slope += -float2(hx, hy) * 1.6;
        knurlMask = 1.0 - smoothstep(0.0, 0.35, h0);
    }

    float3 N = normalize(float3(slope.x, -slope.y, 1.0));
    float3 T = normalize(float3(tangent2.x, -tangent2.y, 0.0));
    T = normalize(T - N * dot(N, T));
    float3 B = cross(N, T);
    float3 V = float3(0.0, 0.0, 1.0);
    float3 L = lit::lampVector(position, lampPos);
    float3 H = normalize(L + V);
    float NdotL = saturate(dot(N, L)), NdotV = saturate(N.z);
    half VdotH = half(saturate(dot(V, H)));

    half patina = half(saturate(style.z * (0.25 + knurlMask * 0.6)));
    float roughness = clamp(style.w + float(patina) * 0.35, 0.05, 1.0);
    float alpha = roughness * roughness;
    // Brushing grooves run along T, so the highlight stretches across them.
    float D = lit::anisotropicGGX(H, N, T, B, max(alpha * 0.35, 0.003), max(alpha * 2.4, 0.02));
    half3 brassF0 = half3(0.91h, 0.78h, 0.42h) * half(0.88 + 0.24 * streak);
    half3 f0 = mix(brassF0, half3(0.30h, 0.22h, 0.11h), patina);   // bronze-brown patina
    half3 F = lit::schlick(f0, VdotH);
    half3 lamp = half3(lampColor) * lit::lampFalloff(position, lampPos);
    half3 amb = half3(ambient);
    half spec = half(min(D * lit::smith(NdotV, NdotL, alpha) / max(4.0 * NdotV * NdotL, 1e-3) * NdotL, 40.0));
    // `shine` 0…1 scales the lamp's highlight and the room's reflection; the brass's own tone
    // makes up some of the light it loses, so a matte plate still reads as brass.
    half s = half(saturate(shine));
    half3 result = F * spec * lamp * s;
    result += lit::environment(reflect(-V, N), L, lamp, amb) * F * half(1.0 - roughness * 0.5) * (0.35h + 0.65h * s);
    result += f0 * amb * 0.6h + f0 * lamp * half(NdotL) * 0.08h;
    result += f0 * (amb * 0.5h + lamp * 0.12h) * (1.0h - s);
    return half4(lit::toDisplay(result) * color.a, color.a);
}

/// Smoked glass / frosted quartz pane over whatever the layer holds. Refracts through a
/// bevelled edge, frosts, tints the centre and rims it with Fresnel, and casts a soft caustic shadow.
/// tint = (rgb, density); shape = (corner radius, frost radius, refraction, inset)
[[ stitchable ]] half4 smokedGlass(float2 position, SwiftUI::Layer layer, float4 bounds,
                                   float3 lampPos, float3 lampColor, float4 tint, float4 shape) {
    float2 local = position - bounds.xy;
    float2 halfSize = bounds.zw * 0.5 - shape.w;
    float2 p = local - bounds.zw * 0.5;
    float sd = lit::sdRoundRect(p, halfSize, shape.x);
    float3 L = lit::lampVector(position, lampPos);
    half3 lamp = half3(lampColor);

    if (sd > 0.0) {
        float2 shadowOffset = -float2(L.x, -L.y) / max(L.z, 0.2) * 7.0;
        float ss = lit::sdRoundRect(p - shadowOffset, halfSize, shape.x);
        half shadow = half(1.0 - smoothstep(-6.0, 10.0, ss)) * 0.22h;
        half caustic = half(exp(-pow(ss + 3.0, 2.0) / 10.0)) * 0.20h;
        half4 below = layer.sample(position);
        return half4(below.rgb * (1.0h - shadow) + lamp * caustic * half(tint.a), below.a);
    }

    float bevel = 10.0;
    float edge = 1.0 - saturate(-sd / bevel);
    float2 grad = float2(lit::sdRoundRect(p + float2(1, 0), halfSize, shape.x) - lit::sdRoundRect(p - float2(1, 0), halfSize, shape.x),
                         lit::sdRoundRect(p + float2(0, 1), halfSize, shape.x) - lit::sdRoundRect(p - float2(0, 1), halfSize, shape.x));
    grad = length(grad) > 1e-4 ? normalize(grad) : float2(0.0);
    float2 slope = grad * edge * edge * 1.2;
    float3 N = normalize(float3(slope.x, -slope.y, 1.0));

    float2 refracted = position - slope * shape.z;
    half3 sum = half3(0.0h);
    for (int i = 0; i < 12; ++i) {   // Vogel disk frost
        float r = sqrt((float(i) + 0.5) / 12.0) * shape.y;
        float a = float(i) * 2.39996;
        sum += layer.sample(refracted + float2(cos(a), sin(a)) * r).rgb;
    }
    half3 color = sum / 12.0h;
    color = mix(color, color * half3(tint.rgb) * 1.6h, half(tint.a));

    half cosTheta = half(saturate(N.z));
    half fresnel = 0.04h + 0.96h * pow(1.0h - cosTheta, 5.0h);
    color = mix(color, half3(0.93h, 0.92h, 0.90h), saturate(fresnel * 3.0h + half(edge * edge) * 0.35h));
    float3 H = normalize(L + float3(0.0, 0.0, 1.0));
    float NdotH = saturate(dot(N, H));
    color += lamp * half(pow(NdotH, 220.0) * 0.9 + pow(NdotH, 26.0) * 0.06);
    return half4(color, 1.0h);
}

/// Prismatic clear crystal (IOR ≈ 1.52): per-channel refraction for chromatic dispersion on
/// grazing edges and tilt-driven facet glints.
/// shape = (corner radius, dispersion, refraction, inset)
[[ stitchable ]] half4 clearCrystal(float2 position, SwiftUI::Layer layer, float4 bounds,
                                    float3 lampPos, float3 lampColor, float4 shape) {
    float2 local = position - bounds.xy;
    float2 halfSize = bounds.zw * 0.5 - shape.w;
    float2 p = local - bounds.zw * 0.5;
    float sd = lit::sdRoundRect(p, halfSize, shape.x);
    if (sd > 0.0)
        return layer.sample(position);

    float bevel = min(halfSize.x, halfSize.y) * 0.45;
    float edge = 1.0 - saturate(-sd / bevel);
    float facets = 8.0;
    float angle = atan2(p.y, p.x);
    float facetAngle = (floor(angle / (6.2831853 / facets)) + 0.5) * (6.2831853 / facets);
    float2 facetDir = float2(cos(facetAngle), sin(facetAngle));
    float2 slope = facetDir * edge * 0.9;
    float3 N = normalize(float3(slope.x, -slope.y, 1.0));

    float2 offset = slope * shape.z;
    float dispersion = shape.y;
    half3 color;
    color.r = layer.sample(position - offset * (1.0 + dispersion)).r;
    color.g = layer.sample(position - offset).g;
    color.b = layer.sample(position - offset * (1.0 - dispersion)).b;

    half cosTheta = half(saturate(N.z));
    const half f0 = 0.0426h;   // ((1.52 - 1) / (1.52 + 1))²
    half fresnel = f0 + (1.0h - f0) * pow(1.0h - cosTheta, 5.0h);
    color = mix(color, half3(1.0h), fresnel * 1.5h);

    float3 L = lit::lampVector(position, lampPos);
    float3 R = reflect(float3(0.0, 0.0, -1.0), N);
    half glint = half(pow(saturate(dot(R, L)), 90.0));
    half3 prism = half3(0.5h + 0.5h * cos(half(facetAngle) + half3(0.0h, 2.1h, 4.2h)));
    color += half3(lampColor) * glint * mix(half3(1.0h), prism, 0.45h) * 1.4h;
    return half4(color, 1.0h);
}

/// Dry chalk: alpha mask broken up by a wood-pore / slate-tooth height field so strokes
/// only catch the high spots. grain = (scale, seed, coverage, dust)
[[ stitchable ]] half4 dryChalk(float2 position, half4 color, float4 grain) {
    if (color.a < 0.002h)
        return half4(0.0h);
    float2 p = position * grain.x;
    uint seed = uint(grain.y);
    float pores = noise::value(float2(p.x * 0.35, p.y * 4.0), seed) * 0.6 + noise::value(p * 2.7, seed + 1u) * 0.4;
    float tooth = noise::value(position * 1.9, seed + 2u);
    float deposit = smoothstep(grain.z - 0.18, grain.z + 0.18, pores * 0.7 + tooth * 0.3);
    half dust = half(grain.w * noise::value(position * 0.6, seed + 3u));
    half a = saturate(color.a * half(deposit) + color.a * dust * 0.15h);
    half3 tone = (color.rgb / color.a) * 0.92h + 0.06h;
    return half4(tone * a, a);
}

/// Brushed gold leaf: crinkled metallic foil with brass-like F0 that glints with tilt.
/// leaf = (seed, crinkle, coverage, roughness)
[[ stitchable ]] half4 goldLeaf(float2 position, half4 color, float3 lampPos, float3 lampColor,
                                float3 ambient, float4 leaf) {
    if (color.a < 0.002h)
        return half4(0.0h);
    uint seed = uint(leaf.x);
    float breakup = noise::value(position * 0.45, seed) * 0.6 + noise::value(position * 1.7, seed + 1u) * 0.4;
    half mask = color.a * half(smoothstep(leaf.z - 0.15, leaf.z + 0.15, breakup));
    if (mask < 0.002h)
        return half4(0.0h);
    float c = leaf.y;
    float hx = noise::value((position + float2(0.7, 0.0)) * 0.22, seed + 4u) - noise::value((position - float2(0.7, 0.0)) * 0.22, seed + 4u);
    float hy = noise::value((position + float2(0.0, 0.7)) * 0.22, seed + 4u) - noise::value((position - float2(0.0, 0.7)) * 0.22, seed + 4u);
    float3 N = normalize(float3(-hx * c, hy * c, 1.0));
    float3 V = float3(0.0, 0.0, 1.0);
    float3 L = lit::lampVector(position, lampPos);
    float3 H = normalize(L + V);
    float NdotL = saturate(dot(N, L)), NdotV = saturate(N.z), NdotH = saturate(dot(N, H));
    float alpha = leaf.w * leaf.w;
    half3 F = lit::schlick(half3(1.0h, 0.77h, 0.34h), half(saturate(dot(V, H))));
    half3 lamp = half3(lampColor);
    half spec = half(min(lit::ggx(NdotH, alpha) * lit::smith(NdotV, NdotL, alpha) / max(4.0 * NdotV * NdotL, 1e-3) * NdotL, 40.0));
    half3 result = F * spec * lamp + lit::environment(reflect(-V, N), L, lamp, half3(ambient)) * F + F * half3(ambient) * 0.8h;
    return half4(lit::toDisplay(result) * mask, mask);
}

/// Fountain-pen ink: pools darker at stroke edges, thins in the middle, feathers into the paper.
/// ink = (rgb ink colour, pooling)
[[ stitchable ]] half4 inkPooling(float2 position, SwiftUI::Layer layer, float4 ink) {
    half4 center = layer.sample(position);
    half sum = 0.0h;
    for (int i = 0; i < 8; ++i) {
        float a = float(i) * 0.785398;
        sum += layer.sample(position + float2(cos(a), sin(a)) * 1.3).a;
    }
    half average = sum / 8.0h;
    half edge = saturate((center.a - average) * 4.0h);
    half bleed = saturate(average - center.a) * 0.35h;
    half alpha = saturate(center.a + bleed);
    half3 color = half3(ink.rgb) * mix(1.3h, 0.55h, saturate(edge * half(ink.w)));
    return half4(color * alpha, alpha);
}
