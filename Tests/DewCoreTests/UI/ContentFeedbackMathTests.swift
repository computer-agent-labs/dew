import XCTest
@testable import DewCore

final class ContentFeedbackMathTests: XCTestCase {
  // MARK: Find in page

  func testFindLabel() {
    XCTAssertNil(FindInPageCopy.matchLabel(for: nil))
    XCTAssertEqual(FindInPageCopy.matchLabel(for: FindResult(matchCount: 0, activeMatchOrdinal: 0, isFinal: true)), "No matches")
    XCTAssertEqual(FindInPageCopy.matchLabel(for: FindResult(matchCount: 12, activeMatchOrdinal: 3, isFinal: true)), "3 of 12 matches")
    XCTAssertEqual(FindInPageCopy.matchLabel(for: FindResult(matchCount: 1000, activeMatchOrdinal: 1000, isFinal: true)), "1000 of 1000 matches")
    XCTAssertEqual(FindInPageCopy.matchLabel(for: FindResult(matchCount: 1001, activeMatchOrdinal: 1, isFinal: true)), "More than 1000 matches")
    // Intermediate Chromium results can carry ordinal −1 / 0.
    XCTAssertEqual(FindInPageCopy.matchLabel(for: FindResult(matchCount: 4, activeMatchOrdinal: -1, isFinal: false)), "1 of 4 matches")
  }

  func testFindStepping() {
    XCTAssertFalse(FindInPageCopy.canStep(nil))
    XCTAssertFalse(FindInPageCopy.canStep(FindResult(matchCount: 0, activeMatchOrdinal: 0, isFinal: true)))
    XCTAssertTrue(FindInPageCopy.canStep(FindResult(matchCount: 2, activeMatchOrdinal: 1, isFinal: true)))
  }

  // MARK: Toast stack

  func testToastDepthAtRest() {
    // 4 toasts, oldest first: positions 3, 2, 1, 0.
    XCTAssertEqual(ToastStackLayout.position(index: 0, count: 4), 3)
    XCTAssertEqual(ToastStackLayout.scale(position: 0, hovered: false), 1)
    XCTAssertEqual(ToastStackLayout.scale(position: 2, hovered: false), 0.9, accuracy: 1e-9)
    XCTAssertEqual(ToastStackLayout.opacity(position: 2, hovered: false), 0.9, accuracy: 1e-9)
    XCTAssertEqual(ToastStackLayout.opacity(position: 3, hovered: false), 0)
    XCTAssertEqual(ToastStackLayout.peekAmount(position: 1), 8)
    XCTAssertEqual(ToastStackLayout.peekAmount(position: 2), 4)
    XCTAssertEqual(ToastStackLayout.peekAmount(position: 3), 0)
    XCTAssertEqual(ToastStackLayout.peekAmount(position: 5), -5)
    // Card just behind the front one peeks 8 · 0.95 above it.
    XCTAssertEqual(ToastStackLayout.bottomPadding(index: 2, count: 4, hovered: false, height: 80), 8 * 0.95 - 80, accuracy: 1e-9)
    XCTAssertEqual(ToastStackLayout.bottomPadding(index: 3, count: 4, hovered: false, height: 80), 0)
  }

  func testToastFanOutOnHover() {
    XCTAssertEqual(ToastStackLayout.scale(position: 4, hovered: true), 1)
    XCTAssertEqual(ToastStackLayout.opacity(position: 4, hovered: true), 1)
    XCTAssertEqual(ToastStackLayout.bottomPadding(index: 0, count: 3, hovered: true, height: 80), 10)
    XCTAssertEqual(ToastStackLayout.bottomPadding(index: 2, count: 3, hovered: true, height: 80), 0)
  }

  // MARK: Relative time

