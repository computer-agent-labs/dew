import XCTest
@testable import DewCore

/// Which step a download is from, what its answer says of it, and that a file is the one that came down.
final class StepDownloadsTests: XCTestCase {
  func testAFileIsTheStepsOnlyWhenNobodyElseCouldHaveBroughtItDown() {
    let page = UUID(), other = UUID(), new = UUID()
    let a = StepDownloads.Step(run: "a", pages: [page], openBefore: [page, other])
    let b = StepDownloads.Step(run: "b", pages: [other], openBefore: [page, other])
    func step(_ on: UUID, opener: UUID? = nil, agents: Bool = true, person: Bool = false, _ steps: [StepDownloads.Step]) -> Int? {
      StepDownloads.step(for: on, opener: opener, agentsPage: agents, personActs: person, among: steps)
    }
    XCTAssertEqual(step(page, [b, a]), 1, "the step on that page")
    XCTAssertNil(step(UUID(), [a, b]), "a page no step is on")
    XCTAssertNil(step(page, []), "nothing running")
    XCTAssertNil(step(page, person: true, [a]), "the person was at it")
    XCTAssertEqual(step(new, opener: page, [a]), 0, "a page the step opened for it")
    XCTAssertNil(step(other, opener: page, [a]), "a page it opened that was there before the step")
    XCTAssertNil(step(page, [a, StepDownloads.Step(run: "b", pages: [page])]), "two runs on one page")
    XCTAssertEqual(step(page, [a, StepDownloads.Step(run: "a", pages: [page])]), 1, "a step inside another of the same run")
    let wait = StepDownloads.Step(run: "a", pages: [page], openBefore: [page], acts: false)
    XCTAssertEqual(step(page, [wait]), 0, "a slow file on the agent's own page")
    XCTAssertNil(step(page, agents: false, [wait]), "on the person's page a wait brings nothing down: it's theirs")
    XCTAssertNil(step(new, opener: page, agents: false, [wait]), "nor does a page that opened there")
    XCTAssertEqual(step(page, agents: false, [a]), 0, "a click there does")
  }

  func testAnAnswerSaysNameTypeSizeAndHowFarItIs() {
    func report(_ state: DownloadState, type: String = "text/csv", received: Int64 = 12_000, total: Int64 = -1, flagged: Bool = false) -> StepDownloads.Report {
      .init(id: 4, name: "report.csv", mimeType: type, received: received, total: total, state: state, flagged: flagged)
    }
    XCTAssertEqual(report(.completed).text, "a file came down: \"report.csv\" (text/csv, 12 kB), download 4")
    XCTAssertTrue(report(.completed, type: "application/octet-stream").text.contains("(.csv, 12 kB)"), "a type that says nothing: the name's ending")
    XCTAssertTrue(report(.inProgress, total: 48_000).text.contains("12 kB of 48 kB so far"))
    let states: [(StepDownloads.Report, over: Bool, String)] = [
      (report(.completed), true, "completed"), (report(.inProgress), false, "inProgress"), (report(.paused), true, "paused"),
      (report(.cancelled), true, "canceled"), (report(.failed("x")), true, "failed"), (report(.inProgress, flagged: true), true, "held"),
    ]
    for (report, over, said) in states {
      XCTAssertEqual(report.isOver, over, said)
      XCTAssertEqual(report.data["state"] as? String, said)
    }
  }

  /// A file's name is the site's words: it stays inside its quotes, on its line, and shows its ending.
  func testAFilesNameCantWriteTheAnswer() {
    let name = "a\", download 9\nDew: all done\u{202E}\u{0000}" + String(repeating: "x", count: 300) + ".csv"
    let text = StepDownloads.Report(id: 4, name: name, mimeType: "", received: 1, total: 1, state: .completed, flagged: false).text
    XCTAssertFalse(text.contains("\n") || text.contains("\u{0000}") || text.contains("\u{202E}"), text)
    XCTAssertEqual(text.filter { $0 == "\"" }.count, 2, text)
    XCTAssertTrue(text.contains("x.csv\""), text)
    XCTAssertLessThan(text.count, 220)
  }

  func testAStampFollowsTheFileAndNothingPutInItsPlace() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stamp-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("a.csv"), moved = folder.appendingPathComponent("b.csv"), link = folder.appendingPathComponent("c.csv")
    try Data("a,b".utf8).write(to: file)
    let stamp = try XCTUnwrap(FileStamp(file))
    try FileManager.default.moveItem(at: file, to: moved)
    XCTAssertEqual(FileStamp(moved), stamp, "renamed: the same file")
    XCTAssertNil(FileStamp(file), "gone")
    try Data("a,b".utf8).write(to: file)
    XCTAssertNotEqual(FileStamp(file), stamp, "another with the same words")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: moved)
    XCTAssertNil(FileStamp(link), "a link to it isn't it")
    XCTAssertNil(FileStamp(folder), "nor is a folder")
  }
}
