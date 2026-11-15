import AppKit
import SwiftUI

// SwiftUI's `.e2eFrame(_:)` tag over the AppKit registry (E2EViewFrames.swift): kept apart so the AppKit twin
// shares the registry without SwiftUI.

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
