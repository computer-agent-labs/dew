// Multi-pass Metal source and uniform builder for the first-launch intro (6 s). Its generator isn't part of this
// repository: edit the shader and uniform math here.
// Design exception P4 (X22): multi-pass light LUT (and pre-baked fields off Apple GPUs) rather than byte-identical single-pass (2026-12-10).
import Foundation
import simd

/// The first-launch intro's Metal source and uniform math (`GlassIntro`), compiled when it plays.
enum GlassIntroShader {
  /// When the screen starts to darken (seconds since the first frame).
  static let asideAt: Double = 0.1
  /// When the glow behind the window is gone (seconds); 0: it goes with the sheet.
  static let glowEnd: Double = 0

  /// Parameters for the one-time static bake passes (`bakeWave`, `bakeDew`).
  struct BakeParams {
    var paneHalf: SIMD2<Float>
    var paneCenter: SIMD2<Float>
    var screenSize: SIMD2<Float>   // W, H
    var dewOrigin: SIMD2<Float>    // pixel offset (ix0, iy0) of dewTex (0,0) in screen pixels
  }

  /// Per-frame constants computed on the CPU and passed in buffer(2).
  struct Uniforms {
    var paneGeom: SIMD4<Float>     // center.xy, half.xy
    var paneState: SIMD4<Float>    // scale, invScale, alpha, radius
    var screenAlpha: SIMD4<Float>  // sheet, W, deskDark, keepOutAlpha
    var spillDawn: SIMD4<Float>    // keepInAlpha, spillFactor, dawn, elev
    var sunPos: SIMD4<Float>       // sun.xy, t, H
    var sunCol: SIMD4<Float>       // sunCol.rgb, ditherSeed ((frame % 977) * 17)
    var rippleA: SIMD4<Float>      // tau, ringR, rippleK, rippleInvFollow
    var rippleB: SIMD4<Float>      // rippleAmp, rippleMaxFront, rippleMaxBack, domeK
    var glintA: SIMD4<Float>       // hvz, gl0, 0, 0
    var spans: SIMD4<Float>        // lutInvSpan.xy, paneInvSpan.xy
    var dewUV: SIMD4<Float>        // dewScale.xy, dewBias.xy (duv = dp * dewScale + dewBias)
    var outerNDC: SIMD4<Float>     // outerMinNDC.xy, outerMaxNDC.xy
    var innerNDC: SIMD4<Float>     // innerMinNDC.xy, innerMaxNDC.xy
  }

  static func uniforms(t: Float, sheet: Float, width W: Float, height H: Float, frame: Int,
                       paneHalf pHalf: SIMD2<Float>, paneCenter pCenter0: SIMD2<Float>, paneRadius: Float,
                       dewOrigin: SIMD2<Float>, dewSize: SIMD2<Float>) -> Uniforms {
    let aspect = W / max(H, 1)
    let spk = spring(t - 0.35, omega: 9.0, zeta: 0.75)
    let paneScale = mix(0.94, 1.0, spk)
    let paneCenter = pCenter0 + SIMD2<Float>(0, mix(-0.04, 0, spk))
    let paneAlpha = ease((t - 0.35) / 0.6)

    let lift = ease((t - 3.8) / 2.2)
    let dk = ease((t - 0.1) / 0.8) * (1 - lift)
    let deskDark = mix(1, 1 - 0.93, dk)
    let keepOutAlpha = 1 - pow(max(deskDark, 1e-6), 1 / 2.2)
    let keepInAlpha = 1 - pow(max(deskDark * (1 - paneAlpha), 1e-6), 1 / 2.2)
    let spillFactor = 0.06 * paneAlpha * (1 - 0.93) / deskDark

    let dawn = ease((t - 0.6) / 1.8)
    var sk = sat((t - 0.7) / 3.2)
    sk = 1 - (1 - sk) * (1 - sk)
    let sun = mix2(SIMD2<Float>(0, -0.45), SIMD2<Float>(0, -0.291), sk)
    let elev = sat((sun.y - (-0.305)) / 0.25)
    let sunCol = mix3(SIMD3<Float>(0.7949, 0.7949, 0.0401), SIMD3<Float>(1.0, 0.9, 0.72), elev)

    let tau = t - 2.4
    var ringR: Float = 0, rippleK: Float = 0, rippleInvFollow: Float = 0, rippleAmp: Float = 0
    var rippleMaxFront: Float = 0, rippleMaxBack: Float = 0, domeK: Float = 0
    if tau > 0 {
      ringR = 0.26 * tau
      let len = 0.075 * (1 + 0.15 * tau)
      rippleK = 6.2831853 / len
      let followLen = 0.9 * len
      rippleInvFollow = 1 / followLen
      rippleAmp = 0.0016 * exp(-tau / 2.2) / sqrt(1 + ringR / 0.12) * smoothstep(0, 0.12, tau)
      rippleMaxFront = 4.6 * 0.014 + 0.004
      rippleMaxBack = 4.6 * followLen + 0.004
      domeK = 0.006 * smoothstep(0, 0.12, tau) * exp(-tau / 0.35)
    }

    let hvz: Float = 1 / sqrt(1 + 0.06 * 0.06)
    let gl0 = pow(hvz, 3000)
    let lutInvSpan = 0.5 / SIMD2<Float>(0.5 * aspect + 0.25, 0.5 + 0.25)
    let paneInvSpan = 0.5 / (pHalf + SIMD2<Float>(repeating: 0.015))
    let dewScale = SIMD2<Float>(H / max(dewSize.x, 1), -H / max(dewSize.y, 1))
    let dewBias = SIMD2<Float>((pCenter0.x * H + 0.5 * W - dewOrigin.x) / max(dewSize.x, 1),
                               (0.5 * H - pCenter0.y * H - dewOrigin.y) / max(dewSize.y, 1))

    let padQ = SIMD2<Float>(2.0 / max(H, 1), 2.0 / max(H, 1))
    let outerMinQ = paneCenter - pHalf * paneScale - padQ
    let outerMaxQ = paneCenter + pHalf * paneScale + padQ
    let outerMinNDC = simd_clamp(SIMD2<Float>(outerMinQ.x / (0.5 * aspect), outerMinQ.y / 0.5),
                                 SIMD2<Float>(repeating: -1), SIMD2<Float>(repeating: 1))
    let outerMaxNDC = simd_clamp(SIMD2<Float>(outerMaxQ.x / (0.5 * aspect), outerMaxQ.y / 0.5),
                                 SIMD2<Float>(repeating: -1), SIMD2<Float>(repeating: 1))

    let inset = max(paneRadius + 0.004, 0.014)
    let innerHalf = simd_max(pHalf - SIMD2<Float>(repeating: inset), SIMD2<Float>(repeating: 0)) * paneScale
    let innerMinQ = paneCenter - innerHalf
    let innerMaxQ = paneCenter + innerHalf
    let innerMinNDC = simd_clamp(SIMD2<Float>(innerMinQ.x / (0.5 * aspect), innerMinQ.y / 0.5), outerMinNDC, outerMaxNDC)
    let innerMaxNDC = simd_clamp(SIMD2<Float>(innerMaxQ.x / (0.5 * aspect), innerMaxQ.y / 0.5), outerMinNDC, outerMaxNDC)

    return Uniforms(
      paneGeom: SIMD4(paneCenter.x, paneCenter.y, pHalf.x, pHalf.y),
      paneState: SIMD4(paneScale, 1 / paneScale, paneAlpha, paneRadius),
      screenAlpha: SIMD4(sheet, W, deskDark, keepOutAlpha),
      spillDawn: SIMD4(keepInAlpha, spillFactor, dawn, elev),
      sunPos: SIMD4(sun.x, sun.y, t, H),
      sunCol: SIMD4(sunCol.x, sunCol.y, sunCol.z, Float((frame % 977) * 17)),
      rippleA: SIMD4(tau, ringR, rippleK, rippleInvFollow),
      rippleB: SIMD4(rippleAmp, rippleMaxFront, rippleMaxBack, domeK),
      glintA: SIMD4(hvz, gl0, 0, 0),
      spans: SIMD4(lutInvSpan.x, lutInvSpan.y, paneInvSpan.x, paneInvSpan.y),
      dewUV: SIMD4(dewScale.x, dewScale.y, dewBias.x, dewBias.y),
      outerNDC: SIMD4(outerMinNDC.x, outerMinNDC.y, outerMaxNDC.x, outerMaxNDC.y),
      innerNDC: SIMD4(innerMinNDC.x, innerMinNDC.y, innerMaxNDC.x, innerMaxNDC.y)
    )
  }

