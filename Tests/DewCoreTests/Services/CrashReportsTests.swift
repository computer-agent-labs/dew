import XCTest
@testable import DewCore

/// `Fixtures/CrashReports`: synthetic reports in the format macOS 27 writes (a JSON header line, then the JSON report with
/// its fields in macOS's order; threads and images trimmed). The run under test is Dew pid 5667, started
/// 2026-10-29 00:50:00 -0700 in boot session 1111…; its crash report is in Retired. Not its own: a later process that got
/// the pid, the pid in another boot session, another app also called Dew (its own bundle id) crashing with the run's pid
/// in the run's boot session, a report that isn't a crash, a file that isn't a report, and a helper's report (never
/// opened).
final class CrashReportsTests: XCTestCase {
  private static let fixtures = URL(fileURLWithPath: "\(#filePath)").deletingLastPathComponent()
    .appendingPathComponent("Fixtures/CrashReports", isDirectory: true)
  private static let appID = "com.dewbrowser.macos"
  private static let boot = "11111111-AAAA-4BBB-8CCC-DDDDDDDDDDDD"
  private static let run = CrashReports.Run(pid: 5667, launchedAt: CrashReports.date("2026-10-29 00:50:00.00 -0700")!, bootSession: boot)

  private func report(_ name: String) throws -> CrashReports.Crash? {
    CrashReports.crash(in: Substring(try String(contentsOf: Self.fixtures.appendingPathComponent(name), encoding: .utf8)), appBundleID: Self.appID)
  }

