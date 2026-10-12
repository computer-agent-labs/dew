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
/// colour. In Magic + focus mode with the chrome hidden it fades (slowSmooth) to an accent-tinted glass:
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
        palette.background.opacity(focusGlass ? 0 : palette.frameGlassFillOpacity(dark: colorScheme == .dark))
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
        palette.background.opacity(focusGlass ? 0 : 1)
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
/// the cards' faint outline.
struct FloatingSidebarBackground: View {
  let cornerRadius: CGFloat
  @Environment(Palette.self) private var palette

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
    ZStack {
      if palette.glassFrame {
        FrameGlass(fill: palette.background, shape: shape, fillOpacity: palette.incognito ? InkGlass.glassFillOpacity : nil)
      } else {
        shape.fill(palette.background)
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

extension View {
  /// Regular Liquid Glass behind the view, in `shape` (macOS 26+; the view alone before).
  @ViewBuilder
  func liquidGlass(in shape: some Shape) -> some View {
    if #available(macOS 26, *) {
      glassEffect(.regular, in: shape)
    } else {
      self
    }
  }
}
