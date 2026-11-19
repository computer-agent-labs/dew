import Foundation

/// What the preview sheet draws ("Your new setup"), written by Dew from the checked change, never by Dew Agent: the top
/// line, each workspace as it is now and as it will be (Now | After), and the extras the person can untick (applets,
/// links from other apps, archiving). Dew Agent's own words are only each workspace's reason and an applet swap's, marked as
/// Dew Agent's.
@MainActor
public struct SetupPreview {
  public struct Folder: Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var icon: String?
    public var pages: [String]
  }

  public enum Badge: Equatable, Sendable {
    case new
    /// An existing workspace setup renames ("was Chrome window 1").
    case renamed(from: String)
    case changed
    case unchanged
  }

  public struct Card: Equatable, Identifiable, Sendable {
    /// The plan's id (`w…`, `n…`).
    public var id: String
    public var icon: String?
    public var title: String
    public var badge: Badge
    public var locked: [String]
    public var folders: [Folder]
    /// Pages in no folder, top to bottom.
    public var loose: [String]
    /// "40 from Chrome window 1 · 12 from Chrome window 2" (After, a workspace that takes pages from others).
    public var from: String?
    /// Dew Agent's reason (≤ 80 characters).
    public var why: String?

    public var pageCount: Int { locked.count + folders.reduce(0) { $0 + $1.pages.count } + loose.count }
  }

  /// One of the extras under the cards, with its tick.
  public struct Extra: Equatable, Sendable {
    public var title: String
    public var detail: String
    /// Dew Agent's reason (an applet swap's).
    public var why: String?
  }

  public var now: [Card]
  public var after: [Card]
  public var applets: Extra?
  public var rules: Extra?
  public var archive: Extra?
  /// The top line (`SetupChange.headline`).
  public var headline: String

  public static let maximumTitle = 48

  public init(_ change: SetupChange, scope: SetupScope) {
    headline = change.headline
    now = scope.workspaces.map { entry in Self.card(now: entry, scope: scope) }

    // After: each workspace setup can see, in the new order; those it makes; minus those it archives.
    let targets = Dictionary(change.workspaces.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
    let placed = Set(change.workspaces.flatMap(\.pages).map(ObjectIdentifier.init))
      .union(change.applets.flatMap(\.items).compactMap { if case .page(let tab) = $0 { ObjectIdentifier(tab) } else { nil } })
    let archived = Set(change.archive.map(ObjectIdentifier.init))
    let renamed = Dictionary(change.titles.map { (ObjectIdentifier($0.page), $0.title) }, uniquingKeysWith: { a, _ in a })
    let keys = change.order.isEmpty ? scope.workspaces.map(\.id) + change.workspaces.filter(\.isNew).map(\.key) : change.order
    var after: [Card] = []
    for key in keys {
      if let target = targets[key] {
        after.append(Self.card(after: target, scope: scope, placed: placed, renamed: renamed))
      } else if let entry = scope.workspaces.first(where: { $0.id == key }), !archived.contains(ObjectIdentifier(entry.workspace)) {
        var card = Self.card(now: entry, scope: scope, leaving: placed)
        if card.pageCount != Self.card(now: entry, scope: scope).pageCount { card.badge = .changed }
        after.append(card)
      }
    }
    self.after = after

    let swaps = change.applets.filter { !$0.removed.isEmpty }
    if !change.applets.isEmpty {
      let names = change.applets.flatMap(\.items).map { item -> String in
        switch item {
        case .keep(let tab), .page(let tab): return SetupDigest.clip(SetupScope.host(of: tab.url).isEmpty ? tab.titleForTabRow : Self.siteName(tab), 24)
        case .site(let host, _): return Self.siteName(host)
        }
      }
      var detail = names.joined(separator: ", ")
      let removed = swaps.flatMap(\.removed).map { Self.siteName($0) }
      if !removed.isEmpty { detail += " · " + removed.joined(separator: ", ") + " go back to a workspace as pages" }
      applets = Extra(title: "Applets", detail: detail, why: swaps.compactMap(\.why).first)
    }
    if !change.rules.isEmpty {
      let names = Dictionary(change.workspaces.map { ($0.key, $0.title) }, uniquingKeysWith: { a, _ in a })
      let lines = change.rules.map { rule in
        let to = names[rule.workspaceKey] ?? scope.workspace(rule.workspaceKey)?.workspace.displayTitle ?? "a workspace"
        return "\(rule.rule.text) → \(to)"
      }
      rules = Extra(title: "Links from other apps", detail: lines.joined(separator: ", "))
    }
    if !change.archive.isEmpty {
      let count = change.archive.count
      archive = Extra(title: "Archive \(count) \(count == 1 ? "workspace" : "workspaces") left empty",
                      detail: change.archive.map(\.displayTitle).joined(separator: ", "))
    }
  }

  static func card(now entry: SetupScope.WorkspaceEntry, scope: SetupScope, leaving gone: Set<ObjectIdentifier> = []) -> Card {
    let ws = entry.workspace
    let pages = SetupScope.movablePages(in: ws).filter { !gone.contains(ObjectIdentifier($0)) }
    let locked = pages.filter(\.locked)
    var folders: [Folder] = []
    var loose: [String] = []
    for page in pages where !page.locked {
      if let folder = FolderLayout.folder(of: page) {
        if let i = folders.firstIndex(where: { $0.id == folder.id.uuidString }) {
          folders[i].pages.append(Self.title(page))
        } else {
          folders.append(Folder(id: folder.id.uuidString, name: folder.displayName, icon: folder.icon, pages: [Self.title(page)]))
        }
      } else {
        loose.append(Self.title(page))
      }
    }
    return Card(id: entry.id, icon: ws.icon, title: ws.displayTitle, badge: .unchanged, locked: locked.map(Self.title), folders: folders,
                loose: loose, from: nil, why: nil)
  }

  static func card(after target: SetupChange.WorkspaceTarget, scope: SetupScope, placed: Set<ObjectIdentifier>,
                   renamed: [ObjectIdentifier: String] = [:]) -> Card {
    /// A page by the name it will have.
    func title(_ page: BrowserTab) -> String { renamed[ObjectIdentifier(page)].map { SetupDigest.clip($0, maximumTitle) } ?? Self.title(page) }
    var folders: [Folder] = []
    var loose: [String] = []
    for (i, entry) in target.entries.enumerated() {
      switch entry {
      case .page(let page): loose.append(title(page))
      case .folder(let folder):
        folders.append(Folder(id: folder.existing?.id.uuidString ?? "\(target.key).f\(i)", name: folder.name, icon: folder.icon,
                              pages: folder.allPages.map(title)))
      }
    }
    // An existing workspace keeps the pages the plan doesn't place: locked ones stay locked, the rest after the plan's.
    var locked = target.locked.map(title)
    if let ws = target.workspace {
      let kept = SetupScope.movablePages(in: ws).filter { !placed.contains(ObjectIdentifier($0)) }
      locked += kept.filter(\.locked).map(title)
      // Its folders the plan doesn't name stay, with the pages it doesn't place (Apply leaves them in their folders).
      for page in kept where !page.locked {
        if let folder = FolderLayout.folder(of: page) {
          let id = folder.id.uuidString
          if let i = folders.firstIndex(where: { $0.id == id }) { folders[i].pages.append(title(page)) }
          else { folders.append(Folder(id: id, name: folder.displayName, icon: folder.icon, pages: [title(page)])) }
        } else {
          loose.append(title(page))
        }
      }
    }
    // Where its pages come from, when some come from elsewhere.
    var sources: [(name: String, count: Int)] = []
    for page in target.pages {
      guard let ws = page.workspace, ws.id != target.id else { continue }
      let name = scope.workspaces.first { $0.workspace === ws }.map { $0.source ?? ws.displayTitle } ?? ws.displayTitle
      if let i = sources.firstIndex(where: { $0.name == name }) { sources[i].count += 1 } else { sources.append((name, 1)) }
    }
    let badge: Badge
    if let ws = target.workspace {
      badge = ws.displayTitle != target.title ? .renamed(from: ws.displayTitle) : .changed
    } else {
      badge = .new
    }
    return Card(id: target.key, icon: target.icon ?? target.workspace?.icon, title: target.title, badge: badge,
                locked: locked, folders: folders, loose: loose,
                from: sources.isEmpty ? nil : sources.map { "\($0.count) from \($0.name)" }.joined(separator: " · "), why: target.why)
  }

  static func title(_ page: BrowserTab) -> String { SetupDigest.clip(page.titleForTabRow, maximumTitle) }

  /// "github.com" → "GitHub" isn't Dew's to guess: the host, without its last part when that's a plain .com.
  static func siteName(_ tab: BrowserTab) -> String {
    let host = SetupScope.host(of: tab.url)
    return host.isEmpty ? SetupDigest.clip(tab.titleForTabRow, 24) : siteName(host)
  }

  static func siteName(_ host: String) -> String { host.hasSuffix(".com") ? String(host.dropLast(4)) : host }
}

