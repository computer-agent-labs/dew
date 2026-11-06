// Generated Metal source for the sign-in card's intro (10.5 s). Its generator isn't part of this repository: edit the
// source here.

/// The first-launch intro's Metal source (`GlassIntro`), compiled when it plays.
enum SignInIntroShader {
  /// When the screen starts to darken (seconds since the first frame).
  static let asideAt: Double = 0.15
  /// When the glow behind the window is gone (seconds); 0: it goes with the sheet.
  static let glowEnd: Double = 0
  /// The ring from the glass's middle that wipes the dew: when it starts (seconds), how fast it grows (screen heights a
  /// second) and its wipe's soft edge (screen heights). 0 speed: no wipe.
  static let ringStart: Double = 3.8
  static let ringSpeed: Double = 0.22
  static let ringSoft: Double = 0.06
  static let source = #"""
// The look's settings are constants; P holds what the app passes for the window about to open, in order:
// paneHalfX, paneHalfY, paneCenterX, paneCenterY, paneRadius, sheet, clock.

#include <metal_stdlib>
using namespace metal;

#define P_exposure 0.7381f
#define P_roomFromR 0.2f
#define P_roomFromG 0.2f
#define P_roomFromB 0.21f
#define P_roomToR 0.004f
#define P_roomToG 0.004f
#define P_roomToB 0.005f
#define P_darkStart 0.15f
#define P_darkDur 1.3f
#define P_undimStart 7.9f
#define P_undimDur 3.1f
#define P_vignette 0.4f
#define P_undimMid 8.22f
#define P_undimMidLevel 0.45f
#define P_undimEnd 9.07f
#define P_paneHalfX P[0]
#define P_paneHalfY P[1]
#define P_paneRadius P[4]
#define P_paneCenterX P[2]
#define P_paneCenterY P[3]
#define P_paneStart 0.6f
#define P_paneFade 0.9f
#define P_paneOmega 7.0f
#define P_paneZeta 0.75f
#define P_paneScaleFrom 0.94f
#define P_paneRiseFrom -0.04f
#define P_dawnStart 1.0f
#define P_dawnDur 2.6f
#define P_sunRiseStart 1.2f
#define P_sunRiseDur 5.0f
#define P_sunFromX 0.0f
#define P_sunFromY -0.45f
#define P_sunToX 0.0f
#define P_sunToY -0.317f
#define P_horizonY -0.305f
#define P_horizonSoft 0.02f
#define P_groundFade 0.03f
#define P_groundDark 0.85f
#define P_groundBlock 0.92f
#define P_skyHeight 1.2f
#define P_skyTopR 0.025f
#define P_skyTopG 0.035f
#define P_skyTopB 0.12f
#define P_skyHorizonR 0.24f
#define P_skyHorizonG 0.11f
#define P_skyHorizonB 0.15f
#define P_skyI 0.85f
#define P_skyCurve 0.1652f
#define P_bandWidth 0.3576f
#define P_bandHeight 0.1234f
#define P_bandI 2.2754f
#define P_glowLowR 1.0359f
#define P_glowLowG 0.2502f
#define P_glowLowB 0.1552f
#define P_glowHighR 1.0f
#define P_glowHighG 0.62f
#define P_glowHighB 0.3f
#define P_sunR 0.04f
#define P_sunEdge 2.0f
#define P_sunI 7.4735f
#define P_sunLowR 1.0f
#define P_sunLowG 0.6858f
#define P_sunLowB 0.0616f
#define P_sunHighR 1.0f
#define P_sunHighG 0.9f
#define P_sunHighB 0.72f
#define P_sunLowI 1.4984f
#define P_sunHighY 0.25f
#define P_sunSquash 0.55f
#define P_haloR 0.1037f
#define P_haloI 1.8291f
#define P_bloomR 0.1256f
#define P_bloomI 0.2234f
#define P_roseI 0.0075f
#define P_roseR 0.5f
#define P_roseColR 1.1298f
#define P_roseColG 0.4537f
#define P_roseColB 0.7201f
#define P_scatterI 0.1409f
#define P_scatterR 0.5f
#define P_discWhite 0.0f
#define P_horizonDark 0.0f
#define P_horizonDarkH 0.08f
#define P_horizonDarkW 0.3f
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
#define P_transmit 0.38f
#define P_glassTintR 0.86f
#define P_glassTintG 0.8f
#define P_glassTintB 0.74f
#define P_glassBaseR 0.006f
#define P_glassBaseG 0.006f
#define P_glassBaseB 0.008f
#define P_haze 0.25f
#define P_hazeTintR 0.85f
#define P_hazeTintG 0.74f
#define P_hazeTintB 0.62f
#define P_refract 0.9f
#define P_dispersion 0.28f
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
#define P_rim 0.2f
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
#define P_auraWideI 0.5f
#define P_auraPower 1.0f
#define P_auraLowR 1.0f
#define P_auraLowG 0.8f
#define P_auraLowB 0.62f
#define P_auraMidR 1.0f
#define P_auraMidG 0.84f
#define P_auraMidB 0.7f
#define P_auraHighR 1.0f
#define P_auraHighG 0.88f
#define P_auraHighB 0.8f
#define P_auraMidAt 0.5f
#define P_auraSides 1.0f
#define P_auraTop 0.85f
#define P_auraStart 1.0f
#define P_auraDur 2.5f
#define P_auraRest 0.7f
#define P_auraDrift 0.0f
#define P_auraDriftAmt 0.0f
#define P_auraRing 0.0f
#define P_auraRingWidth 0.04f
#define P_auraBreath 0.0f
#define P_auraBreathRate 1.2f
#define P_auraCover 0.5f
#define P_auraRestShift 0.0f
#define P_auraOut 9.0f
#define P_auraOutDur 1.4f
#define P_auraRestLow 1.0f
#define P_auraRestCover -1.0f
#define P_sheet P[5]
#define P_sheetFadeStart 0.0f
#define P_sheetFadeDur 0.0f
#define P_clock P[6]
#define P_winLeafDebug 0.0f
#define P_winRim 1.0f
#define P_winRimDirX -0.6f
#define P_winRimDirY 0.8f
#define P_winRimFocus 1.0f
#define P_winRimQuiet 0.15f
#define P_winCatch 2.0f
#define P_winCatchReach 0.13f
#define P_winCatchColR 1.0f
#define P_winCatchColG 0.86f
#define P_winCatchColB 0.66f
#define P_winCatchGlow 0.45f
#define P_winCatchGlowReach 0.22f
#define P_winPrism 0.9f
#define P_winPrismWidth 0.008f
#define P_winSettleStart 5.4f
#define P_winSettleDur 1.2f
#define P_studyCardR 0.0f
#define P_studyCardG 0.0f
#define P_studyCardB 0.0f
#define P_dropTime 3.8f
#define P_dropX 0.0f
#define P_dropY 0.0f
#define P_domeAmp 0.0045f
#define P_domeR 0.05f
#define P_domeRise 0.12f
#define P_domeDecay 0.35f
#define P_ringAmp 0.0006f
#define P_ringSpeed 0.22f
#define P_ringLength 0.095f
#define P_ringSpread 0.15f
#define P_ringFront 0.022f
#define P_ringFollow 0.7f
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
#define P_dewDensity 0.2f
#define P_dewDensityBig 0.035f
#define P_dewSize 0.42f
#define P_dewSizeMin 0.25f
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
#define P_dewStart 2.0f
#define P_dewGrow 1.2f
#define P_dewSpread 1.8f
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
#define P_mistBreath 0.0f
#define P_mistBreathReach 0.85f
#define P_mistBreathSoft 0.5f
#define P_mistOuter 0.1f
#define P_mistGrain 0.0f
#define P_mistGrainCell 0.0018f
#define P_mistFadeStart 0.0f
#define P_mistFadeDur 0.0f
#define P_win 1.0f
#define P_winFromX 0.0f
#define P_winFromY 0.151f
#define P_winToX 0.0f
#define P_winToY 0.096f
#define P_winHalfX 0.58f
#define P_winHalfY 0.46f
#define P_winShear 0.0f
#define P_winSoftNear 0.004f
#define P_winSoftFar 0.05f
#define P_winWarp 0.004f
#define P_winAurSoft 0.26f
#define P_winStart 1.4f
#define P_winRise 4.6f
#define P_winI 0.95f
#define P_winLowI 0.25f
#define P_winPale 0.8f
#define P_winLowR 1.0f
#define P_winLowG 0.42f
#define P_winLowB 0.12f
#define P_winHighR 1.0f
#define P_winHighG 0.88f
#define P_winHighB 0.76f
#define P_winAurColR 1.0f
#define P_winAurColG 0.32f
#define P_winAurColB 0.03f
#define P_winAur 2.1f
#define P_winLeaves 0.92f
#define P_winLeafScale 4.0f
#define P_winLeafCover 0.66f
#define P_winLeafDrift 0.015f
#define P_winGatherStart 5.8f
#define P_winGatherDur 2.6f
#define P_winDeskLift 0.0f
#define P_winDeskAdd 0.6f
#define P_winAmbientR 0.02f
#define P_winAmbientG 0.015f
#define P_winAmbientB 0.012f
#define P_winCome 1.8f
#define P_winGrain 0.08f
#define P_winWallR 0.06f
#define P_winWallG 0.04f
#define P_winWallB 0.03f
#define P_winTilt 0.16f
#define P_winMorph 0.0f
#define P_winAbsorb 0.0f
#define P_winAbsorbReach 0.7f
#define P_winAbsorbSoft 0.12f
#define P_winAbsorbGlow 0.7f
#define P_winAbsorbFade 0.5f
#define P_winWaveAmp 0.0f
#define P_winWaveSpeed 0.2f
#define P_winWaveWidth 0.035f
#define P_winTake 1.0f
#define P_winFadeWall 1.0f
#define P_winSweep 0.0f
#define P_winSweepDirX 1.0f
#define P_winSweepDirY -0.28f
#define P_winSlideOut 0.0f
#define P_winDefocus 0.0f
#define P_winTakeColR 1.0f
#define P_winTakeColG 0.68f
#define P_winTakeColB 0.39f
#define P_winTakeI 0.52f
#define P_winTakeRadial 0.0f
#define P_winFadeLag 0.7f
#define P_winSweepSoft 0.12f
#define P_winArch 0.0f
#define P_winBarsX 0.0f
#define P_winBarsY 0.0f
#define P_winBarsYShift 0.0f
#define P_winBarW 0.008f
#define P_winTiltFrom 0.02f
#define P_winLeafTop 1.0f
#define P_winLeafSoft 1.0f
#define P_winLeafFollow 2.4f
#define P_winSideLag 1.8f
#define P_winSideRise 3.2f
#define P_winDownRise 2.2f
#define P_winAnchor 1.0f
#define P_winStretch 0.03f
#define P_winFit 0.26f
#define P_winCardShadow 1.0f
#define P_winShadowOffX 0.019f
#define P_winShadowOffY -0.025f
#define P_winShadowSoft 0.006f
#define P_winShadowColR 0.55f
#define P_winShadowColG 0.43f
#define P_winShadowColB 0.3f
#define P_winLeafKind 2.0f
#define P_winLeafGone 0.42f
#define P_dewWipe 1.0f
#define P_dewWipeSoft 0.06f
#define P_dewWipeClear 0.5f
#define P_dewWipeBig 1.0f
#define P_desktop 0.0f
#define P_desktopDim 0.99999f
#define P_desktopThrough 0.45f
#define P_desktopBlur 6.0f
#define P_desktopRefract 0.6f
#define P_overlay 1.0f
#define P_tonemapHue 0.6468f
#define P_tonemapSoft 0.0f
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

/// Mist as it really forms on glass: countless tiny droplets, three sizes from their own grids. Where it's thin they're
/// sparse specks; as it thickens there are more and bigger ones, until they merge into a veil. Returns how much of the
/// point they cover, given how thick the mist is there (`amount`, 0...1) and the size of a pixel (`px`).
static float mistDroplets(float2 p, float amount, float px, constant float* P) {
  float cover = 0.0;
  float cell = V(mistGrainCell);
  const float angles[3] = {0.37, 1.13, 0.79};
  for (int layer = 0; layer < 3; layer++) {
    float salt = float(layer) * 31.7;
    // Each size on its own turned grid, the droplets free within their cells, so they don't line up.
    float cs = cos(angles[layer]), sn = sin(angles[layer]);
    float2 pp = float2(cs * p.x - sn * p.y, sn * p.x + cs * p.y) / cell + salt;
    float2 id = floor(pp);
    float present = saturate((amount * 1.2 - hash12(id + salt)) / 0.15);
    float R = mix(0.14, 0.24, saturate(amount)) * mix(0.6, 1.0, hash12(id * 0.37 + 1.1));
    float2 c = R + (1.0 - 2.0 * R) * float2(hash12(id * 1.7 + 3.1), hash12(id * 2.3 + 7.9));
    float r = length(pp - id - c) / R;
    // At least about a pixel soft, so the specks don't shimmer.
    float soft = clamp(px / (cell * R), 0.35, 1.0);
    cover = max(cover, smoothstep(1.0, 1.0 - soft, r) * present);
    cell *= 1.45;
  }
  return mix(cover, 1.0, smoothstep(0.75, 1.0, amount));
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

// MARK: Morning light through a window

/// 0 → 1 as the window light pulls into the glass (the darkness lifting, the light gathering into the pane).
static float windowGather(float t, constant float* P) {
  return ease((t - V(winGatherStart)) / V(winGatherDur));
}

static float sdSegment(float2 p, float2 a, float2 b) {
  float2 pa = p - a, ba = b - a;
  return length(pa - ba * saturate(dot(pa, ba) / max(dot(ba, ba), 1e-8)));
}

/// A leaf: pointed at both ends, `len` long and `wid` wide, its stem at `at`, pointing along `dir`.
static float sdLeaf(float2 p, float2 at, float2 dir, float len, float wid) {
  float2 d = p - (at + dir * len * 0.5);
  float u = dot(d, dir) / (len * 0.5), v = dot(d, float2(-dir.y, dir.x)) / (wid * 0.5);
  // An ellipse whose sides close in towards the tips.
  float taper = 1.0 - 0.45 * u * u;
  return (length(float2(u, v / max(taper, 0.2))) - 1.0) * min(len, wid) * 0.5;
}

static float2 bezier(float2 a, float2 b, float2 c, float s) { return mix(mix(a, b, s), mix(b, c, s), s); }


static float2 rotate2(float2 v, float a) {
  float c = cos(a), s = sin(a);
  return float2(c * v.x - s * v.y, s * v.x + c * v.y);
}

/// A piece of branch tapering from `ra` at `a` to `rb` at `b`.
static float sdTaper(float2 p, float2 a, float2 b, float ra, float rb) {
  float2 pa = p - a, ba = b - a;
  float h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-8));
  return length(pa - ba * h) - mix(ra, rb, h);
}

