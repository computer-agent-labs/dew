import AppKit
#if canImport(Darwin)
import Darwin
#endif
import DewCore
import QuartzCore

/// What Core Animation's commits hold once the main window's command bar opens (⌘T).
///
/// - Under E2E (`--e2e`, not a perf run's `--e2e-frames=off`: `UIAnchors.underE2E`) or with `DEW_TWIN_COUNTS=1`
///   (`records`): the first commit after an opening is kept (`firstCommit`): the bar shown and laid out, the main card
///   showing the pane's page as the app has it (with its New Page: the backdrop, or in incognito the incognito New Page),
///   and nothing left for the root's or the sidebar's next pass. Off, nothing is installed or timed, and the E2E check
///   says it can't tell (`KeyboardTypingSuites+Twin`). Today's app ships ⌘T in one SwiftUI transaction; the twin must too
///   (`KeyboardTypingSuites`' ⌘T rounds check it, `commandBarFirstCommit(session:)`).
/// - With `DEW_TWIN_COUNTS=1`: for 400 ms after the opening, one stderr line per commit (the run loop's `beforeWaiting`
///   or `exit`, right after CA's own observer):
///   `twin.cmdbar.commit +<ms since the key> act=<bw|exit> bar=<shown 0/1> barLaidOut=<0/1> page=<live|old>
///   newPage=<0/1> incognitoNewPage=<0/1> rootNeedsLayout=<0/1> rowsPending=<0/1> needsDisplay=<0/1> wallpaper=<0/1> queue=<n>
///   wallMs=<since the last line> cpuMs=<main thread CPU since the last line> caughtUp=<ms|->`.
///   A bar-only commit followed by a page commit (`page=old` or `rootNeedsLayout=1`, then `page=live` with a large
///   `wallMs`) is cause A; both in the first, then a commit with `wallpaper` changed and `queue>0`, cause B.
///
/// The key is the opening's event when one is being handled (⌘T's key-down), else the moment it opened (a click).
@MainActor
enum TwinCommandBarCommits {
  struct FirstCommit {
    let session: UUID
    /// Since the key (or the opening), ms.
    let ms: Double
    let activity: String
    let bar: Bool
    let barLaidOut: Bool
    let pageLive: Bool
    /// New Page's backdrop (`TwinNewPage`) shown.
    let newPage: Bool
    /// The incognito New Page (`TwinIncognitoNewPage`) shown.
    let incognitoNewPage: Bool
    /// The window was incognito (its New Page is the incognito one, with no backdrop).
    let incognito: Bool
    let rootNeedsLayout: Bool
    let rowsPending: Bool
    /// The key's handler brought the whole window up to date (`TwinRootView.catchUpForCommandBar`), and in how long.
    let caughtUpMs: Double?

    /// The bar and the page it opened with went out together, with no pass of the window left behind.
    var isWhole: Bool { bar && barLaidOut && pageLive && !rootNeedsLayout && !rowsPending }

    /// The New Page this window shows went out with it: the backdrop in a regular window, the incognito New Page (and no
    /// backdrop) in an incognito one.
    var showsItsNewPage: Bool { incognito ? incognitoNewPage && !newPage : newPage && !incognitoNewPage }

    var summary: String {
      "+\(Int(ms.rounded())) ms act=\(activity) bar=\(bar) barLaidOut=\(barLaidOut) pageLive=\(pageLive) newPage=\(newPage)"
        + " incognitoNewPage=\(incognitoNewPage) incognito=\(incognito)"
        + " rootNeedsLayout=\(rootNeedsLayout) rowsPending=\(rowsPending) caughtUp=\(caughtUpMs.map { String(format: "%.1f ms", $0) } ?? "no")"
    }
  }

  /// Openings are recorded: under E2E but not a perf run (`UIAnchors.underE2E`: `--e2e-frames=off` turns it off, so perf
  /// runs pay no observer), or with `DEW_TWIN_COUNTS=1`. Read once.
  static let records = TwinCounts.isOn || UIAnchors.underE2E

  /// The last opening's first commit (only while `records`).
  private(set) static var firstCommit: FirstCommit?

