import GRDB
import XCTest
@testable import DewCore

/// Profiles (`BrowserProfile`): named sets of cookies and sign-ins workspaces are assigned to, a
/// default for new workspaces, Personal built in, SigmaOS workspaces with cookies of their own adopted without a logout.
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

  func testAWorkspacesOwnProfileIsKeyedByItsIDAndNamedAfterIt() {
    let team = Fixture.workspace("Northwind Labs", in: library)
    team.profileID = team.id
    XCTAssertEqual(team.profileID, team.id, "keyed by the workspace's id: the Chromium profile it had of its own")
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
    // From its picker, its pages with unsaved changes ask first (they open again in Personal): Stay keeps it on Work.
    Fixture.tab("https://docs.example", in: a)
    effects.pagesAskBeforeLeaving = true
    actions.setProfileAsking(BrowserProfile.personalID, for: a)
    XCTAssertEqual(effects.leaveAsks.last?.action, .changeProfile(toProfile: "Personal"))
    effects.answerLeave(false)
    XCTAssertEqual(a.profileID, work.id, "Stay: nothing changed")
    actions.setProfileAsking(BrowserProfile.personalID, for: a)
    effects.answerLeave(true)
    XCTAssertNil(a.profileID, "Personal is nil")
    XCTAssertEqual(a.persistentProfile, .shared)
  }

  func testTheIncognitoSwitchAsksFirstAndStayKeepsItAsItWas() {
    let a = Fixture.workspace("A", in: library)
    Fixture.tab("https://docs.example", in: a)
    effects.pagesAskBeforeLeaving = true
    actions.setPrivateAsking(true, for: a)
    XCTAssertEqual(effects.leaveAsks.last?.action, .incognito(on: true, toProfile: "Incognito"))
    effects.answerLeave(false)
    XCTAssertFalse(a.isPrivate, "Stay: nothing changed")
    actions.setPrivateAsking(true, for: a)
    effects.answerLeave(true)
    XCTAssertTrue(a.isPrivate)
    actions.setPrivateAsking(false, for: a)
    XCTAssertEqual(effects.leaveAsks.last?.action, .incognito(on: false, toProfile: "Personal"), "back to its profile")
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
    XCTAssertEqual(home.profileID, work.id, "its own profile is ignored while incognito")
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

  func testRenamingAndColors() {
    let work = actions.createProfile(name: "Work")
    let other = actions.createProfile(name: "Work")
    XCTAssertEqual(other.name, "Work 2")
    XCTAssertNotEqual(work.color, other.color, "the next free color")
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
    mail?.url = URL(string: "https://crm.example/home")

    // From Settings, its pages with unsaved changes ask first (they open again in Side): Stay keeps the profile.
    library.perPageProfiles = true
    let own = Fixture.tab("https://own.example", in: home)
    own.profileID = work.id
    effects.pagesAskBeforeLeaving = true
    actions.deleteProfileAsking(work.id)
    XCTAssertEqual(effects.leaveAsks.last?.action, .deleteProfile(name: "Work"))
    XCTAssertTrue(effects.leaveAsks.last?.pages.contains { $0 === mail } == true, "its favorites' pages too")
    XCTAssertTrue(effects.leaveAsks.last?.pages.contains { $0 === own } == true, "and pages set to it on their own")
    effects.answerLeave(false)
    XCTAssertNotNil(library.profile(withID: work.id), "Stay: nothing changed")
    actions.deleteProfileAsking(work.id)
    effects.answerLeave(true)
    effects.pagesAskBeforeLeaving = false
    XCTAssertNil(library.profile(withID: work.id))
    XCTAssertEqual(a.profileID, side.id, "to the default profile")
    XCTAssertEqual(b.profileID, side.id, "archived ones too")
    XCTAssertEqual(library.favorites(in: .profile(side.id)).map { $0.url?.host() }, ["mail.example"], "freed: at its home")
    XCTAssertEqual(mail?.pinnedURL?.absoluteString, "https://mail.example", "its home kept in the set taking it over")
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

  /// Settings › Advanced › Experimental "Per-page profiles": a page set to its own profile loads there, other pages
  /// and the workspace stay on the workspace's; with the switch off every page loads in its workspace's again, and
  /// the choice waits for it to come back on.
  func testAPageOnItsOwnProfileWhileTheSwitchIsOn() throws {
    let work = actions.createProfile(name: "Work")
    let mail = Fixture.tab("https://mail.example", in: home), other = Fixture.tab("https://news.example", in: home)
    var asked: [[UUID]] = []
    library.onPageProfilesChange = { asked.append($0.map(\.id)) }
    actions.setPageProfile(work.id, for: [mail])
    XCTAssertEqual(mail.profileID, work.id, "stored with the switch off")
    XCTAssertEqual(home.profileKind(for: mail), .shared, "but loads in the workspace's while it's off")
    XCTAssertFalse(library.pageProfileDiffers(mail))
    XCTAssertNil(library.shownOwnProfile(of: mail), "no edge or tag while the switch is off")

    library.perPageProfiles = true
    XCTAssertEqual(home.profileKind(for: mail), .isolated(id: work.id.uuidString))
    XCTAssertEqual(home.profileKind(for: other), .shared, "other pages keep the workspace's")
    XCTAssertEqual(library.profileID(of: other), BrowserProfile.personalID)
    XCTAssertTrue(library.pageProfileDiffers(mail))
    XCTAssertEqual(library.shownOwnProfile(of: mail)?.id, work.id, "its edge, tag and hover card show Work")
    XCTAssertNil(library.shownOwnProfile(of: other))
    XCTAssertEqual(library.workspacesUsing(profile: work.id), [home], "its extensions run where the page is")
    XCTAssertEqual(asked, [[mail.id], [mail.id]], "set, then the switch: the runtime moves it each time")

    actions.setProfile(work.id, for: home)
    XCTAssertEqual(home.profileKind(for: other), .isolated(id: work.id.uuidString), "following pages move with it")
    XCTAssertFalse(library.pageProfileDiffers(mail), "same as the workspace's")
    XCTAssertNil(library.shownOwnProfile(of: mail), "same as the workspace's: nothing shown")
    actions.setPageProfile(work.id, for: [other])
    XCTAssertNil(other.profileID, "the workspace's profile is \"follow the workspace\"")
    actions.setPageProfile(BrowserProfile.personalID, for: [mail])
    XCTAssertEqual(mail.profileID, BrowserProfile.personalID, "Personal on a Work workspace is stored, not nil")
    XCTAssertEqual(home.profileKind(for: mail), .shared)

    let incognito = Fixture.workspace("Private", in: library)
    incognito.isPrivate = true
    let secret = Fixture.tab("https://bank.example", in: incognito)
    actions.setPageProfile(work.id, for: [secret])
    XCTAssertNil(secret.profileID, "incognito pages keep their own off-the-record context")

    library.perPageProfiles = false
    XCTAssertEqual(home.profileKind(for: mail), .isolated(id: work.id.uuidString), "off: back in the workspace's")
    XCTAssertEqual(mail.profileID, BrowserProfile.personalID, "the choice is kept for when it's back on")
  }

  /// Moves keep a page's own profile; a duplicate and a page opened from it take it (sign-in pop-ups and
  /// `window.opener` share one cookie jar); a deleted profile, or one this Mac doesn't know yet, falls back to the
  /// workspace's.
  func testAPagesOwnProfileFollowsItAndFallsBack() throws {
    library.perPageProfiles = true
    let work = actions.createProfile(name: "Work")
    let mail = Fixture.tab("https://mail.example", in: home)
    actions.setPageProfile(work.id, for: [mail])
    let office = Fixture.workspace("Office", in: library)
    actions.moveTab(mail, to: office)
    XCTAssertEqual(office.profileKind(for: mail), .isolated(id: work.id.uuidString), "moved: keeps its sign-ins")

    let copy = try XCTUnwrap(actions.duplicateTab(mail))
    XCTAssertEqual(copy.profileID, work.id)
    let child = Fixture.tab("https://sso.example", in: office)
    actions.inheritPageProfile(child, from: mail)
    XCTAssertEqual(child.profileID, work.id)
    let follows = Fixture.tab("https://follows.example", in: office), plain = Fixture.tab("https://plain.example", in: office)
    actions.inheritPageProfile(plain, from: follows)
    XCTAssertNil(plain.profileID, "from a page that follows its workspace: follows too")

    let unknown = Fixture.tab("https://later.example", in: office)
    unknown.profileID = UUID()
    XCTAssertEqual(office.profileKind(for: unknown), .shared, "a profile not synced here yet: the workspace's")

    var asked: [UUID] = []
    library.onPageProfilesChange = { asked += $0.map(\.id) }
    actions.deleteProfile(work.id)
    XCTAssertNil(mail.profileID)
    XCTAssertNil(copy.profileID)
    XCTAssertEqual(office.profileKind(for: mail), .shared)
    XCTAssertTrue(Set(asked).isSuperset(of: [mail.id, copy.id, child.id]), "loaded ones move to the workspace's jar")
  }

  /// "New Profile" in a page's Profile menu: named after the page's site, the page moves to it.
  func testANewProfileForAPageIsNamedAfterItsSite() {
    library.perPageProfiles = true
    let page = Fixture.tab("https://www.github.com/org/repo", in: home)
    let made = actions.createProfile(forPages: [page])
    XCTAssertEqual(made.name, "github.com")
    XCTAssertEqual(page.profileID, made.id)
    XCTAssertTrue(library.pageProfileDiffers(page))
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
    actions.setPageProfile(BrowserProfile.personalID, for: [Fixture.tab("https://own.example", in: home)])
    Fixture.tab("https://follows.example", in: home)
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(loaded.profiles.map(\.name), ["Personal", "Work"])
    XCTAssertEqual(loaded.profile(withID: work.id)?.color, .purple)
    XCTAssertEqual(loaded.deletedProfileIDs, [gone.id])
    XCTAssertEqual(loaded.defaultProfileID, work.id)
    XCTAssertEqual(loaded.workspace(withID: home.id)?.profileID, work.id)
    XCTAssertEqual(loaded.favorites(in: .profile(work.id)).map(\.title), ["Mail"])
    XCTAssertEqual(loaded.workspace(withID: home.id)?.tabs.map(\.profileID), [BrowserProfile.personalID, nil],
                   "a page's own profile comes back")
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
