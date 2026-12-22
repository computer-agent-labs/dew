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

  // MARK: The keys Dew's own Junk drawer had

  /// The launch that turns an earlier build's Junk drawer into an ordinary workspace gives it the keys that went there, once.
  func testAnAdoptedJunkDrawerKeepsItsKeysOnce() {
    for (mode, keys) in [(ShortcutMappingMode.modern, [Shortcut("q")]), (.classic, [Shortcut("q", .control), Shortcut("q")])] {
      let (env, _, library) = make()
      env.setMappingMode(mode)
      let id = WorkspaceCommands.id(add("Junk drawer", to: library, id: Workspace.junkDrawerID).id)
      env.followUserCommands()
      WorkspaceCommands.keepJunkDrawersKeys(library, shortcuts: env.shortcuts)
      XCTAssertEqual(env.shortcuts.shortcuts(for: id), [], "\(mode): only at that launch")

      library.adoptedJunkDrawer = true
      WorkspaceCommands.keepJunkDrawersKeys(library, shortcuts: env.shortcuts)
      XCTAssertEqual(env.shortcuts.shortcuts(for: id), keys, "\(mode)")

      env.shortcuts.resetToDefault(id)
      WorkspaceCommands.keepJunkDrawersKeys(library, shortcuts: env.shortcuts)
      XCTAssertEqual(env.shortcuts.shortcuts(for: id), [], "\(mode): taken away since, they stay away")
    }
  }

  func testAnAdoptedJunkDrawerTakesNoKeyOfAnotherCommandAndKeepsItsOwn() {
    // Q given to another command: only Classic's ⌃Q is left.
    for (mode, keys) in [(ShortcutMappingMode.modern, nil), (.classic, [Shortcut("q", .control)])] as [(ShortcutMappingMode, [Shortcut]?)] {
      let (env, _, library) = make()
      env.setMappingMode(mode)
      let id = WorkspaceCommands.id(add("Junk drawer", to: library, id: Workspace.junkDrawerID).id)
      env.followUserCommands()
      env.shortcuts.setShortcuts([Shortcut("q")], for: .doneMainPage)
      library.adoptedJunkDrawer = true
      WorkspaceCommands.keepJunkDrawersKeys(library, shortcuts: env.shortcuts)
      XCTAssertEqual(env.settings.settings.remappedCommands[id.rawValue], keys, "\(mode)")
      XCTAssertEqual(env.shortcuts.shortcuts(for: .doneMainPage), [Shortcut("q")], "\(mode)")
    }
    // Keys the person gave it, or none at all, stay.
    for own in [[Shortcut("y", .control)], []] {
      let (env, _, library) = make()
      let id = WorkspaceCommands.id(add("Junk drawer", to: library, id: Workspace.junkDrawerID).id)
      env.followUserCommands()
      env.shortcuts.setShortcuts(own, for: id)
      library.adoptedJunkDrawer = true
      WorkspaceCommands.keepJunkDrawersKeys(library, shortcuts: env.shortcuts)
      XCTAssertEqual(env.shortcuts.shortcuts(for: id), own)
    }
  }

  /// Keys saved for Q's command under either id it had are the workspace's now (a saved file, a synced remap, `dew
  /// shortcuts`).
  func testKeysSavedForGoToQuickAreTheWorkspacesNow() throws {
    let id = WorkspaceCommands.id(Workspace.junkDrawerID)
    for earlier in ["goToQuick", "createEphemeralWorkspace"] {
      XCTAssertEqual(CommandID(earlier), id, earlier)
      XCTAssertEqual(try JSONDecoder().decode([CommandID].self, from: Data("[\"\(earlier)\"]".utf8)), [id], earlier)
      var saved = CommandSettings()
      saved.remappedCommands = [earlier: [Shortcut("j", .control)]]
      let loaded = try JSONDecoder().decode(CommandSettings.self, from: JSONEncoder().encode(saved))
      XCTAssertEqual(loaded.remappedCommands, [id.rawValue: [Shortcut("j", .control)]], earlier)
    }
  }
}