  private static func sat(_ x: Float) -> Float { min(max(x, 0), 1) }
  private static func ease(_ x: Float) -> Float { let c = sat(x); return c * c * (3 - 2 * c) }
  private static func smoothstep(_ a: Float, _ b: Float, _ x: Float) -> Float { ease((x - a) / (b - a)) }
  private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
  private static func mix2(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ t: Float) -> SIMD2<Float> { a + (b - a) * t }
  private static func mix3(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
  private static func spring(_ t: Float, omega: Float, zeta: Float) -> Float {
    if t <= 0 { return 0 }
    let wd = omega * sqrt(max(1 - zeta * zeta, 1e-4))
    return 1 - exp(-zeta * omega * t) * (cos(wd * t) + zeta * omega / wd * sin(wd * t))
  }

  static let source = #"""
// First-launch intro look: static bakes (wave, dew, dither), per-frame LUTs (sunrise, ripple), and a three-region
// zero-overdraw render pass (outside, bevel, interior). FrameUniforms carries window geometry and per-frame animation.

#include <metal_stdlib>
using namespace metal;

#define P_exposure 0.9f
#define P_horizonY -0.305f
#define P_horizonSoft 0.02f
#define P_groundFade 0.03f
#define P_groundDark 0.85f
#define P_groundBlock 0.92f
#define P_skyHeight 0.4614f
#define P_skyTopR 0.06f
#define P_skyTopG 0.045f
#define P_skyTopB 0.122f
#define P_skyHorizonR 0.292f
#define P_skyHorizonG 0.1025f
#define P_skyHorizonB 0.101f
#define P_skyI 0.8813f
#define P_skyCurve 0.624f
#define P_bandWidth 0.5486f
#define P_bandHeight 0.06f
#define P_bandI 0.487f
#define P_glowLowR 1.1035f
#define P_glowLowG 0.4055f
#define P_glowLowB 0.0342f
#define P_glowHighR 1.0f
#define P_glowHighG 0.62f
#define P_glowHighB 0.3f
#define P_sunR 0.035f
#define P_sunI 0.7728f
#define P_sunLowI 0.8348f
#define P_sunHighY 0.25f
#define P_sunSquash 0.7171f
#define P_haloR 0.0359f
#define P_haloI 1.1808f
#define P_bloomR 0.1689f
#define P_bloomI 0.2761f
#define P_scatterI 0.2272f
#define P_scatterR 0.3585f
#define P_discWhite 0.2808f
#define P_horizonDark 0.3628f
#define P_horizonDarkH 0.0787f
#define P_horizonDarkW 0.3369f
#define P_waviness 0.005f
#define P_wavinessScale 20.0f
#define P_transmit 0.5f
#define P_glassTintR 0.97f
#define P_glassTintG 0.98f
#define P_glassTintB 1.0f
#define P_glassBaseR 0.006f
#define P_glassBaseG 0.006f
#define P_glassBaseB 0.008f
#define P_haze 0.3896f
#define P_hazeTintR 1.0f
#define P_hazeTintG 0.95f
#define P_hazeTintB 0.9f
#define P_refract 0.9f
#define P_dispersion 0.4f
#define P_caustic 0.05f
#define P_glint 1.2f
#define P_glintTilt 0.06f
#define P_glintPower 3000.0f
#define P_glintReach 0.25f
#define P_glintFloor 0.02f
#define P_reflDistort 0.6f
#define P_reflColorR 0.75f
#define P_reflColorG 0.85f
#define P_reflColorB 1.0f
#define P_topBox 0.02f
#define P_topBoxLow 0.15f
#define P_topBoxHigh 0.5f
#define P_rim 0.8f
#define P_rimWidth 0.0018f
#define P_rimColorR 1.0f
#define P_rimColorG 0.85f
#define P_rimColorB 0.65f
#define P_bevelWidth 0.008f
#define P_bevelSlope 0.08f
#define P_edgeFade 0.006f
#define P_spillWidth 0.05f
#define P_dropX 0.0f
#define P_dropY 0.0f
#define P_domeR 0.05f
#define P_ringFront 0.014f
#define P_reflect 0.12f
#define P_dewCell 0.0055f
#define P_dewCellGrow 1.8f
#define P_dewDensity 0.6f
#define P_dewDensityBig 0.12f
#define P_dewSize 0.42f
#define P_dewSizeMin 0.2f
#define P_dewSag 0.08f
#define P_dewSteep 0.6f
#define P_dewEdge 0.6f
#define P_dewPatch 0.5f
#define P_dewPatchScale 9.0f
#define P_dewLens 0.35f
#define P_dewClear 0.5f
#define P_dewTransmit 0.6f
#define P_dewSparkle 0.25f
#define P_dewGlintTilt 0.15f
#define P_dewShake 0.05f
#define P_dewWipeSoft 0.06f
#define P_dewWipeClear 0.5f
#define P_tonemapHue 0.8483f

constant float LUT_MARGIN = 0.25f;
constant float PANE_MARGIN = 0.015f;

struct BakeParams {
  float2 paneHalf;
  float2 paneCenter;
  float2 screenSize;
  float2 dewOrigin;
};

struct FrameUniforms {
  float4 paneGeom;      // center.xy, half.xy
  float4 paneState;     // scale, invScale, alpha, radius
  float4 screenAlpha;   // sheet, W, deskDark, keepOutAlpha
  float4 spillDawn;     // keepInAlpha, spillFactor, dawn, elev
  float4 sunPos;        // sun.xy, t, H
  float4 sunCol;        // sunCol.rgb, ditherSeed
  float4 rippleA;       // tau, ringR, rippleK, rippleInvFollow
  float4 rippleB;       // rippleAmp, rippleMaxFront, rippleMaxBack, domeK
  float4 glintA;        // hvz, gl0, 0, 0
  float4 spans;         // lutInvSpan.xy, paneInvSpan.xy
  float4 dewUV;         // dewScale.xy, dewBias.xy
  float4 outerNDC;      // outerMinNDC.xy, outerMaxNDC.xy
  float4 innerNDC;      // innerMinNDC.xy, innerMaxNDC.xy
};

static inline float sdRoundRect(float2 p, float2 b, float r) {
  float2 q = abs(p) - b + r;
  return length(max(q, 0.0f)) + min(max(q.x, q.y), 0.0f) - r;
}

static inline float2 sdRoundRectGrad(float2 p, float2 b, float r) {
  float2 s = select(float2(1.0f), float2(-1.0f), p < 0.0f);
  float2 q = abs(p) - b + r;
  if (q.x > 0.0f && q.y > 0.0f) return normalize(q) * s;
  return q.x > q.y ? float2(s.x, 0.0f) : float2(0.0f, s.y);
}

static inline float hash12(float2 p) {
  float3 p3 = fract(float3(p.xyx) * 0.1031f);
  p3 += dot(p3, p3.yzx + 33.33f);
  return fract((p3.x + p3.y) * p3.z);
}


static float valueNoise(float2 p) {
  float2 i = floor(p);
  float2 f = p - i;
  f = f * f * (3.0f - 2.0f * f);
  return mix(mix(hash12(i), hash12(i + float2(1.0f, 0.0f)), f.x),
             mix(hash12(i + float2(0.0f, 1.0f)), hash12(i + float2(1.0f, 1.0f)), f.x), f.y);
}

static inline float3 acesF(float3 x) {
  return saturate((x * (2.51f * x + 0.03f)) / (x * (2.43f * x + 0.59f) + 0.14f));
}

static inline float3 toneMapF(float3 x) {
  float3 a = acesF(x);
  float L = dot(x, float3(0.2126f, 0.7152f, 0.0722f));
  float acL = saturate((L * (2.51f * L + 0.03f)) / (L * (2.43f * L + 0.59f) + 0.14f));
  float3 h = x * (acL / max(L, 1e-6f));
  float m = max(h.r, max(h.g, h.b));
  if (m > 1.0f) {
    float Lh = dot(h, float3(0.2126f, 0.7152f, 0.0722f));
    h = mix(h, float3(Lh), saturate((m - 1.0f) / max(m - Lh, 1e-4f)));
  }
  return mix(a, h, P_tonemapHue);
}

// MARK: Static bake (once per drawable size)

kernel void bakeWave(texture2d<half, access::write> out [[texture(0)]],
                     constant BakeParams& B [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
  uint W = out.get_width(), H = out.get_height();
  if (gid.x >= W || gid.y >= H) return;
  float2 uv = (float2(gid) + 0.5f) / float2(W, H);
  float2 pl = (uv * 2.0f - 1.0f) * (B.paneHalf + PANE_MARGIN);
  const float2 dirs[6] = {float2(0.96f, 0.28f), float2(-0.42f, 0.91f), float2(0.71f, -0.70f),
                          float2(-0.88f, -0.47f), float2(0.17f, 0.99f), float2(0.55f, 0.83f)};
  const float freqs[6] = {1.0f, 1.37f, 1.91f, 2.63f, 3.71f, 5.17f};
  const float phases[6] = {0.3f, 1.7f, 4.1f, 2.2f, 5.3f, 0.9f};
  float2 g = 0.0f;
  for (int i = 0; i < 6; i++) {
    float k = P_wavinessScale * freqs[i];
    g += dirs[i] * cos(dot(dirs[i], pl) * k + phases[i]) / freqs[i];
  }
  g *= P_waviness;
  out.write(half4(half(g.x), half(g.y), 0.0h, 0.0h), gid);
}

kernel void bakeDither(texture2d<half, access::write> out [[texture(0)]],
                       uint2 gid [[thread_position_in_grid]]) {
  if (gid.x >= out.get_width() || gid.y >= out.get_height()) return;
  float2 s = float2(gid);
  float n = hash12(s) + hash12(s + 71.3f) - 1.0f;
  out.write(half4(half(n), 0.0h, 0.0h, 0.0h), gid);
}

// out0 (.rgba8Snorm): (cover, n.x*cover*4, n.y*cover*4, focus^2*cover) — exact 0 on empty pixels.
// out1 (.rg8Unorm): (winA / 8, winB / 8) for the ripple wipe ramp (winA, winB <= 7.5).
kernel void bakeDew(texture2d<half, access::write> out0 [[texture(0)]],
                    texture2d<half, access::write> out1 [[texture(1)]],
                    constant BakeParams& B [[buffer(0)]],
                    uint2 gid [[thread_position_in_grid]]) {
  uint DW = out0.get_width(), DH = out0.get_height();
  if (gid.x >= DW || gid.y >= DH) return;
  float screenH = B.screenSize.y;
  float px = 1.0f / screenH;
  float2 pix = B.dewOrigin + float2(gid) + 0.5f;
  float2 p = float2(pix.x - 0.5f * B.screenSize.x, 0.5f * screenH - pix.y) / screenH - B.paneCenter;

  float2 n = 0.0f, w = 0.0f;
  float cover = 0.0f;
  float winA = 0.0f, winB = 0.0f;
  float cell = P_dewCell;
  float amount = mix(1.0f - P_dewPatch, 1.0f, valueNoise(p * P_dewPatchScale + 17.0f));
  const float angles[3] = {0.0f, 0.61f, 1.27f};
  for (int layer = 0; layer < 3; layer++) {
    float cs = cos(angles[layer]), sn = sin(angles[layer]);
    float2 pp = float2(cs * p.x - sn * p.y, sn * p.x + cs * p.y) / cell;
    float2 first = floor(pp - 0.5f);
    float salt = float(layer) * 41.7f;
    float density = mix(P_dewDensity, P_dewDensityBig, float(layer) * 0.5f) * amount;
    float best = 1.0f;
    for (int k = 0; k < 4; k++) {
      float2 id = first + float2(k & 1, k >> 1);
      float h = hash12(id + salt);
      float present = saturate((density - h) / 0.08f);
      if (present <= 0.0f) continue;
      float R = mix(P_dewSizeMin, P_dewSize, hash12(id * 1.37f + salt + 3.1f));
      float2 c = id + float2(hash12(id * 0.71f + salt + 7.7f), hash12(id * 1.91f + salt + 5.3f));
      float2 d = pp - c;
      float2 v = float2(cs * d.x + sn * d.y, -sn * d.x + cs * d.y) / R;
      v.y *= v.y > 0.0f ? (1.0f + P_dewSag) : (1.0f - P_dewSag);
      float r = length(v);
      if (r >= best) continue;
      float cov = smoothstep(1.0f, 1.0f - P_dewEdge, r) * saturate(cell * R / px) * present;
      if (cov <= 0.0f) continue;
      best = r;
      if (cov >= cover) {
        winA = (density - h) / 0.08f;
        winB = density / 0.08f;
      }
      cover = max(cover, cov);
      w = v;
      n = v * (1.0f - r * r) * P_dewSteep;
    }
    cell *= P_dewCellGrow;
  }
  float focus = 1.0f - dot(w, w);
  out0.write(half4(half(cover), half(clamp(n.x * cover * 4.0f, -1.0f, 1.0f)),
                   half(clamp(n.y * cover * 4.0f, -1.0f, 1.0f)), half(focus * focus * cover)), gid);
  out1.write(half4(half(saturate(winA * 0.125f)), half(saturate(winB * 0.125f)), 0.0h, 0.0h), gid);
}

// MARK: Per-frame pre-passes

kernel void buildSunriseLUT(texture2d<half, access::write> out [[texture(0)]],
                            constant FrameUniforms& U [[buffer(2)]],
                            uint2 gid [[thread_position_in_grid]]) {
  uint LW = out.get_width(), LH = out.get_height();
  if (gid.x >= LW || gid.y >= LH) return;
  float dawn = U.spillDawn.z;
  if (dawn <= 0.0f) { out.write(half4(0.0h), gid); return; }
  float aspect = U.screenAlpha.y / U.sunPos.w;
  float2 halfSpan = float2(0.5f * aspect + LUT_MARGIN, 0.5f + LUT_MARGIN);
  float2 uv = (float2(gid) + 0.5f) / float2(LW, LH);
  float2 q = (uv * 2.0f - 1.0f) * halfSpan;

  float2 sun = U.sunPos.xy;
  float elev = U.spillDawn.w;
  float above = q.y - P_horizonY;

  float sk = saturate(above / P_skyHeight);
  float3 sky = mix(float3(P_skyHorizonR, P_skyHorizonG, P_skyHorizonB),
                   float3(P_skyTopR, P_skyTopG, P_skyTopB), pow(sk, P_skyCurve));
  float gSmooth = smoothstep(0.0f, -P_groundFade, above);
  sky *= mix(1.0f, 1.0f - P_groundDark, gSmooth);

  float bx = (q.x - sun.x) / (P_bandWidth * (1.0f + 0.6f * elev));
  float by = above / (P_bandHeight * (1.0f + elev));
  float band = exp(-bx * bx - by * by);

  float squash = mix(P_sunSquash, 1.0f, elev);
  float2 v = q - sun;
  float d = length(float2(v.x * squash, v.y));
  float rr2 = dot(v, v) / (P_sunR * P_sunR);
  float disc = exp(-rr2) * smoothstep(-P_horizonSoft, P_horizonSoft, above);
  float hr = d / P_haloR;
  float h1 = 1.0f + hr * hr;
  float halo = 1.0f / (h1 * sqrt(h1));
  float bloom = exp(-d / P_bloomR);

  float3 sunCol = U.sunCol.rgb;
  float3 glowCol = mix(float3(P_glowLowR, P_glowLowG, P_glowLowB),
                       float3(P_glowHighR, P_glowHighG, P_glowHighB), elev);
  float strength = mix(P_sunLowI, 1.0f, elev) * dawn;
  float hide = 1.0f - P_groundBlock * gSmooth;
  float sr = d / P_scatterR;
  float scatter = 1.0f / (1.0f + sr * sr);

  float3 c = sky * (P_skyI * dawn)
           + glowCol * (P_bandI * band * dawn * (0.6f + 0.4f * elev) * hide)
           + (glowCol * (P_bloomI * bloom) + sunCol * (P_haloI * halo)
              + mix(glowCol, sunCol, 0.5f) * (P_scatterI * scatter)) * (strength * hide)
           + mix(sunCol, float3(1.0f, 0.95f, 0.85f), P_discWhite) * (P_sunI * disc * strength);

  float low = exp(-max(above, 0.0f) / P_horizonDarkH);
  float aside = smoothstep(0.0f, P_horizonDarkW, abs(q.x - sun.x));
  c *= 1.0f - P_horizonDark * low * aside;

  out.write(half4(half3(c), 0.0h), gid);
}

static inline float pulseFast(float r, float R, float k, float invFollowLen, float amp) {
  float x = r - R;
  float h;
  if (x > 0.0f) { float u = x / P_ringFront; h = exp(-u * u); }
  else { float u = x * invFollowLen; h = cos(k * x) * exp(-u * u); }
  return amp * h;
}

kernel void buildRippleTex(texture2d<half, access::write> out [[texture(0)]],
                           constant FrameUniforms& U [[buffer(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
  uint RW = out.get_width(), RH = out.get_height();
  if (gid.x >= RW || gid.y >= RH) return;
  if (U.rippleA.x <= 0.0f) { out.write(half4(0.0h), gid); return; }
  float2 uv = (float2(gid) + 0.5f) / float2(RW, RH);
  float2 size = U.paneGeom.zw;
  float2 pl = (uv * 2.0f - 1.0f) * (size + PANE_MARGIN);
  float2 c = float2(P_dropX, P_dropY);
  const float e = 0.0016f;
  float R = U.rippleA.y;
  float lo = R - U.rippleB.z, hi = R + U.rippleB.y;
  float2 srcs[5] = {
    c,
    float2(2.0f * size.x - c.x, c.y), float2(-2.0f * size.x - c.x, c.y),
    float2(c.x, 2.0f * size.y - c.y), float2(c.x, -2.0f * size.y - c.y),
  };
  float gains[5] = {1.0f, P_reflect, P_reflect, P_reflect, P_reflect};
  float2 g = 0.0f; float lap = 0.0f;
  for (int i = 0; i < 5; i++) {
    float2 v = pl - srcs[i];
    float r2 = dot(v, v);
    if (r2 > hi * hi) continue;
    float r = max(sqrt(r2), 2.0f * e);
    if (r < lo) continue;
    float f0 = pulseFast(r - e, R, U.rippleA.z, U.rippleA.w, U.rippleB.x);
    float f1 = pulseFast(r, R, U.rippleA.z, U.rippleA.w, U.rippleB.x);
    float f2 = pulseFast(r + e, R, U.rippleA.z, U.rippleA.w, U.rippleB.x);
    float df = (f2 - f0) * (0.5f / e);
    float d2f = (f2 - 2.0f * f1 + f0) * (1.0f / (e * e));
    g += gains[i] * df * (v / r);
    lap += gains[i] * (d2f + df / r);
  }
  if (U.rippleB.w > 1e-7f) {
    float2 v = pl - c; float r2 = dot(v, v); float s2 = P_domeR * P_domeR;
    if (r2 < 20.0f * s2) {
      float gd = exp(-r2 / s2);
      g += -U.rippleB.w * gd * 2.0f * v / s2;
      lap += U.rippleB.w * gd * (4.0f * r2 / (s2 * s2) - 4.0f / s2);
    }
  }
  out.write(half4(half(g.x), half(g.y), half(lap), 0.0h), gid);
}

// MARK: 3-region zero-overdraw render pass

struct VOut {
  float4 pos [[position]];
  float2 q;
};

static inline VOut makeV(float2 ndc, constant FrameUniforms& U) {
  VOut o;
  o.pos = float4(ndc, 0.0f, 1.0f);
  o.q = float2(ndc.x * 0.5f * (U.screenAlpha.y / U.sunPos.w), ndc.y * 0.5f);
  return o;
}

static inline float2 quadCorner(float2 b0, float2 b1, uint v) {
  const bool2 hi[6] = {bool2(false, false), bool2(true, false), bool2(true, true),
                       bool2(false, false), bool2(true, true), bool2(false, true)};
  return select(b0, b1, hi[v]);
}

vertex VOut outerStripsVert(uint vid [[vertex_id]], constant FrameUniforms& U [[buffer(2)]]) {
  uint quad = vid / 6, v = vid % 6;
  float2 mn = U.outerNDC.xy, mx = U.outerNDC.zw;
  float2 b0, b1;
  if (quad == 0) { b0 = float2(-1.0f, mx.y); b1 = float2(1.0f, 1.0f); }
  else if (quad == 1) { b0 = float2(-1.0f, -1.0f); b1 = float2(1.0f, mn.y); }
  else if (quad == 2) { b0 = float2(-1.0f, mn.y); b1 = float2(mn.x, mx.y); }
  else { b0 = float2(mx.x, mn.y); b1 = float2(1.0f, mx.y); }
  return makeV(quadCorner(b0, b1, v), U);
}

vertex VOut bevelStripsVert(uint vid [[vertex_id]], constant FrameUniforms& U [[buffer(2)]]) {
  uint quad = vid / 6, v = vid % 6;
  float2 omn = U.outerNDC.xy, omx = U.outerNDC.zw;
  float2 imn = U.innerNDC.xy, imx = U.innerNDC.zw;
  float2 b0, b1;
  if (quad == 0) { b0 = float2(omn.x, imx.y); b1 = float2(omx.x, omx.y); }
  else if (quad == 1) { b0 = float2(omn.x, omn.y); b1 = float2(omx.x, imn.y); }
  else if (quad == 2) { b0 = float2(omn.x, imn.y); b1 = float2(imn.x, imx.y); }
  else { b0 = float2(imx.x, imn.y); b1 = float2(omx.x, imx.y); }
  return makeV(quadCorner(b0, b1, v), U);
}

vertex VOut interiorRectVert(uint vid [[vertex_id]], constant FrameUniforms& U [[buffer(2)]]) {
  return makeV(quadCorner(U.innerNDC.xy, U.innerNDC.zw, vid), U);
}

static inline float sampleDither(
#ifndef DEW_APPLE_TIER
    texture2d<half> ditherTex,
#endif
    float2 pos, float seed) {
#ifdef DEW_APPLE_TIER
  float2 s = floor(pos) + seed;
  return (hash12(s) + hash12(s + 71.3f) - 1.0f) * (1.0f / 255.0f);
#else
  uint s = uint(seed);
  uint2 p = (uint2(pos) + uint2(s, s * 3u)) & 127u;
  return float(ditherTex.read(p).r) * (1.0f / 255.0f);
#endif
}

#ifdef DEW_APPLE_TIER
static inline float2 glassWavinessLive(float2 pl) {
  const float2 dirs[6] = {float2(0.96f, 0.28f), float2(-0.42f, 0.91f), float2(0.71f, -0.70f),
                          float2(-0.88f, -0.47f), float2(0.17f, 0.99f), float2(0.55f, 0.83f)};
  const float freqs[6] = {1.0f, 1.37f, 1.91f, 2.63f, 3.71f, 5.17f};
  const float phases[6] = {0.3f, 1.7f, 4.1f, 2.2f, 5.3f, 0.9f};
  float2 g = 0.0f;
  for (int i = 0; i < 6; i++) {
    float k = P_wavinessScale * freqs[i];
    g += dirs[i] * cos(dot(dirs[i], pl) * k + phases[i]) / freqs[i];
  }
  return g * P_waviness;
}

static inline void rippleFieldLive(float2 pl, constant FrameUniforms& U, thread float2& grad, thread float& lap) {
  grad = 0.0f;
  lap = 0.0f;
  if (U.rippleA.x <= 0.0f) return;
  float2 size = U.paneGeom.zw;
  float2 c = float2(P_dropX, P_dropY);
  const float e = 0.0016f;
  float R = U.rippleA.y;
  float lo = R - U.rippleB.z, hi = R + U.rippleB.y;
  float hi2 = hi * hi;
  int nSrc = (hi > min(size.x, size.y)) ? 5 : 1;
  float2 srcs[5] = {
    c,
    float2(2.0f * size.x - c.x, c.y), float2(-2.0f * size.x - c.x, c.y),
    float2(c.x, 2.0f * size.y - c.y), float2(c.x, -2.0f * size.y - c.y),
  };
  float gains[5] = {1.0f, P_reflect, P_reflect, P_reflect, P_reflect};
  for (int i = 0; i < nSrc; i++) {
    float2 v = pl - srcs[i];
    float r2 = dot(v, v);
    if (r2 > hi2) continue;
    float r = max(sqrt(r2), 2.0f * e);
    if (r < lo) continue;
    float f0 = pulseFast(r - e, R, U.rippleA.z, U.rippleA.w, U.rippleB.x);
    float f1 = pulseFast(r, R, U.rippleA.z, U.rippleA.w, U.rippleB.x);
    float f2 = pulseFast(r + e, R, U.rippleA.z, U.rippleA.w, U.rippleB.x);
    float df = (f2 - f0) * (0.5f / e);
    float d2f = (f2 - 2.0f * f1 + f0) * (1.0f / (e * e));
    grad += gains[i] * df * (v / r);
    lap += gains[i] * (d2f + df / r);
  }
  if (U.rippleB.w > 1e-7f) {
    float2 v = pl - c; float r2 = dot(v, v); float s2 = P_domeR * P_domeR;
    if (r2 < 20.0f * s2) {
      float gd = exp(-r2 / s2);
      grad += -U.rippleB.w * gd * 2.0f * v / s2;
      lap += U.rippleB.w * gd * (4.0f * r2 / (s2 * s2) - 4.0f / s2);
    }
  }
}

static inline float dewBeadsLive(float2 p, float px, float wipe, thread float2& n, thread float2& w) {
  n = 0.0f;
  w = 0.0f;
  float cover = 0.0f;
  float cell = P_dewCell;
  float amount = mix(1.0f - P_dewPatch, 1.0f, valueNoise(p * P_dewPatchScale + 17.0f));
  float keep = 1.0f - wipe;
  if (amount * keep <= 0.0f) return 0.0f;
  const float angles[3] = {0.0f, 0.61f, 1.27f};
  // Exact conservative bound: |v| >= (1 - P_dewSag) * |d| / P_dewSize, so |d| >= P_dewSize / (1 - P_dewSag) implies r >= 1.
  constexpr float maxReach = P_dewSize / (1.0f - P_dewSag) + 1e-4f;
  constexpr float maxReach2 = maxReach * maxReach;
  constexpr float invMinSag = 1.0f / (1.0f - P_dewSag);
  for (int layer = 0; layer < 3; layer++) {
    float cs = cos(angles[layer]), sn = sin(angles[layer]);
    float2 pp = float2(cs * p.x - sn * p.y, sn * p.x + cs * p.y) / cell;
    float2 first = floor(pp - 0.5f);
    float salt = float(layer) * 41.7f;
    float density = mix(P_dewDensity, P_dewDensityBig, float(layer) * 0.5f) * amount * keep;
    float best = 1.0f;
    for (int k = 0; k < 4; k++) {
      float2 id = first + float2(k & 1, k >> 1);
      float present = saturate((density - hash12(id + salt)) / 0.08f);
      if (present <= 0.0f) continue;
      float dx = pp.x - (id.x + hash12(id * 0.71f + salt + 7.7f));
      if (abs(dx) >= maxReach) continue;
      float dy = pp.y - (id.y + hash12(id * 1.91f + salt + 5.3f));
      float d2 = dx * dx + dy * dy;
      if (d2 >= maxReach2) continue;
      float R = mix(P_dewSizeMin, P_dewSize, hash12(id * 1.37f + salt + 3.1f));
      float boundR = R * invMinSag * best;
      if (d2 >= boundR * boundR + 1e-6f) continue;
      float2 v = float2(cs * dx + sn * dy, -sn * dx + cs * dy) / R;
      v.y *= v.y > 0.0f ? (1.0f + P_dewSag) : (1.0f - P_dewSag);
      float r = length(v);
      if (r >= best) continue;
      float cov = smoothstep(1.0f, 1.0f - P_dewEdge, r) * saturate(cell * R / px) * present;
      if (cov <= 0.0f) continue;
      best = r;
      cover = max(cover, cov);
      w = v;
      n = v * (1.0f - r * r) * P_dewSteep;
    }
    cell *= P_dewCellGrow;
  }
  return cover;
}
#endif

fragment float4 firstOutsideFrag(VOut in [[stage_in]],
                                 constant FrameUniforms& U [[buffer(2)]],
                                 texture2d<half> sunriseLUT [[texture(0)]]
#ifndef DEW_APPLE_TIER
                                 , texture2d<half> ditherTex [[texture(5)]]
#endif
                                 ) {
  constexpr sampler lin(filter::linear, address::clamp_to_edge);
  if (U.screenAlpha.x <= 0.0f) return float4(0.0f);

#ifdef DEW_APPLE_TIER
  float dither = sampleDither(in.pos.xy, U.sunCol.w);
  float2 q = float2(in.pos.x - 0.5f * U.screenAlpha.y, 0.5f * U.sunPos.w - in.pos.y) / U.sunPos.w;
  float2 pl = (q - U.paneGeom.xy) / U.paneState.x;
#else
  float dither = sampleDither(ditherTex, in.pos.xy, U.sunCol.w);
  float2 pl = (in.q - U.paneGeom.xy) * U.paneState.y;
#endif
  float3 c = float3(dither);
  if (U.spillDawn.z > 0.0f && U.spillDawn.y > 0.0f) {
    float dScaled = sdRoundRect(pl, U.paneGeom.zw, U.paneState.w) * U.paneState.x;
    if (dScaled < 0.35f) {
      float2 edge = clamp(pl, -U.paneGeom.zw, U.paneGeom.zw) * U.paneState.x + U.paneGeom.xy;
      float3 edgeLight = float3(sunriseLUT.sample(lin, edge * U.spans.xy + 0.5f).rgb);
      float3 outside = edgeLight * (U.spillDawn.y * exp(-max(dScaled, 0.0f) / P_spillWidth));
      c = pow(toneMapF(outside * P_exposure), float3(1.0f / 2.2f)) + dither;
    }
  }
  return float4(saturate(c) * U.screenAlpha.x, U.screenAlpha.w * U.screenAlpha.x);
}

fragment float4 firstInteriorFrag(VOut in [[stage_in]],
                                  constant FrameUniforms& U [[buffer(2)]],
                                  texture2d<half> sunriseLUT [[texture(0)]]
#ifndef DEW_APPLE_TIER
                                  , texture2d<half> waveTex [[texture(1)]],
                                  texture2d<half> dewTex0 [[texture(2)]],
                                  texture2d<half> dewTex1 [[texture(3)]],
                                  texture2d<half> rippleTex [[texture(4)]],
                                  texture2d<half> ditherTex [[texture(5)]]
#endif
                                  ) {
  constexpr sampler lin(filter::linear, address::clamp_to_edge);
  if (U.screenAlpha.x <= 0.0f) return float4(0.0f);

#ifdef DEW_APPLE_TIER
  float dither = sampleDither(in.pos.xy, U.sunCol.w);
  if (U.paneState.z <= 0.0f) {
    return float4(saturate(float3(dither)) * U.screenAlpha.x, U.spillDawn.x * U.screenAlpha.x);
  }
  float2 q = float2(in.pos.x - 0.5f * U.screenAlpha.y, 0.5f * U.sunPos.w - in.pos.y) / U.sunPos.w;
  float2 pl = (q - U.paneGeom.xy) / U.paneState.x;
  float2 g = 0.0f;
  float lap = 0.0f;
  rippleFieldLive(pl, U, g, lap);
  float2 slope = g + glassWavinessLive(pl);

  float3 glass = float3(P_glassBaseR, P_glassBaseG, P_glassBaseB);
  if (U.spillDawn.z > 0.0f) {
    float dew = 0.0f;
    float2 dnDew = 0.0f;
    float dewSparkle = 0.0f;
    float wiped = U.rippleA.x > 0.0f ? smoothstep(U.rippleA.y, U.rippleA.y - P_dewWipeSoft, length(pl)) : 0.0f;
    if (wiped < 1.0f) {
      float2 dp = pl + g * P_dewShake;
      float2 nDew = 0.0f, wDew = 0.0f;
      dew = dewBeadsLive(dp, 1.0f / (U.sunPos.w * U.paneState.x), wiped, nDew, wDew);
      dnDew = nDew * dew;
      float focus = 1.0f - dot(wDew, wDew);
      dewSparkle = focus * focus * dew;
    }

    float clear = max(P_dewClear * dew, P_dewWipeClear * wiped);
    float2 off = slope * P_refract - dnDew * P_dewLens;
    float2 qBase = q * U.spans.xy + 0.5f;
    float2 oUv = off * U.spans.xy;
    float3 through = float3(sunriseLUT.sample(lin, qBase + oUv * (1.0f - P_dispersion)).r,
                            sunriseLUT.sample(lin, qBase + oUv).g,
                            sunriseLUT.sample(lin, qBase + oUv * (1.0f + P_dispersion)).b);
    float3 here = float3(sunriseLUT.sample(lin, qBase).rgb);
    through *= clamp(1.0f - P_caustic * lap, 0.25f, 3.0f);
    glass += through * float3(P_glassTintR, P_glassTintG, P_glassTintB) * mix(P_transmit, P_dewTransmit, clear);
    glass += here * (float3(P_hazeTintR, P_hazeTintG, P_hazeTintB) * (P_haze * (1.0f - clear)) + P_dewSparkle * dewSparkle);

    float2 s = slope + dnDew * P_dewGlintTilt;
    float2 vSun = U.sunPos.xy - q;
    float dSun = length(vSun);
    float2 toSun = vSun / max(dSun, 1e-6f);
    float proj = dot(s, toSun);
    if (proj < 0.0f) {
      float s2 = dot(s, s);
      if (s2 < (-2.0f * P_glintTilt * proj + P_glintTilt * P_glintTilt * proj * proj)) {
        float ndh = (1.0f - P_glintTilt * proj) * rsqrt(s2 + 1.0f) * U.glintA.x;
        float gl = pow(ndh, P_glintPower);
        float sunNear = exp(-dSun / P_glintReach);
        glass += U.sunCol.rgb * (P_glint * (gl - U.glintA.y) * (sunNear + P_glintFloor) * U.spillDawn.z);
      }
    }
  }

  float top = smoothstep(P_topBoxLow, P_topBoxHigh, q.y - slope.y * P_reflDistort);
  glass += float3(P_reflColorR, P_reflColorG, P_reflColorB) * (P_topBox * top);

  float3 inside = glass * U.paneState.z;
#else
  float dither = sampleDither(ditherTex, in.pos.xy, U.sunCol.w);
  if (U.paneState.z <= 0.0f) {
    return float4(saturate(float3(dither)) * U.screenAlpha.x, U.spillDawn.x * U.screenAlpha.x);
  }
  float2 q = in.q;
  float2 pl = (q - U.paneGeom.xy) * U.paneState.y;
  float2 puv = pl * U.spans.zw + 0.5f;
  float2 g = 0.0f;
  float lap = 0.0f;
  if (U.rippleA.x > 0.0f) {
    half3 rp = rippleTex.sample(lin, puv).rgb;
    g = float2(rp.xy);
    lap = float(rp.z);
  }
  float2 slope = g + float2(waveTex.sample(lin, puv).rg);

  half3 glass = half3(P_glassBaseR, P_glassBaseG, P_glassBaseB);
  if (U.spillDawn.z > 0.0f) {
    half dew = 0.0h;
    float2 dnDew = 0.0f;
    half dewSparkle = 0.0h;
    float wiped = U.rippleA.x > 0.0f ? smoothstep(U.rippleA.y, U.rippleA.y - P_dewWipeSoft, length(pl)) : 0.0f;
    if (wiped < 1.0f) {
      float2 dp = pl + g * P_dewShake;
      float2 duv = dp * U.dewUV.xy + U.dewUV.zw;
      half4 dd = dewTex0.sample(lin, duv);
      half wf = 1.0h;
      if (wiped > 0.0f && dd.r > 0.0h) {
        half2 ab = dewTex1.sample(lin, duv).rg * 8.0h;
        wf = saturate(ab.x - ab.y * half(wiped)) / max(min(ab.x, 1.0h), 1e-3h);
      }
      dew = dd.r * wf;
      dnDew = float2(dd.gb) * (0.25f * float(wf));
      dewSparkle = dd.a * wf;
    }

    half clear = max(half(P_dewClear) * dew, half(P_dewWipeClear * wiped));
    float2 off = slope * P_refract - dnDew * P_dewLens;
    float2 qBase = q * U.spans.xy + 0.5f;
    float2 oUv = off * U.spans.xy;
    half3 through = half3(sunriseLUT.sample(lin, qBase + oUv * (1.0f - P_dispersion)).r,
                          sunriseLUT.sample(lin, qBase + oUv).g,
                          sunriseLUT.sample(lin, qBase + oUv * (1.0f + P_dispersion)).b);
    half3 here = sunriseLUT.sample(lin, qBase).rgb;
    through *= half(clamp(1.0f - P_caustic * lap, 0.25f, 3.0f));
    glass += through * half3(P_glassTintR, P_glassTintG, P_glassTintB) * mix(half(P_transmit), half(P_dewTransmit), clear);
    glass += here * (half3(P_hazeTintR, P_hazeTintG, P_hazeTintB) * (half(P_haze) * (1.0h - clear)) + half(P_dewSparkle) * dewSparkle);

    float2 s = slope + dnDew * P_dewGlintTilt;
    float2 vSun = U.sunPos.xy - q;
    float dSun = length(vSun);
    float2 toSun = vSun / max(dSun, 1e-6f);
    float proj = dot(s, toSun);
    if (proj < 0.0f) {
      float s2 = dot(s, s);
      if (s2 < (-2.0f * P_glintTilt * proj + P_glintTilt * P_glintTilt * proj * proj)) {
        float ndh = (1.0f - P_glintTilt * proj) * rsqrt(s2 + 1.0f) * U.glintA.x;
        float gl = pow(ndh, P_glintPower);
        float sunNear = exp(-dSun / P_glintReach);
        glass += half3(U.sunCol.rgb) * half(P_glint * (gl - U.glintA.y) * (sunNear + P_glintFloor) * U.spillDawn.z);
      }
    }
  }

  float top = smoothstep(P_topBoxLow, P_topBoxHigh, q.y - slope.y * P_reflDistort);
  glass += half3(P_reflColorR, P_reflColorG, P_reflColorB) * half(P_topBox * top);

  float3 inside = float3(glass) * U.paneState.z;
#endif
  float3 c = pow(toneMapF(inside * P_exposure), float3(1.0f / 2.2f)) + dither;
  return float4(saturate(c) * U.screenAlpha.x, U.spillDawn.x * U.screenAlpha.x);
}

fragment float4 firstBevelFrag(VOut in [[stage_in]],
                               constant FrameUniforms& U [[buffer(2)]],
                               texture2d<half> sunriseLUT [[texture(0)]]
#ifndef DEW_APPLE_TIER
                               , texture2d<half> waveTex [[texture(1)]],
                               texture2d<half> dewTex0 [[texture(2)]],
                               texture2d<half> dewTex1 [[texture(3)]],
                               texture2d<half> rippleTex [[texture(4)]],
                               texture2d<half> ditherTex [[texture(5)]]
#endif
                               ) {
  constexpr sampler lin(filter::linear, address::clamp_to_edge);
  if (U.screenAlpha.x <= 0.0f) return float4(0.0f);

#ifdef DEW_APPLE_TIER
  float2 q = float2(in.pos.x - 0.5f * U.screenAlpha.y, 0.5f * U.sunPos.w - in.pos.y) / U.sunPos.w;
  float2 pl = (q - U.paneGeom.xy) / U.paneState.x;
  float dither = sampleDither(in.pos.xy, U.sunCol.w);
#else
  float2 q = in.q;
  float2 pl = (q - U.paneGeom.xy) * U.paneState.y;
  float dither = sampleDither(ditherTex, in.pos.xy, U.sunCol.w);
#endif
  float d = sdRoundRect(pl, U.paneGeom.zw, U.paneState.w);
  float cover = saturate(0.5f - d * U.paneState.x * U.sunPos.w);

  if (cover <= 0.0f || U.paneState.z <= 0.0f) {
    float3 c = float3(dither);
    if (U.spillDawn.z > 0.0f && U.spillDawn.y > 0.0f) {
      float dScaled = max(d, 0.0f) * U.paneState.x;
      if (dScaled < 0.35f) {
        float2 edge = clamp(pl, -U.paneGeom.zw, U.paneGeom.zw) * U.paneState.x + U.paneGeom.xy;
        float3 edgeLight = float3(sunriseLUT.sample(lin, edge * U.spans.xy + 0.5f).rgb);
        float3 outside = edgeLight * (U.spillDawn.y * exp(-dScaled / P_spillWidth)) * (1.0f - cover);
        c = pow(toneMapF(outside * P_exposure), float3(1.0f / 2.2f)) + dither;
      }
    }
    return float4(saturate(c) * U.screenAlpha.x, U.screenAlpha.w * U.screenAlpha.x);
  }

  float dIn = min(d, 0.0f);
  float2 g = 0.0f;
  float lap = 0.0f;
#ifdef DEW_APPLE_TIER
  if (U.rippleA.x > 0.0f) {
    rippleFieldLive(pl, U, g, lap);
    float edgeIn = smoothstep(0.0f, P_edgeFade, -dIn);
    g *= edgeIn;
    lap *= edgeIn;
  }
  float2 waveSlope = glassWavinessLive(pl);
#else
  float2 puv = pl * U.spans.zw + 0.5f;
  if (U.rippleA.x > 0.0f) {
    half3 rp = rippleTex.sample(lin, puv).rgb;
    float edgeIn = smoothstep(0.0f, P_edgeFade, -dIn);
    g = float2(rp.xy) * edgeIn;
    lap = float(rp.z) * edgeIn;
  }
  float2 waveSlope = float2(waveTex.sample(lin, puv).rg);
#endif

  float2 outward = (dIn > -0.012f) ? sdRoundRectGrad(pl, U.paneGeom.zw, U.paneState.w) : float2(0.0f);
  float bt = saturate(1.0f + dIn / P_bevelWidth);
  float2 slope = g - outward * (P_bevelSlope * bt * bt) + waveSlope;

  float3 here = 0.0f;
  float3 glass = float3(P_glassBaseR, P_glassBaseG, P_glassBaseB);
  if (U.spillDawn.z > 0.0f) {
    float dew = 0.0f;
    float2 dnDew = 0.0f;
    float dewSparkle = 0.0f;
    float wiped = U.rippleA.x > 0.0f ? smoothstep(U.rippleA.y, U.rippleA.y - P_dewWipeSoft, length(pl)) : 0.0f;
    if (wiped < 1.0f) {
      float2 dp = pl + g * P_dewShake;
#ifdef DEW_APPLE_TIER
      float2 nDew = 0.0f, wDew = 0.0f;
      dew = dewBeadsLive(dp, 1.0f / (U.sunPos.w * U.paneState.x), wiped, nDew, wDew);
      dnDew = nDew * dew;
      float focus = 1.0f - dot(wDew, wDew);
      dewSparkle = focus * focus * dew;
#else
      float2 duv = dp * U.dewUV.xy + U.dewUV.zw;
      half4 dd = dewTex0.sample(lin, duv);
      half wf = 1.0h;
      if (wiped > 0.0f && dd.r > 0.0h) {
        half2 ab = dewTex1.sample(lin, duv).rg * 8.0h;
        wf = saturate(ab.x - ab.y * half(wiped)) / max(min(ab.x, 1.0h), 1e-3h);
      }
      dew = float(dd.r * wf);
      dnDew = float2(dd.gb) * (0.25f * float(wf));
      dewSparkle = float(dd.a * wf);
#endif
    }

    float clear = max(P_dewClear * dew, P_dewWipeClear * wiped);
    float2 off = slope * P_refract - dnDew * P_dewLens;
    float2 qBase = q * U.spans.xy + 0.5f;
    float2 oUv = off * U.spans.xy;
    float3 through = float3(sunriseLUT.sample(lin, qBase + oUv * (1.0f - P_dispersion)).r,
                            sunriseLUT.sample(lin, qBase + oUv).g,
                            sunriseLUT.sample(lin, qBase + oUv * (1.0f + P_dispersion)).b);
    here = float3(sunriseLUT.sample(lin, qBase).rgb);
    through *= clamp(1.0f - P_caustic * lap, 0.25f, 3.0f);
    glass += through * float3(P_glassTintR, P_glassTintG, P_glassTintB) * mix(P_transmit, P_dewTransmit, clear);
    glass += here * (float3(P_hazeTintR, P_hazeTintG, P_hazeTintB) * (P_haze * (1.0f - clear)) + P_dewSparkle * dewSparkle);

    float2 s = slope + dnDew * P_dewGlintTilt;
    float2 vSun = U.sunPos.xy - q;
    float dSun = length(vSun);
    float2 toSun = vSun / max(dSun, 1e-6f);
    float proj = dot(s, toSun);
    if (proj < 0.0f) {
      float s2 = dot(s, s);
      if (s2 < (-2.0f * P_glintTilt * proj + P_glintTilt * P_glintTilt * proj * proj)) {
        float ndh = (1.0f - P_glintTilt * proj) * rsqrt(s2 + 1.0f) * U.glintA.x;
        float gl = pow(ndh, P_glintPower);
        float sunNear = exp(-dSun / P_glintReach);
        glass += U.sunCol.rgb * (P_glint * (gl - U.glintA.y) * (sunNear + P_glintFloor) * U.spillDawn.z);
      }
    }
  }

  float top = smoothstep(P_topBoxLow, P_topBoxHigh, q.y - slope.y * P_reflDistort);
  glass += float3(P_reflColorR, P_reflColorG, P_reflColorB) * (P_topBox * top);

  if (dIn > -0.012f) {
    float2 toSun = normalize(U.sunPos.xy - q + 1e-6f);
    float facing = saturate(dot(outward, toSun) * 0.5f + 0.5f);
    float rd = dIn / P_rimWidth;
    glass += float3(P_rimColorR, P_rimColorG, P_rimColorB)
             * (P_rim * exp(-rd * rd) * mix(0.25f, 1.0f, facing * facing) * (0.3f + here.r));
  }

  float3 inside = glass * U.paneState.z;
  float3 acc;
  float outAlpha;
  if (cover >= 1.0f) {
    acc = inside;
    outAlpha = U.spillDawn.x;
  } else {
    float3 outside = 0.0f;
    if (U.spillDawn.z > 0.0f && U.spillDawn.y > 0.0f) {
      float2 edge = clamp(pl, -U.paneGeom.zw, U.paneGeom.zw) * U.paneState.x + U.paneGeom.xy;
      float3 edgeLight = float3(sunriseLUT.sample(lin, edge * U.spans.xy + 0.5f).rgb);
      outside = edgeLight * (U.spillDawn.y * exp(-max(d, 0.0f) * U.paneState.x / P_spillWidth));
    }
    acc = mix(outside, inside, cover);
    float keep = mix(U.screenAlpha.z, U.screenAlpha.z * (1.0f - U.paneState.z), cover);
    outAlpha = 1.0f - pow(max(keep, 1e-6f), 1.0f / 2.2f);
  }

  float3 c = pow(toneMapF(acc * P_exposure), float3(1.0f / 2.2f)) + dither;
  return float4(saturate(c) * U.screenAlpha.x, outAlpha * U.screenAlpha.x);
}
"""#
}
