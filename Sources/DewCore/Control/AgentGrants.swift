import Foundation
import Observation

/// What an agent asks about: a page's site, for per-agent, per-site permissions.
public enum AgentSite {
  /// A page whose site can't be told (a blank page that won't say whose origin it has): asked about, never let through,
  /// and only ever allowed once (an "Always" would cover every such page later, one a bank opened included).
  public static let unloadedPage = "a page that hasn't loaded"

  /// The site of a page an agent wants to read or act on: the registrable domain for the web (`SiteMatching.site`:
  /// "github.com" for gist.github.com, http or https, any port), the host for an IP address or localhost, "files" for
  /// files on the Mac, "chrome://<page>" and the like for the engine's own pages (some show history or passwords), the
  /// shown page's for `view-source:` and `blob:`. Nil for a page with nothing of the person's in it: none loaded yet, a
  /// `data:` page, `about:blank` (one a site opened has that site's origin: `DewCommands.currentSite` asks the page).
  public static func site(of url: URL?) -> String? {
    guard let url, let scheme = url.scheme?.lowercased() else { return nil }
    switch scheme {
    case "http", "https":
      guard let host = url.host?.lowercased(), !host.isEmpty else { return scheme + ":" }
      // An IPv6 address is its own site, whole (`SiteMatching` would take its last group for a port).
      if host.contains(":") { return host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")) }
      // A host the passwords' rule won't take (`*`, `%2A`) is still asked about, under its scheme, so it reads as an
      // address rather than a name.
      return SiteMatching.normalizedHost(host).map(SiteMatching.site(of:)) ?? "\(scheme)://\(host)"
    case "file":
      return "files"
    case "about", "data", "javascript":
      return nil
    case "blob", "filesystem", "view-source":
      // `blob:https://example.com/<id>` belongs to the page that made it; `view-source:https://…` shows that page's HTML.
      let inner = String(url.absoluteString.dropFirst(scheme.count + 1))
      return site(of: URL(string: inner)) ?? scheme + ":"
    default:
      guard let host = url.host?.lowercased(), !host.isEmpty else { return scheme + ":" }
      return "\(scheme)://\(host)"
    }
  }
}

/// One answer the person gave: an agent may (or may not) read and act on a site, or is allowed on every site, or use the
/// tools a site offers agents, for how long.
public struct AgentGrant: Codable, Hashable, Sendable, Identifiable {
  /// What the agent asked for. Each is asked about on its own: a control answer, every site's included, never covers a
  /// site's tools, nor a tools answer control.
  public enum Kind: String, Codable, Hashable, Sendable {
    /// Read the site's pages and click, type and run scripts in them.
    case control
    /// Use the tools the site offers agents itself (`dew tools`, WebMCP): the site describes and runs them.
    case tools
    /// Fully control one workspace through Chrome's DevTools protocol (`dew cdp`): any site in it, signed in as the
    /// person. `site` is `workspace(_:)` of its id, `title` its name when asked.
    case workspace
  }

  /// The `site` of a `.workspace` answer.
  public static func workspace(_ id: UUID) -> String { "workspace:\(id.uuidString)" }

  public enum Scope: Codable, Hashable, Sendable {
    /// Every run of this agent (by `AgentIdentity.key`), until revoked.
    case always
    /// While this agent process runs (`AgentIdentity.session`).
    case session(AgentSession)
    /// "Allow once" answered after the agent stopped waiting: its next command, if it comes before `until`.
    case once(AgentSession, until: Date)
  }

  public var agentKey: String
  public var agentName: String
  /// The site the answer is about; for one on every site, the site it was asked about.
  public var site: String
  public var scope: Scope
  public var allowed: Bool
  public var kind: Kind
  /// "Every site" on the question: allowed on every page, unloaded ones included, whatever `site` says. A flag of its
  /// own, so no page's site can ever stand for it. Only ever an allow, and only for control.
  public var everySite: Bool
  /// What the person saw it called: a workspace's name for `.workspace` (its id is `site`).
  public var title: String?
  public var created: Date

  public init(agentKey: String, agentName: String, site: String, scope: Scope, allowed: Bool, kind: Kind = .control,
              everySite: Bool = false, title: String? = nil, created: Date = Date()) {
    self.agentKey = agentKey; self.agentName = agentName; self.site = site; self.scope = scope; self.allowed = allowed
    self.kind = kind; self.everySite = everySite && allowed && kind == .control; self.title = title; self.created = created
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    self.init(agentKey: try c.decode(String.self, forKey: .agentKey), agentName: try c.decode(String.self, forKey: .agentName),
              site: try c.decode(String.self, forKey: .site), scope: try c.decode(Scope.self, forKey: .scope),
              allowed: try c.decode(Bool.self, forKey: .allowed),
              kind: try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .control,
              everySite: try c.decodeIfPresent(Bool.self, forKey: .everySite) ?? false,
              title: try c.decodeIfPresent(String.self, forKey: .title),
              created: try c.decode(Date.self, forKey: .created))
  }

  /// What the answer covers, for the id and for one answer replacing another: every site, or one, or one's tools.
  var target: String {
    switch kind {
    case .tools: return "tools:\(site)"
    case .workspace: return site
    case .control: return everySite ? "every" : "site:\(site)"
    }
  }

