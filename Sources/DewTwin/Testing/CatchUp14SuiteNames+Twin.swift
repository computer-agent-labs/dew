import AppKit
import DewCore

// Today's names that main's catch-up-14 suites read from today's SwiftUI files. The harness only.

/// WebKitRoutingE2ETests reads the bar's toast id and title (`ProtectedVideoBarOverlay`): the twin's is
/// `TwinProtectedVideoBar`, with today's statics.
typealias ProtectedVideoBarOverlay = TwinProtectedVideoBar

/// UIMiniWindowPromptTests counts the views that take a page question's keys in the mini-window (today's
/// `ContentKeyMonitor.MonitorView`, in the card SwiftUI put in the window): in the twin the card itself takes them
/// (`TwinPromptCard`).
enum ContentKeyMonitor {
  typealias MonitorView = TwinPromptCard
}

/// The side card's own hosting view (SideCardHost.swift's `SideCardHostView`, main 93a7b3f2e): the twin's side card
/// doesn't slide this way yet (its own port, pending), so no window holds one and its suites find none.
final class SideCardHostView: NSView {
  enum Phase: Equatable { case hidden, entering, shown, leaving }
  var phase: Phase = .hidden
  var shownTranslation: CGFloat { 0 }
}

/// UIHintsTests.swift waits for the twin's Tips (Config/twin-waiting.txt): its suite adds nothing here, and its tests
/// count as not done.
extension UISuites {
  func addHintsTests(_ s: E2ESuite) {}
}
