#include <metal_stdlib>

using namespace metal;

// Uniform blocks. Only float4 / int4 members, so the layout is identical to the Swift mirrors in
// FrameRenderer.swift (`ChainUniforms`, `RawUniforms`). Keep both sides in the same order.

struct ChainUniforms {
    float4 srcRange;      // yOffset, yScale, cOffset, cScale (applied to normalised texture samples)
    float4 srcCoeffs;     // source Kr, Kg, Kb; w = HLG scene scale
    float4 dstCoeffs;     // output Kr, Kg, Kb
    float4 matRow0;       // log transcode gamut matrix, row 0
    float4 matRow1;
    float4 matRow2;
    float4 curveA;        // target curve: cut, a, b, c
    float4 curveB;        // target curve: d, e, f, r0
    float4 curveC;        // target curve: q
    float4 lutSizes;      // bake LUT size, monitor LUT size
    float4 grain;         // amount, scale (pixels)
    float4 tools;         // zebra level, time (s), peaking threshold
    float4 srcSize;       // source width, height, 1/width, 1/height
    float4 crop;          // x, y, width, height of the recorded area (normalised, signal source)
    int4 mode;            // source is signal, source decode, has transcode, target curve toe
    int4 lutFlags;        // has bake LUT, has monitor LUT, grain on, grain seed
    int4 toolFlags;       // zebras, false colour, focus peaking
    int4 subsampling;     // source x, source y, output x, output y
};

struct RawUniforms {
    float4 levels;        // black level, 1 / (white - black), exposure gain, clipping ceiling (fraction of white)
    float4 whiteBalance;  // R, G, B gains
    float4 matRow0;       // camera RGB -> target gamut, row 0
    float4 matRow1;
    float4 matRow2;
    float4 curveA;        // cut, a, b, c
    float4 curveB;        // d, e, f, r0
    float4 curveC;        // q
    int4 flags;           // red x, red y, half resolution, has curve
    int4 flags2;          // curve toe, has shading map
};

// MARK: Y'CbCr

static inline float3 ycbcrToRGB(float y, float2 cbcr, float4 k)
{
    float r = y + 2.0 * (1.0 - k.x) * cbcr.y;
    float b = y + 2.0 * (1.0 - k.z) * cbcr.x;
    float g = (y - k.x * r - k.z * b) / k.y;
    return float3(r, g, b);
}

static inline float3 rgbToYCbCr(float3 rgb, float4 k)
{
    float y = dot(rgb, k.xyz);
    float cb = (rgb.z - y) / (2.0 * (1.0 - k.z));
    float cr = (rgb.x - y) / (2.0 * (1.0 - k.x));
    return float3(y, cb, cr);
}

// 10-bit video-range code stored in the high bits of a 16-bit word, as a normalised value.
// Codes 0-3 and 1020-1023 are reserved for sync in SDI and are never written.
static inline float videoRangeLuma(float y)
{
    float code10 = round(clamp(64.0 + 876.0 * y, 4.0, 1019.0));
    return code10 * (64.0 / 65535.0);
}

static inline float videoRangeChroma(float c)
{
    float code10 = round(clamp(512.0 + 896.0 * c, 4.0, 1019.0));
    return code10 * (64.0 / 65535.0);
}

