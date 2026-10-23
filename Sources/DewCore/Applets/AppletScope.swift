import Foundation

/// Which set of applets a workspace shows (2026-09-30; by profile since 2026-10-23): the workspaces on a profile
/// share its set, signed in with that profile's cookies — Personal's (the shared set) or another profile's own. A private
/// workspace shows the shared set, only to open (2026-10-15; `Workspace.editableAppletScope`).
public enum AppletScope: Hashable, Sendable {
  case shared
  /// The applets of the profile with this id (`BrowserProfile`, never Personal), loaded in it. A profile adopted from a
  /// workspace with Separate Profiles has that workspace's id, so its set kept its key.
  case profile(UUID)

  /// The Chromium profile the scope's applets load in.
  public var engineProfile: ProfileKind {
    switch self {
    case .shared: return .shared
    case .profile(let id): return BrowserProfile.engineProfile(for: id)
    }
  }

  /// The profile whose set it is (nil: Personal's, the shared set).
  public var profileID: UUID? {
    switch self {
    case .shared: return nil
    case .profile(let id): return id
    }
  }

  /// The set of a profile (`Workspace.profileID`; nil: Personal, the shared set).
  public init(profileID: UUID?) {
    guard let profileID, profileID != BrowserProfile.personalID else { self = .shared; return }
    self = .profile(profileID)
  }

  /// As stored (`AppletRecord.scope`): nil for the shared set, else the profile's id.
  public var storageKey: String? {
    switch self {
    case .shared: return nil
    case .profile(let id): return id.uuidString
    }
  }

  public init?(storageKey: String?) {
    guard let storageKey else { self = .shared; return }
    guard let id = UUID(uuidString: storageKey) else { return nil }
    self = .profile(id)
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
  /// The applets this workspace shows: its profile's. A private workspace shows the shared set.
  public var appletScope: AppletScope {
    isPrivate ? .shared : AppletScope(profileID: profileID)
  }

  /// The set this workspace's pages are pinned into, its applets added to and unpinned into: none for a private one
  /// (nothing it opens is kept; an applet unpinned there would take the shared profile's page into it).
  public var editableAppletScope: AppletScope? {
    isPrivate ? nil : appletScope
  }
}
