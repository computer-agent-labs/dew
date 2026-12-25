import XCTest
@testable import DewCore

/// A thread's pages in Agents use the sign-ins of the workspace it was started from: through the one resolver every
/// page's browser is made with (`Workspace.profileKind(forPage:)`), Personal's
/// included, private handling first; a page moved out takes its new workspace's.
@MainActor
final class AgentThreadProfileTests: XCTestCase {
  private var library: BrowserLibrary!
  private var personal: Workspace!
  private var work: Workspace!
  private var workProfile: BrowserProfile!
  private var fx: RecordingEffects!
  private var actions: BrowserActions!

  override func setUp() async throws {
    library = Fixture.library()
    personal = Fixture.workspace("Home", in: library)
    work = Fixture.workspace("Work", in: library)
    library.currentWorkspace = personal
    fx = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("agent-profiles-"))!),
                             effects: fx)
    workProfile = actions.createProfile(name: "Work")
    actions.setProfile(workProfile.id, for: work)
  }

  private var hub: Workspace { library.workspaces.first(where: \.isAgents)! }

  /// A thread started from `workspace`'s panel, with a page it opened.
  private func threadWithPage(from workspace: Workspace, url: String) throws -> (AgentThread, BrowserTab) {
    let thread = AgentThread(sourceWorkspaceID: workspace.id, sourceProfileID: workspace.profileID ?? BrowserProfile.personalID,
                             surface: .panel)
    XCTAssertNotNil(actions.openAgentThread(thread))
    let page = try XCTUnwrap(actions.openInAgentThread(URL(string: url)!, thread: thread.id))
    return (try XCTUnwrap(library.agentThread(thread.id)), page)
  }

  /// Two threads in one hub, from two profiles: each folder's pages in its own source's cookie jar, Personal's the shared
  /// one, whatever the hub's own (Personal) is. A hub page in no thread's folder is the hub's.
  func testEachFolderUsesItsSourcesProfile() throws {
    let (_, fromWork) = try threadWithPage(from: work, url: "https://mail.example")
    let (_, fromHome) = try threadWithPage(from: personal, url: "https://mail.example")
    XCTAssertEqual(hub.profileKind(forPage: fromWork.id), .isolated(id: workProfile.id.uuidString))
    XCTAssertEqual(hub.profileKind(forPage: fromHome.id), .shared, "Personal's sign-ins")
    XCTAssertEqual(hub.profileKind(forPage: fromWork.id), work.profileKind(forPage: UUID()), "the same jar as Work's own pages")
    let loose = Fixture.tab("https://loose.example", in: hub)
    XCTAssertEqual(hub.profileKind(forPage: loose.id), .shared, "the hub's own")
    XCTAssertNil(hub.profileID, "the hub stays on Personal")
  }

  /// A page its page opened (a popup kept as a page) and a subpage: the same thread's sign-ins.
  func testPopupsInheritTheThreadsProfile() throws {
    let (_, page) = try threadWithPage(from: work, url: "https://shop.example")
    let popup = try XCTUnwrap(actions.createTab(in: hub, url: URL(string: "https://pay.example")!))
    XCTAssertEqual(hub.profileKind(forPage: popup.id), .shared, "not its thread's until it's given")
    actions.inheritAgentThread(popup, from: page)
    XCTAssertEqual(hub.profileKind(forPage: popup.id), .isolated(id: workProfile.id.uuidString))
    let sub = Fixture.tab("https://shop.example/cart", in: hub, parent: page)
    XCTAssertEqual(hub.profileKind(forPage: sub.id), .isolated(id: workProfile.id.uuidString), "a subpage by its page")
  }

  /// A loaded page moved out of its folder to another workspace takes that workspace's profile, and opens again in it at
  /// once (not at its next reload); one taken out of its folder in the hub, the hub's.
  func testAPageMovedOutTakesItsNewWorkspacesProfile() throws {
    let (thread, page) = try threadWithPage(from: work, url: "https://docs.example")
    actions.moveTab(page, to: personal)
    XCTAssertTrue(page.workspace === personal)
    XCTAssertEqual(personal.profileKind(forPage: page.id), .shared)
    XCTAssertTrue(fx.reopenRequests.contains { $0.contains(page) }, "opened again in its new cookie jar")
    XCTAssertNil(library.agentThread(owning: page))

    let other = try XCTUnwrap(actions.openInAgentThread(URL(string: "https://sheets.example")!, thread: thread.id))
    XCTAssertEqual(hub.profileKind(forPage: other.id), .isolated(id: workProfile.id.uuidString))
    actions.takeOutOfFolder([other])
    XCTAssertEqual(hub.profileKind(forPage: other.id), .shared, "the hub's own, outside its thread's folder")
    XCTAssertTrue(fx.reopenRequests.contains { $0.contains(other) })
  }

  /// Private handling wins: a source workspace that's incognito now gives each page an off-the-record context of its own.
  func testAnIncognitoSourceGivesPrivateContexts() throws {
    let (_, page) = try threadWithPage(from: work, url: "https://bank.example")
    work.isPrivate = true
    XCTAssertEqual(hub.profileKind(forPage: page.id), .incognito(id: page.id.uuidString, parent: workProfile.id.uuidString))
    // Off the record, so it's a private page at the boundary: it can't leave for a normal workspace, where it would
    // load in that one's jar; within Agents it moves as before.
    XCTAssertFalse(actions.canMove(page, to: personal))
    XCTAssertTrue(actions.canMove(page, to: hub))
    XCTAssertEqual(WorkspaceOverview.verdict(moving: page, to: personal, in: library), .incognitoBoundary)
    XCTAssertFalse(actions.canMakeFavorite(page), "its address doesn't go into the applet set")
    // Private for Dew Agent and the runtime (history, icons) though it isn't loaded.
    let runtime = TabRuntime(engine: MockBrowserEngine(loadDuration: .zero), library: library, actions: actions,
                             preferences: actions.preferences, history: nil)
    XCTAssertTrue(runtime.dewAgentIsOff(on: page))
    XCTAssertTrue(library.agentsHoldOffTheRecordPages)
    work.isPrivate = false
    XCTAssertFalse(runtime.dewAgentIsOff(on: page), "back on the record with its source")
  }

  /// A popup kept from an archived thread's page: in its folder with its sign-ins, the thread still archived.
  func testAPopupFromAnArchivedThreadKeepsItsFolder() throws {
    let (thread, page) = try threadWithPage(from: work, url: "https://shop.example")
    actions.archiveAgentThreads([thread.id], announce: false)
    let popup = try XCTUnwrap(actions.createTab(in: hub, url: URL(string: "https://pay.example")!))
    actions.inheritAgentThread(popup, from: page)
    XCTAssertEqual(library.agentThread(owning: popup)?.id, thread.id)
    XCTAssertEqual(hub.profileKind(forPage: popup.id), .isolated(id: workProfile.id.uuidString))
    XCTAssertNotNil(library.agentThread(thread.id)?.archivedAt, "still archived")
  }

  /// Clean up in Agents (⌘K) and Pin as Favorite leave a thread's chat where it is: its row would go from the hub with
  /// its thread still kept.
  func testCleanUpAndPinLeaveAThreadsChat() throws {
    let (thread, page) = try threadWithPage(from: work, url: "https://docs.example")
    let chat = try XCTUnwrap(thread.tabID.flatMap(library.tab(withID:)))
    XCTAssertFalse(actions.canMakeFavorite(chat))
    XCTAssertEqual(PinnedSection.clearTargets(in: hub).map(\.id), [page.id], "its pages only")
    actions.clearWorkspace(hub)
    XCTAssertTrue(chat.workspace === hub)
  }

  /// Its profile deleted: no sign-ins (a context of its own), nothing more opens in it until it's replaced, and its open
  /// pages leave the old jar.
  func testAMissingProfileBlocksBrowsing() throws {
    let (thread, page) = try threadWithPage(from: work, url: "https://crm.example")
    actions.deleteProfile(workProfile.id)
    let now = try XCTUnwrap(library.agentThread(thread.id))
    XCTAssertTrue(library.agentThreadProfileIsMissing(now))
    XCTAssertEqual(hub.profileKind(forPage: page.id), .incognito(id: page.id.uuidString, parent: nil))
    XCTAssertNil(actions.openInAgentThread(URL(string: "https://crm.example/2")!, thread: thread.id), "nothing opens")
    XCTAssertTrue(fx.profileChanges.contains(hub), "its pages leave the deleted profile's jar")
  }

  /// Blocked for real: with its profile gone, a page it had loaded is unloaded, not opened
  /// again elsewhere, and neither it nor a new page of its folder (Paste Link into Folder) makes a browser or loads.
  func testAMissingProfileLoadsNothing() throws {
    let engine = MockBrowserEngine(loadDuration: .zero)
    let runtime = TabRuntime(engine: engine, library: library, actions: actions, preferences: actions.preferences, history: nil)
    let (thread, page) = try threadWithPage(from: work, url: "https://crm.example")
    XCTAssertNotNil(runtime.ensureBrowser(for: page), "loaded in its thread's sign-ins")
    XCTAssertEqual(runtime.browser(for: page)?.profile, .isolated(id: workProfile.id.uuidString))
    actions.deleteProfile(workProfile.id)
    XCTAssertTrue(hub.browsingBlocked(forPage: page.id))
    runtime.workspaceProfileDidChange(hub)   // what the effects do with `profileChanges`
    XCTAssertNil(runtime.browser(for: page), "unloaded, not opened again as a guest")
    XCTAssertNil(runtime.ensureBrowser(for: page))
    runtime.navigate(page, to: URL(string: "https://crm.example/next")!)
    XCTAssertNil(runtime.browser(for: page), "no load by navigating either")
    let folder = try XCTUnwrap(library.agentThread(thread.id)?.folderID.flatMap(hub.folder(withID:)))
    let pasted = try XCTUnwrap(actions.newPage(in: folder, url: URL(string: "https://crm.example/pasted")!, openCommandBar: false))
    XCTAssertNil(runtime.ensureBrowser(for: pasted), "a new page of its folder loads nothing")
    XCTAssertFalse(engine.browsers.values.contains { $0.profile.isIncognito }, "no guest browser was made for them")
    XCTAssertTrue(fx.toasts.contains { $0.title.contains("can't browse") }, "the person is told")
  }

  /// A page moved from one thread's folder into another's takes the other's sign-ins at once; a thread's chat doesn't
  /// go into another thread's folder.
  func testAPageRefiledToAnotherThreadTakesItsProfile() throws {
    let (workThread, page) = try threadWithPage(from: work, url: "https://mail.example")
    let (homeThread, _) = try threadWithPage(from: personal, url: "https://home.example")
    let homeFolder = try XCTUnwrap(homeThread.folderID.flatMap(hub.folder(withID:)))
    actions.move([page], into: homeFolder)
    XCTAssertEqual(library.agentThread(owning: page)?.id, homeThread.id)
    XCTAssertEqual(hub.profileKind(forPage: page.id), .shared)
    library.settleRefiledAgentPages()
    XCTAssertTrue(fx.reopenRequests.contains { $0.contains(page) }, "opened again in its new thread's jar")

    let workChat = try XCTUnwrap(workThread.tabID.flatMap(library.tab(withID:)))
    actions.move([workChat], into: homeFolder)
    XCTAssertEqual(library.agentThread(owning: workChat)?.id, workThread.id, "a chat stays in its own thread's folder")
    XCTAssertFalse(actions.canGroup([page]), "no other folders in Agents")
  }

  /// The resolver's lookups: a hub page's thread, its chat's and its folder's.
  func testOwningThread() throws {
    let (thread, page) = try threadWithPage(from: personal, url: "https://a.example")
    let chat = try XCTUnwrap(thread.tabID.flatMap(library.tab(withID:)))
    XCTAssertEqual(library.agentThread(tab: chat.id)?.id, thread.id)
    XCTAssertEqual(library.agentThread(folder: try XCTUnwrap(thread.folderID))?.id, thread.id)
    XCTAssertEqual(library.agentThread(owning: page)?.id, thread.id)
    XCTAssertNil(library.agentThreadProfile(forPage: Fixture.tab("https://b.example", in: personal).id), "outside Agents: none")
  }
}
