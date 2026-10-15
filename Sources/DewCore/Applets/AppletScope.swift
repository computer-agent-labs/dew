import Foundation

/// Which set of applets a workspace shows (2026-09-30): the workspaces on the shared profile share one set; a
/// workspace with its own profile (Separate Profiles) has a set of its own, signed in with that profile's cookies. A
/// private workspace shows the shared set, only to open (2026-10-15; `Workspace.editableAppletScope`).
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

/// Where a pinned page was in its workspace, so unpinning puts it back there (2026-09-30); a subpage goes back
/// under its parent (2026-10-01).
public struct AppletOrigin: Hashable, Sendable {
  public var workspaceID: UUID
  /// The top-level page before it, or before its parent for a subpage (nil: it, or its parent, was first). A subpage
  /// pinned before 2026-10-01 has its parent here.
  public var previousTabID: UUID?
  /// The page it was a subpage of (nil: a top-level page).
  public var parentTabID: UUID?
  /// A subpage: the subpage of the same parent it followed (nil: it was the first).
  public var previousSiblingID: UUID?

  public init(workspaceID: UUID, previousTabID: UUID?, parentTabID: UUID? = nil, previousSiblingID: UUID? = nil) {
    self.workspaceID = workspaceID
    self.previousTabID = previousTabID
    self.parentTabID = parentTabID
    self.previousSiblingID = previousSiblingID
  }
}

extension Workspace {
  /// The applets this workspace shows: its own (Separate Profiles), else the shared set. A private workspace shows the
  /// shared set too.
  public var appletScope: AppletScope {
    !isPrivate && separateCookies ? .workspace(id) : .shared
  }

  /// The set this workspace's pages are pinned into, its applets added to and unpinned into: none for a private one
  /// (nothing it opens is kept; an applet unpinned there would take the shared profile's page into it).
  public var editableAppletScope: AppletScope? {
    isPrivate ? nil : appletScope
  }
}
