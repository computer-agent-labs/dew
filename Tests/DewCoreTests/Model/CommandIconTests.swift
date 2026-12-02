import XCTest
@testable import DewCore

/// A command's icon (`CommandIcon`, `CommandIcons`, `ButtonLayout.icons`, 2026-11-30): its token, how it's stored
/// and synced with the layout (kept as it came, whatever this build can draw), the one check an icon typed goes
/// through, and the rows that carry it.
@MainActor
final class CommandIconTests: XCTestCase {
  private let lock = CommandID.pinMainPage
  private let rename = CommandID.renameMainPage

  func testTokensReadAndWriteBack() {
    let rows: [(String, CommandIcon)] = [
      ("symbol:lock.fill", .symbol("lock.fill")),
      ("emoji:🚀", .emoji("🚀")),
      ("custom:4f1c0b2e-8a7d-4c1e-9b0a-2d6e7f8a9b0c", .custom("4f1c0b2e-8a7d-4c1e-9b0a-2d6e7f8a9b0c")),
      // A newer build's kind, and tokens that aren't one, are kept whole.
      ("shape:triangle", .unknown("shape:triangle")),
      ("symbol:", .unknown("symbol:")),
      ("lock.fill", .unknown("lock.fill")),
    ]
    for (token, icon) in rows {
      XCTAssertEqual(CommandIcon(token: token), icon, token)
      XCTAssertEqual(icon.token, token, token)
    }
  }

  func testIconsAreStoredWithTheLayoutAndSyncWithIt() throws {
    XCTAssertNil(ButtonLayout.standard.storage["icons"], "no icons: the layout is stored as before")
    var layout = ButtonLayout.standard
    XCTAssertTrue(layout.setIcon(.symbol("lock.fill"), for: lock))
    XCTAssertTrue(layout.setIcon(.emoji("🚀"), for: .toggleDownloadsManager))
    XCTAssertEqual(layout.storage["icons"], ["lockMainPage symbol:lock.fill", "toggleDownloadsManager emoji:🚀"])
    XCTAssertFalse(layout.isStandard, "kept: stored and synced")
    XCTAssertEqual(ButtonLayout(storage: layout.storage), layout)
    XCTAssertEqual(LiveSyncRecords.buttonLayout(LiveSyncRecords.buttonsValue(layout)), layout, "through the synced record")
    // The places are Dew's: Reset to default keeps the icons.
    XCTAssertTrue(layout.placesAreStandard)
    layout.resetIcons()
    XCTAssertEqual(layout, .standard)
  }

  func testIconsThisBuildCantDrawAreKeptAsTheyCame() throws {
    // A drawn symbol (the custom-symbol design's), a newer build's kind, a symbol no macOS has, and a line with no id.
    let lines = ["lockMainPage custom:4f1c0b2e", "renameMainPage shape:triangle", "reloadPage symbol:no.such.symbol.here", "stray"]
    let storage: [String: [String]] = ["topBar": ["focusMode", LegacyNames.agentID, "downloads", "splitScreen"], "titleBar": ["backForward", "reload", "copyLink"],
                                       "sidebar": ["sidebarToggle", "lazySearch"], "removed": [], "icons": lines]
    let layout = try XCTUnwrap(ButtonLayout(storage: storage))
    XCTAssertEqual(layout.storage["icons"], lines.sorted(), "written back as it came")
    XCTAssertEqual(layout.icons[lock], .custom("4f1c0b2e"))
    for id in [lock, rename, .reloadPage] { XCTAssertNil(CommandIcons.icon(for: id, in: layout), "\(id): Dew's own icon shows") }
  }

  func testAtMostSixtyFourIcons() {
    var layout = ButtonLayout.standard
    for n in 0..<ButtonLayout.maxIcons { XCTAssertTrue(layout.setIcon(.emoji("🚀"), for: CommandID("c\(n)"))) }
    XCTAssertFalse(layout.setIcon(.emoji("🚀"), for: CommandID("one.more")))
    XCTAssertTrue(layout.setIcon(.symbol("lock"), for: CommandID("c0")), "a new icon for one that has one")
    XCTAssertFalse(layout.setIcon(.custom(String(repeating: "x", count: 200)), for: CommandID("c1")), "a line past 200 bytes")
  }

  func testTheCheck() throws {
    XCTAssertEqual(try CommandIcons.check("lock.fill"), .symbol("lock.fill"))
    XCTAssertEqual(try CommandIcons.check(" symbol:Lock.Fill "), .symbol("lock.fill"))
    XCTAssertEqual(try CommandIcons.check("🚀"), .emoji("🚀"))
    XCTAssertEqual(try CommandIcons.check("emoji:👩‍💻"), .emoji("👩‍💻"))
    XCTAssertNil(try CommandIcons.check("default"), "Dew's own back")
    let refused: [(String, String)] = [
      ("", "Name an icon: an SF Symbol's name, or one emoji."),
      ("custom:4f1c0b2e", "There's no drawn icon custom:4f1c0b2e on this Mac."),
      ("a rocket", "An icon is an SF Symbol's name, like lock.fill, or one emoji."),
      ("🚀🚀", "An icon is an SF Symbol's name, like lock.fill, or one emoji."),
    ]
    for (typed, message) in refused {
      XCTAssertThrowsError(try CommandIcons.check(typed), typed) { XCTAssertEqual(($0 as? CommandIconProblem)?.message, message, typed) }
    }
    XCTAssertThrowsError(try CommandIcons.check("star.filll")) { error in
      let message = (error as? CommandIconProblem)?.message ?? ""
      XCTAssertTrue(message.hasPrefix("There's no icon called star.filll on this Mac. Close ones: "), message)
      XCTAssertTrue(message.contains("star.fill"), message)
    }
  }

  func testDescribe() {
    XCTAssertEqual(CommandIcons.describe(.symbol("lock.fill")), "lock.fill")
    XCTAssertEqual(CommandIcons.describe(.emoji("🚀")), "🚀")
    XCTAssertEqual(CommandIcons.describe(.custom("4f1c")), "a drawn symbol")
  }

  func testRowsCarryTheChosenIcon() {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    var layout = ButtonLayout.standard
    layout.setIcon(.symbol("lock.fill"), for: .toggleAssistant)
    env.chosenIcon = { CommandIcons.icon(for: $0, in: layout) }
    let ask = env.paletteCommands().first { $0.id == .toggleAssistant }?.row
    XCTAssertEqual(ask?.icon, .symbol("lock.fill"))
    XCTAssertEqual(ask?.iconChosen, true, "so Lazy Search doesn't put Dew Agent's mark back on it")
    XCTAssertEqual(env.row(.toggleAssistant)?.icon, .symbol("lock.fill"))
    XCTAssertEqual(env.row(.toggleRecordingForAssistant)?.icon, .custom(DewSymbol.dewAgentFilled.rawValue), "only its own command")
  }
}
