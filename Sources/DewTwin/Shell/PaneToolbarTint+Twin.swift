import AppKit
import DewCore

/// The toolbar band's look for a card (PaneCards.swift's `PaneToolbarTint`, on `NSColor`): the page's own top colour, or
/// the gradient along its top edge, so the URL row and the page read as one piece, and the appearance the top bar's
/// controls take on it. In incognito the ink band. Line for line today's rules; the band's Core Animation fill
/// (`ToolbarBandFillView`) is shared.
struct PaneToolbarTint: Equatable {
  var color: NSColor
  /// The page's look it was made from (nil: the frame or title-bar colour); a gradient is drawn from it.
  var appearance: ToolbarAppearance?
  /// nil = the window's appearance.
  var colorScheme: ColorScheme?
  /// How the controls on the band are inked against its actual colours (`ToolbarInk`).
  var ink: ToolbarInk?
  /// New Page: the band is clear over the new-page gradient, which runs up under it, and has no divider.
  var overBackdrop = false

  var nsColor: NSColor { color }

  @MainActor init(tab: BrowserTab?, palette: Palette) {
    if palette.incognito {
      self.init(color: palette.titleBar, colorScheme: .dark, palette: palette)
      return
    }
    if tab?.dewPage == .findTheRaccoon {
      // The game's page: the band is its night sky, so the bar and the game are one piece.
      self.init(color: RaccoonGame.nightColor, colorScheme: .dark)
      ink = ToolbarInk(backgrounds: [RaccoonGame.nightRGBA], isDark: true)
      return
    }
    if let live = tab?.liveState, tab?.isNativePage == false {
      if live.miniWindowID != nil || live.loadError != nil {
        self = .frame(palette)
        return
      }
      if let appearance = live.toolbarAppearance {
        let scheme: ColorScheme = appearance.prefersLightScheme ? .light : .dark
        switch appearance {
        case .solid(let rgba):
          self.init(color: NSColor.theme(rgba), colorScheme: scheme)
          ink = ToolbarInk(backgrounds: [rgba], isDark: scheme == .dark)
        case .gradient:
          self.init(color: NSColor.theme(appearance.color(at: 0.5)), colorScheme: scheme)
          ink = ToolbarInk(backgrounds: (0...8).map { appearance.color(at: Double($0) / 8) }, isDark: scheme == .dark)
        }
        self.appearance = appearance
        return
      }
    }
    if tab?.isNativePage ?? true {
      let look = NewPageLook.look(palette)
      self.init(color: .clear, colorScheme: look.prefersLightScheme ? .light : .dark)
      let box = CGSize(width: 16, height: 10)
      ink = ToolbarInk(backgrounds: (0...8).map { look.color(at: CGPoint(x: Double($0) / 8 * box.width, y: 0), in: box) },
                       isDark: !look.prefersLightScheme)
      overBackdrop = true
      return
    }
    self.init(color: palette.titleBar, colorScheme: palette.titleBarColorScheme ?? palette.preferredColorScheme, palette: palette)
  }

  init(color: NSColor, colorScheme: ColorScheme?) {
    self.color = color
    self.colorScheme = colorScheme
  }

  /// A band of a palette colour (the title bar, the frame), its ink worked out from that colour in the band's appearance.
  @MainActor init(color: NSColor, colorScheme: ColorScheme?, palette: Palette) {
    self.init(color: color, colorScheme: colorScheme)
    let scheme = colorScheme ?? palette.resolvedColorScheme
    if let appearance = scheme.appearance {
      ink = ToolbarInk(backgrounds: [color.srgbRGBA(for: appearance)], isDark: scheme == .dark)
    }
  }

  @MainActor static func frame(_ palette: Palette) -> PaneToolbarTint {
    PaneToolbarTint(color: palette.background, colorScheme: palette.preferredColorScheme, palette: palette)
  }

  @MainActor static func main(_ app: AppState, palette: Palette) -> PaneToolbarTint {
    if TwinMeasure.split == "band" { return .frame(palette) }
    return PaneToolbarTint(tab: app.displayedPrimaryTab, palette: palette)
  }

  @MainActor static func side(_ app: AppState, palette: Palette) -> PaneToolbarTint {
    if TwinMeasure.split == "band" { return .frame(palette) }
    return sideShowsPage(app) ? PaneToolbarTint(tab: app.displayedSecondaryTab, palette: palette) : .frame(palette)
  }

  /// The side card shows a page (else a side view: home, downloads, extensions…).
  @MainActor static func sideShowsPage(_ app: AppState) -> Bool {
    app.rightPanel.sideViewType == .sideWebView && app.displayedSecondaryTab != nil
  }
}

/// The band's faint divider along its bottom (PaneCards.swift's `ToolbarBandDivider`): primary at 5 %, one pixel.
enum ToolbarBandDivider {
  @MainActor static func color(_ scheme: ColorScheme?, in appearance: NSAppearance) -> CGColor {
    NSColor.labelColor.opacity(0.05).cgColor(in: scheme?.appearance ?? appearance)
  }
}
