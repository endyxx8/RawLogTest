#include <metal_stdlib>
using namespace metal;

// Musí odpovídat struktuře DevelopParams v RawProcessor.swift.
// Všechno je po čtveřicích, aby se zarovnání ve Swiftu a v Metalu shodovalo.
struct DevelopParams {
    float4 black;    // černá pro pozice (0,0) (1,0) (0,1) (1,1)
    float4 gain;     // 1 / (bílá - černá) * vyvážení bílé, stejné pořadí
    float4 row0;     // matice kamera -> cíl; w = násobek expozice
    float4 row1;     // w = strop, na kterém se sjednotí přepaly
    float4 row2;
    uint4 geometry;  // x, y počátek výřezu; z, w rozměr RAW
    uint4 layout;    // x, y poloha červené v mozaice; z = měřítko 1/2; w = 1 pro 4:2:0
};

static inline float load(texture2d<uint, access::read> raw, constant DevelopParams &p, int x, int y) {
    // Na okraji se zrcadlí, aby zůstala zachovaná barva v mozaice.
    int w = int(p.geometry.z), h = int(p.geometry.w);
    x = x < 0 ? -x : (x >= w ? 2 * w - 2 - x : x);
    y = y < 0 ? -y : (y >= h ? 2 * h - 2 - y : y);
    uint site = uint(x & 1) + 2u * uint(y & 1);
    return (float(raw.read(uint2(uint(x), uint(y))).r) - p.black[site]) * p.gain[site];
}

// Malvar, He, Cutler 2004: lineární demosaic s korekcí podle gradientu.
static inline float3 demosaic(texture2d<uint, access::read> raw, constant DevelopParams &p, int x, int y) {
    float c = load(raw, p, x, y);
    float n = load(raw, p, x, y - 1), s = load(raw, p, x, y + 1);
    float w = load(raw, p, x - 1, y), e = load(raw, p, x + 1, y);
    float n2 = load(raw, p, x, y - 2), s2 = load(raw, p, x, y + 2);
    float w2 = load(raw, p, x - 2, y), e2 = load(raw, p, x + 2, y);
    float diagonal = load(raw, p, x - 1, y - 1) + load(raw, p, x + 1, y - 1)
                   + load(raw, p, x - 1, y + 1) + load(raw, p, x + 1, y + 1);

    bool redColumn = uint(x & 1) == p.layout.x;
    bool redRow = uint(y & 1) == p.layout.y;

    if (redColumn == redRow) { // červený nebo modrý bod
        float far = n2 + s2 + w2 + e2;
        float green = (4.0f * c + 2.0f * (n + s + w + e) - far) / 8.0f;
        float other = (6.0f * c + 2.0f * diagonal - 1.5f * far) / 8.0f;
        return redRow ? float3(c, green, other) : float3(other, green, c);
    }
    float horizontal = (5.0f * c + 4.0f * (w + e) - diagonal - (w2 + e2) + 0.5f * (n2 + s2)) / 8.0f;
    float vertical = (5.0f * c + 4.0f * (n + s) - diagonal - (n2 + s2) + 0.5f * (w2 + e2)) / 8.0f;
    return redRow ? float3(horizontal, c, vertical) : float3(vertical, c, horizontal);
}

// Zmenšení na polovinu: jedna čtveřice bodů dá jeden pixel.
static inline float3 binned(texture2d<uint, access::read> raw, constant DevelopParams &p, int x, int y) {
    int rx = int(p.layout.x), ry = int(p.layout.y);
    float red = load(raw, p, x + rx, y + ry);
    float blue = load(raw, p, x + 1 - rx, y + 1 - ry);
    float green = 0.5f * (load(raw, p, x + 1 - rx, y + ry) + load(raw, p, x + rx, y + 1 - ry));
    return float3(red, green, blue);
}

// Zelená přepálí první (na hodnotě 1). Bez úpravy by přepaly zfialověly.
static inline float3 repairHighlights(float3 rgb, float ceiling) {
    float clipped = smoothstep(0.92f, 0.99f, rgb.y);
    float guess = max(rgb.y, min(rgb.x, rgb.z));
    rgb.y = mix(rgb.y, guess, clipped);
    return min(rgb, float3(ceiling));
}

static inline float appleLog(float r) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    if (r >= rt) { return gamma * log2(r + beta) + delta; }
    if (r >= r0) { return c * (r - r0) * (r - r0); }
    return 0.0f;
}

// 1. průchod: RAW -> log RGB v cílovém gamutu
kernel void developRaw(texture2d<uint, access::read> raw [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant DevelopParams &p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    int scale = int(p.layout.z);
    int x = int(p.geometry.x) + int(gid.x) * scale;
    int y = int(p.geometry.y) + int(gid.y) * scale;

    float3 camera = scale == 2 ? binned(raw, p, x, y) : demosaic(raw, p, x, y);
    camera = repairHighlights(camera, p.row1.w);

    float exposure = p.row0.w;
    float3 linear = float3(dot(p.row0.xyz, camera), dot(p.row1.xyz, camera), dot(p.row2.xyz, camera)) * exposure;
    float3 encoded = float3(appleLog(linear.x), appleLog(linear.y), appleLog(linear.z));
    out.write(float4(clamp(encoded, 0.0f, 1.0f), 1.0f), gid);
}

static inline float lumaOf(float3 c) { return dot(c, float3(0.2627f, 0.6780f, 0.0593f)); }

// 10 bitů uložených v horních bitech 16bitového slova (formáty x420 a x422)
static inline float pack10(float code) { return clamp(rint(code), 4.0f, 1019.0f) * 64.0f / 65535.0f; }

// 2. průchod: RGB -> YCbCr Rec. 2020, video rozsah. Jeden běh na jeden barevný vzorek.
kernel void packVideo(texture2d<float, access::read> rgb [[texture(0)]],
                      texture2d<float, access::write> lumaOut [[texture(1)]],
                      texture2d<float, access::write> chromaOut [[texture(2)]],
                      constant DevelopParams &p [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= chromaOut.get_width() || gid.y >= chromaOut.get_height()) { return; }
    uint rows = p.layout.w == 1 ? 2u : 1u;
    uint x = gid.x * 2u;
    uint right = min(x + 1u, rgb.get_width() - 1u);
    uint left = x == 0u ? 0u : x - 1u;

    float3 sum = float3(0.0f);
    for (uint i = 0; i < rows; i++) {
        uint y = gid.y * rows + i;
        float3 a = rgb.read(uint2(left, y)).xyz;
        float3 b = rgb.read(uint2(x, y)).xyz;
        float3 c = rgb.read(uint2(right, y)).xyz;
        lumaOut.write(float4(pack10(64.0f + 876.0f * lumaOf(b))), uint2(x, y));
        lumaOut.write(float4(pack10(64.0f + 876.0f * lumaOf(c))), uint2(x + 1u, y));
        sum += 0.25f * a + 0.5f * b + 0.25f * c; // barva leží na levém pixelu dvojice
    }
    float3 mean = sum / float(rows);
    float luma = lumaOf(mean);
    float cb = 512.0f + 896.0f * (mean.z - luma) / 1.8814f;
    float cr = 512.0f + 896.0f * (mean.x - luma) / 1.4746f;
    chromaOut.write(float4(pack10(cb), pack10(cr), 0.0f, 0.0f), gid);
}
