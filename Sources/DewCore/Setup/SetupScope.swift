import Foundation

/// Set up with Dew: after onboarding and an import, an agent lays everything out, and the person confirms once for
/// the full change. The part of the library setup may change, with the short ids a plan names things by
/// (`SetupPlan`), read once when a setup starts.
///
/// In: every open workspace but private (incognito) ones, Dew's own (Junk drawer, Agents, the Playground) and the "+"
/// placeholder; their Main pages (not in the split screen, not New Pages), each with its subpages; their
/// folders; the applet sets they show; the link rules. The planner sees every page in, and the plan can place any of
/// them.
///
/// Ids: `w` a workspace, `f` a folder, `p` a page (a top-level one; its subpages go with it), `g` a site's loose pages in
/// one workspace (3 or more: a short way to name them all, `SetupScope.Group`), `a` an applet, `s` a set of applets. They
/// hold for one setup: `resolve` finds the same objects again when the plan comes back, and a page closed meanwhile is
/// simply gone.
@MainActor
public struct SetupScope {
  public struct WorkspaceEntry {
    public let id: String
    public let workspace: Workspace
    /// Where it came from, when known ("Chrome window 2", "Arc space Design"; `ImportSources`).
    public let source: String?
  }

  public struct FolderEntry {
    public let id: String
    public let folder: PageFolder
    public let workspaceID: String
    /// Its top-level pages, as they show.
    public let pages: [String]
  }

  public struct PageEntry {
    public let id: String
    public let page: BrowserTab
    public let workspaceID: String
    /// The folder it's in (`f…`), if any.
    public let folderID: String?
    /// Its site, as `SetupScope.host(of:)` gives it ("" for a page with none).
    public let host: String
    /// Another page in setup has the same address.
    public let openTwice: Bool
  }

  /// A site's loose pages (not locked, not in a folder) in one workspace: three or more.
  public struct Group {
    public let id: String
    public let workspaceID: String
    public let host: String
    public let pages: [String]
  }

  public struct AppletSet {
    public let id: String
    public let scope: AppletScope
    /// Its profile's name ("Personal" for the shared set).
    public let name: String
    public let applets: [String]
  }

  public struct AppletEntry {
    public let id: String
    public let tab: BrowserTab
    public let setID: String
    public let host: String
  }

  public internal(set) var workspaces: [WorkspaceEntry] = []
  public internal(set) var folders: [FolderEntry] = []
  /// Every page in, workspace by workspace, as they show.
  public internal(set) var pages: [PageEntry] = []
  public internal(set) var groups: [Group] = []
  public internal(set) var appletSets: [AppletSet] = []
  public internal(set) var applets: [AppletEntry] = []
  /// The link rules there are (the plan's rules are new ones; a rule for the same text replaces it).
  public internal(set) var linkRules: [LinkRule] = []
  /// Sites the person has: their pages', applets' and the `extraHosts` given (history, bookmarks). An applet or a rule
  /// setup makes must be one of these, so no address comes from the plan alone (a page title asking for one included).
  public internal(set) var knownHosts: Set<String> = []

  private var workspaceIndex: [String: Int] = [:]
  private var folderIndex: [String: Int] = [:]
  private var pageIndex: [String: Int] = [:]
  private var groupIndex: [String: Int] = [:]
  private var appletIndex: [String: Int] = [:]
  private var setIndex: [String: Int] = [:]

  /// The workspaces setup can see and change.
  public static func isIn(_ workspace: Workspace) -> Bool {
    !workspace.isBuiltIn && !workspace.isPrivate && workspace.archivedTimestamp == nil
  }

  /// The pages of `workspace` setup can place: its Main pages, top-level, not New Pages.
  public static func movablePages(in workspace: Workspace) -> [BrowserTab] {
    FolderLayout.shownOrder(of: workspace, hidden: false).filter { $0.parent == nil && !$0.isNewPage && FolderLayout.isMain($0) }
  }

