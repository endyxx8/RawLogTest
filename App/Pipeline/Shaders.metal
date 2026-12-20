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

static inline float appleLogInverse(float p) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    if (p >= c * (rt - r0) * (rt - r0)) { return exp2((p - delta) / gamma) - beta; }
    return sqrt(max(p, 0.0f) / c) + r0;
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

// 3. průchod: zmenšenina pro displej a histogram (4 x 128 sloupců: R, G, B, jas)
kernel void makeMonitor(texture2d<float, access::read> rgb [[texture(0)]],
                        texture2d<float, access::write> out [[texture(1)]],
                        device atomic_uint *histogram [[buffer(0)]],
                        constant uint &factor [[buffer(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    float3 sum = float3(0.0f);
    for (uint y = 0; y < factor; y++) {
        for (uint x = 0; x < factor; x++) { sum += rgb.read(gid * factor + uint2(x, y)).xyz; }
    }
    float3 c = sum / float(factor * factor);
    out.write(float4(c, 1.0f), gid);
    uint4 bin = min(uint4(float4(c, lumaOf(c)) * 128.0f), 127u);
    for (uint i = 0; i < 4; i++) {
        atomic_fetch_add_explicit(&histogram[i * 128u + bin[i]], 1u, memory_order_relaxed);
    }
}

// MARK: Zobrazení

// Musí odpovídat struktuře DisplayParams v MonitorView.swift.
struct DisplayParams {
    float4 row0;    // matice cílový gamut -> Rec. 709
    float4 row1;
    float4 row2;
    uint4 options;  // x = režim (0 log, 1 Rec.709, 2 LUT, 3 false color), y = zebra, z = peaking, w = otočení po 90°
    float4 values;  // x = hranice zebry (lineárně), y = přepal senzoru, z = přiblížení, w = čas
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex VertexOut monitorVertex(uint id [[vertex_id]]) {
    float2 uv = float2(float(id & 1u), float(id >> 1u));
    VertexOut out;
    out.position = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
    out.uv = uv;
    return out;
}

static inline float2 toSensor(float2 uv, uint quarterTurns) {
    switch (quarterTurns) {
        case 1: return float2(uv.y, 1.0f - uv.x);
        case 2: return float2(1.0f - uv.x, 1.0f - uv.y);
        case 3: return float2(1.0f - uv.y, uv.x);
        default: return uv;
    }
}

// Barvy podle odstupu od střední šedé v clonách.
static inline float3 falseColor(float luminance, float clip) {
    if (luminance >= clip * 0.95f) { return float3(1.0f, 0.10f, 0.10f); }  // přepal
    if (luminance >= clip * 0.70f) { return float3(1.0f, 0.55f, 0.10f); }  // méně než 1/2 EV rezervy
    float ev = log2(max(luminance, 1e-5f) / 0.18f);
    if (ev < -6.0f) { return float3(0.35f, 0.10f, 0.55f); }                // ztracené stíny
    if (ev < -4.0f) { return float3(0.10f, 0.25f, 0.80f); }                // hluboké stíny
    if (abs(ev) < 0.25f) { return float3(0.20f, 0.75f, 0.30f); }           // střední šedá
    if (ev > 0.5f && ev < 1.1f) { return float3(0.95f, 0.60f, 0.65f); }    // světlá pleť
    float grey = clamp((ev + 6.0f) / 10.0f, 0.05f, 0.95f);
    return float3(grey);
}

fragment float4 monitorFragment(VertexOut in [[stage_in]],
                                texture2d<float> image [[texture(0)]],
                                texture3d<float> lut [[texture(1)]],
                                constant DisplayParams &p [[buffer(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = (in.uv - 0.5f) / p.values.z + 0.5f;
    uv = toSensor(uv, p.options.w);
    float3 encoded = image.sample(smooth, uv).xyz;
    float3 linear = float3(appleLogInverse(encoded.x), appleLogInverse(encoded.y), appleLogInverse(encoded.z));
    float luminance = lumaOf(linear);

    float3 color;
    if (p.options.x == 0) {
        color = encoded;
    } else if (p.options.x == 2) {
        float size = float(lut.get_width());
        color = lut.sample(smooth, clamp(encoded, 0.0f, 1.0f) * (size - 1.0f) / size + 0.5f / size).xyz;
    } else if (p.options.x == 3) {
        color = falseColor(luminance, p.values.y);
    } else {
        float3 x = max(float3(dot(p.row0.xyz, linear), dot(p.row1.xyz, linear), dot(p.row2.xyz, linear)), 0.0f) * 1.2f;
        x = min(x * (1.0f + x / 36.0f) / (1.0f + x), 1.0f); // měkké stlačení světel
        color = select(1.099f * pow(x, float3(0.45f)) - 0.099f, 4.5f * x, x < 0.018f);
    }

    if (p.options.z == 1) { // zvýraznění ostrých hran
        float2 d = 1.0f / float2(image.get_width(), image.get_height());
        float l = lumaOf(image.sample(smooth, uv - float2(d.x, 0.0f)).xyz);
        float r = lumaOf(image.sample(smooth, uv + float2(d.x, 0.0f)).xyz);
        float t = lumaOf(image.sample(smooth, uv - float2(0.0f, d.y)).xyz);
        float b = lumaOf(image.sample(smooth, uv + float2(0.0f, d.y)).xyz);
        float edge = length(float2(r - l, b - t));
        color = mix(color, float3(0.15f, 1.0f, 0.35f), smoothstep(0.05f, 0.09f, edge));
    }
    if (p.options.y == 1 && luminance >= p.values.x) { // běžící šrafy
        float stripe = fract((in.position.x + in.position.y) / 18.0f + p.values.w);
        color = stripe < 0.45f ? float3(0.0f) : color;
    }
    return float4(clamp(color, 0.0f, 1.0f), 1.0f);
}
