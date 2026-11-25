import AppKit
import DewCore
import SwiftUI

/// Native error page:
/// 50 pt bold emoji in a 55 pt frame, 28 pt bold title, secondary `.title3.light` text (max width 600),
/// outer spacing 25 / title-text spacing 10, single action button, `.spring()` scale-in (0.01 → 1) + fade.
///
/// With no internet (−106) a second button, "🦝 Play Find the Raccoon", opens the game on its own page in Main
/// (`RaccoonGamePage`), from a main or a side page alike. The card itself never holds the game, and its retries are
/// left as they are: the page comes back in its own place whenever the internet does.
struct ErrorPageView: View {
  let tab: BrowserTab
  let error: LoadError

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var seed = UInt64.random(in: .min ... .max)
  @State private var showContent = false
  @State private var cardSize = CGSize.zero

  private var content: ErrorPageContent? {
    let url = error.failedURL ?? tab.url
    return ErrorPageContent.make(code: error.code, url: url, canGoBack: app.runtime.canGoBack(tab), seed: seed,
                                 noWayPast: app.runtime.certificateErrorHasNoWayPast(tab, url: url))
  }

  /// A WebKit page's card offers Chromium (`WebKitRouting.offersChromium`): the page's own menu can't open over the card.
  /// The tab's engine is read first so the card follows a switch.
  private var offersChromium: Bool {
    tab.liveState.pageEngine == .webkit && app.runtime.webKitRouting.offersChromium(onErrorOf: tab)
  }

  /// The card offers the game: no internet, and room for its button (`RaccoonGame.fits`).
  private var offersGame: Bool { RaccoonGame.offered(code: error.code) && RaccoonGame.fits(cardSize) }
  /// A small card offering the game (a split or side pane, down to 240×200 pt): smaller icon, text and gaps, so its
  /// two buttons fit under the text. Other cards keep the old page's sizes.
  private var compact: Bool { offersGame && (cardSize.height < 420 || cardSize.width < 360) }

  var body: some View {
    VStack(spacing: compact ? 10 : 25) {
      if let content, showContent {
        ContentIconPrime(icon: .icon(content.icon), font: .system(size: compact ? 30 : 50).bold(), size: compact ? 34 : 55)

        VStack(spacing: compact ? 4 : 10) {
          Text(content.title)
            .font(.system(size: compact ? 18 : 28, weight: .bold))
            .multilineTextAlignment(.center)

          Text(content.text)
            .foregroundStyle(.secondary)
            .font(compact ? .callout : .title3.weight(.light))
            .multilineTextAlignment(.center)
            .lineLimit(compact ? 3 : nil)
            .frame(maxWidth: 600)
        }

        // One set: every button as wide as the widest (each fills the stack, which is only as wide as its widest).
        VStack(spacing: compact ? 6 : 10) {
          ContentNavigationButton(title: content.action.rawValue, style: tab.displayInSideView ? .mainAlt : .main,
                                  action: performAction)
            .e2eFrame("content.errorPage.action")
          if offersGame {
            // Chrome has its dinosaur; Dew has raccoons.
            RaccoonPlayButton(fillSpace: true, offeredBy: tab)
          }
          if offersChromium {
            ContentNavigationButton(title: Self.openInChromium, style: .cancelOn(palette.background), action: openInChromium)
              .accessibilityIdentifier("content.errorPage.openInChromium")
              .e2eFrame("content.errorPage.openInChromium")
          }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.top, compact ? 0 : 10)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    // Pointer action: error-card-right-click
    .contextMenu {
      if offersChromium { Button(Self.openInChromium, action: openInChromium) }
    }
    .onAppear { showContent = true }
    .scaleEffect(showContent ? 1 : 0.01)
    .opacity(showContent ? 1 : 0)
    .animationWrapper(.spring(), value: showContent)
    .accessibilityIdentifier("content.errorPage")
    .e2eFrame("content.errorPage")
    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
  }

  static let openInChromium = "Open in Chromium"

  /// As the page menu's "Open in Chromium": saved for the site, and the failed address loads in Chromium.
  private func openInChromium() { app.runtime.webKitRouting.open(tab, in: .chromium) }

  private func performAction() {
    guard let action = content?.action else { return }
    switch action {
    case .reload:
      app.runtime.tryAgain(tab)
    case .forceReload:
      app.runtime.continuePastCertificate(tab, url: error.failedURL ?? tab.url)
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
