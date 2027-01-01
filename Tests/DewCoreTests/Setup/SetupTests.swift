import XCTest
@testable import DewCore

/// Set up with Dew, the core: what setup sees (`SetupScope`), how a plan is checked (`SetupPlanCheck`: what it refuses
/// and what it mends), how it's applied in one go (`BrowserActions.applySetup`), and that one Undo takes back only
/// setup's changes (`undoSetup`).
@MainActor
final class SetupTests: XCTestCase {
  var library: BrowserLibrary!
  var actions: BrowserActions!
  var effects: RecordingEffects!
  var w1: Workspace!
  var w2: Workspace!

  override func setUp() async throws {
    library = Fixture.library()
    w1 = Fixture.workspace("Chrome window 1", in: library)
    w2 = Fixture.workspace("Chrome window 2", in: library)
    library.currentWorkspace = w1
    effects = RecordingEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("setup-"))!),
                             effects: effects)
  }

  @discardableResult
  func page(_ title: String, _ url: String, in ws: Workspace) -> BrowserTab { Fixture.tab(url, title: title, in: ws) }
  func scope() -> SetupScope { SetupScope(library: library) }
  func id(_ page: BrowserTab, in scope: SetupScope) -> String { scope.pages.first { $0.page === page }!.id }
  func check(_ json: String, _ scope: SetupScope) -> Result<SetupChange, SetupPlanCheck.Failure> {
    SetupPlanCheck.check(SetupPlan.parse(json)!, scope: scope, library: library)
  }
  func change(_ json: String, _ scope: SetupScope, file: StaticString = #filePath, line: UInt = #line) -> SetupChange? {
    switch check(json, scope) {
    case .success(let change): return change
    case .failure(let failure):
      XCTFail("refused: \(failure)", file: file, line: line)
      return nil
    }
  }
  private func problems(_ json: String, _ scope: SetupScope) -> String {
    if case .failure(let failure) = check(json, scope) { return failure.description }
    return ""
  }
  /// The Main section as it shows: "[F]" a folder, "-D" a divider, "🔒a" a pinned page, "a" a page.
  private func shown(_ ws: Workspace) -> [String] {
    FolderLayout.entries(of: ws).flatMap { entry -> [String] in
      switch entry {
      case .page(let family): return family.tabs.map { ($0.pinned ? "🔒" : "") + ($0.titleForTabRow) }
      case .folder(let folder, let sections):
        return ["[\(folder.name)]"] + sections.flatMap { section -> [String] in
          (section.divider.map { ["-\($0.name)"] } ?? []) + section.families.flatMap { $0.tabs.map(\.titleForTabRow) }
        }
      }
    }
  }

  // MARK: What setup sees

  func testTheScopeLeavesOutPrivateAndBuiltInWorkspacesGroupsASitesLoosePagesAndReadsShelvesButUnsorted() {
    let secret = Fixture.workspace("Secret", in: library)
    secret.isPrivate = true
    page("hidden", "https://bank.example/account", in: secret)
    library.ensureAgents()
    let a = page("PR 1", "https://github.com/x/pull/1", in: w1)
    page("PR 2", "https://github.com/x/pull/2", in: w1)
    page("PR 3", "https://www.github.com/x/pull/3", in: w1)
    let mail = page("Mail", "https://mail.google.com", in: w1)
    mail.pinned = true
    page("New", BrowserTab.newPageURL.absoluteString, in: w2)
    let sub = Fixture.tab("https://github.com/x/pull/1/files", title: "Files", in: w1, parent: a)

    let s = scope()
    XCTAssertEqual(s.workspaces.map(\.workspace), [w1, w2], "private workspaces and the agents' own store aren't setup's")
    XCTAssertEqual(s.pages.map(\.page.title), ["Mail", "PR 1", "PR 2", "PR 3"],
                   "top-level Main pages as the sidebar shows them (locked first); New Pages and subpages aren't")
    XCTAssertFalse(s.pages.contains { $0.page === sub })
    XCTAssertEqual(s.groups.count, 1)
    XCTAssertEqual(s.groups[0].host, "github.com")
    XCTAssertEqual(s.groups[0].pages.count, 3, "www. is the same site; a locked page isn't in a group")
    XCTAssertTrue(s.knownHosts.contains("mail.google.com"))
    XCTAssertFalse(s.knownHosts.contains("bank.example"), "a private workspace's sites aren't known to setup")
    XCTAssertTrue(s.bookmarks.isEmpty && s.bookmarkFolders.isEmpty)

    // Bookmarks: every shelf but Unsorted, depth first, http(s) without a sign-in; their sites are the person's.
    library.saveToUnsorted(url: URL(string: "https://later.example/read")!, title: "Read later")
    let work = Fixture.shelf("Work", [("Sprint board", "https://linear.app/acme/board"), ("  ", "https://notion.so/acme/Plan-123?pvs=4"),
                                      ("Bad", "javascript:alert(1)"), ("Login", "https://user:pw@intranet.example/")], in: library)
    Fixture.shelf("Design https://figma.com/files/team/123", [("Specs https://figma.com/file/abc?node=1", "https://figma.com/file/abc")],
                  parent: work.id, in: library)
    Fixture.shelf("Mail", [("Inbox", "https://mail.google.com")], source: nil, in: library)
    let b = scope()
    XCTAssertEqual(b.bookmarkFolders.map(\.id), ["bf1", "bf2", "bf3"])
    XCTAssertEqual(b.bookmarkFolders.map(\.pathText), ["Work", "Work › Design figma.com", "Mail"], "an address in a name: its site")
    XCTAssertEqual(b.bookmarks.map(\.id), ["b1", "b2", "b3", "b4"])
    XCTAssertEqual(b.bookmarks.map(\.title), ["Sprint board", "notion.so", "Specs figma.com", "Inbox"],
                   "a blank title is its site; Unsorted, javascript: and a sign-in in the address aren't read")
    XCTAssertEqual(b.bookmarkFolder("bf1")?.total, 3)
    XCTAssertEqual(b.bookmark("b4")?.openAs, id(mail, in: b), "open already, and where")
    XCTAssertTrue(b.knownHosts.isSuperset(of: ["linear.app", "notion.so", "figma.com"]))
    XCTAssertEqual(b.bookmarksOnShelves, 4)
    XCTAssertEqual(SetupScope.readableBookmarkCount(library), 4)
    XCTAssertTrue(SetupScope(library: library, readsBookmarks: false).bookmarks.isEmpty)
  }

  // MARK: Bookmarks in a plan

  func testABookmarkIsCopiedOnceNeverWhenOpenAndAtMost200ASetup() {
    page("Inbox", "https://mail.google.com/mail", in: w1)
    let reading = Fixture.shelf("Reading", [("Essay", "https://essays.example/1"), ("Essay again", "https://essays.example/1/"),
                                            ("Inbox", "https://mail.google.com/mail"), ("Notes", "https://notes.example/a")], in: library)
    let s = scope()
    // Refused: one placed twice, an id the setup never read.
    let twice = problems(#"{"workspaces": [{"ws": "w1", "items": ["b1"]}, {"ws": "w2", "items": ["b1"]}]}"#, s)
    XCTAssertTrue(twice.contains("b1 is placed twice"), twice)
    XCTAssertTrue(problems(#"{"workspaces": [{"ws": "w1", "items": ["b77"]}]}"#, s).contains("b77 isn't a bookmark of this setup"))
    XCTAssertTrue(problems(#"{"workspaces": [{"ws": "w1", "items": [{"folder": "bf9"}]}]}"#, s).contains("bf9 isn't a shelf"))

    // A folder's bookmarks: b4 named on its own wins; b2 is b1's address, b3 is open: left out with a note.
    guard let copied = change(#"{"workspaces": [{"ws": "w2", "items": ["bf1", "b4"]}]}"#, s) else { return }
    let copies = copied.workspaces[0].pages
    XCTAssertEqual(copies.map { $0.url?.absoluteString }, ["https://essays.example/1", "https://notes.example/a"])
    XCTAssertEqual(copied.made.map(\.ref), ["b1", "b4"])
    XCTAssertTrue(copies.allSatisfy { $0.workspace == nil }, "made on Apply, not before")
    XCTAssertTrue(copied.notes.contains("b2 has the address of another bookmark in the plan: added once."), "\(copied.notes)")
    XCTAssertTrue(copied.notes.contains("b3 is open already: left out."), "\(copied.notes)")
    XCTAssertEqual([copied.newPages, copied.movedPages], [2, 0], "counted apart from moves")
    XCTAssertTrue(copied.headline.contains("2 pages from your bookmarks"), copied.headline)

    // A folder from a bookmark folder too small for one: its pages, loose.
    guard let small = change(#"{"workspaces": [{"ws": "w2", "items": [{"folder": "bf1"}]}]}"#, s) else { return }
    XCTAssertTrue(small.notes.contains { $0.hasPrefix("Folder Reading had 2 pages") }, "\(small.notes)")
    XCTAssertEqual(small.workspaces[0].entries.count, 2)

    // Over 200 copies, a bookmark favorite counted too: refused, after the folder's are known.
    let big = Fixture.shelf("Big", (0..<200).map { ("Page \($0)", "https://big.example/\($0)") }, in: library)
    let s2 = scope()
    let bigID = s2.bookmarkFolders.first { $0.item.id == big.id }!.id
    let notes = s2.bookmarks.first { $0.host == "notes.example" }!.id
    XCTAssertNotNil(change(#"{"workspaces": [{"ws": "w2", "items": ["\#(bigID)"]}]}"#, s2), "200 is allowed")
    let over = problems(#"{"workspaces": [{"ws": "w2", "items": ["\#(bigID)"]}], "applets": [{"set": "s1", "items": ["\#(notes)"]}]}"#, s2)
    XCTAssertTrue(over.contains("adds 201 bookmarks"), over)
    _ = reading
  }

  func testACopyTakesItsWorkspacesProfileAndIsCheckedAgainstShelvesBeforeApply() throws {
    let work = BrowserProfile(name: "Work", color: .blue)
    library.addProfile(work)
    w2.profileID = work.id
    let jira = page("JIRA-1", "https://corp.atlassian.net/browse/JIRA-1", in: w2)
    let shelf = Fixture.shelf("Reading", [("Essay", "https://essays.example/1"), ("Notes", "https://notes.example/a")], in: library)
    let s = scope()
    // A bookmark listed first doesn't decide a new workspace's profile: its open page does; with none, the plan's profile.
    guard let mixed = change(#"""
      {"workspaces": [{"new": "n1", "title": "Mixed", "items": ["b1", "\#(id(jira, in: s))"]},
                      {"new": "n2", "title": "Only bookmarks", "profile": "Work", "items": ["b2"]}]}
      """#, s) else { return }
    guard case .new(_, let n1)? = mixed.workspaces.first(where: { $0.key == "n1" })?.target,
          case .new(_, let n2)? = mixed.workspaces.first(where: { $0.key == "n2" })?.target else { return XCTFail("two new workspaces") }
    XCTAssertEqual(n1, work.id, "the open page's profile, though a copy comes first")
    XCTAssertEqual(n2, work.id, "no open page: the structure's profile")

    // Checked again before Apply: the same bookmarks give the same fingerprint (new tabs aside); an edit on the same site
    // changes it, and a bookmark gone from Shelves is left out with a note.
    let plan = SetupPlan.parse(#"{"workspaces": [{"ws": "w1", "items": ["b1", "b2"]}]}"#)!
    guard case .success(let first) = SetupPlanCheck.check(plan, scope: s, library: library),
          case .success(let again) = SetupPlanCheck.check(plan, scope: s, library: library) else { return XCTFail("refused") }
    XCTAssertEqual(first.fingerprint, again.fingerprint)
    var edited = try XCTUnwrap(library.shelfChildren(of: shelf.id).first)
    edited.url = URL(string: "https://essays.example/2")!
    library.addShelfItems([edited])
    guard case .success(let moved) = SetupPlanCheck.check(plan, scope: s, library: library) else { return XCTFail("refused") }
    XCTAssertNotEqual(moved.fingerprint, first.fingerprint, "the same site, another page: the preview shows it again")
    XCTAssertEqual(moved.made.first?.tab.url?.absoluteString, "https://essays.example/2", "copied as it is now")
    _ = library.removeShelfItems([edited.id])
    guard case .success(let gone) = SetupPlanCheck.check(plan, scope: s, library: library) else { return XCTFail("refused") }
    XCTAssertEqual(gone.made.map(\.ref), ["b2"])
    XCTAssertTrue(gone.notes.contains("b1 is no longer on Shelves: left out."), "\(gone.notes)")
  }

  func testApplyCopiesBookmarksUnloadedAndPutItBackTakesAwayOnlyUntouchedOnes() throws {
    let standup = page("Standup", "https://docs.example/standup", in: w1)
    library.currentWorkspace = w1
    w1.primaryTab = standup
    Fixture.shelf("Travel", (1...4).map { ("Trip \($0)", "https://trip.example/\($0)") }
                  + [("Board", "https://linear.app/board"), ("Cal", "https://cal.example/")], in: library)
    Fixture.shelf("Reading", [("Essay", "https://essays.example/1")], in: library)
    let shelvesBefore = library.shelfItems
    let s = scope()
    guard let change = change(#"""
      {"workspaces": [{"ws": "w1", "locked": ["b5"], "items": [{"folder": "bf1", "title": "Lisbon"}, "b6"]},
                      {"new": "n1", "title": "Reading", "items": ["b7"]}]}
      """#, s) else { return }
    let preview = SetupPreview(change, scope: s)
    XCTAssertEqual(preview.after.first { $0.id == "w1" }?.fromBookmarks, 6)
    XCTAssertEqual(preview.after.first { $0.id == "w1" }?.folders.first?.badge, .new, "a folder from a bookmark folder is New")
    XCTAssertEqual(preview.after.first { $0.id == "n1" }?.badge, .new)

    let record = actions.applySetup(change, scope: s)
    let copies = change.made.map(\.tab)
    XCTAssertEqual(copies.count, 7)
    XCTAssertEqual(shown(w1), ["🔒Board", "[Lisbon]", "Trip 1", "Trip 2", "Trip 3", "Trip 4", "Cal", "Standup"])
    let reading = try XCTUnwrap(library.workspaces.first { $0.title == "Reading" })
    XCTAssertEqual(shown(reading), ["Essay"])
    XCTAssertTrue(copies.allSatisfy { $0.lastAccessed == nil && !effects.activated.contains($0) }, "unloaded: none shown")
    XCTAssertTrue(w1.primaryTab === standup, "the page shown stays")
    XCTAssertFalse(reading.primaryTab.map { copies.contains($0) } ?? false, "a workspace of copies shows none of them")
    XCTAssertEqual(library.shelfItems, shelvesBefore, "Shelves as they were")
    XCTAssertEqual(record.madePages?.count, 7)
    XCTAssertEqual(record.movedPages, 0)

    // One opened at once (as clicking it does), one renamed: theirs. The rest go, and so do the folder and workspace left empty.
    actions.setPrimary(copies[1], in: w1)
    copies[2].overriddenTitle = "My trip"
    actions.undoSetup(record)
    XCTAssertEqual(Set(w1.tabs.filter { copies.contains($0) }), [copies[1], copies[2]], "opened or renamed since: kept")
    XCTAssertTrue(w1.tabs.contains(standup))
    XCTAssertFalse(library.workspaces.contains(reading), "setup's workspace, left empty, goes")
    XCTAssertEqual(library.shelfItems, shelvesBefore)

    // An older record (no copies in it) still reads.
    let old = try JSONDecoder().decode(SetupRecord.self, from: JSONEncoder().encode(SetupRecord(date: Date())))
    XCTAssertNil(old.madePages)
  }

  // MARK: Checking the plan

  func testAPlanThatPlacesAPageTwiceOrNamesWhatIsntThereIsRefused() {
    let a = page("a", "https://a.com", in: w1)
    let s = scope()
    let p = id(a, in: s)
    let twice = problems(#"{"workspaces": [{"ws": "w1", "items": ["\#(p)"]}, {"ws": "w2", "items": ["\#(p)"]}]}"#, s)
    XCTAssertTrue(twice.contains("placed twice"), twice)
    let unknown = problems(#"{"workspaces": [{"ws": "w9", "items": ["p77"]}]}"#, s)
    XCTAssertTrue(unknown.contains("w9 isn't a workspace"), unknown)
    XCTAssertTrue(problems(#"{"workspaces": []}"#, s).contains("changes nothing"))
  }

  func testAPageNamedOnItsOwnLeavesItsGroup() {
    let pages = (1...4).map { page("Doc \($0)", "https://docs.example/d/\($0)", in: w1) }
    let s = scope()
    let g = s.groups[0].id
    guard let change = change(#"""
      {"workspaces": [{"ws": "w1", "items": ["\#(g)"]},
                      {"new": "n1", "title": "Reading", "icon": "📚", "items": ["\#(id(pages[2], in: s))"]}]}
      """#, s) else { return }
    XCTAssertEqual(change.workspaces.first { $0.key == "n1" }?.pages, [pages[2]])
    XCTAssertEqual(change.workspaces.first { $0.key == "w1" }?.pages, [pages[0], pages[1], pages[3]])
  }

  func testPagesNeverMoveToAnotherProfile() {
    let work = UUID()
    w2.profileID = work
    let a = page("a", "https://a.com", in: w1)
    let s = scope()
    let text = problems(#"{"workspaces": [{"ws": "w2", "items": ["\#(id(a, in: s))"]}]}"#, s)
    XCTAssertTrue(text.contains("another profile"), text)
  }

  func testOnlyThePersonsOwnSitesBecomeFavoritesOrRules() {
    page("a", "https://linear.app/team", in: w1)
    let s = scope()
    let injected = problems(#"{"workspaces": [], "applets": [{"set": "s1", "items": ["host:evil.example"]}]}"#, s)
    XCTAssertTrue(injected.contains("isn't one of the person's sites"), injected)
    let rule = problems(#"{"workspaces": [], "rules": [{"contains": "evil.example", "to": "w1"}]}"#, s)
    XCTAssertTrue(rule.contains("isn't for one of the person's sites"), rule)
    XCTAssertNotNil(change(#"{"workspaces": [], "rules": [{"contains": "linear.app", "to": "w1"}]}"#, s))
  }

  /// A plan's favorites fit "Favorite rows": six by default, nine with three rows; the digest says how many places.
  func testAPlansFavoritesFitTheFavoriteRows() {
    for n in 0..<9 { page("p\(n)", "https://p\(n).example/", in: w1) }
    func plan(_ s: SetupScope) -> String {
      let items = s.pages.prefix(9).map { "\"\($0.id)\"" }.joined(separator: ",")
      return #"{"workspaces": [], "applets": [{"set": "s1", "items": [\#(items)]}]}"#
    }
    let six = scope()
    XCTAssertTrue(problems(plan(six), six).contains("s1 can hold 6 favorites; the plan gives it 9."))
    actions.preferences.favoriteRows = 3
    let nine = scope()
    XCTAssertEqual(change(plan(nine), nine)?.favorites.first?.items.count, 9)
    XCTAssertTrue(SetupDigest.extras(nine).contains("Favorites (applets, 9 places a set):"))
    // A set kept past its rows (eight, back to two rows) keeps what the plan keeps, with no new one: the plan that adds a
    // ninth is refused, not applied without it.
    let eight = nine.pages.prefix(8).map(\.page)
    for page in eight { XCTAssertTrue(actions.makeFavorite(page)) }
    actions.preferences.favoriteRows = 2
    let past = scope()
    let keeps = past.favorites.prefix(7).map { "\"\($0.id)\"" }.joined(separator: ",")
    let adding = #"{"workspaces": [], "applets": [{"set": "s1", "items": [\#(keeps), "\#(past.pages[0].id)"], "why": "Tidier"}]}"#
    XCTAssertTrue(problems(adding, past).contains("s1 can hold 7 favorites; the plan gives it 8."), problems(adding, past))
    let keeping = #"{"workspaces": [], "applets": [{"set": "s1", "items": [\#(keeps)], "why": "Tidier"}]}"#
    XCTAssertEqual(change(keeping, past)?.favorites.first?.items.count, 7)
  }

  func testOnlyAWorkspaceLeftEmptyIsArchived() {
    let a = page("a", "https://a.com", in: w2)
    page("b", "https://b.com", in: w2)
    let s = scope()
    // Not refused (planners do it): the workspace stays, and the planner is told why.
    guard let change = change(#"{"workspaces": [{"ws": "w1", "items": ["\#(id(a, in: s))"]}], "archive": ["w2"]}"#, s) else { return }
    XCTAssertTrue(change.archive.isEmpty)
    XCTAssertTrue(change.notes.contains { $0.contains("still has 1 pages after the plan: not archived") }, "\(change.notes)")
  }

  func testThePlansCommonestSlipsAreMendedNotRefused() {
    let mail = page("Inbox", "https://mail.google.com/mail", in: w1)
    let pr = page("PR 1", "https://github.com/x/pull/1", in: w1)
    let folder = PageFolder(name: "Reading")
    w1.insertFolder(folder)
    for n in 1...4 { page("Essay \(n)", "https://essays.example/\(n)", in: w1).setMembership(FolderMembership(folderID: folder.id)) }
    let s = scope()
    let fid = s.folders[0].id
    // A pinned page listed again in items; an existing folder's id as a plain item; a bare site and an address as favorites;
    // six rules.
    let plan = """
      {"workspaces": [{"ws": "w1", "title": "Work", "locked": ["\(id(mail, in: s))"], "items": ["\(id(mail, in: s))", "\(fid)", "\(id(pr, in: s))"]}],
       "applets": [{"set": "\(s.favoriteSets.first?.id ?? "s1")", "items": ["github.com", "https://mail.google.com/mail/u/0"]}],
       "rules": [\((1...6).map { _ in #"{"contains": "github.com", "to": "w1"}"# }.joined(separator: ","))]}
      """
    guard let change = change(plan, s) else { return }
    let work = change.workspaces[0]
    XCTAssertEqual(work.pinned, [mail], "locked, and not placed twice")
    XCTAssertEqual(work.entries.count, 2, "the folder and the PR")
    if case .folder(let f) = work.entries[0] { XCTAssertTrue(f.existing === folder) } else { XCTFail("the folder by its id") }
    XCTAssertEqual(change.favorites.first?.items.count, 2, "both sites as applets")
    XCTAssertLessThanOrEqual(change.rules.count, 5)
    XCTAssertTrue(change.notes.contains("Only the first 5 link rules were kept."), "\(change.notes)")
  }

  func testFavoritesInUseStayAndReplacingOnesSaysWhy() {
    let gmail = BrowserTab(url: URL(string: "https://mail.google.com")!, title: "Gmail")
    library.insertFavorite(gmail, in: .shared)
    gmail.lastAccessed = Date().addingTimeInterval(-3600)
    page("Linear", "https://linear.app", in: w1)
    let s = scope()
    let inUse = problems(#"{"workspaces": [], "applets": [{"set": "s1", "items": ["host:linear.app"], "why": "Linear daily"}]}"#, s)
    XCTAssertTrue(inUse.contains("opened this week"), inUse)
    gmail.lastAccessed = Date().addingTimeInterval(-30 * 24 * 3600)
    let noWhy = problems(#"{"workspaces": [], "applets": [{"set": "s1", "items": ["host:linear.app"]}]}"#, s)
    XCTAssertTrue(noWhy.contains("say why"), noWhy)
    XCTAssertNotNil(change(#"{"workspaces": [], "applets": [{"set": "s1", "items": ["a1", "host:linear.app"]}]}"#, s),
                    "filling an empty place needs no reason")
  }

  func testATooSmallFolderOrDividerIsMendedAndTheNamesThePersonGaveStay() {
    let pages = (1...3).map { page("p\($0)", "https://\($0).example", in: w1) }
    pages[0].overriddenTitle = "Mine"
    let s = scope()
    let ids = pages.map { id($0, in: s) }
    guard let change = change(#"""
      {"workspaces": [{"ws": "w1", "title": "Work", "items": [{"folder": "Trip", "pages": ["\#(ids[0])", "\#(ids[1])", "\#(ids[2])"]}]}],
       "titles": {"\#(ids[0])": "Renamed", "\#(ids[1])": "Flights"}}
      """#, s) else { return }
    XCTAssertTrue(change.notes.contains { $0.contains("Folder Trip had 3 pages") }, "\(change.notes)")
    XCTAssertEqual(change.titles.map(\.title), ["Flights"], "a page the person named keeps its name")
  }

  // MARK: Applying and undoing

  func testApplyMakesTheWholeLayoutAndOneUndoPutsEverythingBack() throws {
    let standup = page("Standup", "https://docs.google.com/standup", in: w1)
    let prs = (1...4).map { page("PR \($0)", "https://github.com/x/pull/\($0)", in: w1) }
    let recipe = page("Pasta", "https://recipes.example/pasta", in: w2)
    let soup = page("Soup", "https://recipes.example/soup", in: w2)
    let stew = page("Stew", "https://recipes.example/stew", in: w2)
    let s = scope()
    let ids = { (p: BrowserTab) in self.id(p, in: s) }
    let g = s.groups.first { $0.host == "github.com" }!.id
    let plan = #"""
      {"workspaces": [
        {"ws": "w1", "title": "Work", "icon": "💼", "locked": ["\#(ids(standup))"],
         "items": [{"folder": "Reviews", "icon": "🔍", "pages": ["\#(g)"]}]},
        {"new": "n1", "title": "Recipes", "icon": "🍳", "items": ["\#(ids(soup))", "\#(ids(recipe))", "\#(ids(stew))"]}],
       "order": ["n1", "w1"],
       "rules": [{"contains": "recipes.example", "to": "n1"}],
       "archive": ["w2"]}
      """#
    guard let change = change(plan, s) else { return }
    XCTAssertEqual(change.newWorkspaces, 1)
    XCTAssertEqual(change.movedPages, 3)
    XCTAssertEqual(change.folders, 1)

    let before = library.workspaces
    let record = actions.applySetup(change, scope: s)
    actions.registerSetupUndo(record)
    let recipes = try XCTUnwrap(library.workspaces.first { $0.title == "Recipes" })
    XCTAssertEqual(library.workspaces, [recipes, w1], "the plan's order; Chrome window 2, left empty, archived")
    XCTAssertTrue(library.archivedWorkspaces.contains(w2))
    XCTAssertEqual(w1.title, "Work")
    XCTAssertEqual(w1.icon, "💼")
    XCTAssertEqual(shown(w1), ["🔒Standup", "[Reviews]"] + prs.map(\.titleForTabRow))
    XCTAssertEqual(shown(recipes), ["Soup", "Pasta", "Stew"])
    XCTAssertEqual(library.linkRules.map(\.workspaceID), [recipes.id])
    XCTAssertEqual(record.movedPages, 3)
    XCTAssertEqual(effects.undoStack.map(\.title), ["Setup"], "one Undo, no other")
    XCTAssertTrue(effects.toasts.isEmpty, "no step shows a toast of its own")

    effects.performUndo()
    XCTAssertEqual(library.workspaces, before)
    XCTAssertEqual(w1.title, "Chrome window 1")
    XCTAssertNil(w1.icon)
    XCTAssertEqual(shown(w1), ["Standup"] + prs.map(\.titleForTabRow))
    XCTAssertEqual(shown(w2), ["Pasta", "Soup", "Stew"])
    XCTAssertTrue(w1.folders.isEmpty, "setup's folder, left empty, goes")
    XCTAssertTrue(library.linkRules.isEmpty)
    XCTAssertFalse(library.workspaces.contains(recipes))
  }

  /// A workspace setup archives takes what's open over its New Page (an extension's can have a Peek) with it, as one
  /// archived by hand does: a moved page keeps its own.
  func testAWorkspaceSetupArchivesClosesWhatIsOverItsPages() {
    let app = UndoStackEffects()
    actions = BrowserActions(library: library, preferences: Preferences(defaults: UserDefaults(suiteName: TestDefaults.name("setup-"))!),
                             effects: app)
    page("a", "https://a.example", in: w1)
    let moved = page("b", "https://b.example", in: w2)
    page("New", BrowserTab.newPageURL.absoluteString, in: w2)
    let s = scope()
    guard let change = change(#"{"workspaces": [{"ws": "w1", "items": ["\#(id(moved, in: s))"]}], "archive": ["w2"]}"#, s) else { return }
    _ = actions.applySetup(change, scope: s)
    XCTAssertTrue(library.archivedWorkspaces.contains(w2))
    XCTAssertTrue(moved.workspace === w1)
    XCTAssertEqual(app.pageCalls, ["peek, comes back: true", "unload", "pop-ups"], "its New Page's only")
  }

  func testUndoLeavesWhatThePersonChangedSince() throws {
    let a = page("a", "https://a.example", in: w1)
    let b = page("b", "https://b.example", in: w1)
    let s = scope()
    guard let change = change(#"{"workspaces": [{"ws": "w2", "title": "Two", "items": ["\#(id(a, in: s))", "\#(id(b, in: s))"]}]}"#, s) else { return }
    let record = actions.applySetup(change, scope: s)
    XCTAssertEqual(w2.tabs, [a, b])
    // The person moves b back themselves, and renames the workspace.
    actions.moveTab(b, to: w1, canUndo: false)
    w2.title = "Mine"
    actions.undoSetup(record)
    XCTAssertEqual(w1.tabs, [a, b], "a goes back above b, where it was")
    XCTAssertEqual(w2.title, "Mine", "a name the person gave since stays")
  }

  func testFavoritesComeFromPagesAndSitesAndAReplacedOneGoesBackAsAPage() throws {
    let old = BrowserTab(url: URL(string: "https://old.example")!, title: "Old")
    library.insertFavorite(old, in: .shared)
    let linear = page("Linear", "https://linear.app", in: w1)
    page("Cal", "https://calendar.google.com/x", in: w1)
    let s = scope()
    guard let change = change(#"""
      {"workspaces": [], "applets": [{"set": "s1", "items": ["\#(id(linear, in: s))", "host:calendar.google.com"], "why": "Daily tools"}]}
      """#, s) else { return }
    let record = actions.applySetup(change, scope: s)
    XCTAssertEqual(library.favorites(in: .shared).map(\.titleForTabRow), ["Linear", "calendar.google.com"])
    XCTAssertTrue(w1.tabs.contains(old), "the applet it replaced is a page again, never closed")
    XCTAssertFalse(old.isFavorite)

    actions.undoSetup(record)
    XCTAssertEqual(library.favorites(in: .shared), [old])
    XCTAssertTrue(w1.tabs.contains(linear))
    XCTAssertFalse(w1.tabs.contains(old))
  }

  // MARK: The digest

  func testTheDigestListsEveryPageAndFoldsTheBiggestSitesOnlyPastItsBudget() {
    let folder = PageFolder(name: "Trip")
    w1.insertFolder(folder)
    let flight = page("Flights to Lisbon", "https://air.example/book?card=1234", in: w1)
    flight.setMembership(FolderMembership(folderID: folder.id))
    (1...12).forEach { page("PR \($0)", "https://github.com/x/pull/\($0)", in: w1) }
    (1...3).forEach { page("Doc \($0)", "https://docs.example/d/\($0)", in: w2) }
    let s = scope()
    let full = SetupDigest.make(s)
    XCTAssertTrue(full.collapsed.isEmpty)
    XCTAssertTrue(full.text.contains("[f1 folder \"Trip\" · 1 pages]"), full.text)
    XCTAssertTrue(full.text.contains("air.example/book"), "host and path")
    XCTAssertFalse(full.text.contains("card=1234"), "never the query")
    XCTAssertTrue(full.text.contains("PR 12"), "every page is listed")

    let small = SetupDigest.make(s, budget: full.text.count - 100)
    XCTAssertEqual(small.collapsed, [s.groups.first { $0.host == "github.com" }!.id], "the biggest group folds first, and only as many as needed")
    XCTAssertFalse(small.text.contains("PR 12"))
    XCTAssertTrue(small.text.contains("github.com ×12"), small.text)
    XCTAssertTrue(SetupDigest.pages(of: small.collapsed, in: s).contains("PR 12"), "Dew Agent can open a folded group")
  }

  // MARK: More of applying

  func testAFolderComesAlongToAnotherWorkspaceAndGoesBack() throws {
    let folder = PageFolder(name: "Trip", icon: "✈️")
    w1.insertFolder(folder)
    let pages = (1...2).map { page("t\($0)", "https://trip.example/\($0)", in: w1) }
    for p in pages { p.setMembership(FolderMembership(folderID: folder.id)) }
    page("w2 page", "https://other.example", in: w2)
    let s = scope()
    guard let change = change(#"{"workspaces": [{"ws": "w2", "items": [{"folder": "f1", "title": "Lisbon"}]}]}"#, s) else { return }
    let record = actions.applySetup(change, scope: s)
    XCTAssertTrue(w2.folders.contains(folder))
    XCTAssertFalse(w1.folders.contains(folder))
    XCTAssertEqual(shown(w2), ["[Lisbon]", "t1", "t2", "w2 page"])
    actions.undoSetup(record)
    XCTAssertTrue(w1.folders.contains(folder))
    XCTAssertEqual(shown(w1), ["[Trip]", "t1", "t2"])
    XCTAssertEqual(shown(w2), ["w2 page"])
  }

  func testAFolderNamedLikeOneThereIsKeepsItsDividers() throws {
    let folder = PageFolder(name: "Research")
    w1.insertFolder(folder)
    let divider = PageDivider(name: "Papers")
    folder.insertDivider(divider, at: 0)
    let papers = (1...3).map { page("paper \($0)", "https://papers.example/\($0)", in: w1) }
    for p in papers { p.setMembership(FolderMembership(folderID: folder.id, dividerID: divider.id)) }
    let extra = page("notes", "https://notes.example", in: w1)
    let s = scope()
    guard let change = change(#"{"workspaces": [{"ws": "w1", "title": "Study", "items": [{"folder": "research", "pages": ["\#(id(extra, in: s))"]}]}]}"#, s) else { return }
    actions.applySetup(change, scope: s)
    XCTAssertEqual(w1.folders, [folder], "the folder there is, not a new one")
    XCTAssertTrue(papers.allSatisfy { $0.dividerID == divider.id }, "pages under its divider stay there")
    XCTAssertEqual(extra.folderID, folder.id)
  }

  func testCheckedAgainBeforeApplyingAPageClosedMeanwhileIsLeftOut() throws {
    let a = page("a", "https://a.example", in: w1)
    let b = page("b", "https://b.example", in: w1)
    let s = scope()
    let plan = SetupPlan.parse(#"{"workspaces": [{"ws": "w2", "title": "Two", "items": ["\#(id(a, in: s))", "\#(id(b, in: s))"]}]}"#)!
    w1.removeFromTabs(a)
    guard case .success(let change) = SetupPlanCheck.check(plan, scope: s, library: library) else { return XCTFail("refused") }
    XCTAssertEqual(change.workspaces.first?.pages, [b])
  }

  func testAnImportSaysWhereEachWorkspaceCameFrom() {
    XCTAssertEqual(ImportSourcesStore.label(for: "Chrome window 1", browser: "Chrome"), "Chrome window 1")
    XCTAssertEqual(ImportSourcesStore.label(for: "Design", browser: "Arc"), "Arc: Design")
    XCTAssertEqual(ImportSourcesStore.label(for: "Favorites", browser: "Chrome"), "Chrome favorites")
    let store = ImportSourcesStore(userDataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("sources-\(UUID())"))
    let id = UUID()
    store.add([id: "Chrome window 1"])
    store.add([id: "Chrome window 9", UUID(): "Arc: Design"])
    XCTAssertEqual(store.load()[id], "Chrome window 1", "a later import of the same workspace keeps the first source")
    XCTAssertEqual(store.load().count, 2)
    let spaces = ImportSpacesStore(userDataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("spaces-\(UUID())"))
    let old = UUID(), new = UUID(), side = UUID()
    spaces.add([old: "dia:Default/work", side: "dia:Default/side"])
    spaces.add([new: "dia:Default/work"])
    XCTAssertEqual(spaces.load(), [new: "dia:Default/work", side: "dia:Default/side"], "a space's new workspace takes over from its old one")
    XCTAssertEqual(SetupScope(library: library, sources: [w1.id: "Chrome window 1"]).workspace("w1")?.source, "Chrome window 1")
  }

  func testUndoNeverLosesAFavoritePageWhoseWorkspaceIsGone() {
    let linear = page("Linear", "https://linear.app/team", in: w2)
    page("Other", "https://other.example", in: w2)
    let s = scope()
    let plan = #"{"workspaces": [], "applets": [{"set": "\#(s.favoriteSets[0].id)", "items": ["\#(id(linear, in: s))"], "why": "Daily"}]}"#
    guard let change = change(plan, s) else { return }
    let record = actions.applySetup(change, scope: s)
    XCTAssertTrue(linear.isFavorite)
    library.removeFromWorkspaces(w2)
    actions.undoSetup(record)
    XCTAssertFalse(linear.isFavorite, "back to a page")
    XCTAssertTrue(linear.workspace === w1, "in a workspace that shows its set, as its own is gone")
  }

  func testUndoPutsBackOnlySetupsWorkspacesOrderAndNotOnceThePersonReordered() throws {
    page("a", "https://a.example", in: w1)
    page("b", "https://b.example", in: w2)
    let secret = Fixture.workspace("Secret", in: library)
    secret.isPrivate = true
    library.insertIntoWorkspaces(secret, at: 1)
    let s = scope()
    guard let change = change(#"{"workspaces": [{"ws": "w2", "title": "Second"}], "order": ["w2", "w1"]}"#, s) else { return }
    var record = actions.applySetup(change, scope: s)
    XCTAssertEqual(record.order, [w1.id, w2.id], "only setup's workspaces")
    XCTAssertEqual(library.workspaces, [w2, secret, w1], "the private one keeps its place")
    actions.undoSetup(record)
    XCTAssertEqual(library.workspaces, [w1, secret, w2])

    // Reordered by the person after setup: their order stays.
    record = actions.applySetup(change, scope: s)
    library.insertIntoWorkspaces(w1, at: 0)
    actions.undoSetup(record)
    XCTAssertEqual(library.workspaces.first, w1)
    XCTAssertEqual(library.workspaces.filter { !$0.isPrivate }, [w1, w2], "theirs, not setup's 'before'")
  }

  func testUndoKeepsFavoritesUsedAndRulesEditedSince() {
    let linear = page("Linear", "https://linear.app/team", in: w1)
    page("Figma", "https://figma.com/file", in: w1)
    let s = scope()
    let plan = """
      {"workspaces": [], "applets": [{"set": "\(s.favoriteSets[0].id)", "items": ["\(id(linear, in: s))", "host:figma.com"], "why": "Daily"}],
       "rules": [{"contains": "linear.app", "to": "w1"}, {"contains": "figma.com", "to": "w1"}]}
      """
    guard let change = change(plan, s) else { return }
    let record = actions.applySetup(change, scope: s)
    let figma = library.favorites(in: .shared).first { $0.url?.host == "figma.com" }
    figma?.lastAccessed = Date().addingTimeInterval(60)
    var edited = library.linkRules.first { $0.text == "linear.app" }!
    edited.text = "linear.app/team"
    library.updateLinkRule(edited)
    actions.undoSetup(record)
    XCTAssertTrue(figma?.isFavorite == true, "an applet setup made, opened since, stays")
    XCTAssertFalse(linear.isFavorite, "one not opened since goes back to a page")
    XCTAssertTrue(library.linkRules.contains { $0.text == "linear.app/team" }, "a rule edited since stays")
    XCTAssertFalse(library.linkRules.contains { $0.text == "figma.com" }, "an untouched one goes")
  }

  func testALinkRuleNamesAPersonsSiteNeverASuffixOrASharedPlatform() {
    let hosts: Set<String> = ["acme.linear.app", "mail.google.com", "sam.github.io", "shop.example.co.uk"]
    XCTAssertTrue(SetupPlanCheck.isKnownSite("acme.linear.app", in: hosts))
    XCTAssertTrue(SetupPlanCheck.isKnownSite("linear.app", in: hosts), "a known host's registrable domain")
    XCTAssertTrue(SetupPlanCheck.isKnownSite("mail.google.com", in: hosts), "a host they have")
    XCTAssertFalse(SetupPlanCheck.isKnownSite("google.com", in: hosts), "shared by many products")
    XCTAssertFalse(SetupPlanCheck.isKnownSite("github.io", in: hosts), "a public suffix")
    XCTAssertFalse(SetupPlanCheck.isKnownSite("co.uk", in: hosts))
    XCTAssertTrue(SetupPlanCheck.isKnownSite("example.co.uk", in: hosts))
    XCTAssertFalse(SetupPlanCheck.isKnownSite("evil.example", in: hosts))
  }

  func testAFolderNamedLikeOneTheWorkspaceHasIsThatOneEvenOutsideSetupsView() {
    let a = page("a", "https://a.example", in: w1)
    let b = page("b", "https://b.example", in: w1)
    let s = scope()
    // Made after setup read the library: not in its scope.
    let trip = PageFolder(name: "Trip")
    w1.insertFolder(trip)
    let plan = #"{"workspaces": [{"ws": "w1", "items": [{"folder": "trip", "pages": ["\#(id(a, in: s))", "\#(id(b, in: s))"]}]}]}"#
    guard let change = change(plan, s) else { return }
    guard case .folder(let folder)? = change.workspaces.first?.entries.first else { return XCTFail("a folder") }
    XCTAssertTrue(folder.existing === trip, "no second Trip")
    XCTAssertEqual(folder.pages, [a, b])
  }

  func testAPlanWithoutAnOrderLeavesTheWorkspacesWhereTheyAreAndTheirFoldersAsTheyWere() {
    let w3 = Fixture.workspace("Tiles", in: library)
    let stray = page("PR 1 · acme/api", "https://github.com/acme/api/pull/1", in: w3)
    let folder = PageFolder(name: "Reviews")
    w2.insertFolder(folder)
    let filed = (0..<4).map { page("PR \($0 + 2)", "https://github.com/acme/api/pull/\($0 + 2)", in: w2) }
    for p in filed { p.setMembership(FolderMembership(folderID: folder.id)) }
    let s = scope()
    // The eval's own-spaces case: a stray named into w2, no order. w2 doesn't jump ahead of w1, and Tiles stays third.
    let plan = #"{"workspaces": [{"ws": "w2", "items": ["\#(id(stray, in: s))"]}]}"#
    guard let change = change(plan, s) else { return }
    XCTAssertTrue(change.order.isEmpty || change.order == ["w1", "w2", "w3"], "\(change.order)")
    _ = actions.applySetup(change, scope: s)
    XCTAssertEqual(library.workspaces.filter(SetupScope.isIn).map(\.title), ["Chrome window 1", "Chrome window 2", "Tiles"])
    XCTAssertTrue(stray.workspace === w2)
    XCTAssertTrue(filed.allSatisfy { $0.folderID == folder.id }, "Reviews keeps the pages the plan didn't name")
  }

  func testTheRecordIsKeptForAWeek() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID())")
    let store = SetupRecordStore(userDataDirectory: dir)
    var record = SetupRecord(date: Date(timeIntervalSince1970: 1_000_000))
    record.made = [UUID()]
    record.rulesReplaced = [LinkRule(text: "x.com", workspaceID: UUID())]
    store.save(record)
    XCTAssertEqual(store.load(now: Date(timeIntervalSince1970: 1_000_000 + 3600)), record)
    XCTAssertNil(store.load(now: Date(timeIntervalSince1970: 1_000_000 + 8 * 24 * 3600)))
    XCTAssertNil(store.load(now: Date(timeIntervalSince1970: 1_000_000 + 3600)), "an expired record is cleared")
  }

  // MARK: Kept across a quit

  /// A plan names things by place (`w1`, `p3`): kept across a quit, it's used again only while a fresh look at the library
  /// names everything the same way (`SetupScope.names`). A page closed or opened before another workspace's pages shifts
  /// their names, so the plan would mean other pages: not the same.
  func testAKeptPlanIsUsedOnlyWhileTheLibraryNamesEverythingTheSameWay() {
    let a = page("A", "https://a.example/", in: w1)
    page("B", "https://b.example/", in: w1)
    page("C", "https://c.example/", in: w2)
    let before = scope().names
    XCTAssertEqual(scope().names, before, "the same library: the same names")
    let c = scope().pages.first { $0.page.title == "C" }?.id
    actions.removeTab(a)
    XCTAssertNotEqual(scope().names, before, "a page closed: not the same")
    XCTAssertNotEqual(scope().pages.first { $0.page.title == "C" }?.id, c, "its neighbors' names moved")
  }
}
