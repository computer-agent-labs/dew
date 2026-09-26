import AppKit
import DewCore
import SwiftUI

/// HTML (element / video) fullscreen presentation. The engine keeps its ghost and
/// host windows out of fullscreen and only reports `BrowserState.isFullscreen`; the shell presents it the way WebKit's
/// `WebCoreFullScreenWindow` looks: the page fills the whole window with every piece of chrome hidden, and the
/// main window enters macOS full screen if it wasn't already (left again afterwards). Esc — or leaving window full
/// screen, switching away, ⌘W — calls `BrowserHandle.exitFullscreen()`.
extension AppState {
  /// A displayed main-window page that asked for HTML fullscreen (pop-out pages go full screen in their mini-window).
  var htmlFullscreenCandidate: BrowserTab? {
    [displayedPrimaryTab, displayedSecondaryTab].lazy.compactMap { $0 }
      .first { $0.liveState.isFullscreen && $0.liveState.miniWindowID == nil }
  }

  /// Enter / leave the presentation to match `htmlFullscreenCandidate`.
  func updateHTMLFullscreen() {
    let candidate = htmlFullscreenCandidate
    guard candidate !== htmlFullscreenTab else { return }
    if let previous = htmlFullscreenTab, previous !== candidate, previous.liveState.isFullscreen {
      // Switched away while the page was fullscreen: the page leaves fullscreen too.
      runtime.browser(for: previous)?.exitFullscreen()
    }
    htmlFullscreenTab = candidate
    syncEngineVisibility()
    guard let window = mainWindow else { return }
    if let candidate {
      if !isFullScreen && !htmlFullscreenOwnsWindowFullScreen {
        htmlFullscreenOwnsWindowFullScreen = true
        window.toggleFullScreen(nil)
      }
      window.makeFirstResponder(nil)
      runtime.browser(for: candidate)?.focusContent()
    } else if htmlFullscreenOwnsWindowFullScreen {
      htmlFullscreenOwnsWindowFullScreen = false
      if isFullScreen { window.toggleFullScreen(nil) }
    }
  }

  /// Leave HTML fullscreen (Esc, ⌘W, window leaving full screen).
  func exitHTMLFullscreen() {
    guard let tab = htmlFullscreenTab else { return }
    if tab.liveState.isFullscreen { runtime.browser(for: tab)?.exitFullscreen() }
  }

  /// The user took the window out of full screen while a page was fullscreen: the page follows.
  func windowWillExitFullScreenDuringHTMLFullscreen() {
    guard htmlFullscreenTab != nil else { return }
    htmlFullscreenOwnsWindowFullScreen = false
    exitHTMLFullscreen()
  }

  /// Esc exits HTML fullscreen (from the engine's key path; the command pipeline passes Esc through to the page).
  func handleHTMLFullscreenKey(_ event: NSEvent, from tab: BrowserTab?) -> Bool {
    guard event.type == .keyDown, event.keyCode == 53,
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          let tab, tab.liveState.isFullscreen else { return false }
    runtime.browser(for: tab)?.exitFullscreen()
    return true
  }
}

/// The fullscreen page: black backdrop, the page edge to edge (no radius, no margins).
struct HTMLFullscreenLayer: View {
  let tab: BrowserTab
  let size: CGSize

  var body: some View {
    ZStack(alignment: .topLeading) {
      Color.black
      PaneContent(tab: tab, contentFrame: CGRect(origin: .zero, size: size), cornerRadius: 0)
        .frame(width: size.width, height: size.height)
    }
    .frame(width: size.width, height: size.height)
    .accessibilityIdentifier("htmlFullscreen")
  }
}
