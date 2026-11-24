import AppKit
import DewCore

/// Where the controls Tips point at are on screen (UI/Hints/HintAnchors.swift's `HintAnchors`, in AppKit). Today's control
/// tags itself with `.hintAnchor(...)`, a probe view in its background that registers itself while it's in a window;
/// the twin's controls are views already, so a control registers itself (`tag`), and its frame is read only when a hint
/// asks (nothing is measured per frame). The rest is today's, line for line: the page rows are asked of the sidebar's
/// own table, one of several like controls (a row's ✓, a workspace's tile) is tagged with what it belongs to, and its
/// anchor resolves to the one `HintSystem` names (`targets`).
@MainActor
enum HintAnchors {
  private final class Weak { weak var view: NSView?; init(_ view: NSView) { self.view = view } }
  private static var views: [String: [Weak]] = [:]
  /// The key each tagged view is under now, so a view tagged again (a reused tile for another workspace, a tag switched
  /// off) leaves its old key. Today's probe does this in `updateNSView`.
  private static var keys: [ObjectIdentifier: String] = [:]

  /// The page (or workspace) each anchor that is one of several stands for in a window (by window number), set by
  /// `HintSystem` before it asks.
  static var targets: [Int: [HintAnchorID: UUID]] = [:]

  /// A tag switched off (`tag(_:_:when:)` with `active` false): never registered.
  private static let untagged = ""

  static func key(_ id: HintAnchorID) -> String { id.rawValue }
  /// The tag of one of several like controls: the ✓ of this page's row, this workspace's tile.
  static func key(_ id: HintAnchorID, of item: UUID) -> String { "\(id.rawValue).\(item.uuidString)" }

  /// Tips can point at `view` (`.hintAnchor(_:when:)`). `active` false: not tagged (a copy of the control that isn't the
  /// one to point at). Tagged once, the view stays the same view with its tag on or off, as today's probe does.
  static func tag(_ view: NSView, _ id: HintAnchorID, when active: Bool = true) {
    retag(view, key: active ? key(id) : untagged)
  }

  /// Tips can point at this one of several like controls (`.hintAnchor(_:of:)`): the ✓ of `item`'s row, the tile of the
  /// workspace `item`.
  static func tag(_ view: NSView, _ id: HintAnchorID, of item: UUID) {
    retag(view, key: key(id, of: item))
  }

  /// The view is no longer a control Tips can point at.
  static func untag(_ view: NSView) { retag(view, key: untagged) }

  private static func retag(_ view: NSView, key: String) {
    let id = ObjectIdentifier(view)
    let old = keys[id] ?? untagged
    guard old != key else { return }
    if old != untagged {
      let left = views[old]?.filter { $0.view != nil && $0.view !== view } ?? []
      views[old] = left.isEmpty ? nil : left
    }
    keys[id] = key == untagged ? nil : key
    guard key != untagged else { return }
    var list = views[key, default: []].filter { $0.view != nil && $0.view !== view }
    list.append(Weak(view))
    views[key] = list
    // (Gone views' entries in `keys` are few: a tagged view lives as long as its control.)
    if keys.count > 512 {
      var live: [ObjectIdentifier: String] = [:]
      for (key, list) in views { for entry in list { if let view = entry.view { live[ObjectIdentifier(view)] = key } } }
      keys = live
    }
  }

  /// The part of a page's row that's in sight in `window`'s sidebar, in window coordinates: from the list's table, not
  /// under its section's label stuck on the top edge. Nil when the page has no row there (another workspace, a closed
  /// folder), the row is scrolled out, or the sidebar is hidden.
  static func pageRowFrame(_ page: UUID, in window: NSWindow) -> NSRect? {
    guard let app = (NSApp.delegate as? AppDelegate)?.services?.windows.open.first(where: { $0.window === window }),
          let list = app.dragController.tabList, list.table != nil, let index = list.rowIndex(ofTab: page),
          let (table, row) = list.place(ofRow: index), row < table.numberOfRows, table.window === window,
          !table.isHiddenOrHasHiddenAncestor else { return nil }
    var visible = table.visibleRect
    if let labelBottom = list.stuckLabelBottom(in: table), labelBottom > visible.minY {
      visible.size.height = max(0, visible.maxY - labelBottom)
      visible.origin.y = labelBottom
    }
    let shown = table.rect(ofRow: row).intersection(visible)
    guard !shown.isNull, shown.height >= 8 else { return nil }
    var frame = table.convert(shown, to: nil)
    // (A hidden sidebar is laid out past the window's left edge.)
    if let content = window.contentView { frame = frame.intersection(content.convert(content.bounds, to: nil)) }
    return !frame.isNull && frame.width >= 8 && frame.height >= 8 ? frame : nil
  }

  /// The part of the control that's in sight, in `window` coordinates: inside its scroll view's visible part and the
  /// window's content. Nil when it isn't in that window, is hidden, scrolled out of its list, or past the window's left
  /// edge (a hidden sidebar stays laid out there): a hint waits for its control, it never brings it into view.
  static func visibleFrame(_ id: HintAnchorID, in window: NSWindow) -> NSRect? {
    let key: String
    switch id {
    case .activePageRow, .playgroundPageRow:
      return targets[window.windowNumber]?[id].flatMap { pageRowFrame($0, in: window) }
    case .practiceDoneButton, .homeWorkspaceTile:
      guard let item = targets[window.windowNumber]?[id] else { return nil }
      key = Self.key(id, of: item)
    case .lazySearchButton, .workspaceRow, .tidyBroom, .clearButton, .dewAgentButton, .allWorkspacesButton, .sidebarParts,
         .sidebarLocked, .sidebarPages, .sidebarSide, .dewAgentSetupPrompt:
      key = Self.key(id)
    }
    // A part of the sidebar is the one in the sidebar that shows: the workspace swipe keeps the neighbouring
    // workspaces' columns laid out beside it, out of sight but inside the window.
    let column: NSRect? = switch id {
    case .sidebarLocked, .sidebarPages, .sidebarSide: visibleFrame(.sidebarParts, in: window)
    default: nil
    }
    for entry in (views[key] ?? []).reversed() {
      guard let view = entry.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
      var rect = view.convert(view.bounds, to: nil)
      var scroll = view.enclosingScrollView
      while let clip = scroll?.contentView {
        rect = rect.intersection(clip.convert(clip.bounds, to: nil))
        scroll = scroll?.enclosingScrollView
      }
      if let content = window.contentView { rect = rect.intersection(content.convert(content.bounds, to: nil)) }
      if let column, !(column.insetBy(dx: -4, dy: -4).contains(CGPoint(x: rect.midX, y: rect.midY))) { continue }
      // At least a sliver worth pointing at.
      if !rect.isNull, rect.width >= 8, rect.height >= 8 { return rect }
    }
    return nil
  }
}

/// An empty view that stands for a part Tips point at where the twin draws that part with several views of its own
/// (the sidebar's parts: today's `TabColumnView`, one view there). Takes no clicks and says nothing to VoiceOver.
final class HintAnchorProbe: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { [] }
}
