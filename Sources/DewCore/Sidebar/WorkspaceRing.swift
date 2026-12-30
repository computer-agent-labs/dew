import Foundation

/// The workspaces one window steps through, round and round: the sidebar's swipes, ⌘↑ / ⌘↓ and the bottom bar's five all
/// read this one list, so the bar always shows where a step goes. The person's own, in their order, but the ones other
/// windows show. Agent hub is opened from the picker and is no stop on the way; while it's the one in front it stands
/// right after the workspace used last, so a step goes back to that one or on to the next.
@MainActor
public enum WorkspaceRing {
  /// How many the bottom bar shows on each side of the current one.
  public static let reach = 2

  /// For the window showing `current` (the active one or not).
  public static func workspaces(in library: BrowserLibrary, showing current: Workspace?) -> [Workspace] {
    var ring = library.visibleWorkspaces.filter { ws in
      !ws.isSpecial && (ws === current || (ws !== library.currentWorkspace && !library.isShownInOtherWindow(ws)))
    }
    guard let current, !ring.contains(where: { $0 === current }) else { return ring }
    let last = ring.enumerated().filter { $0.element.liveState.lastAccessed != nil }
      .max { $0.element.liveState.lastAccessed! < $1.element.liveState.lastAccessed! }?.offset
    ring.insert(current, at: last.map { $0 + 1 } ?? ring.endIndex)
    return ring
  }

  /// The workspace `k` steps from `index`, past an end round to the other. Two workspaces don't go round: the other one
  /// is on one side only, where its icon is.
  public static func stepped(_ ring: [Workspace], from index: Int, by k: Int) -> Workspace? {
    if ring.indices.contains(index + k) { return ring[index + k] }
    guard ring.count > 2 else { return nil }
    return ring[((index + k) % ring.count + ring.count) % ring.count]
  }

  /// The current workspace (0) and those up to `reach` steps either way, each once, at the offset a step there takes.
  /// With four, the far one is ahead.
  public static func around(_ current: Workspace?, in library: BrowserLibrary) -> [Int: Workspace] {
    let ring = workspaces(in: library, showing: current)
    guard let current, let index = ring.firstIndex(where: { $0 === current }) else { return [:] }
    var out: [Int: Workspace] = [:]
    for k in [0] + (1...reach).flatMap({ [$0, -$0] }) {
      guard let workspace = stepped(ring, from: index, by: k), !out.values.contains(where: { $0 === workspace }) else { continue }
      out[k] = workspace
    }
    return out
  }

  /// Those of `around`, left to right as the bottom bar shows them with room for all: every workspace there is, in the
  /// person's order, so a switch moves no icon; with more than the bar can show, by their steps from the current one.
  /// (Too narrow for all of them, `WorkspaceBarPlan` goes by the steps too.)
  public static func bar(_ current: Workspace?, in library: BrowserLibrary) -> [(offset: Int, workspace: Workspace)] {
    let steps = around(current, in: library).sorted { $0.key < $1.key }.map { (offset: $0.key, workspace: $0.value) }
    let ring = workspaces(in: library, showing: current)
    guard steps.count == ring.count else { return steps }
    return ring.compactMap { ws in steps.first { $0.workspace === ws } }
  }
}