  private func temporaryFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crash-reports-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    return dir
  }

  /// Dew's report in macOS's format with the fields read; `padding` bytes before them.
  private func appReport(pid: Int32 = 5667, launch: String = "2026-10-29 00:50:00.0000 -0700", capture: String = "2026-10-29 01:00:00.00 -0700",
                         padding: Int = 0) -> String {
    var body = "{\n  \"uptime\" : 1000,\n"
    if padding > 0 { body += "  \"padding\" : \"\(String(repeating: "x", count: padding))\",\n" }
    body += "  \"captureTime\" : \"\(capture)\",\n  \"pid\" : \(pid),\n  \"procLaunch\" : \"\(launch)\",\n"
    body += "  \"bootSessionUUID\" : \"\(Self.boot)\",\n  \"threads\" : []\n}\n"
    return #"{"app_name":"Dew","timestamp":"\#(capture)","bundleID":"com.dewbrowser.macos","bug_type":"309"}"# + "\n" + body
  }

  // MARK: Dew's own report

  func testAReportGivesItsPidStartTimeCrashTimeAndBootSession() throws {
    let app = try XCTUnwrap(report("Retired/Dew-2026-10-29-010506.ips"))
    XCTAssertEqual(app.pid, 5667)
    XCTAssertEqual(app.launchedAt, Self.run.launchedAt)
    XCTAssertEqual(app.bootSession, Self.boot)
    XCTAssertEqual(app.time.timeIntervalSince(Self.run.launchedAt), 15 * 60 + 0.5, accuracy: 0.001, "captureTime, with its fraction")
    XCTAssertTrue(CrashReports.isRun(app, Self.run))
  }

  func testHelpersOtherAppsAndReportsThatArentCrashesAreLeftOut() throws {
    XCTAssertNil(try report("Dew Helper (Renderer)-2026-10-29-005653.ips"), "a helper's report isn't the app's")
    XCTAssertNil(try report("Dew-2026-10-29-010700.ips"), "another app's crash, though named Dew, with the run's pid and boot")
    XCTAssertNil(try report("Dew-2026-10-29-010800.ips"), "not a crash report (bug type 288)")
    XCTAssertNil(try report("Dew-garbage.ips"))
  }

  func testOnlyTheRunsOwnProcessIsItsCrash() throws {
    let reused = try XCTUnwrap(report("Dew-2026-10-29-021000.ips"))
    XCTAssertFalse(CrashReports.isRun(reused, Self.run), "the same pid, started later: another process")
    let otherBoot = try XCTUnwrap(report("Dew-2026-10-29-012000.ips"))
    XCTAssertFalse(CrashReports.isRun(otherBoot, Self.run), "the same pid and start time in another boot session")
    var noBoot = Self.run
    noBoot.bootSession = nil
    XCTAssertFalse(CrashReports.isRun(try XCTUnwrap(report("Retired/Dew-2026-10-29-010506.ips")), noBoot), "not certain without a boot session")
  }

  func testTheScanFindsTheRunsCrashInRetiredAndOpensOnlyTheAppsReports() throws {
    let dir = try temporaryFolder().appendingPathComponent("reports", isDirectory: true)
    try FileManager.default.copyItem(at: Self.fixtures, to: dir)
    let folders = [dir, dir.appendingPathComponent("Retired")]
    let summary = try XCTUnwrap(CrashReports.scan(folders, for: Self.run, appName: "Dew", appBundleID: Self.appID))
    XCTAssertEqual(summary.appCrashedAt, try report("Retired/Dew-2026-10-29-010506.ips")?.time)
    XCTAssertEqual(summary.pageCrashes, 0)
    let found = CrashReports.reports(in: folders, since: Self.run.launchedAt, appName: "Dew", appBundleID: Self.appID, limits: .init())
    XCTAssertEqual(found.read, 6,
                   "reports named after Dew only: the helper's isn't opened, the other app called Dew's is (and left out)")
    XCTAssertEqual(found.crashes.count, 3, "the run's, a later process's, another boot's")
    XCTAssertNil(CrashReports.scan(folders, for: CrashReports.Run(pid: 9999, launchedAt: Self.run.launchedAt, bootSession: Self.boot),
                                   appName: "Dew", appBundleID: Self.appID))
  }

  // MARK: Pages counted by the run itself

  func testPageCrashesAreCountedForTheRunAsTheyHappen() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "crash-reports-\(UUID())"))
    XCTAssertNil(CrashReports.recordLaunch(Self.run, in: defaults), "a profile's first launch")
    let at = Date()
    CrashReports.notePageCrash(in: Self.run, reason: "oom", at: at.addingTimeInterval(-60), defaults: defaults)
    CrashReports.notePageCrash(in: Self.run, reason: "killed", at: at, defaults: defaults)
    CrashReports.notePageCrash(in: Self.run, reason: "oom", at: at, defaults: defaults)
    var other = Self.run
    other.pid = 6000
    CrashReports.notePageCrash(in: other, reason: "crashed", defaults: defaults)
    let recorded = try XCTUnwrap(CrashReports.lastRun(in: defaults))
    XCTAssertEqual(recorded.pageCrashes, 3, "only for the run on record")
    XCTAssertEqual(recorded.lastPageCrash, at)
    XCTAssertEqual(recorded.pageCrashReasons, ["oom": 2, "killed": 1], "counted by the engine's reason")
    // The next launch gets it back as the previous run, and its summary has them, without any report.
    let next = CrashReports.Run(pid: 6000, launchedAt: Self.run.launchedAt.addingTimeInterval(3600), bootSession: Self.boot)
    let previous = try XCTUnwrap(CrashReports.recordLaunch(next, in: defaults))
    let summary = try XCTUnwrap(CrashReports.summary(of: [], in: previous))
    XCTAssertEqual(summary.pageCrashes, 3)
    XCTAssertEqual(summary.pageCrashReasons, ["oom": 2, "killed": 1])
    XCTAssertFalse(summary.appCrashed)
    XCTAssertNil(CrashReports.summary(of: [], in: next), "nothing crashed: no summary")
    var logged = summary
    logged.lastPageCrash = CrashReports.date("2026-10-29 01:20:11.00 -0700")
    XCTAssertEqual(logged.pageCrashesDescription(timeZone: TimeZone(identifier: "America/Los_Angeles")!),
                   "3 (last 2026-10-29 01:20:11 -07:00; killed 1, oom 2)", "the previous run's log line: when and why")
  }

  func testARunRecordedBeforeReasonsWereKeptStillComesBack() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "crash-reports-\(UUID())"))
    // A record as an earlier version stored it: no reasons.
    var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.run)) as? [String: Any])
    old["pageCrashes"] = 1
    old.removeValue(forKey: "pageCrashReasons")
    defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: CrashReports.lastRunKey)
    CrashReports.notePageCrash(in: Self.run, reason: "crashed", defaults: defaults)
    let recorded = try XCTUnwrap(CrashReports.lastRun(in: defaults), "still decodes")
    XCTAssertEqual(recorded.pageCrashes, 2)
    XCTAssertEqual(recorded.pageCrashReasons, ["crashed": 1], "reasons from here on")
    XCTAssertEqual(CrashReports.Summary(launchedAt: Self.run.launchedAt, pageCrashes: 1).pageCrashesDescription(), "1")
  }

  func testThePreviousRunsSummaryIsKeptUntilTheNextLook() throws {
    let defaults = try XCTUnwrap(UserDefaults(suiteName: "crash-reports-\(UUID())"))
    let summary = CrashReports.summary(of: [try XCTUnwrap(report("Retired/Dew-2026-10-29-010506.ips"))], in: Self.run)
    XCTAssertNotNil(summary)
    CrashReports.storePreviousRunSummary(summary, in: defaults)
    XCTAssertEqual(CrashReports.previousRunSummary(in: defaults), summary)
    CrashReports.storePreviousRunSummary(nil, in: defaults)
    XCTAssertNil(CrashReports.previousRunSummary(in: defaults), "a run with no crash clears it")
  }

  // MARK: Bounded

  func testTheScanReadsOnlyTheStartOfEachReportAndStopsAtItsLimits() throws {
    let dir = try temporaryFolder()
    try appReport().write(to: dir.appendingPathComponent("Dew-a.ips"), atomically: true, encoding: .utf8)
    // Its fields past 4 KB: unreadable within a 4 KB budget, so not counted.
    try appReport(padding: 8_000).write(to: dir.appendingPathComponent("Dew-b.ips"), atomically: true, encoding: .utf8)
    // Other apps' reports, helpers' and other files aren't opened.
    try appReport().write(to: dir.appendingPathComponent("Dew Helper (Renderer)-c.ips"), atomically: true, encoding: .utf8)
    for i in 0..<30 { try "x".write(to: dir.appendingPathComponent("OtherApp-\(i).ips"), atomically: true, encoding: .utf8) }
    var limits = CrashReports.Limits()
    limits.bytesPerReport = 4_096
    func scan() -> (crashes: [CrashReports.Crash], entries: Int, read: Int) {
      CrashReports.reports(in: [dir], since: Self.run.launchedAt, appName: "Dew", appBundleID: Self.appID, limits: limits)
    }
    XCTAssertEqual(scan().crashes.count, 1)
    XCTAssertEqual(scan().read, 2)
    XCTAssertEqual(scan().entries, 33)
    limits.reports = 1
    XCTAssertEqual(scan().read, 1)
    limits.entriesPerFolder = 5
    XCTAssertEqual(scan().entries, 5)
    limits.time = .zero
    XCTAssertEqual(scan().entries, 0, "out of time: nothing looked at")
    XCTAssertEqual(scan().read, 0)
    // Reports written before the run started are never read.
    XCTAssertEqual(CrashReports.reports(in: [dir], since: Date().addingTimeInterval(3600), appName: "Dew", appBundleID: Self.appID,
                                        limits: CrashReports.Limits()).read, 0)
  }

  // MARK: This run

  func testThisProcessAsARun() {
    let current = CrashReports.currentRun()
    XCTAssertEqual(current.pid, ProcessInfo.processInfo.processIdentifier)
    XCTAssertNotNil(current.bootSession)
    XCTAssertLessThan(Date().timeIntervalSince(current.launchedAt), 24 * 3600)
    XCTAssertTrue(current.isSameProcess(as: CrashReports.currentRun()))
    var restarted = current
    restarted.launchedAt = current.launchedAt.addingTimeInterval(-60)
    XCTAssertFalse(current.isSameProcess(as: restarted), "the same pid with another start time is another process")
  }

  func testReportTimesWithAnyFraction() {
    let whole = CrashReports.date("2026-10-28 17:08:44 -0700")
    XCTAssertNotNil(whole)
    XCTAssertEqual(CrashReports.date("2026-10-28 17:08:44.00 -0700"), whole)
    XCTAssertEqual(CrashReports.date("2026-10-28 17:08:44.8477 -0700")?.timeIntervalSince(whole!) ?? 0, 0.8477, accuracy: 0.0001)
    XCTAssertNil(CrashReports.date("yesterday"))
    XCTAssertNil(CrashReports.date(nil))
  }
}

