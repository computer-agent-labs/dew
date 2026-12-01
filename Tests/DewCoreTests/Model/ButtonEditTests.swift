import XCTest
@testable import DewCore

/// `dew buttons` and Dew Agent's `buttons` (`ButtonEdit`, `ButtonLayout.applying`): each change by name, held to the layout's
/// own rules, with what it says when it can't or needn't.
final class ButtonEditTests: XCTestCase {
  private let lock = CommandID.lockMainPage
  private let rename = CommandID.renameMainPage
  private func title(_ item: ButtonLayout.Item) -> String {
    switch item {
    case .builtIn(let b): return b.title
    case .command(.lockMainPage): return "Pin page"
    case .command(.renameMainPage): return "Rename page"
    case .command(let id): return id.rawValue
    case .space: return "space"
    case .unknown(let s): return s
    }
  }

  private func apply(_ edit: ButtonEdit, to layout: ButtonLayout = .standard, counting: @escaping ButtonLayout.Counting = { _ in true },
                     file: StaticString = #filePath, line: UInt = #line) throws -> ButtonEditResult {
    try layout.applying(edit, title: title, counting: counting)
  }

  private func problem(_ edit: ButtonEdit, on layout: ButtonLayout = .standard, counting: @escaping ButtonLayout.Counting = { _ in true },
                       file: StaticString = #filePath, line: UInt = #line) -> ButtonEditProblem? {
    do {
      _ = try layout.applying(edit, title: title, counting: counting)
      XCTFail("\(edit) should not apply", file: file, line: line)
      return nil
    } catch let problem as ButtonEditProblem {
      return problem
    } catch {
      XCTFail("\(error)", file: file, line: line)
      return nil
    }
  }

  // MARK: Names

  func testPlacesByTheirArgumentsAndTheirNames() {
    XCTAssertEqual(ButtonLayout.Place.named("top"), .topBar)
    XCTAssertEqual(ButtonLayout.Place.named("Top bar"), .topBar)
    XCTAssertEqual(ButtonLayout.Place.named("pill"), .titleBar)
    XCTAssertEqual(ButtonLayout.Place.named("title-bar"), .titleBar)
    XCTAssertEqual(ButtonLayout.Place.named("sidebar"), .sidebar)
    XCTAssertEqual(ButtonLayout.Place.named("sidebar-bottom"), .sidebarBottom)
    XCTAssertEqual(ButtonLayout.Place.named("the bottom of the sidebar"), .sidebarBottom)
    XCTAssertEqual(ButtonLayout.Place.named("sidebar-actions"), .sidebarActions)
    XCTAssertEqual(ButtonLayout.Place.named("above your pages"), .sidebarActions)
    XCTAssertNil(ButtonLayout.Place.named("menu"))
    XCTAssertEqual(ButtonLayout.Place.allCases.map(\.argument), ["top", "pill", "sidebar", "sidebar-bottom", "sidebar-actions"])
    XCTAssertEqual(ButtonLayout.Place.bars, [.topBar, .titleBar, .sidebar], "Customize Buttons' places")
  }