// Chroma of the source at luma position `p`. Along an axis where the output keeps more chroma samples than
// the source (4:2:0 camera frames into a 4:2:2 file) the two nearest samples are interpolated; elsewhere the
// covering sample is used unchanged, so equal sampling in and out stays exact.
// Vertical siting of subsampled chroma is centred between luma rows; horizontal siting is co-sited.
static inline float2 sourceChroma(texture2d<float, access::read> chroma, uint2 p, uint2 srcSub, uint2 dstSub)
{
    int2 last = int2(int(chroma.get_width()) - 1, int(chroma.get_height()) - 1);
    float2 position = float2(float(p.x / srcSub.x), float(p.y / srcSub.y));
    if (dstSub.x < srcSub.x) {
        position.x = float(p.x) / float(srcSub.x);
    }
    if (dstSub.y < srcSub.y) {
        position.y = (float(p.y) - 0.5 * float(srcSub.y - 1u)) / float(srcSub.y);
    }
    float2 base = floor(position);
    float2 f = position - base;
    int2 p0 = clamp(int2(base), int2(0), last);
    int2 p1 = clamp(int2(base) + int2(1), int2(0), last);
    float2 c00 = chroma.read(uint2(uint(p0.x), uint(p0.y))).xy;
    if (f.x == 0.0 && f.y == 0.0) {
        return c00;
    }
    float2 c10 = chroma.read(uint2(uint(p1.x), uint(p0.y))).xy;
    float2 c01 = chroma.read(uint2(uint(p0.x), uint(p1.y))).xy;
    float2 c11 = chroma.read(uint2(uint(p1.x), uint(p1.y))).xy;
    return mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
}

// MARK: Transfer functions

// Same maths as LogCurve.encode in TransferFunction.swift.
static inline float curveEncode(float x, float4 ca, float4 cb, float4 cc, int toe)
{
    if (x >= ca.x) {
        return ca.y * log2(max(ca.z * x + ca.w, 1.0e-10)) + cb.x;
    }
    if (toe == 0) {
        return cb.y * x + cb.z;
    }
    if (x < cb.w) {
        return 0.0;
    }
    float t = x - cb.w;
    return cc.x * t * t;
}

static inline float3 curveEncode3(float3 v, float4 ca, float4 cb, float4 cc, int toe)
{
    return float3(curveEncode(v.x, ca, cb, cc, toe),
                  curveEncode(v.y, ca, cb, cc, toe),
                  curveEncode(v.z, ca, cb, cc, toe));
}

// Same maths as LogCurve.appleLog.decode.
static inline float appleLogDecode(float p)
{
    const float blackPoint = -0.05641088;   // R0
    const float toeEnd = 0.01;              // Rt
    const float toeGain = 47.28711236;      // c
    const float logOffset = 0.00964052;     // beta
    const float logSlope = 0.08550479;      // gamma
    const float logLift = 0.69336945;       // delta
    const float toeCode = logSlope * log2(toeEnd + logOffset) + logLift;
    if (p >= toeCode) {
        return exp2((p - logLift) / logSlope) - logOffset;
    }
    if (p <= 0.0) {
        return blackPoint;
    }
    return sqrt(p / toeGain) + blackPoint;
}

// Inverse HLG OETF (scene light, 0...1).
static inline float hlgDecode(float v)
{
    const float a = 0.17883277;
    const float b = 0.28466892;
    const float c = 0.55991073;
    float y = max(v, 0.0);
    if (y <= 0.5) {
        return y * y / 3.0;
    }
    return (exp((y - c) / a) + b) / 12.0;
}

static inline float rec709Decode(float y)
{
    if (y <= 0.0) {
        return 0.0;
    }
    if (y < 0.081) {
        return y / 4.5;
    }
    return pow((y + 0.099) / 1.099, 1.0 / 0.45);
}

static inline float rec709Encode(float x)
{
    if (x < 0.018) {
        return 4.5 * x;
    }
    return 1.099 * pow(x, 0.45) - 0.099;
}

static inline float3 decodeSource(float3 v, int decode, float hlgScale)
{
    if (decode == 1) {
        return float3(appleLogDecode(v.x), appleLogDecode(v.y), appleLogDecode(v.z));
    }
    if (decode == 2) {
        return float3(hlgDecode(v.x), hlgDecode(v.y), hlgDecode(v.z)) * hlgScale;
    }
    if (decode == 3) {
        return float3(rec709Decode(v.x), rec709Decode(v.y), rec709Decode(v.z));
    }
    return v;
}

