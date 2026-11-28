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
  @State private var cardSize = CGSize.zero

  private var content: ErrorPageContent? {
    if let local {
      return ErrorPageContent(icon: "💤", title: local.title, text: local.text, action: .reload)
    }
    let url = error.failedURL ?? tab.url
    return ErrorPageContent.make(code: error.code, url: url, canGoBack: app.runtime.canGoBack(tab), seed: seed,
                                 noWayPast: app.runtime.certificateErrorHasNoWayPast(tab, url: url))
  }

  /// A page served from this Mac whose connection was refused: its server isn't running. Names the project that last
  /// served it when Dew remembers one.
  /// With "Show the project behind local pages" off, Dew's usual card, with no port check (2026-11-24).
  private var localAddress: LocalAddress? {
    guard error.code == ErrorPageContent.NetError.connectionRefused, app.localProjects.isOn else { return nil }
    return LocalAddress(error.failedURL ?? tab.url)
  }

  private var local: LocalProjectCopy.Refused? {
    localAddress.map { LocalProjectCopy.refused($0, remembered: app.localProjects.remembered(for: error.failedURL ?? tab.url)) }
  }

  /// A WebKit page's card offers Chromium (`WebKitRouting.offersChromium`): the page's own menu can't open over the card.
  /// The tab's engine is read first so the card follows a switch.
  private var offersChromium: Bool {
    tab.liveState.pageEngine == .webkit && app.runtime.webKitRouting.offersChromium(onErrorOf: tab)
  }

  /// The card offers the game: no internet, and room for its button (`RaccoonGame.fits`).
  private var offersGame: Bool {
    RaccoonGame.offered(code: error.code, inMiniWindow: tab.liveState.miniWindowID != nil) && RaccoonGame.fits(cardSize)
  }
  /// A small card offering the game (a split or side pane, down to 240×200 pt): smaller icon, text and gaps, so its
  /// two buttons fit under the text. Other cards keep the old page's sizes.
  private var compact: Bool { offersGame && (cardSize.height < 420 || cardSize.width < 360) }

  var body: some View {
    // A refused local page with a project: Open in the person's terminal (and Copy its command) in place of the action.
    // A refused local page: the server Dew runs for it (coming up, or ended), Start with its own script, or Open in the
    // person's terminal (and Copy its command), in place of the action.
    let failed = error.failedURL ?? tab.url
    let run = local == nil ? nil : app.localProjects.serverRun(for: failed)
    let plan = local == nil || run != nil ? nil : app.localProjects.startPlan(for: failed)
    let folder = local?.folder
    ErrorCardView(content: content, compact: compact, mainStyle: tab.displayInSideView ? .mainAlt : .main,
                  showsAction: run == nil && plan == nil && folder == nil, perform: perform) {
      if let run {
        // Dew started it: it's coming up (the page loads when its port answers), or it ended.
        Text(DevServerLogDrawer.status(run, starting: true))
          .font(.callout).foregroundStyle(.secondary)
          .accessibilityIdentifier("content.errorPage.serverStatus")
        ContentNavigationButton(title: run.isRunning ? "Show log" : "Start again", style: tab.displayInSideView ? .mainAlt : .main) {
          if run.isRunning { app.localProjects.servers.drawers.insert(tab.id) } else { app.localProjects.restart(run.folder, toasts: app.toasts) }
        }
        .accessibilityIdentifier("content.errorPage.serverAction")
        .e2eFrame("content.errorPage.serverAction")
      } else if let plan {
        // Its own script in its folder, the first time after the person sees the command.
        DevServerStartButton(plan: plan, tab: tab) { start in
          VStack(spacing: compact ? 6 : 10) {
            ContentNavigationButton(title: "Start", style: tab.displayInSideView ? .mainAlt : .main, action: start)
              .accessibilityIdentifier("content.errorPage.start")
              .e2eFrame("content.errorPage.start")
            if let command = local?.command {
              ContentNavigationButton(title: "Copy “\(command)”", style: .cancelOn(palette.background)) { copy(command) }
                .accessibilityIdentifier("content.errorPage.copyCommand")
                .e2eFrame("content.errorPage.copyCommand")
            }
          }
        }
        .frame(maxWidth: 360)
      } else if let folder {
        // The project's folder in the person's terminal; its command to paste there.
        ContentNavigationButton(title: "Open in \(terminalName)", style: tab.displayInSideView ? .mainAlt : .main) {
          openTerminal(folder)
        }
        .accessibilityIdentifier("content.errorPage.openTerminal")
        .e2eFrame("content.errorPage.openTerminal")
        if let command = local?.command {
          ContentNavigationButton(title: "Copy “\(command)”", style: .cancelOn(palette.background)) { copy(command) }
            .accessibilityIdentifier("content.errorPage.copyCommand")
            .e2eFrame("content.errorPage.copyCommand")
        }
      }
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
    // Pointer action: error-card-right-click
    .contextMenu {
      if offersChromium { Button(Self.openInChromium, action: openInChromium) }
    }
    .accessibilityIdentifier("content.errorPage")
    .e2eFrame("content.errorPage")
    .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
    // A local page's server isn't running: its project button says so (`LocalProjects.refused`), and the page's retry
    // goes the moment its port answers (a connect to the loopback port each second while this card shows, half an hour
    // at most), through the error card's own retries (`ErrorAutoRetry.retryNow`), as when the connection comes back.
    .task(id: localAddress) {
      guard let address = localAddress else { return }
      app.localProjects.refused(error.failedURL ?? tab.url)
      guard address.isLoopback || address.host.hasSuffix(".localhost") else { return }
      let port = address.port
      for _ in 0..<1800 {
        try? await Task.sleep(for: .seconds(1))
        if Task.isCancelled { return }
        app.localProjects.portChecks += 1
        let up = await Task.detached(priority: .utility) { PortProbe.isListening(port: port) }.value
        if Task.isCancelled { return }
        guard up else { continue }
        // A page the retries don't follow (none started yet): its own reload, once.
        if !app.runtime.errorRetry.tracks(tab.id) { app.runtime.reload(tab); return }
        app.runtime.errorRetry.retryNow(tab.id)
      }
    }
  }

  private var terminalName: String {
    ProjectApps.preferred(ProjectApps.terminals, key: ProjectApps.terminalKey, defaults: app.services.machineDefaults)?.name ?? "Terminal"
  }

  private func openTerminal(_ folder: URL) {
    let defaults = app.services.machineDefaults
    guard let terminal = ProjectApps.preferred(ProjectApps.terminals, key: ProjectApps.terminalKey, defaults: defaults) else { return }
    ProjectApps.open(folder, with: terminal, key: ProjectApps.terminalKey, defaults: defaults)
  }

  private func copy(_ command: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(command, forType: .string)
    app.toasts.post(Toast(title: "Copied command", text: command, icon: "doc.on.doc", iconColorRole: .accent))
  }

  static let openInChromium = "Open in Chromium"

  /// As the page menu's "Open in Chromium": saved for the site, and the failed address loads in Chromium.
  private func openInChromium() { app.runtime.webKitRouting.open(tab, in: .chromium) }

  private func perform(_ action: ErrorPageContent.Action) {
    switch action {
    case .reload:
      app.runtime.tryAgain(tab)
    case .continueAnyway:
      app.runtime.continuePastCertificate(tab, url: error.failedURL ?? tab.url)
    case .editURL:
      app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
    case .goBack, .backToSafety:
      app.runtime.goBack(tab)
    }
  }
}

