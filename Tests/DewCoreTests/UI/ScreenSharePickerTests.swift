import XCTest
@testable import DewCore

/// The screen share picker's offer for one request (`ScreenSharePicker`, `ScreenShareOptions(engineHints:)`): what the
/// page's getDisplayMedia hints show, hide and choose first, as Chrome's picker reads them.
@MainActor
final class ScreenSharePickerTests: XCTestCase {
  private let meet = ScreenSharePicker.Page(id: UUID(), browser: BrowserID(1), title: "Meet", host: "meet.google.com", isAskingPage: true)
  private let docs = ScreenSharePicker.Page(id: UUID(), browser: BrowserID(2), title: "Q4 roadmap", host: "docs.google.com")
  private let board = ScreenSharePicker.Page(id: UUID(), browser: BrowserID(3), title: "Sprint board", host: "linear.app")

  private var pages: [ScreenSharePicker.Page] { [meet, docs, board] }

  func testHintsShapeTheOffer() {
    typealias Row = (hints: [String: Any], choices: [ScreenSharePicker.Choice], initial: ScreenSharePicker.Choice?, thisPageOnly: Bool)
    let rows: [(String, Row)] = [
      // No hints: every page (the one that asked last), A window, Entire screen; the first other page chosen.
      ("plain", ([:], [.page(docs.id), .page(board.id), .page(meet.id), .window, .screen], .page(docs.id), false)),
      ("displaySurface window", (["surface": "window"], [.page(docs.id), .page(board.id), .page(meet.id), .window, .screen], .window, false)),
      ("displaySurface monitor", (["surface": "monitor"], [.page(docs.id), .page(board.id), .page(meet.id), .window, .screen], .screen, false)),
      ("displaySurface browser", (["surface": "browser"], [.page(docs.id), .page(board.id), .page(meet.id), .window, .screen], .page(docs.id), false)),
      ("selfBrowserSurface exclude", (["excludeSelf": true], [.page(docs.id), .page(board.id), .window, .screen], .page(docs.id), false)),
      ("monitorTypeSurfaces exclude", (["excludeMonitor": true], [.page(docs.id), .page(board.id), .page(meet.id), .window], .page(docs.id), false)),
      // A preferred screen that isn't offered: the first page instead.
      ("monitor preferred, excluded", (["surface": "monitor", "excludeMonitor": true],
                                       [.page(docs.id), .page(board.id), .page(meet.id), .window], .page(docs.id), false)),
      // preferCurrentTab: only the page that asked, nothing else.
      ("preferCurrentTab", (["thisTab": true], [.page(meet.id)], .page(meet.id), true)),
    ]
    for (name, row) in rows {
      let picker = ScreenSharePicker(options: ScreenShareOptions(engineHints: row.hints), candidates: pages)
      XCTAssertEqual(picker.choices, row.choices, name)
      XCTAssertEqual(picker.initialChoice, row.initial, name)
      XCTAssertEqual(picker.isThisPageOnly, row.thisPageOnly, name)
    }
  }

  /// A WebKit page's request (its engine can't capture a Chromium page): A window and Entire screen only.
  func testNoPagesWhereTheEngineCantShareThem() {
    let picker = ScreenSharePicker(options: ScreenShareOptions(offersPages: false), candidates: pages)
    XCTAssertEqual(picker.choices, [.window, .screen])
    XCTAssertEqual(picker.initialChoice, .window)
  }

  /// An extension's request (`chrome.desktopCapture`): only the kinds it named, a window always silent.
  func testAnExtensionIsOfferedOnlyWhatItAskedFor() {
    typealias Row = (hints: [String: Any], choices: [ScreenSharePicker.Choice], sound: Set<ScreenShareKind>)
    let every: [ScreenSharePicker.Choice] = [.page(docs.id), .page(board.id), .page(meet.id)]
    let rows: [(String, Row)] = [
      ("tab", (["page": true], every, [])),
      ("tab and audio", (["page": true, "audio": true], every, [.page])),
      ("window", (["window": true], [.window], [])),
      ("screen", (["screen": true], [.screen], [])),
      ("screen and window, the Mac's sound", (["screen": true, "window": true, "audio": true, "screenSound": true],
                                              [.window, .screen], [.page, .screen])),
      ("everything, the Mac's sound left out", (["page": true, "window": true, "screen": true, "audio": true],
                                                every + [.window, .screen], [.page])),
      ("nothing", ([:], [], [])),
    ]
    for (name, row) in rows {
      let options = ScreenShareOptions(desktopPickHints: row.hints)
      XCTAssertEqual(ScreenSharePicker(options: options, candidates: pages).choices, row.choices, name)
      XCTAssertEqual(Set(ScreenShareKind.allCases.filter(options.sound(for:))), row.sound, name)
    }
  }

