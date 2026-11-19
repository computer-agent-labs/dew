import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of PermissionGuide (PermissionGuide.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

extension PermissionGuide {
  /// The strip's view, put in the panel the first time it shows (so its dock spring plays then, not while it waits
  /// hidden for System Settings to come up).
  func content(of panel: NSPanel) -> NSView {
    if let view = panel.contentView as? NSHostingView<AnyView> { return view }
    // Over System Settings, while Dew isn't the active app: its tooltips show all the same.
    let root = PermissionGuideView(guide: self).environment(palette?()).dewToolTipLayer(.standalone)
    let hosting = NSHostingView(rootView: AnyView(root))
    // The guide sizes and places the panel (`place`, from the strip's intrinsic size); AppKit resizing the window to the
    // strip's min / max size kept its top edge, so a shorter strip hung off the window's bottom for a moment.
    hosting.sizingOptions = [.intrinsicContentSize]
    hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
    panel.contentView = hosting
    return hosting
  }
}
