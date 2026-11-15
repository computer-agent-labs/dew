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
  /// Lays a command bar out once, detached from any window (`warmUpLazySearchViews`; CommandSystem+SwiftUI.swift's
  /// `layOutLazySearchOnce`): the bar built at its width, its rows and their glyphs drawn, so the first ⌘T doesn't pay
  /// AppKit's first-use costs (fonts, symbol images, the text field, the glass) on top of its own.
  func layOutLazySearchOnce(_ model: LazySearchModel) {
    guard let app = env.context as? AppState else { return }
    let view = TwinLazySearch(system: self, app: app, model: model, sessionID: nil, isWarmUp: true)
    let width = ModalLayout.dimensions(for: .lazySearch(LazySearchRequest())).width ?? 822
    view.frame = CGRect(x: 0, y: 0, width: width, height: 600)
    view.layoutSubtreeIfNeeded()
    view.frame.size.height = view.fittingHeight
    view.layoutSubtreeIfNeeded()
    view.display()
    view.dismantle()
  }
}
