import Foundation
import XCTest
@testable import DewCore

/// Every animation 25 % shorter (`Motion`, 17 Nov 2026), kept that way: an animation in Sources with a length of its
/// own goes through `AnimationPolicy` or a `Motion` helper, or says why it plays as designed (`// motion: <why>`, on
/// its line or the one above: loops, the first-launch intro). And the first-launch intro takes nothing from `Motion`.
@MainActor
final class MotionCoverageTests: XCTestCase {
  static let sources: URL =
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources")

  /// The first-launch intro's files: they must not mention `Motion` or animate through the policy.
  static let introFiles = [
    "DewApp/Onboarding/GlassIntro.swift", "DewApp/Onboarding/GlassIntroShader.swift", "DewApp/Onboarding/SignInIntroShader.swift",
    "DewApp/Onboarding/Intro/IntroStage.swift", "DewApp/Onboarding/Intro/SignInIntro.swift", "DewApp/Account/SignInCard.swift",
    "DewCore/Onboarding/FirstLaunchIntro.swift", "DewCore/Onboarding/IntroTiming.swift",
  ]
  /// Test and dev-only code (E2E suites, UI scenarios' clips) isn't what people see; the logs' `duration` is a
  /// request's; Safari's page after Sign in with Apple plays the intro's sunrise (as designed).
  static let skipped = ["DewApp/Testing/", "DewApp/DevTools/", "DewCore/Control/DewLogs.swift", "DewCore/Backend/AppleReturnPage.swift"]

  /// Lines that give an animation a length of their own.
  static let lengthPatterns: [NSRegularExpression] = [
    #"\bwithAnimation\((?!nil\b)"#,                              // a raw withAnimation
    #"\.animation\(\s*\."#,                                      // .animation(.easeOut(…)…)
    #"\b(duration|beginTime)\s*=\s*(0?\.[0-9]+|[1-9][0-9.]*)"#,  // CA / NSAnimationContext lengths (0 is no animation)
    #"Keyframe\([^)]*duration:\s*[0-9.]"#,                       // keyframe tracks
    #"\.(duration|beginTime)\s*=\s*(?!0\s*$)[A-Za-z(]"#,           // CA lengths from a named value
    #"(transition|animation(-delay|-duration)?)\s*:[^;\"]*[0-9.]+m?s\b"#,  // CSS in a page Dew draws on
  ].map { try! NSRegularExpression(pattern: $0) }
  static let through = try! NSRegularExpression(pattern: #"Motion\.|AnimationPolicy|animationPolicy\(|policy\(|// motion:|/\* motion:"#)

  static func matches(_ regex: NSRegularExpression, _ line: String) -> Bool {
    regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
  }

  static func swiftFiles() throws -> [(path: String, text: String)] {
    let root = sources.path + "/"
    let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
    var out: [(String, String)] = []
    while let relative = walker.nextObject() as? String {
      guard relative.hasSuffix(".swift") else { continue }
      out.append((relative, try String(contentsOfFile: root + relative, encoding: .utf8)))
    }
    return out
  }

  func testEveryAnimationLengthGoesThroughMotionOrSaysWhy() throws {
    let files = try Self.swiftFiles()
    XCTAssertGreaterThan(files.count, 500, "Sources at \(Self.sources.path)")
    var bypass: [String] = []
    var scanned = 0
    for (path, text) in files where !Self.skipped.contains(where: path.hasPrefix) && !Self.introFiles.contains(path) {
      let lines = text.components(separatedBy: "\n")
      for (i, line) in lines.enumerated() {
        let code = line.components(separatedBy: "//").first ?? line
        guard Self.lengthPatterns.contains(where: { Self.matches($0, code) }) else { continue }
        scanned += 1
        let above = i > 0 ? lines[i - 1] : ""
        if Self.matches(Self.through, line) || above.contains("// motion:") || above.contains("/* motion:") { continue }
        bypass.append("\(path):\(i + 1): \(line.trimmingCharacters(in: .whitespaces))")
      }
    }
    XCTAssertGreaterThan(scanned, 60, "the scan found the app's animations")
    XCTAssertEqual(bypass, [], """
      An animation with its own length that skips the app's (Motion.factor): give it to `animationWrapper` / \
      `withAppAnimation`, or wrap it in `Motion.scaled(_:)` / `Motion.duration(_:)` / `Motion.response(_:)`; for a loop or \
      anything that must play as designed, add `// motion: <why>` above it.
      """)
  }

  func testTheFirstLaunchIntroTakesNothingFromMotion() throws {
    let files = Dictionary(uniqueKeysWithValues: try Self.swiftFiles().map { ($0.path, $0.text) })
    for path in Self.introFiles {
      let text = try XCTUnwrap(files[path], "\(path) exists")
      XCTAssertFalse(text.contains("Motion."), "\(path) mentions Motion")
      for helper in ["animationWrapper(", "withAppAnimation(", "AnimationPolicy.app(", "animationPolicy("] {
        XCTAssertFalse(text.contains(helper), "\(path) animates through the policy (\(helper)), which plays at Motion's length")
      }
    }
  }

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
