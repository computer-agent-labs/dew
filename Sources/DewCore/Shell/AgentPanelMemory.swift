import Foundation

/// What a window's quick-access panel (Ask Dew in the right panel of every workspace but the hub) shows now: its list,
/// or one thread's chat. Each window's own, never saved (`RightPanelState.agentPanel`):
/// two windows on one workspace keep their own view.
public enum AgentPanelView: Equatable, Sendable {
  case list
  case thread(UUID)
}

/// A window's quick-access view and what it was decided for: the workspace the window showed, and the panel's entry
/// (`RightPanelState.assistantEntry`) it belongs to. `entry` nil: chosen while the panel was closed (New chat, a card's
/// fallback, a notification's click), what its next entry opens on.
public struct AgentPanelShown: Equatable, Sendable {
  public var workspaceID: UUID?
  public var view: AgentPanelView
  public var entry: Int?

  public init(workspaceID: UUID?, view: AgentPanelView, entry: Int?) {
    self.workspaceID = workspaceID
    self.view = view
    self.entry = entry
  }
}

/// A workspace's last panel thread and when the person last used it: what its panel resumes.
public struct AgentPanelPointer: Equatable, Sendable {
  public var threadID: UUID
  public var lastHumanUseAt: Date

  public init(threadID: UUID, lastHumanUseAt: Date) {
    self.threadID = threadID
    self.lastHumanUseAt = lastHumanUseAt
  }
}

/// The quick-access panel's memory and its rule (the right panel in every workspace but the Agents hub).
///
/// Memory: per workspace, its last panel thread and the time the person last used it (`AgentPanelPointer`), in the open
/// account's defaults under a key of the account's own (account-keyed; never synced), so every window of this Mac
/// shares it. Only the person's acts write it (`noteUse`): never a run finishing, another agent's input, a chat merely
/// shown, or the list opened.
///
/// Rule (`decide`): pure, the clock given, so a test can stand eight hours later. Checked on entry only: opening the
/// panel, or switching workspace with it open.
@MainActor
public final class AgentPanelMemory {
  /// What a panel opens on: a thread's chat, the list, or nothing (the hub has no quick-access panel: its right side is
  /// the side page).
  public enum Decision: Equatable, Sendable {
    case thread(UUID)
    case list
    case off
  }

  /// A thread used less than this long ago is resumed; at 8:00:00 it isn't.
  public nonisolated static let resumeWindow: TimeInterval = 8 * 60 * 60

  nonisolated static let defaultsKey = "agentPanelMemory"

  private let defaults: UserDefaults
  private let accountID: @MainActor () -> String?

  /// - Parameters:
  ///   - defaults: the open account's defaults (`AppState.defaults`).
  ///   - accountID: the signed-in account (nil: signed out): each account's memory is its own even where its defaults are
  ///     shared (launches whose data isn't divided by account), as `ReportsStore` keys its own.
  public init(defaults: UserDefaults, accountID: @escaping @MainActor () -> String? = { nil }) {
    self.defaults = defaults
    self.accountID = accountID
  }

  // MARK: The rule

  /// What `workspace`'s panel opens on, at `now`, given its pointer and every thread:
  ///
  /// - The hub: nothing (`.off`). No workspace: the list.
  /// - `explicit`, a click on a thread, its flag, a page's notice or a notification: that thread whatever its age, while
  ///   it's here and not archived; else the list.
  /// - Exactly one related thread (started from this workspace's panel, not archived) needs the person: its card,
  ///   whatever the pointer says; two or more: the list, where they come first. Another workspace's never.
  /// - The pointer's thread, when the person used it less than 8 hours ago: it. Absent, invalid or future times,
  ///   and a thread that's gone, archived or not this workspace's: the list.
  public static func decide(workspace: Workspace?, pointer: AgentPanelPointer?, threads: [AgentThread], now: Date,
                            explicit: UUID? = nil) -> Decision {
    guard let workspace else { return .list }
    if workspace.isAgents { return .off }
    func live(_ id: UUID) -> AgentThread? { threads.first { $0.id == id && $0.archivedAt == nil } }
    if let explicit { return live(explicit).map { .thread($0.id) } ?? .list }
    let waiting = threads.filter { isRelated($0, to: workspace.id) && $0.needsYou }
    if waiting.count == 1 { return .thread(waiting[0].id) }
    if waiting.count > 1 { return .list }
    guard let pointer, let thread = live(pointer.threadID), isRelated(thread, to: workspace.id),
          isRecent(pointer.lastHumanUseAt, now: now) else { return .list }
    return .thread(thread.id)
  }