// Camera signal -> scene-linear -> target gamut -> target log curve. Analytic, no LUT.
static inline float3 logTranscode(float3 v, ChainUniforms u)
{
    float3 linearRGB = decodeSource(v, u.mode.y, u.srcCoeffs.w);
    float3 target = float3(dot(u.matRow0.xyz, linearRGB),
                           dot(u.matRow1.xyz, linearRGB),
                           dot(u.matRow2.xyz, linearRGB));
    return curveEncode3(target, u.curveA, u.curveB, u.curveC, u.mode.w);
}

// MARK: 3D LUT

static inline float3 sampleLUT(texture3d<float, access::sample> lut, float3 rgb, float n)
{
    constexpr sampler lutSampler(filter::linear, address::clamp_to_edge);
    float3 uvw = saturate(rgb) * ((n - 1.0) / n) + float3(0.5 / n);
    return lut.sample(lutSampler, uvw, level(0.0)).xyz;
}

// MARK: Grain

static inline uint hashUInt(uint value)
{
    uint x = value;
    x ^= x >> 16;
    x *= 0x7feb352dU;
    x ^= x >> 15;
    x *= 0x846ca68bU;
    x ^= x >> 16;
    return x;
}

// One roughly Gaussian value per lattice cell: the sum of four uniform bytes (Irwin-Hall),
// rescaled to zero mean and unit variance.
static inline float latticeNoise(uint2 cell, uint seed)
{
    uint h = hashUInt(cell.x + hashUInt(cell.y + hashUInt(seed)));
    float total = float(h & 0xFFU) + float((h >> 8) & 0xFFU) + float((h >> 16) & 0xFFU) + float(h >> 24);
    return (total * (1.0 / 255.0) - 2.0) * 1.7320508;
}

// Smooth value noise; `scale` is the grain size in pixels.
static inline float grainNoise(float2 pixel, float scale, uint seed)
{
    float2 p = max(pixel, float2(0.0)) / max(scale, 1.0);
    float2 cellOrigin = floor(p);
    float2 f = p - cellOrigin;
    float2 w = f * f * (float2(3.0) - 2.0 * f);
    uint2 cell = uint2(cellOrigin);
    float n00 = latticeNoise(cell, seed);
    float n10 = latticeNoise(cell + uint2(1u, 0u), seed);
    float n01 = latticeNoise(cell + uint2(0u, 1u), seed);
    float n11 = latticeNoise(cell + uint2(1u, 1u), seed);
    return mix(mix(n00, n10, w.x), mix(n01, n11, w.x), w.y);
}

// Monochrome grain, strongest in the midtones.
static inline float3 addGrain(float3 rgb, float2 pixel, float amount, float scale, uint seed)
{
    float luma = saturate(dot(rgb, float3(0.2126, 0.7152, 0.0722)));
    float weight = 0.15 + 0.85 * (4.0 * luma * (1.0 - luma));
    float noise = grainNoise(pixel, scale, seed);
    return rgb + float3(noise * amount * 0.045 * weight);
}

// Recorded signal -> baked look -> baked grain.
static inline float3 finishRecordedSignal(float3 signalRGB, float2 pixel,
                                          texture3d<float, access::sample> bakeLUT, ChainUniforms u)
{
    float3 rgb = signalRGB;
    if (u.lutFlags.x != 0) {
        rgb = sampleLUT(bakeLUT, rgb, u.lutSizes.x);
    }
    if (u.lutFlags.z != 0) {
        rgb = addGrain(rgb, pixel, u.grain.x, u.grain.y, uint(u.lutFlags.w));
    }
    return rgb;
}

// MARK: Record path, camera frames

