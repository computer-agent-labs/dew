import XCTest
@testable import DewCore

/// The commands that act on one page (`PageCommands`), the rule a page row's buttons are held to: each acts on the page
/// named to it, never the one in front, and the person's own count only when they ask Dew about the page.
@MainActor
final class PageCommandsTests: XCTestCase {
  func testEachActsOnTheNamedPageNotTheMainOne() throws {
    var notNamed: [String] = []
    for id in PageCommands.dews.sorted(by: { $0.rawValue < $1.rawValue }) {
      let context = PreviewCommandContext.sample()
      let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
      let main = try XCTUnwrap(context.primaryTabID)
      let workspace = try XCTUnwrap(context.currentWorkspaceID)
      let namedTab = try XCTUnwrap(context.tabs.first { $0.workspaceID == workspace && $0.id != main && $0.url != nil })
      let named = namedTab.id
      context.shelfLibrary = Fixture.library()
      context.favoritable = [main, named]
      // A modal it opens (Edit pinned URL's) names its page too.
      var modals: [String] = []
      env.modalPresented = { modal, _ in modals.append(String(describing: modal)) }
      let savedBefore = Set(context.shelfLibrary?.unsortedPages.compactMap { $0.url?.absoluteString } ?? [])
      env.run(id, target: .page(named))
      // And the pages it acted on whose log line doesn't name them, and what Save put in Unsorted.
      let saved = (context.shelfLibrary?.unsortedPages.compactMap { $0.url?.absoluteString } ?? []).filter { !savedBefore.contains($0) }
      let log = (context.log + modals + context.pagesActedOn.map(\.uuidString) + saved).joined(separator: "\n")
      XCTAssertFalse(log.contains(main.uuidString), "\(id.rawValue) acted on the main page: \(log)")
      // What it did, it did to the named page: by its id, or (Copy link, Save) its address. Doing nothing counts (Done side
      // subpages finds none under this page; Unpin side page on a page that isn't pinned only says so).
      let onlyToasts = context.log.allSatisfy { $0.hasPrefix("toast:") } && modals.isEmpty && context.pagesActedOn.isEmpty && saved.isEmpty
      let acted = onlyToasts || log.contains(named.uuidString) || namedTab.url.map { log.contains($0.absoluteString) } == true
      if !acted { notNamed.append("\(id.rawValue): \(log)") }
    }
    XCTAssertEqual(notNamed, [], "didn't act on the page named")
  }

  /// A main page's command's side twin (`sideTwins`, how the Side Page's pill reads its buttons) acts on a page too, and
  /// is the side page's.
  func testSideTwinsArePageCommandsForTheSidePage() {
    for (main, side) in PageCommands.sideTwins {
      XCTAssertTrue(PageCommands.dews.contains(main) && PageCommands.dews.contains(side), main.rawValue)
      XCTAssertNil(PageCommands.sideTwins[side], "\(side.rawValue) is a side page's own")
    }
    XCTAssertTrue(PageCommands.mainOnly.isDisjoint(with: PageCommands.sideTwins.keys), "a twin runs on the side page")
  }

  /// Duplicate run on a Side page (its row's button, the Side Page's pill) copies it into Side, below it; run on the page
  /// in front, as before, into Main.
  func testDuplicateOnASidePageCopiesItIntoSide() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let main = try XCTUnwrap(context.primaryTabID)
    let workspace = try XCTUnwrap(context.currentWorkspaceID)
    let i = try XCTUnwrap(context.tabs.firstIndex { $0.workspaceID == workspace && $0.id != main && $0.url != nil })
    context.tabs[i].isInSideView = true
    let side = context.tabs[i].id
    env.run(.duplicateMainPage, target: .page(side))
    XCTAssertEqual(context.log.last, "duplicateTab(\(side),side:true)")
    env.run(.duplicateMainPage)
    XCTAssertEqual(context.log.last, "duplicateTab(\(main),side:false)")
  }

  /// A chat, or an agent's page, in Main has no copy, isn't a subpage and stays in its workspace.
  func testNoOrganizingAChatOrAnAgentsPage() throws {
    let context = PreviewCommandContext.sample()
    let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    let i = try XCTUnwrap(context.tabs.firstIndex { $0.id == context.primaryTabID })
    context.secondaryTabID = context.primaryTabID
    let commands: [CommandID] = [.duplicateMainPage, .makeSubpage, .removeSubpage, .moveMainPage,
                                 .duplicateSidePage, .makeSideSubpage, .removeSideSubpage, .moveSidePage]
    XCTAssertEqual(commands.map { env.row($0)?.disabled }, commands.map { _ in false }, "a page of the person's")
    context.tabs[i].workspaceID = Workspace.agentsWorkspaceId
    XCTAssertEqual(commands.map { env.row($0)?.disabled }, commands.map { _ in true }, "an agent's page")
    context.tabs[i].workspaceID = context.currentWorkspaceID
    context.tabs[i].url = DewPage.agentThreadURL(UUID())
    XCTAssertEqual(commands.map { env.row($0)?.disabled }, commands.map { _ in true }, "a chat")
  }

  /// Dew Agent's page commands (aimed at a named page) are among them: one rule for what acts on a page.
  func testDewAgentsPageCommandsAreAmongThem() {
    for command in DewAgentAppTiers.commands where command.scope == .page {
      XCTAssertTrue(PageCommands.acts(command.id), command.id.rawValue)
    }
  }

  func testWindowCommandsAndThePersonsOwnThatDontAskDontAct() {
    for id in [CommandID.newPage, .focusMode, .toggleLeftPanel, .nextWorkspace, .tidyWorkspace, .clearWorkspace] {
      XCTAssertFalse(PageCommands.acts(id), id.rawValue)
    }
    let ask = TweakRecipe(name: "Bullets", kind: .command, steps: [.object(["ask": .string("Summarize {page}")])])
    let open = TweakRecipe(name: "Mail", kind: .command, steps: [.object(["open": .string("https://mail.example")])])
    let mine = CommandID(UserCommands.prefix + UUID().uuidString)
    XCTAssertTrue(PageCommands.acts(mine) { _ in ask }, "an AI command asks about the page it's run on")
    XCTAssertFalse(PageCommands.acts(mine) { _ in open }, "opening a page acts on the window")
    XCTAssertFalse(PageCommands.acts(mine), "a command that's gone")
    XCTAssertFalse(PageCommands.acts(.newPage) { _ in ask }, "only the person's own are looked up")
  }
}
