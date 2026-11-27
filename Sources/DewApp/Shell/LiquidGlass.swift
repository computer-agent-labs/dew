import DewCore
import SwiftUI

/// The window's frame, behind the cards, the sidebar and the top bar: glass (`Palette.glassFrame`), or the solid frame
/// colour; the Custom theme's gradient and grain either way (`ThemeFrameFill`). In Magic + focus mode with the chrome
/// hidden it fades (slowSmooth) to an accent-tinted glass:
/// Liquid Glass tinted with the accent from macOS 26, also on the solid frame; the old behind-window material
/// before.
struct FrameBackground: View {
  let focusGlass: Bool
  let cornerRadius: CGFloat
  @Environment(Palette.self) private var palette
  /// The window's appearance as drawn (the palette's `preferredColorScheme`, else the system's, live).
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    if palette.glassFrame {
      ZStack {
        ThemeFrameFill().opacity(focusGlass ? 0 : palette.frameGlassFillOpacity(dark: colorScheme == .dark))
        palette.accent.opacity(focusGlass ? 0.35 : 0)
      }
      .animationWrapper(.slowSmooth, value: focusGlass)
      .liquidGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style))
    } else {
      ZStack {
        if focusGlass {
          if LiquidGlass.isAvailable {
            palette.accent.opacity(0.35)
              .liquidGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style))
          } else {
            VisualEffectBackground(material: .fullScreenUI, blending: .behindWindow)
            palette.accent.opacity(0.35).blendMode(.color)
          }
        }
        ThemeFrameFill().opacity(focusGlass ? 0 : 1)
          .animationWrapper(.slowSmooth, value: focusGlass)
      }
    }
  }
}

/// The floating sidebar's panel over the page (`SidebarContainer`): the frame's look, so it reads as the sidebar that
/// docks there: on the glass frame the frame's glass (the page shows through it, blurred), else the frame colour, with
/// the cards' faint outline. Its fill is the frame's (`ThemeFrameFill`), so a Custom theme's gradient and grain float
/// with it (2026-11-10).
struct FloatingSidebarBackground: View {
  let cornerRadius: CGFloat
  @Environment(Palette.self) private var palette
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
    ZStack {
      if palette.glassFrame {
        // FrameGlass's look, with the frame's fill in place of its flat colour.
        ThemeFrameFill()
          .opacity(palette.frameGlassFillOpacity(dark: colorScheme == .dark))
          .clipShape(shape)
          .liquidGlass(in: shape)
      } else {
        ThemeFrameFill().clipShape(shape)
      }
      shape.strokeBorder(Color.primary.opacity(0.05), lineWidth: 1)
    }
    .contentShape(shape)
  }
}

/// The floating sidebar panel's shadow on the page, drawn outside the panel only: glass shows what's under it, so a
/// shadow-casting fill beneath would show through. A floating panel's (`OuterShadowSlice.Spec.floatingPanel`, design rule
/// G9): falling under it and a little right, none above it, no contact line. The panel sits `ShellGeometry`'s inset in
/// from the window's left and bottom edges, which would cut its shadow off there: it fades to nothing within that gap,
/// round the window's rounded corner too.
/// Uses a pre-rendered 9-slice `CGImage` (`OuterShadowSlice`) so sliding or resizing the floating sidebar runs zero live
/// Gaussian blur or `.destinationOut` mask passes per frame.
struct FloatingSidebarShadow: View {
  let cornerRadius: CGFloat
  /// The window's corner radius, where its left and bottom edges meet below the panel.
  var windowCornerRadius: CGFloat = 0
  /// The room past the panel's edges before the window's edges (`ShellGeometry.floatingSidebarInset` left and below).
  private var room: ShadowFade {
    ShadowFade(leading: ShellGeometry.floatingSidebarInset, bottom: ShellGeometry.floatingSidebarInset,
               cornerRadius: windowCornerRadius)
  }
  /// How far the shadow can reach past the panel: what the mask lets through, past the blur's tail (radius 12, 10 down).
  /// A hidden panel is moved this far past the window's edge.
  static let reach: CGFloat = 48
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale

  static func spec(dark: Bool) -> OuterShadowSlice.Spec { .floatingPanel(dark: dark, reach: reach) }

  var body: some View {
    let dark = colorScheme == .dark
    let spec = Self.spec(dark: dark)
    let extent = OuterShadowSlice.cornerExtent(spec: spec, cornerRadius: cornerRadius)
    GeometryReader { proxy in
      if proxy.size.width >= 2 * extent, proxy.size.height >= 2 * extent,
         let image = OuterShadowSlice.slice(spec: spec, cornerRadius: cornerRadius, style: WindowCorners.style, scale: displayScale) {
        let cap = Self.reach + extent
        Image(decorative: image, scale: displayScale)
          .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
          .frame(width: proxy.size.width + 2 * Self.reach, height: proxy.size.height + 2 * Self.reach)
          .offset(x: -Self.reach, y: -Self.reach)
      } else {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
        shape.fill(Color.black)
          .outerShadow(spec)
          .maskedOutside(reach: Self.reach) { shape.fill(Color.black) }
      }
    }
    .shadowFade(room.within(reach: Self.reach), reach: Self.reach)
    .allowsHitTesting(false)
  }
}

extension EnvironmentValues {
  /// The room a floating panel has past its edges before its window's edge cuts its shadow off (Quick Search's panel at
  /// the screen's corner, the theme picker in the window's corner): the panels' shadows fade to nothing within it.
  @Entry var panelShadowRoom = ShadowFade.none
}

/// A mini-window's background, under its header and around its page card: Liquid Glass from macOS 26, filled as much
/// as the frame's glass; before, a frosted behind-window material with the static background at 60 % over it.
struct MiniWindowBackground: View {
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app

  var body: some View {
#if DEW_E2E
    if app.showsStandInDesktop { StandInDesktopView() }
#endif
    if LiquidGlass.isAvailable {
      FrameGlass(fill: .staticBackground, shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    } else {
      VisualEffectBackground(material: .fullScreenUI, blending: .behindWindow)
      Color.staticBackground.opacity(0.6)
    }
  }
}

/// The panel of Lazy Search, the list pickers (`ModalSearchList`), the split-screen drop area (2026-10-28) and
/// onboarding, Magic Preview and the password list (2026-10-29): Liquid Glass with the frame's fill, so it's as frosted
/// as the frame (the incognito frame's fill in a private window), and a `GlassRim` for its light. Before macOS 26, a
/// frosted blur. Its frame goes up as a `PanelGlassFrame` for `glassPanelShadow`.
struct PanelGlass: View {
  var cornerRadius: CGFloat = 14
  /// Another fill than the theme's (the password list's accent).
  var fill: Color?
  /// 1 under `panelOverlay`, which clips its content 1 pt in: the rim is drawn on that edge, else the clip cut most of
  /// it away (the light as bright as onboarding's everywhere).
  var rimInset: CGFloat = 0
  /// Off where the panel draws its shadow round its own frame (Lazy Search's card): nothing reads its frame back.
  var reportsFrame = true
  @Environment(Palette.self) private var palette: Palette?

  var body: some View {
    if LiquidGlass.isAvailable {
      let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      let glass = FrameGlass(fill: fill ?? CommandTheme(palette).background, shape: shape,
                             fillOpacity: palette?.incognito == true ? InkGlass.glassFillOpacity : nil)
        .maxGlassEdgeInset(rimInset)   // our glass's Increase Contrast edge on the edge the clip leaves
        .overlay { GlassRim(cornerRadius: cornerRadius, inset: rimInset) }
      if reportsFrame {
        glass.anchorPreference(key: PanelGlassFrame.Key.self, value: .bounds) {
          [PanelGlassFrame(bounds: $0, cornerRadius: cornerRadius, inset: rimInset)]
        }
      } else {
        glass
      }
    } else {
      ModalGlassSurface()
    }
  }
}

/// Where a `PanelGlass` is, for the shadow around it (`glassPanelShadow`).
struct PanelGlassFrame {
  let bounds: Anchor<CGRect>
  let cornerRadius: CGFloat
  /// How far in its edge shows (`PanelGlass.rimInset`).
  let inset: CGFloat

