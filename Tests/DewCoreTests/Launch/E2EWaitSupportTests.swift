#if DEW_E2E
import AppKit
import QuartzCore
import XCTest
@testable import DewCore

@MainActor
final class E2EWaitSupportTests: XCTestCase {
  // MARK: - Virtual clock

  @MainActor
  private final class FakeClock {
    var nowNs: UInt64 = 10_000_000_000
    var sleepCalls: [TimeInterval] = []
    var onSleep: ((Int, TimeInterval) -> Void)?

    func now() -> UInt64 { nowNs }
    func mediaTime() -> CFTimeInterval { Double(nowNs) / 1e9 }

    func sleep(_ seconds: TimeInterval) async {
      sleepCalls.append(seconds)
      nowNs &+= UInt64(max(0, seconds) * 1e9)
      onSleep?(sleepCalls.count, seconds)
    }
  }

  private struct SimulatedEnvError: Error, Equatable {}
  private struct TransientSampleError: Error, CustomStringConvertible {
    let description = "transient-read-failure"
  }

  // MARK: - Helpers

  private func makeLayerView() -> NSView {
    let view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
    view.wantsLayer = true
    XCTAssertNotNil(view.layer)
    return view
  }

  private func makeFiniteAnimation(duration: CFTimeInterval = 0.25) -> CABasicAnimation {
    let anim = CABasicAnimation(keyPath: "opacity")
    anim.fromValue = 0.0
    anim.toValue = 1.0
    anim.duration = duration
    anim.isRemovedOnCompletion = true
    return anim
  }

  // MARK: - Fixed-sleep telemetry

  func testFixedSleepTrackerAccumulatesAndClampsInvalidSamples() {
    var tracker = E2EFixedSleepTracker()
    XCTAssertEqual(tracker.totalMs, 0)
    XCTAssertEqual(tracker.count, 0)

    tracker.record(elapsedMs: 120.5)
    tracker.record(elapsedMs: 250.25)
    tracker.record(elapsedMs: -10)
    tracker.record(elapsedMs: .nan)
    tracker.record(elapsedMs: .infinity)

    XCTAssertEqual(tracker.count, 5)
    XCTAssertEqual(tracker.totalMs, 370.75, accuracy: 0.001)

    let clamped = E2EFixedSleepTracker(totalMs: -5, count: -2)
    XCTAssertEqual(clamped.totalMs, 0)
    XCTAssertEqual(clamped.count, 0)
  }