  public var id: String {
    switch scope {
    case .always: return "\(agentKey)|\(target)|always"
    case .session(let s): return "\(agentKey)|\(target)|\(s.pid)@\(s.started)"
    case .once(let s, _): return "\(agentKey)|\(target)|once|\(s.pid)@\(s.started)"
    }
  }

  var session: AgentSession? {
    switch scope {
    case .always: return nil
    case .session(let s), .once(let s, _): return s
    }
  }

  /// Still in force: a session's process is still running, a once hasn't run out.
  func isCurrent(now: Date, isAlive: (AgentSession) -> Bool) -> Bool {
    switch scope {
    case .always: return true
    case .session(let s): return isAlive(s)
    case .once(let s, let until): return now < until && isAlive(s)
    }
  }

  func applies(to agent: AgentIdentity, site: String, kind: Kind) -> Bool {
    // Allowed on every site covers a workspace too: there's nothing more a workspace's pages could reach.
    let covers = self.kind == kind || everySite && allowed && kind == .workspace
    guard agentKey == agent.key, covers, everySite || self.site == site else { return false }
    return session.map { $0 == agent.session } ?? true
  }
}

/// What to do about an agent and a site.
public enum AgentAccess: Equatable, Sendable {
  case allowed
  /// Allowed by an "Allow once" given while nobody waited: it's used up.
  case allowedOnce(id: String)
  /// The person said no for this session.
  case denied
  case ask
}

/// The answers the person gave, kept in the profile (`agent-grants.json`): "Always" for good, "For this session" and
/// "Don't allow" until the agent's process ends (so a Dew relaunched under a running agent still knows), "Allow once"
/// given late for ten minutes. Settings › AI lists them and revokes them; nothing from `dew` adds one.
@MainActor
@Observable
public final class AgentGrantStore {
  /// Its file, in the data root (the Mac's: `AccountDataFolders.machineItems`).
  public nonisolated static let fileName = "agent-grants.json"
  /// The app's store, for Settings (`AppDelegate.startCommandLineControl` sets it).
  public static var current: AgentGrantStore?

  public private(set) var grants: [AgentGrant] = []
  @ObservationIgnored private let file: URL?
  @ObservationIgnored private let isAlive: (AgentSession) -> Bool
  @ObservationIgnored private let now: () -> Date

  public init(file: URL?, isAlive: @escaping (AgentSession) -> Bool, now: @escaping () -> Date = Date.init) {
    self.file = file
    self.isAlive = isAlive
    self.now = now
    if let file, let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([AgentGrant].self, from: data) {
      grants = saved
    }
    prune()
  }

  /// A "Don't allow" for this session wins; then any allow in force for this agent and site (and kind), or for this
  /// agent on every site.
  public func access(for agent: AgentIdentity, site: String, kind: AgentGrant.Kind = .control) -> AgentAccess {
    let now = now()
    let current = grants.filter { $0.applies(to: agent, site: site, kind: kind) && $0.isCurrent(now: now, isAlive: isAlive) }
    if current.contains(where: { !$0.allowed }) { return .denied }
    if current.contains(where: { $0.allowed && !Self.isOnce($0) }) { return .allowed }
    if let once = current.first(where: { $0.allowed && Self.isOnce($0) }) { return .allowedOnce(id: once.id) }
    return .ask
  }

  /// Records the person's latest answer for this agent, site and session: it replaces what they said before (an earlier
  /// "Don't allow", a late "Allow once"). An allow on every site also takes back the agent's "Don't allow"s it covers
  /// (sites' and workspaces'): this session's, or every session's for an "Always".
  public func record(_ grant: AgentGrant, session: AgentSession) {
    grants.removeAll { $0.agentKey == grant.agentKey && $0.target == grant.target && ($0.session == nil || $0.session == session) }
    if grant.everySite {
      grants.removeAll { $0.agentKey == grant.agentKey && $0.kind != .tools && !$0.allowed && (grant.session == nil || $0.session == session) }
    }
    grants.append(grant)
    save()
  }

  public func remove(id: String) {
    grants.removeAll { $0.id == id }
    save()
  }

  /// Revokes everything given to one agent.
  public func removeAll(agentKey: String) {
    grants.removeAll { $0.agentKey == agentKey }
    save()
  }

  /// Answers no longer in force (the agent's process ended, a once ran out) go.
  public func prune() {
    let now = now()
    let before = grants.count
    grants.removeAll { !$0.isCurrent(now: now, isAlive: isAlive) }
    if grants.count != before { save() }
  }

  /// For Settings: by agent, then site (control before tools), every site first.
  public var byAgent: [(agentKey: String, agentName: String, grants: [AgentGrant])] {
    let groups = Dictionary(grouping: grants, by: \.agentKey)
    return groups.map { key, grants in
      let order = { (grant: AgentGrant) in (grant.everySite ? 0 : grant.kind == .workspace ? 1 : 2, grant.site, grant.kind == .tools ? 1 : 0, grant.created) }
      return (key, grants.max { $0.created < $1.created }?.agentName ?? key, grants.sorted { order($0) < order($1) })
    }
    .sorted { $0.agentName.localizedCaseInsensitiveCompare($1.agentName) == .orderedAscending }
  }

  static func isOnce(_ grant: AgentGrant) -> Bool {
    if case .once = grant.scope { return true }
    return false
  }

  private func save() {
    guard let file else { return }
    guard let data = try? JSONEncoder().encode(grants) else { return }
    try? data.write(to: file, options: [.atomic])
    chmod(file.path, 0o600)
  }
}
