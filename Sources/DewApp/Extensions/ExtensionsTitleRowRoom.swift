import AppKit
import DewCore

extension ExtensionsSystem {
  /// The pill's extensions for the workspace in front (`ExtensionPillLayout`).
  func pillLayout(in workspaceID: UUID, maxInline: Int = .max) -> ExtensionPillLayout {
    let current = workspaceID == currentWorkspaceID
    return ExtensionPillLayout(pinned: model.shownPinnedExtensions(in: workspaceID).map(\.id), open: openExtensionID(in: workspaceID),
                               newlyInstalled: current ? model.newlyInstalledID : nil,
                               maxInline: maxInline, hasInstalled: !model.shown.isEmpty)
  }
}
