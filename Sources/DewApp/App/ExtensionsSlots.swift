import DewCore
import SwiftUI

// The extensions UX (pinned icons + overflow + menus, manager, launcher, popups, install prompt) is the command-bar
// track's `ExtensionsSystem`; the shell hosts its views here and falls back to plain chrome when it isn't installed. The
// pinned icons are in the main page's title pill (`TitleBarPill`, `ExtensionsSystem.pillCluster`).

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
      // The popup docked, or just gone back to its icon while the panel slides shut (`ExtensionsSystem.leavingSide`), or
      // going after its ‹ Back (`ExtensionsSystem.backClosing`): then the Extensions list shows over it, the same list
      // the Extensions slot shows, and the popup stays as it was (the same view, its page in it) at opacity 0, taking no
      // clicks and out of VoiceOver's tree, until a frame with the list was shown and its page closes
      // (`SidePopupBackCloser`).
      let closing = showsPopup && extensions.backClosing != nil
      let popup = showsPopup && (extensions.sidePopupExtensionID != nil || extensions.leavingSide != nil || closing)
      ZStack {
        if popup {
          extensions.sidePopupView()
            .opacity(closing ? 0 : 1)
            .allowsHitTesting(!closing)
            .accessibilityHidden(closing)
        }
        if !popup || closing {
          extensions.managerView()
            .onAppear { if closing { extensions.backListJoined() } }
        }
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
