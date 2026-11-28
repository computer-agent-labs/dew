#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import SwiftUI

// ScreenshotsAppearActiveSuite.swift's SwiftUI half: kept apart so the AppKit twin compiles the
// suite (ScreenshotsAppearActiveSuite+Twin.swift).

/// What SwiftUI hands a view as its `controlActiveState`.
private final class ActiveStateBox { var state: ControlActiveState? }
private struct ActiveStateReader: View {
  let box: ActiveStateBox
  @Environment(\.controlActiveState) private var state
  var body: some View {
    box.state = state
    return Color.clear.frame(width: 4, height: 4)
  }
}

extension SelfTestSuites {
  /// A 4 pt SwiftUI view under `e2eAppearsActive()` in `content`, reading the `controlActiveState` it's handed.
  @MainActor static func activeStateProbe(in content: NSView) -> ActiveStateProbe {
    let box = ActiveStateBox()
    let host = NSHostingView(rootView: ActiveStateReader(box: box).e2eAppearsActive())
    host.frame = NSRect(x: 0, y: 0, width: 4, height: 4)
    content.addSubview(host)
    host.layoutSubtreeIfNeeded()
    return ActiveStateProbe(isKey: { box.state == .key }, described: { String(describing: box.state) }, remove: { host.removeFromSuperview() })
  }
}
