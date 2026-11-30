import XCTest
@testable import DewCore

/// The first-launch intro deliberately takes nothing from `Motion`, so it's left exactly as designed: it plays the
/// same at every length. That every other animation length goes through `Motion` or says why, and that the
/// intro's files never mention it, are source-text rules in `make lint` (scripts/lint.py, rule 16).
@MainActor
final class MotionCoverageTests: XCTestCase {
  /// The intro's timeline, recorded with the app at the unscaled length (× 1) and at × 0.75 (and with animations off,
  /// Reduce Motion): the same frames at the same times, the same timings and fade.
  func testTheFirstLaunchIntroPlaysTheSameAtEveryLength() {
    let saved = (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app)
    defer { (Motion.factor, Motion.reduceMotionOverride, AnimationPolicy.app) = saved }
    func record() -> (timing: IntroTiming, fade: Double, frames: [IntroFrame], story: [Double]) {
      let clock = FirstLaunchIntroClock(timing: .current)
      let times = stride(from: 0.0, through: 20, by: 0.05).map { $0 }
      return (.current, FirstLaunchIntro.fadeDuration, times.map { clock.frame(rippleTime: $0) }, times.map { clock.storyTime($0) })
    }
    AnimationPolicy.app = .enabled
    Motion.reduceMotionOverride = false
    Motion.factor = 1
    let today = record()
    for (factor, reduce, policy) in [(0.75, false, AnimationPolicy.enabled), (0.75, true, .enabled), (0.75, false, .disabled)] {
      Motion.factor = factor
      Motion.reduceMotionOverride = reduce
      AnimationPolicy.app = policy
      let now = record()
      XCTAssertEqual(now.timing, today.timing, "factor \(factor), reduce \(reduce), animations \(policy.enabled): its timings")
      XCTAssertEqual(now.fade, today.fade)
      XCTAssertEqual(now.frames, today.frames, "its frames at every time")
      XCTAssertEqual(now.story, today.story, "its story clock")
    }
  }
}
