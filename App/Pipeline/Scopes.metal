#include <metal_stdlib>
using namespace metal;

// Musí odpovídat struktuře ScopeParams v ScopeMaker.swift.
struct ScopeParams {
    float4 row0;     // matice cílový gamut -> Rec. 709
    float4 row1;
    float4 row2;
    uint4 options;   // x = graf (1 waveform, 2 parade, 3 vektorskop), y = otočení po 90°, z = krok v pixelech
    uint4 size;      // x = sloupce, y = úrovně, z = strana vektorskopu
    float4 limits;   // x = složka barvy, která leží na okraji vektorskopu
};

static inline float scopeLogInverse(float p) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    if (p >= c * (rt - r0) * (rt - r0)) { return exp2((p - delta) / gamma) - beta; }
    return sqrt(max(p, 0.0f) / c) + r0;
}

// Stejný převod jako náhled Rec.709 v monitorFragment, při změně je potřeba upravit obě místa.
static inline float3 scopeRec709(float3 encoded, constant ScopeParams &p) {
    float3 linear = float3(scopeLogInverse(encoded.x), scopeLogInverse(encoded.y), scopeLogInverse(encoded.z));
    float3 x = max(float3(dot(p.row0.xyz, linear), dot(p.row1.xyz, linear), dot(p.row2.xyz, linear)), 0.0f) * 1.2f;
    x = min(x * (1.0f + x / 36.0f) / (1.0f + x), 1.0f);
    return select(1.099f * pow(x, float3(0.45f)) - 0.099f, 4.5f * x, x < 0.018f);
}

// Vodorovná poloha bodu tak, jak ho vidí člověk na displeji. Opačný převod k toSensor v Shaders.metal.
static inline float scopeAlong(float2 s, uint quarterTurns) {
    switch (quarterTurns) {
        case 1: return 1.0f - s.y;
        case 2: return 1.0f - s.x;
        case 3: return s.y;
        default: return s.x;
    }
}

// Spočítá, kolik bodů malého obrazu padne do kterého políčka grafu. Řádek 0 je dole.
kernel void measureScope(texture2d<float, access::read> image [[texture(0)]],
                         device atomic_uint *bins [[buffer(0)]],
                         constant ScopeParams &p [[buffer(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    uint2 at = gid * p.options.z + uint2(p.options.z / 2u);
    if (at.x >= image.get_width() || at.y >= image.get_height()) { return; }
    float3 c = clamp(image.read(at).xyz, 0.0f, 1.0f);

    if (p.options.x == 3u) {
        float3 color = scopeRec709(c, p);
        float luma = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
        float2 place = float2((color.z - luma) / 1.8556f, (color.x - luma) / 1.5748f) / p.limits.x;
        place /= max(length(place), 1.0f); // co je za okrajem, zůstane na okraji
        uint side = p.size.z;
        uint2 q = min(uint2((place * 0.5f + 0.5f) * float(side)), uint2(side - 1u));
        atomic_fetch_add_explicit(&bins[q.y * side + q.x], 1u, memory_order_relaxed);
        return;
    }

    float2 size = float2(image.get_width(), image.get_height());
    float along = scopeAlong((float2(at) + 0.5f) / size, p.options.y);
    uint columns = p.size.x, levels = p.size.y;
    if (p.options.x == 2u) {
        uint third = columns / 3u;
        uint column = min(uint(along * float(third)), third - 1u);
        for (uint i = 0; i < 3; i++) {
            uint level = min(uint(c[i] * float(levels)), levels - 1u);
            atomic_fetch_add_explicit(&bins[level * columns + i * third + column], 1u, memory_order_relaxed);
        }
    } else {
        uint column = min(uint(along * float(columns)), columns - 1u);
        float luma = dot(c, float3(0.2627f, 0.6780f, 0.0593f));
        uint level = min(uint(luma * float(levels)), levels - 1u);
        atomic_fetch_add_explicit(&bins[level * columns + column], 1u, memory_order_relaxed);
    }
}