// One thread per chroma sample of the output. Source and output have the same luma dimensions.
kernel void transcodeYCbCr(texture2d<float, access::read> srcLuma [[texture(0)]],
                           texture2d<float, access::read> srcChroma [[texture(1)]],
                           texture2d<float, access::write> dstLuma [[texture(2)]],
                           texture2d<float, access::write> dstChroma [[texture(3)]],
                           texture3d<float, access::sample> bakeLUT [[texture(4)]],
                           constant ChainUniforms &uniforms [[buffer(0)]],
                           uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dstChroma.get_width() || gid.y >= dstChroma.get_height()) {
        return;
    }

    uint2 srcSub = uint2(max(uniforms.subsampling.xy, int2(1)));
    uint2 dstSub = uint2(max(uniforms.subsampling.zw, int2(1)));
    uint lumaWidth = min(dstLuma.get_width(), srcLuma.get_width());
    uint lumaHeight = min(dstLuma.get_height(), srcLuma.get_height());

    float2 chromaSum = float2(0.0);
    float covered = 0.0;

    for (uint j = 0u; j < dstSub.y; j++) {
        for (uint i = 0u; i < dstSub.x; i++) {
            uint2 p = uint2(gid.x * dstSub.x + i, gid.y * dstSub.y + j);
            if (p.x >= lumaWidth || p.y >= lumaHeight) {
                continue;
            }
            float y = (srcLuma.read(p).x - uniforms.srcRange.x) * uniforms.srcRange.y;
            float2 cbcr = (sourceChroma(srcChroma, p, srcSub, dstSub) - float2(uniforms.srcRange.z)) * uniforms.srcRange.w;

            float3 rgb = ycbcrToRGB(y, cbcr, uniforms.srcCoeffs);
            if (uniforms.mode.z != 0) {
                rgb = logTranscode(rgb, uniforms);
            }
            rgb = finishRecordedSignal(rgb, float2(p), bakeLUT, uniforms);

            float3 ycc = rgbToYCbCr(rgb, uniforms.dstCoeffs);
            dstLuma.write(float4(videoRangeLuma(ycc.x), 0.0, 0.0, 1.0), p);
            chromaSum += ycc.yz;
            covered += 1.0;
        }
    }

    float2 chroma = chromaSum / max(covered, 1.0);
    dstChroma.write(float4(videoRangeChroma(chroma.x), videoRangeChroma(chroma.y), 0.0, 1.0), gid);
}

// MARK: RAW develop

// White-balance gain of the Bayer position (px, py) of the 2x2 block.
static inline float bayerBalance(int px, int py, RawUniforms u)
{
    bool redColumn = (px == u.flags.x);
    bool redRow = (py == u.flags.y);
    if (redColumn && redRow) {
        return u.whiteBalance.x;
    }
    if (!redColumn && !redRow) {
        return u.whiteBalance.z;
    }
    return u.whiteBalance.y;
}

// One Bayer sample: black level, lens shading, white balance, clip at `clipLevel`.
// Out-of-frame positions are mirrored so the colour-filter phase is preserved.
static inline float rawSample(texture2d<float, access::read> bayer, int2 position, int2 size,
                              float4 shadingGain, float clipLevel, RawUniforms u)
{
    int2 q = position;
    if (q.x < 0) {
        q.x = -q.x;
    }
    if (q.y < 0) {
        q.y = -q.y;
    }
    if (q.x >= size.x) {
        q.x = 2 * (size.x - 1) - q.x;
    }
    if (q.y >= size.y) {
        q.y = 2 * (size.y - 1) - q.y;
    }
    q = clamp(q, int2(0), size - int2(1));

    float raw = bayer.read(uint2(q)).x * 65535.0;
    float value = max(raw - u.levels.x, 0.0) * u.levels.y;

    int px = q.x & 1;
    int py = q.y & 1;
    value *= shadingGain[py * 2 + px];
    return min(value * bayerBalance(px, py, u), clipLevel);
}

