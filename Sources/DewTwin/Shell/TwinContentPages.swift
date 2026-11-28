import AppKit
import DewCore

/// The native error page (Content/Feedback/ContentFeedbackViews.swift's `ErrorPageView`, in AppKit): the 50 pt bold
/// emoji in a 55 pt frame, 25 pt above the 28 pt bold title, 10 pt above the secondary title-3 light text (at most 600
/// wide), the one button 25 + 10 pt under it; on the palette's background below the band; it springs in from 1 % and
/// fades in (`.spring()`) when it appears.
///
/// With no internet (−106) and room for it (`RaccoonGame.fits`, 240×200 pt) a second button under the first, "🦝 Play Find
/// the Raccoon" (`TwinRaccoonPlayButton`), opens the game on its own page in Main. A small card offering it (under 420 pt
/// high or 360 pt wide) is compact: the emoji 30 pt in 34, 10 pt above the 18 pt title, 4 pt above the callout text (at
/// most 3 lines), the buttons 10 pt under it and 6 pt apart (10 apart, 10 + 25 pt under the text, otherwise).
///
/// A WebKit page that failed to load (`WebKitRouting.offersChromium`, read with the tab's engine first so the card follows
/// a switch) adds "Open in Chromium" under them (quiet: cancel on the frame's background), and the card's right-click menu
/// has the same item: the page's own menu can't open over the card. The buttons are one set, every one as wide as the
/// widest (today's `.fixedSize` stack of buttons that fill it), each title centred in it.
///
/// A certificate error is the warning (Chrome's committed interstitials): Go back (Edit Link with nowhere to go) and,
/// under it, a quiet "Continue anyway" (`ErrorPageContent.proceed`, cancel on the frame's background) that lets the
/// host's certificate through on the next load (`TabRuntime.continuePastCertificate`); on a host that only allows secure
/// connections (HSTS, `certificateErrorHasNoWayPast`) it has Go back only and the line saying why. Its buttons follow
/// the page's history as today's do (`canGoBack` is read again when it changes: Chromium says it after the error).
///
/// Over a Peek's or pop-up's page (`popup`, today's `PopupCertificateWarningView`) it acts on that page: Go back goes back
/// in it or, with nowhere to go, closes it (`TabRuntime.leaveCertificateWarning`), so it always says Go back; the card
/// offers neither the game nor Chromium there.
///
/// A refused page served from this Mac names the project that last served it, with Open in
/// the person's terminal and Copy its command, and loads by itself the moment its port answers (a connect each second
/// while the card shows, half an hour at most, through the error card's own retries). With "Show the project behind local
/// pages" off, the usual card and no port check.
@MainActor
final class TwinErrorPage: NSView {
  private let app: AppState
  let tab: BrowserTab
  let error: LoadError
  /// The Peek or pop-up whose warning it is, over that page; nil for the page's own card.
  private let popup: (any BrowserHandle)?
  private let seed = UInt64.random(in: .min ... .max)
  private let column = TwinSettingsPage.Flipped()  // top-down, as the layout below places it
  private let emoji = TwinLabel(labelWithString: "")
  private let title = TwinWrapLabel(wrappingLabelWithString: "")
  private let text = TwinWrapLabel(wrappingLabelWithString: "")
  private var button: TwinContentNavigationButton
  /// A certificate warning's quiet "Continue anyway" (`ErrorPageContent.proceed`), while the content has one.
  private var proceed: TwinContentNavigationButton?
  /// What the content depends on that can change while the card is up: whether the page has history to go back to.
  private var historyObservation: TwinObservation?
  /// "🦝 Play Find the Raccoon", while the card offers the game (`offersGame`).
  private var play: TwinContentNavigationButton?
  /// "Open in Chromium", while the card offers it (`offersChromium`).
  private var chromium: TwinContentNavigationButton?
  /// Today's `offersChromium`, read in its observation: `layout()` reads only this (port rule 1).
  private var offersChromium = false
  private var chromiumObservation: TwinObservation?
  /// The card's area under the band (today's `ErrorPageView` frame, `content.errorPage`), for E2E.
  private let cardArea = TwinErrorPageArea()
  private var content: ErrorPageContent?
  /// A local page's refused load (`ErrorPageView.localAddress`), with the project remembered for it.
  private let localAddress: LocalAddress?
  private let local: LocalProjectCopy.Refused?
  /// Copy "<command>", under Open in Terminal.
  private var copyCommand: TwinContentNavigationButton?
  /// The port's watch while the card shows.
  private var portWatch: Task<Void, Never>?
  /// What the local card offers (slice 2): Open in Terminal, Start (its plan), or the server Dew started for it.
  private enum LocalMode: Equatable {
    case terminal
    case start(DevServerPlan)
    case server(UUID, DevServers.Phase)
  }
  private var localMode: LocalMode = .terminal
  private var localObservation: TwinObservation?
  /// Start, its agreement under it while it asks, and Dew's server's state with Show log or Start again.
  private var startButton: TwinContentNavigationButton?
  private var agreement: TwinDevServerAgreement?
  private var asking = false
  private var serverStatus: TwinLabel?
  private var serverAction: TwinContentNavigationButton?
  /// The palette's background, read in its observation: `layout()` reads only this (port rule 1).
  private var background: NSColor
  private var observation: TwinObservation?
  var topInset: CGFloat = 0 { didSet { if topInset != oldValue { needsLayout = true } } }