extension SetupChange {
  /// The preview's top line and the chat card's, in Dew's words: "5 workspaces (2 new) · 132 pages moved · 4 folders ·
  /// 5 applets · 2 link rules · closes nothing".
  public var headline: String {
    func count(_ n: Int, _ one: String, _ many: String) -> String? { n > 0 ? "\(n) \(n == 1 ? one : many)" : nil }
    let total = workspaces.count
    var parts: [String?] = [total > 0 ? "\(total) \(total == 1 ? "workspace" : "workspaces")" + (newWorkspaces > 0 ? " (\(newWorkspaces) new)" : "") : nil]
    parts += [count(movedPages, "page moved", "pages moved"), count(folders, "folder", "folders"),
              count(addedApplets, "applet", "applets"), count(rules.count, "link rule", "link rules"),
              count(archive.count, "archived", "archived")]
    return (parts.compactMap { $0 } + ["closes nothing"]).joined(separator: " · ")
  }

  /// What the change does, by ids: a plan checked again before Apply that gives another fingerprint would make something
  /// other than what the person was shown (pages they moved or closed meanwhile), so they're shown it first.
  public var fingerprint: String {
    var parts: [String] = []
    for target in workspaces {
      let entries = target.entries.map { entry -> String in
        switch entry {
        case .page(let page): return page.id.uuidString
        case .folder(let folder): return "[\(folder.name):" + folder.allPages.map(\.id.uuidString).joined(separator: ",") + "]"
        }
      }
      parts.append("\(target.key)|\(target.title)|\(target.icon ?? "")|" + target.locked.map(\.id.uuidString).joined(separator: ",")
        + "|" + entries.joined(separator: ","))
    }
    parts.append("order:" + order.joined(separator: ","))
    parts.append("titles:" + titles.map { "\($0.page.id.uuidString):\($0.title)" }.joined(separator: ","))
    parts.append("applets:" + applets.map { set in
      set.items.map { item -> String in
        switch item {
        case .keep(let tab), .page(let tab): return tab.id.uuidString
        case .site(let host, _): return host
        }
      }.joined(separator: ",")
    }.joined(separator: ";"))
    parts.append("rules:" + rules.map { "\($0.rule.text)>\($0.workspaceKey)" }.joined(separator: ","))
    parts.append("archive:" + archive.map(\.id.uuidString).joined(separator: ","))
    return parts.joined(separator: "\n")
  }