/// Union that fills the crook where two pieces meet, as wood does where a branch leaves its parent.
static float smin(float a, float b, float k) {
  float h = saturate(0.5 + 0.5 * (b - a) / k);
  return mix(b, a, h) - k * h * (1.0 - h);
}

/// A limb: from `a`, setting off along `dir`, `len` long, bending by `bend` (radians, + to the left) as it goes.
struct Limb {
  float2 a, b, c;
  float r0, r1;
  /// How crooked (a share of its length) and its own seed for where.
  float crook, seed;
};

static Limb makeLimb(float2 a, float2 dir, float len, float bend, float r0, float r1, float crook = 0.0, float seed = 0.0) {
  Limb l;
  l.a = a;
  l.b = a + dir * len * 0.5;
  l.c = l.b + rotate2(dir, bend) * len * 0.5;
  l.r0 = r0;
  l.r1 = r1;
  l.crook = crook * len;
  l.seed = seed;
  return l;
}

/// A point along it, kinked a little sideways where wood grows unevenly (nothing at its two ends, so it still starts on
/// its parent).
static float2 limbAt(Limb l, float s) {
  float2 at = bezier(l.a, l.b, l.c, s);
  if (l.crook == 0.0) return at;
  float2 dir = normalize(l.c - l.a);
  float w = (sin(s * 9.4 + l.seed) * 0.6 + sin(s * 17.0 + l.seed * 2.3) * 0.4) * 4.0 * s * (1.0 - s);
  return at + float2(-dir.y, dir.x) * w * l.crook;
}
static float2 limbDir(Limb l, float s) { return normalize(mix(l.b - l.a, l.c - l.b, s)); }
static float limbR(Limb l, float s) { return mix(l.r0, l.r1, s); }

