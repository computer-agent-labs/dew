import AppKit
import DewCore
import SwiftUI

// HintAnchors.swift's SwiftUI side: today's views tag themselves for Tips with these modifiers.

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
