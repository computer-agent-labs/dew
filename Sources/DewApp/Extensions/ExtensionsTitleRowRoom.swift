import AppKit
import DewCore

/// How much of a workspace title's row its pinned extensions take (`ExtensionTitleRowCluster`'s titles): no views, so the
/// AppKit twin's title counts them the same way.
extension ExtensionsSystem {
  /// Room the title's cluster takes besides its pinned icons: the open popup's icon of an extension that isn't pinned
  /// (now what a click on a settings tile shows), or a just-installed one's ghost; 29 pt each. The titles count it
  /// before the pinned icons, so a pinned icon gives way rather than the name.
  func titleExtraIconWidth(in workspaceID: UUID) -> CGFloat {
    // (A pinned one open while it gave way shows there too: `titleInlineLimit` counts it.)
    let temporary = openExtensionID(in: workspaceID).map { !model.isPinned($0, in: workspaceID) } ?? false
    let ghost = model.newlyInstalledID.map { workspaceID == currentWorkspaceID && !model.isPinned($0, in: workspaceID) && $0 != openExtensionID(in: workspaceID) } ?? false
    return CGFloat((temporary ? 1 : 0) + (ghost ? 1 : 0)) * 29
  }

  /// How many pinned icons a title shows, given how many `fit` beside its whole name: one fewer when a pinned extension
  /// that gave way is open, as its icon then shows beside them.
  func titleInlineLimit(fit: Int, in workspaceID: UUID) -> Int {
    let pinned = model.pinnedExtensions(in: workspaceID)
    var count = min(max(fit, 0), pinned.count, 3)
    if count > 0, let open = openExtensionID(in: workspaceID), let index = pinned.firstIndex(where: { $0.id == open }), index >= count {
      count -= 1
    }
    return count
  }
}

extension ExtensionsSystem {
  /// The pill's extensions for the workspace in front (`ExtensionPillLayout`).
  func pillLayout(in workspaceID: UUID) -> ExtensionPillLayout {
    let current = workspaceID == currentWorkspaceID
    return ExtensionPillLayout(pinned: model.pinnedExtensions(in: workspaceID).map(\.id), open: openExtensionID(in: workspaceID),
                               newlyInstalled: current ? model.newlyInstalledID : nil)
  }
}
