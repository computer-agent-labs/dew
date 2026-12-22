import Foundation

/// A command per workspace, with the id `workspace.<uuid>`: it goes there. The person gives one a shortcut in the
/// workspace's settings, in Settings › Shortcuts or by asking Dew Agent, and it's saved, matched and synced as any
/// command's is (`ShortcutStore`, the `remap/<command id>` records): a workspace has the same id on every Mac.
/// Made at run time from the workspaces, as `UserCommands` are from the tweaks, so the registry stays Dew's own.
///
/// Every open workspace has one but an incognito one (its name and keys stay out of what's saved and synced) and the
/// tour's Playground. None has a key until it's given one, and none has a row in Lazy Search, which lists workspaces
/// itself.
@MainActor
public enum WorkspaceCommands {
  public nonisolated static let prefix = "workspace."

  public nonisolated static func id(_ workspaceID: UUID) -> CommandID { CommandID(prefix + workspaceID.uuidString) }

  public nonisolated static func workspaceID(of id: CommandID) -> UUID? {
    guard id.rawValue.hasPrefix(prefix) else { return nil }
    return UUID(uuidString: String(id.rawValue.dropFirst(prefix.count)))
  }

  public static func hasCommand(_ workspace: Workspace) -> Bool { !workspace.isPrivate && !workspace.isPlayground }

  /// The commands of the workspaces open now, in the sidebar's order.
  static func ids(_ library: BrowserLibrary?) -> [CommandID] {
    (library?.workspaces ?? []).filter(hasCommand).map { id($0.id) }
  }

  static func workspace(of id: CommandID, in library: BrowserLibrary?) -> Workspace? {
    guard let target = workspaceID(of: id) else { return nil }
    return library?.workspaces.first { $0.id == target && hasCommand($0) }
  }

  static func definition(for id: CommandID, in library: BrowserLibrary?) -> CommandDefinition? {
    guard let target = workspace(of: id, in: library)?.id else { return nil }
    return CommandDefinition(id) { inv in inv.context.goToWorkspace(target, opensNewPage: !inv.isAutomated) }
  }

  /// What Settings › Shortcuts, a clash and Dew Agent call it: "Go to Reading".
  static func title(of id: CommandID, in library: BrowserLibrary?) -> String? {
    workspace(of: id, in: library).map { "Go to \($0.displayTitle)" }
  }
}
