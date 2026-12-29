import XCTest
@testable import DewCore

/// Where links from other apps go and when they preview in the mini-window.
@MainActor
final class ExternalLinkPlanTests: XCTestCase {
  private var library: BrowserLibrary!
  private var work: Workspace!
  private var home: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    work = Fixture.workspace("Work", in: library)
  }

  private func plan(_ url: String) -> OpenInWorkspaceUseCase.Plan {
    OpenInWorkspaceUseCase.externalLinkPlan(for: URL(string: url), in: library)
  }

  @discardableResult
  private func rule(_ text: String, _ match: LinkRule.Match = .contains, to ws: Workspace) -> LinkRule {
    library.saveLinkRule(LinkRule(match: match, text: text, workspaceID: ws.id))
  }

  func testALinkWithNoRulePreviewsOverTheCurrentWorkspace() throws {
    library.currentWorkspace = work
    let p = plan("https://example.com/a")
    XCTAssertFalse(p.closePopOut)
    XCTAssertTrue(p.targetWorkspace === work)
    XCTAssertNil(p.rule)

    // Earlier builds' default, an inbox of their own.
    library.defaultPagePreference.openInWorkspace = try XCTUnwrap(PagePreference.OpenInWorkspace(stringValue: "sharedWithMe"))
    XCTAssertTrue(plan("https://example.com").targetWorkspace === work)
  }

  func testPreferredWorkspaceAndPreviewMode() {
    library.currentWorkspace = home
    library.defaultPagePreference.openInWorkspace = .workspace(workspaceId: work.id.uuidString)
    library.linkPreviewMode = .never
    XCTAssertEqual(library.defaultPagePreference.popOutSetting, .off, "the default row's pop-out setting follows")
    let p = plan("https://example.com")
    XCTAssertTrue(p.closePopOut, "never: main window")
    XCTAssertTrue(p.targetWorkspace === work)
    library.defaultPagePreference.openInWorkspace = .workspace(workspaceId: UUID().uuidString)
    XCTAssertTrue(plan("https://example.com").targetWorkspace === home, "a workspace that's gone: the current one")
  }

  /// "Current workspace": a link that matches no waypoint goes to the workspace the active window shows as it arrives;
  /// to the person's used last when that's one "Other links open in" couldn't name, or there's none. A waypoint still wins.
  func testCurrentWorkspaceFollowsTheActiveWindow() throws {
    let value = try XCTUnwrap(PagePreference.OpenInWorkspace(stringValue: "current"))
    XCTAssertEqual(value, .currentWorkspace, "stored and synced as \"current\"")
    XCTAssertEqual(value.stringValue, "current")
    library.defaultPagePreference.openInWorkspace = value

    let teamProfile = BrowserProfile(name: "Team", color: .purple)
    library.addProfile(teamProfile)
    let team = Fixture.workspace("Team", in: library)
    team.profileID = teamProfile.id
    let incognito = Fixture.workspace("Incognito", in: library)
    incognito.isPrivate = true
    let agents = library.ensureAgents()
    let playground = Fixture.workspace("Playground", in: library, id: Workspace.playgroundWorkspaceID)
    home.liveState.lastAccessed = Date(timeIntervalSince1970: 1)
    work.liveState.lastAccessed = Date(timeIntervalSince1970: 2)
    incognito.liveState.lastAccessed = Date(timeIntervalSince1970: 3)
    agents.liveState.lastAccessed = Date(timeIntervalSince1970: 4)
    let cases: [(Workspace?, Workspace, String)] = [
      (work, work, "the active window's workspace"),
      (home, home, "it follows a switch"),
      (team, team, "one on another profile: opens there, in its profile"),
      (incognito, work, "incognito: never, the person's used last"),
      (agents, work, "Agent hub: the person's used last"),
      (playground, work, "the tour's Playground: the person's used last"),
      (nil, work, "no workspace: the person's used last"),
    ]
    for (current, expected, why) in cases {
      library.currentWorkspace = current
      let p = plan("https://example.com/a")
      XCTAssertTrue(p.targetWorkspace === expected, "\(why): \(p.targetWorkspace?.title ?? "nil")")
      XCTAssertNil(p.rule)
      XCTAssertFalse(p.closePopOut, "previews as the mode says")
    }

    library.currentWorkspace = work
    WorkspaceArchivalUseCase.archive(work, in: library)
    XCTAssertTrue(plan("https://example.com").targetWorkspace === home, "a current workspace that's no longer open: the one used last of those that are")
    WorkspaceArchivalUseCase.unarchive(work, in: library)

    library.currentWorkspace = home
    rule("github.com", to: work)
    XCTAssertTrue(plan("https://github.com/a").targetWorkspace === work, "a waypoint still sends its links to its workspace")
    library.linkPreviewMode = .withoutRule
    XCTAssertTrue(plan("https://github.com/a").closePopOut)
    XCTAssertFalse(plan("https://example.com").closePopOut, "a link without one previews, over the current workspace")
    XCTAssertTrue(plan("https://example.com").targetWorkspace === home)
  }

  func testOtherLinksOpenInOffersThePersonsWorkspacesAndSelectsTheOneEverySavedFormMeans() throws {
    let mine = WorkspaceSummary(id: work.id, title: "Work", icon: "💼")
    let homeSummary = WorkspaceSummary(id: home.id, title: "Home", icon: "🏠")
    let junk = WorkspaceSummary(id: Workspace.junkDrawerID, title: "Links", icon: "📎")
    let agents = WorkspaceSummary(id: Workspace.agentsWorkspaceId, title: Workspace.agentsTitle, icon: Workspace.agentsIcon, isSpecial: true, isAgents: true)
    let incognito = WorkspaceSummary(title: "Incognito", isPrivate: true)
    let playground = WorkspaceSummary(id: Workspace.playgroundWorkspaceID, title: "Playground")
    let all = [mine, incognito, homeSummary, junk, agents, playground]
    let choices = WorkspaceSummary.linkFallbackChoices(all)
    XCTAssertEqual(choices.map(\.title), ["Current workspace", "Work 💼", "Home 🏠", "Links 📎"])
    XCTAssertEqual(choices.map(\.place), [.currentWorkspace, PagePreference.OpenInWorkspace(workspaceID: mine.id),
                                          .workspace(workspaceId: homeSummary.id.uuidString),
                                          .workspace(workspaceId: junk.id.uuidString)])
    for (stored, choice) in [("current", 0), ("sharedWithMe", 0), (Workspace.formerJunkDrawerID.uuidString, 3),
                             (Workspace.externalLinksID.uuidString, 3), (junk.id.uuidString, 3)] {
      let value = try XCTUnwrap(PagePreference.OpenInWorkspace(stringValue: stored))
      XCTAssertEqual(WorkspaceSummary.selectedLinkFallback(value, in: choices), choice, stored)
    }
    XCTAssertEqual(WorkspaceSummary.selectedLinkFallback(.workspace(workspaceId: homeSummary.id.uuidString), in: choices), 2)

    // A waypoint is never offered the agents' store.
    XCTAssertEqual(WorkspaceSummary.linkRuleChoices(all).map(\.id), [mine.id, homeSummary.id, junk.id])
  }

  /// A rule, or "Other links open in", naming an inbox of an earlier build's goes to the workspace it is now, wherever the
  /// person is.
  func testARuleOrDefaultNamingAFormerInboxGoesToTheWorkspaceItIsNow() throws {
    let junk = Fixture.workspace("Links", in: library, id: Workspace.junkDrawerID)
    library.currentWorkspace = work
    for legacy in [Workspace.formerJunkDrawerID, Workspace.externalLinksID] {
      XCTAssertEqual(LinkRule(text: "made.example", workspaceID: legacy).workspaceID, junk.id)

      let json = Data(#"{"text":"decoded.example","workspaceID":"\#(legacy.uuidString)"}"#.utf8)
      let decoded = try JSONDecoder().decode(LinkRule.self, from: json)
      XCTAssertEqual(decoded.workspaceID, junk.id)
      let saved = library.saveLinkRule(decoded)
      let routed = plan("https://decoded.example")
      XCTAssertTrue(routed.targetWorkspace === junk)
      XCTAssertEqual(routed.rule?.id, saved.id, "the rule matched")

      var edited = LinkRule(text: "edited.example", workspaceID: work.id)
      edited.workspaceID = legacy
      XCTAssertEqual(edited.workspaceID, junk.id)

      library.defaultPagePreference.openInWorkspace = .workspace(workspaceId: legacy.uuidString)
      XCTAssertTrue(plan("https://example.com").targetWorkspace === junk)
    }
  }

  func testARuleSendsItsLinksToItsWorkspace() {
    rule("github.com", to: work)
    let p = plan("https://github.com/dewbrowser/app")
    XCTAssertTrue(p.targetWorkspace === work)
    XCTAssertNotNil(p.rule)
    XCTAssertFalse(p.closePopOut, "always previews by default")
  }

  /// "Preview links in the mini-window first": always / links without a rule / never.
  func testPreviewModes() {
    rule("github.com", to: work)
    library.linkPreviewMode = .withoutRule
    XCTAssertEqual(library.defaultPagePreference.popOutSetting, .on)
    XCTAssertTrue(plan("https://github.com").closePopOut, "a rule's link goes straight to its workspace")
    XCTAssertFalse(plan("https://example.com").closePopOut, "a link without one previews")
    library.linkPreviewMode = .always
    XCTAssertFalse(plan("https://github.com").closePopOut)
  }

  /// "contains" catches subdomains and any link with the text; "is exactly" ignores the scheme, www., a trailing "/" and
  /// the "#…" part, not the "?…" part.
  func testContainsAndIsExactly() {
    let contains = LinkRule(text: "GitHub.com", workspaceID: work.id)
    XCTAssertTrue(contains.matches(URL(string: "https://gist.github.com/sam/abc")!))
    XCTAssertTrue(contains.matches(URL(string: "https://www.google.com/search?q=github.com")!), "contains, as decided")
    XCTAssertFalse(contains.matches(URL(string: "https://gitlab.com")!))
    XCTAssertFalse(contains.matches(URL(string: "mailto:sam@github.com")!), "web links only")
    let exactly = LinkRule(match: .exactly, text: "mail.google.com/mail/u/0", workspaceID: home.id)
    XCTAssertTrue(exactly.matches(URL(string: "https://www.mail.google.com/mail/u/0/#inbox")!))
    XCTAssertTrue(exactly.matches(URL(string: "http://mail.google.com/mail/u/0")!))
    XCTAssertFalse(exactly.matches(URL(string: "https://mail.google.com/mail/u/1")!))
    XCTAssertFalse(exactly.matches(URL(string: "https://mail.google.com/mail/u/0?tab=rm")!), "the ?… part counts")
    XCTAssertFalse(LinkRule(text: "  ", workspaceID: home.id).matches(URL(string: "https://a.com")!), "an empty rule matches nothing")
  }

  /// "is exactly" first, then the longest text, then the first in the list.
  func testTheMostExactRuleWins() {
    let launch = Fixture.workspace("Launch", in: library)
    rule("github.com", to: work)
    rule("github.com/dewbrowser", to: launch)
    XCTAssertTrue(plan("https://github.com/dewbrowser/app/pull/12").targetWorkspace === launch, "the longest")
    XCTAssertTrue(plan("https://github.com/torvalds/linux").targetWorkspace === work)
    rule("github.com/dewbrowser/app", .exactly, to: home)
    XCTAssertTrue(plan("https://github.com/dewbrowser/app/").targetWorkspace === home, "is exactly beats a longer contains")
    XCTAssertTrue(plan("https://github.com/dewbrowser/app/pull/1").targetWorkspace === launch)
  }

  /// An archived workspace's rules are paused: its links act as if they had none, until it comes back.
  func testArchivingPausesAWorkspacesRules() {
    library.currentWorkspace = home
    let design = Fixture.workspace("Design", in: library)
    _ = rule("figma.com", to: design)
    WorkspaceArchivalUseCase.archive(design, in: library)
    XCTAssertTrue(plan("https://figma.com/file/x").targetWorkspace === home)
    XCTAssertNil(plan("https://figma.com/file/x").rule)
    WorkspaceArchivalUseCase.unarchive(design, in: library)
    XCTAssertTrue(plan("https://figma.com/file/x").targetWorkspace === design)
  }

  /// One rule per match and text: a new one replaces the old one, a paused one too.
  func testSavingARuleForTheSameTextReplacesIt() {
    let design = Fixture.workspace("Design", in: library)
    let old = rule("figma.com", to: design)
    WorkspaceArchivalUseCase.archive(design, in: library)
    let new = rule(" Figma.com ", to: home)
    XCTAssertEqual(library.linkRules.count, 1)
    XCTAssertEqual(new.id, old.id, "in its place")
    XCTAssertEqual(library.linkRules.first?.workspaceID, home.id)
    rule("figma.com", .exactly, to: work)
    XCTAssertEqual(library.linkRules.count, 2, "another match is another rule")
    var edited = library.linkRules[1]
    edited.match = .contains
    library.updateLinkRule(edited)
    XCTAssertEqual(library.linkRules.map(\.workspaceID), [work.id], "an edit that matches another rule replaces it")
  }

  func testRememberSavesTheSiteYoureOn() {
    XCTAssertEqual(LinkRule.siteText(for: URL(string: "https://www.GitHub.com/sam/abc")), "github.com")
    XCTAssertEqual(LinkRule.siteText(for: URL(string: "https://gist.github.com/sam/abc")), "gist.github.com")
    XCTAssertNil(LinkRule.siteText(for: URL(string: "file:///tmp/a.html")))
  }

  /// A link whose page is already open where it goes shows that page: same address like "is exactly" compares it.
  func testTheOpenPageAtALinksAddress() {
    let issue = Fixture.tab("https://linear.app/acme/issue/ENG-42", in: work)
    Fixture.tab("https://linear.app/acme/issue/ENG-43?view=board", in: work)
    XCTAssertTrue(work.openPage(at: URL(string: "https://www.linear.app/acme/issue/ENG-42/#comment-7")!) === issue)
    XCTAssertNil(work.openPage(at: URL(string: "https://linear.app/acme/issue/ENG-43")!), "the ?… part counts")
    XCTAssertNil(home.openPage(at: URL(string: "https://linear.app/acme/issue/ENG-42")!), "only the workspace it goes to")
    issue.liveState.pendingDeletion = true
    XCTAssertNil(work.openPage(at: URL(string: "https://linear.app/acme/issue/ENG-42")!), "a page being closed doesn't count")
  }

  /// Sites' "Add to workspace" rows from before rules become "contains <site>" rules; a site a profile also had keeps
  /// its row's workspace; rules for a workspace that's gone go.
  func testOldSiteRowsAndProfileSitesBecomeRules() throws {
    let row = PagePreference(host: "www.GitHub.com")
    row.openInWorkspace = .workspace(workspaceId: work.id.uuidString)
    row.zoomFactor = 1.25
    library.addPagePreference(row)
    let gone = PagePreference(host: "gone.example")
    gone.openInWorkspace = .workspace(workspaceId: UUID().uuidString)
    library.addPagePreference(gone)
    let teamProfile = BrowserProfile(name: "Team", color: .purple, sites: ["github.com", "linear.app"])
    library.addProfile(teamProfile)
    let team = Fixture.workspace("Team", in: library)
    team.profileID = teamProfile.id
    library.adoptLegacyLinkRules()
    XCTAssertEqual(library.linkRules.map(\.text), ["github.com", "linear.app"])
    XCTAssertEqual(library.linkRules.map(\.workspaceID), [work.id, team.id], "the row won before, and still does")
    XCTAssertNil(row.openInWorkspace)
    XCTAssertEqual(row.zoomFactor, 1.25, "the row's other settings stay")
    XCTAssertEqual(library.profile(withID: teamProfile.id)?.sites, [])
    _ = library.changeLog.drain()
    library.adoptLegacyLinkRules()
    XCTAssertTrue(library.changeLog.isEmpty, "nothing more to move: nothing recorded")
  }

  func testRulesAndThePreviewModeSurviveARelaunch() throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    rule("github.com/dewbrowser", to: work)
    rule("mail.google.com/mail/u/0", .exactly, to: home)
    library.linkPreviewMode = .withoutRule
    library.defaultPagePreference.openInWorkspace = .currentWorkspace
    store.flushSynchronously()
    let loaded = try SessionStore.loadLibrary(from: db)
    XCTAssertEqual(loaded.linkRules, library.linkRules)
    XCTAssertEqual(loaded.linkPreviewMode, .withoutRule)
    XCTAssertEqual(loaded.defaultPagePreference.openInWorkspace, .currentWorkspace, "Other links open in: Current workspace")
    XCTAssertTrue(loaded.changeLog.isEmpty)
  }

  func testThePreviewSwitchFromBeforeBecomesAMode() throws {
    let db = try AppDatabase.inMemory()
    let store = SessionStore(database: db, library: library)
    store.startAutosave()
    library.defaultPagePreference.popOutSetting = .off
    store.flushSynchronously()
    try db.writer.write { db in try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [SettingKey.linkPreviewMode]) }
    XCTAssertEqual(try SessionStore.loadLibrary(from: db).linkPreviewMode, .never, "switch off: never")
  }
}