  /// `sources`: where workspaces came from, by id (`ImportSources`); `extraHosts`: sites from the person's history and
  /// bookmarks, already as `host(of:)` gives them.
  public init(library: BrowserLibrary, sources: [UUID: String] = [:], extraHosts: Set<String> = []) {
    let inWorkspaces = library.workspaces.filter(Self.isIn)
    var addresses: [String: Int] = [:]
    for ws in inWorkspaces {
      for page in Self.movablePages(in: ws) { addresses[Self.addressKey(page.url), default: 0] += 1 }
    }
    var n = (w: 0, f: 0, p: 0, g: 0)
    for ws in inWorkspaces {
      n.w += 1
      let wid = "w\(n.w)"
      workspaceIndex[wid] = workspaces.count
      workspaces.append(WorkspaceEntry(id: wid, workspace: ws, source: sources[ws.id]))
      let shown = Self.movablePages(in: ws)
      var folderIDs: [ObjectIdentifier: String] = [:]
      var folderPages: [String: [String]] = [:]
      for folder in FolderLayout.shownFolders(of: ws) {
        n.f += 1
        folderIDs[ObjectIdentifier(folder)] = "f\(n.f)"
      }
      var looseByHost: [String: [String]] = [:]
      var hostOrder: [String] = []
      for page in shown {
        n.p += 1
        let pid = "p\(n.p)"
        let folder = FolderLayout.folder(of: page).flatMap { folderIDs[ObjectIdentifier($0)] }
        let host = Self.host(of: page.url)
        let key = Self.addressKey(page.url)
        pageIndex[pid] = pages.count
        pages.append(PageEntry(id: pid, page: page, workspaceID: wid, folderID: folder, host: host,
                               openTwice: !key.isEmpty && (addresses[key] ?? 0) > 1))
        if let folder { folderPages[folder, default: []].append(pid) }
        if !host.isEmpty { knownHosts.insert(host) }
        if folder == nil, !page.locked, !host.isEmpty {
          if looseByHost[host] == nil { hostOrder.append(host) }
          looseByHost[host, default: []].append(pid)
        }
      }
      for folder in FolderLayout.shownFolders(of: ws) {
        guard let fid = folderIDs[ObjectIdentifier(folder)] else { continue }
        folderIndex[fid] = folders.count
        folders.append(FolderEntry(id: fid, folder: folder, workspaceID: wid, pages: folderPages[fid] ?? []))
      }
      for host in hostOrder {
        guard let ids = looseByHost[host], ids.count >= Self.groupMinimum else { continue }
        n.g += 1
        groupIndex["g\(n.g)"] = groups.count
        groups.append(Group(id: "g\(n.g)", workspaceID: wid, host: host, pages: ids))
      }
    }
    // The sets of applets these workspaces show, Personal's first.
    var scopes: [AppletScope] = []
    for ws in inWorkspaces {
      if let scope = ws.editableAppletScope, !scopes.contains(scope) { scopes.append(scope) }
    }
    scopes.sort { ($0 == .shared ? 0 : 1) < ($1 == .shared ? 0 : 1) }
    var a = 0
    for (i, scope) in scopes.enumerated() {
      let sid = "s\(i + 1)"
      var ids: [String] = []
      for tab in library.applets(in: scope) {
        a += 1
        let host = Self.host(of: tab.url)
        appletIndex["a\(a)"] = applets.count
        applets.append(AppletEntry(id: "a\(a)", tab: tab, setID: sid, host: host))
        if !host.isEmpty { knownHosts.insert(host) }
        ids.append("a\(a)")
      }
      setIndex[sid] = appletSets.count
      let name = library.profile(withID: scope.profileID)?.name ?? BrowserProfile.personalName
      appletSets.append(AppletSet(id: sid, scope: scope, name: name, applets: ids))
    }
    linkRules = library.linkRules
    knownHosts.formUnion(extraHosts.map(Self.normalizedHost).filter { !$0.isEmpty })
  }

  /// A site's loose pages are one group from this many.
  public nonisolated static let groupMinimum = 3

  // MARK: Looking up

  public func workspace(_ id: String) -> WorkspaceEntry? { workspaceIndex[id].map { workspaces[$0] } }
  public func folder(_ id: String) -> FolderEntry? { folderIndex[id].map { folders[$0] } }
  public func page(_ id: String) -> PageEntry? { pageIndex[id].map { pages[$0] } }
  public func group(_ id: String) -> Group? { groupIndex[id].map { groups[$0] } }
  public func applet(_ id: String) -> AppletEntry? { appletIndex[id].map { applets[$0] } }
  public func appletSet(_ id: String) -> AppletSet? { setIndex[id].map { appletSets[$0] } }

