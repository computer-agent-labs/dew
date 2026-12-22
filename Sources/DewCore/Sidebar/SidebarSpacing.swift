import CoreGraphics
import Foundation

/// Settings › Appearance › Look "Sidebar spacing" (`dew settings sidebar-spacing`): vertical density of page rows,
/// folders, dividers, and section breaks in the sidebar, this Mac's only (not synced: screens differ).
///
/// Both stops keep the same three rules, measured between what's seen (icons, words' capitals, box edges):
/// - One row pitch (`36 pt` Default matching Aside; `40 pt` Spacious) for pages, folders, New Page and the Tidy/Clear bar,
///   and one icon height (`iconHeight`), so every row is the same `rowGap` (`21 pt` / `25 pt`) from the next, whatever its
///   icon is. Main's and Side's labels are that far from what's under them too, and so is what comes after a folder's card.
/// - A selected page's pill is `13.5 pt` / `15.5 pt` from what's above and below it (a label, a row or a folder's card), and `8.5 pt`
///   / `10.5 pt` from the workspace title.
/// - One `blockGap` (`16 pt` / `20 pt`) between the blocks at the top, and under the workspace title to whatever comes
///   first; twice it above Side.
public enum SidebarSpacing: String, Sendable, CaseIterable, Codable {
  case `default`, spacious

  /// What Settings and the command bar call it.
  public var title: String {
    switch self {
    case .default: return "Default"
    case .spacious: return "Spacious"
    }
  }

  /// Base height of a page, folder, divider, or New Page pill before Text size scaling (`DewType.height`).
  /// Leaves `6 pt` between pills (`~4.5 pt` clear after the selected pill's raised key-foot/shadow).
  public var pillHeight: CGFloat {
    switch self {
    case .default: return 30
    case .spacious: return 34
    }
  }

  /// Vertical gap between consecutive pills (`pillInset` above and below each pill inside its row).
  public var pillGap: CGFloat { 6 }

  /// Room above and below a pill inside its row (half of `pillGap`: whole integer `3 pt`).
  public var pillInset: CGFloat { pillGap / 2 }

  /// Base pitch of a sidebar row before Text size scaling (`36 pt` Default, `40 pt` Spacious).
  public var rowPitch: CGFloat { pillHeight + pillGap }

  /// Inner vertical padding for icon slots and hover action buttons inside a pill (`24 pt` in Default, `26 pt` in Spacious).
  public var pillVerticalPadding: CGFloat {
    switch self {
    case .default: return 3
    case .spacious: return 4
    }
  }

  /// Base height of the workspace title pill (`28 pt` Default, `32 pt` Spacious): 2 pt less than a page's, so its hover
  /// fill stays clear of a selected first page's pill. (The 30 pt workspace bubble isn't clipped to it.)
  public var titleHeight: CGFloat {
    switch self {
    case .default: return 28
    case .spacious: return 32
    }
  }

  /// The one gap between the blocks stacked at the sidebar's top (`16 pt` Default, `20 pt` Spacious), edge to edge as
  /// seen: the window controls to the navigation row's Ask Dew and Ask Dew to the address field (in the sidebar), the
  /// address field or the header row's buttons to the favorites' tiles, and the tiles (or, with none, the edge above)
  /// to the workspace title's glyphs. The same in every layout and favorites or pins state, and no taller than the
  /// gaps it replaced, so the pages start no lower than they did. The title keeps it under its glyphs too, to the list's
  /// first row (`titleToFirstPage`, `titleToActions`, `titleToMainHeader`).
  public var blockGap: CGFloat {
    switch self {
    case .default: return 16
    case .spacious: return 20
    }
  }

  /// With the address in the sidebar, the window controls' row to the navigation row's Ask Dew key: `blockGap`, as
  /// between every other block at the top.
  public var controlsToNavigation: CGFloat { blockGap }

  /// The height every row's leading icon is drawn at (a page's favicon, New Page's plus, a folder, the pin and the
  /// broom), before Text size scaling: rows a steady pitch apart then show the same gap between any two of them.
  public static let iconHeight: CGFloat = Metrics.faviconSize

  /// A row's icon sits this far inside its pill, above and below.
  public var iconInset: CGFloat { (pillHeight - Self.iconHeight) / 2 }

  /// What's seen between one row's icon and the next's (`21 pt` Default, `25 pt` Spacious).
  public var rowGap: CGFloat { rowPitch - Self.iconHeight }

  /// The height the workspace title's icon is drawn at, whatever it is (a picture, an emoji, a symbol, Dew's own glyph),
  /// before Text size scaling: `blockGap` above and below the title then looks the same in every workspace.
  public static let titleIconHeight: CGFloat = 16

  /// The workspace title's glyphs (its icon and words) sit this far inside its pill's top.
  public var titleGlyphInset: CGFloat { (titleHeight - Self.titleIconHeight) / 2 }

  /// Favorites grid bottom to the workspace title pill top: `blockGap` from the tiles to the title's glyphs (`10 pt`
  /// Default, `12 pt` Spacious).
  public var favoritesToTitle: CGFloat { blockGap - titleGlyphInset }

