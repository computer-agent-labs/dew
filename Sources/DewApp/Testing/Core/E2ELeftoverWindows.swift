import AppKit
import DewCore

/// After every test the runner closes the browser windows it left open beyond those there when it started (at least one
/// stays), and says which test left them. Tests find "the main window" as the active one: a window a test left behind
/// (an agent's session window, say) became the active one later, and every test after it ran in the wrong window (a
/// full ui run of 2026-11-19 failed ~100 tests that way, and ran out of time).
@MainActor
enum E2ELeftoverWindows {
  private static var windows: BrowserWindows? { (NSApp.delegate as? AppDelegate)?.services?.windows }

  /// The main window, whether its sidebar shows, and whether it floats, as a test starts.
  static func sidebar() -> (window: AppState, shown: Bool, floating: Bool)? {
    (NSApp.delegate as? AppDelegate)?.appState.map { ($0, $0.layout.showLeftPanel, $0.layout.leftPanelFloatingEnabled) }
  }

  /// The main window's sidebar as the test found it, put back: a test that turned floating on or off and left it so
  /// (a floating sidebar hides once the pointer leaves it: every later test making a workspace met a hidden sidebar, and
  /// timed out on "rows laid out"), or left it hidden when it showed (a split run's foreground part, 2026-11-20: 8 trouble
  /// and 6 lag tests, which pass in a whole run, where a test between put it back). Says which test (the lines; none when
  /// nothing was left).
  static func restoreSidebar(after test: String, before: (window: AppState, shown: Bool, floating: Bool)?) -> [String] {
    guard let before, !before.window.isClosed else { return [] }
    let layout = before.window.layout
    var lines: [String] = []
    if layout.leftPanelFloatingEnabled != before.floating {
      lines.append("the floating sidebar was left \(layout.leftPanelFloatingEnabled ? "on" : "off") after \(test); put back \(before.floating ? "on" : "off")")
    }
    if before.shown, !layout.showLeftPanel { lines.append("the sidebar was left hidden after \(test); shown again") }
    guard !lines.isEmpty else { return [] }
    before.window.setLeftPanel(showing: before.shown || layout.showLeftPanel, floating: before.floating)
    for line in lines { e2eLog.notice("⚠︎ \(line, privacy: .public)") }
    return lines
  }

  /// The browser windows open now.
  static func open() -> [AppState] { windows?.open.filter { !$0.isClosed } ?? [] }

  /// Closes the windows opened since `before` (newest first) until no more are open than then, or one. Returns the lines
  /// logged (none when nothing was left).
  static func closeLeftovers(after test: String, before: [AppState], outputDirectory: URL) async -> [String] {
    guard let windows else { return [] }
    let now = open()
    let keep = max(1, before.count)
    guard now.count > keep else { return [] }
    let extra = now.filter { app in !before.contains { $0 === app } }.suffix(now.count - keep)
    guard !extra.isEmpty else { return [] }
    for app in extra.reversed() { windows.close(app) }
    let deadline = Date().addingTimeInterval(3)
    while extra.contains(where: { !$0.isClosed }), Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
    let stuck = extra.filter { !$0.isClosed }.count
    let n = extra.count
    let line = "browser window\(n == 1 ? "" : "s") left open after \(test): \(n) (\(now.count) open, \(before.count) at its start); "
      + (stuck == 0 ? "closed" : "\(stuck) still open after closing")
    e2eLog.notice("⚠︎ \(line, privacy: .public)")
    let file = outputDirectory.appendingPathComponent("left-windows.txt")
    let text = "\(ISO8601DateFormatter().string(from: Date())) \(line)\n"
    if let handle = try? FileHandle(forWritingTo: file) {
      handle.seekToEndOfFile()
      handle.write(Data(text.utf8))
      try? handle.close()
    } else {
      try? text.write(to: file, atomically: true, encoding: .utf8)
    }
    return [line]
  }
}
