import DewCore
import SwiftUI

/// `.workspaceMoveView(target:)`: rows are the visible workspaces plus "Create new
/// workspace"; moving skips children whose parent is also being moved (they follow their parent), stacking undo for
/// the rest, then clears the selection.
struct WorkspaceMoveModalView: View {
  @Environment(\.commandEnvironment) private var env
  let target: ModalTarget

  @State private var createOptionID = UUID()

  /// Old `primary`: the selection's field is always primary; a single tab follows whether it's in the split view.
  private var primary: Bool {
    switch target {
    case .selection: return true
    case .tab(let id): return env?.context.tab(id).map { !$0.isInSideView } ?? true
    }
  }

  private var workspaces: [WorkspaceSummary] { env?.context.visibleWorkspaces ?? [] }

  private var options: [ModalOption] {
    workspaces.enumerated().map { index, workspace in
      ModalOption(title: workspace.title, icon: workspace.iconSpec, shortcutLabels: ["\(index + 1)"]) {
        moveTabs(to: workspace.id)
      }
    }
  }

  private func createOption(searchText: String) -> [ModalOption] {
    [ModalOption(id: createOptionID, title: "Create new workspace", icon: .symbol("plus"), applyCircleMask: false, shortcutLabels: ["+"]) {
      guard let env else { return }
      let newWorkspaceID: UUID?
      if searchText.isEmpty, let app = env.context as? AppState {
        // Named for its pages, never a throwaway quick workspace.
        let pages = rootIDs.compactMap { id in app.library.allTabs.first { $0.id == id } }
        app.actions.createWorkspace(movingIn: pages)
        env.context.selectedTabIDs = []
        return
      } else if searchText.isEmpty {
        return
      } else {
        let icon: String
        if let first = searchText.first, first.isLetter || first.isNumber {
          icon = "\(first.lowercased()).circle.fill"
        } else {
          icon = Self.favoriteEmoji.randomElement() ?? "🫥"
        }
        newWorkspaceID = env.context.createWorkspace(title: searchText, icon: icon, isPrivate: false, switchTo: true)
      }
      guard let newWorkspaceID else { return }
      moveTabs(to: newWorkspaceID)
    }]
  }

  /// The pages to move: those whose parent isn't moving too (they go with it).
  private var rootIDs: [UUID] {
    let ids = target.tabIDs
    return ids.filter { id in env?.context.tab(id)?.parentID.map { !ids.contains($0) } ?? true }
  }

  /// Old `moveToWorkspace`: skip children whose parent is also in the target set (they move with their parent).
  private func moveTabs(to workspaceID: UUID) {
    guard let env else { return }
    let ids = target.tabIDs
    for (index, tabID) in ids.enumerated() {
      if let parentID = env.context.tab(tabID)?.parentID, ids.contains(parentID) { continue }
      env.context.moveTab(tabID, toWorkspace: workspaceID, stackUndo: index > 0)
    }
    env.context.selectedTabIDs = []
  }

  var body: some View {
    ModalSearchList(fixedPlaceholder: "Move page to", iconName: "arrow.up.arrow.down", celebratingCompletion: true, primary: primary,
                    options: options, searchOptionsOverride: createOption)
  }

  /// Old `Emoji.favoriteEmojiChars`.
  private static let favoriteEmoji = [
    "🐵", "💼", "📖", "💻", "💬", "📆", "🧬", "❤️", "✉️", "🧭", "🦄", "🎲", "📈", "✅", "📝", "👀", "🥑", "🧠", "🚀", "😇",
  ]
}
