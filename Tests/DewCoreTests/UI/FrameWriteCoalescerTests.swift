import XCTest
@testable import DewCore

/// The theme picker's once-a-frame save (`FrameWriteCoalescer`): a drag's moves are saved at about once a frame, the
/// newest waiting move wins, and letting go saves the last move at once.
@MainActor
final class FrameWriteCoalescerTests: XCTestCase {
  private var clock: TimeInterval = 100
  private var scheduled: [(at: TimeInterval, work: @MainActor () -> Void)] = []
  private var written: [Int] = []
  /// When each save ran.
  private var writeTimes: [TimeInterval] = []
  private let frame: TimeInterval = 1.0 / 120
  /// How late a scheduled save runs (the main thread busy repainting).
  private var lateness: TimeInterval = 0

  private func makeCoalescer() -> FrameWriteCoalescer<Int> {
    FrameWriteCoalescer(now: { [unowned self] in clock },
                        frameInterval: { [unowned self] in frame },
                        schedule: { [unowned self] delay, work in scheduled.append((clock + delay + lateness, work)) })
  }

  private func submit(_ coalescer: FrameWriteCoalescer<Int>, _ value: Int) {
    coalescer.submit(value) { [unowned self] in
      written.append($0)
      writeTimes.append(clock)
    }
  }

  /// Moves the clock on, running what came due.
  private func advance(_ seconds: TimeInterval) {
    clock += seconds
    let due = scheduled.filter { $0.at <= clock + 1e-9 }
    scheduled.removeAll { $0.at <= clock + 1e-9 }
    due.forEach { $0.work() }
  }

  func testFirstMoveIsSavedAtOnce() {
    let coalescer = makeCoalescer()
    submit(coalescer, 1)
    XCTAssertEqual(written, [1])
    XCTAssertTrue(scheduled.isEmpty)
  }

  func testMovesWithinAFrameSaveOnlyTheNewestAtTheNextFrame() {
    let coalescer = makeCoalescer()
    submit(coalescer, 1)
    advance(frame / 4)
    submit(coalescer, 2)
    advance(frame / 4)
    submit(coalescer, 3)
    XCTAssertEqual(written, [1], "nothing more inside the frame")
    XCTAssertEqual(scheduled.count, 1, "one save waits")
    advance(frame / 2)
    XCTAssertEqual(written, [1, 3], "the newest move, one frame after the first")
    XCTAssertFalse(coalescer.isWaiting)
  }

  func testAtMostOneSaveAFrameOverAFastDrag() {
    let coalescer = makeCoalescer()
    // 4 moves a frame for 30 frames.
    for value in 0..<120 {
      submit(coalescer, value)
      advance(frame / 4)
    }
    coalescer.flush()
    XCTAssertEqual(written.last, 119, "the last move is saved")
    XCTAssertLessThanOrEqual(written.count, 32, "about one save a frame, not one a move")
    XCTAssertEqual(written, written.sorted(), "saves keep the moves' order")
  }

  func testLateFrameSavesStillKeepOneSaveAFrame() {
    lateness = frame * 0.3
    let coalescer = makeCoalescer()
    // 4 moves a frame for 60 frames, every scheduled save running 0.3 frame late.
    for value in 0..<240 {
      submit(coalescer, value)
      advance(frame / 4)
    }
    XCTAssertGreaterThanOrEqual(written.count, 58, "the lateness mustn't add up: still about one save a frame")
    XCTAssertLessThanOrEqual(written.count, 62)
  }

  func testAMoveRightAfterALateSaveWaitsForTheNextFrame() {
    let coalescer = makeCoalescer()
    for late in [0.6, 0.8, 0.9] {
      lateness = frame * late
      written = []
      writeTimes = []
      for value in 0..<240 {
        submit(coalescer, value)
        advance(frame / 4)
      }
      advance(frame * 3)
      let gaps = zip(writeTimes, writeTimes.dropFirst()).map { $1 - $0 }
      XCTAssertFalse(gaps.contains { $0 < frame / 2 }, "\(late) frame late: never two saves in one frame")
      XCTAssertGreaterThanOrEqual(written.count, 58, "\(late) frame late: still about one save a frame")
    }
  }

  func testLettingGoSavesTheLastMoveAtOnceAndTheFrameSaveDoesNothingMore() {
    let coalescer = makeCoalescer()
    submit(coalescer, 1)
    advance(frame / 3)
    submit(coalescer, 2)
    coalescer.flush()
    XCTAssertEqual(written, [1, 2])
    advance(frame)
    XCTAssertEqual(written, [1, 2], "the scheduled save found nothing left")
  }

  func testCancelDropsTheWaitingMove() {
    let coalescer = makeCoalescer()
    submit(coalescer, 1)
    advance(frame / 3)
    submit(coalescer, 2)
    coalescer.cancel()
    advance(frame)
    XCTAssertEqual(written, [1])
    coalescer.flush()
    XCTAssertEqual(written, [1])
  }

  func testAMoveAfterAQuietFrameIsSavedAtOnce() {
    let coalescer = makeCoalescer()
    submit(coalescer, 1)
    advance(frame * 2)
    submit(coalescer, 2)
    XCTAssertEqual(written, [1, 2])
  }
}
