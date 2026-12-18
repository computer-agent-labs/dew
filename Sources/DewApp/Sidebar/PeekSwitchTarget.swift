import AppKit

/// A way to another page or workspace in the sidebar or the strip: a page's row, a pair's half, a favorite, a folder's
/// header (opening it shows its rows), a workspace's tile, New Page. While a Peek alone is on top of the window with Keep
/// Peek open on (`AppState.peekLetsSidebarThrough`), a click on one goes through the Peek (`ShellModalLayer.hitTest`),
/// and the switch parks the Peek with its page (`PeekParking`). Anything else beside the Peek stays a click beside it,
/// which closes it.
@MainActor
protocol PeekSwitchTarget: NSView {
  /// `point` (in this view) is on the part that goes somewhere: never on an action inside it (a row's ✕ or ⋯, its pin,
  /// its speaker, a rename field), which a click beside the Peek mustn't reach.
  func switchesPage(at point: NSPoint) -> Bool
}

extension PeekSwitchTarget {
  func switchesPage(at point: NSPoint) -> Bool { true }
}

@MainActor
enum PeekSwitch {
  /// The click at `point` (in `area`'s superview, as `hitTest` takes it) lands on a way to another page in `area` (the
  /// sidebar or the strip): on a `PeekSwitchTarget`, not on an action control inside it.
  static func passes(_ point: NSPoint, through area: NSView) -> Bool {
    guard !area.isHidden, area.alphaValue > 0, let hit = area.hitTest(point) else { return false }
    var view: NSView? = hit
    while let at = view {
      if let target = at as? PeekSwitchTarget {
        return target.switchesPage(at: target.convert(point, from: area.superview))
      }
      if isAction(at) { return false }
      if at === area { return false }
      view = at.superview
    }
    return false
  }

  /// A control of its own inside a way to a page: a button, a field being typed in, a row's action buttons.
  private static func isAction(_ view: NSView) -> Bool {
    if let field = view as? NSTextField { return field.isEditable }
    return view is NSControl || view is TabActionButton || view is PinToggle || view is RenameButton || view is SidebarRowButton
  }
}

extension TabRow: PeekSwitchTarget {}
extension CardedTabRow: PeekSwitchTarget {}
extension PairSideHalf: PeekSwitchTarget {}
extension Favorites.Tile: PeekSwitchTarget {}
extension FolderRow: PeekSwitchTarget {}
extension CardedFolderRow: PeekSwitchTarget {}
extension CreatePageRow: PeekSwitchTarget {}
extension WorkspaceRowTileBase: PeekSwitchTarget {}
extension StripDrawerRow: PeekSwitchTarget {}
extension StripFavoriteTile: PeekSwitchTarget {}
extension StripPagesList.PageRow: PeekSwitchTarget {}
extension SidebarBottomWorkspaceButton: PeekSwitchTarget {}