  private static var session: UUID?
  private static weak var layer: TwinModalLayer?
  private static var keyTime: TimeInterval = 0
  private static var caughtUpMs: Double?
  private static var observer: CFRunLoopObserver?
  private static var logs = false
  private static var lastWall: TimeInterval = 0
  private static var lastCPU: UInt64 = 0

  /// The main window's command bar was shown for `session` (`TwinModalLayer.sync`).
  static func opened(session: UUID, layer: TwinModalLayer) {
    guard records else { return }
    stop()
    let now = ProcessInfo.processInfo.systemUptime
    let event = NSApp.currentEvent
    keyTime = event.flatMap { $0.type == .keyDown && now - $0.timestamp < 2 ? $0.timestamp : nil } ?? now
    self.session = session
    self.layer = layer
    caughtUpMs = nil
    logs = TwinCounts.isOn
    lastWall = keyTime
    lastCPU = mainThreadCPU()
    let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
    // Right after CA's commit observer (order 2,000,000), as `KeyboardMonitor.noteCommitPoint`.
    let made = CFRunLoopObserverCreateWithHandler(nil, activities, true, 2_000_001) { _, activity in
      MainActor.assumeIsolated { committed(activity) }
    }
    observer = made
    CFRunLoopAddObserver(CFRunLoopGetMain(), made, .commonModes)
  }

  /// The key's handler brought the window up to date for the opening (`TwinRootView.catchUpForCommandBar`).
  static func caughtUp(ms: Double) {
    guard session != nil else { return }
    caughtUpMs = ms
  }

  /// The calling thread's CPU time, ns: the main thread's (main actor only, from `opened` and the commit observer).
  /// Darwin's per-thread clock (`clock_gettime_nsec_np`, macOS 10.12+); 0 where there's none, so `cpuMs` reads 0.
  private static func mainThreadCPU() -> UInt64 {
    #if canImport(Darwin)
    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
    #else
    return 0
    #endif
  }

  private static func stop() {
    if let observer { CFRunLoopObserverInvalidate(observer) }
    observer = nil
    session = nil
  }

  private static func committed(_ activity: CFRunLoopActivity) {
    guard let session, let layer, let root = layer.superview as? TwinRootView else { return stop() }
    let now = ProcessInfo.processInfo.systemUptime
    let (bar, barLaidOut) = layer.commandBarCommitState
    let shell = root.commandBarCommitState
    let act = activity == .exit ? "exit" : "bw"
    let ms = (now - keyTime) * 1000
    if firstCommit?.session != session {
      firstCommit = FirstCommit(session: session, ms: ms, activity: act, bar: bar, barLaidOut: barLaidOut, pageLive: shell.pageLive,
                                newPage: shell.newPage, incognitoNewPage: shell.incognitoNewPage, incognito: shell.incognito,
                                rootNeedsLayout: shell.rootNeedsLayout, rowsPending: shell.rowsPending,
                                caughtUpMs: caughtUpMs)
    }
    guard logs else { return stop() }
    let cpu = mainThreadCPU()
    let flag = { (on: Bool) in on ? "1" : "0" }
    let line = "twin.cmdbar.commit +\(String(format: "%.1f", ms))ms act=\(act) bar=\(flag(bar)) barLaidOut=\(flag(barLaidOut))"
      + " page=\(shell.pageLive ? "live" : "old") newPage=\(flag(shell.newPage)) incognitoNewPage=\(flag(shell.incognitoNewPage))"
      + " rootNeedsLayout=\(flag(shell.rootNeedsLayout))"
      + " rowsPending=\(flag(shell.rowsPending)) needsDisplay=\(flag(layer.window?.viewsNeedDisplay == true))"
      + " wallpaper=\(flag(root.app.palette.showsWallpaper)) queue=\(TwinUpdateCycle.shared.pendingCount)"
      + " wallMs=\(String(format: "%.1f", (now - lastWall) * 1000)) cpuMs=\(String(format: "%.1f", Double(cpu &- lastCPU) / 1_000_000))"
      + " caughtUp=\(caughtUpMs.map { String(format: "%.1f", $0) } ?? "-")\n"
    FileHandle.standardError.write(line.data(using: .utf8)!)
    lastWall = now
    lastCPU = cpu
    if now - keyTime > 0.4 { stop() }
  }
}
