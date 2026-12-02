import XCTest
@testable import DewCore

/// The commands that act on one page (`PageCommands`), the rule a page row's buttons are held to: each acts on the page
/// named to it, never the one in front, and the person's own count only when they ask Dew about the page.
@MainActor
final class PageCommandsTests: XCTestCase {
  func testEachActsOnTheNamedPageNotTheMainOne() throws {
    for id in PageCommands.dews.sorted(by: { $0.rawValue < $1.rawValue }) {
      let context = PreviewCommandContext.sample()
      let env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
      let main = try XCTUnwrap(context.primaryTabID)
      let workspace = try XCTUnwrap(context.currentWorkspaceID)
      let named = try XCTUnwrap(context.tabs.first { $0.workspaceID == workspace && $0.id != main && $0.url != nil }).id
      context.shelfLibrary = Fixture.library()
      context.favoritable = [main, named]
      env.run(id, target: .page(named))
      let log = context.log.joined(separator: "\n")
      XCTAssertFalse(log.contains(main.uuidString), "\(id.rawValue) acted on the main page: \(log)")
    }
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
