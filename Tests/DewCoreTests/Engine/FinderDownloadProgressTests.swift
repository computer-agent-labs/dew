import XCTest
@testable import DewCore

/// Finder's progress bar on a file being downloaded (`FinderDownloadProgress`), against a recording publisher.
@MainActor
final class FinderDownloadProgressTests: XCTestCase {
  private final class Recorder: FinderProgressPublisher {
    var published: [Progress] = []
    var unpublished: [Progress] = []
    func publish(_ progress: Progress) { published.append(progress) }
    func unpublish(_ progress: Progress) { unpublished.append(progress) }
  }

  private let part = URL(fileURLWithPath: "/tmp/dl/bill.pdf.crdownload")

  func testPublishedOnceUpdatedThenTakenDownOnce() throws {
    let recorder = Recorder()
    let finder = FinderDownloadProgress(publisher: recorder) {}
    finder.update(file: part, received: 0, total: -1)
    let progress = try XCTUnwrap(recorder.published.first)
    XCTAssertEqual(progress.fileURL, part)
    XCTAssertEqual(progress.fileOperationKind, .downloading)
    XCTAssertEqual(progress.kind, .file)
    XCTAssertTrue(progress.isCancellable, "Finder's ✕ cancels")
    XCTAssertFalse(progress.isPausable)
    XCTAssertTrue(progress.isIndeterminate, "size unknown")
    finder.update(file: part, received: 500, total: 2000)
    finder.update(file: part, received: 1500, total: 2000)
    XCTAssertEqual(recorder.published.count, 1, "published once")
    XCTAssertEqual(progress.completedUnitCount, 1500)
    XCTAssertEqual(progress.totalUnitCount, 2000)
    finder.end()
    finder.end()
    XCTAssertEqual(recorder.unpublished.map { $0 === progress }, [true], "taken down once")
    XCTAssertNil(progress.cancellationHandler, "its ✕ no longer reaches the download")
    finder.update(file: part, received: 2000, total: 2000)
    XCTAssertEqual(recorder.published.count, 1, "nothing shows it again (a flagged file, a rename, an end)")
  }

  func testItsProgressHasNoParent() {
    let recorder = Recorder()
    let finder = FinderDownloadProgress(publisher: recorder) {}
    let current = Progress(totalUnitCount: 1)
    current.becomeCurrent(withPendingUnitCount: 1)
    finder.update(file: part, received: 10, total: 20)
    // Joined, the current one would read 0.5 now (the download's 10 of 20).
    XCTAssertEqual(current.fractionCompleted, 0, "the download's progress didn't join the current one")
    current.resignCurrent()
  }

  func testEndedBeforeAnyUpdateNeverPublishes() {
    let recorder = Recorder()
    let finder = FinderDownloadProgress(publisher: recorder) {}
    finder.end()
    finder.update(file: part, received: 10, total: 20)
    XCTAssertTrue(recorder.published.isEmpty && recorder.unpublished.isEmpty)
  }

  func testFindersCancelCancelsTheDownload() async throws {
    let recorder = Recorder()
    let cancelled = expectation(description: "the download is cancelled")
    let finder = FinderDownloadProgress(publisher: recorder) { cancelled.fulfill() }
    finder.update(file: part, received: 10, total: 20)
    try XCTUnwrap(recorder.published.first).cancel()
    await fulfillment(of: [cancelled], timeout: 5)
  }
}
