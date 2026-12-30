#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Scripted engine checks (`--engine-harness --engine-selftest=<suite|all> --e2e-output=<dir>`).
/// Writes `engine-selftest-<suite>.json` (+ PNG captures) and quits.
@MainActor
final class SelfTestRunner {
  struct Check: Encodable {
    var suite: String
    var name: String
    var status: String  // pass | fail | env-blocked | skip
    var detail: String
    var ms: Double
  }

  let harness: HarnessController
  let suite: String
  let output: URL
  var checks: [Check] = []
  var artifacts: [String] = []
  var currentSuite = ""
  var metrics: [String: Double] = [:]
  var notes: [String] = []

  init(harness: HarnessController, suite: String, output: URL) {
    self.harness = harness
    self.suite = suite
    self.output = output
  }

  var engine: any BrowserEngine { harness.engine }
  var fixtures: URL { harness.fixtures?.baseURL ?? URL(string: "http://127.0.0.1:1")! }
  var altFixtures: URL { harness.fixtures?.altBaseURL ?? URL(string: "http://localhost:1")! }
  func fixture(_ path: String) -> URL { URL(string: path, relativeTo: fixtures)!.absoluteURL }
  func altFixture(_ path: String) -> URL { URL(string: path, relativeTo: altFixtures)!.absoluteURL }

  static let suites: [String] = ["smoke", "core", "popups", "prompts", "fedcm", "media", "extensions", "extpermissions", "worlds", "nodew", "slowmotion", "chrometabs", "flicker", "cookies", "cookieimport", "cookiepartitions",
                                 "profiles"]
  /// Suites that need the network; run only when named explicitly.
  static let networkSuites: [String] = ["webstore", "importext", "drm", "videoflicker"]
  /// M-E4 measurements (metrics only; run explicitly).
  static let perfSuites: [String] = ["perf"]
  /// Leaves everything open and quits through NSApp.terminate (must be the last suite); run-selftest.sh then checks
  /// that no crash report was written for this pid.
  static let quitSuites: [String] = ["quit"]

