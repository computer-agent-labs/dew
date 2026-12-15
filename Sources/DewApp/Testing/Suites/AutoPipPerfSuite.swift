#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin
import DewCore

/// What following another app costs Dew's main thread with a video playing (automatic Picture in Picture reads which
/// pages can be seen at each switch and occlusion change): app switches, another app's window dragged across Dew, and Dew
/// in the background. Explicit only; an A/B arm turns automatic Picture in Picture on with `DEW_E2E_AUTO_PIP=1` in the
/// app's environment, the other runs without it (or on a build without it). Every number is a metric; tests only fail on
/// harness problems. The other app is `osascript` running a script that shows one plain window.
final class AutoPipPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("perf-auto-pip", explicitOnly: true) { s in
      s.summary = "Main-thread time at app switches and while another app's window moves over Dew, and CPU in the background, with a video playing."
      let needs: Set<E2ERequirement> = [.shellDriver, .foreground, .realEngine, .fixtures]

      s.test("app switches: 50 times to another app and back, a video playing", timeout: 300, requires: needs) { ctx in
        let page = try await PerfVideoPage(ctx)
        let other = try await PerfOtherApp(ctx, page.w.frame, corner: true)
        let busy = MainThreadBusy()
        var away: [Double] = [], back: [Double] = []
        for _ in 0..<50 {
          try await other.bringForward()
          busy.reset()
          await ctx.sleep(0.8)
          away.append(busy.milliseconds)
          try await page.bringForward()
          busy.reset()
          await ctx.sleep(0.8)
          back.append(busy.milliseconds)
        }
        busy.stop()
        PerfStats.report(ctx, "auto_pip.switch_away_busy_ms", away)
        PerfStats.report(ctx, "auto_pip.switch_back_busy_ms", back)
        ctx.metric("auto_pip.floated", page.tab.liveState.isInPictureInPicture ? 1 : 0, unit: "count")
      }

      s.test("drag: another app's window moved across Dew's in 200 steps, a video playing", timeout: 180, requires: needs) { ctx in
        let page = try await PerfVideoPage(ctx)
        let frame = page.w.frame
        let other = try await PerfOtherApp(ctx, frame, corner: true)
        let changes = OcclusionCount()
        let busy = MainThreadBusy()
        let started = Date()
        try await other.drag(across: frame, steps: 200)
        let seconds = Date().timeIntervalSince(started)
        ctx.metric("auto_pip.drag_busy_ms", busy.milliseconds, unit: "ms")
        ctx.metric("auto_pip.drag_busy_share", busy.milliseconds / max(1, seconds * 1000), unit: "ratio")
        ctx.metric("auto_pip.drag_occlusion_changes", Double(changes.count), unit: "count")
        busy.stop()
        changes.stop()
      }

      s.test("background: 60 s behind another app, a video playing in sight", timeout: 180, requires: needs) { ctx in
        let page = try await PerfVideoPage(ctx)
        _ = try await PerfOtherApp(ctx, page.w.frame, corner: true)
        await ctx.sleep(2)
        let before = ProcessUse.now()
        let busy = MainThreadBusy()
        await ctx.sleep(60)
        let after = ProcessUse.now()
        ctx.metric("auto_pip.background_cpu_percent", (after.cpu - before.cpu) / 60 * 100, unit: "%")
        ctx.metric("auto_pip.background_wakeups_per_s", Double(after.wakeups - before.wakeups) / 60, unit: "/s")
        ctx.metric("auto_pip.background_main_busy_ms_per_s", busy.milliseconds / 60, unit: "ms")
        busy.stop()
      }
    }]
  }
}

/// A fixture video with sound playing in the main window, shown.
@MainActor
private struct PerfVideoPage {
  let w: NSWindow
  let tab: BrowserTab

  init(_ ctx: E2EContext) async throws {
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let url = try ctx.fixture("/media/session.html", ["mode": "video"])
    let tree = try await ctx.workspace(d, "Auto PiP perf", tree: [("player", [])], urls: [url])
    await d.e2eSelectTab(id: tree["player"])
    let browser = try await ctx.readyBrowser(d, w, tree["player"])
    let tab = try ctx.unwrap(UUID(uuidString: tree["player"]).flatMap { app.library.tab(withID: $0) }, "the page")
    _ = try await ctx.js(browser, "document.getElementById('play').click(), true", userGesture: true)
    try await ctx.waitUntil("the video plays, heard", timeout: 10) { tab.liveState.mediaSession?.isPlaying == true }
    ctx.onCleanup { await d.e2eCloseTab(id: tree["player"]) }
    self.w = w
    self.tab = tab
  }

  func bringForward() async throws {
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    for _ in 0..<100 where !NSApp.isActive { try await Task.sleep(for: .milliseconds(20)) }
  }
}

/// Another app: `osascript` showing one plain window over a corner of `frame` (or all of it), which moves when told to
/// through a file it watches.
@MainActor
private final class PerfOtherApp {
  private let process = Process()
  private let control: URL
  let ctx: E2EContext

