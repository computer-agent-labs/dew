import Foundation

/// Liquid Glass for the window's frame: the frame behind the page cards and the
/// sidebar drawn on it are one sheet of glass showing what's behind the window, filled with the theme's frame colour
/// (`Palette.glassFillOpacity`: 85 % in a dark window, 65 % in a light one). Whenever the OS has it, with no setting:
/// macOS 26+, and not in full screen (`AppState.frameIsGlass`). The revealed floating sidebar is a panel of its own
/// over the page (`FloatingSidebarBackground`): glass with the same fill, over the page, not drawn on the frame's
/// glass.
///
/// The other glass is Liquid Glass from macOS 26 too: focus mode's accent-tinted frame
/// and the mini-windows' frosted background (`MiniWindowBackground`, with the frame's fill). Before macOS 26 they keep
/// the old behind-window material.
///
/// The tint is a translucent fill inside the glass, not the glass's `tint`: Liquid Glass makes its tint colour vivid, so
/// the near-white frame colour came out orange.
enum LiquidGlass {
  static var isAvailable: Bool {
    if #available(macOS 26, *) { return true }
    return false
  }
}