  /// Workspace title pill bottom to a first page's pill top (`2.5 pt`): `blockGap` from the title's glyphs to the page's
  /// icon (`8.5 pt` / `10.5 pt` to a selected pill).
  public var titleToFirstPage: CGFloat { blockGap - titleGlyphInset - iconInset }

  /// Workspace title pill bottom to the top-of-list "Main" section label row: `blockGap` from the title's glyphs to the
  /// label's capitals.
  public var titleToMainHeader: CGFloat { blockGap - titleGlyphInset - sectionHeaderLabelTop(atTop: true) - Self.labelInk(atTop: true).top }

  /// Room between the 22 pt Tidy / Clear actions bar and the adjacent pill (`10 pt` Default, `12 pt` Spacious), giving
  /// `actionsRoomBelow = 7 pt` / `9 pt` so the actions row matches `1.0× rowPitch` (`7 + 22 + 7 = 36`, `9 + 22 + 9 = 40`).
  public var actionsToFirstPage: CGFloat {
    switch self {
    case .default: return 10
    case .spacious: return 12
    }
  }

  /// Workspace title pill bottom to the 22 pt Tidy / Clear actions bar with no pinned pages: `blockGap` from the title's
  /// glyphs to the bar's icon. Its middle is where a first page's is, so pinning the first page swaps the two in place.
  public var titleToActions: CGFloat { blockGap - titleGlyphInset - (22 - Self.iconHeight) / 2 }

  /// Room above the 22 pt Tidy / Clear actions bar directly under the "Main" section label (no pinned pages): as anywhere
  /// in the list, so the bar is as far from the label as a first page is.
  public var actionsTopRoomAfterHeader: CGFloat { actionsToFirstPage - pillInset }

  /// Outer margin above a carved folder card (`3 pt` + its folder's `3 pt` `pillInset` = `6 pt` from the folder's pill):
  /// the card is as near its folder as a selected page's pill is to the row above.
  public var cardOuterTop: CGFloat { pillGap - pillInset }

  /// Outer margin below a carved folder card: `rowGap` from its edge to the next row's icon (`10.5 pt` Default, `12.5 pt`
  /// Spacious), so what comes after the folder is a row's gap away and not part of it.
  public var cardOuterBottom: CGFloat { rowGap - pillInset - iconInset }

  /// A section label's first letter in its `15 pt` line box, its top and bottom from the box's top: "Main", at the top of
  /// the list, starts flat, `9 pt` tall; "Side", in the middle of it, is round and reaches half a point past that each way.
  static func labelInk(atTop: Bool) -> (top: CGFloat, bottom: CGFloat) { atTop ? (3, 12) : (2.5, 12.5) }

  /// Base height of a section header row ("Main", "Side", hub sections) before Text size scaling: `rowGap` from the
  /// label's baseline to the first row's icon, wherever the header is (`27` / `42 pt` Default, `30` / `50 pt` Spacious).
  public func sectionHeaderHeight(atTop: Bool) -> CGFloat {
    sectionHeaderLabelTop(atTop: atTop) + Self.labelInk(atTop: atTop).bottom + rowGap - pillInset - iconInset
  }

  /// Label top inset inside a section header's base block: at the top of the list, `titleToMainHeader` has the rest of the
  /// room; in the middle of it, twice `blockGap` from the last row's icon, or a folder's card, to the label's capitals.
  public func sectionHeaderLabelTop(atTop: Bool) -> CGFloat {
    guard atTop else { return 2 * blockGap - iconInset - pillInset - Self.labelInk(atTop: false).top }
    switch self {
    case .default: return 4.5
    case .spacious: return 5.5
    }
  }
}

/// Live sidebar spacing state (`SidebarSpacing`), mirroring `DewType` so every open window re-lays out its sidebar rows,
/// sticky headers, and drag geometry in the same frame when the setting changes.
@MainActor
public enum DewSidebarSpacing {
  /// The active spacing mode. Written through `apply` on the main thread; readable from layout helpers anywhere.
  public nonisolated(unsafe) private(set) static var current: SidebarSpacing = .default

  /// Posted after `current` changes and every observer has run.
  public static let didChange = Notification.Name("DewSidebarSpacing.didChange")

  private final class Observer {
    weak var owner: AnyObject?
    let action: @MainActor () -> Void
    init(owner: AnyObject, action: @escaping @MainActor () -> Void) {
      self.owner = owner
      self.action = action
    }
  }

  private static var observers: [Observer] = []

  /// Runs `action` after every spacing change, for as long as `owner` lives.
  public static func observe(_ owner: AnyObject, _ action: @escaping @MainActor () -> Void) {
    observers.removeAll { $0.owner == nil }
    observers.append(Observer(owner: owner, action: action))
  }

  /// Applies `spacing` live to all observers.
  public static func apply(_ spacing: SidebarSpacing) {
    guard spacing != current else { return }
    current = spacing
    observers.removeAll { $0.owner == nil }
    for entry in observers { entry.action() }
    NotificationCenter.default.post(name: didChange, object: nil)
  }
}