// Bayer -> recorded signal (rgba16Float). Full resolution uses Malvar-He-Cutler demosaicing;
// half resolution bins each 2x2 block into one pixel.
kernel void developBayer(texture2d<float, access::read> bayer [[texture(0)]],
                         texture2d<float, access::sample> shadingMap [[texture(1)]],
                         texture2d<float, access::write> developed [[texture(2)]],
                         constant RawUniforms &uniforms [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= developed.get_width() || gid.y >= developed.get_height()) {
        return;
    }

    constexpr sampler shadingSampler(filter::linear, address::clamp_to_edge);

    int2 size = int2(int(bayer.get_width()), int(bayer.get_height()));
    bool binned = (uniforms.flags.z != 0);
    int2 center = binned ? int2(gid) * 2 : int2(gid);
    int redX = uniforms.flags.x;
    int redY = uniforms.flags.y;

    // Lens shading varies slowly, so one bilinear lookup per output pixel serves all its neighbours.
    // Map points sit on the frame edges: position 0...1 covers the first to the last map point.
    float4 shadingGain = float4(1.0);
    if (uniforms.flags2.y != 0) {
        float2 mapSize = float2(float(shadingMap.get_width()), float(shadingMap.get_height()));
        float2 centerOffset = binned ? float2(1.0) : float2(0.5);
        float2 framePosition = (float2(center) + centerOffset) / float2(size);
        float2 mapUV = (framePosition * (mapSize - float2(1.0)) + float2(0.5)) / mapSize;
        shadingGain = shadingMap.sample(shadingSampler, mapUV, level(0.0));
    }

    // Clip every sample where the first colour channel saturates, so clipped highlights stay neutral even
    // when a white-balance or shading gain is below 1. With all gains >= 1 this is the sensor's clipping
    // ceiling (levels.w, a fraction of the white level; 1 when unknown).
    float clipLevel = 1.0;
    for (int i = 0; i < 4; i++) {
        clipLevel = min(clipLevel, shadingGain[i] * bayerBalance(i & 1, i >> 1, uniforms));
    }
    clipLevel *= (uniforms.levels.w > 0.0 ? uniforms.levels.w : 1.0);

    float3 rgb;
    if (binned) {
        float s00 = rawSample(bayer, center, size, shadingGain, clipLevel, uniforms);
        float s10 = rawSample(bayer, center + int2(1, 0), size, shadingGain, clipLevel, uniforms);
        float s01 = rawSample(bayer, center + int2(0, 1), size, shadingGain, clipLevel, uniforms);
        float s11 = rawSample(bayer, center + int2(1, 1), size, shadingGain, clipLevel, uniforms);
        float4 quad = float4(s00, s10, s01, s11);
        float red = quad[redY * 2 + redX];
        float blue = quad[(1 - redY) * 2 + (1 - redX)];
        float green = (s00 + s10 + s01 + s11 - red - blue) * 0.5;
        rgb = float3(red, green, blue);
    } else {
        float c = rawSample(bayer, center, size, shadingGain, clipLevel, uniforms);
        float n = rawSample(bayer, center + int2(0, -1), size, shadingGain, clipLevel, uniforms);
        float s = rawSample(bayer, center + int2(0, 1), size, shadingGain, clipLevel, uniforms);
        float w = rawSample(bayer, center + int2(-1, 0), size, shadingGain, clipLevel, uniforms);
        float e = rawSample(bayer, center + int2(1, 0), size, shadingGain, clipLevel, uniforms);
        float nn = rawSample(bayer, center + int2(0, -2), size, shadingGain, clipLevel, uniforms);
        float ss = rawSample(bayer, center + int2(0, 2), size, shadingGain, clipLevel, uniforms);
        float ww = rawSample(bayer, center + int2(-2, 0), size, shadingGain, clipLevel, uniforms);
        float ee = rawSample(bayer, center + int2(2, 0), size, shadingGain, clipLevel, uniforms);
        float nw = rawSample(bayer, center + int2(-1, -1), size, shadingGain, clipLevel, uniforms);
        float ne = rawSample(bayer, center + int2(1, -1), size, shadingGain, clipLevel, uniforms);
        float sw = rawSample(bayer, center + int2(-1, 1), size, shadingGain, clipLevel, uniforms);
        float se = rawSample(bayer, center + int2(1, 1), size, shadingGain, clipLevel, uniforms);

        float axis1 = n + s + e + w;
        float axis2 = nn + ss + ee + ww;
        float diagonals = nw + ne + sw + se;

        bool redColumn = ((center.x & 1) == redX);
        bool redRow = ((center.y & 1) == redY);

        if (redColumn && redRow) {
            // Red site.
            float green = (4.0 * c + 2.0 * axis1 - axis2) / 8.0;
            float blue = (6.0 * c + 2.0 * diagonals - 1.5 * axis2) / 8.0;
            rgb = float3(c, green, blue);
        } else if (!redColumn && !redRow) {
            // Blue site.
            float green = (4.0 * c + 2.0 * axis1 - axis2) / 8.0;
            float red = (6.0 * c + 2.0 * diagonals - 1.5 * axis2) / 8.0;
            rgb = float3(red, green, c);
        } else if (redRow) {
            // Green site in a red row: red left/right, blue above/below.
            float red = (5.0 * c + 4.0 * (w + e) - diagonals - (ww + ee) + 0.5 * (nn + ss)) / 8.0;
            float blue = (5.0 * c + 4.0 * (n + s) - diagonals - (nn + ss) + 0.5 * (ww + ee)) / 8.0;
            rgb = float3(red, c, blue);
        } else {
            // Green site in a blue row: red above/below, blue left/right.
            float red = (5.0 * c + 4.0 * (n + s) - diagonals - (nn + ss) + 0.5 * (ww + ee)) / 8.0;
            float blue = (5.0 * c + 4.0 * (w + e) - diagonals - (ww + ee) + 0.5 * (nn + ss)) / 8.0;
            rgb = float3(red, c, blue);
        }
        rgb = max(rgb, float3(0.0));
    }

    float3 target = float3(dot(uniforms.matRow0.xyz, rgb),
                           dot(uniforms.matRow1.xyz, rgb),
                           dot(uniforms.matRow2.xyz, rgb)) * uniforms.levels.z;

    float3 encoded;
    if (uniforms.flags.w != 0) {
        encoded = curveEncode3(target, uniforms.curveA, uniforms.curveB, uniforms.curveC, uniforms.flags2.x);
    } else {
        float3 clipped = saturate(target);
        encoded = float3(rec709Encode(clipped.x), rec709Encode(clipped.y), rec709Encode(clipped.z));
    }
    developed.write(float4(encoded, 1.0), gid);
}

