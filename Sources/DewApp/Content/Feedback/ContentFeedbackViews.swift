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

/// Placeholder shown in the pane while the page lives in a mini-window:
/// accent (main/side) @30 % over a blurred background; pip / "Page open in
/// mini-window" swap to pip.exit / "Bring back page" on hover with a soft pulse; click brings the page back.
struct PoppedOutPlaceholderView: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app
  @State private var hovering = false

  private var color: Color { Color.secondary.opacity(hovering ? 0.8 : 0.4) }

  var body: some View {
    ZStack {
      (tab.displayInSideView ? Color.accentSide : Color.accentMain).opacity(0.3)
      ContentVisualEffect()

      VStack(spacing: 5) {
        Image(systemName: hovering ? "pip.exit" : "pip")
          .scaleEffect(x: -1)
          .font(.system(size: 30, weight: .medium))
          .foregroundStyle(color)
          .padding(10)
        Text(hovering ? "Bring back page" : "Page open in mini-window")
          .font(.system(size: 20, weight: .medium))
          .foregroundStyle(color)
      }
      .contentPulsing(hovering, intensity: .soft)
      .animationWrapper(.easeInOut(duration: 0.3), value: hovering)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .onTapGesture { app.effects.miniWindows.close(tabID: tab.id) }
    .accessibilityIdentifier("content.poppedOutPlaceholder")
  }
}
