#include <metal_stdlib>
using namespace metal;

// Přehrávání a export hotových klipů. Vzhled je stejný jako v monitorFragment v Shaders.metal,
// při změně vzhledu je potřeba upravit obě místa.

// Musí odpovídat struktuře GalleryParams v GalleryRenderer.swift.
struct GalleryParams {
    float4 row0;    // matice gamut klipu -> Rec. 709
    float4 row1;
    float4 row2;
    float4 crop;    // výřez v otočeném (vzpřímeném) obrazu, v pixelech klipu: x, y, šířka, výška
    float4 target;  // x, y = rozměr výsledku; z, w = Kr a Kb výstupní matice YCbCr
    uint4 options;  // x = vzhled (0 log, 1 Rec.709, 2 LUT), y = otočení po 90°, z = 1 pro klip 4:2:0
    float4 extra;   // x = síla vzhledu 0-1, y = kde na displeji začíná vzhled při porovnání, 0 = všude,
                    // z = kolikrát je obraz stlačený anamorfotem, w = ztmavení okrajů
    float4 gains;   // zesílení červené, zelené a modré (už ne v clonách), w = kontrast
    float4 tone;    // x = stíny, y = světla v clonách, z = sytost, w = 1, když se korekce počítá
    float4 low;     // posun barev ve stínech, středu a světlech v clonách
    float4 mid;
    float4 high;
    float4 label;   // popisek ve výsledném obrazu: x, y, šířka, výška v pixelech, nulová šířka = žádný
};

struct GalleryVertexOut {
    float4 position [[position]];
    float2 uv;
};

static inline float galleryLogInverse(float p) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    if (p >= c * (rt - r0) * (rt - r0)) { return exp2((p - delta) / gamma) - beta; }
    return sqrt(max(p, 0.0f) / c) + r0;
}

// Bod ve vzpřímeném obrazu -> bod v uloženém snímku. Obojí v pixelech, střed pixelu leží na 0,5.
static inline float2 galleryToSource(float2 p, float2 size, uint quarterTurns) {
    switch (quarterTurns) {
        case 1: return float2(p.y, size.y - p.x);
        case 2: return size - p;
        case 3: return float2(size.x - p.y, p.x);
        default: return p;
    }
}

// YCbCr Rec. 2020 ve video rozsahu -> log RGB. Deset bitů leží v horních bitech 16bitového slova.
static inline float3 galleryDecode(texture2d<float> luma, texture2d<float> chroma, float2 p, bool halfHeight) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 size = float2(luma.get_width(), luma.get_height());
    float2 chromaSize = float2(chroma.get_width(), chroma.get_height());
    // Barva leží vodorovně na levém pixelu dvojice, svisle (jen u 4:2:0) uprostřed mezi řádky.
    float2 c = float2(p.x * 0.5f + 0.25f, halfHeight ? p.y * 0.5f : p.y);
    const float toCode = 65535.0f / 64.0f;
    float y = (luma.sample(smooth, p / size).r * toCode - 64.0f) / 876.0f;
    float2 cbcr = (chroma.sample(smooth, c / chromaSize).rg * toCode - 512.0f) / 896.0f;
    float r = y + 1.4746f * cbcr.y;
    float b = y + 1.8814f * cbcr.x;
    float g = (y - 0.2627f * r - 0.0593f * b) / 0.6780f;
    return float3(r, g, b);
}

// Log RGB v místě `p`. Při zmenšování se průměruje celá plocha výsledného pixelu, jinak by obraz zrnil.
static inline float3 galleryEncoded(texture2d<float> luma, texture2d<float> chroma,
                                    constant GalleryParams &params, float2 p) {
    // Klip z anamorfotu se ukazuje roztažený: řádky v souboru jsou nahuštěné k sobě.
    float2 size = float2(luma.get_width(), float(luma.get_height()) / params.extra.z);
    float2 footprint = params.crop.zw / params.target.xy;
    int taps = clamp(int(ceil(max(footprint.x, footprint.y) - 0.01f)), 1, 6);
    float3 sum = float3(0.0f);
    for (int j = 0; j < taps; j++) {
        for (int i = 0; i < taps; i++) {
            float2 shift = (float2(float(i), float(j)) + 0.5f) / float(taps) - 0.5f;
            float2 q = galleryToSource(p + shift * footprint, size, params.options.y);
            q.y *= params.extra.z;
            sum += galleryDecode(luma, chroma, q, params.options.z == 1u);
        }
    }
    return clamp(sum / float(taps * taps), 0.0f, 1.0f);
}