// Developed signal -> output Y'CbCr planes, cropping and scaling to the output size.
// One thread per chroma sample of the output.
kernel void encodeSignal(texture2d<float, access::sample> developed [[texture(0)]],
                         texture2d<float, access::write> dstLuma [[texture(1)]],
                         texture2d<float, access::write> dstChroma [[texture(2)]],
                         texture3d<float, access::sample> bakeLUT [[texture(3)]],
                         constant ChainUniforms &uniforms [[buffer(0)]],
                         uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dstChroma.get_width() || gid.y >= dstChroma.get_height()) {
        return;
    }

    constexpr sampler signalSampler(filter::linear, address::clamp_to_edge);

    uint2 dstSub = uint2(max(uniforms.subsampling.zw, int2(1)));
    uint lumaWidth = dstLuma.get_width();
    uint lumaHeight = dstLuma.get_height();
    float2 lumaSize = float2(float(lumaWidth), float(lumaHeight));
    float2 sourceSize = float2(float(developed.get_width()), float(developed.get_height()));

    // Source area covered by one output pixel. When shrinking, four taps spread over that area
    // act as a box filter; at 1:1 they collapse onto the pixel centre.
    float2 uvPerPixel = uniforms.crop.zw / lumaSize;
    float2 texelsPerPixel = uvPerPixel * sourceSize;
    float2 tapOffset = 0.25 * uvPerPixel * saturate(texelsPerPixel - float2(1.0));

    float2 chromaSum = float2(0.0);
    float covered = 0.0;

    for (uint j = 0u; j < dstSub.y; j++) {
        for (uint i = 0u; i < dstSub.x; i++) {
            uint2 p = uint2(gid.x * dstSub.x + i, gid.y * dstSub.y + j);
            if (p.x >= lumaWidth || p.y >= lumaHeight) {
                continue;
            }
            float2 uv = uniforms.crop.xy + (float2(p) + float2(0.5)) * uvPerPixel;
            float3 rgb = developed.sample(signalSampler, uv + float2(-tapOffset.x, -tapOffset.y), level(0.0)).xyz;
            rgb += developed.sample(signalSampler, uv + float2(tapOffset.x, -tapOffset.y), level(0.0)).xyz;
            rgb += developed.sample(signalSampler, uv + float2(-tapOffset.x, tapOffset.y), level(0.0)).xyz;
            rgb += developed.sample(signalSampler, uv + float2(tapOffset.x, tapOffset.y), level(0.0)).xyz;
            rgb *= 0.25;

            rgb = finishRecordedSignal(rgb, float2(p), bakeLUT, uniforms);

            float3 ycc = rgbToYCbCr(rgb, uniforms.dstCoeffs);
            dstLuma.write(float4(videoRangeLuma(ycc.x), 0.0, 0.0, 1.0), p);
            chromaSum += ycc.yz;
            covered += 1.0;
        }
    }

    float2 chroma = chromaSum / max(covered, 1.0);
    dstChroma.write(float4(videoRangeChroma(chroma.x), videoRangeChroma(chroma.y), 0.0, 1.0), gid);
}

