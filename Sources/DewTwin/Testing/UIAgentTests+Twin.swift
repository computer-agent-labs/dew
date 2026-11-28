#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The menu bar's agents panel in a window of its own beside `window` (UIAgentTests+SwiftUI.swift's
  /// `agentsPanelWindow`, which hosts today's `AgentsPanel`; test launches have no menu bar item: the menu bar is the
  /// Mac's screen): the twin's `TwinAgentsPanel` at its own size, at the window's top.
  @MainActor func agentsPanelWindow(near window: NSWindow) -> (TwinAgentsPanel, NSWindow) {
    let host = TwinAgentsPanel()
    let size = host.fittingSize
    let panel = NSWindow(contentRect: NSRect(x: window.frame.minX + 40, y: window.frame.maxY - size.height - 80, width: 320, height: max(size.height, 140)),
                         styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
    panel.titlebarAppearsTransparent = true
    panel.isReleasedWhenClosed = false
    let root = AgentsPanelRoot()
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    host.frame = CGRect(origin: .zero, size: size)
    root.addSubview(host)
    panel.contentView = root
    panel.orderFront(nil)
    return (host, panel)
  }

  private final class AgentsPanelRoot: NSView {
    override var isFlipped: Bool { true }
  }
}