  struct Key: PreferenceKey {
    static let defaultValue: [PanelGlassFrame] = []
    static func reduce(value: inout [PanelGlassFrame], nextValue: () -> [PanelGlassFrame]) { value += nextValue() }
  }
}

/// Which shadow a `GlassPanelShadow` casts.
enum GlassPanelShadowRecipe {
  /// Every floating panel's (design rule G9): falling under it and a little right, none above it,
  /// never all round, no contact line (`OuterShadowSlice.Spec.floatingPanel`).
  case downward
  /// The first-launch intro's card, frozen as it rendered before 2026-11-25 (all round, with a contact line; design rule
  /// X8): the intro's own shadow and the sign-in card's app preview (`SignInAppPreview`), which plays in it. Nothing
  /// else uses it: setup's pages show the same preview with the floating panels' shadow.
  case intro
}

/// A floating glass panel's shadow, drawn outside the shape only: glass shows what's under it, so a shadow beneath
/// showed through and greyed the panel. One soft shadow falling under the panel (`GlassPanelShadowRecipe.downward`;
/// the intro keeps its old one, `.intro`). Rounded-rectangle panels large enough for two corners use a cached 9-slice
/// `CGImage` (`OuterShadowSlice`) so opening/resizing modals and typing in Lazy Search run zero live Gaussian blurs or
/// `.destinationOut` masks.
struct GlassPanelShadow<S: Shape>: View {
  let shape: S
  var recipe: GlassPanelShadowRecipe = .downward
  /// How far the shadow can reach past the shape (past the blur's tail: radius 12, 10 down; the intro's radius 16, 3
  /// down).
  nonisolated static var reach: CGFloat { 40 }
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale

  @Environment(\.panelShadowRoom) private var room

  static func spec(dark: Bool, recipe: GlassPanelShadowRecipe = .downward) -> OuterShadowSlice.Spec {
    switch recipe {
    case .downward: .floatingPanel(dark: dark, reach: reach)
    case .intro: .introPanel(dark: dark, reach: reach)
    }
  }

  var body: some View {
    let dark = colorScheme == .dark
    let spec = Self.spec(dark: dark, recipe: recipe)
    if let rect = shape as? RoundedRectangle, rect.cornerSize.width == rect.cornerSize.height {
      let radius = max(0, rect.cornerSize.width)
      let extent = OuterShadowSlice.cornerExtent(spec: spec, cornerRadius: radius)
      GeometryReader { proxy in
        if proxy.size.width >= 2 * extent, proxy.size.height >= 2 * extent,
           let image = OuterShadowSlice.slice(spec: spec, cornerRadius: radius, style: rect.style, scale: displayScale) {
          let cap = Self.reach + extent
          Image(decorative: image, scale: displayScale)
            .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
            .frame(width: proxy.size.width + 2 * Self.reach, height: proxy.size.height + 2 * Self.reach)
            .offset(x: -Self.reach, y: -Self.reach)
        } else {
          liveShadow(spec: spec)
        }
      }
      .shadowFade(room.within(reach: Self.reach), reach: Self.reach)
      .allowsHitTesting(false)
    } else {
      liveShadow(spec: spec)
        .shadowFade(room.within(reach: Self.reach), reach: Self.reach)
        .allowsHitTesting(false)
    }
  }