static float sdLimb(float2 p, Limb l, int pieces) {
  float d = 1.0;
  float2 prev = l.a;
  for (int k = 1; k <= pieces; k++) {
    float s0 = float(k - 1) / float(pieces), s1 = float(k) / float(pieces);
    float2 cur = limbAt(l, s1);
    d = min(d, sdTaper(p, prev, cur, limbR(l, s0), limbR(l, s1)));
    prev = cur;
  }
  return d;
}

/// A leaf on its stalk: from `at` on a twig, hanging along `dir`; an ovate blade, broadest below its middle, pointed.
static float sdHangingLeaf(float2 p, float2 at, float2 dir, float len) {
  float stalk = len * 0.28;
  float d = sdTaper(p, at, at + dir * stalk, 0.0016, 0.0012);
  float2 base = at + dir * stalk;
  float2 q = p - (base + dir * len * 0.5);
  float u = dot(q, dir) / (len * 0.5), v = dot(q, float2(-dir.y, dir.x));
  // Widest a little towards the stalk, drawn out to a point at the tip.
  float w = len * 0.27 * sqrt(saturate(1.0 - u * u)) * (1.0 - 0.3 * u) * (1.0 - 0.45 * max(u, 0.0) * max(u, 0.0));
  return min(d, max((abs(u) - 1.0) * len * 0.5, abs(v) - w));
}

/// Which way gravity bends something heading along `dir`: towards straight down, `amount` radians at most.
static float droop(float2 dir, float amount) { return amount * clamp(-dir.x * 2.5, -1.0, 1.0); }

