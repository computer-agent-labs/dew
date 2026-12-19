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
    // An engine that can't count says whether there's a match, never a made-up "1 of 1".
    XCTAssertEqual(FindInPageCopy.matchLabel(for: FindResult(matchCount: 1, activeMatchOrdinal: 1, isFinal: true, isCounted: false)), "Found")
    XCTAssertEqual(FindInPageCopy.matchLabel(for: FindResult(matchCount: 0, activeMatchOrdinal: 0, isFinal: true, isCounted: false)), "No matches")
  }

  func testFindStepping() {
    XCTAssertFalse(FindInPageCopy.canStep(nil))
    XCTAssertFalse(FindInPageCopy.canStep(FindResult(matchCount: 0, activeMatchOrdinal: 0, isFinal: true)))
    XCTAssertTrue(FindInPageCopy.canStep(FindResult(matchCount: 2, activeMatchOrdinal: 1, isFinal: true)))
    XCTAssertTrue(FindInPageCopy.canStep(FindResult(matchCount: 1, activeMatchOrdinal: 1, isFinal: true, isCounted: false)))
  }

  // MARK: Toast stack

  func testToastPlacementKeepsClearOfComposers() {
    let window = CGSize(width: 1710, height: 1004)
    let height: CGFloat = 70
    // No composer, or one beside the stack: where it always was.
    XCTAssertEqual(ToastPlacement.lift(in: window, cardsHeight: height, avoiding: []), 0)
    let beside = CGRect(x: 1300, y: 900, width: 360, height: 90)
    XCTAssertEqual(ToastPlacement.lift(in: window, cardsHeight: height, avoiding: [beside]), 0)
    XCTAssertEqual(ToastPlacement.cardsFrame(in: window, cardsHeight: height), CGRect(x: 680, y: 1004 - 13 - 70, width: 350, height: 70))
    // The hub's composer at the bottom of its card (the squircle at x 677): the cards sit the usual gap above its top.
    let composer = CGRect(x: 660, y: 890, width: 720, height: 96)
    let lift = ToastPlacement.lift(in: window, cardsHeight: height, avoiding: [composer])
    let cards = ToastPlacement.cardsFrame(in: window, cardsHeight: height, lift: lift)
    XCTAssertFalse(cards.intersects(composer))
    XCTAssertEqual(cards.maxY, composer.minY - 13, accuracy: 1e-9)
    // Taller (fanned out, Clear all) and two composers stacked: clear of both.
    let above = CGRect(x: 700, y: 760, width: 300, height: 100)
    let tall = ToastPlacement.cardsFrame(in: window, cardsHeight: 200,
                                         lift: ToastPlacement.lift(in: window, cardsHeight: 200, avoiding: [composer, above]))
    XCTAssertFalse(tall.intersects(composer) || tall.intersects(above))
    // No toast: nothing to move.
    XCTAssertEqual(ToastPlacement.lift(in: window, cardsHeight: 0, avoiding: [composer]), 0)
  }

  func testToastPlacementKeepsClearOfTheChipsWithTheComposer() {
    let window = CGSize(width: 1710, height: 1004)
    let composer = CGRect(x: 660, y: 890, width: 720, height: 96)
    // Chips shown above it: one area with the composer (their union), the cards the usual gap above the chips' top.
    let chips = CGRect(x: 660, y: 856, width: 520, height: 26)
    let shown = ToastPlacement.areas([.init(frame: composer, group: "chat"), .init(frame: chips, group: "chat")])
    XCTAssertEqual(shown, [composer.union(chips)])
    let cards = ToastPlacement.cardsFrame(in: window, cardsHeight: 70, lift: ToastPlacement.lift(in: window, cardsHeight: 70, avoiding: shown))
    XCTAssertFalse(cards.intersects(composer) || cards.intersects(chips))
    XCTAssertEqual(cards.maxY, chips.minY - 13, accuracy: 1e-9)
    // No chips (gone, or nothing to show: an empty frame): the composer alone, as before.
    let hidden = ToastPlacement.areas([.init(frame: composer, group: "chat"), .init(frame: .zero, group: "chat")])
    XCTAssertEqual(hidden, [composer])
    let alone = ToastPlacement.cardsFrame(in: window, cardsHeight: 70, lift: ToastPlacement.lift(in: window, cardsHeight: 70, avoiding: hidden))
    XCTAssertEqual(alone.maxY, composer.minY - 13, accuracy: 1e-9)
    // Another chat's composer (a split's side card): an area of its own.
    let side = CGRect(x: 1300, y: 900, width: 360, height: 90)
    XCTAssertEqual(ToastPlacement.areas([.init(frame: composer, group: "chat"), .init(frame: side, group: "side")]).count, 2)
  }

  func testToastPlacementCentersOnTheHubsComposer() {
    // The hub: a sidebar on the left, so its composer's column is right of the window's middle. The cards center on it,
    // clear of it.
    let window = CGSize(width: 1400, height: 900)
    let composer = CGRect(x: 420, y: 790, width: 760, height: 96)
    let hub = ToastPlacement.regions([.init(frame: composer, group: "chat", centers: true)])
    let center = ToastPlacement.centerX(in: window, areas: hub)
    XCTAssertEqual(center, composer.midX)
    let cards = ToastPlacement.cardsFrame(in: window, cardsHeight: 70,
                                          lift: ToastPlacement.lift(in: window, cardsHeight: 70, avoiding: hub.map(\.frame), centerX: center),
                                          centerX: center)
    XCTAssertEqual(cards.midX, composer.midX, accuracy: 1e-9)
    XCTAssertEqual(cards.maxY, composer.minY - 13, accuracy: 1e-9)
    // A composer elsewhere (Dew Agent's side panel, a page's): the window's middle, as before.
    XCTAssertNil(ToastPlacement.centerX(in: window, areas: ToastPlacement.regions([.init(frame: composer)])))
    // Its chips in the same area center it too; a composer at the window's edge keeps the cards inside it.
    XCTAssertEqual(ToastPlacement.regions([.init(frame: composer, group: "chat"), .init(frame: composer, group: "chat", centers: true)]).first?.centers, true)
    let edge = ToastPlacement.regions([.init(frame: CGRect(x: 1200, y: 790, width: 180, height: 96), centers: true)])
    XCTAssertEqual(ToastPlacement.centerX(in: window, areas: edge), 1400 - 175 - 8)
  }

  func testNeedsYouCardsSitTopRightUnderTheTopBarAndClearOfComposers() {
    // The column's top below the top bar, 12 inside the pages' trailing edge, 350 wide.
    let window = CGSize(width: 1400, height: 900)
    let topBar = CGRect(x: 0, y: 0, width: 1400, height: 44)
    let pages = CGRect(x: 260, y: 44, width: 1132, height: 848)
    let column = NeedsYouPlacement.column(window: window, topBar: topBar, pages: pages)
    XCTAssertEqual(column, CGRect(x: 1392 - 12 - 350, y: 56, width: 350, height: 900 - 56 - 12))
    // Nothing under it: down to the window's bottom inset.
    XCTAssertEqual(NeedsYouPlacement.height(in: column, avoiding: []), column.height)
    // The hub's composer under the column: the cards stop 8 above its top, and scroll inside past that.
    let composer = CGRect(x: 420, y: 790, width: 1000, height: 96)
    XCTAssertEqual(NeedsYouPlacement.height(in: column, avoiding: [composer]), 790 - 8 - 56)
    // A composer beside the column (Dew Agent's side panel on the left) or an empty frame changes nothing.
    XCTAssertEqual(NeedsYouPlacement.height(in: column, avoiding: [CGRect(x: 260, y: 600, width: 300, height: 96), .zero]), column.height)
    // A focus-mode window (no top bar): under the pages' own top.
    XCTAssertEqual(NeedsYouPlacement.column(window: window, topBar: .zero, pages: CGRect(x: 8, y: 8, width: 1384, height: 884)).minY, 20)
    // A mini-window: at its page's top right, 350 wide while the page has room, else its width less 24.
    XCTAssertEqual(NeedsYouPlacement.miniWindowColumn(page: CGRect(x: 0, y: 30, width: 600, height: 400)),
                   CGRect(x: 600 - 12 - 350, y: 42, width: 350, height: 376))
    XCTAssertEqual(NeedsYouPlacement.miniWindowColumn(page: CGRect(x: 0, y: 30, width: 300, height: 400)).width, 276)
    // Opened past the room there is (G): clicks land only on what the column shows; a card scrolled out takes none, so
    // a click below the clamped stack reaches the page.
    let viewport = CGRect(x: 1030, y: 56, width: 350, height: 300)
    let cards = [CGRect(x: 1030, y: 56, width: 350, height: 120), CGRect(x: 1030, y: 184, width: 350, height: 120),
                 CGRect(x: 1030, y: 312, width: 350, height: 120), CGRect(x: 1030, y: 440, width: 350, height: 120)]
    XCTAssertEqual(NeedsYouPlacement.visible(cards, in: viewport),
                   [cards[0], cards[1], CGRect(x: 1030, y: 312, width: 350, height: 44)])
  }

  func testNeedsYouCardsMovedUnderThePointerWaitTheirGuardAgain() {
    // A card's answers wait the double-click interval after it came up or moved, not only after it first did.
    // A new one on top moves the rest down: every card restarts.
    XCTAssertEqual(NeedsYouPlacement.moved(from: ["a", "b"], to: ["c", "a", "b"]), ["c", "a", "b"])
    // One gone from below: the ones above stay put and keep their guard's end.
    XCTAssertEqual(NeedsYouPlacement.moved(from: ["a", "b", "c"], to: ["a", "b"]), [])
    // Reordered: the two that swapped restart.
    XCTAssertEqual(NeedsYouPlacement.moved(from: ["a", "b", "c"], to: ["b", "a", "c"]), ["b", "a"])
    // Shown somewhere new (another window's column, from nothing): all of them.
    XCTAssertEqual(NeedsYouPlacement.moved(from: [], to: ["a", "b"]), ["a", "b"])
    // Moved in place, on either axis (a resize slides the column sideways, a card above grew); not by layout rounding.
    XCTAssertTrue(NeedsYouPlacement.shifted(from: CGPoint(x: 1030, y: 56), to: CGPoint(x: 990, y: 56)))
    XCTAssertTrue(NeedsYouPlacement.shifted(from: CGPoint(x: 1030, y: 56), to: CGPoint(x: 1030, y: 90)))
    XCTAssertFalse(NeedsYouPlacement.shifted(from: CGPoint(x: 1030, y: 56), to: CGPoint(x: 1030.4, y: 56.3)))
  }

  func testNeedsYouColumnShowsFewerCardsWhenTheirAnswersDontFit() {
    // Every card keeps its answers; at most 3 show, fewer when they don't fit the room, and
    // the rest wait behind "+N more" (36 tall with its gap).
    XCTAssertEqual(NeedsYouPlacement.shownCount(heights: [120, 120, 120], total: 4, room: 600, moreRow: 36), 3)
    // Three tall cards in 600: two, and "+2 more" under them.
    XCTAssertEqual(NeedsYouPlacement.shownCount(heights: [250, 250, 250], total: 4, room: 600, moreRow: 36), 2)
    // The last one needs no "+N more" under it: three fit exactly.
    XCTAssertEqual(NeedsYouPlacement.shownCount(heights: [190, 190, 190], total: 3, room: 586, moreRow: 36), 3)
    // One taller than the room still shows (it scrolls inside); none at all with nothing asking.
    XCTAssertEqual(NeedsYouPlacement.shownCount(heights: [900, 100], total: 2, room: 600, moreRow: 36), 1)
    XCTAssertEqual(NeedsYouPlacement.shownCount(heights: [], total: 0, room: 600, moreRow: 36), 0)
    // Not measured yet: drawn first, judged once measured.
    XCTAssertEqual(NeedsYouPlacement.shownCount(heights: [250, nil, nil], total: 3, room: 600, moreRow: 36), 3)
  }

  func testToastDepthAtRest() {
    typealias L = ToastStackLayout
    // 4 toasts, oldest first: positions 3, 2, 1, 0.
    XCTAssertEqual(L.position(index: 0, count: 4), 3)
    XCTAssertEqual(L.scale(position: 0, hovered: false), 1, "the front card at full size")
    XCTAssertEqual(L.opacity(position: 0, hovered: false), 1)
    for position in 1...2 {
      XCTAssertLessThan(L.scale(position: position, hovered: false), L.scale(position: position - 1, hovered: false), "each card behind is smaller")
      XCTAssertLessThan(L.opacity(position: position, hovered: false), L.opacity(position: position - 1, hovered: false), "and dimmer")
      XCTAssertGreaterThan(L.opacity(position: position, hovered: false), 0, "and still shows")
    }
    XCTAssertEqual(L.opacity(position: 3, hovered: false), 0, "the fourth is hidden")
    // Older cards peek less and less above the next, then stop shrinking.
    for position in 2...5 { XCTAssertLessThan(L.peekAmount(position: position), L.peekAmount(position: position - 1)) }
    XCTAssertEqual(L.peekAmount(position: 6), L.peekAmount(position: 5))
    // The card just behind the front one peeks above it by its strip, at its own scale; the front card sits at the bottom.
    XCTAssertEqual(L.bottomPadding(index: 2, count: 4, hovered: false, height: 80),
                   L.peekAmount(position: 1) * L.scale(position: 1, hovered: false) - 80, accuracy: 1e-9)
    XCTAssertEqual(L.bottomPadding(index: 3, count: 4, hovered: false, height: 80), 0)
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
    // An answer's time spells its unit out.
    let full = RelativeTimeCopy.string(for: now.addingTimeInterval(-13 * 3600), now: now, locale: Locale(identifier: "en_US"),
                                       unitsStyle: .full)
    XCTAssertEqual(full, "13 hours ago")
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
    XCTAssertEqual(PromptCopy.permissionText(for: [.notifications]), "This website would like to show alerts in Notification Center.")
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
      // Screen sharing keeps nothing: no "Remember for this site".
      ("screen", (PromptCopy.mediaAnswers(screenShare: true, canAllowOnce: false, isPrivate: false), "Allow", "Don't allow", false, .dismiss)),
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

  /// A corner card's way out and main answer share one width, 8 apart, filling the row ((328 - 8) / 2 = 160, lined up
  /// with the text's edges); where two of the wider one's words
  /// don't fit, the main answer keeps its words and the way out takes the rest; one alone is at least 128.
  func testACornerCardsTwoAnswersShareOneWidth() {
    let width = NeedsYouPlacement.width - 22
    XCTAssertEqual(width, 328)
    XCTAssertEqual(NeedsYouPlacement.pairWidths(decline: 93, main: 156, in: width).decline, 160)
    XCTAssertEqual(NeedsYouPlacement.pairWidths(decline: 93, main: 156, in: width).main, 160)
    XCTAssertEqual(NeedsYouPlacement.pairWidths(decline: 80, main: 100, in: width).main, 160, "short answers fill the row too")
    XCTAssertEqual(NeedsYouPlacement.pairWidths(decline: 93, main: 156, in: 300).main, 156, "never under the wider one's words")
    let long = NeedsYouPlacement.pairWidths(decline: 93, main: 200, in: width)
    XCTAssertEqual(long.main, 200, "a long main answer keeps its words")
    XCTAssertEqual(long.decline, width - 200 - 8, "the way out takes the rest of the row")
    XCTAssertEqual(NeedsYouPlacement.pairWidths(decline: nil, main: 90, in: width).main, 128)
    let ideal = NeedsYouPlacement.pairWidths(decline: 93, main: 156, in: .infinity)
    XCTAssertTrue(ideal.decline == 156 && ideal.main == 156, "asked for its ideal size: one width, nothing filled (\(ideal))")
  }
}
