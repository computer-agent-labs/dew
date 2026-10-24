import GRDB
import XCTest
@testable import DewCore

/// Profiles (2026-10-23; `BrowserProfile`): named sets of cookies and sign-ins workspaces are assigned to, a
/// default for new workspaces, Personal built in, the SigmaOS "Separate Profiles" workspaces adopted without a logout.
@MainActor
final class ProfilesTests: XCTestCase {
  private var library: BrowserLibrary!
  private var actions: BrowserActions!
  private var effects: RecordingEffects!
  private var home: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: "profiles-\(UUID())")!),
                             effects: effects)
  }

  func testAFreshLibraryHasPersonalOnlyAsTheDefault() {
    XCTAssertEqual(library.profiles.map(\.id), [BrowserProfile.personalID])
    XCTAssertEqual(library.personalProfile.name, "Personal")
    XCTAssertEqual(library.defaultProfileID, BrowserProfile.personalID)
    XCTAssertNil(home.profileID)
    XCTAssertEqual(home.persistentProfile, .shared)
    XCTAssertEqual(home.appletScope, .shared)
  }

  func testSeparateProfilesGivesAWorkspaceAProfileOfItsOwnNamedAfterIt() {
    let northwind = Fixture.workspace("Northwind Labs", in: library)
    northwind.profileID = northwind.id
    XCTAssertEqual(northwind.profileID, northwind.id, "keyed by the workspace's id: the Chromium profile Separate Profiles gave it")
    XCTAssertEqual(library.profile(withID: northwind.id)?.name, "Northwind Labs")
    XCTAssertEqual(northwind.persistentProfile, .isolated(id: northwind.id.uuidString))
    XCTAssertTrue(northwind.hasOwnDataStore)
    northwind.profileID = nil
    XCTAssertNil(northwind.profileID)
    XCTAssertNotNil(library.profile(withID: northwind.id), "the profile stays, with its logins")
  }

  func testWorkspacesOnOneProfileShareItsCookiesAndApplets() {
    let work = actions.createProfile(name: "Work")
    let a = Fixture.workspace("A", in: library), b = Fixture.workspace("B", in: library)
    actions.setProfile(work.id, for: a)
    actions.setProfile(work.id, for: b)
    XCTAssertEqual(a.persistentProfile, .isolated(id: work.id.uuidString))
    XCTAssertEqual(a.persistentProfile, b.persistentProfile)
    XCTAssertEqual(a.appletScope, .profile(work.id))
    XCTAssertEqual(a.appletScope, b.appletScope)
    XCTAssertEqual(library.workspaces(onProfile: work.id), [a, b])
    XCTAssertEqual(library.workspaces(onProfile: BrowserProfile.personalID), [home])
    XCTAssertEqual(effects.profileChanges, [a, b], "their open pages move to the profile")
    actions.setProfile(BrowserProfile.personalID, for: a)
    XCTAssertNil(a.profileID, "Personal is nil")
    XCTAssertEqual(a.persistentProfile, .shared)
  }

  func testNewWorkspacesStartInTheDefaultProfile() {
    let work = actions.createProfile(name: "Work")
    actions.setDefaultProfile(work.id)
    let made = actions.createWorkspace(title: "New", icon: "🆕", goTo: false)
    XCTAssertEqual(made.profileID, work.id)
    XCTAssertEqual(actions.createUntitledWorkspace(goTo: false).profileID, work.id, "an untitled one too (a new window's)")
    XCTAssertNil(actions.ensureQuick().profileID, "not Quick: it's on Personal for good")
    let incognito = actions.createPrivateWorkspace(goTo: false)
    XCTAssertEqual(incognito.profileID, work.id, "kept for when Incognito is turned off")
    XCTAssertNil(incognito.persistentProfile)
    XCTAssertNil(home.profileID, "existing workspaces stay where they are")
    let personal = actions.createWorkspace(title: "Mine", icon: "🙂", profileID: BrowserProfile.personalID, goTo: false)
    XCTAssertNil(personal.profileID, "asked for Personal")
  }

  func testPagesMovedIntoANewWorkspaceBringTheirProfile() {
    let work = actions.createProfile(name: "Work")
    let office = Fixture.workspace("Office", in: library)
    actions.setProfile(work.id, for: office)
    let page = Fixture.tab("https://mail.example", in: office)
    let made = actions.createWorkspace(movingIn: [page], goTo: false)
    XCTAssertEqual(made.profileID, work.id, "dropped on +: the page keeps its sign-ins")
    XCTAssertTrue(page.workspace === made)
    let fromHome = actions.createWorkspace(movingIn: [Fixture.tab("https://a.example", in: home)], goTo: false)
    XCTAssertNil(fromHome.profileID)
  }

  func testIncognitoKeepsTheWorkspacesProfileForLater() {
    let work = actions.createProfile(name: "Work")
    actions.setProfile(work.id, for: home)
    actions.editWorkspace(home, isPrivate: true, userInitiated: false)
    XCTAssertNil(home.persistentProfile)
    XCTAssertEqual(home.appletScope, .shared)
    XCTAssertEqual(home.profileID, work.id)
    actions.editWorkspace(home, ownProfile: false, userInitiated: false)
    XCTAssertEqual(home.profileID, work.id, "Separate Profiles is ignored while incognito")
    actions.editWorkspace(home, isPrivate: false, userInitiated: false)
    XCTAssertEqual(home.persistentProfile, .isolated(id: work.id.uuidString), "back on its profile, not one of its own")
  }

  func testANewProfileFromAWorkspaceIsNamedAfterItWithANewID() {
    let first = actions.createProfile(for: home)
    XCTAssertNotEqual(first.id, home.id, "never an id used before: a deleted profile's data must not come back")
    XCTAssertEqual(first.name, "Home")
    XCTAssertEqual(home.profileID, first.id)
    let second = actions.createProfile(for: home)
    XCTAssertEqual(second.name, "Home 2")
    XCTAssertEqual(home.profileID, second.id)
  }

  func testLinksOfAPersonalAppletOpenOnPersonalWhateverTheDefault() throws {
    let work = actions.createProfile(name: "Work")
    actions.setDefaultProfile(work.id)
    actions.setProfile(work.id, for: home)
    let applet = BrowserTab(url: URL(string: "https://mail.example")!, title: "Mail")
    library.insertApplet(applet, in: .shared)
    let ws = try XCTUnwrap(actions.workspace(forLinksOf: applet), "no workspace on Personal: Quick")
    XCTAssertTrue(ws.isQuick, "pages without a home go to Quick")
    XCTAssertNil(ws.profileID, "on the applet's profile, not the default")
    XCTAssertEqual(ws.appletScope, .shared)
    XCTAssertTrue(actions.workspace(forLinksOf: applet) === ws, "the same Quick each time, not a new workspace")
    XCTAssertEqual(library.workspaces.filter(\.isQuick).count, 1)
  }

  func testRenamingAndColours() {
    let work = actions.createProfile(name: "Work")
    let other = actions.createProfile(name: "Work")
    XCTAssertEqual(other.name, "Work 2")
    XCTAssertNotEqual(work.color, other.color, "the next free colour")
    actions.renameProfile(other.id, to: "  ")
    XCTAssertEqual(library.profile(withID: other.id)?.name, "Work 2", "an empty name keeps the old one")
    actions.renameProfile(other.id, to: "work")
    XCTAssertEqual(library.profile(withID: other.id)?.name, "work 2", "names stay apart")
    actions.renameProfile(BrowserProfile.personalID, to: "Me")
    XCTAssertEqual(library.personalProfile.name, "Me", "Personal can be renamed")
    actions.setProfileColor(work.id, to: .pink)
    XCTAssertEqual(library.profile(withID: work.id)?.color, .pink)
  }

  func testDeletingAProfileMovesItsWorkspacesAndAppletsAndDeletesItsData() {
    let work = actions.createProfile(name: "Work")
    let side = actions.createProfile(name: "Side")
    actions.setDefaultProfile(side.id)
    let a = Fixture.workspace("A", in: library), b = Fixture.workspace("B", in: library)
    actions.setProfile(work.id, for: a)
    actions.setProfile(work.id, for: b)
    library.archiveForTest(b)
    library.currentWorkspace = a
    let mail = actions.addApplet(url: URL(string: "https://mail.example")!, open: true)
    XCTAssertEqual(mail?.appletScope, .profile(work.id))
    XCTAssertTrue(library.activeApplet === mail)

    actions.deleteProfile(work.id)
    XCTAssertNil(library.profile(withID: work.id))
    XCTAssertEqual(a.profileID, side.id, "to the default profile")
    XCTAssertEqual(b.profileID, side.id, "archived ones too")
    XCTAssertEqual(library.applets(in: .profile(side.id)).map { $0.url?.host() }, ["mail.example"])
    XCTAssertNil(library.activeApplet, "the open applet closed")
    XCTAssertTrue(effects.unloaded.contains { $0 === mail })
    XCTAssertEqual(effects.deletedProfileData, [.isolated(id: work.id.uuidString)])

    actions.deleteProfile(side.id)
    XCTAssertEqual(library.defaultProfileID, BrowserProfile.personalID, "the default was deleted: Personal")
    XCTAssertNil(a.profileID, "to Personal, as the default was the one deleted")
    XCTAssertEqual(library.applets(in: .shared).map { $0.url?.host() }, ["mail.example"])
  }

  /// A deleted profile never comes back: a workspace on it (deleted before it, back from an undo) goes to the default.
  func testADeletedProfileStaysDeleted() {
    let work = actions.createProfile(name: "Work")
    let side = Fixture.workspace("Side", in: library)
    actions.setProfile(work.id, for: side)
    library.removeFromWorkspaces(side)   // deleted, waiting in an undo
    actions.deleteProfile(work.id)
    XCTAssertEqual(library.deletedProfileIDs, [work.id])
    library.insertIntoWorkspaces(side, at: 0)   // the undo
    XCTAssertNil(side.profileID, "on the default profile (Personal)")
    XCTAssertNil(library.profile(withID: work.id), "not adopted again")
  }

  func testPersonalCantBeDeleted() {
    actions.deleteProfile(BrowserProfile.personalID)
    XCTAssertEqual(library.profiles.map(\.id), [BrowserProfile.personalID])
    XCTAssertTrue(effects.deletedProfileData.isEmpty)
  }

  func testSitesAreHostsInOneProfile() {
    XCTAssertEqual(BrowserProfile.site(from: "https://www.GitHub.com/org/repo"), "github.com")
    XCTAssertEqual(BrowserProfile.site(from: " *.linear.app "), "linear.app")
    XCTAssertEqual(BrowserProfile.site(from: "localhost:3000"), "localhost")
    XCTAssertNil(BrowserProfile.site(from: "github"), "not a site")
    XCTAssertNil(BrowserProfile.site(from: "two words.com"))
    let work = actions.createProfile(name: "Work")
    XCTAssertEqual(actions.addSite("github.com/acme", to: work.id), "github.com")
    actions.addSite("docs.google.com", to: BrowserProfile.personalID)
    actions.addSite("google.com", to: work.id)
    XCTAssertEqual(library.profile(forHost: "gist.github.com")?.id, work.id, "a subdomain")
    XCTAssertEqual(library.profile(forHost: "docs.google.com")?.id, BrowserProfile.personalID, "the most specific site wins")
    XCTAssertEqual(library.profile(forHost: "mail.google.com")?.id, work.id)
    XCTAssertNil(library.profile(forHost: "notgithub.com"))
    actions.addSite("GitHub.com", to: BrowserProfile.personalID)
    XCTAssertEqual(library.personalProfile.sites, ["docs.google.com", "github.com"], "moved: a site opens in one profile")
    XCTAssertEqual(library.profile(withID: work.id)?.sites, ["google.com"])
    actions.removeSite("github.com", from: BrowserProfile.personalID)
    XCTAssertNil(library.profile(forHost: "github.com"))
  }

  func testASiteOpensInAWorkspaceOnItsProfile() throws {
    let work = actions.createProfile(name: "Work")
    actions.addSite("linear.app", to: work.id)
    let url = URL(string: "https://linear.app/acme/inbox")!
    let made = try XCTUnwrap(actions.workspaceForSiteRule(url, from: home), "none on the profile yet: one is made")
    XCTAssertEqual(made.title, "Work")
    XCTAssertEqual(made.profileID, work.id)
    XCTAssertTrue(library.currentWorkspace === home, "not gone to")
    let office = Fixture.workspace("Office", in: library)
    actions.setProfile(work.id, for: office)
    made.liveState.lastAccessed = Date(timeIntervalSince1970: 100)
    office.liveState.lastAccessed = Date(timeIntervalSince1970: 200)
    XCTAssertTrue(actions.workspaceForSiteRule(url, from: home) === office, "the one used last")
    XCTAssertNil(actions.workspaceForSiteRule(url, from: made), "already on the profile")
    XCTAssertNil(actions.workspaceForSiteRule(URL(string: "https://example.com")!, from: home), "no profile has it")
    let incognito = actions.createPrivateWorkspace(goTo: false)
    XCTAssertNil(actions.workspaceForSiteRule(url, from: incognito), "incognito pages stay private")
    library.currentWorkspace = made
    XCTAssertTrue(library.workspaceToOpen(on: library.profile(withID: work.id)!) === made, "the current one when it's on it")
  }

  func testLinksFromOtherAppsFollowTheSitesProfile() throws {
    let work = actions.createProfile(name: "Work")
    actions.addSite("linear.app", to: work.id)
    let url = URL(string: "https://linear.app/acme")!
    let none = OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: library)
    XCTAssertNil(none.targetWorkspace)
    XCTAssertEqual(none.profileWithoutWorkspace?.id, work.id, "the caller makes a workspace on it")
    XCTAssertTrue(none.hasSiteRule)
    XCTAssertFalse(OpenInWorkspaceUseCase.externalLinkPlan(for: URL(string: "https://okta.example")!, in: library).hasSiteRule,
                   "a sign-in page a profile's site redirects to has no rule: the link stays in the profile")
    let office = Fixture.workspace("Office", in: library)
    actions.setProfile(work.id, for: office)
    XCTAssertTrue(OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: library).targetWorkspace === office)
    XCTAssertNil(OpenInWorkspaceUseCase.externalLinkPlan(for: URL(string: "https://example.com")!, in: library).profileWithoutWorkspace)
    // The site's own "Open in workspace" row wins.
    let row = PagePreference(host: "linear.app")
    row.openInWorkspace = .workspace(workspaceId: home.id.uuidString)
    library.addPagePreference(row)
    XCTAssertTrue(OpenInWorkspaceUseCase.externalLinkPlan(for: url, in: library).targetWorkspace === home)
  }

  func testProfilesSavedBeforeSitesHaveNone() throws {
    let json = #"[{"id":"\#(UUID().uuidString)","name":"Old","color":"teal","createdAt":0}]"#
    let decoded = try JSONDecoder().decode([BrowserProfile].self, from: Data(json.utf8))
    XCTAssertEqual(decoded.map(\.sites), [[]])
  }

  func testProfilesAndAssignmentsSurviveARelaunch() throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    let work = actions.createProfile(name: "Work", color: .purple)
    actions.setDefaultProfile(work.id)
    actions.setProfile(work.id, for: home)
    actions.addSite("linear.app", to: work.id)
    library.insertApplet(BrowserTab(url: URL(string: "https://mail.example")!, title: "Mail"), in: .profile(work.id))
    let gone = actions.createProfile(name: "Gone")
    actions.deleteProfile(gone.id)
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(loaded.profiles.map(\.name), ["Personal", "Work"])
    XCTAssertEqual(loaded.profile(withID: work.id)?.color, .purple)
    XCTAssertEqual(loaded.profile(withID: work.id)?.sites, ["linear.app"])
    XCTAssertEqual(loaded.deletedProfileIDs, [gone.id])
    XCTAssertEqual(loaded.defaultProfileID, work.id)
    XCTAssertEqual(loaded.workspace(withID: home.id)?.profileID, work.id)
    XCTAssertEqual(loaded.applets(in: .profile(work.id)).map(\.title), ["Mail"])
    XCTAssertTrue(loaded.changeLog.isEmpty)
  }
}

private extension BrowserLibrary {
  func archiveForTest(_ ws: Workspace) {
    removeFromWorkspaces(ws)
    addToArchivedWorkspaces(ws)
    ws.archivedTimestamp = Date()
  }
}