  /// Started from `workspaceID`'s panel and not archived: what its panel lists, and the only threads that may open it on
  /// their own.
  public nonisolated static func isRelated(_ thread: AgentThread, to workspaceID: UUID) -> Bool {
    thread.surface == .panel && thread.sourceWorkspaceID == workspaceID && thread.archivedAt == nil
  }

  /// Used less than `resumeWindow` before `now`, and not after it (a clock set back, a time from another Mac): an
  /// absent, invalid or future time isn't recent, so the panel shows the list.
  public nonisolated static func isRecent(_ usedAt: Date, now: Date) -> Bool {
    let age = now.timeIntervalSince(usedAt)
    return usedAt.timeIntervalSinceReferenceDate.isFinite && age.isFinite && age >= 0 && age < resumeWindow
  }

  /// The list: this workspace's panel threads, not archived; Needs you first, then Working, then the
  /// rest (Chats) by their latest message, newest first.
  public nonisolated static func listed(_ threads: [AgentThread], in workspaceID: UUID) -> [AgentThread] {
    func rank(_ thread: AgentThread) -> Int { thread.needsYou ? 0 : thread.isWorking ? 1 : 2 }
    func latest(_ thread: AgentThread) -> Date { thread.lastMessageAt ?? thread.latestAt }
    return threads.filter { isRelated($0, to: workspaceID) }.sorted { a, b in
      if rank(a) != rank(b) { return rank(a) < rank(b) }
      if latest(a) != latest(b) { return latest(a) > latest(b) }
      return a.id.uuidString < b.id.uuidString
    }
  }

  /// `decide` with this workspace's pointer as saved.
  public func decide(workspace: Workspace?, threads: [AgentThread], now: Date, explicit: UUID? = nil) -> Decision {
    Self.decide(workspace: workspace, pointer: workspace.flatMap { pointer(for: $0.id) }, threads: threads, now: now, explicit: explicit)
  }

  // MARK: Memory

  /// `workspaceID`'s pointer as saved; nil when there's none or it can't be read.
  public func pointer(for workspaceID: UUID) -> AgentPanelPointer? {
    guard let entry = all()[workspaceID.uuidString] as? [String: Any], let thread = (entry["thread"] as? String).flatMap(UUID.init(uuidString:)),
          let at = (entry["at"] as? NSNumber)?.doubleValue, at.isFinite else { return nil }
    return AgentPanelPointer(threadID: thread, lastHumanUseAt: Date(timeIntervalSinceReferenceDate: at))
  }

  /// The person used `threadID` in `workspaceID`'s panel at `date`: it's that workspace's last panel thread now.
  public func noteUse(of threadID: UUID, in workspaceID: UUID, at date: Date) {
    var map = all()
    map[workspaceID.uuidString] = ["thread": threadID.uuidString, "at": date.timeIntervalSinceReferenceDate] as [String: Any]
    save(map)
  }

  /// ← to the list, the workspace turned private or went: its next entry shows the list.
  public func clear(workspace workspaceID: UUID) {
    var map = all()
    guard map.removeValue(forKey: workspaceID.uuidString) != nil else { return }
    save(map)
  }

  /// A thread archived or deleted: no workspace resumes it.
  public func forget(thread threadID: UUID) {
    let map = all()
    let kept = map.filter { _, value in ((value as? [String: Any])?["thread"] as? String) != threadID.uuidString }
    guard kept.count != map.count else { return }
    save(kept)
  }

  private var key: String { accountID().map { "\(Self.defaultsKey).\($0)" } ?? Self.defaultsKey }

  private func all() -> [String: Any] { defaults.dictionary(forKey: key) ?? [:] }

  private func save(_ map: [String: Any]) {
    if map.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(map, forKey: key) }
  }
}
