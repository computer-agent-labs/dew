import AppKit
import DewCore

// The twin's side of the other windows' SwiftUI roots (MiniWindows+SwiftUI.swift, HTMLFullscreen+SwiftUI.swift,
// QuickSearch+SwiftUI.swift, MiniWindowWorkspaceList+SwiftUI.swift). The windows, their controllers and their logic are
// today's; their contents are later surfaces, so for now each is an empty view (`TwinStub`).

extension MiniWindowController {
  func makeRootView(tab: BrowserTab) -> NSView {
    TwinMiniWindowRoot(app: app, controller: self, tab: tab)
  }
}

extension HTMLFullscreenWindowController {
  static func makeRootView(tab: BrowserTab, state: HTMLFullscreenWindowState, app: AppState, window: NSWindow) -> NSView {
    TwinHTMLFullscreenRoot(app: app, tab: tab, state: state, window: window)
  }
}

extension QuickSearchPanel {
  func makePanelView(system: CommandSystem, app: AppState, maxHeight: CGFloat, resized: @escaping @MainActor (CGSize) -> Void,
                     closed: @escaping @MainActor () -> Void) -> NSView {
    TwinQuickSearchPanelView(system: system, app: app, maxHeight: maxHeight, resized: resized, closed: closed)
  }
}

extension MiniWindowWorkspaceList {
  func makeListView(tab: BrowserTab, session: WorkspaceListSession) -> NSView {
    TwinWorkspaceList(app: app, tab: tab, session: session, go: { [weak self] workspace, remember in self?.go(workspace, remember: remember) },
                      cancel: { [weak self] in self?.close() })
  }
}

extension PermissionGuide {
  func content(of panel: NSPanel) -> NSView {
    TwinPermissionGuideContent.content(of: panel, guide: self)
  }
}

extension CommandSystem {
  /// Nothing to warm in the twin yet (the command bar is an M1 surface).
  func layOutLazySearchOnce(_ model: LazySearchModel) {}
}
