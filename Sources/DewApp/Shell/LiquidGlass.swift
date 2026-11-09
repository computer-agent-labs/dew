import DewCore
import SwiftUI

/// Liquid Glass for the window's frame (request, 2026-09-30): the frame behind the page cards and the
/// sidebar drawn on it are one sheet of glass showing what's behind the window, filled with the theme's frame colour
/// (`Palette.glassFillOpacity`: 85 % in a dark window, 65 % in a light one). Whenever the OS has it, with no setting
/// (2026-10-01): macOS 26+, and not in full screen (`AppState.frameIsGlass`). The revealed floating sidebar is a
/// panel of its own over the page since 2026-10-02 (`FloatingSidebarBackground`): glass with the same fill, over the page
/// (before, the page was clipped at its edge and it was drawn on the frame's glass).
///
/// Focus mode's accent-tinted frame and the mini-windows' frosted background (`MiniWindowBackground`, with the
/// frame's fill) are Liquid Glass from macOS 26 too (2026-09-30). Before macOS 26 they keep a behind-window material.
///
/// The tint is a translucent fill inside the glass, not the glass's `tint`: Liquid Glass makes its tint colour vivid, so
/// the near-white frame colour came out orange.
enum LiquidGlass {
  static var isAvailable: Bool {
    if #available(macOS 26, *) { return true }
    return false
  }
}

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

/// The frame's glass, in `shape`: `fill` at the frame's glass fill for the appearance (`Palette.glassFillOpacity`) inside
/// regular Liquid Glass. What sits on the frame or reads as it uses it (the mini-windows' background, the floating
/// sidebar's panel), so a change to the frame's glass reaches them all.
struct FrameGlass<S: Shape>: View {
  let fill: Color
  let shape: S
  /// Another fill than the appearance's (the incognito frame's, `Palette.frameGlassFillOpacity`).
  var fillOpacity: Double?
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    shape.fill(fill.opacity(fillOpacity ?? Palette.glassFillOpacity(dark: colorScheme == .dark)))
      .liquidGlass(in: shape)
  }
}

/// Incognito's thin fig line around the whole window (Ink glass, `InkGlass.outline`): the window's edge says incognito,
/// even in a cropped screenshot. On the frame, under the cards (which keep off the edge), like the mockup's inset line.
struct IncognitoWindowOutline: View {
  let cornerRadius: CGFloat

  var body: some View {
    RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
      .strokeBorder(InkGlass.outline, lineWidth: InkGlass.outlineWidth)
      .allowsHitTesting(false)
      .accessibilityIdentifier("shell.incognitoOutline")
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
/// shadow-casting fill beneath would show through.
struct FloatingSidebarShadow: View {
  let cornerRadius: CGFloat
  /// How far the shadow can reach past the panel: what the mask lets through, past the blur's tail (radius 18, 4 down).
  /// A hidden panel is moved this far past the window's edge.
  static let reach: CGFloat = 48
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
    let dark = colorScheme == .dark
    shape.fill(Color.black)
      .shadow(color: .black.opacity(dark ? 0.35 : 0.14), radius: 18, y: 4)
      .shadow(color: .black.opacity(dark ? 0.3 : 0.08), radius: 2, y: 1)
      .mask {
        Rectangle()
          .padding(-Self.reach)
          .overlay { shape.blendMode(.destinationOut) }
          .compositingGroup()
      }
      .allowsHitTesting(false)
  }
}

/// A mini-window's background, under its header and around its page card: Liquid Glass from macOS 26, filled as much
/// as the frame's glass; before, a frosted behind-window material with the static background at 60 % over it.
struct MiniWindowBackground: View {
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app

  var body: some View {
    if app.showsStandInDesktop { StandInDesktopView() }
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
  @Environment(Palette.self) private var palette: Palette?

  var body: some View {
    if LiquidGlass.isAvailable {
      let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
      FrameGlass(fill: fill ?? CommandTheme(palette).background, shape: shape,
                 fillOpacity: palette?.incognito == true ? InkGlass.glassFillOpacity : nil)
        .overlay { GlassRim(cornerRadius: cornerRadius, inset: rimInset) }
        .anchorPreference(key: PanelGlassFrame.Key.self, value: .bounds) {
          [PanelGlassFrame(bounds: $0, cornerRadius: cornerRadius, inset: rimInset)]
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

/// A floating glass panel's shadow: a faint shadow all around `shape`, a little more below, and a thin contact shadow
/// at its edge, drawn outside the shape only: glass shows what's under it, so a shadow beneath showed through and
/// greyed the panel.
struct GlassPanelShadow<S: Shape>: View {
  let shape: S
  /// How far the shadow can reach past the shape (past the blur's tail: radius 16, 3 down).
  static var reach: CGFloat { 40 }
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    shape.fill(Color.black)
      .shadow(color: .black.opacity(dark ? 0.32 : 0.11), radius: 16, y: 3)
      .shadow(color: .black.opacity(dark ? 0.3 : 0.07), radius: 1.5, y: 0.5)
      .maskedOutside(reach: Self.reach) { shape.fill(Color.black) }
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
  /// From macOS 26, what scrolls under the top edge fades out (the scroll edge effect), for pinned headers on glass
  /// that a solid band would show up on.
  @ViewBuilder func softTopScrollEdge() -> some View {
    if #available(macOS 26, *) { scrollEdgeEffectStyle(.soft, for: .top) } else { self }
  }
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