// MARK: Preview

struct PreviewVertex {
    float4 position [[position]];
    float2 uv;
};

// Four vertices (triangle strip): xy = clip-space position, zw = source texture coordinate.
vertex PreviewVertex previewVertex(uint vertexID [[vertex_id]],
                                   const device float4 *vertices [[buffer(0)]])
{
    float4 v = vertices[vertexID];
    PreviewVertex out;
    out.position = float4(v.x, v.y, 0.0, 1.0);
    out.uv = v.zw;
    return out;
}

// Luma of the source at `uv`, for focus peaking.
static inline float sourceLuma(texture2d<float, access::sample> lumaTexture,
                               texture2d<float, access::sample> signalTexture,
                               float2 uv, bool fromSignal)
{
    constexpr sampler peakingSampler(filter::linear, address::clamp_to_edge);
    if (fromSignal) {
        return dot(signalTexture.sample(peakingSampler, uv, level(0.0)).xyz, float3(0.2126, 0.7152, 0.0722));
    }
    return lumaTexture.sample(peakingSampler, uv, level(0.0)).x;
}

// Exposure ramp on display luma: purple near black, blue under-exposed, green mid grey,
// pink skin, yellow near clip, red clipped, greyscale elsewhere.
static inline float3 falseColor(float luma)
{
    if (luma < 0.02) {
        return float3(0.45, 0.0, 0.60);
    }
    if (luma < 0.10) {
        return float3(0.05, 0.25, 0.95);
    }
    if (luma >= 0.99) {
        return float3(1.0, 0.05, 0.05);
    }
    if (luma >= 0.93) {
        return float3(1.0, 0.95, 0.15);
    }
    if (luma >= 0.35 && luma < 0.45) {
        return float3(0.15, 0.80, 0.20);
    }
    if (luma >= 0.52 && luma < 0.58) {
        return float3(1.0, 0.55, 0.70);
    }
    return float3(luma);
}