  // MARK: - waitUntilStill

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilStillReturnsImmediatelyWhenNoAnimationsExist() async throws {
    let view = makeLayerView()
    let clock = FakeClock()

    try await E2EWait.untilStill(
      "idle view",
      timeout: 1,
      poll: 0.02,
      now: { clock.now() },
      sleep: { await clock.sleep($0) },
      mediaTime: { clock.mediaTime() }
    ) { view }
    XCTAssertTrue(clock.sleepCalls.isEmpty)
  }

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilStillWaitsOutFiniteAnimationAndResumesOnCompletion() async throws {
    let parent = makeLayerView()
    let child = makeLayerView()
    let grandChild = makeLayerView()
    parent.addSubview(child)
    child.addSubview(grandChild)

    // 1. Finite animation directly on the target view.
    child.layer?.add(makeFiniteAnimation(), forKey: "fade-in")
    let clock = FakeClock()
    clock.onSleep = { step, _ in
      if step == 3 { child.layer?.removeAnimation(forKey: "fade-in") }
    }
    try await E2EWait.untilStill(
      "child fade-in",
      timeout: 1,
      poll: 0.02,
      now: { clock.now() },
      sleep: { await clock.sleep($0) },
      mediaTime: { clock.mediaTime() }
    ) { child }
    XCTAssertEqual(clock.sleepCalls.count, 3)

    // 2. Finite animation on an ancestor view.
    parent.layer?.add(makeFiniteAnimation(), forKey: "ancestor-slide")
    let ancestorClock = FakeClock()
    ancestorClock.onSleep = { step, _ in
      if step == 2 { parent.layer?.removeAnimation(forKey: "ancestor-slide") }
    }
    try await E2EWait.untilStill(
      "ancestor slide",
      timeout: 1,
      poll: 0.02,
      now: { ancestorClock.now() },
      sleep: { await ancestorClock.sleep($0) },
      mediaTime: { ancestorClock.mediaTime() }
    ) { child }
    XCTAssertEqual(ancestorClock.sleepCalls.count, 2)

    // 3. Finite animation on a visible descendant view.
    grandChild.layer?.add(makeFiniteAnimation(), forKey: "descendant-pop")
    let descendantClock = FakeClock()
    descendantClock.onSleep = { step, _ in
      if step == 2 { grandChild.layer?.removeAnimation(forKey: "descendant-pop") }
    }
    try await E2EWait.untilStill(
      "descendant pop",
      timeout: 1,
      poll: 0.02,
      now: { descendantClock.now() },
      sleep: { await descendantClock.sleep($0) },
      mediaTime: { descendantClock.mediaTime() }
    ) { child }
    XCTAssertEqual(descendantClock.sleepCalls.count, 2)

    // 4. Finite animation on a standalone sublayer and on layer.mask.
    let sublayer = CALayer()
    child.layer?.addSublayer(sublayer)
    sublayer.add(makeFiniteAnimation(), forKey: "sublayer-move")
    let sublayerClock = FakeClock()
    sublayerClock.onSleep = { step, _ in
      if step == 2 { sublayer.removeAnimation(forKey: "sublayer-move") }
    }
    try await E2EWait.untilStill(
      "sublayer move",
      timeout: 1,
      poll: 0.02,
      now: { sublayerClock.now() },
      sleep: { await sublayerClock.sleep($0) },
      mediaTime: { sublayerClock.mediaTime() }
    ) { child }
    XCTAssertEqual(sublayerClock.sleepCalls.count, 2)

    let mask = CALayer()
    child.layer?.mask = mask
    mask.add(makeFiniteAnimation(), forKey: "mask-wipe")
    let maskClock = FakeClock()
    maskClock.onSleep = { step, _ in
      if step == 2 { mask.removeAnimation(forKey: "mask-wipe") }
    }
    try await E2EWait.untilStill(
      "mask wipe",
      timeout: 1,
      poll: 0.02,
      now: { maskClock.now() },
      sleep: { await maskClock.sleep($0) },
      mediaTime: { maskClock.mediaTime() }
    ) { child }
    XCTAssertEqual(maskClock.sleepCalls.count, 2)
  }

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilStillTracksHeldAnimationsUntilEndTime() async throws {
    let view = makeLayerView()
    let layer = try XCTUnwrap(view.layer)

    // 1. Uncommitted held animation (beginTime == 0) is treated as active.
    let uncommitted = makeFiniteAnimation(duration: 0.25)
    uncommitted.isRemovedOnCompletion = false
    uncommitted.fillMode = .forwards
    uncommitted.beginTime = 0
    layer.add(uncommitted, forKey: "held-uncommitted")

    let uncommittedClock = FakeClock()
    XCTAssertTrue(E2EViewAnimation.hasActiveAnimation(in: view, mediaTime: uncommittedClock.mediaTime()))
    do {
      try await E2EWait.untilStill(
        "uncommitted held animation",
        timeout: 0.06,
        poll: 0.02,
        now: { uncommittedClock.now() },
        sleep: { await uncommittedClock.sleep($0) },
        mediaTime: { uncommittedClock.mediaTime() }
      ) { view }
      XCTFail("expected timeout while uncommitted held animation stays attached")
    } catch let error as E2EWaitTimeout {
      XCTAssertTrue(error.description.contains("held-uncommitted"), error.description)
    }
    layer.removeAnimation(forKey: "held-uncommitted")

    // 2. In-flight held animation with autoreverses, repeatCount, and speed waits until end time, then resumes.
    let inFlightClock = FakeClock()
    let inFlight = makeFiniteAnimation(duration: 0.125)
    inFlight.isRemovedOnCompletion = false
    inFlight.fillMode = .forwards
    inFlight.autoreverses = true
    inFlight.repeatCount = 2
    inFlight.speed = 2
    // cycle = 0.125 * 2 = 0.25, activeSpan = 0.25 * 2 = 0.5, effectiveDuration = 0.5 / 2 = 0.25
    XCTAssertEqual(try XCTUnwrap(E2EViewAnimation.effectiveDuration(of: inFlight)), 0.25, accuracy: 1e-9)
    inFlight.beginTime = layer.convertTime(inFlightClock.mediaTime(), from: nil)
    layer.add(inFlight, forKey: "held-in-flight")

    try await E2EWait.untilStill(
      "held animation finishes",
      timeout: 1,
      poll: 0.0625,
      now: { inFlightClock.now() },
      sleep: { await inFlightClock.sleep($0) },
      mediaTime: { inFlightClock.mediaTime() }
    ) { view }
    XCTAssertEqual(inFlightClock.sleepCalls.count, 4)
    XCTAssertNotNil(layer.animation(forKey: "held-in-flight"))
    layer.removeAnimation(forKey: "held-in-flight")

    // 3. In-flight held animation using repeatDuration.
    let repeatDurClock = FakeClock()
    let repeatDur = makeFiniteAnimation(duration: 0.1)
    repeatDur.isRemovedOnCompletion = false
    repeatDur.fillMode = .both
    repeatDur.repeatDuration = 0.25
    XCTAssertEqual(try XCTUnwrap(E2EViewAnimation.effectiveDuration(of: repeatDur)), 0.25, accuracy: 1e-9)
    repeatDur.beginTime = layer.convertTime(repeatDurClock.mediaTime(), from: nil)
    layer.add(repeatDur, forKey: "held-repeat-duration")

    try await E2EWait.untilStill(
      "held repeatDuration finishes",
      timeout: 1,
      poll: 0.125,
      now: { repeatDurClock.now() },
      sleep: { await repeatDurClock.sleep($0) },
      mediaTime: { repeatDurClock.mediaTime() }
    ) { view }
    XCTAssertEqual(repeatDurClock.sleepCalls.count, 2)
    layer.removeAnimation(forKey: "held-repeat-duration")

    // 4. Finished held animation (localNow >= endTime) is inactive immediately.
    let finishedClock = FakeClock()
    let finished = makeFiniteAnimation(duration: 0.25)
    finished.isRemovedOnCompletion = false
    finished.fillMode = .forwards
    finished.beginTime = layer.convertTime(finishedClock.mediaTime() - 1.0, from: nil)
    layer.add(finished, forKey: "held-finished")

    try await E2EWait.untilStill(
      "already-finished held animation",
      timeout: 1,
      poll: 0.02,
      now: { finishedClock.now() },
      sleep: { await finishedClock.sleep($0) },
      mediaTime: { finishedClock.mediaTime() }
    ) { view }
    XCTAssertTrue(finishedClock.sleepCalls.isEmpty)
    XCTAssertNotNil(layer.animation(forKey: "held-finished"))
    layer.removeAnimation(forKey: "held-finished")

    // 5. One removed on completion but still attached past its end (its window's frames not drawn) is inactive too.
    let lingeringClock = FakeClock()
    let lingering = makeFiniteAnimation(duration: 0.25)
    lingering.beginTime = layer.convertTime(lingeringClock.mediaTime() - 4.0, from: nil)
    layer.add(lingering, forKey: "lingering-slide")
    XCTAssertFalse(E2EViewAnimation.hasActiveAnimation(in: view, mediaTime: lingeringClock.mediaTime()))
    layer.removeAnimation(forKey: "lingering-slide")
  }

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilStillIgnoresInfiniteRepeatingPausedAndHiddenAnimations() async throws {
    let root = makeLayerView()
    let spinnerView = makeLayerView()
    let hiddenView = makeLayerView()
    hiddenView.isHidden = true
    root.addSubview(spinnerView)
    root.addSubview(hiddenView)

    let infiniteCount = makeFiniteAnimation()
    infiniteCount.repeatCount = .infinity
    spinnerView.layer?.add(infiniteCount, forKey: "spinner-inf")

    let maxRepeatCount = makeFiniteAnimation()
    maxRepeatCount.repeatCount = .greatestFiniteMagnitude
    spinnerView.layer?.add(maxRepeatCount, forKey: "spinner-max")

    let infiniteDuration = makeFiniteAnimation()
    infiniteDuration.repeatDuration = .infinity
    spinnerView.layer?.add(infiniteDuration, forKey: "spinner-dur")

    // Core Animation resolves `duration == 0` to the transaction's default 0.25s when copied into a layer,
    // so verify the non-positive duration guard directly on the animation value.
    XCTAssertFalse(E2EViewAnimation.isFinite(makeFiniteAnimation(duration: 0)))
    XCTAssertFalse(E2EViewAnimation.isFinite(makeFiniteAnimation(duration: -0.1)))

    let paused = makeFiniteAnimation()
    paused.speed = 0
    root.layer?.add(paused, forKey: "paused")

    // Hidden descendant view and hidden sublayer finite animations are ignored.
    hiddenView.layer?.add(makeFiniteAnimation(), forKey: "hidden-descendant")
    let hiddenSublayer = CALayer()
    hiddenSublayer.isHidden = true
    root.layer?.addSublayer(hiddenSublayer)
    hiddenSublayer.add(makeFiniteAnimation(), forKey: "hidden-sublayer")

    let clock = FakeClock()
    try await E2EWait.untilStill(
      "loading row stays still",
      timeout: 1,
      poll: 0.02,
      now: { clock.now() },
      sleep: { await clock.sleep($0) },
      mediaTime: { clock.mediaTime() }
    ) { root }
    XCTAssertTrue(clock.sleepCalls.isEmpty)

    // Adding a finite animation alongside the infinite spinner still blocks until the finite one ends.
    root.layer?.add(makeFiniteAnimation(), forKey: "row-reveal")
    XCTAssertTrue(E2EViewAnimation.hasActiveAnimation(in: root, mediaTime: clock.mediaTime()))
    let mixedClock = FakeClock()
    mixedClock.onSleep = { step, _ in
      if step == 2 { root.layer?.removeAnimation(forKey: "row-reveal") }
    }
    try await E2EWait.untilStill(
      "row reveal finishes beside spinner",
      timeout: 1,
      poll: 0.02,
      now: { mixedClock.now() },
      sleep: { await mixedClock.sleep($0) },
      mediaTime: { mixedClock.mediaTime() }
    ) { root }
    XCTAssertEqual(mixedClock.sleepCalls.count, 2)
    XCTAssertNotNil(spinnerView.layer?.animation(forKey: "spinner-inf"))
  }

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilStillTimesOutWithDiagnostics() async {
    let view = makeLayerView()
    view.layer?.add(makeFiniteAnimation(), forKey: "stuck-slide")
    let clock = FakeClock()

    do {
      try await E2EWait.untilStill(
        "slide completes",
        timeout: 0.1,
        poll: 0.02,
        now: { clock.now() },
        sleep: { await clock.sleep($0) },
        mediaTime: { clock.mediaTime() }
      ) { view }
      XCTFail("expected timeout")
    } catch let error as E2EWaitTimeout {
      XCTAssertTrue(error.description.contains("slide completes"), error.description)
      XCTAssertTrue(error.description.contains("stuck-slide"), error.description)
    } catch {
      XCTFail("unexpected error: \(error)")
    }

    let nilClock = FakeClock()
    do {
      try await E2EWait.untilStill(
        "missing view",
        timeout: 0.06,
        poll: 0.02,
        now: { nilClock.now() },
        sleep: { await nilClock.sleep($0) },
        mediaTime: { nilClock.mediaTime() }
      ) { nil }
      XCTFail("expected timeout for nil view")
    } catch let error as E2EWaitTimeout {
      XCTAssertTrue(error.description.contains("view was nil"), error.description)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
  }

  // MARK: - waitUntilSteady

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilSteadyConvergesOnceValueStabilizes() async throws {
    let samples: [Int?] = [nil, 10, 12, 12, nil, 15, 15, 15, 99]
    var index = 0
    let clock = FakeClock()

    let settled = try await E2EWait.untilSteady(
      "frame settles",
      timeout: 2,
      interval: 0.05,
      consecutiveReads: 3,
      now: { clock.now() },
      sleep: { await clock.sleep($0) }
    ) {
      let current = index < samples.count ? samples[index] : samples.last ?? nil
      index += 1
      return current
    }

    XCTAssertEqual(settled, 15)
    // 8 samples read (indices 0...7), so 7 sleep intervals between reads.
    XCTAssertEqual(clock.sleepCalls.count, 7)
  }

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilSteadyTimesOutWhenValueKeepsChangingOrStaysNil() async {
    var counter = 0
    let clock = FakeClock()

    do {
      _ = try await E2EWait.untilSteady(
        "offset settles",
        timeout: 0.2,
        interval: 0.05,
        consecutiveReads: 3,
        now: { clock.now() },
        sleep: { await clock.sleep($0) }
      ) {
        counter += 1
        return counter
      }
      XCTFail("expected timeout while value keeps changing")
    } catch let error as E2EWaitTimeout {
      XCTAssertTrue(error.description.contains("offset settles"), error.description)
      XCTAssertTrue(error.description.contains("value kept changing"), error.description)
    } catch {
      XCTFail("unexpected error: \(error)")
    }

    let nilClock = FakeClock()
    do {
      let _: Int = try await E2EWait.untilSteady(
        "missing value",
        timeout: 0.1,
        interval: 0.05,
        consecutiveReads: 2,
        now: { nilClock.now() },
        sleep: { await nilClock.sleep($0) }
      ) {
        nil
      }
      XCTFail("expected timeout when sample stays nil")
    } catch let error as E2EWaitTimeout {
      XCTAssertTrue(error.description.contains("last sample was nil"), error.description)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
  }

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilSteadyClearsLastErrorAfterGoodSample() async {
    var read = 0
    let clock = FakeClock()

    do {
      _ = try await E2EWait.untilSteady(
        "recovers after error then keeps changing",
        timeout: 0.2,
        interval: 0.05,
        consecutiveReads: 3,
        now: { clock.now() },
        sleep: { await clock.sleep($0) }
      ) {
        read += 1
        if read == 1 { throw TransientSampleError() }
        return read
      }
      XCTFail("expected timeout after changing values")
    } catch let error as E2EWaitTimeout {
      XCTAssertTrue(error.description.contains("value kept changing"), error.description)
      XCTAssertFalse(error.description.contains("transient-read-failure"), error.description)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
  }

  // not timing: uses FakeClock virtual time, no real clock waits
  func testWaitUntilSteadyRethrowsMatchingErrorsImmediately() async {
    let clock = FakeClock()
    do {
      let _: Int = try await E2EWait.untilSteady(
        "env blocked sample",
        timeout: 5,
        interval: 0.05,
        now: { clock.now() },
        sleep: { await clock.sleep($0) },
        rethrowIf: { $0 is SimulatedEnvError }
      ) {
        throw SimulatedEnvError()
      }
      XCTFail("expected SimulatedEnvError")
    } catch is SimulatedEnvError {
      XCTAssertTrue(clock.sleepCalls.isEmpty)
    } catch {
      XCTFail("unexpected error: \(error)")
    }
  }
}
#endif
