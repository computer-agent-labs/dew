import AppKit
import DewCore
import SwiftUI

/// Native error page:
/// 50 pt bold emoji in a 55 pt frame, 28 pt bold title, secondary `.title3.light` text (max width 600),
/// outer spacing 25 / title-text spacing 10, single action button, `.spring()` scale-in (0.01 → 1) + fade.
struct ErrorPageView: View {
  let tab: BrowserTab
  let error: LoadError

  @Environment(AppState.self) private var app
  @State private var seed = UInt64.random(in: .min ... .max)
  @State private var showContent = false

  private var content: ErrorPageContent? {
    ErrorPageContent.make(code: error.code, url: error.failedURL ?? tab.url,
                         canGoBack: app.runtime.canGoBack(tab), seed: seed)
  }

  var body: some View {
    VStack(spacing: 25) {
      if let content, showContent {
        ContentIconPrime(icon: .icon(content.icon), font: .system(size: 50).bold(), size: 55)

        VStack(spacing: 10) {
          Text(content.title)
            .font(.system(size: 28, weight: .bold))
            .multilineTextAlignment(.center)

          Text(content.text)
            .foregroundStyle(.secondary)
            .font(.title3.weight(.light))
            .multilineTextAlignment(.center)
            .frame(maxWidth: 600)
        }

        ContentNavigationButton(title: content.action.rawValue, style: tab.displayInSideView ? .mainAlt : .main,
                                fillSpace: false, action: performAction)
          .padding(.top, 10)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .onAppear { showContent = true }
    .scaleEffect(showContent ? 1 : 0.01)
    .opacity(showContent ? 1 : 0)
    .animationWrapper(.spring(), value: showContent)
    .accessibilityIdentifier("content.errorPage")
  }

  private func performAction() {
    guard let action = content?.action else { return }
    switch action {
    case .reload, .forceReload:
      app.runtime.reload(tab)
    case .editURL:
      app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
    case .goBack:
      app.runtime.goBack(tab)
    }
  }
}

/// Placeholder shown in the pane while the page lives in a mini-window: accent (main/side) @30 % on the page's
/// solid card (no blur, 2026-10-29: a blur only greyed a flat fill; the page's spot stays solid like a page);
/// pip / "Page open in mini-window" swap to pip.exit / "Bring back page" on hover with a soft pulse; click brings
/// the page back. Also while
/// the page is in its HTML fullscreen window: "Playing in full screen", click exits the fullscreen.
struct PoppedOutPlaceholderView: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  @State private var hovering = false

  private var color: Color { Color.secondary.opacity(hovering ? 0.8 : 0.4) }
  /// In its HTML fullscreen window rather than a mini-window: a click ends the fullscreen.
  private var fullscreen: Bool { tab.liveState.inFullscreenWindow }
  private var icon: String {
    if fullscreen { return hovering ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right" }
    return hovering ? "pip.exit" : "pip"
  }
  private var text: String {
    if fullscreen { return hovering ? "Exit full screen" : "Playing in full screen" }
    return hovering ? "Bring back page" : "Page open in mini-window"
  }

  var body: some View {
    ZStack {
      (tab.displayInSideView ? Color.accentSide : Color.accentMain).opacity(0.3)

      VStack(spacing: 5) {
        Image(systemName: icon)
          .scaleEffect(x: fullscreen ? 1 : -1)
          .font(.system(size: 30, weight: .medium))
          .foregroundStyle(color)
          .padding(10)
        Text(text)
          .font(.system(size: 20, weight: .medium))
          .foregroundStyle(color)
      }
      .contentPulsing(hovering, intensity: .soft)
      .animationWrapper(.easeInOut(duration: 0.3), value: hovering)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .onTapGesture {
      if fullscreen { app.runtime.browser(for: tab)?.exitFullscreen() } else { app.effects.returnFromMiniWindow(tab) }
    }
    .accessibilityIdentifier("content.poppedOutPlaceholder")
    .e2eFrame("content.poppedOutPlaceholder.\(tab.id.uuidString)")
  }
}
