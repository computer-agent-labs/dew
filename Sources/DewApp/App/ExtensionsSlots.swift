import DewCore
import SwiftUI

/// The extensions UX (pinned icon strip + overflow + menus, manager side view, launcher, popup presentation, Web Store
/// install prompt) belongs to the command-bar track's `ExtensionsSystem`. The shell only reserves these slots; with no
/// provider installed they render nothing.
@MainActor
protocol ExtensionsUIProvider: AnyObject {
  /// Trailing accessory of the workspace title row (pinned extensions; ≤ 3 icons + overflow). `compact` = narrow sidebar.
  func titleRowAccessory(for workspace: Workspace, compact: Bool) -> AnyView
  /// Section at the bottom of the workspace settings popover (pinned-extensions grid).
  func workspaceSettingsSection(for workspace: Workspace) -> AnyView
  /// Right panel `.extensions` side view (the extensions manager).
  func managerView() -> AnyView
  /// Open / close an extension's action popup for the focused page (command bar, keyboard).
  func toggleActionPopup(_ extensionID: String)
}

/// Title-row slot: the provider's accessory, or nothing.
struct ExtensionsTitleRowSlot: View {
  let workspace: Workspace
  let compact: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    if let provider = app.extensionsUI { provider.titleRowAccessory(for: workspace, compact: compact) }
  }
}

/// Workspace settings popover slot.
struct ExtensionsSettingsSlot: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app

  var body: some View {
    if let provider = app.extensionsUI { provider.workspaceSettingsSection(for: workspace) }
  }
}

/// Right panel `.extensions` slot (placeholder until `ExtensionsSystem` is installed).
struct ExtensionsManagerSlot: View {
  @Environment(AppState.self) private var app

  var body: some View {
    if let provider = app.extensionsUI {
      provider.managerView()
    } else {
      VStack(spacing: 8) {
        Image(systemName: "puzzlepiece.extension.fill").font(.largeTitle).foregroundStyle(.secondary)
        Text("Extensions").font(.headline)
        Text("The extensions manager isn't installed in this build.").font(.callout).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
