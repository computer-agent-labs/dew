import AppKit
import SwiftUI

/// Where SwiftUI controls are on screen, so E2E tests can click them with real posted events.
///
/// Views tag themselves with `.e2eFrame("id")`. Only under `--e2e` does that install a background `NSView` (it takes
/// no clicks and doesn't affect layout); the view's window frame is read when a test asks. Several live views may
/// carry one id (e.g. a row rendered twice during an animation): the one in the requested window, on screen, wins.
///
/// In DewCore so the views that live here (Preferences, the link pill, …) can be tagged too. The accessibility tree
/// is no substitute: SwiftUI builds its accessibility elements for assistive clients only, and a walk of the window's
/// accessibility children finds none of the identifiers.
@MainActor
public enum E2EViewFrames {
  /// `--e2e-frames=off` (perf runs: `UIShellPerfTests`) leaves the probes out, so the measured shell has only the views a
  /// real launch has; tests that click tagged controls can't run then.
  public static let enabled = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("--e2e") }
    && !ProcessInfo.processInfo.arguments.contains("--e2e-frames=off")

  private final class Weak { weak var view: NSView?; init(_ view: NSView) { self.view = view } }
  private static var views: [String: [Weak]] = [:]

  /// A read-only preview's container (the workspace swipe's neighbours): nothing tagged inside it is recorded, so a
  /// test always finds the real control.
  public static let previewIdentifier = "e2e.preview"

  fileprivate static func register(_ view: NSView, id: String) {
    var ancestor = view.superview
    while let a = ancestor {
      if a.identifier?.rawValue == previewIdentifier { return }
      ancestor = a.superview
    }
    var list = views[id, default: []].filter { $0.view != nil && $0.view !== view }
    list.append(Weak(view))
    views[id] = list
  }

  fileprivate static func unregister(_ view: NSView, id: String) {
    views[id] = views[id]?.filter { $0.view != nil && $0.view !== view }
  }

  /// Frame of the tagged view in `window` coordinates; nil when it isn't in that window, hidden or zero-sized, or past
  /// the window's left edge (a hidden sidebar stays mounted there) unless `pastLeftEdge`. Above or below the window
  /// counts: a control scrolled out of its list is scrolled back into sight from there.
  public static func frame(_ id: String, in window: NSWindow, pastLeftEdge: Bool = false) -> NSRect? {
    for entry in (views[id] ?? []).reversed() {
      guard let view = entry.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
      let rect = view.convert(view.bounds, to: nil)
      if rect.width > 0, rect.height > 0, pastLeftEdge || rect.maxX > 0 { return rect }
    }
    return nil
  }

  /// The part of the tagged view inside the visible part of its scroll view (and of the window), in `window`
  /// coordinates; nil when none of it is visible. Use it before clicking a control inside a scroll view. (Computed from
  /// the clip view: `visibleRect` of a view SwiftUI hosts in a scroll view reported the whole list.)
  public static func visibleFrame(_ id: String, in window: NSWindow) -> NSRect? {
    for entry in (views[id] ?? []).reversed() {
      guard let view = entry.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { continue }
      var rect = view.convert(view.bounds, to: nil)
      var scroll = view.enclosingScrollView
      while let clip = scroll?.contentView {
        rect = rect.intersection(clip.convert(clip.bounds, to: nil))
        scroll = scroll?.enclosingScrollView
      }
      if let content = window.contentView { rect = rect.intersection(content.convert(content.bounds, to: nil)) }
      if !rect.isNull, rect.width > 0, rect.height > 0 { return rect }
    }
    return nil
  }

  /// Window frame of the visible part of the scroll view the tagged view is in (nil when it isn't in one): where a
  /// test turns the wheel to bring the view into sight.
  public static func scrollViewport(_ id: String, in window: NSWindow) -> NSRect? {
    for entry in (views[id] ?? []).reversed() {
      guard let view = entry.view, view.window === window, let clip = view.enclosingScrollView?.contentView else { continue }
      return clip.convert(clip.bounds, to: nil)
    }
    return nil
  }

  /// Ids currently tagged in `window` with the given prefix (diagnostics).
  public static func ids(prefix: String, in window: NSWindow) -> [String] {
    views.keys.filter { $0.hasPrefix(prefix) && frame($0, in: window) != nil }.sorted()
  }
}

private final class E2EFrameProbeView: NSView {
  var id = ""
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { E2EViewFrames.register(self, id: id) } else { E2EViewFrames.unregister(self, id: id) }
  }
}

private struct E2EFrameProbe: NSViewRepresentable {
  let id: String
  @Environment(\.e2eFramesHidden) private var hidden
  func makeNSView(context: Context) -> E2EFrameProbeView {
    let view = E2EFrameProbeView()
    view.id = id
    view.isHidden = hidden
    return view
  }
  func updateNSView(_ view: E2EFrameProbeView, context: Context) {
    if view.isHidden != hidden { view.isHidden = hidden }
    guard view.id != id else { return }
    E2EViewFrames.unregister(view, id: view.id)
    view.id = id
    if view.window != nil { E2EViewFrames.register(view, id: id) }
  }
}

private struct E2EFramesHiddenKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// The views under it are kept but not shown (the closed command bar's card, `CommandModalLayer`): their tagged
  /// frames read as hidden (`E2EViewFrames.frame` finds none), as if they weren't there.
  public var e2eFramesHidden: Bool {
    get { self[E2EFramesHiddenKey.self] }
    set { self[E2EFramesHiddenKey.self] = newValue }
  }
}

extension View {
  /// E2E only (`--e2e`): records where this view is, under `id` (`E2EViewFrames.frame(_:in:)`). No-op otherwise.
  @ViewBuilder
  public func e2eFrame(_ id: String) -> some View {
    if E2EViewFrames.enabled {
      background(E2EFrameProbe(id: id).allowsHitTesting(false))
    } else {
      self
    }
  }
}
