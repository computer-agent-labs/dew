import XCTest
@testable import DewCore

/// A shortcut on any workspace (`WorkspaceCommands`): set, matched, named, let go of and synced as a command's is.
@MainActor
final class WorkspaceCommandsTests: XCTestCase {
  private func make() -> (env: CommandEnvironment, context: PreviewCommandContext, library: BrowserLibrary) {
    let context = PreviewCommandContext.sample()
    let library = BrowserLibrary()
    context.tweakLibrary = library
    return (CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence()), context, library)
  }

  private func add(_ title: String, to library: BrowserLibrary, isPrivate: Bool = false, id: UUID = UUID()) -> Workspace {
    let workspace = Workspace(id: id)
    workspace.title = title
    workspace.isPrivate = isPrivate
    library.addToWorkspaces(workspace)
    return workspace
  }

  func testAShortcutGoesToItsWorkspaceAndIsNamedAfterIt() throws {
    let (env, context, library) = make()
    // One the context knows too, so going there shows.
    let target = try XCTUnwrap(context.workspaces.first { $0.id != context.currentWorkspaceID && !$0.isPrivate })
    let workspace = add("Notes", to: library, id: target.id)
    let id = WorkspaceCommands.id(workspace.id)
    env.followUserCommands()
    env.shortcuts.setShortcuts([Shortcut("q")], for: id)

    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [Shortcut("q")])
    XCTAssertEqual(env.commandTitle(for: id), "Go to Notes")
    XCTAssertTrue(env.shortcutSettingsCommands().contains { $0.id == id }, "listed in Settings › Shortcuts")
    env.run(id)
    XCTAssertEqual(context.currentWorkspaceID, workspace.id)

    workspace.title = "Inbox"
    XCTAssertEqual(env.commandTitle(for: id), "Go to Inbox", "a rename keeps the keys and renames the command")
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [Shortcut("q")])
  }

  func testAWorkspaceThatGoesLetsGoOfItsKeysAndTakesThemBack() {
    let (env, _, library) = make()
    let workspace = add("Notes", to: library)
    let id = WorkspaceCommands.id(workspace.id)
    env.followUserCommands()
    env.shortcuts.setShortcuts([Shortcut("y", [.control])], for: id)
    XCTAssertTrue(env.shortcuts.standardMapping.entries.contains { $0.id == id })

    library.removeFromWorkspaces(workspace)
    env.followUserCommands()
    XCTAssertFalse(env.shortcuts.standardMapping.entries.contains { $0.id == id }, "its keys are free")
    XCTAssertNil(env.definition(id))

    library.addToWorkspaces(workspace)
    env.followUserCommands()
    XCTAssertEqual(env.shortcuts.shortcuts(for: id), [Shortcut("y", [.control])], "back, as after Undo")
  }

  func testAPrivateWorkspaceHasNoCommand() {
    let (env, _, library) = make()
    let workspace = add("Secret", to: library, isPrivate: true)
    let id = WorkspaceCommands.id(workspace.id)
    env.followUserCommands()
    XCTAssertNil(env.definition(id))
    XCTAssertFalse(env.shortcuts.extraRemappableOrder.contains(id))
    XCTAssertFalse(env.shortcutSettingsCommands().contains { $0.id == id })
  }

  func testTheKeysSyncAsACommandsDo() throws {
    let (env, _, library) = make()
    let workspace = add("Notes", to: library)
    let id = WorkspaceCommands.id(workspace.id)
    env.followUserCommands()
    env.shortcuts.setShortcuts([Shortcut("q"), Shortcut("q", [.control])], for: id)
    let record = LiveSyncRecords.remapRecord(try XCTUnwrap(env.settings.settings.remappedCommands[id.rawValue]))
    XCTAssertEqual(LiveSyncRecords.remapShortcuts(record), [Shortcut("q"), Shortcut("q", [.control])])
    XCTAssertEqual(CommandID(id.rawValue), id, "the record's id reads back as the workspace's")
    XCTAssertEqual(WorkspaceCommands.workspaceID(of: id), workspace.id)
  }
}
