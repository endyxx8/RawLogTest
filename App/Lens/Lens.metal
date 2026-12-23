#include <metal_stdlib>
using namespace metal;

// Napodobený objektiv: hloubka ostrosti a anamorfot. Počítá se v lineárním světle ze záznamu v logu a výsledek
// se zase uloží do logu. Zrno a záře filmu přijdou až na hotový obraz, stejně jako by světlo prošlo sklem a dopadlo na film.

// Musí odpovídat struktuře LensParams v LensRenderer.swift.
struct LensParams {
    float4 size;     // x, y = plný obraz, z, w = poloviční
    uint4 layout;    // x = otočení po 90°, y = 1 pro 4:2:0, z = 1 když je v obrazu přední vrstva, w = 1 když je i překryv
    float4 blur;     // x = poloměr nekonečna v polovičních bodech, y = počet kroužků vzorků, z = počet lamel, w = zapnuto
    float4 shape;    // x, y = tvar kotoučku (anamorfot je užší), z = ořez na krajích, w = obroučka kotoučku
    float4 light;    // x = nejjasnější místo, y = barevný lem, z = práh odlesků, w = zesílení přepalů
    float4 streak;   // barva a síla pruhu
    float4 flare;    // x = odlesky, y = závoj, z = měkkost rohů, w = ztmavení rohů
    float4 warp;     // x = prohnutí, y, z = přiblížení vodorovně a svisle, w = barevné rozjetí v rozích
    float4 stored;   // x, y = rozměr uloženého snímku, z = stlačení skutečným anamorfotem
};

// Totéž co FilmParams v Shaders.metal, navíc `extra`.
struct LensFilm {
    float4 amount;
    float4 steps;
    float4 layers;
    float4 curve;
    float4 place;
    float4 flips;
    float4 apart;
    float4 red;
    float4 green;
    float4 blue;
    float4 extra;    // x = 1, když je zrno už v záznamu a chybí jen v rozmazaných místech, y, z = posun obrazu v bodech, w = změna jasu
};

constexpr sampler lensSmooth(filter::linear, mip_filter::linear, address::clamp_to_edge);

static inline float lensLog(float r) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    if (r >= rt) { return gamma * log2(r + beta) + delta; }
    return r >= r0 ? c * (r - r0) * (r - r0) : 0.0f;
}

static inline float3 lensLog(float3 v) { return float3(lensLog(v.x), lensLog(v.y), lensLog(v.z)); }

static inline float lensLinear(float p) {
    const float r0 = -0.05641088f, rt = 0.01f, c = 47.28711236f;
    const float beta = 0.00964052f, gamma = 0.08550479f, delta = 0.69336945f;
    if (p >= c * (rt - r0) * (rt - r0)) { return exp2((p - delta) / gamma) - beta; }
    return sqrt(max(p, 0.0f) / c) + r0;
}

static inline float lensLuma(float3 c) { return dot(c, float3(0.2627f, 0.6780f, 0.0593f)); }
static inline bool outside(uint2 gid, uint w, uint h) { return gid.x >= w || gid.y >= h; }

// MARK: Načtení

static inline float2 lensToStored(float2 p, float2 size, uint turns) {
    switch (turns) {
        case 1: return float2(p.y, size.y - p.x);
        case 2: return size - p;
        case 3: return float2(size.x - p.y, p.x);
        default: return p;
    }
}

// Uložený snímek -> vzpřímený obraz v lineárním světle.
kernel void lensLoad(texture2d<float> luma [[texture(0)]],
                     texture2d<float> chroma [[texture(1)]],
                     texture2d<float, access::write> out [[texture(2)]],
                     constant LensParams &p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 stored = float2(p.stored.x, p.stored.y / p.stored.z);
    float2 upright = (p.layout.x & 1u) == 1u ? stored.yx : stored;
    float2 step = upright / p.size.xy;
    int taps = clamp(int(ceil(max(step.x, step.y) - 0.01f)), 1, 4);
    float2 size = float2(luma.get_width(), luma.get_height()), chromaSize = float2(chroma.get_width(), chroma.get_height());
    float3 sum = float3(0.0f);
    const float toCode = 65535.0f / 64.0f;
    for (int j = 0; j < taps; j++) {
        for (int i = 0; i < taps; i++) {
            float2 at = (float2(gid) + (float2(float(i), float(j)) + 0.5f) / float(taps)) * step;
            float2 q = lensToStored(at, stored, p.layout.x);
            q.y *= p.stored.z;
            float2 c = float2(q.x * 0.5f + 0.25f, p.layout.y == 1u ? q.y * 0.5f : q.y);
            float y = (luma.sample(smooth, q / size).r * toCode - 64.0f) / 876.0f;
            float2 cc = (chroma.sample(smooth, c / chromaSize).rg * toCode - 512.0f) / 896.0f;
            float r = y + 1.4746f * cc.y, b = y + 1.8814f * cc.x;
            float3 code = clamp(float3(r, (y - 0.2627f * r - 0.0593f * b) / 0.6780f, b), 0.0f, 1.0f);
            sum += float3(lensLinear(code.x), lensLinear(code.y), lensLinear(code.z));
        }
    }
    out.write(float4(sum / float(taps * taps), 0.0f), gid); // alfa = kde je obraz rozmazaný, zatím nikde
}

// Totéž pro živý náhled, kde už obraz v logu na GPU je.
kernel void lensLoadLog(texture2d<float> image [[texture(0)]],
                        texture2d<float, access::write> out [[texture(1)]],
                        constant LensParams &p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 stored = p.stored.xy, upright = (p.layout.x & 1u) == 1u ? stored.yx : stored;
    float2 at = lensToStored((float2(gid) + 0.5f) * upright / p.size.xy, stored, p.layout.x);
    float3 code = clamp(image.sample(smooth, at / stored).xyz, 0.0f, 1.0f);
    out.write(float4(lensLinear(code.x), lensLinear(code.y), lensLinear(code.z), 0.0f), gid);
}

