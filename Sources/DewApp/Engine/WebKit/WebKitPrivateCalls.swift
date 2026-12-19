import Foundation

/// WebKit's private web view calls a WebKit page makes where public API has no way, each checked with `responds(to:)`
/// at its use, with a fallback when this macOS's WebKit hasn't it. The `webkit-gaps` E2E suite checks each on every macOS
/// Dew supports. (The UI delegate calls WebKit makes into Dew need no check: WebKit asks whether Dew answers them.)
enum WebKitPrivateCalls {
  static let viewSelectors = [
    // Print: a frame's own `window.print()` prints that frame (else the whole page).
    "_printOperationWithPrintInfo:forFrame:",
    // Find: every match highlighted, counted and placed (`_WKFindDelegate`); public `find` says only whether one is there.
    "_findString:options:maxCount:", "_setFindDelegate:", "_hideFindUI",
    // Mute: the whole page, media it adds later and its frames included.
    "_mediaMutedState", "_setPageMuted:",
    // In-use signs: the screen share's state, and its Stop (else every capture of the page stops).
    "_displayCaptureState", "_setDisplayCaptureState:completionHandler:", "_stopMediaCapture",
    // Task Manager: the page's processes, and End process (else SIGKILL on the page's process).
    "_webProcessIdentifier", "_gpuProcessIdentifier", "_networkProcessIdentifier", "_killWebContentProcessAndResetState",
    // Hover under the floating sidebar: only when WebKit has no tracking area on the web view to take out.
    "_setIgnoresMouseMoveEvents:",
  ]
}
