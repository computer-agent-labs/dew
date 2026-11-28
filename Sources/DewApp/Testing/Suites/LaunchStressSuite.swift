#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Launch stress (explicit only; `scripts/run-e2e.sh launch-stress-b1` … `-b4`): one launch per suite, each on a fresh profile
/// (`--reset-state`), that only waits for the main window. A launch that never gets there (the runner's per-launch
/// `--timeout` ends it, and the script samples it first) is the failure this looks for: the database's open on the
/// prefetch thread racing the engine framework's load (`LaunchPrefetch`). Each launch also checks what rules that race
/// out whatever the timing: the prefetch started under the malloc zone the app ends with (the framework's load switches
/// it). If the prefetch starts before the load again, that check fails on every launch, not only on the few that hang.
/// With `DEW_LAUNCH_SERIAL=1` passed to the app (a serial run), each launch checks that nothing started early instead.
final class LaunchStressSuites: E2ESuiteProvider {
  /// Launches in `scripts/run-e2e.sh launch-stress-b1` … `-b4`.
  static let launches = 100

  override func suites() -> [E2ESuite] {
    (1...Self.launches).map { n in
      E2ESuite("launch-stress-\(n)", explicitOnly: true) { s in
        s.summary = "Launch stress, launch \(n) of \(Self.launches): a fresh profile's launch shows its main window."
        s.test("fresh profile: the main window shows", timeout: 30, requires: [.shellDriver]) { ctx in
          guard let d = E2EDrivers.shell else { try ctx.skip("E2EShellDriving not registered") }
          await d.e2eWaitUntilReady()
          let w = try ctx.unwrap(d.e2eMainWindow, "main window")
          _ = ctx.expect(w.isVisible, "main window visible")
          ctx.log("launch \(n): window shown \(String(format: "%.2f", Date().timeIntervalSince(E2EProcessStart.date))) s after process start")
          if LaunchPrefetch.isSerial {
            _ = ctx.expect(LaunchPrefetch.defaultZoneAtStart == nil, "serial launch: no prefetch")
          } else {
            let atStart = LaunchPrefetch.defaultZoneAtStart, now = LaunchPrefetch.defaultZoneName()
            ctx.log("default malloc zone: \(atStart ?? "-") when the prefetch started, \(now ?? "-") now")
            _ = ctx.expect(atStart != nil && atStart == now, "the prefetch started under the malloc zone the app ends with",
                           "at start \(atStart ?? "nil"), now \(now ?? "nil")")
            _ = ctx.expect(AppServices.launchDatabaseOpenedHere == false, "the database came from the prefetch")
          }
        }
      }
    }
  }
}

/// A launch whose profile lock can't be taken (`scripts/run-e2e.sh launch-lock-unavailable`: the script puts a folder
/// where `Dew.lock` goes, so `ProfileLock` can't open it and the app runs without the lock). Such a copy reads its
/// database serially, after CefInitialize, as main did before the early start: only CefInitialize's own check stops a
/// second copy then, and its database must be untouched by that point. Nothing starts early, and the database is first
/// opened in `AppServices.init`. Without the lock check in `LaunchPrefetch.starter`, both checks fail.
final class LaunchLockUnavailableSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("launch-lock-unavailable", explicitOnly: true) { s in
      s.summary = "A launch without the profile lock reads its database serially: the early prefetch never starts."
      s.test("no profile lock: the main window shows and nothing started early", timeout: 30, requires: [.shellDriver]) { ctx in
        let lock = ctx.runner.options.resolvedUserDataDirectory.appendingPathComponent(ProfileLock.fileName)
        var isFolder: ObjCBool = false
        let present = FileManager.default.fileExists(atPath: lock.path, isDirectory: &isFolder)
        _ = ctx.expect(present && isFolder.boolValue, "the profile's lock is a folder (the lock can't be taken)")
        guard let d = E2EDrivers.shell else { try ctx.skip("E2EShellDriving not registered") }
        await d.e2eWaitUntilReady()
        let w = try ctx.unwrap(d.e2eMainWindow, "main window")
        _ = ctx.expect(w.isVisible, "main window visible")
        _ = ctx.expect(LaunchPrefetch.defaultZoneAtStart == nil, "no prefetch started without the profile lock",
                       "it started under \(LaunchPrefetch.defaultZoneAtStart ?? "nil")")
        _ = ctx.expect(AppServices.launchDatabaseOpenedHere == true,
                       "the database was first opened in AppServices.init (serially, after the engine), as on main",
                       "opened here: \(AppServices.launchDatabaseOpenedHere.map(String.init(describing:)) ?? "nil")")
      }
    }]
  }
}
