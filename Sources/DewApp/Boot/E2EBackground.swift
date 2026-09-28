import Foundation

/// `--e2e-background`: automated runs while someone uses the Mac. The app never activates itself or shows windows on
/// every Space (the dev app is bound to its own desktop, `scripts/e2e-space.sh`), and tests that would put a window
/// on the user's desktop (video Picture-in-Picture joins all Spaces) or switch Spaces (HTML fullscreen) are reported as
/// ENV instead of run. Posted input stays app-local (`NSApp.postEvent`), so it never reaches other apps.
enum E2EBackground {
  static let enabled = ProcessInfo.processInfo.arguments.contains("--e2e-background")

  /// Why a test is not run in background mode (nil = run it).
  static func skipReason(testName: String) -> String? {
    guard enabled else { return nil }
    let n = testName.lowercased()
    if n.contains("picture-in-picture") || n.contains(" pip") || n.contains("pip:") || n.contains("meet-like") {
      return "background mode (--e2e-background): Picture-in-Picture windows appear on every desktop"
    }
    if n.contains("fullscreen") || n.contains("full screen") {
      return "background mode (--e2e-background): fullscreen switches Spaces"
    }
    return nil
  }
}