// Poloviční obraz a nejjasnější místo v něm.
kernel void lensHalf(texture2d<float> in [[texture(0)]],
                     texture2d<float, access::write> out [[texture(1)]],
                     device atomic_uint *peak [[buffer(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float3 c = in.sample(lensSmooth, (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height()), level(0.0f)).xyz;
    out.write(float4(c, 1.0f), gid);
    if ((gid.x & 1u) == 0u && (gid.y & 1u) == 0u) {
        uint v = uint(clamp(lensLog(max(c.x, max(c.y, c.z))), 0.0f, 1.0f) * 65535.0f);
        atomic_fetch_max_explicit(peak, v, memory_order_relaxed);
    }
}

// Barva malé přepálené lampy. Její střed je oříznutý do bíla, tenký okraj ale ne a barvu si nechal.
// Ve w je, jak moc se odhadu dá věřit.
static inline float4 lampColor(texture2d<float> in, float2 at, float2 size, float limit, float3 around) {
    float4 sum = float4(0.0f);
    for (int ring = 0; ring < 6; ring++) {
        float r = 1.5f + float(ring) * (1.0f + 0.12f * float(ring));
        int count = 8 + 4 * ring;
        for (int n = 0; n < count; n++) {
            float angle = (float(n) + 0.5f * float(ring & 1)) * 6.2831853f / float(count);
            float3 c = in.sample(lensSmooth, (at + r * float2(cos(angle), sin(angle))) / size, level(0.0f)).xyz;
            float3 extra = max(c - around, 0.0f); // odečte se to, co osvětluje okolí
            float top = max(c.x, max(c.y, c.z)), most = max(extra.x, max(extra.y, extra.z));
            float k = smoothstep(0.06f * limit, 0.12f * limit, top) * (1.0f - smoothstep(0.5f * limit, 0.6f * limit, top)) * most / max(top, 1e-4f);
            sum += float4(extra / max(most, 1e-4f), 1.0f) * k;
        }
    }
    float3 color = sum.xyz / max(sum.w, 1e-4f);
    return float4(color / max(max(color.x, max(color.y, color.z)), 1e-4f), smoothstep(0.3f, 1.5f, sum.w));
}

// Senzor silná světla ořízne. Skutečný objektiv by z nich udělal jasné kotoučky, proto se jim část jasu vrátí.
// Malým bodům hodně, velkým plochám (obloha, okno) skoro nic.
kernel void lensBright(texture2d<float> in [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant LensParams &p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height());
    float3 c = max(in.sample(lensSmooth, uv, level(0.0f)).xyz, 0.0f);
    float top = max(c.x, max(c.y, c.z));
    float3 wide = in.sample(lensSmooth, uv, level(6.0f)).xyz;
    float around = max(max(wide.x, max(wide.y, wide.z)), 0.02f);
    float near = smoothstep(0.55f * p.light.x, 0.92f * p.light.x, top) * smoothstep(1.5f, 3.0f, p.light.x);
    float alone = clamp((top / around - 1.5f) / 8.0f, 0.0f, 1.0f);
    if (near * alone > 0.01f) {
        float2 size = float2(in.get_width(), in.get_height());
        float4 lamp = lampColor(in, uv * size, size, p.light.x, wide);
        c = mix(c, top * lamp.xyz, 0.9f * near * alone * lamp.w);
    }
    out.write(float4(c * (1.0f + p.light.w * near * alone), 1.0f), gid);
}

// MARK: Vstup a výstup sítí

// Obraz pro síť v běžných barvách, tři kanály za sebou. `frame`: x, y = rozměr sítě, z, w = kolik z ní zabírá obraz.
kernel void lensNetInput(texture2d<float> image [[texture(0)]],
                         device half *out [[buffer(1)]],
                         constant float4 &frame [[buffer(2)]],
                         constant float4x4 &gamut [[buffer(3)]],
                         constant float4 &box [[buffer(4)]], // výřez obrazu, x, y, šířka a výška v podílech
                         uint2 gid [[thread_position_in_grid]]) {
    uint w = uint(frame.x), h = uint(frame.y);
    if (outside(gid, w, h)) { return; }
    float2 uv = box.xy + box.zw * min((float2(gid) + 0.5f) / frame.zw, 1.0f);
    float detail = max(log2(float(image.get_width()) * box.z / frame.z), 0.0f);
    float3 c = (gamut * float4(image.sample(lensSmooth, uv, level(detail)).xyz, 0.0f)).xyz;
    // Bez ořezu podle nejsvětlejšího kanálu by se barevná světla změnila v bílé skvrny.
    float3 x = max(c, 0.0f) * 1.2f;
    x = min(x * (1.0f + x / 36.0f) / (1.0f + x), 1.0f);
    x = select(1.055f * pow(x, float3(1.0f / 2.4f)) - 0.055f, 12.92f * x, x < 0.0031308f);
    uint i = gid.y * w + gid.x, area = w * h;
    out[i] = half(x.x);
    out[i + area] = half(x.y);
    out[i + 2u * area] = half(x.z);
}

// Trojhodnotový odhad ve velikosti sítě na vlasy.
kernel void lensNetTrimap(texture2d<float> trimap [[texture(0)]],
                          device half *out [[buffer(1)]],
                          constant float4 &frame [[buffer(2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    uint w = uint(frame.x), h = uint(frame.y);
    if (outside(gid, w, h)) { return; }
    float v = trimap.sample(lensSmooth, min((float2(gid) + 0.5f) / frame.zw, 1.0f), level(0.0f)).x;
    out[gid.y * w + gid.x] = v > 0.97f ? 1.0h : v < 0.03f ? 0.0h : 0.5h;
}

// Plynulé čtení z výstupu sítě, `at` je v jejích bodech.
static inline float lensMatte(device const half *matte, uint2 net, float2 at) {
    float2 p = clamp(at - 0.5f, float2(0.0f), float2(net) - 1.001f), t = fract(p);
    uint i = uint(p.y) * net.x + uint(p.x);
    float top = mix(float(matte[i]), float(matte[i + 1u]), t.x);
    float bottom = mix(float(matte[i + net.x]), float(matte[i + net.x + 1u]), t.x);
    return clamp(mix(top, bottom, t.y), 0.0f, 1.0f);
}

// Surové krytí ze sítě. Kde byl odhad jistý, platí odhad.
kernel void lensAlphaRaw(device const half *matte [[buffer(1)]],
                         constant float4 &frame [[buffer(2)]],
                         texture2d<float> trimap [[texture(0)]],
                         texture2d<float, access::write> out [[texture(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height());
    float v = trimap.sample(lensSmooth, uv, level(0.0f)).x;
    float a = v > 0.97f ? 1.0f : v < 0.03f ? 0.0f : lensMatte(matte, uint2(frame.xy), uv * frame.zw);
    out.write(float4(a), gid);
}

// Zpřesněný odhad pro druhý průchod: nejisté zůstane jen to, co první průchod opravdu našel jako vlasy nebo hranu.
kernel void lensNetTrimapFine(texture2d<float> trimap [[texture(0)]],
                              texture2d<float> alpha [[texture(1)]],
                              device half *out [[buffer(1)]],
                              constant float4 &frame [[buffer(2)]],
                              constant float4 &box [[buffer(4)]],
                              uint2 gid [[thread_position_in_grid]]) {
    uint w = uint(frame.x), h = uint(frame.y);
    if (outside(gid, w, h)) { return; }
    float2 uv = box.xy + box.zw * min((float2(gid) + 0.5f) / frame.zw, 1.0f);
    float v = trimap.sample(lensSmooth, uv, level(0.0f)).x;
    float result = v > 0.97f ? 1.0f : 0.0f;
    if (v >= 0.03f && v <= 0.97f) {
        float2 size = float2(alpha.get_width(), alpha.get_height());
        float reach = 0.0037f * max(size.x, size.y) / 3.0f, low = 1.0f, high = 0.0f;
        bool open = false;
        for (int y = -3; y <= 3; y++) {
            for (int x = -3; x <= 3; x++) {
                if (x * x + y * y > 10) { continue; }
                float a = alpha.sample(lensSmooth, uv + float2(x, y) * reach / size, level(1.0f)).x;
                open = open || (a > 0.08f && a < 0.97f);
                low = min(low, a);
                high = max(high, a);
            }
        }
        result = open || high - low > 0.5f ? 0.5f : step(0.5f, high);
    }
    out[gid.y * w + gid.x] = half(result);
}

// Spojí oba průchody. Výřez kolem hlavy na okrajích plynule přejde do výsledku z celého obrazu.
kernel void lensAlphaMerge(device const half *matte [[buffer(1)]],
                           constant float4 &frame [[buffer(2)]],
                           device const half *sure [[buffer(3)]],
                           constant float4 &box [[buffer(4)]],
                           texture2d<float, access::read> whole [[texture(0)]],
                           texture2d<float, access::write> out [[texture(1)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height()), q = (uv - box.xy) / box.zw;
    float a = whole.read(gid).x;
    if (all(q >= 0.0f) && all(q <= 1.0f)) {
        uint2 net = uint2(frame.xy), at = min(uint2(q * frame.zw), net - 1u);
        float known = float(sure[at.y * net.x + at.x]);
        float fine = known > 0.75f ? 1.0f : known < 0.25f ? 0.0f : lensMatte(matte, net, q * frame.zw);
        // Kde výřez končí na kraji obrazu, tam se nepřechází.
        float2 before = select(q / 0.08f, float2(1.0f), box.xy < 0.001f);
        float2 after = select((1.0f - q) / 0.08f, float2(1.0f), box.xy + box.zw > 0.999f);
        float2 inside = clamp(min(before, after), 0.0f, 1.0f);
        a = mix(a, fine, smoothstep(0.0f, 1.0f, min(inside.x, inside.y)));
    }
    out.write(float4(a), gid);
}

// Rychlý náhled bez sítě na vlasy: vnitřek vrstvy podle hloubky, hranu pak dotáhne obraz sám.
kernel void lensAlphaFast(texture2d<float> trimap [[texture(0)]],
                          texture2d<float> away [[texture(1)]],
                          texture2d<float, access::write> out [[texture(2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height());
    float inside = step(0.3f, trimap.sample(lensSmooth, uv, level(0.0f)).x);
    out.write(float4(inside * (1.0f - smoothstep(0.0f, 0.06f, away.sample(lensSmooth, uv, level(0.0f)).x))), gid);
}

// Slabé stopy daleko od hrany bývají kresba pozadí (spáry cihel), ne vlas.
kernel void lensAlphaClean(texture2d<float> raw [[texture(0)]],
                           texture2d<float> away [[texture(1)]],
                           texture2d<float> before [[texture(2)]],
                           texture2d<float> flow [[texture(3)]],
                           texture2d<float, access::write> out [[texture(4)]],
                           constant float2 &amount [[buffer(1)]], // x = klid mezi snímky, y = síla čištění
                           uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 size = float2(out.get_width(), out.get_height()), uv = (float2(gid) + 0.5f) / size;
    float a = raw.read(gid).x;
    float d = away.sample(lensSmooth, uv, level(0.0f)).x;
    float dense = raw.sample(lensSmooth, uv, level(log2(0.034f * size.y))).x;
    dense = smoothstep(0.05f, 0.27f, dense);
    float low = d > 0.0f ? (0.04f + 0.08f * d + 0.24f * (1.0f - dense)) * amount.y : 0.0f, steady = amount.x;
    if (a > 0.0f && a < 1.0f) { a = clamp((a - low) / (0.97f - low), 0.0f, 1.0f); }
    if (steady > 0.0f) {
        // Vlasy se mezi snímky nesmějí třepat: malé rozdíly proti posunutému minulému snímku se zprůměrují.
        float old = before.sample(lensSmooth, uv + flow.sample(lensSmooth, uv, level(0.0f)).xy, level(0.0f)).x;
        a = mix(a, old, steady * (1.0f - smoothstep(0.10f, 0.35f, abs(a - old))));
    }
    out.write(float4(a), gid);
}

// MARK: Jemná hrana

// Krytí jako přímka závislá na jasu obrazu v malém okolí. V plném rozlišení pak vyjde kresba jednotlivých vlasů.
kernel void lensGuide(texture2d<float> alpha [[texture(0)]],
                      texture2d<float> image [[texture(1)]],
                      texture2d<float, access::write> out [[texture(2)]],
                      constant int &reach [[buffer(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    int2 last = int2(int(alpha.get_width()) - 1, int(alpha.get_height()) - 1);
    float2 size = float2(alpha.get_width(), alpha.get_height());
    float detail = max(log2(float(image.get_width()) / size.x), 0.0f);
    float s = 0.0f, sa = 0.0f, si = 0.0f, sii = 0.0f, sia = 0.0f;
    for (int y = -reach; y <= reach; y++) {
        for (int x = -reach; x <= reach; x++) {
            int2 q = clamp(int2(gid) + int2(x, y), int2(0), last);
            float a = alpha.read(uint2(q)).x;
            float i = lensLog(lensLuma(image.sample(lensSmooth, (float2(q) + 0.5f) / size, level(detail)).xyz));
            s += 1.0f; sa += a; si += i; sii += i * i; sia += i * a;
        }
    }
    float mi = si / s, ma = sa / s;
    float k = (sia / s - mi * ma) / (sii / s - mi * mi + 2e-4f);
    out.write(float4(k, ma - k * mi, 0.0f, 0.0f), gid);
}

kernel void lensGuideSoft(texture2d<float, access::read> in [[texture(0)]],
                          texture2d<float, access::write> out [[texture(1)]],
                          constant int &reach [[buffer(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    int2 last = int2(int(in.get_width()) - 1, int(in.get_height()) - 1);
    float2 sum = float2(0.0f);
    for (int y = -reach; y <= reach; y++) {
        for (int x = -reach; x <= reach; x++) { sum += in.read(uint2(clamp(int2(gid) + int2(x, y), int2(0), last))).xy; }
    }
    float n = float((2 * reach + 1) * (2 * reach + 1));
    out.write(float4(sum / n, 0.0f, 0.0f), gid);
}

static inline float fineAlpha(texture2d<float> guide, texture2d<float> alpha, float2 uv, float3 color) {
    float base = alpha.sample(lensSmooth, uv, level(0.0f)).x;
    float2 line = guide.sample(lensSmooth, uv, level(0.0f)).xy;
    float a = clamp(line.x * lensLog(lensLuma(color)) + line.y, 0.0f, 1.0f);
    // V jistých místech nesmí šum udělat díry.
    return base > 0.995f ? 1.0f : base < 0.005f ? 0.0f : mix(base, a, 0.8f);
}

// MARK: Barvy vrstev

// Popředí F a pozadí B tak, aby krytí · F + (1 − krytí) · B dalo obraz a obě barvy byly hladké.
// Počítá se od nejmenšího rozlišení, díky tomu se zároveň doplní pozadí schované za osobou.
kernel void lensPaint(texture2d<float> image [[texture(0)]],
                      texture2d<float> alpha [[texture(1)]],
                      texture2d<float> frontIn [[texture(2)]],
                      texture2d<float> backIn [[texture(3)]],
                      texture2d<float, access::write> frontOut [[texture(4)]],
                      texture2d<float, access::write> backOut [[texture(5)]],
                      constant uint &first [[buffer(1)]],
                      uint2 gid [[thread_position_in_grid]]) {
    uint w = frontOut.get_width(), h = frontOut.get_height();
    if (outside(gid, w, h)) { return; }
    float2 size = float2(w, h), uv = (float2(gid) + 0.5f) / size;
    float imageLevel = max(log2(float(image.get_width()) / size.x), 0.0f);
    float alphaLevel = max(log2(float(alpha.get_width()) / size.x), 0.0f);
    float3 i = image.sample(lensSmooth, uv, level(imageLevel)).xyz;
    float a = alpha.sample(lensSmooth, uv, level(alphaLevel)).x;
    if (first == 2u) { // nejmenší obrázek začíná z jistých míst
        frontOut.write(float4(i, 1.0f), gid);
        backOut.write(float4(i, 1.0f), gid);
        return;
    }
    const float2 around[4] = { float2(-1, 0), float2(1, 0), float2(0, -1), float2(0, 1) };
    float3 mf = float3(0.0f), mb = float3(0.0f);
    float total = 0.0f;
    // Na začátku úrovně je vstup z menšího obrázku, proto se čte přes souřadnice 0–1.
    for (int n = 0; n < 4; n++) {
        float2 q = uv + around[n] / size;
        float k = 1e-3f + 0.6f * abs(alpha.sample(lensSmooth, q, level(alphaLevel)).x - a);
        mf += k * frontIn.sample(lensSmooth, q, level(0.0f)).xyz;
        mb += k * backIn.sample(lensSmooth, q, level(0.0f)).xyz;
        total += k;
    }
    mf /= total;
    mb /= total;
    float3 e = i - a * mf - (1.0f - a) * mb;
    float q = a * a + (1.0f - a) * (1.0f - a) + total * 0.02f;
    frontOut.write(float4(max(mf + a * e / q, 0.0f), 1.0f), gid);
    backOut.write(float4(max(mb + (1.0f - a) * e / q, 0.0f), 1.0f), gid);
}

// Rozdělí poloviční obraz na přední vrstvu (barva už vynásobená krytím) a to, co je za ní.
kernel void lensSplit(texture2d<float> image [[texture(0)]],
                      texture2d<float> alpha [[texture(1)]],
                      texture2d<float> guide [[texture(2)]],
                      texture2d<float> backColor [[texture(3)]],
                      texture2d<float, access::write> front [[texture(4)]],
                      texture2d<float, access::write> back [[texture(5)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, front.get_width(), front.get_height())) { return; }
    float2 uv = (float2(gid) + 0.5f) / float2(front.get_width(), front.get_height());
    float3 i = image.sample(lensSmooth, uv, level(0.0f)).xyz;
    float a = fineAlpha(guide, alpha, uv, i);
    float3 b = backColor.sample(lensSmooth, uv, level(0.0f)).xyz;
    front.write(float4(max(i - (1.0f - a) * b, 0.0f) * step(0.001f, a), a), gid);
    // Těsné okolí hrany je lehce obarvené popředím, proto se bere odhad i kousek za ní.
    float near = max(a, alpha.sample(lensSmooth, uv, level(2.0f)).x);
    back.write(float4(mix(i, b, smoothstep(0.01f, 0.15f, near)), 1.0f), gid);
}

// MARK: Rozostření

// Každý bod scény svítí do svého kotoučku. Pro výsledný bod se projdou všechny zdroje, jejichž kotouček sem dosáhne.
// Velké kotoučky berou zmenšený obraz, takže nikde není vidět zrnění ze vzorků.
kernel void lensBlur(texture2d<float> image [[texture(0)]],
                     texture2d<float> radius [[texture(1)]],
                     texture2d<float> reach [[texture(2)]],
                     texture2d<float, access::write> out [[texture(3)]],
                     constant LensParams &p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    uint w = out.get_width(), h = out.get_height();
    if (outside(gid, w, h)) { return; }
    float2 size = float2(w, h), at = float2(gid) + 0.5f, uv = at / size;
    float own = radius.sample(lensSmooth, uv, level(0.0f)).x * p.blur.x;
    float far = max(reach.sample(lensSmooth, uv, level(0.0f)).x * p.blur.x, abs(own));
    if (far < 0.35f) { out.write(image.sample(lensSmooth, uv, level(0.0f)), gid); return; }

    // Velké kotoučky ve 4K potřebují víc kruhů, jinak by v nich byl vidět vzorek. Při přehrávání stačí málo.
    float most = p.blur.y > 8.0f ? max(p.blur.y, min(far / 4.0f, 22.0f)) : p.blur.y;
    float rings = clamp(ceil(far), 2.0f, ceil(most));
    float spacing = (far + 0.5f) / rings;
    float detail = max(log2(spacing * mix(0.85f, 1.4f, smoothstep(1.0f, 2.0f, spacing))), 0.0f);
    float2 place = (at - 0.5f * size) / (0.5f * length(size));
    float4 sum = float4(0.0f), over = float4(0.0f), behind = float4(0.0f);
    float3 weightSum = float3(0.0f), nearSum = float3(0.0f), behindSum = float3(0.0f);
    float total = 0.0f, nearTotal = 0.0f, inside = 0.0f, insideFar = 0.0f;
    float ownSize = max(abs(own), 0.5f);
    float blades = p.blur.z;

    for (float ring = 0.0f; ring <= rings; ring += 1.0f) {
        int count = ring < 0.5f ? 1 : int(ring) * 6;
        for (int n = 0; n < count; n++) {
            float angle = (float(n) + 0.5f * fmod(ring, 2.0f)) * 6.2831853f / float(count);
            float2 unit = float2(cos(angle), sin(angle)); // v kružnici, tvar kotoučku se přidá až teď
            float2 q = (at + unit * ring * spacing * p.shape.xy) / size;
            float r = radius.sample(lensSmooth, q, level(0.0f)).x * p.blur.x;
            float size1 = abs(r);
            float R = max(size1, 0.5f), d = ring * spacing;
            if (blades > 0.5f) { // lamely clony, hrany mírně zaoblené
                float sector = 6.2831853f / blades, inner = fmod(angle + 0.3f, sector) - 0.5f * sector;
                float polygon = cos(0.5f * sector) / cos(inner);
                d /= mix(1.0f, polygon, 0.55f);
            }
            float soft = max(spacing * 0.6f, 0.5f);
            // Barvy lámou různě: za rovinou má kotouček zelený okraj, před ní fialový.
            float shift = p.light.y * 0.035f * sign(r);
            float3 k = clamp((R * float3(1.0f - shift, 1.0f + shift, 1.0f - shift) + 0.5f * soft - d) / soft, 0.0f, 1.0f);
            // Kolik vlastního kotoučku vidí za hranu bližší věci, tolik je tu vidět vzdálenější vrstva.
            float mine = clamp((ownSize + 0.5f * soft - d) / soft, 0.0f, 1.0f) * (ring < 0.5f ? 0.75f : 1.0f);
            if (k.y + k.x + mine <= 0.0f) { continue; }
            if (p.shape.z > 0.0f && R > 1.0f) { // tubus objektivu ořízne kotoučky na krajích do kočičího oka
                float2 e = unit * (d / R) * (r > 0.0f ? 1.0f : -1.0f) + place * p.shape.z;
                k *= clamp((1.0f - length(e)) * R / soft + 0.5f, 0.0f, 1.0f);
            }
            float u = min(d / R, 1.0f);
            k *= max(1.0f + p.shape.w * (r > 0.0f ? 1.0f : -1.0f) * (2.0f * u * u - 1.0f), 0.0f);
            float area = (ring < 0.5f ? 0.75f : 1.0f) / (R * R);
            float4 c = image.sample(lensSmooth, q, level(size1 < 1.0f ? 0.0f : detail));
            float3 wk = k * area;
            total += wk.y;
            float closer = size1 > 1.0f ? clamp((own - r - 1.5f) / 1.5f, 0.0f, 1.0f) : 0.0f;
            if (closer > 0.0f) {
                over += float4(c.xyz * wk, c.a * wk.y) * closer;
                nearSum += c.a * wk * closer;
                nearTotal += wk.y * closer;
            }
            float beyond = clamp((r - own - 1.5f) / 1.5f, 0.0f, 1.0f);
            inside += mine * c.a;
            insideFar += mine * c.a * beyond;
            behind += float4(c.xyz * wk, c.a * wk.y) * beyond;
            behindSum += c.a * wk * beyond;
            float same = 1.0f - max(closer, beyond);
            sum += float4(c.xyz * wk, c.a * wk.y) * same;
            weightSum += c.a * wk * same;
        }
    }
    // Rozmazaná bližší věc zakryje vzdálenější podle toho, kolik jejích kotoučků sem dopadlo.
    float cover = clamp(nearTotal * spacing * spacing / 3.14159265f, 0.0f, 1.0f);
    float3 base = sum.xyz / max(weightSum, 1e-6f), close = over.xyz / max(nearSum, 1e-6f);
    float open = behind.a > 1e-6f ? clamp(insideFar / max(inside, 1e-6f), 0.0f, 1.0f) : 0.0f;
    if (sum.a <= 1e-6f) { open = 1.0f; }
    base = mix(base, behind.xyz / max(behindSum, 1e-6f), open);
    if (sum.a + behind.a <= 1e-6f) { cover = over.a > 1e-6f ? 1.0f : 0.0f; }
    float a = total > 0.0f ? clamp((sum.a + behind.a + over.a) / total, 0.0f, 1.0f) : 0.0f;
    out.write(float4(mix(base, close, cover) * a, a), gid);
}

// Málo rozostřená místa se počítají přímo v plném rozlišení, jinak by ztratila kresbu.
static inline float3 fineBlur(texture2d<float> image, float2 uv, float2 size, float r, float2 shape) {
    if (r < 0.45f) { return image.sample(lensSmooth, uv, level(0.0f)).xyz; }
    float3 sum = image.sample(lensSmooth, uv, level(0.0f)).xyz;
    float total = 1.0f;
    for (int ring = 1; ring <= 3; ring++) {
        for (int n = 0; n < ring * 6; n++) {
            float angle = float(n) * 6.2831853f / float(ring * 6);
            float2 q = uv + float2(cos(angle), sin(angle)) * (r * float(ring) / 3.0f) * shape / size;
            sum += image.sample(lensSmooth, q, level(0.0f)).xyz;
            total += 1.0f;
        }
    }
    return sum / total;
}

// Složí vrstvy zezadu dopředu. Do alfy zapíše, jak moc je bod rozostřený (0 ostrý, 1 rozmazaný).
kernel void lensCompose(texture2d<float> sharp [[texture(0)]],
                        texture2d<float> backBlur [[texture(1)]],
                        texture2d<float> backRadius [[texture(2)]],
                        texture2d<float> backColor [[texture(3)]],
                        texture2d<float> frontBlur [[texture(4)]],
                        texture2d<float> frontRadius [[texture(5)]],
                        texture2d<float> alpha [[texture(6)]],
                        texture2d<float> guide [[texture(7)]],
                        texture2d<float> overBlur [[texture(8)]],
                        texture2d<float> overAlpha [[texture(9)]],
                        texture2d<float> rest [[texture(10)]],
                        texture2d<float, access::write> out [[texture(11)]],
                        constant LensParams &p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 size = p.size.xy, uv = (float2(gid) + 0.5f) / size;
    float3 i = sharp.sample(lensSmooth, uv, level(0.0f)).xyz;
    if (p.layout.w == 1u) { // pod překrývající věcí se bere doplněný obraz
        float over = overAlpha.sample(lensSmooth, uv, level(1.0f)).x;
        i = mix(i, rest.sample(lensSmooth, uv, level(0.0f)).xyz, smoothstep(0.0f, 0.15f, over));
    }
    float scale = size.x / p.size.z; // plné body na poloviční
    float rb = abs(backRadius.sample(lensSmooth, uv, level(0.0f)).x) * p.blur.x * scale;
    float a = 0.0f;
    float3 hidden = i;
    if (p.layout.z == 1u) {
        a = fineAlpha(guide, alpha, uv, i);
        hidden = backColor.sample(lensSmooth, uv, level(0.0f)).xyz;
    }
    float3 back = backBlur.sample(lensSmooth, uv, level(0.0f)).xyz;
    float smooth = smoothstep(2.0f, 4.0f, rb);
    if (smooth < 1.0f) {
        float edge = p.layout.z == 1u ? smoothstep(0.01f, 0.15f, max(a, alpha.sample(lensSmooth, uv, level(2.0f)).x)) : 0.0f;
        float3 fine = mix(fineBlur(sharp, uv, size, rb, p.shape.xy), hidden, edge);
        back = mix(fine, back, smooth);
    }
    float3 color = back;
    float soft = smoothstep(0.6f, 3.0f, rb);
    if (p.layout.z == 1u) {
        float rf = abs(frontRadius.sample(lensSmooth, uv, level(0.0f)).x) * p.blur.x * scale;
        float4 blurred = frontBlur.sample(lensSmooth, uv, level(0.0f));
        float t = smoothstep(1.2f, 3.5f, rf);
        float4 fine = float4(max(i - (1.0f - a) * hidden, 0.0f) * step(0.001f, a), a);
        float4 front = mix(fine, blurred, t);
        color = front.xyz + (1.0f - front.a) * back;
        soft = mix(soft, smoothstep(0.6f, 3.0f, rf), front.a);
    }
    if (p.layout.w == 1u) {
        float4 over = overBlur.sample(lensSmooth, uv, level(0.0f));
        color = over.xyz + (1.0f - over.a) * color;
        soft = mix(soft, 1.0f, over.a);
    }
    out.write(float4(color, soft), gid);
}

// MARK: Závěrka

// Malý šedý obraz pro hledání pohybu, vzpřímený.
kernel void lensGray(texture2d<float> luma [[texture(0)]],
                     texture2d<float, access::write> out [[texture(1)]],
                     constant LensParams &p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 stored = float2(p.stored.x, p.stored.y / p.stored.z);
    float2 upright = (p.layout.x & 1u) == 1u ? stored.yx : stored;
    float2 step = upright / float2(out.get_width(), out.get_height()), size = float2(luma.get_width(), luma.get_height());
    int taps = clamp(int(ceil(max(step.x, step.y) * 0.5f)), 1, 4);
    float sum = 0.0f;
    for (int j = 0; j < taps; j++) {
        for (int i = 0; i < taps; i++) {
            float2 at = (float2(gid) + (float2(float(i), float(j)) + 0.5f) / float(taps)) * step;
            float2 q = lensToStored(at, stored, p.layout.x);
            q.y *= p.stored.z;
            sum += (luma.sample(smooth, q / size).r * 65535.0f / 64.0f - 64.0f) / 876.0f;
        }
    }
    out.write(float4(clamp((sum / float(taps * taps) - 0.05f) * 1.15f, 0.0f, 1.0f)), gid);
}

// Neostrost pohybem: průměr světla podél dráhy, kterou bod urazí za dobu otevřené závěrky, se středem v tomhle snímku.
// `open`: x = podíl snímku, kdy je otevřeno, y = nejdelší stopa v podílu šířky, z = nejvíc vzorků, w = bodů záznamu na bod obrazu.
kernel void lensShutter(texture2d<float> image [[texture(0)]],
                        texture2d<float> motion [[texture(1)]],
                        texture2d<float, access::write> out [[texture(2)]],
                        constant LensParams &p [[buffer(0)]],
                        constant float4 &open [[buffer(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 size = p.size.xy, uv = (float2(gid) + 0.5f) / size;
    float4 own = image.read(gid);
    float2 path = motion.sample(lensSmooth, uv, level(0.0f)).xy * open.x;
    float trail = length(path * size), most = open.y * size.x;
    if (trail < 0.75f) { out.write(own, gid); return; }
    if (trail > most) { path *= most / trail; trail = most; }
    float count = clamp(ceil(trail / 1.5f), 3.0f, open.z);
    // Každý bod začíná jinde, dlouhá stopa by se jinak rozpadla na jednotlivé kopie.
    float shift = fract(52.9829189f * fract(dot(float2(gid), float2(0.06711056f, 0.00583715f)))) - 0.5f;
    float4 sum = float4(0.0f);
    for (float i = 0.0f; i < count; i += 1.0f) {
        sum += image.sample(lensSmooth, uv + path * ((i + 0.5f + shift) / count - 0.5f), level(0.0f));
    }
    sum /= count;
    // Zrno ze záznamu se podél stopy zprůměrovalo, na konci se tu doplní nové. Zrno filmu se totiž pohybem nerozmaže.
    sum.a = max(sum.a, smoothstep(1.0f, 8.0f, trail * open.w));
    out.write(mix(own, sum, smoothstep(0.75f, 1.5f, trail)), gid);
}

// MARK: Anamorfot

static inline float lampAt(texture2d<float> image, float2 uv, float limit) {
    if (uv.y < 0.0f || uv.y > 1.0f) { return 0.0f; }
    float3 c = image.sample(lensSmooth, uv, level(2.0f)).xyz;
    float top = max(c.x, max(c.y, c.z));
    return clamp(4.0f * (top - limit) / max(top, 1e-4f), 0.0f, 1.0f);
}

// Kolik světla dá místo do pruhu. Přepálená skvrna kolem slunce je mnohem větší než slunce samo, a pruh dělá jen ono:
// světlo se proto soustředí do svislého středu skvrny. Okno nebo obloha pruh nemají, zbude z nich slabý závoj.
static inline float lampCore(texture2d<float> image, float2 uv, float limit) {
    const int steps = 24;
    const float stride = 0.15f / float(steps);
    float2 run = float2(0.0f);
    for (int side = 0; side < 2; side++) {
        float on = 1.0f;
        for (int i = 1; i <= steps && on > 0.02f; i++) {
            on *= lampAt(image, uv + float2(0.0f, (side == 0 ? -1.0f : 1.0f) * float(i) * stride), limit);
            run[side] += on;
        }
    }
    float both = run.x + run.y;
    float centre = 1.0f - abs(run.x - run.y) / max(both, 1e-3f);
    float edge = clamp(2.0f * min(run.x, run.y) / float(steps), 0.0f, 1.0f);
    float small = 1.0f + clamp((both - 1.0f) / 3.0f, 0.0f, 1.0f) * (0.3f + 5.0f * pow(centre, 10.0f) - 1.0f);
    float large = 0.12f * edge * edge * (3.0f - 2.0f * edge);
    return mix(small, large, clamp((both - 0.7f * float(steps)) / (0.6f * float(steps)), 0.0f, 1.0f));
}

// Světla, ze kterých vznikají odlesky. Vodorovně osmina, svisle polovina: pruh je dlouhý, ale tenký.
kernel void lensLights(texture2d<float> image [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant LensParams &p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 size = float2(out.get_width(), out.get_height());
    float3 sum = float3(0.0f);
    for (int n = 0; n < 4; n++) {
        float2 uv = (float2(gid) + float2((float(n) + 0.5f) / 4.0f, 0.5f)) / size;
        float3 c = max(image.sample(lensSmooth, uv, level(0.0f)).xyz, 0.0f);
        float top = max(c.x, max(c.y, c.z));
        float k = clamp((top - p.light.z) / max(top, 1e-4f), 0.0f, 1.0f);
        sum += c * k * k;
    }
    if (sum.x + sum.y + sum.z > 0.0f) { sum *= lampCore(image, (float2(gid) + 0.5f) / size, p.light.z); }
    out.write(float4(sum * 0.25f, 1.0f), gid);
}

kernel void lensStreak(texture2d<float, access::read> in [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant LensParams &p [[buffer(0)]],
                       constant float *profile [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    uint w = in.get_width();
    if (outside(gid, w, in.get_height())) { return; }
    float3 sum = float3(0.0f);
    for (uint x = 0; x < w; x++) {
        float3 light = in.read(uint2(x, gid.y)).xyz;
        if (light.x + light.y + light.z <= 0.0f) { continue; }
        // Změřeno na skutečných anamorfotech: delší strana pruhu vede od světla přes střed obrazu.
        float off = tanh(((float(x) + 0.5f) / float(w) - 0.5f) / 0.103f) * 0.77f;
        float d = abs(float(x) - float(gid.x)) / (gid.x < x ? 1.0f + off : 1.0f - off);
        if (d >= float(w - 1)) { continue; }
        uint i = uint(d);
        float k = mix(profile[i], profile[i + 1], d - float(i));
        // U světla má pruh ještě jeho barvu, dál zůstane jen to, co odráží vrstva na skle.
        float3 tint = mix(p.streak.xyz, float3(1.0f), 0.35f * (1.0f - smoothstep(0.0f, 0.35f, d / float(w))));
        sum += light * tint * k;
    }
    out.write(float4(sum, 1.0f), gid);
}

// Musí odpovídat struktuře GhostParams v LensRenderer.swift.
struct GhostParams {
    float4 place; // x, y = násobek polohy, z, w = poloviční velikost v podílu šířky
    float4 color; // w = síla
};

// Odlesky: převrácené rozmazané obrazy světel, jejich tvar je obraz clony roztažený válcovým sklem.
kernel void lensGhosts(texture2d<float> lights [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant LensParams &p [[buffer(0)]],
                       constant GhostParams *ghosts [[buffer(1)]],
                       constant uint &count [[buffer(2)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 size = float2(out.get_width(), out.get_height());
    float aspect = p.size.x / p.size.y;
    float2 at = (float2(gid) + 0.5f) / size - 0.5f;
    float3 sum = float3(0.0f);
    for (uint g = 0; g < count; g++) {
        float2 half1 = ghosts[g].place.zw * float2(1.0f, aspect);
        // Vzorky pokrývají celý odlesk, zmenšený obraz světel mezi nimi nenechá mezery.
        float2 reach = half1 / abs(ghosts[g].place.xy);
        float detail = log2(max(max(reach.x * float(lights.get_width()), reach.y * float(lights.get_height())) * 0.25f, 1.0f));
        float3 part = float3(0.0f);
        float weight = 0.0f;
        for (int ring = 0; ring <= 4; ring++) {
            int n = ring == 0 ? 1 : ring * 6;
            for (int k = 0; k < n; k++) {
                float angle = (float(k) + 0.5f * float(ring & 1)) * 6.2831853f / float(n);
                float u = float(ring) / 4.0f;
                float2 q = (at + float2(cos(angle), sin(angle)) * u * half1) / ghosts[g].place.xy;
                float shade = 0.7f + 0.6f * u * u; // okraj odlesku bývá o něco jasnější
                weight += shade;
                if (all(abs(q) < 0.5f)) { part += lights.sample(lensSmooth, q + 0.5f, level(detail)).xyz * shade; }
            }
        }
        // Celková energie světla se rozprostře po ploše odlesku.
        float spread = 1.0f / (abs(ghosts[g].place.x * ghosts[g].place.y) + 0.05f);
        sum += part / weight * ghosts[g].color.xyz * ghosts[g].color.w * min(spread, 4.0f);
    }
    out.write(float4(sum, 1.0f), gid);
}

// Světla pro záři filmu, stejný práh jako glowSource v Shaders.metal.
kernel void lensGlow(texture2d<float> image [[texture(0)]],
                     texture2d<float, access::write> out [[texture(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, out.get_width(), out.get_height())) { return; }
    float2 size = float2(out.get_width(), out.get_height());
    float3 light = float3(0.0f);
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            light += image.sample(lensSmooth, (float2(gid) + (float2(float(x), float(y)) + 0.5f) / 4.0f) / size, level(0.0f)).xyz;
        }
    }
    light /= 16.0f;
    float over = clamp(max(light.x, max(light.y, light.z)) - 0.9f, 0.0f, 6.0f);
    over *= 1.0f + 0.25f * over;
    out.write(float4(over, over, 0.0f, 1.0f), gid);
}

// MARK: Dokončení

// Ostré převzorkování (Catmull-Rom), aby prohnutí obrazu neubralo kresbu.
static inline float4 crisp(texture2d<float> image, float2 uv, float2 size) {
    float2 p = uv * size - 0.5f, f = fract(p), base = floor(p) + 0.5f;
    float2 w0 = f * (-0.5f + f * (1.0f - 0.5f * f)), w1 = 1.0f + f * f * (-2.5f + 1.5f * f);
    float2 w2 = f * (0.5f + f * (2.0f - 1.5f * f)), w3 = f * f * (-0.5f + 0.5f * f);
    float2 w12 = w1 + w2, o12 = w2 / w12;
    float2 a = (base - 1.0f) / size, b = (base + o12) / size, c = (base + 2.0f) / size;
    float4 s = image.sample(lensSmooth, float2(b.x, b.y), level(0.0f)) * w12.x * w12.y;
    s += image.sample(lensSmooth, float2(a.x, b.y), level(0.0f)) * w0.x * w12.y;
    s += image.sample(lensSmooth, float2(c.x, b.y), level(0.0f)) * w3.x * w12.y;
    s += image.sample(lensSmooth, float2(b.x, a.y), level(0.0f)) * w12.x * w0.y;
    s += image.sample(lensSmooth, float2(b.x, c.y), level(0.0f)) * w12.x * w3.y;
    float n = w12.x * w12.y + (w0.x + w3.x) * w12.y + w12.x * (w0.y + w3.y);
    return s / n;
}

static inline float3 lensLayers(float4 t, float apart) {
    float3 own = float3(t.z, -0.5f * (t.z + t.w), t.w);
    return (t.x + apart * own) / sqrt(1.0f + apart * apart * float3(1.0f, 0.5f, 1.0f));
}

static inline float3 lensGrainCurve(float3 encoded, constant LensFilm &film) {
    float3 base = 0.75f + 0.25f * smoothstep(0.06f, 0.20f, encoded);
    float3 low = smoothstep(0.10f, 0.22f, encoded) * (1.0f - smoothstep(0.27f, 0.47f, encoded));
    float3 high = smoothstep(film.curve.z, film.curve.w, encoded);
    return base * (1.0f + film.curve.x * low) * (1.0f - film.curve.y * high);
}

kernel void lensFinish(texture2d<float> image [[texture(0)]],
                       texture2d<float> streak [[texture(1)]],
                       texture2d<float> ghosts [[texture(2)]],
                       texture2d<float> wide [[texture(3)]],
                       texture2d<float> glow [[texture(4)]],
                       texture2d<float> grain [[texture(5)]],
                       texture2d<float, access::write> out [[texture(6)]],
                       constant LensParams &p [[buffer(0)]],
                       constant LensFilm &film [[buffer(1)]],
                       uint2 place [[thread_position_in_grid]]) {
    if (outside(place, out.get_width(), out.get_height())) { return; }
    float2 size = p.size.xy;
    // Film v okénku nesedí každý snímek úplně stejně. Posun o celé body obraz nerozostří, okraj se zrcadlí.
    int2 last = int2(size) - 1, moved = abs(int2(place) + int2(film.extra.yz));
    uint2 gid = uint2(clamp(last - abs(last - moved), int2(0), last));
    float2 uv = (float2(gid) + 0.5f) / size;
    float2 c = uv * 2.0f - 1.0f;
    float corner = dot(c, c) * 0.5f;
    // Válcové sklo prohýbá vodorovné linie, svislé zůstanou rovné. Přiblížení schová prázdné okraje.
    float2 from = float2(c.x, c.y * (1.0f + p.warp.x * (c.x * c.x - 1.0f))) / p.warp.yz;
    float2 q = from * 0.5f + 0.5f;
    float4 pixel = p.warp.x != 0.0f || p.warp.y != 1.0f || p.warp.z != 1.0f ? crisp(image, q, size)
                                                                           : image.read(gid);
    float3 color = max(pixel.xyz, -0.05f);
    if (p.warp.w > 0.0f) {
        float2 shift = from * corner * p.warp.w * 0.5f;
        color.x = image.sample(lensSmooth, q + shift, level(0.0f)).x;
        color.z = image.sample(lensSmooth, q - shift, level(0.0f)).z;
    }
    if (p.flare.z > 0.0f) { // měkké rohy
        float r = p.flare.z * smoothstep(0.25f, 1.0f, corner) * size.x / 1400.0f;
        if (r > 0.3f) { color = fineBlur(image, q, size, r, float2(1.0f)); pixel.a = max(pixel.a, min(r * 0.4f, 1.0f)); }
    }
    color *= 1.0f - p.flare.w * 0.5f * corner * corner;
    if (p.streak.w > 0.0f) {
        float3 line = streak.sample(lensSmooth, uv, level(0.0f)).xyz * p.streak.w;
        // U samotného zdroje je pruh tak silný, že jeho střed zbělá.
        float top = max(line.x, max(line.y, line.z));
        color += line + top * top / (top + 1.5f) * mix(p.streak.xyz, float3(1.0f), 0.6f);
    }
    if (p.streak.w > 0.0f && p.flare.x > 0.0f) {
        // Druhý odraz pruhu leží proti světlu přes střed obrazu, je měkčí a do tyrkysova.
        float2 other = 0.5f - (uv - 0.5f) / 1.15f;
        float3 twin = float3(0.0f);
        for (int n = -3; n <= 3; n++) {
            float k = (4.0f - abs(float(n))) / 16.0f;
            twin += k * streak.sample(lensSmooth, other + float2(0.0f, float(n) * 0.0035f), level(0.0f)).xyz;
        }
        // Víc světel nad sebou se nesečte do souvislého pásu, odraz zůstane slabší než pruh sám.
        twin *= p.streak.w * min(p.flare.x * 7.0f, 0.2f);
        color += twin * float3(0.55f, 1.15f, 1.0f) / (1.0f + 2.0f * max(twin.x, max(twin.y, twin.z)));
    }
    if (p.flare.x > 0.0f) { color += ghosts.sample(lensSmooth, uv, level(0.0f)).xyz * p.flare.x; }
    if (p.flare.y > 0.0f) {
        // Závoj: trocha světla z celého záběru se rozptýlí všude, nejvíc kolem jasných míst.
        color += p.flare.y * (0.5f * wide.sample(lensSmooth, uv, level(5.0f)).xyz + 0.5f * wide.sample(lensSmooth, uv, level(8.0f)).xyz);
    }

    if (film.amount.x > 0.0f && film.extra.x < 0.5f) {
        float2 light = glow.sample(lensSmooth, uv, level(0.0f)).xy;
        color += light.x * film.amount.y * float3(1.0f, 0.30f, 0.06f) + light.y * film.amount.z + film.amount.w;
    }
    color *= 1.0f + film.extra.w;
    float3 encoded = clamp(lensLog(color), 0.0f, 1.0f);
    if (film.amount.x > 0.0f) {
        constexpr sampler tiled(filter::linear, address::repeat);
        float2 at = float2(place) + 0.5f;
        float4 small = grain.sample(tiled, at * film.steps.x * film.flips.xy + film.place.xy);
        float4 large = grain.sample(tiled, at * film.steps.y * film.flips.zw + film.place.zw);
        float k = film.layers.w;
        float3 mixed = film.steps.z * lensLayers(small, film.apart.x) * (1.0f + k * large.y) / sqrt(1.0f + k * k)
                     + film.steps.w * lensLayers(large, film.apart.y);
        mixed *= film.layers.xyz;
        mixed = float3(dot(film.red.xyz, mixed), dot(film.green.xyz, mixed), dot(film.blue.xyz, mixed));
        float share = film.extra.x > 0.5f ? pixel.a : 1.0f; // kde zrno ze záznamu zůstalo, nepřidává se podruhé
        encoded = clamp(encoded + mixed * lensGrainCurve(encoded, film) * film.amount.x * share, 0.0f, 1.0f);
    }
    out.write(float4(encoded, 1.0f), place);
}

static inline float lensPack10(float code) { return clamp(rint(code), 4.0f, 1019.0f) * 64.0f / 65535.0f; }

static inline uint2 lensUpright(uint2 q, uint2 stored, uint turns) {
    switch (turns) {
        case 1: return uint2(stored.y - 1u - q.y, q.x);
        case 2: return stored - 1u - q;
        case 3: return uint2(q.y, stored.x - 1u - q.x);
        default: return q;
    }
}

// Vzpřímený log -> uložený snímek v původním otočení, matice Rec. 2020.
kernel void lensPack(texture2d<float, access::read> rgb [[texture(0)]],
                     texture2d<float, access::write> lumaOut [[texture(1)]],
                     texture2d<float, access::write> chromaOut [[texture(2)]],
                     constant LensParams &p [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (outside(gid, chromaOut.get_width(), chromaOut.get_height())) { return; }
    uint2 stored = uint2(lumaOut.get_width(), lumaOut.get_height());
    uint rows = p.layout.y == 1u ? 2u : 1u, turns = p.layout.x;
    uint x = gid.x * 2u, right = min(x + 1u, stored.x - 1u), left = x == 0u ? 0u : x - 1u;
    float3 sum = float3(0.0f);
    for (uint i = 0; i < rows; i++) {
        uint y = min(gid.y * rows + i, stored.y - 1u);
        float3 a = rgb.read(lensUpright(uint2(left, y), stored, turns)).xyz;
        float3 b = rgb.read(lensUpright(uint2(x, y), stored, turns)).xyz;
        float3 c = rgb.read(lensUpright(uint2(right, y), stored, turns)).xyz;
        lumaOut.write(float4(lensPack10(64.0f + 876.0f * lensLuma(b))), uint2(x, y));
        lumaOut.write(float4(lensPack10(64.0f + 876.0f * lensLuma(c))), uint2(right, y));
        sum += 0.25f * a + 0.5f * b + 0.25f * c;
    }
    float3 mean = sum / float(rows);
    float luma = lensLuma(mean);
    chromaOut.write(float4(lensPack10(512.0f + 896.0f * (mean.z - luma) / 1.8814f),
                           lensPack10(512.0f + 896.0f * (mean.x - luma) / 1.4746f), 0.0f, 0.0f), gid);
}

// Vzpřímený log zpátky do otočení senzoru pro živý náhled.
kernel void lensTurnBack(texture2d<float, access::read> rgb [[texture(0)]],
                         texture2d<float, access::write> out [[texture(1)]],
                         constant LensParams &p [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]]) {
    uint2 stored = uint2(out.get_width(), out.get_height());
    if (outside(gid, stored.x, stored.y)) { return; }
    out.write(float4(rgb.read(lensUpright(gid, stored, p.layout.x)).xyz, 1.0f), gid);
}
