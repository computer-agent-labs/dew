#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Input that reaches Dew while it launches, for `UILaunchAfterShowTests` (a launch's steps that
/// wait for the window's first frame, `LaunchAfterShow`). Each needs its switch; without one this does nothing.
///
///   --e2e-launch-new-tab        ⌘T, queued as the window first shows (before the run loop's first pass)
///   --e2e-launch-type=<text>    then this text, key by key, queued with it
///   --e2e-launch-url=<url>      a link from another app as the launch starts (before there is a window: a pending URL)
///   --e2e-launch-dew-open=<url> `dew open <url>` started as the launch starts, before the `dew` socket listens
/// A URL starting with "/" is a fixture's (`--fixtures-url` + it).
@MainActor
enum E2ELaunchInputs {
  struct Keys {
    var newTab: Bool
    var text: String
    /// The window they were posted to.
    var windowNumber: Int
    /// Whether the later steps had run when they were posted (they had not, unless the kill switch is on).
    var afterShowHadRun: Bool
  }

  /// The keys posted at launch, if any.
  private(set) static var keys: Keys?
  /// Each key-down from then on, as it was dispatched: its window, the window's first responder, whether the later steps
  /// had run by then (nothing orders the two: a key queued at `didFinishLaunching` can be dispatched before the run loop's
  /// first wait, when they run, so this may be false; the tests only log it).
  private(set) static var keyDowns: [(characters: String, windowNumber: Int, firstResponder: String, afterShowHadRun: Bool)] = []
  private static var keyMonitor: Any?
  /// The web page in front as the launch shows its window (a restored one), if it was one.
  private(set) static var launchedOnWebPage: UUID?
  /// The top bar's extensions as the window first showed (`didFinishLaunching`, the turn it's shown in): their places
  /// (the pins in the row and the puzzle), the pins, and whether the engine had listed the extensions by then.
  private(set) static var extensionsAtShow: (places: Int, pins: [String], listed: Bool)?
  /// The link from another app at launch.
  private(set) static var url: URL?
  /// `dew open` at launch: its arguments, exit status once it's done, and what it said.
  private(set) static var dewOpen: (url: URL, status: Int32?, stderr: String)?

  /// A switch's URL; one starting with "/" is a fixture's, on `--fixtures-url`.
  static func switchURL(_ switchName: String, _ options: LaunchOptions) -> URL? {
    guard let value = options.passthroughSwitches[switchName].flatMap({ $0 }), !value.isEmpty else { return nil }
    guard value.hasPrefix("/") else { return URL(string: value) }
    guard let base = options.fixturesURL?.absoluteString else { return nil }
    return URL(string: base.hasSuffix("/") ? base + value.dropFirst() : base + value)
  }

  /// At `willFinishLaunching` (no window yet): the link from another app and `dew open`.
  static func atWillFinishLaunching(options: LaunchOptions, appDelegate: AppDelegate) {
    if let url = switchURL("e2e-launch-url", options) {
      self.url = url
      appDelegate.open(url)   // as `handleGetURL` does: no window yet, so it waits in `pendingURLs`
    }
    if let url = switchURL("e2e-launch-dew-open", options) {
      dewOpen = (url, nil, "")
      let tool = DewInstaller.tool(inApp: Bundle.main.bundleURL)
      let profile = options.resolvedUserDataDirectory.path
      Task { @MainActor in
        let run = await UISuites.runDew(tool, ["--profile", profile, "--json", "open", url.absoluteString, "--wait", "--timeout", "30"],
                                        in: FileManager.default.temporaryDirectory)
        dewOpen = (url, run.status, run.stderr)
      }
    }
  }

  /// At `didFinishLaunching`, after the delegate's (the window is shown): the keys, queued at the end of the app's event
  /// queue, as keys typed while it launched would be.
  static func atDidFinishLaunching(options: LaunchOptions, appDelegate: AppDelegate) {
    if let tab = appDelegate.appState?.displayedPrimaryTab, !tab.isNewPage, !tab.isNativePage { launchedOnWebPage = tab.id }
    if let app = appDelegate.appState, let extensions = app.extensions, let workspace = app.currentWorkspace {
      let layout = extensions.pillLayout(in: workspace.id)
      extensionsAtShow = (layout.places, layout.inline, extensions.model.isInstalledListCurrent)
    }
    let flags = options.passthroughSwitches
    let newTab = flags.keys.contains("e2e-launch-new-tab")
    let text = flags["e2e-launch-type"].flatMap { $0 } ?? ""
    guard newTab || !text.isEmpty, let window = appDelegate.mainWindowController?.window else { return }
    keys = Keys(newTab: newTab, text: text, windowNumber: window.windowNumber, afterShowHadRun: LaunchAfterShow.last.ranAt != nil)
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
      nonisolated(unsafe) let event = event
      MainActor.assumeIsolated {
        let target = event.window ?? NSApp.keyWindow
        keyDowns.append((event.charactersIgnoringModifiers ?? "", event.windowNumber,
                         target?.firstResponder.map { String(describing: type(of: $0)) } ?? "none",
                         LaunchAfterShow.last.ranAt != nil))
      }
      return event
    }
    func post(_ key: WindowInput.Key, _ modifiers: NSEvent.ModifierFlags = []) {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        if let event = WindowInput.keyEvent(type, key: key, modifiers: modifiers, in: window) { NSApp.postEvent(event, atStart: false) }
      }
    }
    if newTab, let t = WindowInput.Key.character("t") { post(t, .command) }
    for c in text { if let key = WindowInput.Key.character(c) { post(key) } }
  }
}
