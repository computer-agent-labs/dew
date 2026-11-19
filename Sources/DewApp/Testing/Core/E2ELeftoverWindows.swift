import AppKit
import DewCore

/// After every test the runner closes the browser windows it left open beyond those there when it started (at least one
/// stays), and says which test left them. Tests find "the main window" as the active one: a window a test left behind
/// (an agent's session window, say) became the active one later, and every test after it ran in the wrong window (a
/// full ui run of 2026-11-19 failed ~100 tests that way, and ran out of time).
@MainActor
enum E2ELeftoverWindows {
  private static var windows: BrowserWindows? { (NSApp.delegate as? AppDelegate)?.services?.windows }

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
