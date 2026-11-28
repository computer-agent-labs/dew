#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// The agent suite's SwiftUI host (UIAgentTests.swift's `agentsPanelWindow`): in a file of its own, so the rest of the
// suite builds in the AppKit twin, which hosts its own agents panel under the same name (UIAgentTests+Twin.swift).
extension UISuites {
  /// The menu bar's agents panel in a window of its own beside `window` (test launches have no menu bar item: the menu
  /// bar is the Mac's screen).
  @MainActor func agentsPanelWindow(near window: NSWindow) -> (NSHostingView<AgentsPanel>, NSWindow) {
    let host = NSHostingView(rootView: AgentsPanel())
    let size = host.fittingSize
    let panel = NSWindow(contentRect: NSRect(x: window.frame.minX + 40, y: window.frame.maxY - size.height - 80, width: 320, height: max(size.height, 140)),
                         styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    panel.titlebarAppearsTransparent = true
    panel.isReleasedWhenClosed = false
    panel.contentView = host
    panel.orderFront(nil)
    return (host, panel)
  }
}