/// The tree outside the window, late in autumn (`winLeafKind` 2): one limb coming in from the right across the top of
/// the light, sagging a little; its branches leave it on alternate sides, the long one on the right hanging down through
/// the light; twigs off them, and the leaves left on the twigs, each on its stalk. Every piece starts on its parent and is
/// thinner than it there, and gravity bends each one down; the branches sway about where they leave it. Returns the
/// distance to it (negative inside), in the tree's space (`p`: the light's own, y up, its middle at 0).
static float autumnTree(float2 p, float t, constant float* P) {
  float sway = sin(t * 0.55) * 0.01;
  Limb trunk = makeLimb(float2(1.05, 0.73), normalize(float2(-1.0, -0.12)), 1.8, 0.22 + sway, 0.04, 0.009, 0.022, 1.3);
  float d = sdLimb(p, trunk, 18);
  // Branches: where on the limb, which side (+1 below it, -1 above), how long, how far they turn away from it.
  const float at[7] = {0.12, 0.29, 0.36, 0.54, 0.63, 0.79, 0.9};
  const float side[7] = {1.0, -1.0, 1.0, 1.0, -1.0, 1.0, -1.0};
  const float len[7] = {0.66, 0.2, 0.3, 0.2, 0.16, 0.26, 0.17};
  const float turn[7] = {0.95, 0.6, 0.7, 1.15, 0.5, 0.85, 0.6};
  for (int i = 0; i < 7; i++) {
    float2 a = limbAt(trunk, at[i]);
    float rp = limbR(trunk, at[i]);
    float wind = sin(t * 0.8 + float(i) * 1.7) * 0.025;
    float2 dir = rotate2(limbDir(trunk, at[i]), side[i] * turn[i] + wind);
    Limb br = makeLimb(a, dir, len[i], droop(dir, 0.35), rp * 0.6, 0.004, 0.05, float(i) * 2.7);
    if (length(p - limbAt(br, 0.5)) > len[i] * 0.55 + 0.16) continue;
    d = smin(d, sdLimb(p, br, 6), 0.004);
    // Twigs, alternating, more of them on the longer branches.
    int n = min(1 + int(len[i] * 6.0), 5);
    for (int k = 0; k < 6; k++) {
      if (k >= n) break;
      float h = hash12(float2(float(i) * 3.1, float(k) * 7.7));
      float s = 0.3 + 0.62 * (float(k) + 0.4 * h) / float(n);
      float2 ta = limbAt(br, s);
      float tside = (k % 2 == 0) ? 1.0 : -1.0;
      float tw = sin(t * 1.1 + float(i * 7 + k) * 1.3) * 0.05;
      float2 tdir = rotate2(limbDir(br, s), tside * mix(0.6, 0.85, h) + tw);
      float tl = mix(0.1, 0.16, hash12(float2(h, 2.3))) * mix(1.0, 0.7, s);
      Limb tg = makeLimb(ta, tdir, tl, droop(tdir, 0.3), limbR(br, s) * 0.7, 0.0014);
      if (length(p - limbAt(tg, 0.5)) > tl * 0.5 + 0.09) continue;
      d = smin(d, sdLimb(p, tg, 3), 0.002);
      // Its leaves: a few along it, alternating, and one at its end; autumn has taken some.
      for (int l = 0; l < 4; l++) {
        float hl = hash12(float2(h * 17.0 + float(l), float(i) + 0.3));
        if (l < 3 && hl < V(winLeafGone)) continue;
        float ls = l < 3 ? 0.3 + 0.25 * float(l) : 1.0;
        float2 la = limbAt(tg, ls);
        float lside = l < 3 ? ((l % 2 == 0) ? 1.0 : -1.0) : 0.0;
        float flutter = sin(t * 1.6 + hl * 30.0) * 0.08;
        float spread = (hash12(float2(hl, 9.7)) - 0.5) * 0.9;
        float2 ld = normalize(rotate2(limbDir(tg, ls), lside * 0.8 + spread + flutter) + float2(0.0, -0.35));
        d = min(d, sdHangingLeaf(p, la, ld, mix(0.048, 0.066, hash12(float2(hl, 5.1)))));
      }
    }
    // A pair of leaves at the branch's own end.
    float2 be = limbAt(br, 1.0), bd = limbDir(br, 1.0);
    d = min(d, sdHangingLeaf(p, be, normalize(rotate2(bd, 0.5) + float2(0.0, -0.5)), 0.06));
    d = min(d, sdHangingLeaf(p, be, normalize(rotate2(bd, -0.5) + float2(0.0, -0.5)), 0.052));
  }
  // The limb's own end: a twig's worth of leaves.
  float2 te = limbAt(trunk, 1.0), td = limbDir(trunk, 1.0);
  d = min(d, sdHangingLeaf(p, te, normalize(rotate2(td, 0.4) + float2(0.0, -0.4)), 0.06));
  d = min(d, sdHangingLeaf(p, te, normalize(rotate2(td, -0.5) + float2(0.0, -0.3)), 0.055));
  return d;
}

/// A tree's branches outside the window, late in autumn: a few boughs reaching in from the top right, twigs off them,
/// and the leaves left on them, swaying a little. Returns the nearest distance to any of it (negative inside), in the
/// tree's own space (`p`: the light's own, y up, its middle at 0).
static float autumnBranches(float2 p, float t, constant float* P) {
  // Nothing of it near the bottom of the light: skip the work.
  if (p.y < -0.2 || p.x < -0.8 || p.x > 0.9) return 1.0;
  const float2 boughs[3][3] = {
    {float2(1.00, 0.66), float2(0.42, 0.44), float2(-0.30, 0.36)},
    {float2(0.50, 0.50), float2(0.36, 0.26), float2(0.22, 0.02)},
    {float2(0.05, 0.40), float2(-0.22, 0.56), float2(-0.66, 0.46)}};
  const float thick[3] = {0.024, 0.012, 0.010};
  const int twigs[3] = {7, 4, 5};
  float d = 1.0;
  float sway = sin(t * 0.6) * 0.01;
  for (int b = 0; b < 3; b++) {
    // The bough itself, tapering and a little crooked, as straight pieces.
    float2 prev = boughs[b][0];
    for (int k = 1; k <= 7; k++) {
      float s = float(k) / 7.0;
      float2 cur = bezier(boughs[b][0], boughs[b][1], boughs[b][2] + float2(0.0, sway * s), s);
      cur += (hash12(float2(float(b) * 3.3, float(k) * 1.9)) - 0.5) * 0.025 * float2(0.4, 1.0) * (k < 7 ? 1.0 : 0.0);
      d = min(d, sdSegment(p, prev, cur) - thick[b] * mix(1.0, 0.3, s) * 0.5);
      prev = cur;
    }
    // Twigs at uneven spacing, each bending once, its leaves gathered towards its end and hanging.
    for (int k = 0; k < twigs[b]; k++) {
      float h = hash12(float2(float(b) * 7.1, float(k) * 3.7));
      float s = saturate((float(k) + 0.3 + 0.5 * h) / float(twigs[b]));
      float2 at = bezier(boughs[b][0], boughs[b][1], boughs[b][2] + float2(0.0, sway * s), s);
      float2 tan_ = normalize(mix(boughs[b][1] - boughs[b][0], boughs[b][2] - boughs[b][1], s));
      float side = hash12(float2(h, 9.1)) < 0.5 ? 1.0 : -1.0;
      float wind = sin(t * 0.9 + float(k) * 1.3 + float(b) * 2.0) * 0.05;
      float ang = side * mix(0.5, 1.2, h) + wind;
      float2 dir = normalize(tan_ * cos(ang) + float2(-tan_.y, tan_.x) * sin(ang));
      float len = mix(0.09, 0.17, hash12(float2(h, 1.3)));
      float2 mid = at + dir * len * 0.55;
      // Bending down under its leaves' weight.
      float2 dir2 = normalize(dir + float2(0.0, -0.45));
      float2 tip = mid + dir2 * len * 0.45;
      // Far from this twig and its leaves: nothing of it can reach (only the nearest ~2 cm matters).
      if (length(p - mid) > len + 0.1) continue;
      d = min(d, sdSegment(p, at, mid) - 0.0026);
      d = min(d, sdSegment(p, mid, tip) - 0.0018);
      int n = 3 + int(hash12(float2(h, 4.4)) * 3.0);
      for (int l = 0; l < 5; l++) {
        if (l >= n) break;
        float hl = hash12(float2(h * 13.0 + float(l), float(b) + 0.5));
        // Autumn: some of the leaves have gone.
        if (hl < V(winLeafGone)) continue;
        float along = 0.45 + 0.55 * hash12(float2(hl, 6.1));
        float2 lat = mix(at, tip, along) + (hash12(float2(hl, 8.8)) - 0.5) * 0.02;
        float la = (hash12(float2(hl, 3.3)) - 0.5) * 2.6 + sin(t * 1.4 + hl * 20.0) * 0.07;
        float2 ld = normalize(float2(dir2.x * cos(la) - dir2.y * sin(la), dir2.x * sin(la) + dir2.y * cos(la)) + float2(0.0, -0.5));
        float ll = mix(0.04, 0.062, hash12(float2(hl, 2.7)));
        d = min(d, sdLeaf(p, lat, ld, ll, ll * 0.55));
      }
      d = min(d, sdLeaf(p, tip, normalize(dir2 + float2(0.0, -0.3)), 0.05, 0.026));
    }
  }
  return d;
}