/// Rules follow their workspace's life: deleting it deletes them (Undo brings them back), and the
/// group move offers a profile's other workspaces' rules to a workspace put on it.
@MainActor
final class LinkRuleActionsTests: XCTestCase {
  private var library: BrowserLibrary!
  private var effects: RecordingEffects!
  private var actions: BrowserActions!
  private var home: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    home = Fixture.workspace("Home", in: library)
    library.currentWorkspace = home
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("link-rules-"))!),
                             effects: effects)
  }

  func testDeletingAWorkspaceDeletesItsRulesAndUndoBringsThemBack() {
    let design = Fixture.workspace("Design", in: library)
    library.saveLinkRule(LinkRule(text: "github.com", workspaceID: home.id))
    library.saveLinkRule(LinkRule(text: "figma.com", workspaceID: design.id))
    library.saveLinkRule(LinkRule(text: "dribbble.com", workspaceID: design.id))
    actions.deleteWorkspace(design)
    XCTAssertEqual(library.linkRules.map(\.text), ["github.com"])
    effects.performUndo()
    XCTAssertTrue(library.contains(design))
    XCTAssertEqual(library.linkRules.map(\.text), ["github.com", "figma.com", "dribbble.com"], "back in their places")
  }

  /// With no workspace a link may go to (only an incognito one and Agent hub), a Home is made for it, once.
  func testALinkWithNowhereToGoGetsAHome() {
    home.isPrivate = true
    let agents = actions.ensureAgents()
    XCTAssertNil(library.loosePagesWorkspace)
    XCTAssertNil(OpenInWorkspaceUseCase.externalLinkPlan(for: URL(string: "https://example.com"), in: library).targetWorkspace)
    let made = actions.workspaceForLoosePages()
    XCTAssertEqual(library.workspaces.map(\.id), [home.id, made.id, agents.id])
    XCTAssertFalse(made.isPrivate)
    XCTAssertTrue(library.currentWorkspace === home, "the window stays where it is")
    XCTAssertTrue(actions.workspaceForLoosePages() === made)
  }

  func testArchivingKeepsTheRules() {
    let design = Fixture.workspace("Design", in: library)
    library.saveLinkRule(LinkRule(text: "figma.com", workspaceID: design.id))
    actions.archiveWorkspace(design)
    XCTAssertEqual(library.linkRules.count, 1)
  }

  func testTheGroupMoveOffersAProfilesOtherWorkspacesRules() throws {
    let work = actions.createProfile(name: "Work")
    let q3 = Fixture.workspace("Q3 Launch", in: library)
    let client = Fixture.workspace("Client X", in: library)
    let q4 = Fixture.workspace("Q4 Launch", in: library)
    actions.setProfile(work.id, for: q3)
    actions.setProfile(work.id, for: client)
    library.saveLinkRule(LinkRule(text: "linear.app/acme/q3", workspaceID: q3.id))
    library.saveLinkRule(LinkRule(text: "figma.com/file/q3-deck", workspaceID: q3.id))
    library.saveLinkRule(LinkRule(text: "clientx.atlassian.net", workspaceID: client.id))
    library.saveLinkRule(LinkRule(text: "github.com", workspaceID: home.id))
    actions.archiveWorkspace(q3)
    XCTAssertTrue(effects.linkRuleMoveOffers.isEmpty)

    actions.setProfile(work.id, for: q4)
    XCTAssertEqual(effects.linkRuleMoveOffers.map(\.id), [q4.id], "put on Work, whose other workspaces have rules")
    let groups = actions.linkRuleGroups(movableTo: q4)
    XCTAssertEqual(groups.map(\.workspace.title), ["Client X", "Q3 Launch"], "open ones first, then archived ones")
    XCTAssertEqual(groups.map(\.isArchived), [false, true])
    let ticked = actions.linkRulesTickedFirst(in: groups)
    XCTAssertEqual(Set(library.linkRules.filter { ticked.contains($0.id) }.map(\.text)), ["linear.app/acme/q3", "figma.com/file/q3-deck"],
                   "the archived workspace's, paused anyway")

    actions.moveLinkRules(ticked, to: q4)
    XCTAssertTrue(library.linkRule(for: URL(string: "https://linear.app/acme/q3/issue/1"))?.workspace === q4, "working again, in Q4")
    XCTAssertEqual(effects.toasts.last?.title, "Links moved")
    effects.performUndo()
    XCTAssertEqual(library.linkRules.filter { $0.workspaceID == q3.id }.count, 2, "one undo puts them back")
  }

  /// A waypoint saved to the agents' store while it was a workspace in the sidebar: its links open as if it had none, in sight.
  func testAWaypointThatNamesAgentsOpensInSight() {
    let agents = library.ensureAgents()
    library.saveLinkRule(LinkRule(text: "linear.app", workspaceID: agents.id))
    let plan = OpenInWorkspaceUseCase.externalLinkPlan(for: URL(string: "https://linear.app/acme"), in: library)
    XCTAssertTrue(plan.targetWorkspace === library.loosePagesWorkspace)
    XCTAssertNotNil(plan.targetWorkspace)
    XCTAssertNil(plan.rule)
    XCTAssertEqual(library.linkRules.map(\.workspaceID), [agents.id], "the waypoint is kept, for the person to point elsewhere")
  }

  /// A profile's sites from before rules, with no workspace on it to send them to, wait for one (before rules, a link to
  /// one made a workspace on the profile).
  func testAProfilesSitesWaitForAWorkspace() throws {
    let work = actions.createProfile(name: "Work")
    var profile = try XCTUnwrap(library.profile(withID: work.id))
    profile.sites = ["linear.app"]
    library.updateProfile(profile)
    library.adoptLegacyLinkRules()
    XCTAssertEqual(library.profile(withID: work.id)?.sites, ["linear.app"], "kept")
    XCTAssertTrue(library.linkRules.isEmpty)
    let office = Fixture.workspace("Office", in: library)
    actions.setProfile(work.id, for: office)
    XCTAssertEqual(library.linkRules.map(\.text), ["linear.app"])
    XCTAssertEqual(library.linkRules.first?.workspaceID, office.id)
    XCTAssertEqual(library.profile(withID: work.id)?.sites, [])
  }

  /// …or for one made on it (here the default profile, so new workspaces go on it).
  func testAProfilesSitesBecomeRulesForAWorkspaceMadeOnIt() throws {
    let work = actions.createProfile(name: "Work")
    var profile = try XCTUnwrap(library.profile(withID: work.id))
    profile.sites = ["linear.app"]
    library.updateProfile(profile)
    actions.setDefaultProfile(work.id)
    let made = actions.createWorkspace(title: "Made", icon: "🧪", goTo: false)
    XCTAssertEqual(made.profileID, work.id)
    XCTAssertEqual(library.linkRules.map(\.workspaceID), [made.id])
    XCTAssertEqual(library.profile(withID: work.id)?.sites, [])
  }

  func testNoGroupMoveOnTheDefaultProfile() {
    let other = Fixture.workspace("Other", in: library)
    library.saveLinkRule(LinkRule(text: "github.com", workspaceID: other.id))
    XCTAssertTrue(actions.linkRuleGroups(movableTo: home).isEmpty, "Personal is the default: no offer (it would list everything)")
    let work = actions.createProfile(name: "Work")
    actions.setDefaultProfile(work.id)
    actions.setProfile(work.id, for: other)
    actions.setProfile(work.id, for: home)
    XCTAssertTrue(effects.linkRuleMoveOffers.isEmpty, "Work is the default now")
  }
}