static inline float galleryLog(float r) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    if (r >= rt) { return gamma * log2(r + beta) + delta; }
    return r >= r0 ? c * (r - r0) * (r - r0) : 0.0f;
}

// Korekce klipu, stejný výpočet je v ClipGrade.swift. `uv` je místo ve výřezu kvůli ztmavení okrajů.
static inline float3 galleryGrade(float3 code, constant GalleryParams &params, float2 uv) {
    if (params.tone.w < 0.5f) { return code; }
    const float stop = 0.08550479f, grey = 0.48827246f;
    const float3 weights = float3(0.2627f, 0.6780f, 0.0593f);
    float3 v = float3(galleryLog(galleryLogInverse(code.x) * params.gains.x),
                      galleryLog(galleryLogInverse(code.y) * params.gains.y),
                      galleryLog(galleryLogInverse(code.z) * params.gains.z));
    v = grey + (v - grey) * params.gains.w;
    float s = (dot(v, weights) - grey) / stop;
    float dark = 1.0f - smoothstep(-3.0f, 0.0f, s), bright = smoothstep(0.0f, 3.0f, s);
    float inDark = (1.0f - smoothstep(-3.5f, -0.5f, s)) * smoothstep(-8.0f, -4.5f, s);
    float move = params.tone.x * inDark + params.tone.y * smoothstep(0.5f, 3.5f, s);
    float3 color = params.low.xyz * dark + params.mid.xyz * (1.0f - dark - bright) + params.high.xyz * bright;
    v += (color + move) * stop;
    float base = dot(v, weights);
    v = base + (v - base) * params.tone.z;
    float edge = length(uv * 2.0f - 1.0f) / 1.41421356f;
    v -= params.extra.w * 2.5f * stop * smoothstep(0.35f, 1.0f, edge);
    return clamp(v, 0.0f, 1.0f);
}

static inline float3 galleryStandard(float3 encoded, constant GalleryParams &params) {
    float3 linear = float3(galleryLogInverse(encoded.x), galleryLogInverse(encoded.y), galleryLogInverse(encoded.z));
    float3 x = float3(dot(params.row0.xyz, linear), dot(params.row1.xyz, linear), dot(params.row2.xyz, linear));
    x = max(x, 0.0f) * 1.2f;
    x = min(x * (1.0f + x / 36.0f) / (1.0f + x), 1.0f); // měkké stlačení světel
    float3 color = select(1.099f * pow(x, float3(0.45f)) - 0.099f, 4.5f * x, x < 0.018f);
    return clamp(color, 0.0f, 1.0f);
}

static inline float3 galleryLook(float3 encoded, texture3d<float> lut, constant GalleryParams &params) {
    if (params.options.x == 0u) { return encoded; }
    if (params.options.x == 1u) { return galleryStandard(encoded, params); }
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float size = float(lut.get_width());
    float3 color = clamp(lut.sample(smooth, encoded * (size - 1.0f) / size + 0.5f / size).xyz, 0.0f, 1.0f);
    if (params.extra.x >= 1.0f) { return color; }
    return mix(galleryStandard(encoded, params), color, params.extra.x);
}

// MARK: Displej

vertex GalleryVertexOut galleryVertex(uint id [[vertex_id]]) {
    float2 uv = float2(float(id & 1u), float(id >> 1u));
    GalleryVertexOut out;
    out.position = float4(uv.x * 2.0f - 1.0f, 1.0f - uv.y * 2.0f, 0.0f, 1.0f);
    out.uv = uv;
    return out;
}

