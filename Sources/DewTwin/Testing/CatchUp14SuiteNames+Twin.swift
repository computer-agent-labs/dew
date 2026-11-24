import AppKit
import DewCore

// Today's names that main's catch-up-14 suites read from today's SwiftUI files. The harness only.

/// WebKitRoutingE2ETests reads the bar's toast id and title (`ProtectedVideoBarOverlay`): the twin's is
/// `TwinProtectedVideoBar`, with today's statics.
typealias ProtectedVideoBarOverlay = TwinProtectedVideoBar

/// The Dew Agent list's example prompts (DewAgentChatPanel.swift's `AgentPanelListView.examples`, main d232ae139): the twin's
/// panel list is part of the Agents hub's port (pending); its suite reads the words.
enum AgentPanelListView {
  static let examples = ["Summarize this page", "Find the pricing", "Explain the highlight"]
}

/// UIMiniWindowPromptTests counts the views that take a page question's keys in the mini-window (today's
/// `ContentKeyMonitor.MonitorView`, in the card SwiftUI put in the window): in the twin the card itself takes them
/// (`TwinPromptCard`).
enum ContentKeyMonitor {
  typealias MonitorView = TwinPromptCard
}

/// UIRightPanelClipTests.swift (rewritten for the side card's slide, main 6307a35f1) waits for that port
/// (Config/twin-waiting.txt): its suite adds nothing here, and its tests count as not done.
extension UISuites {
  func addRightPanelClipTests(_ s: E2ESuite) {}
}