fragment float4 previewFragment(PreviewVertex in [[stage_in]],
                                texture2d<float, access::sample> lumaTexture [[texture(0)]],
                                texture2d<float, access::sample> chromaTexture [[texture(1)]],
                                texture2d<float, access::sample> signalTexture [[texture(2)]],
                                texture3d<float, access::sample> bakeLUT [[texture(3)]],
                                texture3d<float, access::sample> monitorLUT [[texture(4)]],
                                constant ChainUniforms &uniforms [[buffer(0)]])
{
    constexpr sampler pictureSampler(filter::linear, address::clamp_to_edge);
    float2 uv = in.uv;
    bool fromSignal = (uniforms.mode.x != 0);

    // Source -> recorded signal.
    float3 rgb;
    if (fromSignal) {
        rgb = signalTexture.sample(pictureSampler, uv, level(0.0)).xyz;
    } else {
        float y = (lumaTexture.sample(pictureSampler, uv, level(0.0)).x - uniforms.srcRange.x) * uniforms.srcRange.y;
        float2 cbcr = (chromaTexture.sample(pictureSampler, uv, level(0.0)).xy - float2(uniforms.srcRange.z)) * uniforms.srcRange.w;
        rgb = ycbcrToRGB(y, cbcr, uniforms.srcCoeffs);
        if (uniforms.mode.z != 0) {
            rgb = logTranscode(rgb, uniforms);
        }
    }

    // Baked look (already display-referred) or the monitor LUT.
    if (uniforms.lutFlags.x != 0) {
        rgb = sampleLUT(bakeLUT, rgb, uniforms.lutSizes.x);
    } else if (uniforms.lutFlags.y != 0) {
        rgb = sampleLUT(monitorLUT, rgb, uniforms.lutSizes.y);
    }

    float displayLuma = dot(saturate(rgb), float3(0.2126, 0.7152, 0.0722));

    if (uniforms.lutFlags.z != 0) {
        rgb = addGrain(rgb, uv * uniforms.srcSize.xy, uniforms.grain.x, uniforms.grain.y, uint(uniforms.lutFlags.w));
    }

    if (uniforms.toolFlags.y != 0) {
        rgb = falseColor(displayLuma);
    }

    if (uniforms.toolFlags.x != 0 && displayLuma >= uniforms.tools.x) {
        float stripe = fract((in.position.x + in.position.y) / 14.0 - uniforms.tools.y * 2.0);
        if (stripe < 0.5) {
            rgb = float3(0.0);
        }
    }

    if (uniforms.toolFlags.z != 0) {
        float2 t = uniforms.srcSize.zw;
        float tl = sourceLuma(lumaTexture, signalTexture, uv + float2(-t.x, -t.y), fromSignal);
        float tc = sourceLuma(lumaTexture, signalTexture, uv + float2(0.0, -t.y), fromSignal);
        float tr = sourceLuma(lumaTexture, signalTexture, uv + float2(t.x, -t.y), fromSignal);
        float ml = sourceLuma(lumaTexture, signalTexture, uv + float2(-t.x, 0.0), fromSignal);
        float mr = sourceLuma(lumaTexture, signalTexture, uv + float2(t.x, 0.0), fromSignal);
        float bl = sourceLuma(lumaTexture, signalTexture, uv + float2(-t.x, t.y), fromSignal);
        float bc = sourceLuma(lumaTexture, signalTexture, uv + float2(0.0, t.y), fromSignal);
        float br = sourceLuma(lumaTexture, signalTexture, uv + float2(t.x, t.y), fromSignal);
        float gx = (tr + 2.0 * mr + br) - (tl + 2.0 * ml + bl);
        float gy = (bl + 2.0 * bc + br) - (tl + 2.0 * tc + tr);
        float edgeScale = fromSignal ? 1.0 : uniforms.srcRange.y;
        float edgeStrength = length(float2(gx, gy)) * edgeScale;
        float threshold = uniforms.tools.z;
        float overlay = smoothstep(threshold, threshold * 1.6, edgeStrength);
        float sharpest = smoothstep(threshold * 2.5, threshold * 4.0, edgeStrength);
        float3 peakColor = mix(float3(1.0, 0.1, 0.1), float3(0.1, 1.0, 0.2), float3(sharpest));
        rgb = mix(rgb, peakColor, float3(overlay));
    }

    return float4(saturate(rgb), 1.0);
}