  private func liveShadow(spec: OuterShadowSlice.Spec) -> some View {
    shape.fill(Color.black)
      .outerShadow(spec)
      .maskedOutside(reach: Self.reach) { shape.fill(Color.black) }
  }
}

/// Lazy Search's own `GlassPanelShadow` with an animatable press `scale` (for the Tab mode-bounce): uses the exact same
/// 9-slice `OuterShadowSlice` fast path as `GlassPanelShadow` (shrinking its rect without scaling corners or blur) for
/// any card at least `2 * cornerExtent` tall (`106 pt`, covering 1-row through full-height cards), falling back cleanly
/// to live `.shadow().maskedOutside()` for header-only 0-row bars (`58 pt`).
struct PressedGlassPanelShadow: View {
  let scale: CGFloat
  let cornerRadius: CGFloat
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.panelShadowRoom) private var room

  var body: some View {
    let spec = GlassPanelShadow<Rectangle>.spec(dark: colorScheme == .dark)
    let reach = GlassPanelShadow<Rectangle>.reach
    let extent = OuterShadowSlice.cornerExtent(spec: spec, cornerRadius: cornerRadius)
    let sliceImage = OuterShadowSlice.slice(spec: spec, cornerRadius: cornerRadius, style: .continuous, scale: displayScale)
    Color.clear.modifier(PressedGlassPanelShadowModifier(scale: scale, cornerRadius: cornerRadius, spec: spec, reach: reach,
                                                         extent: extent, displayScale: displayScale, sliceImage: sliceImage))
      .shadowFade(room.within(reach: reach), reach: reach)
  }
}

nonisolated private struct PressedGlassPanelShadowModifier: ViewModifier, Animatable {
  var scale: CGFloat
  let cornerRadius: CGFloat
  let spec: OuterShadowSlice.Spec
  let reach: CGFloat
  let extent: CGFloat
  let displayScale: CGFloat
  let sliceImage: CGImage?

  var animatableData: CGFloat {
    get { scale }
    set { scale = newValue }
  }

  func body(content: Content) -> some View {
    GeometryReader { proxy in
      let dx = (proxy.size.width + 2) * (1 - scale) / 2
      let dy = (proxy.size.height + 2) * (1 - scale) / 2
      let rect = CGRect(x: dx, y: dy, width: max(0, proxy.size.width - 2 * dx), height: max(0, proxy.size.height - 2 * dy))
      if rect.width >= 2 * extent, rect.height >= 2 * extent, let sliceImage {
        let cap = reach + extent
        Image(decorative: sliceImage, scale: displayScale)
          .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
          .frame(width: rect.width + 2 * reach, height: rect.height + 2 * reach)
          .offset(x: rect.minX - reach, y: rect.minY - reach)
      } else {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        shape.fill(Color.black)
          .outerShadow(spec)
          .mask {
            Rectangle().padding(-reach)
              .overlay(alignment: .topLeading) { shape.fill(Color.black).blendMode(.destinationOut) }
              .compositingGroup()
          }
          .frame(width: rect.width, height: rect.height)
          .offset(x: rect.minX, y: rect.minY)
      }
    }
    .allowsHitTesting(false)
  }
}

extension View {
  /// Puts this view's frame up like a `PanelGlass` does, for a panel that's still solid, so `glassPanelShadow` finds it
  /// (`inset` 1 under `panelOverlay`, as `PanelGlass.rimInset`).
  func glassPanelFrame(cornerRadius: CGFloat, inset: CGFloat = 0) -> some View {
    anchorPreference(key: PanelGlassFrame.Key.self, value: .bounds) {
      [PanelGlassFrame(bounds: $0, cornerRadius: cornerRadius, inset: inset)]
    }
  }