  func testBuiltInsByIdNameOrCommonName() {
    XCTAssertEqual(ButtonLayout.BuiltIn.named("downloads"), .downloads)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("Side page"), .splitScreen)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("splitScreen"), .splitScreen)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("split screen"), .splitScreen)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("Ask Dew"), .dewAgent)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("back and forward"), .backForward)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("focus mode"), .focusMode)
    XCTAssertNil(ButtonLayout.BuiltIn.named("lock page"), "a command, not a built-in")
    XCTAssertEqual(ButtonLayout.BuiltIn.named("Clear"), .clear)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("Agent hub"), .agentHub)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("agents"), .agentHub)
    XCTAssertEqual(ButtonLayout.BuiltIn.named("New"), .create)
    XCTAssertEqual(ButtonLayout.Part.named("the favorites box"), .addFavorites)
    XCTAssertEqual(ButtonLayout.Part.named("New Page"), .newPageRow)
    XCTAssertNil(ButtonLayout.Part.named("Clear"))
  }

  // MARK: The sidebar's rows and parts

  func testTheSidebarsRowsTakeTheirOwnAndThreeOfThePersons() throws {
    // The row above the pages: no after, it goes at the row's start, left of Tidy.
    let line = try apply(.add(.command(lock), in: .sidebarActions, after: nil))
    XCTAssertEqual(line.layout.sidebarActions, [.command(lock), .builtIn(.tidy), .builtIn(.clear)])
    XCTAssertEqual(line.ask, "Add Pin page to the row above your pages?")
    // The bottom row: before New, which stays at its end.
    let bottom = try apply(.add(.command(lock), in: .sidebarBottom, after: nil))
    XCTAssertEqual(bottom.layout.sidebarBottom.last, .builtIn(.create))
    XCTAssertEqual(bottom.layout.sidebarBottom.dropLast().last, .command(lock))
    XCTAssertEqual(bottom.summary, "Added Pin page to the bottom of the sidebar")
    var full = ButtonLayout.standard
    for id in [CommandID.newPage, .findText, .duplicateMainPage] { XCTAssertTrue(full.add(id, to: .sidebarBottom)) }
    XCTAssertEqual(problem(.add(.command(lock), in: .sidebarBottom, after: nil), on: full)?.message,
                   "The bottom of the sidebar is full: it takes 3 of your own buttons.")
    // A bar's built-in moves into them; theirs stay in their row.
    let moved = try apply(.move(.builtIn(.lazySearch), in: .sidebarBottom, after: .builtIn(.agentHub)))
    XCTAssertFalse(moved.layout.sidebar.contains(.builtIn(.lazySearch)))
    XCTAssertEqual(moved.layout.sidebarBottom, [.builtIn(.allWorkspaces), .builtIn(.recentWorkspace), .builtIn(.junkDrawer),
                                                .builtIn(.agentHub), .builtIn(.lazySearch), .builtIn(.create)])
    // The recent workspace hides, comes back and moves along its row, as Dew's workspaces do.
    let recentHidden = try apply(.hide(.builtIn(.recentWorkspace)))
    XCTAssertFalse(recentHidden.layout.contains(.recentWorkspace))
    XCTAssertEqual(try apply(.show(.builtIn(.recentWorkspace), in: nil, after: nil), to: recentHidden.layout).layout, .standard)
    let recentLast = try apply(.move(.builtIn(.recentWorkspace), in: .sidebarBottom, after: .builtIn(.agentHub)))
    XCTAssertEqual(recentLast.layout.sidebarBottom, [.builtIn(.allWorkspaces), .builtIn(.junkDrawer), .builtIn(.agentHub),
                                                     .builtIn(.recentWorkspace), .builtIn(.create)])
    XCTAssertEqual(problem(.move(.builtIn(.recentWorkspace), in: .topBar, after: nil))?.message,
                   "Recent workspace stays at the bottom of the sidebar.")
    XCTAssertEqual(ButtonLayout.BuiltIn.named("last workspace"), .recentWorkspace)
    XCTAssertEqual(problem(.move(.builtIn(.clear), in: .topBar, after: nil))?.message, "Clear stays in the row above your pages.")
    XCTAssertEqual(problem(.move(.builtIn(.create), in: .topBar, after: nil))?.message, "New stays at the bottom of the sidebar, on its right.")
    let along = try apply(.move(.builtIn(.clear), in: .sidebarActions, after: nil), to: line.layout)
    XCTAssertEqual(along.layout.sidebarActions, [.builtIn(.clear), .command(lock), .builtIn(.tidy)], "along its own row")
  }

  func testDewsOwnInTheSidebarsRowsHideAndComeBack() throws {
    let hid = try apply(.hide(.builtIn(.clear)))
    XCTAssertEqual(hid.layout.sidebarActions, [.builtIn(.tidy)])
    XCTAssertEqual(problem(.move(.builtIn(.clear), in: .topBar, after: nil), on: hid.layout)?.message,
                   "Clear stays in the row above your pages.", "where it goes before whether it's hidden")
    XCTAssertEqual(hid.ask, "Hide Clear?")
    let back = try apply(.show(.builtIn(.clear), in: nil, after: nil), to: hid.layout)
    XCTAssertEqual(back.layout, .standard)
    let corner = try apply(.hide(.builtIn(.allWorkspaces)))
    XCTAssertEqual(try apply(.show(.builtIn(.allWorkspaces), in: nil, after: nil), to: corner.layout).layout, .standard)
    XCTAssertEqual(problem(.show(.builtIn(.agentHub), in: .topBar, after: nil), on: try apply(.hide(.builtIn(.agentHub))).layout)?.message,
                   "Agent hub stays at the bottom of the sidebar.")
  }

  /// The sidebar rows' own draw their own look, and Dew's workspaces share All workspaces' command: an icon for one would
  /// land on Show all workspaces' row while the card names the workspace.
  func testTheSidebarRowsOwnKeepTheirLook() throws {
    for b in [ButtonLayout.BuiltIn.junkDrawer, .allWorkspaces, .create, .clear] {
      XCTAssertEqual(problem(.icon(.builtIn(b), .symbol("trash")))?.message, "\(b.title) keeps its own look in the sidebar.")
    }
    // Their commands, as the person's buttons, take one.
    XCTAssertNoThrow(try apply(.icon(.command(.clearWorkspace), .symbol("trash"))))
  }

  func testThePartsOfTheSidebarHideAndComeBack() throws {
    let hid = try apply(.hidePart(.newPageRow))
    XCTAssertTrue(hid.layout.hides(.newPageRow))
    XCTAssertEqual(hid.ask, "Hide the New Page row?")
    XCTAssertEqual(hid.summary, "Hid the New Page row")
    XCTAssertEqual(hid.layout.storage["removed"], ["newPageRow"], "kept by name, as an older build keeps a newer one's")
    XCTAssertEqual(problem(.hidePart(.newPageRow), on: hid.layout)?.refused, false)
    let back = try apply(.showPart(.newPageRow), to: hid.layout)
    XCTAssertEqual(back.layout, .standard)
    XCTAssertEqual(back.summary, "Put back the New Page row")
    let both = try apply(.hidePart(.addFavorites), to: hid.layout).layout
    XCTAssertEqual(both.hiddenParts, [.addFavorites, .newPageRow])
    XCTAssertEqual(try apply(.reset, to: both).layout, .standard, "reset shows them again")
  }

  // MARK: add

  func testAddPutsACommandAtTheTopBarsEnd() throws {
    let done = try apply(.add(.command(lock), in: nil, after: nil))
    XCTAssertEqual(done.layout.topBar.last, .command(lock))
    XCTAssertEqual(done.summary, "Added Pin page to the top bar")
    XCTAssertEqual(done.ask, "Add Pin page to the top bar?", "the card's question")
    XCTAssertEqual(done.button, "Add")
  }

  func testAddInAPlaceAfterAButton() throws {
    let done = try apply(.add(.command(lock), in: .titleBar, after: .builtIn(.reload)))
    XCTAssertEqual(done.layout.titleBar, [.builtIn(.backForward), .builtIn(.reload), .command(lock), .builtIn(.copyLink)])
    XCTAssertEqual(done.summary, "Added Pin page to the title bar")
  }

  func testAddAfterAButtonThatIsntThereSaysSo() {
    XCTAssertEqual(problem(.add(.command(lock), in: .titleBar, after: .builtIn(.dewAgent)))?.message, "Ask Dew isn't in the title bar.")
  }

  func testAddOneButtonPerCommand() throws {
    let added = try apply(.add(.command(lock), in: .titleBar, after: nil)).layout
    let there = problem(.add(.command(lock), in: .titleBar, after: nil), on: added)
    XCTAssertEqual(there, ButtonEditProblem("Pin page is already in the title bar.", refused: false))
    // Asked for another place, it moves there.
    let moved = try apply(.add(.command(lock), in: .topBar, after: nil), to: added)
    XCTAssertEqual(moved.summary, "Moved Pin page to the top bar")
    XCTAssertEqual(moved.button, "Move")
    XCTAssertEqual(moved.layout.topBar.last, .command(lock))
    XCTAssertFalse(moved.layout.titleBar.contains(.command(lock)))
    // No place named: it stays where it is, not moved to the top bar.
    for edit in [ButtonEdit.add(.command(lock), in: nil, after: nil), .show(.command(lock), in: nil, after: nil)] {
      XCTAssertEqual(problem(edit, on: added), ButtonEditProblem("Pin page is already in the title bar.", refused: false), edit.verb)
    }
  }

  func testAddRefusedWhenThePlaceIsFull() throws {
    var layout = ButtonLayout.standard
    for id in [CommandID.newPage, .findText, .duplicateMainPage, .copyLinkMainPage] { XCTAssertTrue(layout.add(id, to: .topBar)) }
    XCTAssertEqual(problem(.add(.command(lock), in: nil, after: nil), on: layout)?.message, "The top bar is full: it takes 4 of your own buttons.")
    // One that can't run here doesn't count, as in Customize Buttons.
    XCTAssertNoThrow(try apply(.add(.command(lock), in: nil, after: nil), to: layout, counting: { $0 != .newPage }))
  }

  func testTheSidebarTakesThree() throws {
    var layout = ButtonLayout.standard
    for id in [CommandID.newPage, .findText, .duplicateMainPage] { XCTAssertTrue(layout.add(id, to: .sidebar)) }
    XCTAssertEqual(problem(.add(.command(lock), in: .sidebar, after: nil), on: layout)?.message, "The top of the sidebar is full: it takes 3 of your own buttons.")
  }

  func testAddAHiddenBuiltInShowsIt() throws {
    var layout = ButtonLayout.standard
    layout.remove(.builtIn(.downloads), from: .topBar)
    let back = try apply(.add(.builtIn(.downloads), in: nil, after: nil), to: layout)
    XCTAssertEqual(back.layout, .standard)
    XCTAssertEqual(back.summary, "Put back Downloads in the top bar")
    let pill = try apply(.add(.builtIn(.downloads), in: .titleBar, after: nil), to: layout)
    XCTAssertEqual(pill.layout.titleBar.last, .builtIn(.downloads))
  }

  func testAddABuiltInThatsShownSaysWhereOrMovesIt() throws {
    XCTAssertEqual(problem(.add(.builtIn(.dewAgent), in: nil, after: nil)), ButtonEditProblem("Ask Dew is already shown, at the top of the sidebar.", refused: false))
    let moved = try apply(.add(.builtIn(.dewAgent), in: .titleBar, after: nil))
    XCTAssertEqual(moved.summary, "Moved Ask Dew to the title bar")
    XCTAssertEqual(moved.layout.titleBar.last, .builtIn(.dewAgent))
    XCTAssertFalse(moved.layout.sidebar.contains(.builtIn(.dewAgent)))
    // After another button and no place: along its own bar.
    let along = try apply(.add(.builtIn(.downloads), in: nil, after: .builtIn(.splitScreen)))
    XCTAssertEqual(along.layout.topBar, [.builtIn(.focusMode), .builtIn(.splitScreen), .builtIn(.downloads)])
    XCTAssertEqual(along.summary, "Moved Downloads to the top bar")
  }

  func testASpaceGoesBetweenTwoButtons() throws {
    let done = try apply(.add(.space(0), in: .topBar, after: .builtIn(.downloads)))
    XCTAssertEqual(done.layout.topBar, [.builtIn(.focusMode), .builtIn(.downloads), .space(0), .builtIn(.splitScreen)])
    XCTAssertEqual(problem(.add(.space(0), in: .topBar, after: .builtIn(.splitScreen)))?.message, "A space goes between two buttons.")
    XCTAssertEqual(problem(.add(.space(0), in: .topBar, after: nil))?.message, "Say which button the space goes after.")
  }

  // MARK: hide

  func testHideABuiltInPutsItInHidden() throws {
    let done = try apply(.hide(.builtIn(.downloads)))
    XCTAssertEqual(done.layout.hiddenBuiltIns, [.downloads])
    XCTAssertFalse(done.layout.contains(.downloads))
    XCTAssertEqual(done.summary, "Hid Downloads")
    XCTAssertEqual(done.ask, "Hide Downloads?")
    XCTAssertEqual(problem(.hide(.builtIn(.downloads)), on: done.layout), ButtonEditProblem("Downloads is already hidden.", refused: false))
  }

  func testHideACommandRemovesIt() throws {
    let added = try apply(.add(.command(lock), in: nil, after: nil)).layout
    let done = try apply(.hide(.command(lock)), to: added)
    XCTAssertEqual(done.layout, .standard)
    XCTAssertEqual(done.summary, "Removed Pin page from the top bar")
    XCTAssertEqual(problem(.hide(.command(rename)))?.refused, false)
  }

  func testTheSidebarButtonCantBeHidden() {
    XCTAssertEqual(problem(.hide(.builtIn(.sidebarToggle)))?.message, "The sidebar button can't be hidden: it brings the sidebar back.")
  }

  // MARK: show

  func testShowPutsAHiddenBuiltInBackWhereItGoes() throws {
    var layout = ButtonLayout.standard
    layout.remove(.builtIn(.backForward), from: .titleBar)
    let done = try apply(.show(.builtIn(.backForward), in: nil, after: nil), to: layout)
    XCTAssertEqual(done.layout, .standard)
    XCTAssertEqual(done.summary, "Put back Back and forward")
    XCTAssertEqual(problem(.show(.builtIn(.backForward), in: .topBar, after: nil), on: layout)?.message,
                   "Back and forward stay at the title bar's left.")
  }

  func testShowWhatsShownSaysSo() {
    XCTAssertEqual(problem(.show(.builtIn(.reload), in: nil, after: nil))?.refused, false)
  }

  // MARK: move

  func testMoveAlongAndBetweenPlaces() throws {
    let into = try apply(.move(.builtIn(.focusMode), in: .titleBar, after: .builtIn(.reload)))
    XCTAssertEqual(into.layout.titleBar, [.builtIn(.backForward), .builtIn(.reload), .builtIn(.focusMode), .builtIn(.copyLink)])
    XCTAssertFalse(into.layout.topBar.contains(.builtIn(.focusMode)))
    XCTAssertEqual(into.summary, "Moved Focus mode to the title bar")
    let along = try apply(.move(.builtIn(.splitScreen), in: .topBar, after: .builtIn(.focusMode)))
    XCTAssertEqual(along.layout.topBar, [.builtIn(.focusMode), .builtIn(.splitScreen), .builtIn(.downloads)])
  }

  func testMoveToTheEndOfItsOwnPlaceWhenItsThereAlready() {
    XCTAssertEqual(problem(.move(.builtIn(.splitScreen), in: .topBar, after: nil)), ButtonEditProblem("Side page is already there.", refused: false))
  }

  func testMoveRefusesTheFixedButtonsAndWhatIsntOnABar() throws {
    XCTAssertEqual(problem(.move(.builtIn(.backForward), in: .topBar, after: nil))?.message, "Back and forward stay at the title bar's left.")
    XCTAssertEqual(problem(.move(.builtIn(.sidebarToggle), in: .topBar, after: nil))?.message, "The sidebar button stays at the sidebar's left.")
    XCTAssertEqual(problem(.move(.command(lock), in: .topBar, after: nil))?.message, "Pin page isn't on a bar: add it instead.")
    let hidden = try apply(.hide(.builtIn(.dewAgent))).layout
    XCTAssertEqual(problem(.move(.builtIn(.dewAgent), in: .titleBar, after: nil), on: hidden)?.message, "Ask Dew is hidden: show it first.")
  }

  func testMoveIntoAFullPlaceIsRefused() throws {
    var layout = ButtonLayout.standard
    for id in [CommandID.newPage, .findText, .duplicateMainPage, .copyLinkMainPage] { XCTAssertTrue(layout.add(id, to: .titleBar)) }
    XCTAssertTrue(layout.add(lock, to: .topBar))
    XCTAssertEqual(problem(.move(.command(lock), in: .titleBar, after: nil), on: layout)?.message, "The title bar is full: it takes 4 of your own buttons.")
  }

  // MARK: reset

  func testResetPutsBackDewsOwn() throws {
    let changed = try apply(.hide(.builtIn(.dewAgent))).layout
    let done = try apply(.reset, to: changed)
    XCTAssertEqual(done.layout, .standard)
    XCTAssertEqual(done.summary, "Put back Dew's own buttons")
    XCTAssertEqual(problem(.reset)?.refused, false)
  }

  // MARK: icons

  func testIconSetsAndPutsBackACommandsIcon() throws {
    let set = try apply(.icon(.builtIn(.downloads), .symbol("arrow.down.to.line")))
    XCTAssertEqual(set.layout.icons[.toggleDownloadsManager], .symbol("arrow.down.to.line"))
    XCTAssertEqual([set.summary, set.ask, set.button], ["Downloads now shows arrow.down.to.line", "Use arrow.down.to.line for Downloads?", "Use"])
    XCTAssertEqual(problem(.icon(.builtIn(.downloads), .symbol("arrow.down.to.line")), on: set.layout)?.refused, false)
    let emoji = try apply(.icon(.command(lock), .emoji("🚀")), to: set.layout)
    XCTAssertEqual(emoji.ask, "Use 🚀 for Pin page?")
    let back = try apply(.icon(.builtIn(.downloads), nil), to: emoji.layout)
    XCTAssertEqual([back.summary, back.ask, back.button], ["Put back the icon for Downloads", "Put back the icon for Downloads?", "Put back"])
    XCTAssertNil(back.layout.icons[.toggleDownloadsManager])
    XCTAssertEqual(back.layout.icons[lock], .emoji("🚀"), "the others stay")
    XCTAssertEqual(problem(.icon(.builtIn(.downloads), nil))?.message, "Downloads already has Dew's icon.")
    XCTAssertEqual(problem(.icon(.builtIn(.backForward), .symbol("arrow.left")))?.message, "Back and forward keep their arrows.")
  }

  func testResetKeepsTheIconsAndResetIconsKeepsThePlaces() throws {
    var layout = try apply(.hide(.builtIn(.dewAgent))).layout
    layout.setIcon(.symbol("lock.fill"), for: lock)
    layout.setIcon(.emoji("🚀"), for: .toggleDownloadsManager)
    let reset = try apply(.reset, to: layout)
    XCTAssertTrue(reset.layout.placesAreStandard)
    XCTAssertEqual(reset.layout.icons.count, 2, "Reset to default keeps the icons")
    let icons = try apply(.resetIcons, to: layout)
    XCTAssertEqual(icons.ask, "Put back Dew's icons for 2 commands?")
    XCTAssertTrue(icons.layout.icons.isEmpty)
    XCTAssertFalse(icons.layout.contains(.dewAgent), "the places stay")
    XCTAssertEqual(problem(.resetIcons)?.refused, false)
  }

  // MARK: list

  func testEntriesSayWhereEachIsAndWhetherItShows() throws {
    var layout = try apply(.add(.command(lock), in: .titleBar, after: nil)).layout
    layout.remove(.builtIn(.splitScreen), from: .topBar)
    let entries = layout.entries(title: title, showsNow: { $0 != .builtIn(.downloads) })
    XCTAssertEqual(entries.first { $0.item == .builtIn(.downloads) }?.state, .whenNeeded)
    XCTAssertEqual(entries.first { $0.item == .command(lock) }, .init(item: .command(lock), title: "Pin page", place: .titleBar, state: .shown))
    XCTAssertEqual(entries.last, .init(item: .builtIn(.splitScreen), title: "Side page", place: nil, state: .hidden))
    XCTAssertEqual(entries.filter { $0.place == .sidebar }.map(\.title), ["Sidebar", "Ask Dew", "Lazy Search"])
    layout.setIcon(.symbol("lock.fill"), for: lock)
    XCTAssertEqual(layout.entries(title: title, showsNow: { _ in true }).first { $0.item == .command(lock) }?.icon, .symbol("lock.fill"))
  }
}