  /// The toast after Apply: "Set up 5 workspaces · 132 pages moved".
  public var toast: String {
    let total = workspaces.count
    var text = "Set up \(total) \(total == 1 ? "workspace" : "workspaces")"
    if movedPages > 0 { text += " · \(movedPages) \(movedPages == 1 ? "page" : "pages") moved" }
    return text
  }

  /// The change with the extras the person unticked left out. Leaving applets out keeps their pages where they are, so a
  /// workspace that would have been left empty isn't archived either.
  public func with(applets keepApplets: Bool, rules keepRules: Bool, archive keepArchive: Bool) -> SetupChange {
    var change = self
    if !keepApplets {
      let staying = Set(applets.flatMap(\.items).compactMap { if case .page(let tab) = $0 { tab.workspace.map(ObjectIdentifier.init) } else { nil } })
      change.applets = []
      change.archive = change.archive.filter { !staying.contains(ObjectIdentifier($0)) }
    }
    if !keepRules { change.rules = [] }
    if !keepArchive { change.archive = [] }
    return change
  }

  /// A few lines after Apply, tied to what setup did (Dew's words, not another model step). `keys`: a command's keys as
  /// hints show them (`ShortcutStore.glyphs(for:)`), nil when it has none: a tip leaves out keys that do nothing.
  public func tips(keys: (CommandID) -> String? = { _ in nil }) -> [String] {
    var tips: [String] = []
    if let rule = rules.first, let target = workspaces.first(where: { $0.key == rule.workspaceKey }) {
      tips.append("Links to \(rule.rule.text) from Slack, Mail and other apps now open in \(target.title).")
    }
    if addedApplets > 0 { tips.append("Applets sit at the top of the sidebar in every workspace: one click opens them.") }
    if workspaces.count > 1, let steps = ShortcutSentences.workspaceSteps(above: keys(.previousWorkspace), below: keys(.nextWorkspace)) {
      tips.append(steps)
    }
    if folders > 0 { tips.append("Folders open and close with a click; drag a page onto one to file it.") }
    return Array(tips.prefix(3))
  }
}
