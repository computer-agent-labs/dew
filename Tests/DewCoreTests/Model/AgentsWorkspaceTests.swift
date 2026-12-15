import XCTest
@testable import DewCore

/// The Agents workspace, the hub: one fixed workspace, Dew's own, after Junk drawer; its name, icon, profile and place
/// are Dew's; grayed while no thread works, ✋ while one needs the person; on this Mac only.
@MainActor
final class AgentsWorkspaceTests: XCTestCase {
  private var library: BrowserLibrary!
  private var home: Workspace!
  private var actions: BrowserActions!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "agents-\(UUID())")!),
                             effects: RecordingEffects())
  }

  private func thread(_ state: AgentThread.State, from workspace: Workspace? = nil) -> AgentThread {
    var thread = AgentThread(sourceWorkspaceID: (workspace ?? home).id, sourceProfileID: BrowserProfile.personalID, surface: .panel)
    thread.state = state
    return thread
  }

  // MARK: One hub, the last of Dew's own

  func testEnsureAgentsMakesOneHubAfterJunkDrawer() {
    let agents = actions.ensureAgents()
    let quick = actions.ensureQuick()
    XCTAssertTrue(actions.ensureAgents() === agents)
    XCTAssertTrue(library.ensureAgents() === agents)
    XCTAssertEqual(library.workspaces.filter(\.isAgents).count, 1)
    XCTAssertEqual(agents.id, Workspace.agentsWorkspaceId)
    XCTAssertEqual(agents.title, Workspace.agentsTitle)
    XCTAssertEqual(agents.icon, Workspace.agentsIcon)
    XCTAssertEqual(agents.icon, DewMark.symbol, "Dew Agent's icon, the Dew mark")
    XCTAssertEqual(SidebarGlyph.resolve(agents.icon ?? ""), .mark)
    let work = actions.createWorkspace(title: "Work", icon: "💼", goTo: false)
    XCTAssertEqual(library.workspaces.map(\.id), [home.id, work.id, quick.id, agents.id])
    XCTAssertTrue(agents.isSpecial)
    XCTAssertTrue(library.visibleWorkspaces.contains(agents), "in the sidebar, empty and in no window")
    XCTAssertFalse(library.regularVisibleWorkspaces.contains(agents))
    XCTAssertFalse(library.profileListedWorkspaces.contains(agents), "on Personal for good")
  }

  /// Its name, icon, profile, privacy and place are Dew's: put back as Dew has them, from the archive too.
  func testEnsureAgentsPutsItBackAsDewHasIt() {
    let agents = actions.ensureAgents()
    let work = actions.createProfile(name: "Work")
    // An icon no build draws now (a symbol name earlier builds stored for the hub, say) goes as any other does.
    agents.icon = "dew.agent.earlier"
    XCTAssertTrue(actions.ensureAgents() === agents)
    XCTAssertEqual(agents.icon, Workspace.agentsIcon, "put back at launch, which ensures the hub")
    agents.title = "Bots"
    agents.icon = "🤖"
    agents.iconURL = URL(string: "https://icons.example/bot.png")
    agents.profileID = work.id
    agents.isPrivate = true
    library.removeFromWorkspaces(agents)
    library.addToArchivedWorkspaces(agents)
    agents.archivedTimestamp = Date()

    XCTAssertTrue(actions.ensureAgents() === agents, "the same one, back from the archive")
    XCTAssertEqual(agents.title, Workspace.agentsTitle)
    XCTAssertEqual(agents.icon, Workspace.agentsIcon)
    XCTAssertNil(agents.iconURL)
    XCTAssertNil(agents.profileID, "Personal")
    XCTAssertFalse(agents.isPrivate)
    XCTAssertNil(agents.archivedTimestamp)
    XCTAssertFalse(library.archivedWorkspaces.contains(agents))
    XCTAssertEqual(library.workspaces.filter(\.isAgents).count, 1)
  }

  /// Rename, icon, profile, incognito, archive, delete and moving it are refused, as for Quick.
  func testTheHubRefusesWhatsDews() {
    let agents = actions.ensureAgents()
    let profile = actions.createProfile(name: "Work")
    let order = library.workspaces.map(\.id)
    actions.editWorkspace(agents, title: "Mine", icon: "🐸", ownProfile: true, isPrivate: true)
    actions.setProfile(profile.id, for: agents)
    actions.archiveWorkspace(agents)
    actions.deleteWorkspace(agents, undoable: false)
    actions.moveWorkspace(agents, to: 0)
    XCTAssertEqual(agents.title, Workspace.agentsTitle)
    XCTAssertEqual(agents.icon, Workspace.agentsIcon)
    XCTAssertNil(agents.profileID)
    XCTAssertFalse(agents.isPrivate)
    XCTAssertNil(agents.archivedTimestamp)
    XCTAssertTrue(library.workspaces.contains(agents))
    XCTAssertEqual(library.workspaces.map(\.id), order)
  }

  // MARK: Gray, lit, ✋

  /// Grayed while no thread works, whatever pages it holds; lit while one does; ✋ while one waits on the person, apart
  /// from the gray. Archived threads count for neither.
  func testGrayedWhileNoThreadWorks() {
    let agents = actions.ensureAgents()
    XCTAssertTrue(agents.isGrayedOut, "no thread")
    let idle = thread(.idle)
    XCTAssertNotNil(actions.openAgentThread(idle))
    XCTAssertFalse(agents.tabs.isEmpty, "the thread's tab is in the hub")
    XCTAssertTrue(agents.isGrayedOut, "a thread, none working: gray, though it holds pages")
    XCTAssertFalse(agents.agentsNeedYou)

    library.updateAgentThread(idle.id) { $0.state = .working }
    XCTAssertEqual(library.workingAgentThreadCount, 1)
    XCTAssertFalse(agents.isGrayedOut, "lit while it works")

    library.updateAgentThread(idle.id) { $0.state = .needsYou }
    XCTAssertEqual(library.needsYouAgentThreadCount, 1)
    XCTAssertTrue(agents.agentsNeedYou, "✋")
    XCTAssertTrue(agents.isGrayedOut, "gray counts working threads only; ✋ is drawn apart")

    library.updateAgentThread(idle.id) { $0.state = .working; $0.archivedAt = Date() }
    XCTAssertTrue(agents.isGrayedOut, "an archived thread doesn't light it")
    XCTAssertFalse(home.isGrayedOut, "an ordinary workspace never grays")
    XCTAssertFalse(home.agentsNeedYou)
  }

  /// A new thread's tab goes in the hub, first, named after it; a thread kept already keeps its tab.
  func testOpeningAThreadGivesItItsTabInTheHub() throws {
    var made = thread(.idle)
    made.title = "Compare the plans"
    let tab = try XCTUnwrap(actions.openAgentThread(made))
    let agents = try XCTUnwrap(library.workspaces.first(where: \.isAgents), "made for it")
    XCTAssertTrue(tab.workspace === agents)
    XCTAssertEqual(tab.dewPage, .agentThread)
    XCTAssertTrue(tab.isNativePage, "drawn by Dew, never loaded in the engine")
    XCTAssertEqual(DewPage.agentThreadID(tab.url), made.id)
    XCTAssertEqual(tab.userFacingTitle, "Dew Agent · Compare the plans", "named \"<Agent> · <words>\"")
    XCTAssertEqual(library.agentThread(made.id)?.tabID, tab.id)
    XCTAssertTrue(actions.openAgentThread(made) === tab, "once")
    XCTAssertEqual(library.agentThreads.count, 1)
    XCTAssertTrue(library.currentWorkspace === home, "the window stays where it was")
  }

  /// The name a workspace was stored under is Dew Agent's: its saved threads keep no other name in their chat's title
  /// once the hub is put back, unless the person named it otherwise; an outside agent that happens to have that name keeps it.
  func testThreadsSavedUnderTheOldNameReadAsDewAgent() throws {
    var asked = thread(.idle)
    asked.title = "Fix login"
    let askedTab = try XCTUnwrap(actions.openAgentThread(asked))
    let unasked = thread(.idle)
    let unaskedTab = try XCTUnwrap(actions.openAgentThread(unasked))
    var renamed = thread(.idle)
    renamed.title = "Groceries"
    let renamedTab = try XCTUnwrap(actions.openAgentThread(renamed))
    let earlier = standIn("Earlier Agent", for: EarlierNames.agentName)
    askedTab.title = "\(earlier) · Fix the login page"
    unaskedTab.title = earlier
    renamedTab.title = "My list"

    // Opening a chat doesn't read every thread for the earlier name: a launch and a sync's apply do.
    _ = actions.openAgentThread(thread(.idle))
    XCTAssertEqual(askedTab.title, "\(earlier) · Fix the login page", "left to the launch and the sync")
    actions.ensureAgents(renamingFormerTitles: true)
    XCTAssertEqual(askedTab.title, "Dew Agent · Fix the login page", "its words as they were (an older Mac's rename, synced)")
    XCTAssertEqual(unaskedTab.title, "Dew Agent")
    XCTAssertEqual(renamedTab.title, "My list", "the person's own name stays")

    let old = AgentThread(kind: .dewAgent, agentName: earlier, sourceWorkspaceID: home.id, sourceProfileID: nil, surface: .panel)
    XCTAssertEqual(old.agentName, "Dew Agent", "a thread saved, or synced from an older Mac, with the old name")
    let outside = AgentThread(kind: .outside, agentName: earlier, sourceWorkspaceID: home.id, sourceProfileID: nil, surface: .panel)
    XCTAssertEqual(outside.agentName, earlier)

    // Another Mac's thread whose record has the earlier name: its chat comes in under Dew Agent's, with no rename.
    var applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    applier.openAgentThread = { [actions] in _ = actions?.openAgentThread($0) }
    let synced = UUID()
    _ = applier.apply(LiveApplyPlan(upserts: [LiveRecordKey(LiveSyncRecords.agentThread, synced.uuidString): [
      "kind": .string("dewAgent"), "agentName": .string(earlier), "title": .string("Book a table"),
      "created": .number(1_800_000_000), "executionMac": .string("another-mac"),
    ]]))
    XCTAssertEqual(library.agentThread(synced)?.tabID.flatMap(library.tab(withID:))?.title, "Dew Agent · Book a table")
  }

  // MARK: On this Mac only

  /// The hub, its pages and its folders make no live-sync record.
  func testTheHubAndItsPagesAndFoldersStayOnThisMac() {
    let agents = actions.ensureAgents()
    let chat = actions.openAgentThread(thread(.idle))
    let page = Fixture.tab("https://example.com", title: "Example", in: agents)
    let folder = PageFolder(name: "Claude Code · Fix login bug")
    agents.insertFolder(folder)
    let records = LiveSyncRecords.all(LiveSyncSources(library: library))
    let ids = Set(records.keys.map(\.string))
    XCTAssertFalse(LiveSyncRecords.syncedWorkspaces(library).contains(agents))
    XCTAssertFalse(ids.contains("workspace/\(Workspace.agentsWorkspaceId.uuidString)"))
    XCTAssertNotNil(chat)
    for tab in [chat, page].compactMap({ $0 }) { XCTAssertFalse(ids.contains("page/\(tab.id.uuidString)")) }
    XCTAssertFalse(ids.contains("folder/\(folder.id.uuidString)"))
    XCTAssertTrue(ids.contains("workspace/\(home.id.uuidString)"), "the person's still go")
  }

  /// Another Mac's records can't make, change or delete the hub, nor add, change or take its pages.
  func testIncomingRecordsCantTouchTheHubOrItsPages() {
    let agents = actions.ensureAgents()
    let page = Fixture.tab("https://chat.example", title: "Chat", in: agents)
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    let workspaceKey = LiveRecordKey(LiveSyncRecords.workspace, Workspace.agentsWorkspaceId.uuidString)
    let pageKey = LiveRecordKey(LiveSyncRecords.page, page.id.uuidString)
    let newPageKey = LiveRecordKey(LiveSyncRecords.page, UUID().uuidString)
    let (result, _) = applier.apply(LiveApplyPlan(upserts: [
      workspaceKey: ["title": .string("Theirs"), "icon": .string("🐸")],
      pageKey: ["title": .string("Theirs"), "workspace": .string(home.id.uuidString)],
      newPageKey: ["url": .string("https://new.example"), "workspace": .string(agents.id.uuidString)],
    ]))
    XCTAssertTrue(result.failed.isSuperset(of: [workspaceKey, pageKey, newPageKey]), "\(result.failed)")
    XCTAssertEqual(agents.title, Workspace.agentsTitle)
    XCTAssertEqual(agents.icon, Workspace.agentsIcon)
    XCTAssertEqual(agents.tabs, [page], "nothing added, nothing taken")
    XCTAssertEqual(page.title, "Chat")

    _ = applier.apply(LiveApplyPlan(deletes: [workspaceKey, pageKey]))
    XCTAssertTrue(library.workspaces.contains(agents), "never deleted")
    XCTAssertEqual(agents.tabs, [page])
  }

  /// A record under a hub folder's or divider's id, naming an ordinary workspace or folder, takes nothing out of Agents:
  /// the owner here is checked, not only where the record sends it.
  func testIncomingRecordsCantTakeAHubFolderOrDividerOut() {
    let agents = actions.ensureAgents()
    let folder = PageFolder(name: "Dew Agent · Compare plans")
    agents.insertFolder(folder)
    let divider = PageDivider(name: "Sources")
    folder.insertDivider(divider, at: 0)
    let homeFolder = PageFolder(name: "Home's")
    home.insertFolder(homeFolder)
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    let folderKey = LiveRecordKey(LiveSyncRecords.folder, folder.id.uuidString)
    let dividerKey = LiveRecordKey(LiveSyncRecords.divider, divider.id.uuidString)
    let (result, _) = applier.apply(LiveApplyPlan(upserts: [
      folderKey: ["workspace": .string(home.id.uuidString), "name": .string("Theirs"), "collapsed": .bool(true)],
      dividerKey: ["folder": .string(homeFolder.id.uuidString), "name": .string("Theirs"), "order": .number(9)],
    ]))
    XCTAssertTrue(result.failed.isSuperset(of: [folderKey, dividerKey]), "\(result.failed)")
    XCTAssertTrue(folder.workspace === agents, "the folder stays in Agents")
    XCTAssertTrue(agents.folders.contains(folder))
    XCTAssertFalse(home.folders.contains(folder))
    XCTAssertEqual(folder.name, "Dew Agent · Compare plans")
    XCTAssertFalse(folder.isCollapsed)
    XCTAssertTrue(divider.folder === folder, "the divider stays in its folder")
    XCTAssertEqual(folder.dividers, [divider])
    XCTAssertTrue(homeFolder.dividers.isEmpty)
    XCTAssertEqual(divider.name, "Sources")
  }

  /// With no hub yet, a record under its id still makes nothing: it's made here, by `ensureAgents`.
  func testARecordUnderTheHubsIdMakesNoWorkspace() {
    let applier = LiveSyncApplier(sources: LiveSyncSources(library: library))
    let key = LiveRecordKey(LiveSyncRecords.workspace, Workspace.agentsWorkspaceId.uuidString)
    let (result, _) = applier.apply(LiveApplyPlan(upserts: [key: ["title": .string("Agents"), "order": .number(3)]]))
    XCTAssertTrue(result.failed.contains(key))
    XCTAssertNil(library.workspace(withID: Workspace.agentsWorkspaceId))
  }
}