  /// `popup`: the warning of that Peek's or pop-up's page (`tab` is the page it's over). It shows at once there, without
  /// the spring in: over a Peek its spring was seen to stop at its first frames (a known difference from today's).
  init(app: AppState, tab: BrowserTab, error: LoadError, popup: (any BrowserHandle)? = nil) {
    self.app = app
    self.tab = tab
    self.error = error
    self.popup = popup
    let url = error.failedURL ?? tab.url
    localAddress = popup == nil && error.code == ErrorPageContent.NetError.connectionRefused && app.localProjects.isOn
      ? LocalAddress(url) : nil
    local = localAddress.map { LocalProjectCopy.refused($0, remembered: app.localProjects.remembered(for: url)) }
    content = local.map { Self.content($0) } ?? Self.content(app: app, tab: tab, error: error, popup: popup, seed: seed)
    // The project's folder in the person's terminal (with its command to paste there), in place of the card's action.
    let terminal = local?.folder == nil ? nil
      : ProjectApps.preferred(ProjectApps.terminals, key: ProjectApps.terminalKey, defaults: app.services.machineDefaults)?.name ?? "Terminal"
    button = TwinContentNavigationButton(app: app, title: terminal.map { "Open in \($0)" } ?? content?.action.rawValue ?? "",
                                         style: Self.mainStyle(tab: tab, popup: popup))
    background = app.palette.background
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
      guard let self else { return }
      self.background = self.app.palette.background
      // The quiet button is on the frame's background (`.cancelOn(palette.background)`).
      self.play?.style = .cancelOn(self.background)
      self.proceed?.style = .cancelOn(self.background)
      self.copyCommand?.style = .cancelOn(self.background)
      self.chromium?.style = .cancelOn(self.background)
      self.needsLayout = true
    })
    offersChromium = popup == nil && Self.chromiumOffered(app: app, tab: tab)
    chromiumObservation = TwinObservation(value: { [weak app, weak tab] () -> Bool in
      guard let app, let tab else { return false }
      return TwinErrorPage.chromiumOffered(app: app, tab: tab)
    }, changed: { [weak self] _ in
      guard let self else { return }
      self.offersChromium = self.popup == nil && Self.chromiumOffered(app: self.app, tab: self.tab)
      self.needsLayout = true
    })
    column.wantsLayer = true
    addSubview(column)
    emoji.font = .systemFont(ofSize: 50, weight: .bold)
    emoji.alignment = .center
    title.font = .systemFont(ofSize: 28, weight: .bold)
    title.alignment = .center
    text.font = .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .light)
    text.alignment = .center
    for view in [emoji, title, text, button] as [NSView] { column.addSubview(view) }
    if local != nil {
      localMode = readLocalMode()
      localObservation = TwinObservation(value: { [weak self] in self?.readLocalMode() }, changed: { [weak self] _ in
        guard let self else { return }
        let mode = self.readLocalMode()
        guard mode != self.localMode else { return }
        if case .start = mode {} else { self.asking = false }
        self.localMode = mode
        self.applyLocalMode()
      })
    }
    defer { if local != nil { applyLocalMode() } }
    wireButton()
    if let command = local?.command, local?.folder != nil {
      let copy = TwinContentNavigationButton(app: app, title: "Copy “\(command)”", style: .cancelOn(background))
      copy.action = { [weak self] in self?.copy(command) }
      copy.setAccessibilityIdentifier("content.errorPage.copyCommand")
      E2EViewFramesTwin.tag(copy, "content.errorPage.copyCommand")
      column.addSubview(copy)
      copyCommand = copy
    }
    showProceed()
    if popup == nil {
      historyObservation = TwinObservation(value: { [weak app, weak tab] () -> Bool in
        guard let app, let tab else { return false }
        return app.runtime.canGoBack(tab)
      }, changed: { [weak self] _ in self?.contentChanged() })
    }
    setAccessibilityIdentifier("content.errorPage")
    if popup == nil { E2EViewFramesTwin.tag(self, "content.errorPage.\(tab.id.uuidString)") }
    addSubview(cardArea, positioned: .below, relativeTo: column)
    E2EViewFramesTwin.tag(cardArea, "content.errorPage")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Today's `ErrorPageView` sets `content.errorPage` on a container that isn't an element: each element in it carries the id
  /// (`TwinAccessibility.identified`).
  override func accessibilityChildren() -> [Any]? {
    TwinAccessibility.identified(accessibilityIdentifier(), super.accessibilityChildren() ?? [])
  }

  override var isFlipped: Bool { true }

  private var appeared = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      portWatch?.cancel()
      portWatch = nil
    } else if portWatch == nil, localAddress != nil {
      watchPort()
    }
    guard window != nil, !appeared else { return }
    appeared = true
    guard popup == nil else { return }
    layoutSubtreeIfNeeded()
    guard let layer = column.layer, let motion = AnimationPolicy.app(.spring) else { return }
    // Scaled about its middle from 1 %, faded in.
    let mid = CGPoint(x: column.bounds.midX, y: column.bounds.midY)
    let small = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-mid.x, -mid.y, 0), CATransform3DMakeScale(0.01, 0.01, 1)),
                                    CATransform3DMakeTranslation(mid.x, mid.y, 0))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = small
    layer.opacity = 0
    CATransaction.commit()
    TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), animation: motion)
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
  }

  static let openInChromium = "Open in Chromium"

  /// What the card says, as today's `ErrorPageView` (or, over a Peek or pop-up, `PopupCertificateWarningView`) makes it.
  private static func content(app: AppState, tab: BrowserTab, error: LoadError, popup: (any BrowserHandle)?,
                              seed: UInt64) -> ErrorPageContent? {
    if let popup {
      return ErrorPageContent.make(code: error.code, url: error.failedURL, canGoBack: true, seed: seed,
                                   noWayPast: app.runtime.certificateErrorHasNoWayPast(popup, url: error.failedURL))
    }
    let url = error.failedURL ?? tab.url
    return ErrorPageContent.make(code: error.code, url: url, canGoBack: app.runtime.canGoBack(tab), seed: seed,
                                 noWayPast: app.runtime.certificateErrorHasNoWayPast(tab, url: url))
  }

  /// A refused local page's card: the project it names (today's `ErrorPageView.content` with `local`).
  private static func content(_ local: LocalProjectCopy.Refused) -> ErrorPageContent {
    ErrorPageContent(icon: "💤", title: local.title, text: local.text, action: .reload)
  }

  /// The side view's accent for its page's card; a Peek's or pop-up's warning keeps the main one, as today's.
  private static func mainStyle(tab: BrowserTab, popup: (any BrowserHandle)?) -> TwinContentNavigationButton.Style {
    popup == nil && tab.displayInSideView ? .mainAlt : .main
  }

  /// The page's history changed under the card (Go back or Edit Link): its content again, and its buttons with it.
  private func contentChanged() {
    let next = local.map { Self.content($0) } ?? Self.content(app: app, tab: tab, error: error, popup: popup, seed: seed)
    guard next != content else { return }
    let mainChanged = next?.action != content?.action
    content = next
    if mainChanged {
      button.removeFromSuperview()
      button = TwinContentNavigationButton(app: app, title: content?.action.rawValue ?? "", style: Self.mainStyle(tab: tab, popup: popup))
      column.addSubview(button)
      wireButton()
    }
    showProceed()
    needsLayout = true
  }

  private func wireButton() {
    if let folder = local?.folder {
      button.action = { [weak self] in self?.openTerminal(folder) }
      button.setAccessibilityIdentifier("content.errorPage.openTerminal")
      E2EViewFramesTwin.tag(button, "content.errorPage.openTerminal")
      return
    }
    let action = content?.action
    button.action = { [weak self] in if let action { self?.perform(action) } }
    E2EViewFramesTwin.tag(button, "content.errorPage.action")
  }

  /// Dew's server for the project (the refused page says it's coming up, or it ended), else Start with its plan, else
  /// the terminal.
  private func readLocalMode() -> LocalMode {
    let url = error.failedURL ?? tab.url
    if let run = app.localProjects.serverRun(for: url) { return .server(run.id, run.phase) }
    if let plan = app.localProjects.startPlan(for: url) { return .start(plan) }
    return .terminal
  }

  /// The local card's buttons for its mode, made again when it changes (`ErrorPageView`'s branches).
  private func applyLocalMode() {
    startButton?.removeFromSuperview(); startButton = nil
    agreement?.removeFromSuperview(); agreement = nil
    serverStatus?.removeFromSuperview(); serverStatus = nil
    serverAction?.removeFromSuperview(); serverAction = nil
    let url = error.failedURL ?? tab.url
    switch localMode {
    case .terminal:
      break
    case .start(let plan):
      let start = TwinContentNavigationButton(app: app, title: "Start", style: tab.displayInSideView ? .mainAlt : .main)
      start.action = { [weak self] in self?.start(plan) }
      start.setAccessibilityIdentifier("content.errorPage.start")
      E2EViewFramesTwin.tag(start, "content.errorPage.start")
      column.addSubview(start)
      startButton = start
      if asking {
        let made = TwinDevServerAgreement(app: app, plan: plan, keeps: app.localProjects.servers.keepsOnQuit,
                                          run: { [weak self] in self?.run(plan) }, cancel: { [weak self] in
          self?.changeAsking(false)
        })
        column.addSubview(made)
        agreement = made
      }
    case .server:
      guard let run = app.localProjects.serverRun(for: url) else { break }
      let status = TwinLabel(labelWithString: DevServerLook.status(run, starting: true))
      status.font = .preferredFont(forTextStyle: .callout)
      status.textColor = .secondaryLabelColor
      status.alignment = .center
      status.setAccessibilityIdentifier("content.errorPage.serverStatus")
      column.addSubview(status)
      serverStatus = status
      let action = TwinContentNavigationButton(app: app, title: run.isRunning ? "Show log" : "Start again", style: tab.displayInSideView ? .mainAlt : .main)
      let folder = run.folder
      let running = run.isRunning
      action.action = { [weak self] in
        guard let self else { return }
        if running { self.app.localProjects.servers.drawers.insert(self.tab.id) } else { self.app.localProjects.restart(folder, toasts: self.app.toasts) }
      }
      action.setAccessibilityIdentifier("content.errorPage.serverAction")
      E2EViewFramesTwin.tag(action, "content.errorPage.serverAction")
      column.addSubview(action)
      serverAction = action
    }
    needsLayout = true
  }

  /// Start (`DevServerStartButton`): runs at once what the person agreed to before, else shows what runs and asks.
  private func start(_ plan: DevServerPlan) {
    if app.localProjects.servers.memory.hasAgreed(plan.agreement, in: plan.folder.path) {
      run(plan)
    } else {
      changeAsking(true)
    }
  }

  /// Start's agreement shown or put away as today's `DevServerStartButton` does it
  /// (`.animationWrapper(.easeOut(duration: 0.2), value: asking)`): the set widens or narrows and moves on that curve,
  /// and the agreement fades in or out (its `.transition(.opacity)`).
  private func changeAsking(_ value: Bool) {
    let motion = AnimationPolicy.app(.easeOut(duration: 0.2))
    let kept: [NSView] = ([column, copyCommand] as [NSView?]).compactMap { $0 }
    let before = kept.map(\.frame)
    let startBefore = startButton?.frame
    let leaving = value ? nil : agreement
    if leaving != nil { agreement = nil }
    asking = value
    applyLocalMode()
    layoutSubtreeIfNeeded()
    if let leaving { TwinLayerMotion.fadeOut(leaving, animation: motion) }
    guard motion != nil else { return }
    func glide(_ view: NSView, from old: CGRect) {
      let new = view.frame
      guard new != old else { return }
      view.wantsLayer = true
      view.frame = old
      TwinLayerMotion.set(view, frame: new, animation: motion)
    }
    for (view, old) in zip(kept, before) { glide(view, from: old) }
    // Start is made again for the mode (`applyLocalMode`): the new one comes from where the old one was.
    if let start = startButton, let startBefore { glide(start, from: startBefore) }
    if value, let agreement { TwinLayerMotion.fadeIn(agreement, animation: motion) }
  }

  private func run(_ plan: DevServerPlan) {
    asking = false
    app.localProjects.start(plan, from: tab, toasts: app.toasts)
    applyLocalMode()
  }

  /// The local page's server isn't running: its project button says so (`LocalProjects.refused`), and the page's retry
  /// goes the moment its port answers (a connect to the loopback port each second, half an hour at most), through the
  /// error card's own retries (`ErrorAutoRetry.retryNow`), as when the connection comes back.
  private func watchPort() {
    guard let address = localAddress else { return }
    let url = error.failedURL ?? tab.url
    app.localProjects.refused(url)
    guard address.isLoopback || address.host.hasSuffix(".localhost") else { return }
    let port = address.port
    portWatch = Task { [weak self] in
      for _ in 0..<1800 {
        try? await Task.sleep(for: .seconds(1))
        guard let self, !Task.isCancelled else { return }
        self.app.localProjects.portChecks += 1
        let up = await Task.detached(priority: .utility) { PortProbe.isListening(port: port) }.value
        if Task.isCancelled { return }
        guard up else { continue }
        // A page the retries don't follow (none started yet): its own reload, once.
        if !self.app.runtime.errorRetry.tracks(self.tab.id) { self.app.runtime.reload(self.tab); return }
        self.app.runtime.errorRetry.retryNow(self.tab.id)
      }
    }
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

  /// A certificate warning's quiet "Continue anyway" under the main button while the content has one.
  private func showProceed() {
    if let action = content?.proceed {
      guard proceed == nil else { return }
      let view = TwinContentNavigationButton(app: app, title: action.rawValue, style: .cancelOn(background))
      view.action = { [weak self] in self?.perform(action) }
      view.setAccessibilityIdentifier("content.errorPage.proceed")
      E2EViewFramesTwin.tag(view, "content.errorPage.proceed")
      column.addSubview(view)
      proceed = view
    } else if let view = proceed {
      view.removeFromSuperview()
      proceed = nil
    }
  }

  /// A WebKit page's card offers Chromium (`WebKitRouting.offersChromium`). The tab's engine is read first, so the card
  /// follows a switch.
  private static func chromiumOffered(app: AppState, tab: BrowserTab) -> Bool {
    tab.liveState.pageEngine == .webkit && app.runtime.webKitRouting.offersChromium(onErrorOf: tab)
  }

  /// As the page menu's "Open in Chromium": saved for the site, and the failed address loads in Chromium.
  private func openInChromium() { app.runtime.webKitRouting.open(tab, in: .chromium) }

  /// Right-click the card (the area under the band, its text and buttons too): Open in Chromium while it's offered.
  // Pointer action: error-card-right-click
  override func menu(for event: NSEvent) -> NSMenu? {
    guard offersChromium, cardArea.frame.contains(convert(event.locationInWindow, from: nil)) else { return nil }
    return TwinMenus.menu([.button(Self.openInChromium) { [weak self] in self?.openInChromium() }])
  }

  private func perform(_ action: ErrorPageContent.Action) {
    if let popup {
      // A Peek's or pop-up's warning: on that page.
      if action == .continueAnyway { app.runtime.continuePastCertificate(popup, url: error.failedURL) } else { app.runtime.leaveCertificateWarning(popup) }
      return
    }
    switch action {
    // Try Again loads the address that failed, not the page left under the card (main dd973f9a7).
    case .reload: app.runtime.tryAgain(tab)
    case .continueAnyway: app.runtime.continuePastCertificate(tab, url: error.failedURL ?? tab.url)
    case .editURL: app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
    case .goBack, .backToSafety: app.runtime.goBack(tab)
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = background.cgColor(in: appearance)
    // Today's card is the area under the band (`.padding(.top, topInset)` outside it): its size decides the game's offer.
    let card = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    cardArea.frame = card
    let offersGame = popup == nil && RaccoonGame.offered(code: error.code, inMiniWindow: tab.liveState.miniWindowID != nil)
      && RaccoonGame.fits(card.size)
    // A Peek's or pop-up's warning is always compact, as today's (`PopupCertificateWarningView`).
    let compact = popup != nil || offersGame && (card.height < 420 || card.width < 360)
    showPlay(offersGame)
    showChromium(offersChromium)
    guard let content else { column.isHidden = true; return }
    column.isHidden = false
    emoji.stringValue = content.icon
    title.stringValue = content.title
    text.stringValue = content.text
    title.textColor = .labelColor
    text.textColor = .secondaryLabelColor
    let emojiFont = NSFont.systemFont(ofSize: compact ? 30 : 50, weight: .bold)
    if emoji.font != emojiFont { emoji.font = emojiFont }
    let titleFont = NSFont.systemFont(ofSize: compact ? 18 : 28, weight: .bold)
    if title.font != titleFont { title.font = titleFont }
    let textFont = compact ? NSFont.preferredFont(forTextStyle: .callout)
      : .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title3).pointSize, weight: .light)
    if text.font != textFont { text.font = textFont }
    text.maximumNumberOfLines = compact ? 3 : 0
    text.cell?.truncatesLastVisibleLine = compact
    let iconBox: CGFloat = compact ? 34 : 55
    let outer: CGFloat = compact ? 10 : 25, inner: CGFloat = compact ? 4 : 10
    let buttonsTop: CGFloat = compact ? 0 : 10, buttonGap: CGFloat = compact ? 6 : 10
    // The area under the band, 10 pt in; the column centred in it.
    let area = CGRect(x: 10, y: topInset + 10, width: max(0, bounds.width - 20), height: max(0, bounds.height - topInset - 20))
    let titleWidth = area.width
    let textWidth = min(600, area.width)
    let th = ceil(title.sizeThatFits(NSSize(width: titleWidth, height: .greatestFiniteMagnitude)).height)
    let xh = ceil(text.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
    // The buttons in their order (one set: every button as wide as the widest); a local card's per its mode.
    var stack: [NSView]
    switch localMode {
    case .server where serverStatus != nil: stack = [serverStatus, serverAction].compactMap { $0 }
    case .start where startButton != nil: stack = [startButton, copyCommand, agreement].compactMap { $0 }
    default: stack = [button, copyCommand, proceed].compactMap { $0 }
    }
    stack += [play, chromium].compactMap { $0 }
    for view in [button, copyCommand, proceed, startButton, agreement, serverStatus, serverAction].compactMap({ $0 }) as [NSView] {
      view.isHidden = !stack.contains(view)
    }
    let fitting = stack.filter { !($0 is TwinDevServerAgreement) && !($0 is TwinLabel) }.map(\.fittingSize)
    // The agreement widens the set to 360 pt (`DevServerStartButton`'s `.frame(maxWidth: 360)`).
    let buttonWidth = max(fitting.map(\.width).max() ?? 0, agreement != nil ? min(360, area.width) : 0)
    agreement?.fit(width: buttonWidth)
    let heights = stack.map { view -> CGFloat in
      if let agreement = view as? TwinDevServerAgreement { return agreement.height }
      if let label = view as? TwinLabel { return ceil(label.intrinsicContentSize.height) }
      return view.fittingSize.height
    }
    let buttons = heights.reduce(0, +) + CGFloat(max(0, stack.count - 1)) * buttonGap
    let total = iconBox + outer + th + inner + xh + outer + buttonsTop + buttons
    column.frame = CGRect(x: area.minX, y: area.minY + max(0, (area.height - total) / 2), width: area.width, height: total)
    var y: CGFloat = 0
    let es = emoji.intrinsicContentSize
    emoji.frame = CGRect(x: (area.width - es.width) / 2, y: (iconBox - es.height) / 2, width: es.width, height: es.height)
    y += iconBox + outer
    title.frame = CGRect(x: 0, y: y, width: titleWidth, height: th)
    y += th + inner
    text.frame = CGRect(x: (area.width - textWidth) / 2, y: y, width: textWidth, height: xh)
    y += xh + outer + buttonsTop
    let buttonX = (area.width - buttonWidth) / 2
    for (view, height) in zip(stack, heights) {
      if view is TwinLabel {
        view.frame = CGRect(x: 0, y: y, width: area.width, height: height)
      } else {
        view.frame = CGRect(x: buttonX, y: y, width: buttonWidth, height: height)
      }
      y += height + buttonGap
    }
  }

  /// "🦝 Play Find the Raccoon" under the card's button while it offers the game (Chrome has its dinosaur; Dew has
  /// raccoons): made, or taken away, as the card's size says.
  private func showPlay(_ shown: Bool) {
    if shown, play == nil {
      let view = TwinRaccoonPlayButton.make(app: app, offeredBy: tab)
      view.style = .cancelOn(background)
      column.addSubview(view)
      play = view
    } else if !shown, let view = play {
      view.removeFromSuperview()
      play = nil
    }
  }

  /// "Open in Chromium" under the card's buttons while it's offered: made, or taken away, as `offersChromium` says.
  private func showChromium(_ shown: Bool) {
    if shown, chromium == nil {
      let view = TwinContentNavigationButton(app: app, title: Self.openInChromium, style: .cancelOn(background))
      view.action = { [weak self] in self?.openInChromium() }
      view.setAccessibilityIdentifier("content.errorPage.openInChromium")
      E2EViewFramesTwin.tag(view, "content.errorPage.openInChromium")
      column.addSubview(view)
      chromium = view
    } else if !shown, let view = chromium {
      view.removeFromSuperview()
      chromium = nil
    }
  }
}

