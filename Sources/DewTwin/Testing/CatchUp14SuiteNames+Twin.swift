#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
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
