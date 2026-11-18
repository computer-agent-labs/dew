import AppKit
import DewCore
import SwiftUI

/// Pages dropped into a closed folder or divider: the dragged preview
/// shrinks into the row's icon (`DragPreviewPanel.gulp`), then the icon gives one small bounce, the row glows once in the
/// accent and its count ticks up. Under half a second; with animations off or Reduce Motion, only the count changes.
struct FolderDropIn: Equatable {
  /// The closed folder's or divider's row.
  let itemID: UUID
  /// Its count before the drop: what the row shows until the page has gone in.
  let countBefore: Int

  /// The preview's way into the icon.
  static let gulpDuration: TimeInterval = 0.26
  /// How far through the gulp the page is in (most of the way, shrunk to a third and fading): the bounce, the glow and
  /// the count start then.
  static let landsAt = 0.85

  /// The count a closed row shows: the one before the drop while its page is on its way in.
  @MainActor
  static func shownCount(_ count: Int, of id: UUID, _ app: AppState) -> Int {
    guard let dropIn = app.sidebar.dropIn, dropIn.itemID == id else { return count }
    return min(count, dropIn.countBefore)
  }

  /// Bumped for a row each time a page lands in it: the trigger of its bounce and glow (never reset, so a row whose
  /// value is unchanged doesn't play again).
  @MainActor
  static func landings(of id: UUID, _ app: AppState) -> Int { app.sidebar.dropInLandings[id] ?? 0 }

  /// E2E only: when each step happened (`CACurrentMediaTime`), for the drop-in's clip.
  @MainActor static var trace: [(step: String, at: Double)] = []
  @MainActor static func mark(_ step: String) {
    if UIAnchors.underE2E { trace.append((step, CACurrentMediaTime())) }
  }

  /// Moving things play it: the app's animations on (the preference the sidebar's rows read, `SidebarRowSupport`), Reduce
  /// Motion off.
  @MainActor
  static func plays(_ app: AppState) -> Bool {
    app.preferences.enableAnimations && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }
}

extension View {
  /// The icon's one small bounce as a page lands in its closed folder or divider (the mock's 1 → 1.22 → 0.94 → 1). A
  /// list cell that goes on to show another row starts over (`item`), rather than playing as its count of landings
  /// changes.
  func dropInBounce(_ trigger: Int, item: UUID) -> some View {
    keyframeAnimator(initialValue: 1.0, trigger: trigger) { content, scale in
      content.scaleEffect(scale)
    } keyframes: { _ in
      KeyframeTrack {
        CubicKeyframe(1.22, duration: Motion.duration(0.11))
        CubicKeyframe(0.94, duration: Motion.duration(0.11))
        CubicKeyframe(1.0, duration: Motion.duration(0.10))
      }
    }
    .id(item)
  }

  /// The row's one soft accent glow as a page lands (a bit of C's glow on A, 2026-11-09): in fast, out slowly.
  func dropInGlow(_ trigger: Int, item: UUID, color: Color, cornerRadius: CGFloat) -> some View {
    background {
      Color.clear.keyframeAnimator(initialValue: 0.0, trigger: trigger) { content, glow in
        content.background {
          RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(color.opacity(0.2 * glow))
            .shadow(color: color.opacity(0.35 * glow), radius: 5)
        }
      } keyframes: { _ in
        KeyframeTrack {
          CubicKeyframe(1.0, duration: Motion.duration(0.13))
          CubicKeyframe(0.0, duration: Motion.duration(0.42))
        }
      }
      .id(item)
      .allowsHitTesting(false)
    }
  }

  /// Where a closed folder's or divider's icon is on screen (`FolderIconAnchors`), for the drop-in to go into.
  func folderIconAnchor(_ id: UUID) -> some View {
    background(FolderIconAnchorProbe(id: id).allowsHitTesting(false))
  }
}

/// The folder and divider icons on screen, by their item's id (a pinned copy of a row registers too: the one in view
/// wins).
@MainActor
enum FolderIconAnchors {
  private final class Box { weak var view: NSView?; init(_ view: NSView) { self.view = view } }
  private static var views: [UUID: [Box]] = [:]

  static func register(_ view: NSView, id: UUID) {
    var list = (views[id] ?? []).filter { $0.view != nil && $0.view !== view }
    list.append(Box(view))
    views[id] = list
  }

  static func unregister(_ view: NSView, id: UUID) {
    views[id] = (views[id] ?? []).filter { $0.view != nil && $0.view !== view }
    if views[id]?.isEmpty == true { views[id] = nil }
  }

  /// The icon's centre on screen, in `window`; nil when it isn't shown there.
  static func screenCenter(of id: UUID, in window: NSWindow) -> CGPoint? {
    for box in (views[id] ?? []).reversed() {
      guard let view = box.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
      let rect = view.convert(view.bounds, to: nil)
      if let clip = view.enclosingScrollView?.contentView, !clip.convert(clip.bounds, to: nil).intersects(rect) { continue }
      let screen = window.convertToScreen(rect)
      return CGPoint(x: screen.midX, y: screen.midY)
    }
    return nil
  }
}

private final class FolderIconAnchorView: NSView {
  var id: UUID?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let id else { return }
    if window != nil { FolderIconAnchors.register(self, id: id) } else { FolderIconAnchors.unregister(self, id: id) }
  }
}

private struct FolderIconAnchorProbe: NSViewRepresentable {
  let id: UUID
  func makeNSView(context: Context) -> FolderIconAnchorView {
    let view = FolderIconAnchorView()
    view.id = id
    return view
  }
  func updateNSView(_ view: FolderIconAnchorView, context: Context) {
    guard view.id != id else { return }
    if let old = view.id { FolderIconAnchors.unregister(view, id: old) }
    view.id = id
    if view.window != nil { FolderIconAnchors.register(view, id: id) }
  }
}
