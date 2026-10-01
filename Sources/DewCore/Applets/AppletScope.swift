import Foundation

/// Which set of applets a workspace shows (2026-09-30): the workspaces on the shared profile share one set; a
/// workspace with its own profile (Separate Profiles) has a set of its own, signed in with that profile's cookies. A
/// private workspace has none (nothing it opens is kept).
public enum AppletScope: Hashable, Sendable {
  case shared
  /// The applets of the workspace with this id, in its own profile.
  case workspace(UUID)

  /// The Chromium profile the scope's applets load in.
  public var profile: ProfileKind {
    switch self {
    case .shared: return .shared
    case .workspace(let id): return .isolated(id: id.uuidString)
    }
  }

  /// As stored (`AppletRecord.scope`): nil for the shared set, else the workspace's id.
  public var storageKey: String? {
    switch self {
    case .shared: return nil
    case .workspace(let id): return id.uuidString
    }
  }

  public init?(storageKey: String?) {
    guard let storageKey else { self = .shared; return }
    guard let id = UUID(uuidString: storageKey) else { return nil }
    self = .workspace(id)
  }
}

/// Where a pinned page was in its workspace, so unpinning puts it back there (2026-09-30).
public struct AppletOrigin: Hashable, Sendable {
  public var workspaceID: UUID
  /// The top-level page it followed (nil: it was first).
  public var previousTabID: UUID?

  public init(workspaceID: UUID, previousTabID: UUID?) {
    self.workspaceID = workspaceID
    self.previousTabID = previousTabID
  }
}

extension Workspace {
  /// The applets this workspace shows: the shared set, its own (Separate Profiles), or none (private).
  public var appletScope: AppletScope? {
    if isPrivate { return nil }
    return separateCookies ? .workspace(id) : .shared
  }
}
