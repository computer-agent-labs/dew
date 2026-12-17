import AppKit
import DewCore
import Observation

/// A swipe preview's colors (`WorkspaceColumnPreview`): the window's palette as it will be once the preview's workspace
/// is current, worked out ahead from that workspace's own theme (`WorkspaceTheme.effective`: its own colors or the
/// app's) and its own pages, so the rows a swipe slides in already have the colors the list takes at the hand-off. The
/// window's palette is the workspace being left's: without this, the landed workspace's highlights changed color in
/// the hand-off's frame.
///
/// Worked out when what it's made from changes (`Inputs`, read in the preview's own observation for it), never per
/// frame, and apart from its rows' reading (`PreviewLook`): a page's colors arrive as it loads, and the rows aren't built
/// again for them. A private `Palette` derives the colors, the window's own rules line for line
/// (`Palette.apply(page:keeping:)`). Each part is written only when it changes, so a preview row is told only of the color
/// it draws with (and only a row that draws with one reads it, as with `RowInputs`).
@MainActor @Observable
final class PreviewColors {
  /// The page rows' colors (`RowInputs.PaletteColors`); nil: the window's (nothing worked out yet).
  private(set) var colors: RowInputs.PaletteColors?
  /// The hover and other-pane chip (`Palette.frameHighlight`); nil with `colors`.
  private(set) var frameHighlight: NSColor?
  /// A lit pair's tile where the theme has no accent (`Palette.neutralSelection.tile`).
  private(set) var neutralTile: NSColor?

  /// What the colors are made from, read in the preview's observation (compared there: only a change works them out).
  struct Inputs: Equatable {
    var setting: ColorSchemeSetting = .magic
    var customTheme: CustomTheme = .default
    var systemIsDark = false
    var includeFaviconColor = false
    var glassFrame = false
    var incognito = false
    /// The page in front's colors (`AppState.displayedPageColors` once it's current); nil on a New Page.
    var page: PageColors?
    /// What the window's palette keeps from its pages (`Palette.kept`), only the parts `page` has none of its own
    /// for (the window keeps those then).
    var seed: Palette.Kept?
    /// New Page pictures its panes would show (`NewPage`, `Palette.backdropAppeared`).
    var plainBackdrops = 0
    var frostedBackdrops = 0
    var frostVeilDark = false
  }

  /// Test only: colors worked out since launch, every preview's (`apply`, past its unchanged-inputs check), and the
  /// observed colors written then (`colors`, `frameHighlight`, `neutralTile`, each only when it changed).
  static var appliesForTesting = 0
  static var writesForTesting = 0

  @ObservationIgnored private var palette: Palette?
  @ObservationIgnored private var backdrops = (plain: 0, frosted: 0)
  @ObservationIgnored private var applied: Inputs?

  /// `workspace`'s inputs as the window will read them once it's current (`AppState.updatePalette`,
  /// `displayedPageColors`, `PageCard.showNewPage`): its theme, its main page, the page the split screen will show
  /// beside it (`PreviewLook`), and that one's colors while it will have the keyboard. While a quick chain of swipes
  /// holds the panes (`AppState.presentationHold`), the pages they still show: the window's colors stay theirs at each
  /// landing until the chain settles.
  static func inputs(_ app: AppState, _ workspace: Workspace) -> Inputs {
    var inputs = Inputs()
    let palette = app.palette
    let preferences = app.preferences
    let theme = WorkspaceTheme.effective(app: preferences.colorScheme, appTheme: preferences.customTheme,
                                         workspace: WorkspaceTheme.allows(workspace) ? workspace.theme : nil)
    inputs.setting = theme.setting
    inputs.customTheme = theme.customTheme
    inputs.systemIsDark = palette.systemIsDark
    inputs.includeFaviconColor = palette.includeFaviconColor
    inputs.glassFrame = palette.glassFrame
    inputs.incognito = workspace.isPrivate
    // Incognito and the other themes take nothing from the pages.
    guard inputs.setting == .magic, !inputs.incognito else { return inputs }
    let look = PreviewLook(app, workspace)
    let side = look.splitShowsSide ? look.secondaryTabID.flatMap(app.findTab) : nil
    let held = app.presentationHold != nil
    let main = held ? app.displayedPrimaryTab : workspace.primaryTab
    let shownSide = held ? app.displayedSecondaryTab : side
    for (tab, isMain) in [(main, true), (shownSide, false)] {
      guard let frosted = backdrop(tab, isMain: isMain) else { continue }
      if frosted { inputs.frostedBackdrops += 1 } else { inputs.plainBackdrops += 1 }
    }
    if inputs.frostedBackdrops > 0 { inputs.frostVeilDark = palette.frostVeilDark }
    if held {
      inputs.page = app.displayedPageColors
    } else if let front = (look.focus == .secondary ? side : nil) ?? main, !front.isNewPage {
      let live = front.liveState
      inputs.page = PageColors(sampledTop: live.pageTopColor, themeColor: live.themeColor, background: live.pageBackgroundColor,
                               faviconAccent: live.faviconAccentColor, accentOverride: live.accentOverride)
    }
    // A page with no color, title color or accent of its own keeps what the window's palette has (`Palette.kept`: the
    // page before's, or one before that), as the palette's own tests find it (`Palette.apply(page:)`); only then is that
    // read, and only the parts the page lacks: its own always win there, so a white page's preview is worked out again
    // only when the window's kept accent changes, not its kept color or title color.
    if let page = inputs.page {
      let ownColor = page.pageColor(systemIsDark: inputs.systemIsDark) != nil
      let ownTitle = page.pageTitleColor != nil
      let ownAccent = page.accentCandidate(targetSaturation: palette.colorfulTargetSaturation) != nil
      if !(ownColor && ownTitle && ownAccent) {
        var seed = palette.kept
        if ownColor { seed.color = nil }
        if ownTitle { seed.title = nil }
        if ownAccent { seed.accent = nil }
        inputs.seed = seed
      }
    }
    return inputs
  }