/// A Peek's or pop-up's certificate warning over its page (ShellChrome.swift's `PopupCertificateWarningView` over
/// `PeekBrowserView` / `PopupBrowserView`, in AppKit): a `TwinErrorPage` for that page while
/// `TabRuntime.popupCertificateWarning(for:)` has an error, made and taken away as that changes (never in a layout pass),
/// right above the page (under a Peek's find bar), where its host places the page.
@MainActor
final class TwinPopupCertificateWarning {
  private let app: AppState
  private let handle: any BrowserHandle
  private weak var host: NSView?
  private weak var page: NSView?
  private var view: TwinErrorPage?
  private var observation: TwinObservation?
  private var frame = CGRect.zero
  private var cornerRadius: CGFloat = 0

  init(app: AppState, handle: any BrowserHandle, host: NSView, page: NSView) {
    self.app = app
    self.handle = handle
    self.host = host
    self.page = page
    observation = TwinObservation(value: { [weak app] in app?.runtime.popupCertificateWarning(for: handle)?.error },
                                  changed: { [weak self] _ in self?.update() })
    update()
  }

  private func update() {
    let error = app.runtime.popupCertificateWarning(for: handle)?.error
    guard error != view?.error else { return }
    view?.removeFromSuperview()
    view = nil
    guard let error, let host, let page, let tab = app.runtime.popupSource(of: handle) else { return }
    let card = TwinErrorPage(app: app, tab: tab, error: error, popup: handle)
    card.layer?.cornerCurve = .continuous
    card.layer?.masksToBounds = true
    view = card
    place(frame, cornerRadius: cornerRadius)  // its size before it's shown, so it's laid out at that size
    host.addSubview(card, positioned: .above, relativeTo: page)
  }