  func run() async {
    try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let started = Date()
    // Environment preconditions.
    _ = await waitUntil(5) { NSApp.isActive && self.harness.window.isKeyWindow }
    notes.append("appActive=\(NSApp.isActive) hostKey=\(harness.window.isKeyWindow) macOSMediaPermissions=\(DewEngineBootstrap.systemMediaPermissions())")
    let names = suite == "all" ? Self.suites : suite.split(separator: ",").map(String.init)
    try? FileManager.default.removeItem(at: output.appendingPathComponent("engine-selftest-progress.log"))
    try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: output.appendingPathComponent("app.pid"), atomically: true, encoding: .utf8)
    for name in names {
      progress("SUITE \(name)")
      currentSuite = name
      let t0 = Date()
      await runSuite(name)
      metrics["suite.\(name).seconds"] = Date().timeIntervalSince(t0)
      if Self.quitSuites.contains(name) { continue }
      // Close everything between suites.
      for t in harness.tabs { t.handle.close(force: true) }
      _ = await waitUntil(5) { self.harness.tabs.isEmpty }
    }
    let diag = DewEngineBootstrap.diagnostics(engine)
    let report: [String: Any] = [
      "suite": suite,
      "startedAt": ISO8601DateFormatter().string(from: started),
      "seconds": Date().timeIntervalSince(started),
      "engine": engine.versionDescription,
      "pass": checks.filter { $0.status == "pass" }.count,
      "fail": checks.filter { $0.status == "fail" }.count,
      "envBlocked": checks.filter { $0.status == "env-blocked" }.count,
      "checks": checks.map { ["suite": $0.suite, "name": $0.name, "status": $0.status, "detail": $0.detail, "ms": $0.ms] },
      "metrics": metrics,
      "notes": notes,
      "artifacts": artifacts,
      "diagnostics": diag.mapValues { "\($0)" },
      "log": Array(harness.log.suffix(300)),
    ]
    let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    let file = output.appendingPathComponent("engine-selftest-\(suite.replacingOccurrences(of: ",", with: "+")).json")
    try? data?.write(to: file)
    print("SELFTEST \(suite): pass=\(report["pass"]!) fail=\(report["fail"]!) envBlocked=\(report["envBlocked"]!) -> \(file.path)")
  }

  // MARK: Check helpers

  func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "", ms: Double = 0) {
    checks.append(Check(suite: currentSuite, name: name, status: ok ? "pass" : "fail", detail: detail(), ms: ms))
    harness.record("CHECK \(currentSuite)/\(name): \(ok ? "PASS" : "FAIL") \(detail())")
    progress("\(ok ? "PASS" : "FAIL") \(currentSuite)/\(name) \(detail().prefix(300))")
  }

  func envBlocked(_ name: String, _ detail: String) {
    checks.append(Check(suite: currentSuite, name: name, status: "env-blocked", detail: detail, ms: 0))
    progress("ENV-BLOCKED \(currentSuite)/\(name) \(detail)")
  }

  /// Incremental progress log (diagnoses hangs): <output>/engine-selftest-progress.log
  func progress(_ line: String) {
    let url = output.appendingPathComponent("engine-selftest-progress.log")
    let text = String(format: "%.3f ", Date().timeIntervalSince1970) + line + "\n"
    if let h = try? FileHandle(forWritingTo: url) {
      h.seekToEndOfFile()
      h.write(Data(text.utf8))
      try? h.close()
    } else {
      try? Data(text.utf8).write(to: url)
    }
  }

  /// Input-dependent checks need our window key and the app active; otherwise report ENV-BLOCKED.
  func inputReady() -> Bool { NSApp.isActive && harness.window.isKeyWindow }

  func capture(_ label: String, window: NSWindow? = nil) -> CGImage? {
    let w = window ?? harness.window!
    let img = WindowCapture.capture(w)
    let url = output.appendingPathComponent("engine-\(currentSuite)-\(label).png")
    if WindowCapture.write(img, to: url) { artifacts.append(url.lastPathComponent) }
    return img
  }

  /// `capture`, with the window's child windows and every visible Chromium widget window (dropdowns, dialogs) over it.
  func captureWithChildren(_ label: String, window: NSWindow? = nil) {
    let url = output.appendingPathComponent("engine-\(currentSuite)-\(label).png")
    let widgets = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidget") }
    if WindowCapture.write(WindowCapture.captureWithChildren(window ?? harness.window!, over: widgets), to: url) {
      artifacts.append(url.lastPathComponent)
    }
  }

  func eval(_ h: any BrowserHandle, _ js: String, gesture: Bool = false) async -> String? {
    do { return try await h.evaluateJavaScript(js, userGesture: gesture) } catch { return "ERROR: \(error)" }
  }

  func evalBool(_ h: any BrowserHandle, _ js: String) async -> Bool { await eval(h, js) == "true" }

  func waitLoaded(_ h: any BrowserHandle, timeout: TimeInterval = 10) async -> Bool {
    await waitUntil(timeout) { !h.state.isLoading && h.state.url != nil && h.state.progress >= 1 }
  }

  /// A Web Store page loaded: on a Mac in Europe Google's consent page ("Before you continue",
  /// consent.google.com) comes first in a profile that hasn't answered it, so it's answered "Reject all", as a person
  /// would, and the store page that follows is waited for.
  func waitStoreLoaded(_ h: any BrowserHandle, timeout: TimeInterval = 30) async -> Bool {
    guard await waitLoaded(h, timeout: timeout) else { return false }
    guard h.state.url?.host == "consent.google.com" else { return true }
    let reject = await eval(h, "(() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Reject all\\s*$/i.test(b.innerText || '')); "
                            + "if (b) { b.click(); return 'clicked'; } const f = [...document.querySelectorAll('form')].find(f => "
                            + "f.querySelector('input[name=set_eom][value=true]')); if (f) { f.submit(); return 'submitted'; } return 'none'; })()",
                            gesture: true)
    notes.append("Google's consent page came first (\(reject ?? "nil")); rejected all")
    return await waitUntil(timeout) { h.state.url?.host == "chromewebstore.google.com" && !h.state.isLoading && h.state.progress >= 1 }
  }

  func openTab(_ url: URL, select: Bool = true) async -> HarnessTab {
    let t = harness.newTab(url: url, select: select)
    _ = await waitLoaded(t.handle)
    return t
  }

  /// Page-space point (CSS px from top-left of the content view) → window point.
  func windowPoint(_ h: any BrowserHandle, x: CGFloat, y: CGFloat) -> NSPoint {
    let v = h.view
    let local = NSPoint(x: x, y: v.isFlipped ? y : v.bounds.height - y)
    return v.convert(local, to: nil)
  }

  // MARK: Suites

  func runSuite(_ name: String) async {
    switch name {
    case "smoke": await suiteSmoke()
    case "core": await suiteCore()
    case "textinput": await suiteTextInput()
    case "popups": await suitePopups()
    case "prompts": await suitePrompts()
    case "fedcm": await suiteFedCM()
    case "media": await suiteMedia()
    case "audio": await suiteAudio()
    case "extensions": await suiteExtensions()
    case "extpermissions": await suiteExtensionPermissions()
    case "worlds": await suiteWorlds()
    case "nodew": await suiteNoDew()
    case "slowmotion": await suiteSlowMotion()
    case "hostloop": await suiteHostLoop()
    case "flicker": await suiteFlicker()
    case "videoflicker": await suiteVideoFlicker()
    case "gumloop": await suiteGumLoop()
    case "isoext": await suiteIsolatedExtensions()
    case "quitinstall": await suiteQuitMidInstall()
    case "engineupgrade": await suiteEngineUpgrade()
    case "profiles": await suiteProfiles()
    case "accounts": await suiteAccounts()
    case "profilestore": await suiteProfileStore()
    case "dashlane": await suiteDashlane()
    case "restore-write": await suiteRestoreWrite()
    case "restore-verify": await suiteRestoreVerify()
    case "allowonce-write": await suiteAllowOnceWrite()
    case "allowonce-verify": await suiteAllowOnceVerify()
    case "chrometabs": await suiteChromeTabs()
    case "chrometabs-multi": await suiteChromeTabsMulti()
    case "webstore": await suiteWebStore()
    case "importext": await suiteImportExtensions()
    case "extdata": await suiteExtensionData()
    case "extbridge": await suiteExtensionBridge()
    case "drm": await suiteDRM()
    case "quit": await suiteQuit()
    case "cookies": await suiteCookies()
    case "cookieimport": await suiteCookieImport()
    case "cookiepartitions": await suiteCookiePartitions()
    case "perf": await suitePerf()
    case "stress": await suiteStress()
    case "memory": await suiteMemory()
    case "resize": await suiteResize()
    case "gpumem": await suiteGPUMemory()
    case "evalbusy": await suiteEvalBusy()
    default:
      checks.append(Check(suite: name, name: "unknown-suite", status: "skip", detail: "no suite named \(name)", ms: 0))
    }
  }

  func suiteSmoke() async {
    let t0 = Date()
    let tab = harness.newTab(url: fixture("basic.html"))
    var loaded = await waitLoaded(tab.handle)
    let loadMs = Date().timeIntervalSince(t0) * 1000
    if !loaded {
      progress("DIAG engine \(DewEngineBootstrap.diagnostics(engine))")
      progress("DIAG load not finished: state url=\(tab.handle.state.url?.absoluteString ?? "nil") loading=\(tab.handle.state.isLoading) progress=\(tab.handle.state.progress) err=\(String(describing: tab.handle.state.lastError))")
      tab.handle.load(fixture("basic2.html"))
      let second = await waitUntil(10) { tab.handle.state.title == "Basic fixture 2" }
      progress("DIAG second load via load(): \(second) title=\(tab.handle.state.title) loading=\(tab.handle.state.isLoading)")
      let blank = harness.newTab(url: URL(string: "data:text/html,<title>data ok</title>")!)
      let dataOK = await waitUntil(8) { blank.handle.state.title == "data ok" }
      progress("DIAG data: URL tab loads: \(dataOK) title=\(blank.handle.state.title)")
      loaded = await waitLoaded(tab.handle)
    }
    check("load-basic", loaded && tab.handle.state.title == "Basic fixture", "title=\(tab.handle.state.title) url=\(tab.handle.state.url?.absoluteString ?? "")", ms: loadMs)
    let d = DewEngineBootstrap.diagnostics(tab.handle)
    check("reparented", (d["reparented"] as? Bool) == true, "\(d)")
    check("ghost-child-of-host", (d["ghostIsChild"] as? Bool) == true && (d["ghostParentIsHost"] as? Bool) == true, "\(d)")
    check("ghost-alpha0-not-key", (d["ghostAlpha"] as? Double) == 0 && (d["ghostIsKey"] as? Bool) == false, "\(d)")
    let visible = await eval(tab.handle, "document.visibilityState")
    check("visible", visible == "\"visible\"", visible ?? "nil")
    let size = await eval(tab.handle, "innerWidth + 'x' + innerHeight")
    let v = tab.handle.view.bounds.size
    check("viewport-matches-view", size == "\"\(Int(v.width))x\(Int(v.height))\"", "page=\(size ?? "nil") view=\(v)")
    // basic.html paints a solid #3366cc band at the top 100px (captures need --in-process-gpu).
    let paintMs = await waitPixel(tab.handle, x: 40, y: 40, timeout: 8) { self.isBlue($0) }
    _ = capture("basic")
    check("pixel-band", paintMs != nil, "first blue pixel after load: \(Int(paintMs ?? -1)) ms")
    if let snap = await tab.handle.captureSnapshot(), let tiff = snap.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
      let url = output.appendingPathComponent("engine-smoke-cdp-snapshot.png")
      try? rep.representation(using: .png, properties: [:])?.write(to: url)
      artifacts.append(url.lastPathComponent)
      check("cdp-snapshot", rep.pixelsWide > 100, "size=\(rep.pixelsWide)x\(rep.pixelsHigh)")
    } else {
      check("cdp-snapshot", false, "nil")
    }
    try? ("harness host (working):\n" + DewEngineBootstrap.viewTreeDump(tab.handle)).write(to: output.appendingPathComponent("host-harness-tree.txt"), atomically: true, encoding: .utf8)
    await layerBackedHostChecks()
  }

  /// The E2E runner and the Dew UI host browser views in layer-backed hierarchies (the harness window is not): an
  /// E2E-style window (layer-backed content view, browser created without a URL, then hosted/shown/activated, then
  /// loaded) and the app's own host of a page view (`selfTestHostView`).
  func layerBackedHostChecks() async {
    // "layer-backed" = the E2E runner's window (view added before the window is shown); the two extra modes split that
    // into "added before show" vs "layer-backed" to locate the fault. "swiftui-late-attach": the host view goes into
    // the (visible) window only after the page has loaded.
    for mode in ["layer-backed", "swiftui", "swiftui-late-attach", "plain-before-show", "layer-backed-after-show", "layer-backed-e2e"] {
      let e2eLike = mode == "layer-backed-e2e"
      let w = NSWindow(contentRect: NSRect(x: 220, y: 180, width: e2eLike ? 1100 : 700, height: e2eLike ? 760 : 460),
                       styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
      if e2eLike { w.collectionBehavior.insert(.fullScreenPrimary); w.center() }
      w.isReleasedWhenClosed = false
      w.title = "Self-test \(mode) host"
      let handle = engine.createBrowser(BrowserConfig(initialURL: nil, profile: .shared))
      let probe = HarnessProbeDelegate()
      handle.delegate = probe
      var addAfterShow: (() -> Void)?
      var attachAfterLoad: (() -> Void)?
      if mode == "swiftui" {
        w.contentView = selfTestHostView(handle.view)
      } else if mode == "swiftui-late-attach" {
        attachAfterLoad = { w.contentView = selfTestHostView(handle.view) }
      } else {
        let container = NSView(frame: NSRect(origin: .zero, size: w.contentLayoutRect.size))
        if mode.hasPrefix("layer-backed") {
          container.wantsLayer = true
          container.layer?.backgroundColor = NSColor(white: 0.85, alpha: 1).cgColor
        }
        container.autoresizingMask = [.width, .height]
        w.contentView = container
        handle.view.frame = container.bounds
        handle.view.autoresizingMask = [.width, .height]
        if mode.hasSuffix("after-show") {
          addAfterShow = { container.addSubview(handle.view) }
        } else {
          container.addSubview(handle.view)
        }
      }
      w.makeKeyAndOrderFront(nil)
      addAfterShow?()
      handle.setVisible(true)
      handle.activate()
      handle.load(fixture("basic.html"))
      var loaded = await waitLoaded(handle)
      if let attachAfterLoad {
        await sleepSeconds(0.2)
        attachAfterLoad()
      }
      if e2eLike {  // E2E render test: a second page, then the resize
        _ = await waitPixel(handle, x: 40, y: 40, timeout: 3) { self.isBlue($0) }
        handle.load(fixture("basic2.html"))
        _ = await waitLoaded(handle)
        handle.load(fixture("basic.html"))
        loaded = await waitLoaded(handle)
      }
      let paint = await waitPixel(handle, x: 40, y: 40, timeout: 6) { self.isBlue($0) }
      let d = DewEngineBootstrap.diagnostics(handle)
      _ = capture("host-\(mode)", window: w)
      if paint == nil || mode.hasPrefix("layer-backed") {
        let visibility = await eval(handle, "document.visibilityState + ' ' + innerWidth + 'x' + innerHeight") ?? "nil"
        let dump = "host \(mode): page=\(visibility) diag=\(d.filter { ["ghostFrame", "hostScreenFrame", "wcvFrame", "wcvHidden", "ghostVisible", "reattachCount"].contains($0.key) })\n" + DewEngineBootstrap.viewTreeDump(handle)
        let url = output.appendingPathComponent("host-\(mode)-tree.txt")
        try? dump.write(to: url, atomically: true, encoding: .utf8)
        artifacts.append(url.lastPathComponent)
      }
      check("host-\(mode)-renders", loaded && paint != nil,
            "loaded=\(loaded) paint=\(paint.map { "\(Int($0)) ms" } ?? "none") reparented=\(d["reparented"] ?? "?") ghostVisible=\(d["ghostWindowVisible"] ?? "?") view=\(handle.view.frame) window=\(handle.view.window?.title ?? "nil")")
      let w0 = Double(await eval(handle, "innerWidth") ?? "") ?? 0
      w.setContentSize(e2eLike ? NSSize(width: 820, height: 600) : NSSize(width: 520, height: 400))
      let resized = await evalWait(handle, "innerWidth < \(Int(w0) - 100)", equals: "true", timeout: 4) == "true"
      let w1 = await eval(handle, "innerWidth") ?? "nil"
      let dr = DewEngineBootstrap.diagnostics(handle)
      check("host-\(mode)-resize", resized, "innerWidth before=\(Int(w0)) after=\(w1) ghostFrame=\(dr["ghostFrame"] ?? "?") hostScreenFrame=\(dr["hostScreenFrame"] ?? "?") view=\(handle.view.frame.size)")
      handle.close(force: true)
      w.orderOut(nil)
      w.close()
      _ = probe
    }
    harness.window.makeKeyAndOrderFront(nil)
  }
}

extension SelfTestRunner {
  /// Records (wall-clock seconds) that a check is about to crash a renderer on purpose. check-crash-reports.py accepts
  /// renderer crash reports near these marks as intentional even when the framework is stripped and the report has no
  /// symbols to recognize the crash by.
  func noteIntentionalRendererCrash() {
    let url = output.appendingPathComponent("intentional-renderer-crashes.txt")
    let line = String(format: "%.3f\n", Date().timeIntervalSince1970)
    if let h = try? FileHandle(forWritingTo: url) {
      h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
    } else {
      try? Data(line.utf8).write(to: url)
    }
  }
}

@MainActor final class HarnessProbeDelegate: BrowserHandleDelegate {}