  public func pages(in workspaceID: String) -> [PageEntry] { pages.filter { $0.workspaceID == workspaceID } }
  public func folders(in workspaceID: String) -> [FolderEntry] { folders.filter { $0.workspaceID == workspaceID } }
  public func groups(in workspaceID: String) -> [Group] { groups.filter { $0.workspaceID == workspaceID } }

  // MARK: Bookmarks

  /// At most this many bookmarks a setup reads.
  public nonisolated static let maximumBookmarks = 5_000

  /// A bookmark's address setup may read and copy: http(s), with a site, and no sign-in written into it.
  public nonisolated static func isReadable(_ url: URL?) -> Bool {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
    return url.user == nil && url.password == nil && !host(of: url).isEmpty
  }

  /// How many bookmarks setup can read on `library`'s Shelves (Unsorted aside), the ones past `maximumBookmarks`
  /// included: what the welcome card and the walkthrough count.
  public static func readableBookmarkCount(_ library: BrowserLibrary) -> Int {
    var count = 0
    func walk(_ id: String, depth: Int) {
      guard depth < ShelfItem.maxDepth else { return }
      for child in library.shelfChildren(of: id) {
        if child.isPage { if isReadable(child.url) { count += 1 } } else { walk(child.id, depth: depth + 1) }
      }
    }
    for shelf in library.shelves { walk(shelf.id, depth: 0) }
    return count
  }

  // MARK: Sites

  /// A page's site for setup: the host, lowercased, without "www." ("" when it has none: `dew://`, `file:`).
  public nonisolated static func host(of url: URL?) -> String {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", let host = url.host else { return "" }
    return normalizedHost(host)
  }

  /// `url` as setup shows it: "host/path" (no scheme, query, fragment or trailing slash), at most 80 characters. An address
  /// without a host (a file, `data:`, `blob:`) shows its scheme only ("file:"): its path is a local path or content.
  public nonisolated static func address(of url: URL?) -> String {
    guard let url, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "" }
    guard let host = components.host, !host.isEmpty else { return (components.scheme ?? "").lowercased() + ":" }
    var path = components.percentEncodedPath
    while path.hasSuffix("/") { path.removeLast() }
    return String((host + path).prefix(80))
  }

  public nonisolated static func normalizedHost(_ host: String) -> String {
    var host = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    if host.hasPrefix("www.") { host.removeFirst(4) }
    while host.hasSuffix(".") { host.removeLast() }
    return host
  }

  /// What makes two pages the same address: the link tidied (scheme, "www.", fragment and a trailing "/" aside).
  nonisolated static func addressKey(_ url: URL?) -> String {
    guard let url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = components.host else { return "" }
    components.fragment = nil
    var path = components.percentEncodedPath
    while path.hasSuffix("/") { path.removeLast() }
    return normalizedHost(host) + path + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
  }
}

/// What a setup would sort, as the welcome card's tick and the walkthrough's card say it: the open pages it can
/// place and the bookmarks it reads ("your 214 pages and 1,300 bookmarks"), saying so when there are more bookmarks than
/// a setup reads ("5,000 of 7,200 bookmarks").
public struct SetupCounts: Equatable, Sendable {
  public var pages: Int
  /// Bookmarks setup could read (`SetupScope.readableBookmarkCount`), past the cap too.
  public var bookmarks: Int

  public init(pages: Int, bookmarks: Int) { self.pages = pages; self.bookmarks = bookmarks }

  @MainActor public init(library: BrowserLibrary) {
    pages = library.workspaces.filter(SetupScope.isIn).reduce(0) { $0 + SetupScope.movablePages(in: $1).count }
    bookmarks = SetupScope.readableBookmarkCount(library)
  }

  public var isCapped: Bool { bookmarks > SetupScope.maximumBookmarks }

  /// "your 214 pages and 1,300 bookmarks", "your 1 page", "your 5,000 of 7,200 bookmarks".
  public var text: String {
    let format = IntegerFormatStyle<Int>.number
    var parts: [String] = []
    if pages > 0 { parts.append("\(pages.formatted(format)) \(pages == 1 ? "page" : "pages")") }
    if bookmarks > 0 {
      parts.append(isCapped ? "\(SetupScope.maximumBookmarks.formatted(format)) of \(bookmarks.formatted(format)) bookmarks"
                            : "\(bookmarks.formatted(format)) \(bookmarks == 1 ? "bookmark" : "bookmarks")")
    }
    return parts.isEmpty ? "your pages and bookmarks" : "your " + parts.joined(separator: " and ")
  }
}
