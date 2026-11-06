// Generated Metal source for the first-launch intro (6 s). Its generator isn't part of this repository: edit the
// source here.

/// The first-launch intro's Metal source (`GlassIntro`), compiled when it plays.
enum GlassIntroShader {
  /// When the screen starts to darken (seconds since the first frame).
  static let asideAt: Double = 0.1
  /// When the glow behind the window is gone (seconds); 0: it goes with the sheet.
  static let glowEnd: Double = 0
  static let source = #"""
// The look's settings are constants; P holds what the app passes for the window about to open, in order:
// paneHalfX, paneHalfY, paneCenterX, paneCenterY, paneRadius, sheet.

#include <metal_stdlib>
using namespace metal;

#define P_exposure 0.9f
#define P_roomFromR 0.2f
#define P_roomFromG 0.2f
#define P_roomFromB 0.21f
#define P_roomToR 0.004f
#define P_roomToG 0.004f
#define P_roomToB 0.005f
#define P_darkStart 0.1f
#define P_darkDur 0.8f
#define P_undimStart 3.8f
#define P_undimDur 2.2f
#define P_vignette 0.4f
#define P_undimMid 0.0f
#define P_undimMidLevel 0.45f
#define P_undimEnd 8.95f
#define P_paneHalfX P[0]
#define P_paneHalfY P[1]
#define P_paneRadius P[4]
#define P_paneCenterX P[2]
#define P_paneCenterY P[3]
#define P_paneStart 0.35f
#define P_paneFade 0.6f
#define P_paneOmega 9.0f
#define P_paneZeta 0.75f
#define P_paneScaleFrom 0.94f
#define P_paneRiseFrom -0.04f
#define P_dawnStart 0.6f
#define P_dawnDur 1.8f
#define P_sunRiseStart 0.7f
#define P_sunRiseDur 3.2f
#define P_sunFromX 0.0f
#define P_sunFromY -0.45f
#define P_sunToX 0.0f
#define P_sunToY -0.291f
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
#define P_sunEdge 2.0f
#define P_sunI 0.7728f
#define P_sunLowR 0.7949f
#define P_sunLowG 0.7949f
#define P_sunLowB 0.0401f
#define P_sunHighR 1.0f
#define P_sunHighG 0.9f
#define P_sunHighB 0.72f
#define P_sunLowI 0.8348f
#define P_sunHighY 0.25f
#define P_sunSquash 0.7171f
#define P_haloR 0.0359f
#define P_haloI 1.1808f
#define P_bloomR 0.1689f
#define P_bloomI 0.2761f
#define P_roseI 0.0f
#define P_roseR 0.5f
#define P_roseColR 0.9967f
#define P_roseColG 0.3643f
#define P_roseColB 1.0164f
#define P_scatterI 0.2272f
#define P_scatterR 0.3585f
#define P_discWhite 0.2808f
#define P_horizonDark 0.3628f
#define P_horizonDarkH 0.0787f
#define P_horizonDarkW 0.3369f
#define P_swellI 0.0f
#define P_swellStart 5.5f
#define P_swellDur 4.0f
#define P_hillX 0.12f
#define P_hillW 0.32f
#define P_hillH 0.0f
#define P_hill2X -0.3f
#define P_hill2W 0.25f
#define P_hill2H 0.0f
#define P_crestI 0.0f
#define P_crestW 0.012f
#define P_crestReach 0.22f
#define P_beamsI 0.0f
#define P_beamsSharp 2.5f
#define P_beamsReach 0.35f
#define P_sweepSoft 0.0f
#define P_sweepFrom -0.45f
#define P_sweepTo 0.6f
#define P_sweepDur 5.0f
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
#define P_causticDark 1.0f
#define P_glint 1.2f
#define P_glintTilt 0.06f
#define P_glintPower 3000.0f
#define P_glintReach 0.25f
#define P_glintFloor 0.02f
#define P_reflDistort 0.6f
#define P_reflColorR 0.75f
#define P_reflColorG 0.85f
#define P_reflColorB 1.0f
#define P_sheen 0.0f
#define P_sheenDirX 1.0f
#define P_sheenDirY 0.6f
#define P_sheenOffset 0.1f
#define P_sheenWidth 0.05f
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
#define P_edgeDark 0.0f
#define P_edgeFade 0.006f
#define P_spill 0.06f
#define P_spillWidth 0.05f
#define P_edgeGlow 0.0f
#define P_edgeGlowWidth 0.01f
#define P_auraI 0.0f
#define P_auraWidth 0.03f
#define P_auraWide 0.12f
#define P_auraWideI 0.35f
#define P_auraPower 1.0f
#define P_auraLowR 1.0f
#define P_auraLowG 0.55f
#define P_auraLowB 0.25f
#define P_auraMidR 0.95f
#define P_auraMidG 0.4f
#define P_auraMidB 0.55f
#define P_auraHighR 0.45f
#define P_auraHighG 0.45f
#define P_auraHighB 1.0f
#define P_auraMidAt 0.5f
#define P_auraSides 1.0f
#define P_auraTop 1.0f
#define P_auraStart 1.0f
#define P_auraDur 2.5f
#define P_auraRest 0.5f
#define P_auraDrift 0.0f
#define P_auraDriftAmt 0.15f
#define P_auraRing 0.0f
#define P_auraRingWidth 0.04f
#define P_auraBreath 0.0f
#define P_auraBreathRate 1.2f
#define P_auraCover 0.0f
#define P_auraRestShift 0.0f
#define P_auraOut 0.0f
#define P_auraOutDur 1.0f
#define P_auraRestLow 1.0f
#define P_auraRestCover -1.0f
#define P_sheet P[5]
#define P_sheetFadeStart 0.0f
#define P_sheetFadeDur 0.0f
#define P_studyCardR 0.0f
#define P_studyCardG 0.0f
#define P_studyCardB 0.0f
#define P_dropTime 2.4f
#define P_dropX 0.0f
#define P_dropY 0.0f
#define P_domeAmp 0.006f
#define P_domeR 0.05f
#define P_domeRise 0.12f
#define P_domeDecay 0.35f
#define P_ringAmp 0.0016f
#define P_ringSpeed 0.26f
#define P_ringLength 0.075f
#define P_ringSpread 0.15f
#define P_ringFront 0.014f
#define P_ringFollow 0.9f
#define P_ringDecay 2.2f
#define P_ringFalloff 0.12f
#define P_reflect 0.12f
#define P_ringLine 0.0f
#define P_ringLineWidth 0.0025f
#define P_ringLineDecay 2.5f
#define P_ringLineColorR 1.0f
#define P_ringLineColorG 0.93f
#define P_ringLineColorB 0.86f
#define P_dew 1.0f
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
#define P_dewLow 0.0f
#define P_dewLowFrom -0.25f
#define P_dewLowTo 0.2f
#define P_dewLens 0.35f
#define P_dewClear 0.5f
#define P_dewTransmit 0.6f
#define P_dewSparkle 0.25f
#define P_dewRim 0.0f
#define P_dewRimStart 0.68f
#define P_dewGlint 0.0f
#define P_dewGlintTilt 0.15f
#define P_dewShake 0.05f
#define P_dewStart 0.0f
#define P_dewGrow 0.0f
#define P_dewSpread 0.0f
#define P_dewWhite 0.0f
#define P_dewPop 0.0f
#define P_dewFlat 0.0f
#define P_mist 0.0f
#define P_mistColorR 1.0f
#define P_mistColorG 0.96f
#define P_mistColorB 0.92f
#define P_mistBase 0.02f
#define P_mistGlow 0.9f
#define P_mistPatch 0.35f
#define P_mistScale 3.0f
#define P_mistStart 0.0f
#define P_mistGrow 0.01f
#define P_mistWipe 0.0f
#define P_mistWipeSoft 0.12f
#define P_mistBeadClear 1.0f
#define P_mistWhite 0.0f
#define P_mistEdge 0.0f
#define P_mistEdgeWidth 0.1f
#define P_mistCenter 0.2f
#define P_mistEdgeWarp 0.03f
#define P_mistBottom 0.6f
#define P_dewWipe 1.0f
#define P_dewWipeSoft 0.06f
#define P_dewWipeClear 0.5f
#define P_dewWipeBig 1.0f
#define P_desktop 0.0f
#define P_desktopDim 0.93f
#define P_desktopThrough 0.45f
#define P_desktopBlur 6.0f
#define P_desktopRefract 0.6f
#define P_overlay 1.0f
#define P_tonemapHue 0.8483f
#define P_tonemapSoft 1.0f
#define P_supersample 1.0f

#define V(name) (P_##name)
#define V2(name) float2(P_##name##X, P_##name##Y)
#define V3(name) float3(P_##name##R, P_##name##G, P_##name##B)

// MARK: Helpers

static float ease(float x) { x = saturate(x); return x * x * (3.0 - 2.0 * x); }

/// 0 → 1 damped spring (overshoots when zeta < 1).
static float spring(float t, float omega, float zeta) {
  if (t <= 0.0) return 0.0;
  float wd = omega * sqrt(max(1.0 - zeta * zeta, 1e-4));
  return 1.0 - exp(-zeta * omega * t) * (cos(wd * t) + zeta * omega / wd * sin(wd * t));
}

static float sdRoundRect(float2 p, float2 b, float r) {
  float2 q = abs(p) - b + r;
  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
}

static float hash12(float2 p) {
  float3 p3 = fract(float3(p.xyx) * 0.1031);
  p3 += dot(p3, p3.yzx + 33.33);
  return fract((p3.x + p3.y) * p3.z);
}

static float3 aces(float3 x) {
  return saturate((x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14));
}

/// ACES per channel washes bright warm light out to cream; `tonemapHue` blends towards ACES on the luminance alone,
/// which keeps the hue (so bright amber stays amber), kept in gamut by scaling the colour down rather than clipping it.
static float3 toneMap(float3 x, float hue, float soft) {
  float3 a = aces(x);
  if (hue <= 0.0) return a;
  float L = dot(x, float3(0.2126, 0.7152, 0.0722));
  float3 h = x * (aces(float3(L)).x / max(L, 1e-6));
  float m = max(h.r, max(h.g, h.b));
  if (soft > 0.0) {
    // Out of gamut: fade towards white at the same lightness, only as far as needed, as film does. Scaling down
    // instead flattens the brightest area into a plateau with a hard edge.
    float Lh = dot(h, float3(0.2126, 0.7152, 0.0722));
    float3 w = mix(h, float3(Lh), saturate((m - 1.0) / max(m - Lh, 1e-4)));
    h = mix(h / max(1.0, m), w, soft);
  } else {
    h /= max(1.0, m);
  }
  return mix(a, h, hue);
}

// MARK: Sunrise far behind the glass

static float dawnLevel(float t, constant float* P) {
  return ease((t - V(dawnStart)) / V(dawnDur));
}

/// The sun keeps climbing slowly for the whole intro, quickest as it clears the horizon.
static float2 sunPosition(float t, constant float* P) {
  float k = saturate((t - V(sunRiseStart)) / V(sunRiseDur));
  k = 1.0 - (1.0 - k) * (1.0 - k);
  return mix(V2(sunFrom), V2(sunTo), k);
}

/// 0 at the horizon → 1 once the sun is `sunHighY` above it: drives its colour (deep orange → gold → white) and
/// strength, and how flattened its halo is.
static float sunElevation(float2 sun, constant float* P) {
  return saturate((sun.y - V(horizonY)) / V(sunHighY));
}

/// The skyline: the horizon, raised by up to two soft hills (both flat when their heights are 0).
static float skyline(float x, constant float* P) {
  float u = (x - V(hillX)) / V(hillW);
  float v = (x - V(hill2X)) / V(hill2W);
  return V(horizonY) + V(hillH) * exp(-u * u) + V(hill2H) * exp(-v * v);
}

/// The light seen straight through the glass at `q`.
static float3 sunrise(float2 q, float t, constant float* P) {
  float dawn = dawnLevel(t, P);
  if (dawn <= 0.0) return 0.0;
  float2 sun = sunPosition(t, P);
  float elev = sunElevation(sun, P);
  float above = q.y - skyline(q.x, P);

  // Sky: night blue high up, warming towards the horizon; darker below it.
  float sk = saturate(above / V(skyHeight));
  float3 sky = mix(V3(skyHorizon), V3(skyTop), pow(sk, V(skyCurve)));
  sky *= mix(1.0, 1.0 - V(groundDark), smoothstep(0.0, -V(groundFade), above));

  // The flat horizon glow: wide, low, centred under the sun; it spreads and lifts as the sun clears the horizon.
  float bx = (q.x - sun.x) / (V(bandWidth) * (1.0 + 0.6 * elev));
  float by = above / (V(bandHeight) * (1.0 + elev));
  float band = exp(-bx * bx - by * by);

  // Sun disc (round), halo and bloom; near the horizon the halo is squashed (wider than tall).
  float squash = mix(V(sunSquash), 1.0, elev);
  float2 v = q - sun;
  float d = length(float2(v.x * squash, v.y));
  float rr = length(v) / V(sunR);
  float disc = exp(-pow(rr, V(sunEdge))) * smoothstep(-V(horizonSoft), V(horizonSoft), above);
  float hr = d / V(haloR);
  float halo = 1.0 / pow(1.0 + hr * hr, 1.5);
  float bloom = exp(-d / V(bloomR));

  float3 sunCol = mix(V3(sunLow), V3(sunHigh), elev);
  float3 glowCol = mix(V3(glowLow), V3(glowHigh), elev);
  float strength = mix(V(sunLowI), 1.0, elev) * dawn;
  // The ground (or the hill) blocks the light behind it.
  float hide = 1.0 - V(groundBlock) * smoothstep(0.0, -V(groundFade), above);

  // A wide rose wash beyond the glow, so the light fades out through pink towards the night sky, as at dawn, rather
  // than through brown.
  float rose = exp(-d / V(roseR));
  // Light scattered far through the frosting: a long, soft tail around the sun that still reaches the top of the
  // glass, as real light would, rather than leaving it black.
  float sr = d / V(scatterR);
  float scatter = 1.0 / (1.0 + sr * sr);

  float3 c = sky * V(skyI) * dawn
           + glowCol * V(bandI) * band * dawn * (0.6 + 0.4 * elev) * hide
           + (glowCol * V(bloomI) * bloom + sunCol * V(haloI) * halo + V3(roseCol) * V(roseI) * rose
              + mix(glowCol, sunCol, 0.5) * V(scatterI) * scatter) * strength * hide
           + mix(sunCol, float3(1.0, 0.95, 0.85), V(discWhite)) * V(sunI) * disc * strength;
  // Low down, light crosses far more air, so the sky along the horizon is dimmer and redder, except right at the sun:
  // the sides of the horizon go dark while the glow above the sun stays bright.
  if (V(horizonDark) > 0.0) {
    float low = exp(-max(above, 0.0) / V(horizonDarkH));
    float aside = smoothstep(0.0, V(horizonDarkW), abs(q.x - sun.x));
    c *= 1.0 - V(horizonDark) * low * aside;
  }
  // Optionally the light swells at the end, as the room fills with morning light.
  c *= 1.0 + V(swellI) * ease((t - V(swellStart)) / V(swellDur));

  // With the sun still behind the hill: the crest lit from behind, brightest right above the sun, a thin bright line
  // on the sky side fading fast into the hill.
  if (V(crestI) > 0.0) {
    float cw = above > 0.0 ? V(crestW) : V(crestW) * 0.35;
    float cy = above / cw;
    float cx = (q.x - sun.x) / V(crestReach);
    c += sunCol * V(crestI) * exp(-cy * cy - cx * cx) * strength;
  }

  // Soft beams fanning up from behind the hill, only over the sky.
  if (V(beamsI) > 0.0) {
    float a = atan2(v.y, v.x);
    float drift = t * 0.03;
    float n = 0.45 * sin(a * 23.0 + 1.3 + drift) + 0.30 * sin(a * 41.0 + 0.7 - drift * 1.3) + 0.25 * sin(a * 67.0 + 2.1 + drift * 0.6);
    float beam = pow(saturate(0.5 + 0.5 * n), V(beamsSharp));
    float reach = exp(-length(v) / V(beamsReach)) * smoothstep(0.0, 0.03, above) * smoothstep(0.0, 0.12, v.y);
    c += glowCol * V(beamsI) * beam * reach * strength;
  }

  // Optionally the light washes up over the glass: lit below a soft front that climbs as dawn comes.
  if (V(sweepSoft) > 0.0) {
    float front = mix(V(sweepFrom), V(sweepTo), ease((t - V(dawnStart)) / V(sweepDur)));
    c *= smoothstep(front + V(sweepSoft), front - V(sweepSoft), q.y);
  }
  return c;
}

// MARK: The drop

/// Height of the drop's wave at distance `r`, `tau` seconds after it lands. The crest sits at R = speed·tau, with a
/// sharp outer edge and, behind it, a trough and one faint follower. At tau ≈ 0, R ≈ 0, so the same profile is a
/// lens-like dome at the drop, which then opens into the ring.
static float pulse(float r, float tau, constant float* P) {
  if (tau <= 0.0) return 0.0;
  float R = V(ringSpeed) * tau;
  float x = r - R;
  float k = 6.2831853 / (V(ringLength) * (1.0 + V(ringSpread) * tau));
  float h;
  if (x > 0.0) {
    float u = x / V(ringFront);
    h = exp(-u * u);
  } else {
    float u = x / (V(ringFollow) * 6.2831853 / k);
    h = cos(k * x) * exp(-u * u);
  }
  float amp = V(ringAmp) * exp(-tau / V(ringDecay)) / sqrt(1.0 + R / V(ringFalloff)) * smoothstep(0.0, V(domeRise), tau);
  return amp * h;
}

/// Height field over the pane (pane-local units) with its gradient and Laplacian. Edge reflections, when on, come from
/// mirror images of the drop across the four edges.
static float rippleField(float2 p, float tau, float2 size, constant float* P, thread float2& grad, thread float& lap) {
  grad = 0.0;
  lap = 0.0;
  if (tau <= 0.0) return 0.0;
  float2 c = V2(drop);
  float R = V(reflect);
  float2 srcs[5] = {
    c,
    float2(2.0 * size.x - c.x, c.y), float2(-2.0 * size.x - c.x, c.y),
    float2(c.x, 2.0 * size.y - c.y), float2(c.x, -2.0 * size.y - c.y),
  };
  float gains[5] = {1.0, R, R, R, R};
  const float e = 0.0016;
  int count = R > 0.0 ? 5 : 1;
  float h = 0.0;
  for (int i = 0; i < count; i++) {
    float2 v = p - srcs[i];
    float r = max(length(v), 2.0 * e);
    float f0 = pulse(r - e, tau, P);
    float f1 = pulse(r, tau, P);
    float f2 = pulse(r + e, tau, P);
    float df = (f2 - f0) / (2.0 * e);
    float d2f = (f2 - 2.0 * f1 + f0) / (e * e);
    h += gains[i] * f1;
    grad += gains[i] * df * v / r;
    lap += gains[i] * (d2f + df / r);
  }

  // The lens: a clear dome swells at the drop, magnifying the light behind it, then sinks as the ring leaves.
  {
    float2 v = p - c;
    float r2 = dot(v, v);
    float s2 = V(domeR) * V(domeR);
    float k = V(domeAmp) * smoothstep(0.0, V(domeRise), tau) * exp(-tau / V(domeDecay));
    float gd = exp(-r2 / s2);
    h += k * gd;
    grad += -k * gd * 2.0 * v / s2;
    lap += k * gd * (4.0 * r2 / (s2 * s2) - 4.0 / s2);
  }
  return h;
}

// MARK: Shading

/// Old-window waviness: a faint, static, smooth unevenness in the glass (a few long waves in fixed directions). It
/// bends the light behind just enough to read as glass, and sparkles near the sun.
static float2 glassWaviness(float2 p, constant float* P) {
  if (V(waviness) <= 0.0) return 0.0;
  const float2 dirs[6] = {float2(0.96, 0.28), float2(-0.42, 0.91), float2(0.71, -0.70),
                          float2(-0.88, -0.47), float2(0.17, 0.99), float2(0.55, 0.83)};
  const float freqs[6] = {1.0, 1.37, 1.91, 2.63, 3.71, 5.17};
  const float phases[6] = {0.3, 1.7, 4.1, 2.2, 5.3, 0.9};
  float2 g = 0.0;
  for (int i = 0; i < 6; i++) {
    float k = V(wavinessScale) * freqs[i];
    g += dirs[i] * cos(dot(dirs[i], p) * k + phases[i]) / freqs[i];
  }
  return g * V(waviness);
}

/// Smooth value noise (0...1), for soft patches.
static float valueNoise(float2 p) {
  float2 i = floor(p);
  float2 f = p - i;
  f = f * f * (3.0 - 2.0 * f);
  return mix(mix(hash12(i), hash12(i + float2(1.0, 0.0)), f.x),
             mix(hash12(i + float2(0.0, 1.0)), hash12(i + float2(1.0, 1.0)), f.x), f.y);
}

/// Dew on the glass: beads in three sizes, each size from its own turned, jittered grid with at most one bead per cell.
/// A bead is at most half a cell across, so a point only checks the four cells nearest it. On frosted glass the water
/// spreads, so a bead is a low, soft lens: its surface rises smoothly from its edge (no hard rim) and tilts only a
/// little. Returns how much of the point the bead covers (soft towards its edge) and writes the tilt (`n`) and the
/// point's place in the bead (`w`, unit radius). The dew is patchy (`dewPatch`), can thin out upwards (`dewLow`), and
/// `wipe` (0...1) clears the two smaller sizes (and the big one too with `dewWipeBig`). With `dewGrow` > 0 the beads condense over time, each starting at its own
/// moment within `dewSpread`.
static float dewBeads(float2 p, float t, float px, float wipe, constant float* P, thread float2& n, thread float2& w) {
  n = 0.0;
  w = 0.0;
  float cover = 0.0;
  float cell = V(dewCell);
  float amount = mix(1.0 - V(dewPatch), 1.0, valueNoise(p * V(dewPatchScale) + 17.0));
  amount *= 1.0 - V(dewLow) * smoothstep(V(dewLowFrom), V(dewLowTo), p.y);
  const float angles[3] = {0.0, 0.61, 1.27};
  for (int layer = 0; layer < 3; layer++) {
    float cs = cos(angles[layer]), sn = sin(angles[layer]);
    float2 pp = float2(cs * p.x - sn * p.y, sn * p.x + cs * p.y) / cell;
    float2 first = floor(pp - 0.5);
    float salt = float(layer) * 41.7;
    float density = mix(V(dewDensity), V(dewDensityBig), float(layer) * 0.5) * amount;
    float keep = 1.0 - wipe * (layer == 0 ? 1.0 : (layer == 1 ? max(0.7, V(dewWipeBig)) : V(dewWipeBig)));
    float best = 1.0;
    for (int k = 0; k < 4; k++) {
      float2 id = first + float2(k & 1, k >> 1);
      // Fades out rather than being cut where the amount changes across it.
      float present = saturate((density * keep - hash12(id + salt)) / mix(0.08, 0.012, V(dewPop)));
      if (present <= 0.0) continue;
      float size = mix(V(dewSizeMin), V(dewSize), hash12(id * 1.37 + salt + 3.1));
      float when = hash12(id * 2.13 + salt + 1.3);
      float grow = V(dewGrow) > 0.0 ? ease((t - V(dewStart) - when * V(dewSpread)) / V(dewGrow)) : 1.0;
      if (grow <= 0.0) continue;
      float R = size * mix(0.25, 1.0, grow);
      float2 c = id + float2(hash12(id * 0.71 + salt + 7.7), hash12(id * 1.91 + salt + 5.3));
      float2 d = pp - c;
      // Back to screen directions, then heavier at the bottom: the bead sags a little, reaching further down than up.
      float2 v = float2(cs * d.x + sn * d.y, -sn * d.x + cs * d.y) / R;
      v.y *= v.y > 0.0 ? 1.0 + V(dewSag) : 1.0 - V(dewSag);
      float r = length(v);
      if (r >= best) continue;
      // Soft towards the edge, and fainter when smaller than a pixel.
      float cov = smoothstep(1.0, 1.0 - V(dewEdge), r) * saturate(cell * R / px) * present * mix(grow, saturate(grow * 5.0), V(dewPop));
      if (cov <= 0.0) continue;
      best = r;
      // A bigger bead lies over the smaller ones it touches.
      cover = max(cover, cov);
      w = v;
      n = v * (1.0 - r * r) * V(dewSteep);
    }
    cell *= V(dewCellGrow);
  }
  return cover;
}

/// Faint cool front reflections (a soft box above the screen and a diagonal sheen). Ripples bend them, which shows
/// the waves even where the sunlight is dim.
static float3 frontReflection(float2 q, constant float* P) {
  float2 dir = normalize(V2(sheenDir));
  float u = (dot(q, dir) - V(sheenOffset)) / V(sheenWidth);
  float band = exp(-u * u);
  float top = smoothstep(V(topBoxLow), V(topBoxHigh), q.y);
  return V3(reflColor) * (V(sheen) * band + V(topBox) * top);
}

struct PaneState {
  float2 center;
  float scale;
  float alpha;
};

static PaneState paneState(float t, constant float* P) {
  float k = spring(t - V(paneStart), V(paneOmega), V(paneZeta));
  PaneState s;
  s.scale = mix(V(paneScaleFrom), 1.0, k);
  s.center = V2(paneCenter) + float2(0.0, mix(V(paneRiseFrom), 0.0, k));
  s.alpha = ease((t - V(paneStart)) / V(paneFade));
  return s;
}

// MARK: The desktop (live demo)

/// The real desktop behind the intro (a screenshot taken just before it starts), in linear light. `lod` blurs it.
static float3 desktop(texture2d<float> desk, float2 q, float W, float H, float lod) {
  constexpr sampler s(filter::linear, mip_filter::linear, address::clamp_to_edge);
  float2 uv = float2(q.x * H + 0.5 * W, 0.5 * H - q.y * H) / float2(W, H);
  return pow(desk.sample(s, uv, level(lod)).rgb, float3(2.2));
}

/// 0 → 1 as the screen darkens at the start, and back to 0 as the darkening lifts at the end, while the ripple's last
/// bounces die out.
static float darkLevel(float t, constant float* P) {
  // A two-stage lift when undimMid is set: linearly to undimMidLevel by undimMid, then the rest eased by undimEnd.
  float lift = ease((t - V(undimStart)) / V(undimDur));
  if (V(undimMid) > 0.0) {
    float a = saturate((t - V(undimStart)) / max(0.01, V(undimMid) - V(undimStart))) * V(undimMidLevel);
    float b = ease((t - V(undimMid)) / max(0.01, V(undimEnd) - V(undimMid))) * (1.0 - V(undimMidLevel));
    lift = a + b;
  }
  return ease((t - V(darkStart)) / V(darkDur)) * (1.0 - lift);
}

static float desktopDarkening(float t, constant float* P) {
  return mix(1.0, 1.0 - V(desktopDim), darkLevel(t, P));
}

static float3 roomColor(float2 q, float t, constant float* P) {
  float dk = darkLevel(t, P);
  float3 room = mix(V3(roomFrom), V3(roomTo), dk);
  return room * (1.0 - V(vignette) * dot(q, q));
}

/// Light from the sunrise leaking past the frame onto the dark room: the light at the nearest point of the glass,
/// fading with the distance from the frame.
static float3 spillColor(float2 pl, float d, float t, PaneState ps, constant float* P) {
  if (V(spill) <= 0.0) return 0.0;
  float2 edge = clamp(pl, -V2(paneHalf), V2(paneHalf)) * ps.scale + ps.center;
  // Seen against the room, so it fades as the room gets brighter again when the darkening lifts.
  float against = (1.0 - V(desktopDim)) / desktopDarkening(t, P);
  return sunrise(edge, t, P) * V(spill) * exp(-max(d, 0.0) * ps.scale / V(spillWidth)) * ps.alpha * against;
}

static float3 glassColor(float2 q, float2 pl, float d, float t, PaneState ps, constant float* P,
                         texture2d<float> desk, float W, float H, thread float3& base) {
  float2 size = V2(paneHalf);
  float rad = V(paneRadius);
  float tau = t - V(dropTime);

  float2 g;
  float lap;
  rippleField(pl, tau, size, P, g, lap);
  float wave = length(g);
  float edgeIn = smoothstep(0.0, V(edgeFade), -d);
  g *= edgeIn;
  lap *= edgeIn;

  // Rounded glass edge: the surface falls away over `bevelWidth`, so the normals tilt outwards there.
  const float eps = 0.0008;
  float2 outward = normalize(float2(sdRoundRect(pl + float2(eps, 0), size, rad) - sdRoundRect(pl - float2(eps, 0), size, rad),
                                    sdRoundRect(pl + float2(0, eps), size, rad) - sdRoundRect(pl - float2(0, eps), size, rad)) + 1e-6);
  float bt = saturate(1.0 + d / V(bevelWidth));
  float2 slope = g - outward * V(bevelSlope) * bt * bt + glassWaviness(pl, P);

  // Dew: the passing ring shakes the beads, and can wipe the finer ones (and the mist they make) away as it goes.
  float2 dn = 0.0, dw = 0.0;
  float dew = 0.0, wiped = 0.0;
  if (V(dew) > 0.0) {
    if (tau > 0.0 && V(dewWipe) > 0.0) {
      float ringR = V(ringSpeed) * tau;
      wiped = V(dewWipe) * smoothstep(ringR, ringR - V(dewWipeSoft), length(pl - V2(drop)));
    }
    dew = V(dew) * dewBeads(pl + g * V(dewShake), t, 1.0 / (H * ps.scale), wiped, P, dn, dw);
  }
  // Water fills the frosting's roughness, so the glass is clear under a bead (and where the ring wiped the mist).
  float clear = max(V(dewClear) * dew, V(dewWipeClear) * wiped);
  float3 n = normalize(float3(-(slope + dn * dew * V(dewGlintTilt)), 1.0));

  // Transmitted sunrise, bent by the surface (the dome and crests magnify), split into colours on steep slopes. A bead
  // is a strong little lens: it shows the light behind it upside down, so the glow below lights its top.
  float2 off = slope * V(refract) - dn * V(dewLens) * dew;
  float disp = V(dispersion);
  float3 through = float3(sunrise(q + off * (1.0 - disp), t, P).r,
                          sunrise(q + off, t, P).g,
                          sunrise(q + off * (1.0 + disp), t, P).b);
  // Crests focus the light into bright lines; `causticDark` sets how much the troughs darken in turn.
  through *= clamp(1.0 - V(caustic) * (lap > 0.0 ? lap * V(causticDark) : lap), 0.25, 3.0);
  float3 c = through * V3(glassTint) * mix(V(transmit), V(dewTransmit), clear);

  // The darkened desktop right behind the glass: blurred, bent by the same surface (it's nearer, so less), and split
  // into colours where the ripple is steep.
  base = 0.0;
  if (V(desktop) > 0.0) {
    float2 doff = off * V(desktopRefract);
    float lod = V(desktopBlur) * (1.0 - clear);
    base = float3(desktop(desk, q + doff * (1.0 - disp), W, H, lod).r,
                  desktop(desk, q + doff, W, H, lod).g,
                  desktop(desk, q + doff * (1.0 + disp), W, H, lod).b);
    base *= desktopDarkening(t, P) * V(desktopThrough) * clamp(1.0 - V(caustic) * lap, 0.25, 3.0);
  }

  // Light scattered in the glass itself: the sheet glows around the sun and along the horizon, not everywhere.
  float3 here = sunrise(q, t, P);
  c += here * V(haze) * V3(hazeTint) * (1.0 - clear);

  // Glints where a slope bends the sun's light straight at the viewer.
  float2 sun = sunPosition(t, P);
  float2 toSun = normalize(sun - q + 1e-6);
  float3 hv = normalize(float3(toSun * V(glintTilt), 1.0));
  float gl = pow(saturate(dot(n, hv)), V(glintPower));
  float gl0 = pow(saturate(hv.z), V(glintPower));
  float sunNear = exp(-length(sun - q) / V(glintReach));
  float elev = sunElevation(sun, P);
  c += mix(V3(sunLow), V3(sunHigh), elev) * V(glint) * max(gl - gl0, 0.0) * (sunNear + V(glintFloor)) * dawnLevel(t, P);

  // Cool front reflections, bent harder than the transmitted light.
  c += frontReflection(q - slope * V(reflDistort), P);

  // A thin lit edge, brightest where it faces the sun, and a darker line just inside it for thickness.
  float facing = saturate(dot(outward, toSun) * 0.5 + 0.5);
  float rd = d / V(rimWidth);
  c += V3(rimColor) * V(rim) * exp(-rd * rd) * mix(0.25, 1.0, facing * facing) * (0.3 + here.r);
  float ew = d / V(edgeGlowWidth);
  c += V3(rimColor) * V(edgeGlow) * wave * exp(-ew * ew) * (0.25 + here.r);
  if (V(ringLine) > 0.0 && tau > 0.0) {
    float x = (length(pl - V2(drop)) - V(ringSpeed) * tau) / V(ringLineWidth);
    c += V3(ringLineColor) * V(ringLine) * exp(-x * x) * exp(-tau / V(ringLineDecay)) * edgeIn * (0.35 + here.r);
  }
  float ed = (d + V(bevelWidth) * 0.7) / (V(bevelWidth) * 0.35);
  c *= 1.0 - V(edgeDark) * exp(-ed * ed);

  // Light passes a bead straight instead of scattering in the frosting, so beads catch the light softly where it is
  // bright and all but vanish where it is dark. Optional: a dark outline and a small highlight near the top.
  float focus = 1.0 - dot(dw, dw);
  c += here * V(dewSparkle) * focus * focus * dew;
  float rimDark = V(dewRim) * dew * smoothstep(V(dewRimStart), 1.0, length(dw));
  c *= 1.0 - rimDark;
  base *= 1.0 - rimDark;
  float2 hl = dw - float2(-0.3, 0.4);
  c += V(dewGlint) * dew * exp(-dot(hl, hl) / 0.03) * (V3(reflColor) * 0.15 + here);

  c += here * V(dewFlat) * dew;
  if (V(mist) > 0.0) {
    float wipedM = 0.0;
    if (tau > 0.0 && V(mistWipe) > 0.0) {
      float ringR = V(ringSpeed) * tau;
      wipedM = V(mistWipe) * smoothstep(ringR, ringR - V(mistWipeSoft), length(pl - V2(drop)));
    }
    float2 mp = pl * V(mistScale);
    float patch = 0.6 * valueNoise(mp + 3.1) + 0.4 * valueNoise(mp * 2.3 + 7.7);
    float m = V(mist) * mix(1.0 - V(mistPatch), 1.0, patch) * (1.0 - wipedM) * ease((t - V(mistStart)) / V(mistGrow));
    // As on a real pane: thickest along the (colder) edges and corners, creeping in as it forms, thinner in the middle,
    // with a soft, uneven line between the two (and further up from the bottom edge).
    if (V(mistEdge) > 0.0) {
      float grown = ease((t - V(mistStart)) / V(mistGrow));
      float warp = V(mistEdgeWarp) * (1.2 * valueNoise(pl * 2.6 + 11.0) + 0.55 * valueNoise(pl * 7.0 + 5.0) + 0.25 * valueNoise(pl * 19.0 + 2.0) - 1.0);
      float reach = V(mistEdgeWidth) * mix(0.35, 1.0, grown) * (1.0 + V(mistBottom) * smoothstep(0.0, -size.y, pl.y));
      float edge = 1.0 - smoothstep(0.2 * reach, reach, -d + warp);
      m *= mix(1.0, mix(V(mistCenter), 1.0, edge), V(mistEdge));
    }
    float3 lit = here * V(mistGlow);
    lit = mix(lit, dot(lit, float3(0.2126, 0.7152, 0.0722)) * float3(1.0, 0.99, 0.97), V(mistWhite));
    c = mix(c, lit + V3(mistColor) * V(mistBase), saturate(m) * (1.0 - dew * V(mistBeadClear)));
  }
  if (V(dewWhite) > 0.0 && dew > 0.0) {
    float L = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = mix(c, L * float3(1.04, 0.97, 0.9), V(dewWhite) * dew * saturate(focus));
  }

  c += V3(glassBase);
  return c;
}

// MARK: The glow behind the window

/// 0 → 1 as the darkening lifts: the glow settles.
static float auraResting(float t, constant float* P) {
  float undimEnd = V(undimMid) > 0.0 ? V(undimEnd) : V(undimStart) + V(undimDur);
  return ease((t - V(undimStart)) / max(0.01, undimEnd - V(undimStart)));
}

/// The glow around the sheet at `q`, in display units, added over whatever is behind (0 on the sheet itself).
static float3 aura(float2 q, float t, float px, constant float* P) {
  if (V(auraI) <= 0.0) return 0.0;
  PaneState ps = paneState(t, P);
  float2 size = V2(paneHalf);
  float2 pl = (q - ps.center) / ps.scale;
  float d = sdRoundRect(pl, size, V(paneRadius)) * ps.scale;
  if (d <= 0.0) return 0.0;

  // Up with the dawn, settling once the darkening lifts.
  float rest = auraResting(t, P);
  float level = V(auraI) * ease((t - V(auraStart)) / V(auraDur)) * mix(1.0, V(auraRest), rest) * ps.alpha;
  if (V(auraOut) > 0.0) level *= 1.0 - ease((t - V(auraOut)) / V(auraOutDur));
  if (level <= 0.0) return 0.0;
  if (V(auraBreath) > 0.0) level *= 1.0 + V(auraBreath) * sin(t * V(auraBreathRate) * 6.2831853);

  // Its hue by where round the sheet it is: low (bottom) → mid → high (top), drifting slowly round the edge.
  float2 u = clamp(pl / size, -1.0, 1.0);
  float k = 0.5 + 0.5 * u.y;
  if (V(auraDriftAmt) > 0.0 && V(auraDrift) != 0.0) k += V(auraDriftAmt) * sin(atan2(u.y, u.x) * 2.0 + t * V(auraDrift));
  k = saturate(k + V(auraRestShift) * rest);
  float m = V(auraMidAt);
  float3 col = k < m ? mix(V3(auraLow), V3(auraMid), ease(k / m)) : mix(V3(auraMid), V3(auraHigh), ease((k - m) / (1.0 - m)));
  // Less at the sides and the top than at the bottom, where the sunrise is.
  float side = mix(1.0, V(auraSides), smoothstep(0.6, 1.0, abs(u.x)) * (1.0 - smoothstep(0.2, 1.0, -u.y)));
  float top = mix(1.0, V(auraTop), smoothstep(-0.2, 1.0, u.y));
  top *= mix(1.0, V(auraRestLow), rest * smoothstep(0.6, -1.0, u.y));

  float glow = exp(-pow(d / V(auraWidth), V(auraPower))) + V(auraWideI) * exp(-pow(d / V(auraWide), V(auraPower)));
  // The ring flares it as it reaches the edge.
  float tau = t - V(dropTime);
  if (V(auraRing) > 0.0 && tau > 0.0) {
    float2 edge = clamp(pl, -size, size);
    float reach = length(edge - V2(drop)) - V(ringSpeed) * tau;
    float fr = reach / V(auraRingWidth);
    glow *= 1.0 + V(auraRing) * exp(-fr * fr) * exp(-tau / V(ringDecay));
  }
  // Off the sheet's antialiased edge.
  return col * glow * level * side * top * saturate(d / px - 0.5);
}

/// How much of the sheet (and its darkening) shows: the app's, or the study's fade.
static float sheetLevel(float t, constant float* P) {
  if (V(sheet) >= 0.0) return V(sheet);
  if (V(sheetFadeDur) <= 0.0) return 1.0;
  return 1.0 - ease((t - V(sheetFadeStart)) / V(sheetFadeDur));
}

/// Light (tone-mapped later) for one sample; `base` gets the desktop seen at that sample, which is composited
/// untouched so the first frame matches the real desktop exactly. `keep` gets how much of the desktop stays (for the
/// overlay, which lets the real desktop show through instead of drawing a screenshot of it).
static float3 shade(float2 pix, float W, float H, float t, constant float* P, texture2d<float> desk,
                    thread float3& base, thread float& keep) {
  float2 q = float2(pix.x - 0.5 * W, 0.5 * H - pix.y) / H;
  float px = 1.0 / H;

  PaneState ps = paneState(t, P);
  float2 pl = (q - ps.center) / ps.scale;
  float d = sdRoundRect(pl, V2(paneHalf), V(paneRadius));

  bool live = V(desktop) > 0.0 || V(overlay) > 0.0;
  float3 roomBase = V(desktop) > 0.0 ? desktop(desk, q, W, H, 0.0) * desktopDarkening(t, P) : 0.0;
  float3 roomLight = live ? 0.0 : roomColor(q, t, P);

  float3 outside = roomLight + spillColor(pl, d, t, ps, P);
  float cover = saturate(0.5 - d * ps.scale / px);
  base = roomBase;
  keep = desktopDarkening(t, P);
  if (cover <= 0.0) return outside;
  float3 glassBaseColor;
  float3 glass = glassColor(q, pl, min(d, 0.0), t, ps, P, desk, W, H, glassBaseColor);
  float3 inside = mix(roomLight, glass, ps.alpha);
  base = mix(roomBase, mix(roomBase, glassBaseColor, ps.alpha), cover);
  // The overlay's glass is opaque: the desktop seen through frosted glass is too dim and blurred to matter.
  keep = mix(keep, keep * (1.0 - ps.alpha), cover);
  return mix(outside, inside, cover);
}

kernel void glassIntro(texture2d<float, access::write> out [[texture(0)]],
                       texture2d<float> desk [[texture(1)]],
                       constant float* P [[buffer(0)]],
                       constant float4& frame [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
  float W = frame.y, H = frame.z;
  if (gid.x >= uint(W) || gid.y >= uint(H)) return;
  float t = frame.x;

  float2 q0 = float2(float(gid.x) + 0.5 - 0.5 * W, 0.5 * H - float(gid.y) - 0.5) / H;
  float3 glow = aura(q0, t, 1.0 / H, P);
  float sheet = sheetLevel(t, P);
  float2 seed = float2(gid) + frame.w * 17.0;
  float n = hash12(seed) + hash12(seed + 71.3) - 1.0;
  // The study's stand-in for the app's card, over everything, as the sheet leaves.
  float card = 0.0;
  if (any(V3(studyCard) > 0.0)) {
    PaneState cs = paneState(t, P);
    float cd = sdRoundRect((q0 - cs.center) / cs.scale, V2(paneHalf), V(paneRadius)) * cs.scale;
    card = saturate(0.5 - cd * H) * (1.0 - sheet);
  }
  // The sheet gone, only the glow is left (and nothing else to work out).
  // Premultiplied, over what's behind: in its own colour by `auraCover`, else added as light.
  float cover = V(auraRestCover) >= 0.0 ? mix(V(auraCover), V(auraRestCover), auraResting(t, P)) : V(auraCover);
  float glowAlpha = saturate(cover * max(glow.r, max(glow.g, glow.b)));
  if (sheet <= 0.0) {
    float3 g = glow + (any(glow > 0.0) ? n / 255.0 : 0.0);
    float a = V(overlay) > 0.0 ? glowAlpha : 1.0;
    out.write(mix(float4(saturate(g), a), float4(V3(studyCard), 1.0), card), gid);
    return;
  }

  // 4× rotated-grid supersampling for the videos; one sample live, at full Retina resolution.
  const float2 offs[4] = {float2(0.125, 0.375), float2(0.375, -0.125), float2(-0.125, -0.375), float2(-0.375, 0.125)};
  int samples = V(supersample) > 1.5 ? 4 : 1;
  float3 acc = 0.0, base = 0.0;
  float keep = 0.0;
  for (int i = 0; i < samples; i++) {
    float3 b;
    float k;
    acc += shade(float2(gid) + 0.5 + (samples > 1 ? offs[i] : float2(0.0)), W, H, t, P, desk, b, k);
    base += b;
    keep += k;
  }
  float3 c = pow(base / samples + toneMap(acc / samples * V(exposure), V(tonemapHue), V(tonemapSoft)), float3(1.0 / 2.2));

  // Triangular dither so the dark gradients don't band after encoding.
  c += n / 255.0;
  if (V(overlay) > 0.0) {
    // Premultiplied over the real desktop: it stays at `keep` (darkened, as it would be in gamma space) and the light
    // adds on top; the sheet's share of both fades with it, and the glow adds over everything.
    float4 o = float4(saturate(c), 1.0 - pow(keep / samples, 1.0 / 2.2)) * sheet;
    o = float4(saturate(glow + o.rgb * (1.0 - glowAlpha)), glowAlpha + o.a * (1.0 - glowAlpha));
    out.write(mix(o, float4(V3(studyCard), 1.0), card), gid);
    return;
  }
  out.write(float4(saturate(c + glow), 1.0), gid);
}
"""#
}
