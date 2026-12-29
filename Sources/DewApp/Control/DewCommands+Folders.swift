import AppKit
import DewCore

/// Folders for `dew`: their rows in `dew tabs` (`folderRows`), `dew tab rename --folder <folder> <title>`, and `dew tab move <page> --folder <folder> | --out-of-folder`, which files a page into a folder of
/// its own workspace or takes it out of its folder, as a drop on the folder's row and Take Out of Folder do
/// (`BrowserActions.file(_:into:)`), with a drop's Undo. Folders are one level deep; the dividers inside them are listed,
/// not filed into. Not in Agents, whose folders are its threads', nor a private workspace's from outside the app
/// (`holdsPrivatePages`).
extension DewCommands {
  nonisolated static let folderRenameUsage = "tab rename --folder <folder> <title> [--workspace <ws>]"

  /// `dew tabs`' rows for `ws` as its sidebar shows them: each folder's row (empty ones too), numbered as `--folder`
  /// counts them when `numbered`, with its pages under it, and the pages outside folders in their places. `pages` are the
  /// workspace's listed pages (`listedTabs`), each with its own number and row (`row`), which stay as they are: only the
  /// order and the folder rows change. Nil when there's no folder to show, or this caller doesn't see `ws`'s.
  func folderRows(in ws: Workspace, pages: [TabSummary], numbered: Bool,
                  row: (TabSummary, Int) -> (rows: [[String]], data: [String: Any])) -> (rows: [[String]], data: [[String: Any]])? {
    guard folderRefusal(in: ws) == nil else { return nil }
    // The folders Move to Folder offers, numbered as --folder counts them (an archived thread's isn't one).
    let shownFolders = Set(FolderLayout.shownFolders(of: ws).map(ObjectIdentifier.init))
    guard !shownFolders.isEmpty else { return nil }
    let entries = FolderLayout.entries(of: ws)
    let at = Dictionary(pages.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
    var rows: [[String]] = []
    var data: [[String: Any]] = []
    var shown = Set<Int>()
    func add(_ tabs: [BrowserTab], inFolder: Bool) -> [String] {
      var ids: [String] = []
      for tab in tabs {
        guard let i = at[tab.id], shown.insert(i).inserted else { continue }
        var (pageRows, entry) = row(pages[i], i)
        if inFolder {
          if pageRows.first.map({ $0.count > 2 }) == true { pageRows[0][2] = "  " + pageRows[0][2] }
          if entry["private"] == nil { entry["divider"] = orNull(FolderLayout.divider(of: tab)?.id.uuidString) }
        }
        rows.append(contentsOf: pageRows)
        data.append(entry)
        // A private page is counted in its folder, never named there either (`privateTabRow`).
        if let id = entry["id"] as? String { ids.append(id) }
      }
      return ids
    }
    var number = 0
    for entry in entries {
      guard let folder = entry.folder, shownFolders.contains(ObjectIdentifier(folder)) else {
        _ = add(entry.families.flatMap(\.tabs), inFolder: false)
        continue
      }
      number += 1
      var flags: [String] = []
      if PinnedSection.isPinned(folder) { flags.append("pinned") }
      if folder.isCollapsed { flags.append("closed") }
      let count = entry.families.flatMap(\.tabs).filter { at[$0.id] != nil }.count
      let label = (numbered ? "folder \(number), " : "folder, ") + "\(count) \(count == 1 ? "page" : "pages")"
      rows.append(["", Self.shortID(folder.id), Self.clip(folder.displayName, 48), label, flags.joined(separator: ",")])
      let slot = data.count
      data.append([:])
      let ids = add(entry.families.flatMap(\.tabs), inFolder: true)
      var info: [String: Any] = [
        "kind": "folder", "id": folder.id.uuidString, "title": folder.displayName, "icon": orNull(folder.icon),
        "workspace": ws.id.uuidString, "pinned": PinnedSection.isPinned(folder), "collapsed": folder.isCollapsed,
        "dividers": folder.dividers.map { ["id": $0.id.uuidString, "title": $0.name] as [String: Any] }, "pages": ids,
      ]
      if numbered { info["number"] = number }
      data[slot] = info
    }
    // What the sidebar's Main section doesn't hold (the side pages): after it, in the listed order.
    for i in pages.indices where !shown.contains(i) {
      let (pageRows, entry) = row(pages[i], i)
      rows.append(contentsOf: pageRows)
      data.append(entry)
    }
    return (rows, data)
  }

  /// `tab rename --folder <folder> <title>`: what Rename on the folder's row does, with the title given.
  func renameFolder(_ ref: String, as given: String, workspace: String?) throws -> Output {
    try requireBrowser()
    let title = given.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { throw Failure("usage: dew \(Self.folderRenameUsage)", code: 2) }
    let app = try app
    let folder = try self.folder(ref, in: try libraryWorkspace(workspace))
    app.actions.renameFolder(folder, as: title)
    return Output("renamed to \(folder.displayName)",
                  data: ["id": folder.id.uuidString, "title": folder.displayName, "workspace": orNull(folder.workspace?.id.uuidString)])
  }

  /// `tab move <page> --folder <folder>` and `tab move <page> --out-of-folder`.
  func fileTab(_ rest: [String], _ args: DewArguments) throws -> Output {
    let folderRef = args[option: "folder"], out = args.has("out-of-folder")
    guard folderRef == nil || !out, let ref = rest.first else {
      throw Failure("usage: dew tab move <page> --folder <folder> | dew tab move <page> --out-of-folder", code: 2)
    }
    guard rest.count == 1 else {
      if out { throw Failure("--out-of-folder takes only the page: its folder is in its own workspace", code: 2) }
      throw Failure("--folder is a folder of the page's own workspace: quote a title with spaces (--folder \"My Research\"), or move "
                    + "the page to another workspace first (dew tab move <page> <ws>), then into the folder", code: 2)
    }
    let app = try app
    let t = try tab(ref)
    let page = try browserTab(t)
    let id = Self.shortID(t.id)
    // A favorite is in no workspace: say so before looking for one.
    if page.isFavorite { throw failure(.favorite, page: id, out: out) }
    guard let ws = page.workspace else { throw Failure("that page is gone") }
    if let refusal = folderRefusal(in: ws) { throw refusal }
    guard let folderRef else {
      if let refusal = app.actions.folderFilingRefusal(page) { throw failure(refusal, page: id, out: true) }
      guard let from = FolderLayout.folder(of: page) else {
        return Output("it's not in a folder", data: ["id": t.id.uuidString, "folder": NSNull(), "workspace": ws.id.uuidString])
      }
      guard app.actions.fileOutOfFolder(page) else { throw Failure("Dew didn't move it") }
      return Output("taken out of \(from.displayName)", data: ["id": t.id.uuidString, "folder": NSNull(), "workspace": ws.id.uuidString])
    }
    // A number counts the folders plain `dew tabs` lists: only when that's the page's workspace.
    let listed = try? workspace(nil)
    let folder = try self.folder(folderRef, in: ws, numbersListedFor: listed.map {
      ($0.id, Self.shownWorkspaceName(app.library.workspace(withID: $0.id)) ?? "another workspace")
    })
    let answer: [String: Any] = ["id": t.id.uuidString, "folder": folder.id.uuidString, "workspace": ws.id.uuidString]
    if FolderLayout.folder(of: page) === folder { return Output("it's already in \(folder.displayName)", data: answer) }
    if let refusal = app.actions.folderFilingRefusal(page, into: folder) { throw failure(refusal, page: id, folder: folder, from: ws) }
    guard app.actions.file(page, into: folder) else { throw Failure("Dew didn't move it") }
    return Output("moved into \(folder.displayName)", data: answer)
  }

  /// A folder by its number in `dew tabs` of `ws`, its title in `ws` (all of it, any case), or its id (at least its
  /// first 4 characters) in any workspace this caller may see folders of. `numbersListedFor`: the workspace whose folders
  /// the caller's numbers count (what plain `dew tabs` lists); nil: `ws`'s. Another one's numbers aren't `ws`'s
  /// (`dew tabs`, then a page of another workspace `--folder 2`), so they aren't taken as numbers there.
  func folder(_ ref: String, in ws: Workspace, numbersListedFor listed: (id: UUID, title: String)? = nil) throws -> PageFolder {
    let app = try app
    if let refusal = folderRefusal(in: ws) { throw refusal }
    let here = FolderLayout.shownFolders(of: ws)
    let elsewhere = app.library.workspaces.filter { $0 !== ws && folderRefusal(in: $0) == nil }.flatMap(\.folders)
    let candidates = here.map { DewReference.Candidate(id: $0.id, title: $0.displayName) } + elsewhere.map { DewReference.Candidate(id: $0.id) }
    let name = Self.shownWorkspaceName(ws) ?? "this workspace"
    let numbered = listed.map { $0.id == ws.id } ?? true
    switch DewReference.find(ref, numbered: numbered ? here.map(\.id) : [], among: candidates) {
    case .found(let id):
      guard let match = (here + elsewhere).first(where: { $0.id == id }) else { throw Failure("that folder is gone") }
      return match
    case .empty: throw Failure("the folder's name is empty (dew tabs lists them)", code: 2)
    case .none:
      if Int(ref) != nil, !numbered, let listed {
        throw Failure("folder numbers are those dew tabs lists, \(listed.title)'s, and the page is in \(name): name the folder by its "
                      + "title or id there (dew tabs --workspace \(Self.shortID(ws.id)) lists them)")
      }
      throw Failure(Int(ref) != nil ? "no folder \(ref) in \(name): it has \(here.count) (dew tabs lists them)"
                    : "no folder \"\(ref)\" in \(name) (dew tabs lists them)")
    case .ambiguous(let count):
      throw Failure("\"\(ref)\" matches \(count) folders in \(name); use its \(numbered ? "number or id" : "id") (dew tabs lists them)")
    }
  }

  /// Why this caller may not see or change `ws`'s folders: Agents' are its threads'; a private workspace's are the
  /// person's alone.
  private func folderRefusal(in ws: Workspace) -> Failure? {
    if ws.isAgents { return Failure("These folders belong to agents' chats: they come and go with them (dew tabs --workspace <ws> lists another workspace's)") }
    if Self.holdsPrivatePages, ws.isPrivate { return Failure(Self.privateWorkspaceRefusal, code: 3) }
    return nil
  }

  private func libraryWorkspace(_ ref: String?) throws -> Workspace {
    let summary = try workspace(ref, partialTitles: false)
    guard let ws = try app.library.workspace(withID: summary.id) else { throw Failure("that workspace is gone") }
    return ws
  }

  /// What a refused filing answers, with the command that would make it possible where there is one.
  private func failure(_ refusal: BrowserActions.FolderFilingRefusal, page id: String, folder: PageFolder? = nil, from ws: Workspace? = nil,
                       out: Bool = false) -> Failure {
    let name = folder.map { "“\($0.displayName)”" } ?? "the folder"
    switch refusal {
    case .otherWorkspace:
      let there = folder?.workspace
      return Failure("\(name) is in \(Self.shownWorkspaceName(there) ?? "another workspace") and the page in "
                     + "\(Self.shownWorkspaceName(ws) ?? "this one"): move the page there first"
                     + (there.map { " (dew tab move \(id) \(Self.shortID($0.id)))" } ?? ""))
    case .agents: return Failure("These folders belong to agents' chats: they come and go with them")
    case .favorite: return Failure("that page is a favorite: favorites don't go in folders")
    case .subpage(let parent):
      let parentID = Self.shortID(parent)
      return Failure("that page is a subpage of \(parentID): it goes where its page goes "
                     + "(dew tab move \(parentID) \(out ? "--out-of-folder" : "--folder <folder>"))")
    case .acrossHairline(let pinned):
      return Failure(pinned ? "the page is pinned and \(name) isn't a pinned folder: unpin the page first (dew run unpinMainPage --tab \(id))"
                     : "\(name) is a pinned folder and the page isn't pinned: pin the page first (dew run pinMainPage --tab \(id))")
    }
  }
}
