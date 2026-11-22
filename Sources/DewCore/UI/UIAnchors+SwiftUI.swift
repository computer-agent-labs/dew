import AppKit
import SwiftUI

// SwiftUI's `.uiAnchor(_:)` and `.e2eFrame(_:)` tags over the AppKit registry (UIAnchors.swift): kept apart so the AppKit
// twin shares the registry without SwiftUI.

private struct UIAnchorProbe: NSViewRepresentable {
  let id: String
  @Environment(\.e2eFramesHidden) private var hidden
  func makeNSView(context: Context) -> UIAnchorProbeView {
    let view = UIAnchorProbeView()
    view.id = id
    view.isHidden = hidden
    return view
  }
  func updateNSView(_ view: UIAnchorProbeView, context: Context) {
    if view.isHidden != hidden { view.isHidden = hidden }
    guard view.id != id else { return }
    UIAnchors.unregister(view, id: view.id)
    view.id = id
    if view.window != nil { UIAnchors.register(view, id: id) }
  }
}

private struct E2EFramesHiddenKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  /// The views under it are kept but not shown (the closed command bar's card, `CommandModalLayer`): their anchors
  /// read as hidden (`UIAnchors.frame` finds none), as if they weren't there.
  public var e2eFramesHidden: Bool {
    get { self[E2EFramesHiddenKey.self] }
    set { self[E2EFramesHiddenKey.self] = newValue }
  }
}

extension View {
  /// An anchor Help's guides may point at (described in `UIAnchors.catalogue`): records where this view is, under `id`
  /// (`UIAnchors.frame(_:in:)`), in every build. A no-op with `--ui-anchors=off`. Keep these off views every row has:
  /// a page's row is found through the sidebar's table instead (`UIAnchors.resolvers`).
  @ViewBuilder
  public func uiAnchor(_ id: String) -> some View {
    if UIAnchors.enabled {
      background(UIAnchorProbe(id: id).allowsHitTesting(false))
    } else {
      self
    }
  }

  /// `uiAnchor` only while `shown` (a row's buttons: the row in front or under the pointer), so a long list doesn't carry
  /// a probe per row. The view keeps its identity either way: only the background's content comes and goes.
  public func uiAnchor(_ id: String, when shown: Bool) -> some View {
    background {
      if UIAnchors.enabled && shown { UIAnchorProbe(id: id).allowsHitTesting(false) }
    }
  }

  /// Several anchors on one view (`ids` may be empty): a built-in's button wherever "Your buttons" put it, and the "…"
  /// holding the folded ones (`ButtonLayout.BuiltIn.anchorID`), so a guide finds them there too.
  public func uiAnchors(_ ids: [String]) -> some View {
    background {
      if UIAnchors.enabled {
        ForEach(ids, id: \.self) { UIAnchorProbe(id: $0).allowsHitTesting(false) }
      }
    }
  }

  /// For E2E tests only (`--e2e`): records where this view is, under `id`, for tests to click it. A no-op in a normal
  /// launch, so tests can tag what they like at no cost; what guides point at uses `uiAnchor`. The view itself in a
  /// build without the harness (`TestLaunch`).
#if DEW_E2E || DEW_HARNESS_IN_RELEASE
  @ViewBuilder
  public func e2eFrame(_ id: String) -> some View {
    if UIAnchors.underE2E {
      background(UIAnchorProbe(id: id).allowsHitTesting(false))
    } else {
      self
    }
  }
#else
  @inlinable public func e2eFrame(_ id: String) -> Self { self }
#endif
}
