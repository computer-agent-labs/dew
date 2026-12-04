#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// The newer-engine data guard's real path (`NewerEngineGuard`, `EngineDataMarker`): `scripts/run-e2e.sh engine-guard`,
/// three launches on one data root, all with `--engine-data-guard` (E2E runs skip the guard otherwise).
///
/// Launch 1, `engine-guard-write` (this suite, in the app): a fresh root with no marker starts the engine as usual, the
/// framework was loaded early to read its version (`cef_version_info` before `CefInitialize`), and `Engine.json` holds
/// this build's Chromium, written before Chromium made anything in the engine root. Launch 2, `engine-guard-kill`, is
/// the runner's: a fresh root again, the app SIGKILLed the moment `Engine.json` appears (as a start that crashes or
/// hangs inside CefInitialize); the file is whole and holds this major (`Tests/E2E/tools/engine-guard-kill.py`; the
/// suite below only fails if the app wasn't killed). Launch 3, `engine-guard-refuse`, is the runner's too (the app
/// never gets as far as the E2E runner): on the killed launch's root it sets the marker to a newer major and checks from
/// outside that no engine starts, the alert is on screen (and is the front app when run in front with `--no-activate`)
/// and a SIGTERM ends the app (`Tests/E2E/tools/engine-guard-refusal.py`); pressing Quit is a hand check.
final class EngineGuardE2ESuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("engine-guard-write", explicitOnly: true) { s in
      s.summary = "The newer-engine data guard, launch 1: a fresh data root starts and Engine.json holds this build's Chromium"
      s.test("A fresh data root with the guard on: the engine starts, and Engine.json in the root holds the loaded framework's Chromium major and whole version",
             requires: [.realEngine]) { ctx in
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
        // Independent of cef_version_info: the headers this build was compiled with.
        ctx.expectEqual(SiteUserAgent.chromeMajorVersion(in: ctx.engine.versionDescription), major,
                        "the framework's major is the one Dew was compiled against")

        // The marker: in the data root, written just before the engine started.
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
        // The data format's marker, beside it (`NewerEngineGuard.raiseDataFormat`): in `Accounts/`, this build's format.
        let format = try ctx.unwrap(DataFormatMarker.read(dataRoot: root).flatMap(DataFormatMarker.parse),
                                    "Accounts/\(DataFormatMarker.fileName) holds a data format marker")
        ctx.expectEqual(format.dataFormat, DataFormat.current, "DataFormat.json holds this build's data format")
        ctx.expect(DataFormatMarker.decide(markerData: DataFormatMarker.read(dataRoot: root), current: DataFormat.current) == .start,
                   "this build would start on its own data format")

        // The order (`NewerEngineGuard.markBeforeStart`): on this fresh root the marker was written before CefInitialize
        // made chromium.log (Chromium deletes the old one and opens a new one as it starts its logging). Equal or newer
        // majors are never rewritten, so the marker's modification time is that first write. Local State is logged only:
        // Chromium writes it anew at each save, so its creation time is its last save, not its first.
        let fm = FileManager.default
        let markerWritten = try ctx.unwrap(
          try? EngineDataMarker.url(in: root).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
          "Engine.json's modification time")
        let engineRoot = EngineWiring.engineRoot(options)
        func born(_ name: String) -> Date? {
          let url = engineRoot.appendingPathComponent(name)
          guard fm.fileExists(atPath: url.path) else { return nil }
          return try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
        }
        if let localState = born("Local State") {
          ctx.log("Local State (last saved) made \(String(format: "%.1f", localState.timeIntervalSince(markerWritten) * 1000)) ms after Engine.json was written")
        }
        let chromiumLog = try ctx.unwrap(born("chromium.log"), "Chromium made chromium.log in the engine root (\(engineRoot.lastPathComponent))")
        let ms = chromiumLog.timeIntervalSince(markerWritten) * 1000
        ctx.log("chromium.log made \(String(format: "%.1f", ms)) ms after Engine.json was written")
        ctx.metric("engine_guard.marker_before_chromium_log_ms", ms, unit: "ms")
        ctx.expect(markerWritten <= chromiumLog, "Engine.json was written before CefInitialize made chromium.log (its modification time isn't after the log's creation)",
                   String(format: "%.1f ms", ms))
      }
    },
    E2ESuite("engine-guard-kill", explicitOnly: true) { s in
      s.summary = "The newer-engine data guard, launch 2: killed by the runner as Engine.json appears (Tests/E2E/tools/engine-guard-kill.py)"
      s.test("This launch is SIGKILLed by the runner the moment Engine.json appears, before it gets this far") { ctx in
        ctx.expect(false, "the runner's SIGKILL came after the E2E runner started: the kill test didn't kill the start")
      }
    }]
  }
}