/// One Dew per profile: two processes, one lock; contention told apart from errors.
final class ProfileLockTests: XCTestCase {
  private func temporaryFolder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("profile-lock-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
      try? FileManager.default.removeItem(at: dir)
    }
    return dir
  }

  /// Another process that tries the profile's lock (flock, non-blocking) as Dew does and, if `holds`, keeps it (with
  /// its pid in the file) until terminated.
  private func otherProcess(_ dir: URL, holds: Bool) throws -> (Process, Pipe) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    let code = """
      import fcntl, os, sys, time
      f = open(sys.argv[1], 'a+')
      try:
          fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
      except OSError:
          print('busy', flush=True); sys.exit(1)
      f.seek(0); f.truncate(); f.write(str(os.getpid()) + '\\n'); f.flush()
      print('held', flush=True)
      if sys.argv[2] == 'hold': time.sleep(60)
      """
    process.arguments = ["-I", "-c", code, dir.appendingPathComponent(ProfileLock.fileName).path, holds ? "hold" : "try"]
    let out = Pipe()
    process.standardOutput = out
    try process.run()
    return (process, out)
  }

  private func otherProcessGetsTheLock(_ dir: URL) throws -> Bool {
    let (process, _) = try otherProcess(dir, holds: false)
    process.waitUntilExit()
    return process.terminationStatus == 0
  }

  @MainActor
  func testOnlyOneProcessHoldsAProfileAndTheSystemDropsItWhenTheHolderExits() throws {
    let dir = try temporaryFolder()
    var lock: ProfileLock? = { if case .owned(let owned) = ProfileLock.take(in: dir) { return owned } else { return nil } }()
    XCTAssertNotNil(lock, "the first take owns the profile")
    XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(ProfileLock.fileName), encoding: .utf8), "\(getpid())\n",
                   "the owner's pid, for a second copy to show it")
    XCTAssertFalse(try otherProcessGetsTheLock(dir), "a second process doesn't get it")
    guard case .heldElsewhere(let pid) = ProfileLock.take(in: dir) else { return XCTFail("nor a second take in this process") }
    XCTAssertEqual(pid, getpid())
    _ = lock
    lock = nil
    XCTAssertTrue(try otherProcessGetsTheLock(dir), "released: another process gets it")

    // Held by another process: contention, with that process's pid; once it's gone (killed: the system drops it), owned.
    let (holder, out) = try otherProcess(dir, holds: true)
    XCTAssertEqual(String(decoding: out.fileHandleForReading.availableData, as: UTF8.self), "held\n")
    guard case .heldElsewhere(let holderPID) = ProfileLock.take(in: dir) else { return XCTFail("held by the other process") }
    XCTAssertEqual(holderPID, holder.processIdentifier)
    holder.terminate()
    holder.waitUntilExit()
    guard case .owned = ProfileLock.take(in: dir) else { return XCTFail("owned once the holder is gone") }

    // Held for the process's life (the installer's question takes it before main does): taken there again, it's the
    // same lock, not "held elsewhere"; released, another process gets it.
    guard case .owned(let held) = ProfileLock.holdForLifetime(in: dir) else { return XCTFail("held for the process's life") }
    guard case .owned(let again) = ProfileLock.holdForLifetime(in: dir) else {
      return XCTFail("taken again by the process that holds it")
    }
    XCTAssertTrue(held === again, "the same lock")
    XCTAssertFalse(try otherProcessGetsTheLock(dir), "still held")
    ProfileLock.release(in: dir)
    XCTAssertTrue(try otherProcessGetsTheLock(dir), "released: another process gets it")
  }

  func testALockThatCantBeTakenIsAnErrorNotAnotherCopy() throws {
    let dir = try temporaryFolder()
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)   // a read-only folder
    guard case .unavailable(let code) = ProfileLock.take(in: dir) else { return XCTFail("a read-only folder isn't contention") }
    XCTAssertEqual(code, EACCES)
  }
}
