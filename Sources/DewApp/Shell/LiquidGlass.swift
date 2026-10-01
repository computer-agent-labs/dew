import DewCore
import SwiftUI

/// Liquid Glass for the window's frame (request, 2026-09-30): the frame behind the page cards and the
/// sidebar drawn on it are one sheet of glass showing what's behind the window, tinted with the theme's frame colour
/// (`Palette.glassFrameTintOpacity`). A floating sidebar is on it too: the page is clipped at the sidebar's edge, so
/// under it there is only the frame (on the solid frame it paints the frame colour, which looks the same), and a panel
/// of its own would be glass on glass. On by default ("Liquid Glass", Preferences › Customize); macOS 26+ only, and not
/// in full screen (`AppState.frameIsGlass`).
///
/// Focus mode's accent-tinted frame and the mini-windows' frosted background (`MiniWindowBackground`) are Liquid
/// Glass from macOS 26 whatever the setting (2026-09-30). Before macOS 26 they keep a behind-window material.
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

  var body: some View {
    if palette.glassFrame {
      ZStack {
        palette.background.opacity(focusGlass ? 0 : Palette.glassFrameTintOpacity)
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

/// A mini-window's background, under its header and around its page card: the static background at 60 % over
/// Liquid Glass from macOS 26, over a frosted behind-window material before.
struct MiniWindowBackground: View {
  let cornerRadius: CGFloat
  @Environment(AppState.self) private var app

  var body: some View {
    if app.showsStandInDesktop { StandInDesktopView() }
    if LiquidGlass.isAvailable {
      Color.staticBackground.opacity(0.6)
        .liquidGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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
