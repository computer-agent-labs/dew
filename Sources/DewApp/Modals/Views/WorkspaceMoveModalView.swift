import DewCore
import SwiftUI

/// `.workspaceMoveView(target:)`: rows are the visible workspaces plus "Create new
/// workspace"; moving skips children whose parent is also being moved (they follow their parent), stacking undo for
/// the rest, then clears the selection. A workspace created here from typed text then gets its emoji from Dew Agent
/// (the title stays).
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

  /// The pages are private: they only move to private workspaces, and the others only to normal ones
  /// (`BrowserActions.canMove`).
  private var movesPrivatePages: Bool {
    target.tabIDs.first.flatMap { env?.context.tab($0)?.isPrivate } ?? (env?.context.currentWorkspace?.isPrivate ?? false)
  }

  /// One of the tour's practice pages is among them: those stay in the Playground, so there's nowhere to offer.
  private var movesPracticePages: Bool {
    target.tabIDs.contains { PlaygroundPages.isPractice(env?.context.tab($0)?.url) }
  }

  private var workspaces: [WorkspaceSummary] {
    movesPracticePages ? [] : (env?.context.visibleWorkspaces ?? []).filter { $0.isPrivate == movesPrivatePages }
  }

  private var options: [ModalOption] {
    workspaces.enumerated().map { index, workspace in
      ModalOption(title: workspace.title, icon: workspace.iconSpec, shortcutLabels: ["\(index + 1)"]) {
        moveTabs(to: workspace.id)
      }
    }
  }

  private func createOption(searchText: String) -> [ModalOption] {
    if movesPracticePages { return [] }
    return [ModalOption(id: createOptionID, title: "Create new workspace", icon: .symbol("plus"), applyCircleMask: false, shortcutLabels: ["+"]) {
      guard let env else { return }
      let newWorkspaceID: UUID?
      if searchText.isEmpty, movesPrivatePages {
        newWorkspaceID = env.context.createPrivateWorkspace()
      } else if searchText.isEmpty, let app = env.context as? AppState {
        // Named for its pages, then by Dew Agent (no more throwaway quick workspaces).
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
        newWorkspaceID = env.context.createWorkspace(title: searchText, icon: icon, isPrivate: movesPrivatePages, switchTo: true)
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
    let before = env.context.undoChangeCount
    for tabID in ids {
      if let parentID = env.context.tab(tabID)?.parentID, ids.contains(parentID) { continue }
      env.context.moveTab(tabID, toWorkspace: workspaceID, stackUndo: env.context.undoChangeCount > before)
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
