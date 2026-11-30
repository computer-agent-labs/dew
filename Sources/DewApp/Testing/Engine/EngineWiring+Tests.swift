#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

// The engine's launch-time tests (`--engine-quit-test`, `--engine-webstore-test`) and the E2E runner's engine window
// check: harness only, so a build without the harness has none of it (EngineWiring calls them under `#if DEW_E2E`).
extension EngineWiring {
  /// The E2E runner's view of which windows the engine owns (`E2EDrivers.engineIntrospection`).
  static let introspection = EngineIntrospection()

  /// `--engine-quit-test=<url>|<url>…`: opens the URLs as app tabs (the app's own URL handling), then exercises them
  /// (Document PiP, a script popup, DevTools — user-gesture JS), then quits through `NSApp.terminate` — the real quit
  /// path (app delegate → engine.shutdown(); willTerminate safety net). Tests/Fixtures/engine/run-quit-test.sh checks
  /// that no crash report was written for this pid.
  static func scheduleQuitTest(_ spec: String, output: URL?) {
    let urls = spec.split(separator: "|").compactMap { URL(string: String($0)) }
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      if let output { try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: output.appendingPathComponent("app.pid"), atomically: true, encoding: .utf8) }
      NSApp.delegate?.application?(NSApp, open: urls)
      try? await Task.sleep(nanoseconds: 8_000_000_000)
      var exercised: [String] = []
      if let e = liveEngine {
        exercised = await DewEngineBootstrap.quitTestExercise(e, script: """
          (async () => { try { if (window.openDocPiP) await openDocPiP(); } catch (e) {}
            try { if (location.pathname.endsWith('popups.html')) window.open('basic2.html', 'q', 'width=400,height=300'); } catch (e) {}
            return document.visibilityState + ':' + (window.docPipWin ? 'pip' : '-'); })()
          """)
      }
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      if let output, let e = liveEngine {
        let snap = E2EProcess.snapshot()
        let perProcess = snap.processes.sorted { $0.footprintBytes > $1.footprintBytes }
          .map { "\($0.pid == getpid() ? "main" : $0.name):\($0.footprintBytes / 1_048_576)MB" }.joined(separator: " ")
        try? "total \(snap.footprintBytes / 1_048_576) MB footprint, main RSS \((snap.processes.first { $0.pid == getpid() }?.residentBytes ?? 0) / 1_048_576) MB: \(perProcess)"
          .write(to: output.appendingPathComponent("memory.txt"), atomically: true, encoding: .utf8)
        let d = DewEngineBootstrap.diagnostics(e)
        try? "browsers=\(d["browsers"] ?? "?") liveCef=\(d["liveCefBrowsers"] ?? "?") ghosts=\(d["liveGhostCefWindows"] ?? "?") windows=\(NSApp.windows.count) fds=\(d["openFds"] ?? "?")\n\(exercised.joined(separator: " "))".write(to: output.appendingPathComponent("quit-test.txt"), atomically: true, encoding: .utf8)
      }
      NSApp.terminate(nil)
    }
  }

  static func waitFor(_ seconds: Double, _ cond: @MainActor () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
      if cond() { return true }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    return cond()
  }

  /// `--engine-webstore-test`: a real Chrome Web Store install through the app UI. Opens uBlock Origin Lite's store
  /// page as an app tab, presses "Add to Dew" (the store's "Add to Chrome", renamed by the engine; user-gesture JS),
  /// expects the Dew install prompt (ExtensionsSystem.pendingInstall + its modal), approves it as the prompt's Add
  /// button would, and waits for the extension to be listed by the engine and the ExtensionsSystem model; writes
  /// webstore-test.json and quits.
  static func scheduleWebStoreTest(output: URL?) {
    let uBOL = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    Task { @MainActor in
      var r: [String: Any] = ["pid": Int(ProcessInfo.processInfo.processIdentifier)]
      func finish() {
        if let output, let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
          try? data.write(to: output.appendingPathComponent("webstore-test.json"))
          try? "\(ProcessInfo.processInfo.processIdentifier)".write(to: output.appendingPathComponent("app.pid"), atomically: true, encoding: .utf8)
        }
        NSApp.terminate(nil)
      }
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      guard let engine = liveEngine, let app = (NSApp.delegate as? AppDelegate)?.appState, let ext = app.extensions else {
        r["error"] = "no engine / app state / ExtensionsSystem"; finish(); return
      }
      NSApp.delegate?.application?(NSApp, open: [URL(string: "https://chromewebstore.google.com/detail/\(uBOL)")!])
      var hook: String?
      let th = Date()
      while Date().timeIntervalSince(th) < 30, hook != "true" {
        try? await Task.sleep(nanoseconds: 500_000_000)
        hook = await DewEngineBootstrap.evaluateInPage(engine, host: "chromewebstore.google.com", script:
          "!!(window.chrome && chrome.webstorePrivate && chrome.webstorePrivate.beginInstallWithManifest3 && chrome.webstorePrivate.beginInstallWithManifest3.__dew)")
      }
      r["hookInstalled"] = hook ?? "nil"
      // The label on its own (the click takes either): a change in the store's markup shows here, not as a broken install.
      var label: String?
      let tl = Date()
      while Date().timeIntervalSince(tl) < 10, label == nil || label == "\"\"" {
        label = await DewEngineBootstrap.evaluateInPage(engine, host: "chromewebstore.google.com", script:
          "[...document.querySelectorAll('button')].map(b => (b.innerText || '').trim()).find(t => /^Add to /.test(t)) || ''")
        if label == nil || label == "\"\"" { try? await Task.sleep(nanoseconds: 250_000_000) }
      }
      r["label"] = label ?? "nil"
      var click: String?
      let t0 = Date()
      while Date().timeIntervalSince(t0) < 30, click == nil || click?.hasPrefix("\"no-button") == true || click?.hasPrefix("err") == true {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        click = await DewEngineBootstrap.evaluateInPage(engine, host: "chromewebstore.google.com", script: """
          (() => { const b = [...document.querySelectorAll('button')].find(b => /^\\s*Add to (Dew|Chrome)\\s*$/i.test(b.innerText || ''));
                   if (!b) return 'no-button'; b.click(); return 'clicked'; })()
          """)
      }
      r["click"] = click ?? "nil"
      let prompted = await waitFor(15) { ext.pendingInstall != nil }
      r["promptShown"] = prompted
      r["modals"] = app.cards.shownInWindow.map(\.id)
      if let req = ext.pendingInstall {
        r["prompt"] = ["id": req.extensionID, "name": req.name, "permissions": req.permissions, "iconBytes": req.iconPNG?.count ?? 0]
        let t1 = Date()
        req.respond(install: true)
        let listed = await waitFor(90) { ext.controller.installed.contains { $0.id == uBOL } }
        let inModel = await waitFor(10) { ext.model.installed.contains { $0.id == uBOL } }
        r["installedByEngine"] = listed
        r["installedInExtensionsModel"] = inModel
        r["installMs"] = Int(Date().timeIntervalSince(t1) * 1000)
        r["installed"] = ext.controller.installed.map { "\($0.name)@\($0.version) enabled=\($0.isEnabled)" }
      }
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      r["windows"] = NSApp.windows.filter(\.isVisible).map { "\($0.className) \(Int($0.frame.width))x\(Int($0.frame.height)) alpha=\($0.alphaValue)" }
      finish()
    }
  }
}

/// Exact engine-window identification for the E2E runner (E2EDrivers.engineIntrospection).
@MainActor
final class EngineIntrospection: E2EEngineIntrospecting {
  var engine: (any BrowserEngine)?
  func isEngineOwnedWindow(_ window: NSWindow) -> Bool { DewEngineBootstrap.isGhostWindow(window) }
  var ghostWindowCount: Int {
    guard let engine else { return 0 }
    return DewEngineBootstrap.diagnostics(engine)["liveGhostCefWindows"] as? Int ?? 0
  }
}
