import XCTest
@testable import DewCore

/// The note after a crash (`CrashNote`): which crash it's about, staying until acted on, never twice.
final class CrashNoteTests: XCTestCase {
  private var defaults: UserDefaults!
  private var suite: String!

  override func setUp() {
    suite = "crash-note-tests-\(UUID().uuidString)"
    defaults = UserDefaults(suiteName: suite)
  }

  override func tearDown() {
    defaults.removePersistentDomain(forName: suite)
  }

  private let runA = Date(timeIntervalSinceReferenceDate: 815_000_000)
  private let runB = Date(timeIntervalSinceReferenceDate: 815_100_000)

  private func summary(_ run: Date, app: Bool, pages: Int = 0, report: String? = "/r/Dew-1.ips") -> CrashReports.Summary {
    CrashReports.Summary(launchedAt: run, appCrashedAt: app ? run.addingTimeInterval(60) : nil, reportPath: app ? report : nil,
                         pageCrashes: pages, lastPageCrash: pages > 0 ? run.addingTimeInterval(30) : nil)
  }

  // MARK: Which crash

  func testTheAppQuittingComesBeforePagesCrashing() throws {
    let both = try XCTUnwrap(CrashNote(summary(runA, app: true, pages: 2)))
    XCTAssertEqual(both.kind, .appQuit)
    XCTAssertEqual(both.title, "Dew quit unexpectedly")
    XCTAssertEqual(both.detail, "Report saved on this Mac only.")
    XCTAssertTrue(both.hasReport)
    XCTAssertEqual(both.reportPath, "/r/Dew-1.ips")
    let pages = try XCTUnwrap(CrashNote(summary(runA, app: false, pages: 1)))
    XCTAssertEqual(pages.kind, .pageCrashed)
    XCTAssertEqual(pages.title, "A page crashed last time")
    XCTAssertFalse(pages.hasReport, "a page's crash has no report: ✕ only")
    XCTAssertNil(pages.reportLocation())
    XCTAssertNil(CrashNote(summary(runA, app: false, pages: 0)), "nothing crashed: no note")
  }

  func testNoCopyHasAnEmDash() throws {
    for note in [CrashNote(kind: .appQuit, runLaunchedAt: runA), CrashNote(kind: .pageCrashed, runLaunchedAt: runA)] {
      XCTAssertFalse(note.title.contains("\u{2014}") || note.detail.contains("\u{2014}"))
    }
  }

  // MARK: Staying until acted on, never twice

  func testTheNoteStaysUntilActedOnThenNeverComesBackForThatRun() {
    XCTAssertNil(CrashNote.pending(in: defaults))
    let shown = CrashNote.previousRunLooked(at: summary(runA, app: true), in: defaults)
    XCTAssertEqual(shown?.runLaunchedAt, runA)
    // Next launch: the run before it was clean; the note wasn't acted on, so it's still there.
    XCTAssertEqual(CrashNote.previousRunLooked(at: nil, in: defaults), shown)
    XCTAssertEqual(CrashNote.pending(in: defaults), shown)
    CrashNote.actedOn(shown!, in: defaults)
    XCTAssertNil(CrashNote.pending(in: defaults), "acted on: gone")
    XCTAssertNil(CrashNote.previousRunLooked(at: nil, in: defaults))
    // The same run's summary again (a look repeated): never shown twice.
    XCTAssertNil(CrashNote.previousRunLooked(at: summary(runA, app: true), in: defaults))
    XCTAssertNil(CrashNote.pending(in: defaults))
  }

  func testANewerQuitReplacesTheNoteButPagesDontReplaceAQuit() {
    let quitA = CrashNote.previousRunLooked(at: summary(runA, app: true), in: defaults)
    // Pages crashed in the next run while the quit's note wasn't acted on: the quit's note stays.
    XCTAssertEqual(CrashNote.previousRunLooked(at: summary(runB, app: false, pages: 3), in: defaults), quitA)
    // Quitting again: the newer quit's note (its report) replaces it.
    let runC = runB.addingTimeInterval(1000)
    let quitC = CrashNote.previousRunLooked(at: summary(runC, app: true, report: "/r/Dew-3.ips"), in: defaults)
    XCTAssertEqual(quitC?.runLaunchedAt, runC)
    XCTAssertEqual(quitC?.reportPath, "/r/Dew-3.ips")
    // A page crash's note is replaced by a later quit's, and a later page crash's by the next.
    CrashNote.actedOn(quitC!, in: defaults)
    let pagesD = CrashNote.previousRunLooked(at: summary(runC.addingTimeInterval(10), app: false, pages: 1), in: defaults)
    XCTAssertEqual(pagesD?.kind, .pageCrashed)
    let pagesE = CrashNote.previousRunLooked(at: summary(runC.addingTimeInterval(20), app: false, pages: 1), in: defaults)
    XCTAssertEqual(pagesE?.runLaunchedAt, runC.addingTimeInterval(20))
  }