/// The branches' distance field, drawn once a frame by `autumnLeaves` into a small texture over this part of their
/// space (outside it there are none), so the screen's pixels only read it: worked out per pixel, and again for each
/// sample the glass takes, they cost three times the rest of the intro.
constant float2 leafSpaceLo = float2(-0.8, -0.2);
constant float2 leafSpaceSize = float2(1.7, 1.2);

kernel void autumnLeaves(texture2d<float, access::write> out [[texture(0)]],
                         constant float* P [[buffer(0)]],
                         constant float4& frame [[buffer(1)]],
                         uint2 gid [[thread_position_in_grid]]) {
  if (gid.x >= out.get_width() || gid.y >= out.get_height() || V(winLeaves) <= 0.0 || V(winLeafKind) <= 0.5) return;
  float2 p = leafSpaceLo + (float2(gid) + 0.5) / float2(out.get_width(), out.get_height()) * leafSpaceSize;
  // The sway keeps the real clock (`clock`, from the app) while a welcome holds the story's.
  float t = V(clock) > 0.0 ? V(clock) : frame.x;
  out.write(float4(V(winLeafKind) > 1.5 ? autumnTree(p, t, P) : autumnBranches(p, t, P)), gid);
}

static float leafDistance(float2 p, texture2d<float> leaves) {
  float2 uv = (p - leafSpaceLo) / leafSpaceSize;
  if (any(uv < 0.0) || any(uv > 1.0)) return 1.0;
  constexpr sampler linear(filter::linear, address::clamp_to_edge);
  return leaves.sample(linear, uv).r;
}