  /// From macOS 26, `GlassPanelShadow` around the largest `PanelGlass` inside (none without one); before, `fallback`.
  @ViewBuilder func glassPanelShadow(else fallback: Elevation = .high) -> some View {
    if LiquidGlass.isAvailable {
      backgroundPreferenceValue(PanelGlassFrame.Key.self) { frames in
        GeometryReader { proxy in
          let rects = frames.map { (frame: $0, rect: proxy[$0.bounds].insetBy(dx: $0.inset, dy: $0.inset)) }
          if let panel = rects.max(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
            GlassPanelShadow(shape: RoundedRectangle(cornerRadius: max(0, panel.frame.cornerRadius - panel.frame.inset), style: .continuous))
              .frame(width: panel.rect.width, height: panel.rect.height)
              .e2eFrame("glassPanel.shadow")
              .offset(x: panel.rect.minX, y: panel.rect.minY)
          }
        }
      }
    } else {
      withElevation(fallback)
    }
  }
}

/// The cover over the whole page behind Lazy Search (Preferences › Advanced "Blur background"), the Dew Agent summary and
/// the spinner (2026-10-29): the frame's frost, so the page fades to soft shapes. macOS 26 only; before it, the
/// callers keep their blur.
struct PageFrost: View {
  @Environment(Palette.self) private var palette: Palette?

  var body: some View {
    FrameGlass(fill: CommandTheme(palette).background, shape: Rectangle(),
               fillOpacity: palette?.incognito == true ? InkGlass.glassFillOpacity : nil)
  }
}

extension View {
  /// From macOS 26, what scrolls under the top edge fades out, for lists on glass where a pinned header's solid band
  /// would show up: our own fade (`SoftTopScrollEdge`), in place of Apple's scroll edge effect (Dew's
  /// windows draw no glass of Apple's). Before macOS 26, the lists pin their headers on a solid colour instead.
  @ViewBuilder func softTopScrollEdge() -> some View {
    if #available(macOS 26, *) { modifier(SoftTopScrollEdge()) } else { self }
  }
}

/// Our top edge fade for a scroll view: a mask from clear at the top edge to opaque `height` below it, eased in as the
/// content leaves the top (none at rest, as Apple's soft edge), so what scrolls under the edge fades out. The offset is
/// read clamped to `height`, so a long scroll updates nothing once the fade is full.
struct SoftTopScrollEdge: ViewModifier {
  static let height: CGFloat = 16
  @State private var fade: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        Self.fade(scrolled: geometry.contentOffset.y + geometry.contentInsets.top)
      } action: { _, value in
        fade = value
      }
      .mask {
        VStack(spacing: 0) {
          LinearGradient(colors: [.black.opacity(1 - fade / Self.height), .black], startPoint: .top, endPoint: .bottom)
            .frame(height: Self.height)
          Color.black
        }
      }
  }

  /// How far the fade has come in for a scroll of `scrolled` points from the top: 0 at rest, `height` from `height` on.
  static func fade(scrolled: CGFloat) -> CGFloat { min(max(scrolled, 0), height) }
}

/// The light along a glass panel's edge. Liquid Glass draws its own on small shapes (chips, rows) but next to none on a
/// panel, so it's painted: 1 pt of white just inside the edge, brightest along the top, fading down the sides, faint at
/// the bottom, over a darker hairline at the edge so the light still reads on a light panel (2026-10-28).
/// `inset` (`PanelGlass.rimInset`) draws it on `panelOverlay`'s clip instead.
struct GlassRim: View {
  let cornerRadius: CGFloat
  var inset: CGFloat = 0
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    let peak = dark ? 0.32 : 0.9
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    ZStack {
      shape.inset(by: inset).strokeBorder(.black.opacity(dark ? 0.3 : 0.14), lineWidth: 0.75)
      shape.inset(by: inset + 0.75)
        .strokeBorder(LinearGradient(stops: [.init(color: .white.opacity(peak), location: 0),
                                             .init(color: .white.opacity(peak * 0.45), location: 0.25),
                                             .init(color: .white.opacity(peak * 0.2), location: 0.7),
                                             .init(color: .white.opacity(peak * 0.35), location: 1)],
                                     startPoint: .top, endPoint: .bottom), lineWidth: 1)
    }
    .allowsHitTesting(false)
  }
}
