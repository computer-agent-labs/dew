import AppKit
import DewCore
import SwiftUI

/// Where the controls Tips point at are on screen: an always-on copy of the `E2EViewFrames` idea (that one only exists
/// under `--e2e`). A control tags itself with `.hintAnchor(...)`; the tag is a background view that takes no clicks and
/// doesn't affect layout, and its frame is read only when a hint asks (nothing is measured per frame).
///
/// Page rows are recycled table cells that scroll by the thousand: nothing is added to them. The two row anchors
/// (`activePageRow`, `playgroundPageRow`) resolve to whichever page `HintSystem` says they mean right now, and that
/// page's row is asked of the sidebar's own table (`pageRowFrame`).
///
/// One of several like controls (a row's ✓, a workspace's tile) tags itself with what it belongs to
/// (`.hintAnchor(_:of:)`), and its anchor (`practiceDoneButton`, `homeWorkspaceTile`) resolves to the one `HintSystem`
/// names, the same way.
@MainActor
enum HintAnchors {
  private final class Weak { weak var view: NSView?; init(_ view: NSView) { self.view = view } }
  private static var views: [String: [Weak]] = [:]

  /// The page (or workspace) each anchor that is one of several stands for in a window (by window number), set by
  /// `HintSystem` before it asks.
  static var targets: [Int: [HintAnchorID: UUID]] = [:]

  /// A probe that tags nothing now (`hintAnchor(_:when:)` with its tag off): never registered.
  fileprivate static let untagged = ""

  /// Called when a control probe mounts in a window so `HintSystem` can recheck waiting anchored hints.
  static var onRegister: (@MainActor () -> Void)?

  fileprivate static func register(_ view: NSView, key: String) {
    guard key != untagged else { return }
    var list = views[key, default: []].filter { $0.view != nil && $0.view !== view }
    list.append(Weak(view))
    views[key] = list
    onRegister?()
  }

  fileprivate static func unregister(_ view: NSView, key: String) {
    guard key != untagged else { return }
    let left = views[key]?.filter { $0.view != nil && $0.view !== view } ?? []
    views[key] = left.isEmpty ? nil : left
  }

  static func key(_ id: HintAnchorID) -> String { id.rawValue }
  /// The tag of one of several like controls: the ✓ of this page's row, this workspace's tile.
  static func key(_ id: HintAnchorID, of item: UUID) -> String { "\(id.rawValue).\(item.uuidString)" }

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
  /// edge (a hidden sidebar stays mounted there): a hint waits for its control, it never brings it into view.
  static func visibleFrame(_ id: HintAnchorID, in window: NSWindow) -> NSRect? {
    let key: String
    switch id {
    case .activePageRow, .playgroundPageRow, .folderTarget:
      return targets[window.windowNumber]?[id].flatMap { pageRowFrame($0, in: window) }
    case .practiceDoneButton, .homeWorkspaceTile:
      guard let item = targets[window.windowNumber]?[id] else { return nil }
      key = Self.key(id, of: item)
    case .lazySearchButton, .workspaceRow, .tidyBroom, .clearButton, .dewAgentButton, .allWorkspacesButton, .quickButton,
         .focusModeButton, .sidebarCreateButton, .nowPlayingCard, .agentsHubButton, .agentsNewChatButton,
         .sidebarParts, .sidebarLocked, .sidebarPages, .sidebarSide, .dewAgentSetupPrompt:
      key = Self.key(id)
    }
    // A part of the sidebar is the one in the sidebar that shows: the workspace swipe keeps the neighbouring
    // workspaces' columns laid out beside it, out of sight but inside the window (their applets' box was ringed over the
    // page).
    let column: NSRect? = switch id {
    case .sidebarLocked, .sidebarPages, .sidebarSide: visibleFrame(.sidebarParts, in: window)
    default: nil
    }
    for entry in (views[key] ?? []).reversed() {
      guard let view = entry.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
      var rect = view.convert(view.bounds, to: nil)
      var scroll = view.enclosingScrollView
      // (Cut by each enclosing scroll view's clip view, nested ones too.)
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

private final class HintAnchorProbeView: NSView {
  var key = ""
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { HintAnchors.register(self, key: key) } else { HintAnchors.unregister(self, key: key) }
  }
}

private struct HintAnchorProbe: NSViewRepresentable {
  let key: String
  func makeNSView(context: Context) -> HintAnchorProbeView {
    let view = HintAnchorProbeView()
    view.key = key
    return view
  }
  func updateNSView(_ view: HintAnchorProbeView, context: Context) {
    guard view.key != key else { return }
    HintAnchors.unregister(view, key: view.key)
    view.key = key
    if view.window != nil { HintAnchors.register(view, key: key) }
  }
}

extension View {
  /// Tips can point at this control (`HintAnchors.visibleFrame`). `active` false: not tagged (a copy of the control that
  /// isn't the one to point at, a warm-up layout). The same view either way, with its tag on or off: as two branches
  /// the control changed identity when the tag came or went, and SwiftUI made it again. The workspace row is tagged only
  /// once it's open, so its view was torn down and made again, empty, the moment it opened (found 2026-11-17: the tour's
  /// "Hop between them" card pointed at an empty row).
  func hintAnchor(_ id: HintAnchorID, when active: Bool = true) -> some View {
    background(HintAnchorProbe(key: active ? HintAnchors.key(id) : HintAnchors.untagged).allowsHitTesting(false))
  }

  /// Tips can point at this one of several like controls: the ✓ of `item`'s row, the tile of the workspace `item`.
  func hintAnchor(_ id: HintAnchorID, of item: UUID) -> some View {
    background(HintAnchorProbe(key: HintAnchors.key(id, of: item)).allowsHitTesting(false))
  }
}