/// A Peek's or pop-up's certificate warning, over its card (they have no page of their own to show one): a page's
/// warning, whose Go back goes back in the Peek or, with nowhere to go, closes it (back to the page under it), so it
/// always says Go back.
struct PopupCertificateWarningView: View {
  let handle: any BrowserHandle
  let error: LoadError

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var seed = UInt64.random(in: .min ... .max)

  private var content: ErrorPageContent? {
    ErrorPageContent.make(code: error.code, url: error.failedURL, canGoBack: true, seed: seed,
                          noWayPast: app.runtime.certificateErrorHasNoWayPast(handle, url: error.failedURL))
  }

  var body: some View {
    ErrorCardView(content: content, compact: true, mainStyle: .main, perform: perform) { EmptyView() }
      .background(palette.background)
      .accessibilityIdentifier("content.errorPage")
      .e2eFrame("content.errorPage")
  }

  private func perform(_ action: ErrorPageContent.Action) {
    switch action {
    case .continueAnyway: app.runtime.continuePastCertificate(handle, url: error.failedURL)
    default: app.runtime.leaveCertificateWarning(handle)
    }
  }
}

/// The error card's look: icon, title, text and its buttons,
/// every one as wide as the widest; a certificate warning's Continue anyway the quiet one under the main button.
struct ErrorCardView<Extra: View>: View {
  let content: ErrorPageContent?
  let compact: Bool
  let mainStyle: ContentNavigationButton.Style
  /// The main action's button; off when `extra` puts others in its place (a refused local page's Open in Terminal).
  var showsAction = true
  let perform: (ErrorPageContent.Action) -> Void
  @ViewBuilder let extra: () -> Extra

  @Environment(Palette.self) private var palette
  @State private var showContent = false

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
          if showsAction {
            ContentNavigationButton(title: content.action.rawValue, style: mainStyle) { perform(content.action) }
              .e2eFrame("content.errorPage.action")
          }
          if let proceed = content.proceed {
            ContentNavigationButton(title: proceed.rawValue, style: .cancelOn(palette.background)) { perform(proceed) }
              .accessibilityIdentifier("content.errorPage.proceed")
              .e2eFrame("content.errorPage.proceed")
          }
          extra()
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.top, compact ? 0 : 10)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .onAppear { showContent = true }
    .scaleEffect(showContent ? 1 : 0.01)
    .opacity(showContent ? 1 : 0)
    .animationWrapper(.spring(), value: showContent)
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