  func testActingOnAnOlderNoteLeavesANewerOneShowing() {
    let older = CrashNote(kind: .appQuit, runLaunchedAt: runA)
    let newer = CrashNote.previousRunLooked(at: summary(runB, app: true), in: defaults)
    CrashNote.actedOn(older, in: defaults)
    XCTAssertEqual(CrashNote.pending(in: defaults), newer)
  }

  func testOnlyTheNewestActedOnRunsAreRemembered() {
    for i in 0..<(CrashNote.actedOnLimit + 5) {
      CrashNote.actedOn(CrashNote(kind: .pageCrashed, runLaunchedAt: runA.addingTimeInterval(Double(i))), in: defaults)
    }
    let remembered = CrashNote.actedOn(in: defaults)
    XCTAssertEqual(remembered.count, CrashNote.actedOnLimit)
    XCTAssertEqual(remembered.last, runA.addingTimeInterval(Double(CrashNote.actedOnLimit + 4)))
  }

  // MARK: Show report

  func testShowReportFindsTheReportWhereMacOSKeepsItNow() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crash-note-\(UUID().uuidString)", isDirectory: true)
    let retired = dir.appendingPathComponent("Retired", isDirectory: true)
    try FileManager.default.createDirectory(at: retired, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    let found = dir.appendingPathComponent("Dew-2026-10-30-101010.ips")
    try Data("{}".utf8).write(to: found)
    let note = CrashNote(kind: .appQuit, runLaunchedAt: runA, reportPath: found.path)
    XCTAssertEqual(note.reportLocation()?.url.path, found.path)
    XCTAssertEqual(note.reportLocation()?.isReport, true)
    // macOS moved it to Retired.
    try FileManager.default.moveItem(at: found, to: retired.appendingPathComponent(found.lastPathComponent))
    XCTAssertEqual(note.reportLocation()?.url.path, retired.appendingPathComponent(found.lastPathComponent).path)
    // Deleted: Finder opens the folder it was in.
    try FileManager.default.removeItem(at: retired.appendingPathComponent(found.lastPathComponent))
    XCTAssertEqual(note.reportLocation()?.url.standardizedFileURL.path, dir.standardizedFileURL.path)
    XCTAssertEqual(note.reportLocation()?.isReport, false)
    // Found in Retired in the first place and since deleted: its folder too.
    XCTAssertNil(CrashReports.reportFile(at: retired.appendingPathComponent("gone.ips").path))
  }

  func testTheScanKeepsTheReportsPath() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("crash-note-scan-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    let boot = "11111111-AAAA-4BBB-8CCC-DDDDDDDDDDDD"
    let run = CrashReports.Run(pid: 4321, launchedAt: CrashReports.date("2026-10-30 09:00:00.00 -0700")!, bootSession: boot)
    let body = "{\n  \"captureTime\" : \"2026-10-30 09:05:00.00 -0700\",\n  \"pid\" : 4321,\n  \"procLaunch\" : \"2026-10-30 09:00:00.0000 -0700\",\n  \"bootSessionUUID\" : \"\(boot)\"\n}\n"
    let report = #"{"app_name":"Dew","timestamp":"2026-10-30 09:05:00.00 -0700","bundleID":"com.dewbrowser.macos","bug_type":"309"}"# + "\n" + body
    let file = dir.appendingPathComponent("Dew-2026-10-30-090500.ips")
    try Data(report.utf8).write(to: file)
    let summary = try XCTUnwrap(CrashReports.scan([dir], for: run, appName: "Dew", appBundleID: "com.dewbrowser.macos"))
    // The folder's enumerator gives the path with symbolic links resolved (/var is /private/var).
    let resolved = file.resolvingSymlinksInPath().path
    XCTAssertEqual(summary.reportPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, resolved)
    XCTAssertEqual(CrashNote(summary)?.reportLocation()?.url.resolvingSymlinksInPath().path, resolved)
    // A summary stored before the path was kept still decodes (no path: Show report opens the reports folder).
    let old = #"{"launchedAt":0,"appCrashedAt":10,"pageCrashes":0}"#
    let decoded = try JSONDecoder().decode(CrashReports.Summary.self, from: Data(old.utf8))
    XCTAssertNil(decoded.reportPath)
    XCTAssertEqual(CrashNote(decoded)?.reportLocation()?.isReport, false)
  }
}
