import AppKit

/// Whether Dew may make itself the active app. `--no-activate` (scripts/dev-app.sh, an agent's dev instance) and
/// background test runs (`--e2e-background`) never do, so the user's front app and keyboard focus stay where they are;
/// windows still open, behind it. Clicking one activates the app as macOS always does.
enum AppActivation {
  static let suppressed = E2EBackground.enabled || ProcessInfo.processInfo.arguments.contains("--no-activate")

  @MainActor static func activate(ignoringOtherApps: Bool = false) {
    guard !suppressed else { return }
    if ignoringOtherApps { NSApp.activate(ignoringOtherApps: true) } else { NSApp.activate() }
  }
}
