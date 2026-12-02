import GRDB
import XCTest
@testable import DewCore

/// Profiles (`BrowserProfile`): named sets of cookies and sign-ins workspaces are assigned to, a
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
    XCTAssertEqual(home.favoriteScope, .shared)
  }

  func testSeparateProfilesGivesAWorkspaceAProfileOfItsOwnNamedAfterIt() {
    let team = Fixture.workspace("Northwind Labs", in: library)
    team.profileID = team.id
    XCTAssertEqual(team.profileID, team.id, "keyed by the workspace's id: the Chromium profile Separate Profiles gave it")
    XCTAssertEqual(library.profile(withID: team.id)?.name, "Northwind Labs")
    XCTAssertEqual(team.persistentProfile, .isolated(id: team.id.uuidString))
    XCTAssertTrue(team.hasOwnDataStore)
    team.profileID = nil
    XCTAssertNil(team.profileID)
    XCTAssertNotNil(library.profile(withID: team.id), "the profile stays, with its logins")
  }

  /// A profile's card counts the workspaces its list shows: never "4 workspaces" over a list showing only Home.
  func testAProfilesCardCountsTheWorkspacesItsListShows() {
    let archived = Fixture.workspace("Old", in: library)
    actions.archiveWorkspace(archived)
    library.ensureQuick()
    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    XCTAssertEqual(library.workspaces(onProfile: BrowserProfile.personalID).count, 4, "every workspace on Personal")
    XCTAssertEqual(library.profileListedWorkspaces(onProfile: BrowserProfile.personalID), [home])
    XCTAssertEqual(library.profileListedWorkspaces, [home])
    let work = actions.createProfile(name: "Work")
    let a = Fixture.workspace("A", in: library)
    actions.setProfile(work.id, for: a)
    XCTAssertEqual(library.profileListedWorkspaces(onProfile: work.id), [a])
    XCTAssertEqual(library.profileListedWorkspaces(onProfile: BrowserProfile.personalID), [home])
  }

  func testWorkspacesOnOneProfileShareItsCookiesAndFavorites() {
    let work = actions.createProfile(name: "Work")
    let a = Fixture.workspace("A", in: library), b = Fixture.workspace("B", in: library)
    actions.setProfile(work.id, for: a)
    actions.setProfile(work.id, for: b)
    XCTAssertEqual(a.persistentProfile, .isolated(id: work.id.uuidString))
    XCTAssertEqual(a.persistentProfile, b.persistentProfile)
    XCTAssertEqual(a.favoriteScope, .profile(work.id))
    XCTAssertEqual(a.favoriteScope, b.favoriteScope)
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
    XCTAssertEqual(home.favoriteScope, .shared)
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

  func testLinksOfAPersonalFavoriteOpenOnPersonalWhateverTheDefault() throws {
    let work = actions.createProfile(name: "Work")
    actions.setDefaultProfile(work.id)
    actions.setProfile(work.id, for: home)
    let favorite = BrowserTab(url: URL(string: "https://mail.example")!, title: "Mail")
    library.insertFavorite(favorite, in: .shared)
    let ws = try XCTUnwrap(actions.workspace(forLinksOf: favorite), "no workspace on Personal: Quick")
    XCTAssertTrue(ws.isQuick, "pages without a home go to Quick")
    XCTAssertNil(ws.profileID, "on the applet's profile, not the default")
    XCTAssertEqual(ws.favoriteScope, .shared)
    XCTAssertTrue(actions.workspace(forLinksOf: favorite) === ws, "the same Quick each time, not a new workspace")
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

  func testDeletingAProfileMovesItsWorkspacesAndFavoritesAndDeletesItsData() {
    let work = actions.createProfile(name: "Work")
    let side = actions.createProfile(name: "Side")
    actions.setDefaultProfile(side.id)
    let a = Fixture.workspace("A", in: library), b = Fixture.workspace("B", in: library)
    actions.setProfile(work.id, for: a)
    actions.setProfile(work.id, for: b)
    library.archiveForTest(b)
    library.currentWorkspace = a
    let mail = actions.addFavorite(url: URL(string: "https://mail.example")!, open: true)
    XCTAssertEqual(mail?.favoriteScope, .profile(work.id))
    XCTAssertTrue(library.activeFavorite === mail)

    actions.deleteProfile(work.id)
    XCTAssertNil(library.profile(withID: work.id))
    XCTAssertEqual(a.profileID, side.id, "to the default profile")
    XCTAssertEqual(b.profileID, side.id, "archived ones too")
    XCTAssertEqual(library.favorites(in: .profile(side.id)).map { $0.url?.host() }, ["mail.example"])
    XCTAssertNil(library.activeFavorite, "the open applet closed")
    XCTAssertTrue(effects.unloaded.contains { $0 === mail })
    XCTAssertEqual(effects.deletedProfileData, [.isolated(id: work.id.uuidString)])

    actions.deleteProfile(side.id)
    XCTAssertEqual(library.defaultProfileID, BrowserProfile.personalID, "the default was deleted: Personal")
    XCTAssertNil(a.profileID, "to Personal, as the default was the one deleted")
    XCTAssertEqual(library.favorites(in: .shared).map { $0.url?.host() }, ["mail.example"])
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

  func testATypedSiteIsItsHost() {
    XCTAssertEqual(BrowserProfile.site(from: "https://www.GitHub.com/org/repo"), "github.com")
    XCTAssertEqual(BrowserProfile.site(from: " *.linear.app "), "linear.app")
    XCTAssertEqual(BrowserProfile.site(from: "localhost:3000"), "localhost")
    XCTAssertNil(BrowserProfile.site(from: "github"), "not a site")
    XCTAssertNil(BrowserProfile.site(from: "two words.com"))
  }

  /// Profiles' sites from before rules become "contains <site>" rules for the profile's workspace used last
  /// (rules are for workspaces only); the profile keeps none.
  func testAProfilesSitesBecomeRulesForItsWorkspaceUsedLast() throws {
    let work = actions.createProfile(name: "Work")
    let office = Fixture.workspace("Office", in: library)
    let lab = Fixture.workspace("Lab", in: library)
    actions.setProfile(work.id, for: office)
    actions.setProfile(work.id, for: lab)
    office.liveState.lastAccessed = Date(timeIntervalSince1970: 200)
    lab.liveState.lastAccessed = Date(timeIntervalSince1970: 100)
    var profile = try XCTUnwrap(library.profile(withID: work.id))
    profile.sites = ["linear.app", "figma.com"]
    library.updateProfile(profile)
    _ = library.changeLog.drain()
    library.adoptLegacyLinkRules()
    XCTAssertEqual(library.linkRules.map(\.text), ["linear.app", "figma.com"])
    XCTAssertEqual(Set(library.linkRules.map(\.workspaceID)), [office.id], "the one used last")
    XCTAssertEqual(library.linkRules.map(\.match), [.contains, .contains])
    XCTAssertEqual(library.profile(withID: work.id)?.sites, [])
    XCTAssertFalse(library.changeLog.isEmpty, "written with the next flush")
    XCTAssertTrue(library.linkRule(for: URL(string: "https://linear.app/acme/inbox"))?.workspace === office)
    library.currentWorkspace = lab
    XCTAssertTrue(library.workspaceToOpen(on: library.profile(withID: work.id)!) === lab, "the current one when it's on it")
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
    library.insertFavorite(BrowserTab(url: URL(string: "https://mail.example")!, title: "Mail"), in: .profile(work.id))
    let gone = actions.createProfile(name: "Gone")
    actions.deleteProfile(gone.id)
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(loaded.profiles.map(\.name), ["Personal", "Work"])
    XCTAssertEqual(loaded.profile(withID: work.id)?.color, .purple)
    XCTAssertEqual(loaded.deletedProfileIDs, [gone.id])
    XCTAssertEqual(loaded.defaultProfileID, work.id)
    XCTAssertEqual(loaded.workspace(withID: home.id)?.profileID, work.id)
    XCTAssertEqual(loaded.favorites(in: .profile(work.id)).map(\.title), ["Mail"])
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
