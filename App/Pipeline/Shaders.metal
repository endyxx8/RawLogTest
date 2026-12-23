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
    float4 sensor;   // x, y střed senzoru; z = 1 / (půl úhlopříčky)^2; w = skutečný strop senzoru
    float4 corners;  // x, y, z = zesvětlení rohů v EV pro r^2, r^4, r^6
    float4 noise;    // rozptyl šumu = x * jas + y; z = odmocnina z y
    float4 bias;     // o kolik průměrování šumu posune jas jednotlivých barev
    float4 tintRed;  // x, y, z = o kolik EV víc než zelená se zesvětlí červená, pro r^2, r^4, r^6
    float4 tintBlue; // totéž pro modrou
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

// Zelená přepálí první (na hodnotě `saturation`). Bez úpravy by přepaly zfialověly.
static inline float3 repairHighlights(float3 rgb, float ceiling, float saturation) {
    float clipped = smoothstep(0.90f * saturation, 0.97f * saturation, rgb.y);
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

static inline float3 readCamera(texture2d<uint, access::read> raw, constant DevelopParams &p, uint2 gid) {
    int scale = int(p.layout.z);
    int x = int(p.geometry.x) + int(gid.x) * scale;
    int y = int(p.geometry.y) + int(gid.y) * scale;
    float3 camera = scale == 2 ? binned(raw, p, x, y) : demosaic(raw, p, x, y);
    return repairHighlights(camera, p.row1.w, p.sensor.w);
}

// Kolikrát se má zesvětlit bod, který objektiv ztmavil. `size` = kolik bodů senzoru má jeden pixel.
static inline float cornerGain(constant DevelopParams &p, uint2 gid, float size) {
    float2 place = float2(p.geometry.xy) + (float2(gid) + 0.5f) * size - p.sensor.xy;
    float r2 = dot(place, place) * p.sensor.z;
    return exp2(r2 * (p.corners.x + r2 * (p.corners.y + r2 * p.corners.z)));
}

// Barevný posun v rozích z kalibrace objektivu. Vrací násobky R, G, B vůči zelené.
// U přepálených míst se nepoužije, jinak by zbarvila čistou bílou.
static inline float3 cornerTint(float3 camera, constant DevelopParams &p, uint2 gid, float size) {
    float2 place = float2(p.geometry.xy) + (float2(gid) + 0.5f) * size - p.sensor.xy;
    float r2 = dot(place, place) * p.sensor.z;
    float red = exp2(r2 * (p.tintRed.x + r2 * (p.tintRed.y + r2 * p.tintRed.z)));
    float blue = exp2(r2 * (p.tintBlue.x + r2 * (p.tintBlue.y + r2 * p.tintBlue.z)));
    float clipped = smoothstep(0.85f * p.sensor.w, 0.97f * p.sensor.w, max(camera.x, max(camera.y, camera.z)));
    return camera * mix(float3(red, 1.0f, blue), float3(1.0f), clipped);
}

static inline float3 toTarget(float3 camera, constant DevelopParams &p, float corner) {
    float3 linear = float3(dot(p.row0.xyz, camera), dot(p.row1.xyz, camera), dot(p.row2.xyz, camera));
    return linear * (p.row0.w * corner);
}

static inline float3 encodeLog(float3 linear) {
    return clamp(float3(appleLog(linear.x), appleLog(linear.y), appleLog(linear.z)), 0.0f, 1.0f);
}

// 1. průchod: RAW -> log RGB v cílovém gamutu. Ve w je převrácené zesvětlení rohu,
// aby zebra poznala přepal senzoru i tam.
kernel void developRaw(texture2d<uint, access::read> raw [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant DevelopParams &p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    float corner = cornerGain(p, gid, float(p.layout.z));
    float3 camera = cornerTint(readCamera(raw, p, gid), p, gid, float(p.layout.z));
    float3 linear = toTarget(camera, p, corner);
    out.write(float4(encodeLog(linear), min(1.0f / corner, 1.0f)), gid);
}

// MARK: Odšumění a textura filmu
// Obraz se převede tak, aby měl šum všude sílu 1, a rozloží na jas a barvu v pěti velikostech.
// V každé se utlumí jen to, co nejde odlišit od šumu. Barva se čistí důkladně,
// v jasu zůstává jemné zrno, aby obraz nevypadal vyhlazeně.

// Musí odpovídat struktuře GrainParams v RawProcessor.swift.
struct GrainParams {
    float4 threshold; // x jas, y a z barva: energie, kterou má v této velikosti čistý šum
    float4 keep;      // x = podíl jasového šumu, který zůstane; y = ostrost kresby této velikosti;
                      // z = kolik skutečného šumu zbude v hotovém obrazu (1 = šum jednoho bodu);
                      // w = vyhlazení při skládání velikostí
    float4 color;     // x, y = kresba barev R-G a B-G; z = rozrušení nejjemnější kresby zrnem
};

// Musí odpovídat struktuře FilmParams v RawProcessor.swift.
struct FilmParams {
    float4 amount;  // x = zrno, y = záře kolem světel, z = široké rozlití světla, w = zvednutí černé
    float4 steps;   // x, y = krok ve vzorku na pixel pro jemné a hrubé zrno; z, w = jejich podíly
    float4 layers;  // síla zrna v červené, zelené a modré vrstvě; w = shlukování
    float4 curve;   // x = víc zrna ve stínech, y = méně ve světlech, z, w = odkud kam ubývá
    float4 place;   // posun vzorku pro jemné a hrubé zrno, v každém snímku jiný
    float4 flips;   // převrácení vzorku, stejné pořadí
    float4 apart;   // x, y = jak moc se vrstvy liší v jemném a hrubém zrnu
    float4 red;     // řádky převodu z barev filmu (Rec. 709) do gamutu záznamu
    float4 green;
    float4 blue;
};

static inline float3 evenNoise(float3 x, constant DevelopParams &p) {
    // Pod nulou pokračuje přímkou, aby se šum v černé neořízl a černá se neposunula.
    float3 curve = 2.0f / p.noise.x * (sqrt(p.noise.x * max(x, 0.0f) + p.noise.y) - p.noise.z);
    return select(x / p.noise.z, curve, x > 0.0f);
}

static inline float3 evenNoiseInverse(float3 u, constant DevelopParams &p) {
    float3 root = p.noise.x * u * 0.5f + p.noise.z;
    float3 curve = (root * root - p.noise.y) / p.noise.x;
    return select(u * p.noise.z, curve, u > 0.0f) + p.bias.xyz * clamp((u + 1.0f) * 0.5f, 0.0f, 1.0f);
}

static inline float3 joinColor(float3 c) {
    float green = c.x - (c.y + c.z) * 0.25f;
    return float3(c.y + green, green, c.z + green);
}

kernel void developEven(texture2d<uint, access::read> raw [[texture(0)]],
                        texture2d<float, access::write> out [[texture(1)]],
                        constant DevelopParams &p [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    float3 u = evenNoise(readCamera(raw, p, gid), p);
    out.write(float4((u.x + 2.0f * u.y + u.z) * 0.25f, u.x - u.y, u.z - u.y, 1.0f), gid);
}

kernel void halveImage(texture2d<float, access::read> in [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    uint2 at = gid * 2u;
    float4 sum = in.read(at) + in.read(at + uint2(1, 0)) + in.read(at + uint2(0, 1)) + in.read(at + uint2(1, 1));
    out.write(sum * 0.25f, gid);
}

// Hrubší obraz v místě jemnějšího bodu.
static inline float3 coarser(texture2d<float> image, float2 at) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 size = float2(image.get_width(), image.get_height());
    return image.sample(smooth, (at + 0.5f) * 0.5f / size).xyz;
}

// Totéž pro vyčištěný obraz. Měkčím profilům se přechody ještě vyhladí.
static inline float3 coarserSmooth(texture2d<float> image, float2 at, float spread) {
    if (spread <= 0.0f) { return coarser(image, at); }
    float r = spread * 2.0f;
    return 0.25f * (coarser(image, at + float2(-r, -r)) + coarser(image, at + float2(r, -r))
                    + coarser(image, at + float2(-r, r)) + coarser(image, at + float2(r, r)));
}

static inline float3 withoutNoise(texture2d<float> fine, texture2d<float> coarse, texture2d<float> clean,
                                  constant GrainParams &g, uint2 gid, float breakup) {
    int2 last = int2(int(fine.get_width()) - 1, int(fine.get_height()) - 1);
    int2 at = int2(gid);
    float3 detail = fine.read(gid).xyz - coarser(coarse, float2(gid));
    float3 energy = 2.0f * detail * detail;
    const int2 around[4] = { int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1) };
    for (int i = 0; i < 4; i++) {
        int2 q = clamp(at + around[i], int2(0), last);
        float3 d = fine.read(uint2(q)).xyz - coarser(coarse, float2(q));
        energy += d * d;
    }
    energy /= 6.0f;
    float3 gain = clamp((energy - g.threshold.xyz) / (energy + 1e-6f), 0.0f, 1.0f);
    gain.x = max(gain.x, g.keep.x);
    return coarserSmooth(clean, float2(gid), g.keep.w) + detail * gain * float3(g.keep.y, g.color.xy) * breakup;
}

kernel void cleanLevel(texture2d<float> fine [[texture(0)]],
                       texture2d<float> coarse [[texture(1)]],
                       texture2d<float> clean [[texture(2)]],
                       texture2d<float, access::write> out [[texture(3)]],
                       constant GrainParams &g [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    out.write(float4(withoutNoise(fine, coarse, clean, g, gid, 1.0f), 1.0f), gid);
}

// Silná světla v malém obrazu (osmina), z nich vznikne záře.
kernel void glowSource(texture2d<float, access::read> in [[texture(0)]],
                       texture2d<float, access::write> out [[texture(1)]],
                       constant DevelopParams &p [[buffer(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    float3 camera = evenNoiseInverse(joinColor(in.read(gid).xyz), p);
    float3 light = toTarget(camera, p, cornerGain(p, gid, float(p.layout.z) * 8.0f));
    float over = clamp(max(light.x, max(light.y, light.z)) - 0.9f, 0.0f, 6.0f);
    over *= 1.0f + 0.25f * over; // nejsilnější světla prosvítí film nejvíc
    out.write(float4(over, over, 0.0f, 1.0f), gid);
}

// Úzké (x) a široké (y) rozostření naráz, nejdřív vodorovně, pak svisle.
// `pass`: x = 1 pro svislý krok, y = dosah záře. Na menším políčku sahá přes větší kus obrazu.
kernel void glowBlur(texture2d<float, access::read> in [[texture(0)]],
                     texture2d<float, access::write> out [[texture(1)]],
                     constant float2 &pass [[buffer(1)]],
                     uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    float scale = float(max(in.get_width(), in.get_height())) / 504.0f;
    bool vertical = pass.x > 0.5f;
    float2 sigma = max(float2(pass.y, 14.0f) * scale, 0.3f);
    int reach = int(ceil(sigma.y * 2.5f));
    int2 last = int2(int(in.get_width()) - 1, int(in.get_height()) - 1);
    float2 sum = float2(0.0f), weight = float2(0.0f);
    for (int i = -reach; i <= reach; i++) {
        int2 q = clamp(int2(gid) + (vertical ? int2(0, i) : int2(i, 0)), int2(0), last);
        float2 w = exp(-0.5f * float(i * i) / (sigma * sigma));
        sum += w * in.read(uint2(q)).xy;
        weight += w;
    }
    out.write(float4(sum / weight, 0.0f, 1.0f), gid);
}

static inline uint scramble(uint v) {
    v ^= v >> 16; v *= 0x7feb352du;
    v ^= v >> 15; v *= 0x846ca68bu;
    return v ^ (v >> 16);
}

static inline float4 randomFour(uint2 at, uint layer) {
    uint a = scramble(at.x + scramble(at.y + scramble(layer + 17u)));
    uint b = scramble(a + 0x9e3779b9u);
    uint4 bits = uint4(a & 0xffffu, a >> 16, b & 0xffffu, b >> 16);
    return (float4(bits) / 65535.0f - 0.5f) * 3.4641f; // rozptyl 1
}

// Vzorek zrna, spočítá se jednou. Na krajích navazuje sám na sebe. Čtyři nezávislé kanály:
// x = zrno společné všem vrstvám, y = shlukování a rozrušení kresby, z a w = odchylky barevných vrstev.
kernel void makeGrain(texture2d<float, access::write> out [[texture(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    uint size = out.get_width();
    if (gid.x >= size || gid.y >= out.get_height()) { return; }
    float4 sum = float4(0.0f);
    float power = 0.0f;
    for (int y = -6; y <= 6; y++) {
        for (int x = -6; x <= 6; x++) {
            uint2 q = uint2(int2(gid) + int2(x, y) + int(size)) % size;
            float a = exp(-float(x * x + y * y) / (2.0f * 1.3f * 1.3f));
            sum += a * randomFour(q, 0u);
            power += a * a;
        }
    }
    out.write(sum / sqrt(power), gid);
}

// Tři barevné vrstvy z jednoho vzorku. `apart` = jak moc se od sebe liší.
static inline float3 filmLayers(float4 t, float apart) {
    float3 own = float3(t.z, -0.5f * (t.z + t.w), t.w);
    return (t.x + apart * own) / sqrt(1.0f + apart * apart * float3(1.0f, 0.5f, 1.0f));
}

// Zrno vzniká v barvivech filmu. Kdyby se přidalo rovnou do širokého gamutu logu, po převodu na displej by bylo
// skoro dvakrát barevnější než na skenech a vypadalo by jako šum z telefonu.
static inline float3 toRecording(float3 v, constant FilmParams &film) {
    return float3(dot(film.red.xyz, v), dot(film.green.xyz, v), dot(film.blue.xyz, v));
}

// Kolik zrna patří k danému jasu: v úplné černé trochu, nejvíc těsně nad ní, do světel ubývá.
static inline float3 grainCurve(float3 encoded, constant FilmParams &film) {
    float3 base = 0.75f + 0.25f * smoothstep(0.06f, 0.20f, encoded);
    float3 low = smoothstep(0.10f, 0.22f, encoded) * (1.0f - smoothstep(0.27f, 0.47f, encoded));
    float3 high = smoothstep(film.curve.z, film.curve.w, encoded);
    return base * (1.0f + film.curve.x * low) * (1.0f - film.curve.y * high);
}

kernel void cleanFinish(texture2d<float> fine [[texture(0)]],
                        texture2d<float> coarse [[texture(1)]],
                        texture2d<float> clean [[texture(2)]],
                        texture2d<float, access::write> out [[texture(3)]],
                        texture2d<float> glow [[texture(4)]],
                        texture2d<float> grain [[texture(5)]],
                        constant DevelopParams &p [[buffer(0)]],
                        constant GrainParams &g [[buffer(1)]],
                        constant FilmParams &film [[buffer(2)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= out.get_width() || gid.y >= out.get_height()) { return; }
    bool textured = film.amount.x > 0.0f;
    float4 small = float4(0.0f), large = float4(0.0f);
    if (textured) {
        constexpr sampler tiled(filter::linear, address::repeat);
        float2 at = float2(gid) + 0.5f;
        small = grain.sample(tiled, at * film.steps.x * film.flips.xy + film.place.xy);
        large = grain.sample(tiled, at * film.steps.y * film.flips.zw + film.place.zw);
    }
    float corner = cornerGain(p, gid, float(p.layout.z));
    // Nejjemnější kresbu skládají samotná zrna, proto není všude stejně ostrá.
    float breakup = 1.0f + g.color.z * small.y;
    float3 camera = evenNoiseInverse(joinColor(withoutNoise(fine, coarse, clean, g, gid, breakup)), p);
    camera = cornerTint(camera, p, gid, float(p.layout.z));
    float3 linear = toTarget(camera, p, corner);
    if (textured) {
        // Světlo odražené od podložky filmu se vrací hlavně do červené vrstvy, slabě se rozlije i do okolí.
        constexpr sampler smooth(filter::linear, address::clamp_to_edge);
        float2 uv = (float2(gid) + 0.5f) / float2(out.get_width(), out.get_height());
        float2 light = glow.sample(smooth, uv).xy;
        linear += light.x * film.amount.y * float3(1.0f, 0.30f, 0.06f);
        linear += light.y * film.amount.z + film.amount.w;
    }
    float3 encoded = encodeLog(linear);
    if (textured) {
        // Každá barevná vrstva má vlastní zrno a řídí se světlem, které dopadlo právě na ni.
        float k = film.layers.w;
        float3 mixed = film.steps.z * filmLayers(small, film.apart.x) * (1.0f + k * large.y) / sqrt(1.0f + k * k)
                     + film.steps.w * filmLayers(large, film.apart.y);
        // Základ zrna je skutečný šum senzoru. Dopočítá se jen to, co do filmového zrna chybí,
        // takže ve tmě, kde senzor zrní sám, se skoro nic nepřidá.
        float3 light = max(linear, 0.0f);
        float3 wave = g.keep.z * sqrt(p.noise.x * max(camera, 0.0f) + p.noise.y) * (p.row0.w * corner);
        float3 own = 0.5f * (encodeLog(light + wave) - encodeLog(light - wave));
        float3 spread = toRecording(film.layers.xyz, film);
        float3 wanted = grainCurve(encoded, film) * film.amount.x * spread;
        float3 missing = sqrt(max(wanted * wanted - own * own, 0.0f));
        encoded = clamp(encoded + toRecording(mixed * film.layers.xyz, film) / spread * missing, 0.0f, 1.0f);
    }
    out.write(float4(encoded, min(1.0f / corner, 1.0f)), gid);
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
    float4 sum = float4(0.0f);
    for (uint y = 0; y < factor; y++) {
        for (uint x = 0; x < factor; x++) { sum += rgb.read(gid * factor + uint2(x, y)); }
    }
    sum /= float(factor * factor);
    float3 c = sum.xyz;
    out.write(sum, gid);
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
    float4 extra;   // x = síla vzhledu 0-1, platí jen pro režim 2; y = 1 pro EV zóny v režimu 3
};

static inline float3 standardLook(float3 linear, constant DisplayParams &p) {
    float3 x = max(float3(dot(p.row0.xyz, linear), dot(p.row1.xyz, linear), dot(p.row2.xyz, linear)), 0.0f) * 1.2f;
    x = min(x * (1.0f + x / 36.0f) / (1.0f + x), 1.0f); // měkké stlačení světel
    return select(1.099f * pow(x, float3(0.45f)) - 0.099f, 4.5f * x, x < 0.018f);
}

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
// `exposure` je jas ještě před zesvětlením rohů, podle něj se pozná přepal senzoru.
static inline float3 falseColor(float luminance, float exposure, float clip) {
    if (exposure >= clip * 0.95f) { return float3(1.0f, 0.10f, 0.10f); }  // přepal
    if (exposure >= clip * 0.70f) { return float3(1.0f, 0.55f, 0.10f); }  // méně než 1/2 EV rezervy
    float ev = log2(max(luminance, 1e-5f) / 0.18f);
    if (ev < -6.0f) { return float3(0.35f, 0.10f, 0.55f); }                // ztracené stíny
    if (ev < -4.0f) { return float3(0.10f, 0.25f, 0.80f); }                // hluboké stíny
    if (abs(ev) < 0.25f) { return float3(0.20f, 0.75f, 0.30f); }           // střední šedá
    if (ev > 0.5f && ev < 1.1f) { return float3(0.95f, 0.60f, 0.65f); }    // světlá pleť
    float grey = clamp((ev + 6.0f) / 10.0f, 0.05f, 0.95f);
    return float3(grey);
}

// EV zóny: jedna barva na clonu od −6 do +6 okolo střední šedé. Musí sedět s ExposureZones.swift.
constant float3 zonePalette[13] = {
    float3(0.20f, 0.05f, 0.30f), float3(0.30f, 0.10f, 0.55f), float3(0.15f, 0.20f, 0.80f), float3(0.10f, 0.45f, 0.90f),
    float3(0.05f, 0.65f, 0.75f), float3(0.10f, 0.60f, 0.35f), float3(0.50f, 0.50f, 0.50f), float3(0.55f, 0.80f, 0.25f),
    float3(0.95f, 0.90f, 0.20f), float3(1.00f, 0.70f, 0.10f), float3(1.00f, 0.45f, 0.10f), float3(1.00f, 0.60f, 0.75f),
    float3(0.95f, 0.95f, 0.95f)
};

static inline float3 exposureZones(float luminance, float exposure, float clip) {
    if (exposure >= clip * 0.95f) { return float3(1.0f, 0.10f, 0.10f); }  // přepal
    float ev = log2(max(luminance, 1e-5f) / 0.18f);
    int zone = clamp(int(round(ev)), -6, 6);
    return zonePalette[zone + 6];
}

fragment float4 monitorFragment(VertexOut in [[stage_in]],
                                texture2d<float> image [[texture(0)]],
                                texture3d<float> lut [[texture(1)]],
                                constant DisplayParams &p [[buffer(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = (in.uv - 0.5f) / p.values.z + 0.5f;
    uv = toSensor(uv, p.options.w);
    float4 picture = image.sample(smooth, uv);
    float3 encoded = picture.xyz;
    float3 linear = float3(appleLogInverse(encoded.x), appleLogInverse(encoded.y), appleLogInverse(encoded.z));
    float luminance = lumaOf(linear);
    float exposure = luminance * picture.w;

    float3 color;
    if (p.options.x == 0) {
        color = encoded;
    } else if (p.options.x == 2) {
        float size = float(lut.get_width());
        color = lut.sample(smooth, clamp(encoded, 0.0f, 1.0f) * (size - 1.0f) / size + 0.5f / size).xyz;
        if (p.extra.x < 1.0f) { color = mix(clamp(standardLook(linear, p), 0.0f, 1.0f), color, p.extra.x); }
    } else if (p.options.x == 3) {
        color = p.extra.y > 0.5f ? exposureZones(luminance, exposure, p.values.y)
                                 : falseColor(luminance, exposure, p.values.y);
    } else {
        color = standardLook(linear, p);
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
    if (p.options.y == 1 && exposure >= p.values.x) { // běžící šrafy
        float stripe = fract((in.position.x + in.position.y) / 18.0f + p.values.w);
        color = stripe < 0.45f ? float3(0.0f) : color;
    }
    return float4(clamp(color, 0.0f, 1.0f), 1.0f);
}