  /// Sound is offered only where the page asked for it and macOS can give it; a page's own starts on, the rest off. A
  /// window's sound is only ever its app's, as the engine says (`windowSound`): the Mac's sound never stands in for it,
  /// so the box always says "the app's sound".
  func testSoundFollowsTheHints() {
    typealias Row = (hints: [String: Any], page: Bool, window: Bool, screen: Bool)
    let supported: [String: Any] = ["systemAudioSupported": true]
    let rows: [(String, Row)] = [
      ("no sound asked", (supported, false, false, false)),
      ("sound asked", (supported.merging(["audio": true]) { $1 }, true, false, true)),
      ("windowAudio window", (supported.merging(["audio": true, "windowAudio": "window", "windowSound": "app"]) { $1 },
                              true, true, true)),
      ("windowAudio system: the app's too", (supported.merging(["audio": true, "windowAudio": "system", "windowSound": "app"]) { $1 },
                                             true, true, true)),
      // The Mac's sound can be shared but the app's can't (macOS before 15.2): the window offers none, never the Mac's.
      ("windowAudio system, no app sound", (["audio": true, "windowAudio": "system", "windowSound": "none",
                                             "systemAudioSupported": true], true, false, true)),
      ("systemAudio exclude", (supported.merging(["audio": true, "excludeSystemAudio": true]) { $1 }, true, false, false)),
      ("macOS without loopback", (["audio": true, "windowAudio": "window", "windowSound": "none"], true, false, false)),
    ]
    for (name, row) in rows {
      let picker = ScreenSharePicker(options: ScreenShareOptions(engineHints: row.hints), candidates: pages)
      XCTAssertEqual(picker.offersSound(for: .page(docs.id)), row.page, name)
      XCTAssertEqual(picker.offersSound(for: .window), row.window, name)
      XCTAssertEqual(picker.offersSound(for: .screen), row.screen, name)
    }
    XCTAssertEqual(ScreenSharePicker.soundLabel(for: .window), "Share the app's sound", "a window's sound is only its app's")
    let picker = ScreenSharePicker(options: ScreenShareOptions(engineHints: ["audio": true]), candidates: pages)
    XCTAssertTrue(picker.soundOnByDefault(for: .page(docs.id)))
    XCTAssertFalse(picker.soundOnByDefault(for: .window))
    XCTAssertFalse(picker.soundOnByDefault(for: .screen))
  }

  /// The sound row keeps its place for every choice when any offers sound (a box or the note), so the card's height and
  /// buttons don't move as the choice does (design rule S4); a WebKit page asking for system audio gets the note, not a
  /// box WebKit couldn't keep.
  func testSoundRowKeepsItsPlace() {
    let meet = ScreenSharePicker(options: ScreenShareOptions(engineHints: ["audio": true, "systemAudioSupported": true]),
                                 candidates: pages)
    XCTAssertTrue(meet.reservesSoundRow, "a page's sound: the row stays for A window (no sound) too")
    XCTAssertFalse(meet.offersSound(for: .window))
    let silent = ScreenSharePicker(options: ScreenShareOptions(engineHints: [:]), candidates: pages)
    XCTAssertFalse(silent.reservesSoundRow, "no sound asked: no row at all")

    let webKit = ScreenSharePicker(options: ScreenShareOptions(offersPages: false, sharesMacSound: true), candidates: pages)
    XCTAssertTrue(webKit.reservesSoundRow)
    XCTAssertFalse(webKit.offersSound(for: .screen), "no box: WebKit's answer has no sound of its own")
    XCTAssertEqual(webKit.soundNote(for: .screen), ScreenSharePicker.macSoundNote)
    XCTAssertEqual(webKit.soundNote(for: .window), ScreenSharePicker.macSoundNote)
    XCTAssertNil(ScreenSharePicker(options: ScreenShareOptions(offersPages: false), candidates: pages).soundNote(for: .screen))
  }

  /// What the engine is told: a page by its browser.
  func testSources() {
    let picker = ScreenSharePicker(options: ScreenShareOptions(), candidates: pages)
    XCTAssertEqual(picker.source(for: .page(board.id)), .page(BrowserID(3)))
    XCTAssertEqual(picker.source(for: .window), .window)
    XCTAssertEqual(picker.source(for: .screen), .screen)
    XCTAssertNil(picker.source(for: .page(UUID())))
  }

  /// An engine without the picker (no `screenShare`): `share` is an Allow (CEF shares the first screen, as before), its
  /// sound as picked, and nothing is kept for the site.
  func testShareWithoutPickerIsAnAllow() {
    final class PlainRequest: MediaCaptureRequest {
      let origin: URL? = nil
      let kinds: Set<MediaCaptureKind> = [.screenVideo, .screenAudio]
      let site: URL? = nil
      var answer: (Set<MediaCaptureKind>, Bool)?
      func respond(allowed: Set<MediaCaptureKind>, remember: Bool) { answer = (allowed, remember) }
    }
    let request = PlainRequest()
    XCTAssertNil(request.screenShare)
    request.share(.screen, sound: false)
    XCTAssertEqual(request.answer?.0, [.screenVideo])
    XCTAssertEqual(request.answer?.1, false)
  }
}