  /// A pane's New Page picture (`PageCard.applyPage`): nil for none, else whether it's frosted. An empty main pane shows
  /// one; Catch the Raccoon its own sky.
  private static func backdrop(_ tab: BrowserTab?, isMain: Bool) -> Bool? {
    guard let tab else { return isMain ? false : nil }
    guard tab.isNativePage, tab.dewPage != .catchTheRaccoon else { return nil }
    return tab.dewPage?.isFrosted == true || NativePages.isLive(tab.url)
  }

  /// The colors from `inputs`, each part written only when it changes. `app`: the New Page's picture of the day.
  func apply(_ inputs: Inputs, app: AppState) {
    guard inputs != applied else { return }
    applied = inputs
    Self.appliesForTesting += 1
    let started = CACurrentMediaTime()
    defer { SwitchCost.add("preview.colors", ms: (CACurrentMediaTime() - started) * 1000) }
    let palette = self.palette ?? Palette(setting: inputs.setting, systemIsDark: inputs.systemIsDark,
                                          includeFaviconColor: inputs.includeFaviconColor, incognito: inputs.incognito,
                                          colorfulTargetSaturation: app.palette.colorfulTargetSaturation)
    self.palette = palette
    if palette.setting != inputs.setting { palette.setting = inputs.setting }
    if palette.customTheme != inputs.customTheme { palette.customTheme = inputs.customTheme }
    if palette.systemIsDark != inputs.systemIsDark { palette.systemIsDark = inputs.systemIsDark }
    if palette.includeFaviconColor != inputs.includeFaviconColor { palette.includeFaviconColor = inputs.includeFaviconColor }
    if palette.glassFrame != inputs.glassFrame { palette.glassFrame = inputs.glassFrame }
    if palette.incognito != inputs.incognito { palette.incognito = inputs.incognito }
    if palette.frostVeilDark != inputs.frostVeilDark { palette.frostVeilDark = inputs.frostVeilDark }
    if inputs.plainBackdrops + inputs.frostedBackdrops > 0 {
      palette.apply(wallpaper: NewPageLook.look(app.palette).wallpaperColors)
    }
    setBackdrops(plain: inputs.plainBackdrops, frosted: inputs.frostedBackdrops, on: palette)
    palette.apply(page: inputs.page, keeping: inputs.seed)
    let selection = palette.neutralSelection
    let colors = RowInputs.PaletteColors(accent: palette.accent, accentAlt: palette.accentAlt, accentIcon: palette.accentIcon,
                                         accentAltIcon: palette.accentAltIcon, neutralPage: selection?.page)
    if self.colors != colors {
      self.colors = colors
      Self.writesForTesting += 1
    }
    let highlight = palette.frameHighlight
    if frameHighlight != highlight {
      frameHighlight = highlight
      Self.writesForTesting += 1
    }
    if neutralTile != selection?.tile {
      neutralTile = selection?.tile
      Self.writesForTesting += 1
    }
  }

  /// The palette's counts of pictures on screen brought to `plain` and `frosted` (`Palette.backdropAppeared`).
  private func setBackdrops(plain: Int, frosted: Int, on palette: Palette) {
    while backdrops.plain < plain { palette.backdropAppeared(); backdrops.plain += 1 }
    while backdrops.plain > plain { palette.backdropDisappeared(); backdrops.plain -= 1 }
    while backdrops.frosted < frosted { palette.backdropAppeared(frosted: true); backdrops.frosted += 1 }
    while backdrops.frosted > frosted { palette.backdropDisappeared(frosted: true); backdrops.frosted -= 1 }
  }
}