  init(_ ctx: E2EContext, _ frame: NSRect, corner: Bool) async throws {
    self.ctx = ctx
    control = FileManager.default.temporaryDirectory.appending(path: "auto-pip-perf-\(UUID().uuidString).txt")
    let r = corner ? NSRect(x: frame.maxX - 220, y: frame.minY, width: 200, height: 150) : frame
    // Each line of the control file is "x y" (the window goes there) or "front" (it asks for the front for 0.3 s, which
    // macOS grants while Dew lets it). Read every 15 ms.
    let script = """
      ObjC.import('Cocoa');
      const app = $.NSApplication.sharedApplication;
      app.setActivationPolicy(0);
      const w = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(\(r.minX), \(r.minY), \(r.width), \(r.height)), 0, 2, false);
      w.backgroundColor = $.NSColor.colorWithSRGBRedGreenBlueAlpha(0.2, 0.45, 0.55, 1);
      w.makeKeyAndOrderFront(null);
      let seen = 0, asking = 0;
      while (true) {
        if (asking > 0) { asking--; app.activateIgnoringOtherApps(true); w.makeKeyAndOrderFront(null); }
        $.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.015));
        const text = $.NSString.stringWithContentsOfFileEncodingError('\(control.path)', 4, null);
        if (!text.isNil()) {
          const lines = ObjC.unwrap(text).split('\\n').filter(l => l.length);
          for (; seen < lines.length; seen++) {
            if (lines[seen] === 'front') { asking = 20; continue; }
            const [x, y] = lines[seen].split(' ').map(Number);
            w.setFrameOrigin($.NSMakePoint(x, y));
          }
        }
      }
      """
    FileManager.default.createFile(atPath: control.path, contents: Data())
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-l", "JavaScript", "-e", script]
    try process.run()
    let process = self.process, control = self.control
    ctx.onCleanup {
      if process.isRunning { process.terminate() }
      try? FileManager.default.removeItem(at: control)
    }
    try await bringForward()
  }

  /// In front, as switching to it does (macOS hands the front over only when Dew lets it).
  func bringForward() async throws {
    write("front")
    let other = NSRunningApplication(processIdentifier: process.processIdentifier)
    for _ in 0..<150 where NSApp.isActive {
      if let other { NSApp.yieldActivation(to: other); other.activate() }
      try await Task.sleep(for: .milliseconds(20))
    }
    if NSApp.isActive { NSApp.deactivate() }
    try await ctx.waitUntil("the other app in front", timeout: 5) { !NSApp.isActive }
  }

  /// Its window moved from `frame`'s left edge to its right in `steps`, one step every 16 ms.
  func drag(across frame: NSRect, steps: Int) async throws {
    for i in 0...steps {
      let x = frame.minX - 200 + (frame.width + 200) * Double(i) / Double(steps)
      write("\(Int(x)) \(Int(frame.midY - 75))")
      try await Task.sleep(for: .milliseconds(16))
    }
    try await Task.sleep(for: .milliseconds(300))
  }

  private func write(_ line: String) {
    guard let handle = try? FileHandle(forWritingTo: control) else { return }
    handle.seekToEndOfFile()
    handle.write(Data("\(line)\n".utf8))
    try? handle.close()
  }
}

/// The main thread's time spent working (between waking and waiting again), from now.
@MainActor
private final class MainThreadBusy {
  private var observer: CFRunLoopObserver?
  private var total: Double = 0
  private var since: Double?

  init() {
    let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
    observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 0) { [weak self] _, activity in
      MainActor.assumeIsolated {
        guard let self else { return }
        let now = CACurrentMediaTime()
        if activity == .afterWaiting { self.since = now } else if let since = self.since { self.total += now - since; self.since = nil }
      }
    }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
  }

  var milliseconds: Double { total * 1000 }
  func reset() { total = 0 }
  func stop() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
  }
}

/// Occlusion changes of Dew's windows, from now.
@MainActor
private final class OcclusionCount {
  private(set) var count = 0
  private var token: (any NSObjectProtocol)?

  init() {
    token = NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.count += 1 }
    }
  }

  func stop() { if let token { NotificationCenter.default.removeObserver(token) } }
}

/// This process's CPU seconds and wakeups so far.
private enum ProcessUse {
  static func now() -> (cpu: Double, wakeups: UInt64) {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    var info = rusage_info_v4()
    let read = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    // Interrupt wakeups alone: package idle wakeups (Intel) are those of them that woke the whole package.
    return (cpu, read == 0 ? info.ri_interrupt_wkups : 0)
  }
}

/// p50 and p95 of a series, as metrics.
private enum PerfStats {
  @MainActor static func report(_ ctx: E2EContext, _ name: String, _ values: [Double]) {
    let sorted = values.sorted()
    guard !sorted.isEmpty else { return }
    func at(_ q: Double) -> Double { sorted[min(sorted.count - 1, Int((Double(sorted.count - 1) * q).rounded()))] }
    ctx.metric("\(name)_p50", at(0.5), unit: "ms")
    ctx.metric("\(name)_p95", at(0.95), unit: "ms")
  }
}
