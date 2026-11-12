import AppKit
import SwiftUI

// SwiftUI's `.e2eFrame(_:)` tag over the AppKit registry (E2EViewFrames.swift): kept apart so the AppKit twin
// shares the registry without SwiftUI.

private struct E2EFrameProbe: NSViewRepresentable {
  let id: String
  func makeNSView(context: Context) -> E2EFrameProbeView {
    let view = E2EFrameProbeView()
    view.id = id
    return view
  }
  func updateNSView(_ view: E2EFrameProbeView, context: Context) {
    guard view.id != id else { return }
    E2EViewFrames.unregister(view, id: view.id)
    view.id = id
    if view.window != nil { E2EViewFrames.register(view, id: id) }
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
