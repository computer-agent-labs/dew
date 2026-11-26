import DewCore
import SwiftUI

// The extensions UX (pinned icons + overflow + menus, manager, launcher, popups, install prompt) is the command-bar
// track's `ExtensionsSystem`; the shell hosts its views here and falls back to plain chrome when it isn't installed.

/// Workspace title row (above the first page): the pinned extensions (≤ 3 icons, ⋮ overflow when narrow).
struct ExtensionsTitleRowCluster: View {
  let workspace: Workspace
  let rowWidth: CGFloat
  let rowHovered: Bool
  var overflowMenu = true
  var inlineLimit: Int?
  @Environment(AppState.self) private var app

  var body: some View {
    if let extensions = app.extensions {
      extensions.titleRowCluster(workspaceID: workspace.id, rowWidth: rowWidth, rowHovered: rowHovered, overflowMenu: overflowMenu,
                                 inlineLimit: inlineLimit)
    }
  }
}

/// Workspace settings popover: its "Extensions" section (the workspace's extensions, pinned or not).
struct ExtensionsSettingsSlot: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app

  var body: some View {
    if let extensions = app.extensions { extensions.pinnedExtensionsSettings(workspaceID: workspace.id) }
  }
}

/// Right panel `.extensions` (manager) and `.modal(.extensionPopup)` (docked popup: ‹ Back · name · send to center).
struct ExtensionsSideSlot: View {
  let showsPopup: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    if let extensions = app.extensions {
      // The popup docked, or just gone back to its icon while the panel slides shut (`ExtensionsSystem.leavingSide`).
      if showsPopup && (extensions.sidePopupExtensionID != nil || extensions.leavingSide != nil) {
        extensions.sidePopupView()
      } else {
        extensions.managerView()
      }
    } else {
      VStack(spacing: 8) {
        Image(systemName: "puzzlepiece.extension.fill").font(.largeTitle).foregroundStyle(.secondary)
        Text("Extensions").font(.headline)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
