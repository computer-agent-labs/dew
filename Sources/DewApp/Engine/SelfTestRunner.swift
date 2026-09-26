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

  static let suites: [String] = ["smoke"]

  func run() async {
    try? FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let started = Date()
    // Environment preconditions.
    _ = await waitUntil(5) { NSApp.isActive && self.harness.window.isKeyWindow }
    notes.append("appActive=\(NSApp.isActive) hostKey=\(harness.window.isKeyWindow)")
    let names = suite == "all" ? Self.suites : suite.split(separator: ",").map(String.init)
    for name in names {
      currentSuite = name
      let t0 = Date()
      await runSuite(name)
      metrics["suite.\(name).seconds"] = Date().timeIntervalSince(t0)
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
  }

  func envBlocked(_ name: String, _ detail: String) {
    checks.append(Check(suite: currentSuite, name: name, status: "env-blocked", detail: detail, ms: 0))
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

  func eval(_ h: any BrowserHandle, _ js: String, gesture: Bool = false) async -> String? {
    do { return try await h.evaluateJavaScript(js, userGesture: gesture) } catch { return "ERROR: \(error)" }
  }

  func evalBool(_ h: any BrowserHandle, _ js: String) async -> Bool { await eval(h, js) == "true" }

  func waitLoaded(_ h: any BrowserHandle, timeout: TimeInterval = 10) async -> Bool {
    await waitUntil(timeout) { !h.state.isLoading && h.state.url != nil && h.state.progress >= 1 }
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
    default:
      checks.append(Check(suite: name, name: "unknown-suite", status: "skip", detail: "no suite named \(name)", ms: 0))
    }
  }

  func suiteSmoke() async {
    let t0 = Date()
    let tab = harness.newTab(url: fixture("basic.html"))
    let loaded = await waitLoaded(tab.handle)
    let loadMs = Date().timeIntervalSince(t0) * 1000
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
    await sleepSeconds(0.4)
    if let img = capture("basic") {
      // basic.html paints a solid #3366cc band at the top 100px.
      let p = windowPoint(tab.handle, x: 40, y: 40)
      let c = WindowCapture.pixel(img, in: harness.window, at: p)
      let ok = c.map { abs($0.redComponent - 0.2) < 0.08 && abs($0.greenComponent - 0.4) < 0.08 && abs($0.blueComponent - 0.8) < 0.08 } ?? false
      check("pixel-band", ok, "color=\(String(describing: c)) (needs --in-process-gpu)")
    }
    await sleepSeconds(1.5)
    if let img = capture("basic-later") {
      let c = WindowCapture.pixel(img, in: harness.window, at: windowPoint(tab.handle, x: 40, y: 40))
      notes.append("pixel after 1.9s: \(String(describing: c))")
    }
    if let snap = await tab.handle.captureSnapshot(), let tiff = snap.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
      let url = output.appendingPathComponent("engine-smoke-cdp-snapshot.png")
      try? rep.representation(using: .png, properties: [:])?.write(to: url)
      artifacts.append(url.lastPathComponent)
      check("cdp-snapshot", rep.pixelsWide > 100, "size=\(rep.pixelsWide)x\(rep.pixelsHigh)")
    } else {
      check("cdp-snapshot", false, "nil")
    }
  }
}