/// Low sun through a window off to the side, landing across the screen as a slanted patch: crisp on the side nearest
/// the window, softer the further the light has come (the sun is a disc, so its shadows blur with distance), broken by
/// soft leaf shadows that drift, with a much wider, deep-gold fringe from the glowing sky round the sun. It comes up
/// dim and deep orange and climbs paler and brighter; the brightest light goes almost white, the colour stays in the
/// edges. Late on it pulls into the glass pane (`winGather*`). Returns linear light at `q`.
static float3 windowLight(float2 q, float t, constant float* P, texture2d<float> leaves) {
  float rise = ease((t - V(winStart)) / V(winRise));
  if (rise <= 0.0) return 0.0;
  // Builds slowly at first, as the sun just clears the horizon.
  float come = pow(rise, V(winCome));
  // Late on, either the patch reshapes into the glass (`winMorph`), or it keeps its shape and the glass takes the light
  // in (`winAbsorb`): the light on the wall drains towards the glass from its far edges, the glass brightens as it
  // arrives, and then lets it go.
  float ga = windowGather(t, P);
  float g = ga * V(winMorph);
  PaneState ps = paneState(t, P);
  // The sun sinks first, then drifts aside: the light starts down, and a beat later (`winSideLag`, over `winSideRise`;
  // -1: with the descent) also glides sideways and tilts.
  float sideDur = V(winSideRise) < 0.0 ? V(winRise) : V(winSideRise);
  float side = ease((t - V(winStart) - V(winSideLag)) / sideDur);
  // The descent can take its own time (`winDownRise`, -1: as long as the light takes to come up).
  float down = V(winDownRise) < 0.0 ? rise : ease((t - V(winStart)) / V(winDownRise));
  // A side window: upright sides, top and bottom sloping down away from the window (`winTilt`), so the sharp
  // corners are top-left and bottom-right; or leaning sides (`winShear`).
  // As the sun climbs the top and bottom tilt more (flat when it's on the horizon), as the window projects.
  float tiltFrom = V(winTiltFrom) < -0.5 ? V(winTilt) : V(winTiltFrom);  // -1: the same throughout
  float tiltNow = mix(tiltFrom, V(winTilt), V(winSideLag) > 0.0 ? side : rise);
  float tilt = tiltNow * (1.0 - g);
  float2 path = float2(mix(V2(winFrom).x, V2(winTo).x, side), mix(V2(winFrom).y, V2(winTo).y, down));
  // Pinned at the top left (`winAnchor`): as it tilts, the left edge stays put and the right side swings down, and
  // the bottom keeps going on down (`winStretch`: how much further, the top staying where it is).
  // Sized for a glass `winFit` high (half height): the light grows and moves with the real one, as the app's window
  // is whatever size the screen makes it (0: as set, on the screen).
  float fit = V(winFit) > 0.0 ? V2(paneHalf).y / V(winFit) : 1.0;
  if (V(winFit) > 0.0) path = V2(paneCenter) + path * fit;
  float2 halfW = V2(winHalf) * fit;
  path.y -= V(winAnchor) * (tiltNow - tiltFrom) * halfW.x;
  halfW.y += V(winStretch) * fit * side * 0.5;
  path.y -= V(winStretch) * fit * side * 0.5;
  float2 c = mix(path, ps.center, g);
  // Ending: the sun keeps going, carrying the light on down (`winSlideOut`).
  c.y -= V(winSlideOut) * ga * ga;
  // Ending: the light goes out of focus as it recedes (`winDefocus`: how many times softer it gets).
  float focus = 1.0 + V(winDefocus) * ga * ga;
  float2 half_ = mix(halfW, V2(paneHalf) * ps.scale, g);
  float shear = V(winShear) * (1.0 - g);
  float2 p = q - c;
  float s = (p.x - shear * p.y) / half_.x;
  float r = (p.y + tilt * p.x) / half_.y;
  // Softer the further from the window (towards +s), and a little uneven along every edge.
  float far = saturate(0.5 + 0.5 * s);
  float wobble = V(winWarp) * (valueNoise(q * 7.0 + 3.7) + 0.5 * valueNoise(q * 19.0 + 1.1) - 0.75) * (1.0 - g);
  float softS = mix(V(winSoftNear), V(winSoftFar), far);
  float softX = s > 0.0 ? V(winSoftFar) : V(winSoftNear);
  softS = mix(softS, 0.004, g) * focus;
  softX = mix(softX, 0.004, g) * focus;
  float edgeX = (1.0 - abs(s)) * half_.x + wobble;
  // An arched window: the top corners rounded off (`winArch`: how far down the arch's sides start, 0: square).
  float topR = 1.0 - V(winArch) * (1.0 - sqrt(saturate(1.0 - s * s)));
  float edgeY = (r > 0.0 ? topR - r : 1.0 + r) * half_.y + wobble;
  float patch = smoothstep(-softX, softX, edgeX) * smoothstep(-softS, softS, edgeY);
  // The window's bars: `winBarsX` upright and `winBarsY` across, evenly spaced, `winBarW` wide; their shadows soften
  // the further the light has come, like the window's own edges.
  float barSoft = softS * 0.8 + 0.002;
  for (int i = 1; i <= int(V(winBarsX)); i++) {
    float at = -1.0 + 2.0 * float(i) / (V(winBarsX) + 1.0);
    patch *= smoothstep(V(winBarW) - barSoft, V(winBarW) + barSoft, abs(s - at) * half_.x);
  }
  for (int i = 1; i <= int(V(winBarsY)); i++) {
    float at = -1.0 + 2.0 * float(i) / (V(winBarsY) + 1.0) + V(winBarsYShift);
    patch *= smoothstep(V(winBarW) - barSoft, V(winBarW) + barSoft, abs(r - at) * half_.y);
  }
  // The glow round the sun: the same window, far softer.
  float aw = V(winAurSoft) * (1.0 - 0.7 * g) * mix(1.0, 1.6, saturate(focus - 1.0));
  float aur = smoothstep(-aw, aw, edgeX) * smoothstep(-aw, aw, edgeY);
  // Leaves outside: soft blotches, softer further from the window too, drifting slowly.
  if (V(winLeaves) > 0.0 && V(winLeafKind) > 0.5) {
    // Branches: in the light's own space as it first lands, sliding on further than the light (`winLeafFollow`, they're
    // further off than the window), skewed with it; softer the further the light has come.
    float2 start = V(winFit) > 0.0 ? V2(paneCenter) + V2(winFrom) * fit : V2(winFrom);
    float2 tp = (q - start - (c - start) * V(winLeafFollow)) / fit;
    tp.y += tilt * tp.x;
    float soft = mix(0.006, 0.022, far) * V(winLeafSoft) * focus;
    float leaf = smoothstep(soft, -soft, leafDistance(tp, leaves));
    patch *= 1.0 - V(winLeaves) * leaf * (1.0 - g);
  } else if (V(winLeaves) > 0.0) {
    // They're further off than the window, so their shadows slide on further as the sun climbs (`winLeafFollow`).
    float2 lp = (q - (c - V2(winFrom)) * V(winLeafFollow)) * V(winLeafScale) + float2(t * V(winLeafDrift), t * V(winLeafDrift) * 0.4);
    float n = 0.55 * valueNoise(lp) + 0.3 * valueNoise(lp * 2.1 + 5.3) + 0.15 * valueNoise(lp * 4.3 + 9.1);
    float ls = mix(0.1, 0.22, far) * V(winLeafSoft);
    float leaf = smoothstep(V(winLeafCover) - ls, V(winLeafCover) + ls, n);
    // Mostly towards the top of the light, where the tree's canopy is (`winLeafTop`).
    leaf *= mix(1.0, smoothstep(-0.4, 0.9, r), V(winLeafTop));
    patch *= 1.0 - V(winLeaves) * leaf * (1.0 - g);
  }
  float3 col = mix(V3(winLow), V3(winHigh), rise) * patch * mix(V(winLowI), 1.0, rise)
             + V3(winAurCol) * V(winAur) * aur * mix(1.0, 0.6, rise);
  col *= V(winI) * come;
  if (V(winTake) > 0.0 && ga > 0.0) {
    float2 pl = (q - ps.center) / ps.scale;
    bool inGlass = sdRoundRect(pl, V2(paneHalf), V(paneRadius)) <= 0.0;
    // The light on the wall recedes: evenly (`winFadeWall`), or in the direction it travels (`winSweep`).
    float wall = 1.0 - V(winFadeWall) * ease((ga - V(winFadeLag)) / (1.0 - V(winFadeLag)));
    if (V(winSweep) > 0.0) {
      float along = dot(q - c, normalize(V2(winSweepDir)));
      float front = mix(-V(winSweep), V(winSweep), ga);
      wall *= smoothstep(front - V(winSweepSoft), front + V(winSweepSoft), along);
    }
    col *= wall;
    if (inGlass) {
      // The glass becomes the light: an even warm glow of its own, from its middle out (`winTakeRadial`) or all at once.
      float take = V(winTake) * ease(ga);
      if (V(winTakeRadial) > 0.0) {
        // A glow the glass's own shape, growing from its middle.
        float grow = sdRoundRect(pl, V2(paneHalf) * ga * 1.3, V(paneRadius) * ga * 1.3);
        take *= mix(1.0, smoothstep(0.06, -0.06, grow), V(winTakeRadial));
      }
      float3 own = V3(winTakeCol) * V(winI) * come * V(winTakeI);
      col = mix(col, own, take);
    }
  }
  if (V(winAbsorb) > 0.0 && ga > 0.0) {
    float dg = sdRoundRect((q - ps.center) / ps.scale, V2(paneHalf), V(paneRadius)) * ps.scale;
    float reach = V(winAbsorbReach) * (1.0 - ga);
    float soft = V(winAbsorbSoft) * mix(1.0, 0.3, ga);
    float kept = dg <= 0.0 ? 1.0 : smoothstep(reach + soft, reach - soft, dg);
    float glow = sin(3.14159265 * ga);
    float inGlass = dg <= 0.0 ? 1.0 + V(winAbsorbGlow) * glow * glow : 1.0;
    float gone = mix(1.0, 1.0 - V(winAbsorbFade), ease((ga - 0.6) / 0.4));
    col *= mix(1.0, kept * inGlass * gone, V(winAbsorb));
  }
  // Bright light goes pale: the brightest parts lose their colour first, as on the wall in a photo.
  float lum = dot(col, float3(0.2126, 0.7152, 0.0722));
  return mix(col, lum * float3(1.0, 0.96, 0.9), V(winPale) * smoothstep(0.35, 1.4, lum));
}

