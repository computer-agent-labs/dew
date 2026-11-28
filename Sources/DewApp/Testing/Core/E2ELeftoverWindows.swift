#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// After every test the runner closes the browser windows it left open beyond those there when it started (at least one
/// stays), and says which test left them. Tests find "the main window" as the active one: a window a test left behind
/// (an agent's session window, say) became the active one later, and every test after it ran in the wrong window (a
/// full ui run of 2026-11-19 failed ~100 tests that way, and ran out of time).
@MainActor
enum E2ELeftoverWindows {
  private static var windows: BrowserWindows? { (NSApp.delegate as? AppDelegate)?.services?.windows }

  /// A window's state as a test starts, held weakly: the runner keeps these through the test, and a test that switches
  /// accounts checks that nothing keeps the last data's windows alive (`AppDelegate.switchAccountData`).
  struct Window {
    weak var app: AppState?
  }

  /// The main window's sidebar as a test starts: whether it shows, and whether it floats.
  struct Sidebar {
    weak var window: AppState?
    let shown: Bool
    let floating: Bool
  }

  /// The main window, whether its sidebar shows, and whether it floats, as a test starts.
  static func sidebar() -> Sidebar? {
    (NSApp.delegate as? AppDelegate)?.appState.map { Sidebar(window: $0, shown: $0.layout.showLeftPanel, floating: $0.layout.leftPanelFloatingEnabled) }
  }

  /// The main window's sidebar as the test found it, put back: a test that turned floating on or off and left it so
  /// (a floating sidebar hides once the pointer leaves it: every later test making a workspace met a hidden sidebar, and
  /// timed out on "rows laid out"), or left it hidden when it showed (a split run's foreground part, 2026-11-20: 8 trouble
  /// and 6 lag tests, which pass in a whole run, where a test between put it back). Says which test (the lines; none when
  /// nothing was left).
  static func restoreSidebar(after test: String, before: Sidebar?) -> [String] {
    guard let before, let window = before.window, !window.isClosed else { return [] }
    let layout = window.layout
    var lines: [String] = []
    if layout.leftPanelFloatingEnabled != before.floating {
      lines.append("the floating sidebar was left \(layout.leftPanelFloatingEnabled ? "on" : "off") after \(test); put back \(before.floating ? "on" : "off")")
    }
    if before.shown, !layout.showLeftPanel { lines.append("the sidebar was left hidden after \(test); shown again") }
    guard !lines.isEmpty else { return [] }
    window.setLeftPanel(showing: before.shown || layout.showLeftPanel, floating: before.floating)
    for line in lines { e2eLog.notice("⚠︎ \(line, privacy: .public)") }
    return lines
  }

  /// The browser windows open now.
  static func open() -> [AppState] { windows?.open.filter { !$0.isClosed } ?? [] }

  /// The browser windows open as a test starts.
  static func openAtStart() -> [Window] { open().map(Window.init) }

  /// Closes the windows opened since `before` (newest first) until no more are open than then, or one. Returns the lines
  /// logged (none when nothing was left).
  static func closeLeftovers(after test: String, before: [Window], outputDirectory: URL) async -> [String] {
    guard let windows else { return [] }
    let now = open()
    let keep = max(1, before.count)
    guard now.count > keep else { return [] }
    let extra = now.filter { app in !before.contains { $0.app === app } }.suffix(now.count - keep)
    guard !extra.isEmpty else { return [] }
    for app in extra.reversed() { windows.close(app) }
    let deadline = Date().addingTimeInterval(3)
    while extra.contains(where: { !$0.isClosed }), Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
    let stuck = extra.filter { !$0.isClosed }.count
    let n = extra.count
    let line = "browser window\(n == 1 ? "" : "s") left open after \(test): \(n) (\(now.count) open, \(before.count) at its start); "
      + (stuck == 0 ? "closed" : "\(stuck) still open after closing")
    e2eLog.notice("⚠︎ \(line, privacy: .public)")
    append(line, to: outputDirectory)
    return [line]
  }

  // MARK: Popovers

  /// Dew's transient windows: a DewPopover's bubble and the shadow window beside it (DewCore's own classes).
  private static let transientClasses: Set<String> = ["DewPopoverWindow", "DewBubbleShadowWindow"]
  private static func transientWindows() -> [NSWindow] {
    NSApp.windows.filter { $0.isVisible && transientClasses.contains(String(describing: type(of: $0))) }
  }

  /// The transient windows up as a test starts.
  static func transients() -> Set<ObjectIdentifier> { Set(transientWindows().map(ObjectIdentifier.init)) }

  /// Closes the popovers a test opened and left up after its cleanups (a test that failed with its menu open): left,
  /// the next test met a popover over the window, and its hovers and clicks went wrong too. Each closes the way Esc
  /// closes it (its own close, with its shadow); one that doesn't (an application-defined one) is ordered out. Returns
  /// the lines logged, saying which test left them (none when nothing was left).
  static func closeTransients(after test: String, before: Set<ObjectIdentifier>, outputDirectory: URL) async -> [String] {
    let left = transientWindows().filter { !before.contains(ObjectIdentifier($0)) }
    guard !left.isEmpty else { return [] }
    for w in left where String(describing: type(of: w)) == "DewPopoverWindow" { w.cancelOperation(nil) }
    let deadline = Date().addingTimeInterval(1)
    while left.contains(where: { $0.isVisible && $0.alphaValue > 0 }), Date() < deadline {
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    let forced = left.filter { $0.isVisible && $0.alphaValue > 0 }
    for w in forced { w.orderOut(nil) }
    let kinds = left.map { String(describing: type(of: $0)) }.sorted().joined(separator: ", ")
    let line = "popover window\(left.count == 1 ? "" : "s") left open after \(test): \(kinds); "
      + (forced.isEmpty ? "closed" : "closed, \(forced.count) ordered out")
    e2eLog.notice("⚠︎ \(line, privacy: .public)")
    append(line, to: outputDirectory)
    return [line]
  }

  private static func append(_ line: String, to outputDirectory: URL) {
    let file = outputDirectory.appendingPathComponent("left-windows.txt")
    let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
    if let handle = try? FileHandle(forWritingTo: file) {
      handle.seekToEndOfFile()
      handle.write(Data(text.utf8))
      try? handle.close()
    } else {
      try? text.write(to: file, atomically: true, encoding: .utf8)
    }
  }
}
