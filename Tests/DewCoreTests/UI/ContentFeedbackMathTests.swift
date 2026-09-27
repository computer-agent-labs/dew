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

  // MARK: Wallpaper

  func testWallpaperPickByDayOfYear() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let urls = (0..<3).map { URL(fileURLWithPath: "/w/\($0).heic") }
    let jan1 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12)))
    let jan2 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 2, hour: 12)))
    let jan4 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 1, day: 4, hour: 12)))
    XCTAssertEqual(DailyWallpaper.pick(from: urls, on: jan1, calendar: calendar), urls[0])
    XCTAssertEqual(DailyWallpaper.pick(from: urls, on: jan2, calendar: calendar), urls[1])
    XCTAssertEqual(DailyWallpaper.pick(from: urls, on: jan4, calendar: calendar), urls[0])
    XCTAssertNil(DailyWallpaper.pick(from: [], on: jan1, calendar: calendar))
  }

  func testWallpaperDecodeSizeCoversScaledToFill() {
    let square = CGSize(width: 6016, height: 6016)
    // Square image: the screen's long edge.
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: square, screens: [CGSize(width: 3024, height: 1964)]), 3024)
    // Largest of several screens; never more than the image.
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: square, screens: [CGSize(width: 3024, height: 1964), CGSize(width: 5120, height: 2880)]), 5120)
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: square, screens: [CGSize(width: 12288, height: 6912)]), 6016)
    // 16:10 landscape image in a window as tall as a 3024×1964 screen: 1964 × 1.6 = 3142.4 → 3143.
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: CGSize(width: 6400, height: 4000), screens: [CGSize(width: 3024, height: 1964)]), 3143)
    // Portrait image: max(h, w·a) = max(1964, 3024 × 1.5).
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: CGSize(width: 4000, height: 6000), screens: [CGSize(width: 3024, height: 1964)]), 4536)
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: square, screens: []), 3840)
    // Capped (memory): a 6K screen doesn't get the full 6016² picture.
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: square, screens: [CGSize(width: 6016, height: 3384)], cap: 3840), 3840)
    XCTAssertEqual(DailyWallpaper.decodeLongEdge(image: .zero, screens: [CGSize(width: 100, height: 100)]), 0)
  }

  func testWallpaperCandidatesAreTopLevelImagesSorted() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("wallpapers-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("Solid Colors"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    for name in ["b.heic", "A.jpg", "c.madesktop", ".hidden.heic", "Solid Colors/x.png", "d.PNG"] {
      try Data([0]).write(to: dir.appendingPathComponent(name))
    }
    let names = DailyWallpaper.candidates(in: dir).map(\.lastPathComponent)
    XCTAssertEqual(names, ["A.jpg", "b.heic", "d.PNG"])
    XCTAssertEqual(DailyWallpaper.candidates(in: dir.appendingPathComponent("missing")), [])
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
    XCTAssertEqual(PromptCopy.rows(for: Set<MediaCaptureKind>([.screenVideo, .screenAudio])).count, 1)
    XCTAssertTrue(PromptCopy.isScreenShare([.screenVideo]))
    XCTAssertFalse(PromptCopy.isScreenShare([.camera, .microphone]))
    for kind in PermissionKind.allCases { XCTAssertTrue(PromptCopy.permissionOrder.contains(kind), kind.rawValue) }
  }

  func testHostAndAppName() {
    XCTAssertEqual(PromptCopy.host(URL(string: "https://www.zoom.us/j/1")), "zoom.us")
    XCTAssertEqual(PromptCopy.host(nil), "This website")
    XCTAssertEqual(PromptCopy.appName(bundleExecutable: "zoom.us", bundleURL: nil), "zoom.us")
    XCTAssertEqual(PromptCopy.appName(bundleExecutable: nil, bundleURL: URL(fileURLWithPath: "/Applications/Slack.app")), "Slack")
    XCTAssertNil(PromptCopy.appName(bundleExecutable: nil, bundleURL: nil))
  }
}