/// The light behind (or falling on) the glass at `q`: the sunrise, or the window light, or a mix.
static float3 lightAt(float2 q, float t, constant float* P, texture2d<float> leaves) {
  if (V(win) <= 0.0) return sunrise(q, t, P);
  float3 w = windowLight(q, t, P, leaves) + V3(winAmbient);
  return V(win) >= 1.0 ? w : mix(sunrise(q, t, P), w, V(win));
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
static float3 spillColor(float2 pl, float d, float t, PaneState ps, constant float* P, texture2d<float> leaves) {
  if (V(spill) <= 0.0) return 0.0;
  // Sampled just inside the glass (clear of its rounded corners), so it's the glass's own light all the way round:
  // on the edge itself it could flip between the glass and the wall and draw seams.
  float2 inset = V2(paneHalf) - (V(paneRadius) + 0.01);
  float2 edge = clamp(pl, -inset, inset) * ps.scale + ps.center;
  // Seen against the room, so it fades as the room gets brighter again when the darkening lifts.
  float against = (1.0 - V(desktopDim)) / desktopDarkening(t, P);
  return lightAt(edge, t, P, leaves) * V(spill) * exp(-max(d, 0.0) * ps.scale / V(spillWidth)) * ps.alpha * against;
}

static float3 glassColor(float2 q, float2 pl, float d, float t, PaneState ps, constant float* P,
                         texture2d<float> desk, texture2d<float> leaves, float W, float H, thread float3& base) {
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
  // As the glass takes the window light in: one soft wave running in from its edges to its middle.
  if (V(winWaveAmp) > 0.0) {
    float tw = t - (V(winGatherStart) + V(winGatherDur) * 0.7);
    if (tw > 0.0) {
      float x = (-d - V(winWaveSpeed) * tw) / V(winWaveWidth);
      float dh = -2.0 * x * exp(-x * x) / V(winWaveWidth);
      slope -= outward * V(winWaveAmp) * dh * exp(-tw / 1.2) * edgeIn;
    }
  }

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
  float3 through = float3(lightAt(q + off * (1.0 - disp), t, P, leaves).r,
                          lightAt(q + off, t, P, leaves).g,
                          lightAt(q + off * (1.0 + disp), t, P, leaves).b);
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
  float3 here = lightAt(q, t, P, leaves);
  c += here * V(haze) * V3(hazeTint) * (1.0 - clear);

  // Glints where a slope bends the sun's light straight at the viewer. Under the window light (`winRim`), its light
  // comes from the window: one direction, up and to the left (`winRimDir`), not the sunrise's sun below.
  float2 sun = sunPosition(t, P);
  float2 toSun = V(winRim) > 0.0 ? normalize(V2(winRimDir)) : normalize(sun - q + 1e-6);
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
  if (V(winRim) > 0.0) {
    // The window's beam comes in from the top left: the glass catches it on the edges round that corner (fading along
    // them over `winCatchReach`), scatters a soft glow into itself from there (`winCatchGlow`), and splits it into a
    // faint spectrum just inside the lit edge (`winPrism`, red outermost). The rest of the rim stays quiet.
    // The edge lights only as the beam itself reaches it while the light pans in (no light there, no catch), and the
    // glow and the spectrum come once the light has settled where it ends (`winSettleStart` over `winSettleDur`).
    float2 corner = float2(-size.x, size.y);
    float near = exp(-length(pl - corner) / V(winCatchReach));
    float settled = ease((t - V(winSettleStart)) / V(winSettleDur));
    float lit = near * pow(facing, V(winRimFocus)) * mix(0.45, 1.0, settled);
    c += V3(rimColor) * exp(-rd * rd) * (V(rim) * V(winRimQuiet) * (0.3 + here.r) + V(winCatch) * lit * here.r);
    float inside = smoothstep(0.0, 0.003, -d);
    c += here * V3(winCatchCol) * V(winCatchGlow) * settled * exp(-length(pl - corner) / V(winCatchGlowReach)) * inside;
    lit *= settled;
    if (V(winPrism) > 0.0) {
      float x = -d / V(winPrismWidth);
      float3 band = float3(exp(-pow((x - 0.6) / 0.45, 2.0)), exp(-pow((x - 1.2) / 0.5, 2.0)), exp(-pow((x - 1.8) / 0.55, 2.0)));
      c += band * V(winPrism) * lit * here * inside;
    }
  } else {
    c += V3(rimColor) * V(rim) * exp(-rd * rd) * mix(0.25, 1.0, facing * facing) * (0.3 + here.r);
  }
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
    // Clearing as the warmth comes: a breath patch shrinks from its edge in, any other mist thins evenly.
    float gone = V(mistFadeDur) > 0.0 ? ease((t - V(mistFadeStart)) / V(mistFadeDur)) : 0.0;
    if (V(mistBreath) <= 0.0) m *= 1.0 - gone;
    // Or as breath on a window: thickest in the middle, spreading out as it forms in a pane-shaped patch with a soft,
    // uneven outer line, and little left near the edges.
    if (V(mistBreath) > 0.0) {
      float grown = ease((t - V(mistStart)) / V(mistGrow));
      float warp = V(mistEdgeWarp) * (1.2 * valueNoise(pl * 2.6 + 11.0) + 0.55 * valueNoise(pl * 7.0 + 5.0) + 0.25 * valueNoise(pl * 19.0 + 2.0) - 1.0);
      float r = length((pl - V2(drop)) / size) + warp / size.y;
      float reach = V(mistBreathReach) * mix(0.3, 1.0, grown) * (1.0 - gone);
      float inside = 1.0 - smoothstep((1.0 - V(mistBreathSoft)) * reach, reach, r);
      m *= mix(1.0, mix(V(mistOuter), 1.0, inside), V(mistBreath));
    }
    if (V(mistGrain) > 0.0) {
      float amount = saturate(m / V(mist));
      m = mix(m, V(mist) * mistDroplets(pl, amount, 1.0 / (H * ps.scale), P), V(mistGrain));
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
                    texture2d<float> leaves, thread float3& base, thread float& keep) {
  float2 q = float2(pix.x - 0.5 * W, 0.5 * H - pix.y) / H;
  float px = 1.0 / H;

  PaneState ps = paneState(t, P);
  float2 pl = (q - ps.center) / ps.scale;
  float d = sdRoundRect(pl, V2(paneHalf), V(paneRadius));

  bool live = V(desktop) > 0.0 || V(overlay) > 0.0;
  float3 roomBase = V(desktop) > 0.0 ? desktop(desk, q, W, H, 0.0) * desktopDarkening(t, P) : 0.0;
  float3 roomLight = live ? 0.0 : roomColor(q, t, P);

  float3 outside = roomLight + spillColor(pl, d, t, ps, P, leaves);
  float cover = saturate(0.5 - d * ps.scale / px);
  base = roomBase;
  keep = desktopDarkening(t, P);
  // The window light on the darkened desktop: it lands on what's there (kept brighter where lit) and warms it.
  if (V(win) > 0.0) {
    float3 wl = windowLight(q, t, P, leaves) * V(win);
    // The glass hangs a little off the wall: its shadow falls away from the window (`winShadowOff`), soft by
    // `winShadowSoft`, and not black, as the frosted glass lets some light through (`winCardShadow`: how dark).
    if (V(winCardShadow) > 0.0) {
      float2 sp = (q - ps.center - V2(winShadowOff)) / ps.scale;
      float sd = sdRoundRect(sp, V2(paneHalf), V(paneRadius)) * ps.scale;
      // What comes through the glass is warmer (`winShadowCol`: the light left in the shadow; 0: none).
      wl *= mix(float3(1.0), V3(winShadowCol), V(winCardShadow) * ps.alpha * smoothstep(V(winShadowSoft), -V(winShadowSoft), sd));
    }
    float lit = saturate(dot(wl, float3(0.2126, 0.7152, 0.0722)) / max(V(winI), 1e-3));
    keep = mix(keep, 1.0, saturate(lit * V(winDeskLift)));
    // Seen as a wall rather than the desktop: a matte surface the light lands on, with a plaster's fine grain, and
    // a warm dark shade where it doesn't (`winWall`, as the room goes dark).
    float grain = 1.0 + V(winGrain) * (valueNoise(q * 700.0) + 0.5 * valueNoise(q * 1500.0 + 4.1) - 0.75);
    // Only while the room is dark: as it lifts, the wall goes back to being the desktop.
    outside += (wl * V(winDeskAdd) * grain + V3(winWall)) * darkLevel(t, P);
  }
  if (cover <= 0.0) return outside;
  float3 glassBaseColor;
  float3 glass = glassColor(q, pl, min(d, 0.0), t, ps, P, desk, leaves, W, H, glassBaseColor);
  float3 inside = mix(roomLight, glass, ps.alpha);
  base = mix(roomBase, mix(roomBase, glassBaseColor, ps.alpha), cover);
  // The overlay's glass is opaque: the desktop seen through frosted glass is too dim and blurred to matter.
  keep = mix(keep, keep * (1.0 - ps.alpha), cover);
  return mix(outside, inside, cover);
}

kernel void glassIntro(texture2d<float, access::write> out [[texture(0)]],
                       texture2d<float> desk [[texture(1)]],
                       texture2d<float> leaves [[texture(2)]],
                       constant float* P [[buffer(0)]],
                       constant float4& frame [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
  float W = frame.y, H = frame.z;
  if (gid.x >= uint(W) || gid.y >= uint(H)) return;
  float t = frame.x;
  // The study only: the branches' texture on its own, ink on paper, the light's patch outlined (`winLeafDebug`).
  if (V(winLeafDebug) > 0.0) {
    float2 p = leafSpaceLo + float2(float(gid.x) / W, 1.0 - float(gid.y) / H) * leafSpaceSize;
    float ink = smoothstep(0.002, -0.002, leafDistance(p, leaves));
    float frameLine = smoothstep(0.004, 0.0, abs(max(abs(p.x) - V2(winHalf).x, abs(p.y - 0.0) - V2(winHalf).y)));
    out.write(float4(float3(1.0 - ink) * float3(1.0, 0.97, 0.92) - frameLine * float3(0.0, 0.5, 0.5), 1.0), gid);
    return;
  }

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
    acc += shade(float2(gid) + 0.5 + (samples > 1 ? offs[i] : float2(0.0)), W, H, t, P, desk, leaves, b, k);
    base += b;
    keep += k;
  }
  float3 c = pow(base / samples + toneMap(acc / samples * V(exposure), V(tonemapHue), V(tonemapSoft)), float3(1.0 / 2.2));

  // Triangular dither so the dark gradients don't band after encoding.
  c += n / 255.0;
  if (V(overlay) > 0.0) {
    // Premultiplied over the real desktop: it stays at `keep` (darkened, as it would be in gamma space) and the light
    // adds on top; the sheet's share of both fades with it, and the glow adds over everything.
    float4 o = float4(saturate(c), 1.0 - pow(max(keep / samples, 1e-6), 1.0 / 2.2)) * sheet;
    o = float4(saturate(glow + o.rgb * (1.0 - glowAlpha)), glowAlpha + o.a * (1.0 - glowAlpha));
    out.write(mix(o, float4(V3(studyCard), 1.0), card), gid);
    return;
  }
  out.write(float4(saturate(c + glow), 1.0), gid);
}
"""#
}
