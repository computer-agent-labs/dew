#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// Names that main's catch-up-14 suites read, on the app's types. The harness only.

/// WebKitRoutingE2ETests reads the bar's toast id and title (`ProtectedVideoBarOverlay`): the app's is
/// `ProtectedVideoBarHost`, which has them.
typealias ProtectedVideoBarOverlay = ProtectedVideoBarHost

/// UIMiniWindowPromptTests counts the views that take a page question's keys in the mini-window
/// (`ContentKeyMonitor.MonitorView`): the card itself takes them (`PromptCard`).
enum ContentKeyMonitor {
  typealias MonitorView = PromptCard
}
