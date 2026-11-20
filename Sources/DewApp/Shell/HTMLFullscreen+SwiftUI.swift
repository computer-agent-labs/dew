import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of HTMLFullscreen (HTMLFullscreen.swift): kept apart so the AppKit twin compiles
// the rest without SwiftUI.

/// The fullscreen page: black backdrop, the page edge to edge (no radius, no margins).
struct HTMLFullscreenRootView: View {
  let tab: BrowserTab
  let state: HTMLFullscreenWindowState
  var titleDidChange: (String) -> Void = { _ in }
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    GeometryReader { proxy in
      ZStack(alignment: .topLeading) {
        Color.black
        if !state.isEnding {
          BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: CGRect(origin: .zero, size: proxy.size), cornerRadius: 0,
                          isFullscreenWindow: true, browserGeneration: tab.liveState.browserGeneration)
            .frame(width: proxy.size.width, height: proxy.size.height)
          PageTroubleOverlay(tab: tab, contentFrame: CGRect(origin: .zero, size: proxy.size))
            .frame(width: proxy.size.width, height: proxy.size.height)
          // The page's own cards (an alert, a question, its pop-up: `PageCards`) show over it here, where it is.
          PageCardsLayer(tabID: tab.id)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
    }
    .ignoresSafeArea()
    .preferredColorScheme(palette.resolvedColorScheme)
    .accessibilityIdentifier("htmlFullscreen")
    .onChange(of: tab.titleForWindow, initial: true) { _, title in titleDidChange(title) }
  }
}

extension HTMLFullscreenWindowController {
  /// The window's content: the page, full size (`HTMLFullscreenRootView`).
  static func makeRootView(tab: BrowserTab, state: HTMLFullscreenWindowState, app: AppState, window: NSWindow) -> NSView {
    let root = HTMLFullscreenRootView(tab: tab, state: state, titleDidChange: { [weak window] title in window?.title = title })
      .environment(app)
      .environment(app.palette)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    return hosting
  }
}