  func testRelativeTime() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    XCTAssertEqual(RelativeTimeCopy.string(for: now.addingTimeInterval(-30), now: now), "a few seconds ago")
    let twoHours = RelativeTimeCopy.string(for: now.addingTimeInterval(-7200), now: now, locale: Locale(identifier: "en_US"))
    XCTAssertTrue(twoHours.contains("2 hr"), twoHours)
  }

  // MARK: Prompts

  func testAlertTitle() {
    let origin = URL(string: "https://www.example.com/x")
    XCTAssertEqual(PromptCopy.alertTitle(tabTitle: "My page", origin: origin), "My page")
    XCTAssertEqual(PromptCopy.alertTitle(tabTitle: "www.example.com", origin: origin), "example.com")
    XCTAssertEqual(PromptCopy.alertTitle(tabTitle: nil, origin: origin), "example.com")
    XCTAssertEqual(PromptCopy.alertTitle(tabTitle: nil, origin: nil), "This website wants to tell you something.")
  }

  func testPermissionCopy() {
    XCTAssertEqual(PromptCopy.permissionText(for: [.notifications]), "This website would like to show alerts in Notification Centre.")
    XCTAssertEqual(PromptCopy.permissionText(for: [.geolocation]), "This website would like to:")
    XCTAssertEqual(PromptCopy.rows(for: [PermissionKind.microphone, .camera]).map(\.icon), ["camera.fill", "mic.fill"])
    XCTAssertEqual(PromptCopy.permissionIcon(for: [.geolocation]), "location.fill")
    XCTAssertEqual(PromptCopy.rows(for: [PermissionKind.loopbackNetwork]).map(\.label), ["Connect to apps running on your Mac"])
    XCTAssertEqual(PromptCopy.rows(for: Set<MediaCaptureKind>([.screenVideo, .screenAudio])).count, 1)
    XCTAssertTrue(PromptCopy.isScreenShare([.screenVideo]))
    XCTAssertFalse(PromptCopy.isScreenShare([.camera, .microphone]))
    for kind in PermissionKind.allCases { XCTAssertTrue(PromptCopy.permissionOrder.contains(kind), kind.rawValue) }
  }

  func testPromptAnswersKeepOnlyWhatTheySay() {
    // "Remember for this site" off: an Allow is this visit only (Chrome's "Allow this time"), a refusal asks again.
    // Where Chrome can't grant once, an Allow is kept, so it says "Always allow", and the refusal keeps nothing.
    typealias Row = (answers: PromptCopy.Answers, allow: String, refuse: String, toggle: Bool, refusal: PermissionDecision)
    let rows: [(String, Row)] = [
      ("location", (PromptCopy.permissionAnswers(canAllowOnce: true), "Allow", "Don't allow", true, .deny)),
      ("notifications, clipboard", (PromptCopy.permissionAnswers(canAllowOnce: false), "Always allow", "Not now", false, .dismiss)),
      ("camera", (PromptCopy.mediaAnswers(screenShare: false, canAllowOnce: true, isPrivate: false), "Allow", "Don't allow", true, .deny)),
      ("camera, private", (PromptCopy.mediaAnswers(screenShare: false, canAllowOnce: true, isPrivate: true), "Allow", "Don't allow", true, .deny)),
      ("camera, older engine", (PromptCopy.mediaAnswers(screenShare: false, canAllowOnce: false, isPrivate: false), "Always allow", "Not now", false, .dismiss)),
      ("camera, older engine, private", (PromptCopy.mediaAnswers(screenShare: false, canAllowOnce: false, isPrivate: true), "Allow", "Not now", false, .dismiss)),
      ("screen", (PromptCopy.mediaAnswers(screenShare: true, canAllowOnce: false, isPrivate: false), "Allow", "Don't allow", true, .deny)),
    ]
    for (name, row) in rows {
      XCTAssertEqual(row.answers.allowTitle, row.allow, name)
      XCTAssertEqual(row.answers.refuseTitle, row.refuse, name)
      XCTAssertEqual(row.answers.asksRemember, row.toggle, name)
      XCTAssertEqual(row.answers.refusal, row.refusal, name)
      for toggle in [false, true] {
        XCTAssertEqual(row.answers.remember(allow: true, toggle: toggle), row.toggle ? toggle : true, "\(name): Allow")
        XCTAssertEqual(row.answers.remember(allow: false, toggle: toggle), row.toggle ? toggle : false, "\(name): refusal")
      }
    }
  }

  func testHostAndAppName() {
    XCTAssertEqual(PromptCopy.host(URL(string: "https://www.zoom.us/j/1")), "zoom.us")
    XCTAssertEqual(PromptCopy.host(nil), "This website")
    // Finder's name, not the executable's ("Code", "steam_osx"); ".app" dropped when Finder shows extensions.
    XCTAssertEqual(PromptCopy.appName(displayName: "Visual Studio Code", bundleURL: nil), "Visual Studio Code")
    XCTAssertEqual(PromptCopy.appName(displayName: "Steam.app", bundleURL: nil), "Steam")
    XCTAssertEqual(PromptCopy.appName(displayName: nil, bundleURL: URL(fileURLWithPath: "/Applications/Slack.app")), "Slack")
    XCTAssertEqual(PromptCopy.appName(displayName: "", bundleURL: URL(fileURLWithPath: "/Applications/Slack.app")), "Slack")
    XCTAssertNil(PromptCopy.appName(displayName: nil, bundleURL: nil))
  }
}