fragment float4 galleryFragment(GalleryVertexOut in [[stage_in]],
                                texture2d<float> luma [[texture(0)]],
                                texture2d<float> chroma [[texture(1)]],
                                texture3d<float> lut [[texture(2)]],
                                constant GalleryParams &params [[buffer(0)]]) {
    float2 p = params.crop.xy + in.uv * params.crop.zw;
    float3 encoded = galleryEncoded(luma, chroma, params, p);
    if (params.extra.y > 0.0f) { // vlevo bez korekce a vzhledu, vpravo s nimi
        if (abs(in.uv.x - params.extra.y) < fwidth(in.uv.x) * 1.5f) { return float4(1.0f); }
        if (in.uv.x < params.extra.y) { return float4(galleryStandard(encoded, params), 1.0f); }
    }
    return float4(galleryLook(galleryGrade(encoded, params, in.uv), lut, params), 1.0f);
}

// MARK: Export

// 1. průchod: výřez klipu ve výsledné velikosti, vzpřímený a s hotovým vzhledem
kernel void galleryRender(texture2d<float> luma [[texture(0)]],
                          texture2d<float> chroma [[texture(1)]],
                          texture3d<float> lut [[texture(2)]],
                          texture2d<float, access::write> out [[texture(3)]],
                          texture2d<float, access::read> label [[texture(4)]],
                          constant GalleryParams &params [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    float2 uv = (float2(gid) + 0.5f) / params.target.xy;
    float3 encoded = galleryEncoded(luma, chroma, params, params.crop.xy + uv * params.crop.zw);
    float3 color = galleryLook(galleryGrade(encoded, params, uv), lut, params);
    float2 inside = float2(gid) - params.label.xy;
    if (params.label.z > 0.0f && all(inside >= 0.0f) && all(inside < params.label.zw)) {
        float4 text = label.read(uint2(inside)); // barva už je vynásobená krytím
        color = color * (1.0f - text.a) + text.rgb;
    }
    out.write(float4(color, 1.0f), gid);
}

static inline float galleryPack10(float code) { return clamp(rint(code), 4.0f, 1019.0f) * 64.0f / 65535.0f; }

// 2. průchod: RGB -> YCbCr 4:2:0 nebo 4:2:2 ve video rozsahu, matice podle Kr a Kb
kernel void galleryPack(texture2d<float, access::read> rgb [[texture(0)]],
                        texture2d<float, access::write> lumaOut [[texture(1)]],
                        texture2d<float, access::write> chromaOut [[texture(2)]],
                        constant GalleryParams &params [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= chromaOut.get_width() || gid.y >= chromaOut.get_height()) { return; }
    float kr = params.target.z, kb = params.target.w;
    float3 weights = float3(kr, 1.0f - kr - kb, kb);
    uint x = gid.x * 2u;
    uint right = min(x + 1u, rgb.get_width() - 1u);
    uint left = x == 0u ? 0u : x - 1u;

    uint rows = max(lumaOut.get_height() / chromaOut.get_height(), 1u);
    float3 sum = float3(0.0f);
    for (uint i = 0; i < rows; i++) {
        uint y = gid.y * rows + i;
        float3 a = rgb.read(uint2(left, y)).xyz;
        float3 b = rgb.read(uint2(x, y)).xyz;
        float3 c = rgb.read(uint2(right, y)).xyz;
        lumaOut.write(float4(galleryPack10(64.0f + 876.0f * dot(weights, b))), uint2(x, y));
        lumaOut.write(float4(galleryPack10(64.0f + 876.0f * dot(weights, c))), uint2(x + 1u, y));
        sum += 0.25f * a + 0.5f * b + 0.25f * c; // barva leží na levém pixelu dvojice
    }
    float3 mean = sum / float(rows);
    float y = dot(weights, mean);
    float cb = 512.0f + 896.0f * (mean.z - y) / (2.0f * (1.0f - kb));
    float cr = 512.0f + 896.0f * (mean.x - y) / (2.0f * (1.0f - kr));
    chromaOut.write(float4(galleryPack10(cb), galleryPack10(cr), 0.0f, 0.0f), gid);
}