  /// Where the host puts the page, in the host's coordinates.
  func place(_ frame: CGRect, cornerRadius: CGFloat) {
    self.frame = frame
    self.cornerRadius = cornerRadius
    view?.frame = frame
    view?.layer?.cornerRadius = cornerRadius
  }
}

/// The error card's area under the band (today's `ErrorPageView` frame): only a place for E2E (`content.errorPage`).
@MainActor
final class TwinErrorPageArea: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
}

/// A new page (or an empty workspace) in incognito (Content/NewPage/NewPageBackgroundView.swift's `IncognitoNewPageView`,
/// in AppKit): the incognito ink, as glass filled like the incognito frame from macOS 26; the hat and glasses at 194 pt,
/// the text colour at 7 %, 24 pt above the middle; one line, 12.5 pt in the muted colour, centred at most 380 wide with
/// 3 pt between lines, 70 pt off the bottom; below the band.
@MainActor
final class TwinIncognitoNewPage: NSView {
  private let fill = TwinGlassFillView()
  private var glass: NSView?
  private let hat = TwinStillLayer()
  private let line = TwinWrapLabel(wrappingLabelWithString: "")
  var topInset: CGFloat = 0 { didSet { if topInset != oldValue { needsLayout = true } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    fill.wantsLayer = true
    if #available(macOS 26, *), LiquidGlass.isAvailable {
      let view = TwinGlassView()
      view.overDesktop = true   // the page card's glass shows the desktop (IncognitoNewPageView)
      view.contentView = fill
      addSubview(view)
      glass = view
    } else {
      addSubview(fill)
    }
    hat.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    // Over the glass's view: a raw sublayer of this view's layer would sit under its subviews' layers,
    // and the glass hid the hat.
    hat.zPosition = 1
    layer?.addSublayer(hat)
    let style = NSMutableParagraphStyle()
    style.alignment = .center
    style.lineSpacing = 3
    line.attributedStringValue = NSAttributedString(string: "Nothing here is saved. Websites and your network can still see what you visit.",
                                                    attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: InkGlass.mutedText,
                                                                 .paragraphStyle: style])
    addSubview(line)
    setAccessibilityIdentifier("content.incognitoNewPage")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Today's `IncognitoNewPageView` sets `content.incognitoNewPage` on a container that isn't an element: each element in it carries the id
  /// (`TwinAccessibility.identified`).
  override func accessibilityChildren() -> [Any]? {
    TwinAccessibility.identified(accessibilityIdentifier(), super.accessibilityChildren() ?? [])
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let area = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    if let glass {
      glass.frame = area
      // The opacity in the colour, as today's `FrameGlass`.
      fill.layer?.backgroundColor = InkGlass.newPage.cgColor.copy(alpha: InkGlass.newPage.cgColor.alpha * InkGlass.glassFillOpacity)
      fill.alphaValue = 1
    } else {
      fill.frame = area
      fill.layer?.backgroundColor = InkGlass.newPage.cgColor
    }
    let scale = window?.backingScaleFactor ?? 2
    if let base = DewImage.nsImage(named: DewSymbol.incognito.rawValue),
       let image = base.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 194, weight: .regular)) ?? Optional(base) {
      let size = image.size
      if let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        TwinTint.draw(image, in: NSRect(origin: .zero, size: size), color: InkGlass.text.withAlphaComponent(0.07))
        NSGraphicsContext.restoreGraphicsState()
        hat.contents = rep.cgImage
        hat.contentsScale = scale
        hat.frame = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2 - 24, width: size.width, height: size.height)
      }
    }
    // Today's `Text` sits in a `.frame(maxWidth: 380)` that is 380 wide, centred in it at its own width: its longest line
    // counted up to the next whole point, on whole pixels; its lines are centred in that width. A
    // wrapping label keeps 4 pt either side of its words. Centred in 380 its words drew 0.54 px right.
    let width = min(380, area.width)
    let longest = line.attributedStringValue.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                          options: [.usesLineFragmentOrigin, .usesFontLeading]).width
    let textWidth = min(width, ceil(longest))
    // The field wraps a line that runs within ~0.2 pt of its room: a hair more then, so it keeps today's lines.
    let room = textWidth - longest < 0.25 ? 0.5 : 0
    let h = ceil(line.sizeThatFits(NSSize(width: textWidth + 8 + room, height: .greatestFiniteMagnitude)).height)
    line.frame = CGRect(x: area.midX - width / 2 + (width - textWidth) / 2 - 4 - room / 2, y: area.maxY - 70 - h,
                        width: textWidth + 8 + room, height: h)
  }
}
