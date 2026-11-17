import AppKit
import DewCore
import DewEngine

/// The newer-engine data guard's real path (`NewerEngineGuard`, `EngineDataMarker`): `scripts/run-e2e.sh engine-guard`,
/// two launches on one data root, both with `--engine-data-guard` (E2E runs skip the guard otherwise).
///
/// Launch 1, `engine-guard-write` (this suite, in the app): a fresh root with no marker starts the engine as usual, the
/// framework was loaded early to read its version (`cef_version_info` before `CefInitialize`), and `Engine.json` holds
/// this build's Chromium. Launch 2, `engine-guard-refuse`, is the runner's (the app never gets as far as the E2E
/// runner): it sets the marker to a newer major and checks from outside that no engine starts, the alert is on screen
/// and Quit ends the app (`Tests/E2E/tools/engine-guard-refusal.py`).
final class EngineGuardE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("engine-guard-write", explicitOnly: true) { s in
      s.summary = "The newer-engine data guard, launch 1: a fresh data root starts and Engine.json holds this build's Chromium"
      s.test("A fresh data root with the guard on: the engine starts, and Engine.json in the root holds the loaded framework's Chromium major and whole version",
             requires: [.realEngine, .fixtures]) { ctx in
        let options = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.options, "launch options")
        try ctx.require(NewerEngineGuard.applies(options), "--engine-data-guard turns the guard on in this E2E launch")
        ctx.expect(DewEngineBootstrap.engineInitialized, "CefInitialize succeeded after the framework was loaded early for its version")

        // What the framework says (read before CefInitialize, here again from the same loaded library).
        let major = DewEngineBootstrap.chromiumMajorVersion
        let version = DewEngineBootstrap.chromiumVersion
        ctx.log("framework: Chromium \(version) (major \(major)); compiled against: \(ctx.engine.versionDescription)")
        ctx.metric("engine_guard.chromium_major", Double(major), unit: "count")
        try ctx.require(major > 0, "the framework's Chromium major is known (not 0, which would turn the guard off)", "\(major)")
        let parts = version.split(separator: ".")
        ctx.expect(parts.count == 4 && parts.allSatisfy { Int($0) != nil }, "the whole version has four numbers", version)
        ctx.expectEqual(parts.first.flatMap { Int($0) }, major, "the whole version starts with the major")
        // Independent of cef_version_info: the headers this build was compiled with, and the running Chromium's own UA.
        ctx.expectEqual(SiteUserAgent.chromeMajorVersion(in: ctx.engine.versionDescription), major,
                        "the framework's major is the one Dew was compiled against")

        // The marker: in the data root, written once the engine started.
        let root = options.resolvedUserDataDirectory
        let data = try ctx.unwrap(EngineDataMarker.read(in: root), "Engine.json is in the data root (\(EngineDataMarker.fileName))")
        let text = String(decoding: data, as: UTF8.self)
        ctx.log("Engine.json: \(text.replacingOccurrences(of: "\n", with: " "))")
        let marker = try ctx.unwrap(EngineDataMarker.parse(data), "Engine.json is a marker")
        ctx.expectEqual(marker.chromiumMajor, major, "Engine.json's chromiumMajor is the framework's")
        ctx.expectEqual(marker.chromiumVersion, version, "Engine.json's chromiumVersion is the framework's whole version")
        ctx.expect(EngineDataMarker.decide(markerData: data, engineMajor: major) == .start, "this build would start on its own marker")
        ctx.expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("Left over/\(EngineDataMarker.fileName)").path),
                   "the marker wasn't put aside")

        let page = try await AccountDataSuites.openPage(ctx, try ctx.unwrap(E2EDew.app, "app"), try ctx.fixture("/basic.html?engine-guard"))
        let agent = try await page.evaluateJavaScript("navigator.userAgent", userGesture: false)
        let ua = agent ?? ""
        let uaMajor = ua.range(of: #"Chrome/\d+\."#, options: .regularExpression).flatMap { Int(ua[$0].dropFirst("Chrome/".count).dropLast()) }
        ctx.expectEqual(uaMajor, major, "the running Chromium's user agent has the same major")
      }
    }]
  }
}
