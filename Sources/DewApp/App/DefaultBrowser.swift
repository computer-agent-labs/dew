import AppKit
import DewCore

/// Whether Dew handles http(s) links, and asking macOS to make it so.
@MainActor
enum DefaultBrowser {
  static func systemDefaultBrowser() -> URL? {
    NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!)
  }

  /// By bundle identifier, not by executable name.
  static var isDew: Bool {
    systemDefaultBrowser().flatMap { Bundle(url: $0)?.bundleIdentifier } == Bundle.main.bundleIdentifier
  }

  /// Link routers that can hand links to Dew (matched by executable name).
  static let browserPrompters = ["OpenIn", "Choosy", "Browserosaurus", "Bumpr", "Switchbar", "Finicky", "Browserism", "Browser Ninja",
                                 "BrowserFairy", "Overbrowsered", "Velja", "Redirector", "OLW", "OpenWith"]

  static var status: DefaultBrowserStatus {
    if isDew { return .dew }
    let executable = systemDefaultBrowser().flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleExecutable"] as? String }
    return executable.map(browserPrompters.contains) == true ? .linkRouter : .other
  }

  /// Asks macOS to make Dew the http(s) handler (the system shows its confirmation), then waits up to `timeout`
  /// for the change like the old flow. Returns whether Dew is the default browser.
  static func makeDewDefault(timeout: TimeInterval = 6) async -> Bool {
    if isDew { return true }
    for scheme in ["http", "https"] {
      try? await NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
    }
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if isDew { return true }
      try? await Task.sleep(nanoseconds: 200_000_000)
    }
    return isDew
  }
}
