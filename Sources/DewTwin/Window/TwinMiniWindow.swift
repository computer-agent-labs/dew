import AppKit
import DewCore

/// A mini-window's content (Window/MiniWindows+SwiftUI.swift's `MiniWindowRootView`, in AppKit): the frame's glass in the
/// window's corners, the header (`TwinMiniWindowHeader`, 46 pt), and the page card 8 pt in from the window's other
/// edges, built like the main window's (rounded by the same rule, its page 1 pt inside a faint outline, Apple's small
/// shadow under it). Its page in HTML fullscreen: the window goes full screen with the page edge to edge on black. Not
/// when the engine shows the fullscreen in its own window (WebKit's): the mini-window stays as it is, with "Playing in
/// full screen" (`TwinPoppedOutPlaceholder`) over the engine's placeholder in the page's place, clipped to its corners.
///
/// ⌘F's bar slides in over the page's top from under the header; the page's questions (and "Open subpage?") show over a
/// 10 % scrim on the page, fading over 0.2 s.
///
/// A stuck or crashed page frosts over with its card; the page's pop-ups show over it at its size, and a Peek of its links
/// over the card (the page cut back and blurred); the command modals presented while it was key over the page. A page that
/// has committed nothing for 20 s says "Still waiting for <host>…" over it (not while it's stuck or crashed). A Chromium
/// page Dew can't open (blocked, `DewBlockedPages.h`) gets Dew's error card over Chromium's page, as in a pane. The toasts
/// show over the card while it's key.
@MainActor
final class TwinMiniWindowRoot: NSView {
  private let app: AppState
  private let tab: BrowserTab
  /// Weak: the controller holds the window and the window this view, so a strong one kept every closed mini-window
  /// alive, its controller still the window's delegate and this view still observing. Today's root holds only what it
  /// reads: the page's questions and the window's state.
  private weak var controller: MiniWindowController?
  private let prompt: MiniWindowPrompt
  private let modals: ModalPresenter
  private let state: MiniWindowState
  private let background: TwinMiniWindowBackground
  private let header: TwinMiniWindowHeader
  private let host: TwinBrowserHost
  /// Saved logins (and Dew's addresses and cards) under the focused field, over the page as over a pane's page
  /// (`passwords.suggestionsOverlay` in MiniWindowRootView, `PaneCard.pageOverlays`).
  private let suggestions: TwinPageSuggestions?
  /// Stuck or crashed: only this page frosts over, with its card (`PageTroubleOverlay`, clipped to the page's corners).
  private let trouble: TwinPageTroubleOverlay
  /// "Still waiting for <host>…" (`SlowPageOverlay`), under the trouble card; gone, with its toast, while that shows.
  private var slowPage: TwinSlowPageOverlay?
  /// MiniWindowRootView's `ProtectedVideoBarOverlay`: WebKit routing's bar as this page's toast while the window shows it.
  private var protectedVideo: TwinProtectedVideoBar?
  /// Dew's card (`TwinErrorPage`, as in a pane, `ErrorPageContent.showsInMiniWindow`) for a WebKit page's every failure
  /// (WebKit keeps the page it had) and a Chromium page Dew can't open, over Chromium's error page and its "Your
  /// organization doesn't allow…": above "Still waiting…" and under the trouble card. A Chromium page's other errors keep
  /// Chromium's page, which retries by itself. A new card for each error (today's `.id(error)`).
  private var errorPage: (error: LoadError, view: TwinErrorPage)?
  /// "Playing in full screen" over the engine's placeholder while its own window shows the page (WebKit's,
  /// `inEngineFullscreenWindow`): in the page's place, right over it (today's `.overlay` on the page), as in a pane.
  private var engineFullscreenCard: TwinPoppedOutPlaceholder?
  /// The page card's shadow, in a view of its own between the header and the page (`groundView`): a sublayer added to
  /// this view's own layer went UNDER the glass's view (AppKit keeps its subviews' layers in their order, a raw sublayer
  /// below them), where the glass's backdrop sampled the shadow and drew an opaque grey.
  /// Today's `withElevation(.low)` is drawn over the glass, under the page.
  private let ground = TwinStillLayer()
  private let groundView = TwinMiniWindowGround()
  /// The page's faint outline (today's `PeekCardEdges(role: .outline)` over the page): a 1 pt border inside the PAGE's
  /// rect in the card's corner radius, as that overlay's layer draws it (a stroke on the card's rect sat 1 px outside it,
  /// over the glass).
  private let outline = TwinStillLayer()
  private var tip: TwinMiniWindowTip?
  /// The Search from anywhere strip (⌥⌘N) at the window's bottom left (it never times out).
  private var searchTip: TwinSidebarTipCard?
  /// ⌘F: over the top of the page, as in a pane.
  private var findBar: TwinFindBar?
  /// The find bar's clip: the page's rounded frame (today's `.clipShape` on the page), so the bar never shows over the
  /// header as it slides (main a9153621f's test films the strip above it).
  private let findClip = TwinFindBarClip()
  /// The page's own cards (its pop-up, its questions, its alerts: `PageCards`) over the page, as in a pane: only while
  /// this is the page's mini-window (one closing as the page pops out again keeps its hands off), under this window's own.
  private let pageCards = PageCardsLayerView()
  /// "Open subpage?" or one of this window's own cards (a Peek's), over a 10 % scrim on the page.
  private let questionLayer = QuestionLayer()
  private var question: NSView?
  private var questionKey: String?
  /// "Open subpage?"'s `glassPanelShadow()` (MiniWindowRootView's `ConfirmationModalView`): a floating panel's one downward
  /// shadow round the card's glass (design rule G9), over the scrim and under the card, clipped with them to the page's
  /// corners and faded with them. No edge fades: the card is centred on the page (today's `panelShadowRoom` is `.none`).
  private let questionShadow = TwinCardShadow(style: .glassPanel)
  /// Its frame for E2E (`glassPanelShadow`'s `.e2eFrame("glassPanel.shadow")`): the glass it goes round.
  private let questionShadowFrame = TwinThemePickerPanel.Probe()
  /// "Copied link" and co. over the page while this is the key window (the main window hides its own then).
  private let toasts: TwinToasts
  /// Command modals presented while this was the key mini-window, over the page (clipped to its corners).
  private var commandModals: TwinModalLayer?
  /// The page's own corner cards (a site's permission and co.), and needs-you cards while this is the key
  /// window: the main window's column at the page's top right, at most the page's width less 24 (MiniWindowRootView's
  /// `NeedsYouCornerView`), over the command modals, under the toasts.
  private let corner: TwinNeedsYouColumn
  private var observation: TwinObservation?
  private var wasFullscreen: Bool?
  private var wasQuestion = false
  /// What `layout` shows, read outside layout by `update` (port rule 1).
  private var fullscreen = false
  private var windowRadius: CGFloat = ShellGeometry.defaultWindowCornerRadius
  private var popupFront: (handle: any BrowserHandle, sourceID: UUID)?

  init(app: AppState, controller: MiniWindowController, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    self.controller = controller
    prompt = controller.prompt
    modals = controller.modals
    state = controller.state
    background = TwinMiniWindowBackground(app: app)
    header = TwinMiniWindowHeader(app: app, tab: tab, state: controller.state, workspaceList: controller.workspaceList)
    host = TwinBrowserHost(app: app, tab: tab, role: .miniWindow)
    suggestions = Group3Shell.pageSuggestions(app: app, tab: tab)
    trouble = TwinPageTroubleOverlay(app: app, tab: tab)
    let state = controller.state
    toasts = TwinToasts(app: app, isShown: { [weak state] in state?.looksKey ?? false }, fades: true)
    corner = TwinNeedsYouColumn(app: app, host: .miniWindow(tab.id), presenter: controller.modals, width: NeedsYouPlacement.width)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    addSubview(background)
    addSubview(header)
    ground.actions = ["bounds": NSNull(), "position": NSNull(), "shadowPath": NSNull(), "hidden": NSNull()]
    // `withElevation(.low)`: Apple's small shadow, black 10 %, r4, 2 down.
    ground.shadowColor = NSColor.black.cgColor
    ground.shadowOpacity = 0.1
    ground.shadowRadius = 4
    groundView.layer?.addSublayer(ground)
    ground.shadowOffset = TwinShadow.offset(down: 2, for: ground)
    addSubview(groundView)
    addSubview(host)
    if let suggestions { addSubview(suggestions) }
    outline.borderWidth = 1
    outline.cornerCurve = WindowCorners.layerCurve
    outline.actions = ["bounds": NSNull(), "position": NSNull(), "borderColor": NSNull(), "cornerRadius": NSNull(), "hidden": NSNull()]
    // Placed behind `host` inside `groundView` (outset 1 pt around `page` onto `card`), so zero border layer sits
    // over the browser `CALayerHost` at rest, letting WindowServer promote Chromium's IOSurface to a hardware plane.
    groundView.layer?.addSublayer(outline)
    questionLayer.addSubview(questionShadow)
    questionLayer.addSubview(questionShadowFrame)
    questionShadow.isHidden = true
    questionShadowFrame.isHidden = true
    E2EViewFramesTwin.tag(questionShadowFrame, "glassPanel.shadow")
    pageCards.layer?.cornerCurve = .continuous
    addSubview(pageCards)
    addSubview(questionLayer)
    if let system = app.commandSystem {
      let layer = TwinModalLayer(app: app, system: system, miniWindowTabID: tab.id)
      layer.wantsLayer = true
      layer.layer?.masksToBounds = true
      layer.layer?.cornerCurve = .continuous
      addSubview(layer)
      commandModals = layer
    }
    addSubview(corner)
    addSubview(toasts)
    // Mission Control is open: the whole window lightly blurred under the overlay's card (`MissionControlBlurLayer`, over
    // everything in today's root, the command modals and toasts too).
    let missionControlBlur = TwinMissionControlBlur(staysOnTop: true) { [weak state] in state?.missionControlBlur ?? false }
    missionControlBlur.frame = bounds
    addSubview(missionControlBlur)
    questionLayer.tap = { [weak self] in
      guard let self else { return }
      if self.prompt.request != nil {
        self.prompt.answer(false)
      } else if let modal = self.modals.current {
        TwinShellModalLayer.backdropTapped(modal, in: self.modals, app: self.app)
      }
    }
    // Value-compared: a page's load report rewriting the same state, or the same value written again, updates nothing.
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in self?.update() })
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// What `update` (and the layout after it) acts on, compared as a whole. The page's question and the modals by what
  /// `update` tells them apart by: the question's title, each modal's view key (which page, which request, which pop-up
  /// and the page it came from), so another one in the same place is a change, as each write of them was.
  private func readShown() -> TwinReads {
    var r = TwinReads()
    r.add(tab.liveState.isFullscreen)
    r.add(tab.liveState.inEngineFullscreenWindow)
    r.add(tab.liveState.isFinding)
    r.add(tab.liveState.trouble)
    r.add(tab.liveState.currentSlowPage != nil)
    r.add(shownError)
    r.add(state.showsTip)
    r.add(state.offersSearchTip)
    r.add(tab.liveState.miniWindowOnScreen)
    r.add(app.effects.miniWindows.hasActiveIntroTip)
    r.add(state.offersSearchTip ? app.hints?.miniWindowSearchTip() : nil)
    r.add(state.showWorkspaceList)
    r.add(state.looksKey)
    r.add(prompt.request?.title)
    r.add(modals.stack.map { TwinPrompts.viewKey(for: $0) })
    r.add(PageCards.hasCard(tab.id))
    r.add(tab.liveState.miniWindowID)
    if case .popup(_, let sourceTabID)? = modals.current { r.add(sourceTabID) }
    if let modals = app.commandSystem?.env.modals {
      r.add(modals.modal)
      r.add(modals.showingInMiniWindowTabID)
    }
    r.add(app.layout.windowCornerRadius)
    r.add(app.palette.resolvedColorScheme)
    r.add(app.showsStandInDesktop)
    // A corner card over the page's top right hides the tips (`canShowOverlayTip`).
    r.add(cornerShows)
    return r
  }

  override var isFlipped: Bool { true }

  // Today's mini-window content is a SwiftUI hosting view too: one AXGroup holding its elements (the main window's root).
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .group }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    applyThemeAppearance()
    if window != nil {
      if !app.deferMainPaneUntilExternalLink {
        app.refreshDisplayedTabs(immediately: true)
      }
      if pageQuestionShowing || commandModalShowing { controller?.questionDidChange(showing: true) }
      if protectedVideo == nil { protectedVideo = TwinProtectedVideoBar(app: app, tab: tab) }
    } else {
      // Out of its window (closed, or the page back in a pane): the protected-video bar's toast goes with it.
      protectedVideo?.end()
      protectedVideo = nil
    }
  }

  /// "Open subpage?", a card of the window's (a Peek) or of the page (`PageCards`).
  private var pageQuestionShowing: Bool { prompt.request != nil || modals.current != nil || PageCards.hasCard(tab.id) }

  /// A card at the page's top right: one of its own questions there, or a needs-you card while this is the key window.
  private var cornerShows: Bool { !modals.corner.isEmpty || !app.services.needsYou.cards(for: .miniWindow(tab.id)).isEmpty }

  /// A command modal presented while this was the key mini-window shows over its page.
  private var commandModalShowing: Bool {
    app.commandSystem.map { CommandModalLayer.showsContent($0.env.modals, miniWindowTabID: tab.id) } ?? false
  }

  private func update() {
    applyThemeAppearance()
    // Not when the engine shows the fullscreen in its own window (WebKit's): the mini-window stays as it is.
    let fullscreen = tab.liveState.isFullscreen && !tab.liveState.inEngineFullscreenWindow
    self.fullscreen = fullscreen
    windowRadius = app.layout.windowCornerRadius
    if case .popup(let handle, let sourceID)? = modals.current { popupFront = (handle, sourceID) } else { popupFront = nil }
    if wasFullscreen != nil, wasFullscreen != fullscreen, let window = controller?.window, window.styleMask.contains(.fullScreen) != fullscreen {
      window.toggleFullScreen(nil)
    }
    wasFullscreen = fullscreen
    let question = pageQuestionShowing || commandModalShowing
    if question != wasQuestion {
      wasQuestion = question
      controller?.questionDidChange(showing: question)
    }
    updateFindBar(fullscreen: fullscreen)
    // Only while this is the page's mini-window: a closed one (its controller gone, the page's id cleared) keeps none.
    let isPagesWindow = controller.map { tab.liveState.miniWindowID == $0.id } ?? false
    pageCards.show(isPagesWindow ? tab.id : nil, app: app, style: .miniWindow,
                   keysBlocked: prompt.request != nil || modals.current != nil || commandModalShowing)
    updateQuestion()
    updateSlowPage()
    updateErrorPage()
    updateEngineFullscreenCard()
    updateTip(question: question)
    // The corner gives way to a question over the page and to a command modal.
    corner.set(yields: question, namesPages: false)
    needsLayout = true
  }

  /// The chrome, toasts and lists follow the theme like the main window. On the window too, as SwiftUI's
  /// `.preferredColorScheme` sets its hosting window's: the ⌄ list's popover (and the tooltips' windows) take the
  /// mini-window's appearance, not the view's.
  private func applyThemeAppearance() {
    let theme = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    if appearance?.name != theme?.name { appearance = theme }
    if let window, window.appearance?.name != theme?.name { window.appearance = theme }
  }

  /// "Still waiting…" while the page isn't stuck or crashed (made here, never in a layout pass).
  /// `TabRuntime` owns the 20 s timer; mounted only once `currentSlowPage` is active.
  private func updateSlowPage() {
    if tab.liveState.trouble == nil && tab.liveState.currentSlowPage != nil {
      if slowPage == nil {
        let view = TwinSlowPageOverlay(app: app, tab: tab)
        view.wantsLayer = true
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
        if trouble.superview == nil { addSubview(trouble, positioned: .above, relativeTo: host) }
        // Under a blocked page's or a certificate warning's error card when one shows (today's ZStack order), else
        // under the trouble card.
        addSubview(view, positioned: .below, relativeTo: errorPage?.view ?? trouble)
        slowPage = view
      }
    } else if let view = slowPage {
      view.removeFromSuperview()
      slowPage = nil
    }
  }

  /// The page's load error when Dew's card shows for it here (a WebKit page's, a blocked page's or a certificate
  /// warning's, `ErrorPageContent.showsInMiniWindow`; read by `readShown` and `update`).
  private var shownError: LoadError? {
    guard let error = tab.liveState.loadError,
          ErrorPageContent.showsInMiniWindow(code: error.code, engine: tab.liveState.pageEngine) else { return nil }
    return error
  }

  /// Dew's error card for a WebKit page's failure, a blocked page or a certificate warning (made here, never in a layout
  /// pass): over "Still waiting…", under the trouble card.
  private func updateErrorPage() {
    guard let error = shownError else {
      errorPage?.view.removeFromSuperview()
      errorPage = nil
      return
    }
    guard errorPage?.error != error else { return }
    errorPage?.view.removeFromSuperview()
    let view = TwinErrorPage(app: app, tab: tab, error: error)
    view.layer?.cornerCurve = .continuous
    view.layer?.masksToBounds = true
    if trouble.superview == nil { addSubview(trouble, positioned: .above, relativeTo: host) }
    addSubview(view, positioned: .below, relativeTo: trouble)
    errorPage = (error, view)
  }

  /// "Playing in full screen" while the engine's own window shows the page (made here, never in a layout pass): right over
  /// the page, under everything drawn over it. Its click ends the fullscreen.
  private func updateEngineFullscreenCard() {
    if tab.liveState.inEngineFullscreenWindow {
      guard engineFullscreenCard == nil else { return }
      let view = TwinPoppedOutPlaceholder(app: app, tab: tab)
      view.layer?.cornerCurve = .continuous
      view.layer?.masksToBounds = true
      addSubview(view, positioned: .above, relativeTo: host)
      engineFullscreenCard = view
    } else if let view = engineFullscreenCard {
      view.removeFromSuperview()
      engineFullscreenCard = nil
    }
  }

  /// The first link from another app: under the header's right end, pointing at its ways out. Else, on a later one, the
  /// Search from anywhere strip (`SidebarTipCardView` at the bottom left). Both only while the window is on screen and
  /// nothing covers its page (`MiniWindowController.canShowOverlayTip`, the rule `HintSystem` arbitrates with).
  private func updateTip(question: Bool) {
    let state = self.state
    let canShowTip = tab.liveState.miniWindowOnScreen && !fullscreen && !question && !state.showWorkspaceList && !cornerShows
    let showsTip = state.showsTip && canShowTip
    if showsTip, tip == nil {
      let view = TwinMiniWindowTip(app: app, tab: tab) { [weak state] in state?.showsTip = false }
      addSubview(view)
      tip = view
    } else if !showsTip, let view = tip {
      view.removeFromSuperview()
      tip = nil
    }
    let model = !showsTip && state.offersSearchTip && canShowTip && !app.effects.miniWindows.hasActiveIntroTip
      ? app.hints?.miniWindowSearchTip() : nil
    if let model, searchTip?.model != model {
      searchTip?.removeFromSuperview()
      let view = TwinSidebarTipCard(app: app, model: model, gotIt: { [weak app, weak state] in
        state?.offersSearchTip = false
        app?.hints?.retireContextualTip(.lazyAnywhere, mastered: false)
      }, turnOffTips: { [weak app] in if let app { app.hints?.turnOffTips(in: app) } })
      // `.shadow(color: .black.opacity(0.22), radius: 14, y: 6)`.
      view.layer?.shadowColor = NSColor.black.cgColor
      view.layer?.shadowOpacity = 0.22
      view.layer?.shadowRadius = 14
      TwinShadow.setOffset(down: 6, on: view.layer!)
      addSubview(view)
      searchTip = view
      view.layer?.opacity = 0
      // motion: the strip fades in (`.transition(.opacity)`)
      TwinLayerMotion.set(view.layer!, "opacity", to: 1, animation: AnimationPolicy.app(.easeInOut(duration: 0.35)))
      needsLayout = true
    } else if model == nil, let view = searchTip {
      searchTip = nil
      // motion: the strip fades out (`.transition(.opacity)`)
      let motion = AnimationPolicy.app(.easeInOut(duration: 0.35))
      TwinLayerMotion.set(view.layer!, "opacity", to: 0, animation: motion)
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion == nil ? 0 : 0.4)) { [weak view] in view?.removeFromSuperview() }
    }
  }

  /// The find bar slides in from under the header (0.2 s, easing in and out) and back.
  private func updateFindBar(fullscreen: Bool) {
    let shows = tab.liveState.isFinding && !fullscreen
    let motion = AnimationPolicy.app(FindBarView.slide)
    if shows, findBar == nil {
      let bar = TwinFindBar(app: app, tab: tab, inMiniWindow: true)
      // MiniWindowContentView's `.dewToolTipsHidden(pageQuestionShowing || commandModalShowing)`.
      bar.tipsHiddenWhen = { [weak self] in
        guard let self else { return false }
        return self.pageQuestionShowing || self.commandModalShowing
      }
      findClip.addSubview(bar)
      findBar = bar
      bar.frame = findFrame.offsetBy(dx: 0, dy: -bar.height)
      TwinLayerMotion.set(bar, frame: findFrame, animation: motion)
    } else if !shows, let bar = findBar {
      findBar = nil
      TwinLayerMotion.set(bar, frame: findFrame.offsetBy(dx: 0, dy: -findFrame.height), animation: motion)
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion == nil ? 0 : 0.25)) { [weak bar] in bar?.removeFromSuperview() }
    }
  }

  /// The bar's place in its clip (the page's frame).
  private var findFrame: CGRect {
    CGRect(x: 0, y: 0, width: host.frame.width, height: findBar?.height ?? TwinFindBar.height)
  }

  /// What the page asks (open another app, JS dialogs, permissions, sign-in pop-ups…) shows here, where the page is; it
  /// covers the find bar too, not the header. A tap on the scrim answers no (or does what the main window's would).
  private func updateQuestion() {
    let request = prompt.request
    let modal = request == nil ? modals.current : nil
    let key: String? = request.map { "prompt:\($0.title)" } ?? modal.map { "modal:" + TwinPrompts.viewKey(for: $0) }
    let motion = AnimationPolicy.app(.easeInOut(duration: 0.2))
    if key != questionKey {
      questionKey = key
      question?.removeFromSuperview()
      question = nil
      if let request {
        let view = TwinPrompts.view(for: .confirmation(request), presenter: modals, app: app)
        questionLayer.addSubview(view)
        question = view
      } else if let modal {
        if case .popup(let handle, _) = modal, app.runtime.isPeek(handle) {
          // The Peek isn't in the question layer: its card, blur and buttons go over the card (`showPeek`).
        } else if modal.isPopup {
          // A page's pop-up over the page, at the page card's size, with its action bar (`PresentedModalView`).
          let view = TwinPopupStack(app: app, presenter: modals)
          view.inMiniWindow = true
          questionLayer.addSubview(view)
          question = view
        } else {
          let view = TwinPrompts.view(for: modal, presenter: modals, app: app)
          questionLayer.addSubview(view)
          question = view
        }
      }
      let peeking = peekHandle != nil
      TwinLayerMotion.set(questionLayer.layer!, "opacity", to: key == nil || peeking ? 0 : 1, animation: motion)
    }
    questionLayer.takesClicks = key != nil && peekHandle == nil
    showPeek()
  }

  // MARK: A Peek over the page (`peek`: a link of its shown here, as in the main window)

  private var peekView: TwinPeek?
  private var peekBlur: TwinPeekBlur?
  private let peekCatcher = PeekCatcher()

  /// The Peek showing over this page, unless a prompt is up or the page is full screen.
  private var peekHandle: (handle: any BrowserHandle, sourceID: UUID)? {
    guard !tab.liveState.isFullscreen || tab.liveState.inEngineFullscreenWindow, prompt.request == nil,
          case .popup(let handle, let sourceID)? = modals.current, app.runtime.isPeek(handle) else { return nil }
    return (handle, sourceID)
  }

  private func showPeek() {
    guard let peek = peekHandle else {
      peekView?.removeFromSuperview()
      peekView = nil
      peekBlur?.removeFromSuperview()
      peekBlur = nil
      peekCatcher.removeFromSuperview()
      host.cutBack = 0
      return
    }
    // The handle, not its id (1e4ee8bb5): a Peek made after its card shows changes id once Chromium makes its browser.
    if peekView?.handle !== peek.handle {
      peekView?.removeFromSuperview()
      let view = TwinPeek(app: app, handle: peek.handle, sourceTabID: peek.sourceID, presenter: modals)
      view.inMiniWindow = true
      if peekBlur == nil {
        let blur = TwinPeekBlur(cornerRadius: cardRadius)
        addSubview(blur, positioned: .above, relativeTo: questionLayer)
        peekBlur = blur
      }
      if peekCatcher.superview == nil {
        addSubview(peekCatcher, positioned: .below, relativeTo: peekBlur)
        peekCatcher.tap = { [weak self] in
          guard let self, let modal = self.modals.current else { return }
          TwinShellModalLayer.backdropTapped(modal, in: self.modals, app: self.app)
        }
      }
      addSubview(view, positioned: .above, relativeTo: peekBlur)
      peekView = view
    }
    needsLayout = true
  }

  /// The page card's corner (the window's rule; stored, as layout reads it).
  private var cardRadius: CGFloat { ShellGeometry.cardCornerRadius(windowCornerRadius: windowRadius) }

  /// Where the page card is (8 pt in, under the header).
  private var cardFrame: CGRect {
    CGRect(x: 8, y: TwinMiniWindowHeader.height, width: max(0, bounds.width - 16), height: max(0, bounds.height - TwinMiniWindowHeader.height - 8))
  }

  private func layoutPeek() {
    guard let peekView else { return }
    let card = cardFrame
    // Behind it the page closes in a gutter (`BrowserContainerView.cutBack`) and blurs.
    host.cutBack = ShellGeometry.margin
    peekCatcher.frame = card
    peekBlur?.place(ShellGeometry.peekShrunk(card))
    peekView.frame = bounds
    peekView.place(ShellGeometry.peek(over: card, buttons: 2), cornerRadius: cardRadius)
  }

  /// A click beside the Peek (on the page) closes it, as in the main window.
  final class PeekCatcher: NSView {
    /// Today's tap area takes no click into a window that isn't key or with Dew behind (its SwiftUI gesture ignores the
    /// window-activating click); a background test run's posted press is no such click (`TwinActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !TwinActivatingPress.isActivating(in: window) }
    var tap: (() -> Void)?
    // Pointer action: backdrop-click
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: backdrop-click
    override func mouseUp(with event: NSEvent) { tap?() }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    // Stored state only (`update`).
    let fullscreen = self.fullscreen
    let windowRadius = self.windowRadius
    layer?.cornerRadius = fullscreen ? 0 : windowRadius
    layer?.backgroundColor = fullscreen ? NSColor.black.cgColor : nil
    background.isHidden = fullscreen
    header.isHidden = fullscreen
    background.frame = bounds
    background.cornerRadius = windowRadius
    let headerHeight = TwinMiniWindowHeader.height
    header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
    let card = fullscreen ? bounds : CGRect(x: 8, y: headerHeight, width: max(0, bounds.width - 16), height: max(0, bounds.height - headerHeight - 8))
    let radius = fullscreen ? 0 : ShellGeometry.cardCornerRadius(windowCornerRadius: windowRadius)
    let inset: CGFloat = fullscreen ? 0 : ShellGeometry.cardOutlineInset
    let page = card.insetWithin(dx: inset, dy: inset)   // MiniWindowRootView's: never `CGRect.null` for a card under its outline
    host.frame = page
    suggestions?.frame = page
    host.cornerRadius = max(0, radius - inset)
    if trouble.superview == nil { addSubview(trouble, positioned: .above, relativeTo: host) }
    trouble.frame = page
    trouble.layer?.cornerRadius = max(0, radius - inset)
    trouble.layer?.cornerCurve = .continuous
    trouble.layer?.masksToBounds = true
    slowPage?.frame = page
    slowPage?.layer?.cornerRadius = max(0, radius - inset)
    errorPage?.view.frame = page
    errorPage?.view.layer?.cornerRadius = max(0, radius - inset)
    engineFullscreenCard?.frame = page
    engineFullscreenCard?.layer?.cornerRadius = max(0, radius - inset)
    groundView.frame = bounds
    ground.isHidden = fullscreen
    ground.frame = page
    ground.shadowPath = TwinShapes.continuous(CGRect(origin: .zero, size: page.size), radius: max(0, radius - inset))
    // Under the card while the engine's window shows the page (today's outline is under it, in the page's overlay).
    outline.isHidden = fullscreen || engineFullscreenCard != nil
    outline.frame = card
    outline.cornerRadius = radius
    outline.borderColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    // Over the page's trouble, slow-page and error cards, under its own cards (`PageCardsLayer`), questions and modals
    // (today's MiniWindowRootView order).
    if findClip.superview == nil { addSubview(findClip, positioned: .below, relativeTo: pageCards) }
    findClip.frame = page
    findClip.layer?.cornerRadius = max(0, radius - inset)
    findClip.layer?.cornerCurve = .continuous
    if let bar = findBar { TwinLayerMotion.set(bar, frame: findFrame, animation: nil) }
    // The toasts over the card, at its bottom centre.
    toasts.place(size: card.size, origin: card.origin)
    pageCards.frame = page
    pageCards.layer?.cornerRadius = max(0, radius - inset)
    questionLayer.frame = page
    questionLayer.cornerRadius = max(0, radius - inset)
    if let commandModals {
      commandModals.place(size: page.size, topBarHeight: 0)
      commandModals.frame = page
      commandModals.layer?.cornerRadius = max(0, radius - inset)
    }
    corner.frame = bounds
    let column = NeedsYouPlacement.miniWindowColumn(page: page)
    corner.place(area: column, width: column.width, avoiding: [])
    if let popups = question as? TwinPopupStack, let front = popupFront {
      popups.frame = questionLayer.bounds
      popups.show(front: front.handle, sourceTabID: front.sourceID)
    } else if let question {
      // A card widens no further than the page less 20 pt each side (`ModalCardWidth.room`).
      TwinPromptCard.fitAll(in: question, room: page.width - 40)
      let size = question.fittingSize
      question.frame = CGRect(x: ((page.width - size.width) / 2).rounded(), y: ((page.height - size.height) / 2).rounded(), width: size.width,
                              height: size.height)
    }
    placeQuestionShadow()
    layoutPeek()
    if let tip {
      let size = tip.fittingSize
      tip.frame = CGRect(x: bounds.width - 10 - size.width, y: headerHeight + 4, width: size.width, height: size.height)
    }
    if let searchTip {
      // 264 pt wide, 14 pt in from the window's bottom left.
      let height = TwinSidebarTipCard.height(searchTip.model, width: 264)
      searchTip.frame = CGRect(x: 14, y: bounds.height - 14 - height, width: 264, height: height)
    }
  }
}

extension TwinMiniWindowRoot {
  /// The confirmation's panel shadow (`questionShadow`), round its card's glass: the r18 card's glass 1 pt in, r17, as the
  /// main window's modal layer puts it round a prompt card. Only for a confirmation (today's other questions here carry
  /// none of their own); before macOS 26 today's `withElevation(.high)` fallback, not reachable on a Mac we run.
  fileprivate func placeQuestionShadow() {
    guard prompt.request != nil, let card = question as? TwinPromptCard, card.frame.width > 2, card.frame.height > 2 else {
      questionShadow.isHidden = true
      questionShadowFrame.isHidden = true
      return
    }
    guard LiquidGlass.isAvailable else {
      questionShadow.isHidden = true
      questionShadowFrame.isHidden = true
      TwinStub.notBuilt("the mini-window confirmation's elevation before macOS 26 (not reachable on any Mac we run: all on macOS 27)")
      return
    }
    let glass = card.frame.insetBy(dx: 1, dy: 1)
    questionShadow.isHidden = false
    questionShadow.frame = questionLayer.bounds
    questionShadow.show([TwinCardShadow.Card(rect: glass, cornerRadius: 17, coverRadius: 17)], animation: nil)
    questionShadowFrame.isHidden = false
    questionShadowFrame.frame = glass
  }
}

/// The holder of a mini-window's card shadow (`TwinMiniWindowRoot.ground`): flipped as the root, so the shadow's layer
/// lies in the root's coordinates; never takes a click.
@MainActor
final class TwinMiniWindowGround: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
}

/// `MiniWindowBackground`: the stand-in desktop under it where the test runs want one, then the frame's glass with the
/// static background's fill (before macOS 26, the full-screen UI blur under the static background at 60 %).
@MainActor
final class TwinMiniWindowBackground: NSView {
  private let app: AppState
  private var standIn: TwinStandInDesktop?
  private let fill = TwinGlassFillView()
  private var glass: NSView?
  var cornerRadius: CGFloat = 16 { didSet { needsLayout = true } }
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    if #available(macOS 26, *), LiquidGlass.isAvailable {
      let view = TwinGlassView()
      view.contentView = fill
      addSubview(view)
      glass = view
    } else {
      // Today's `VisualEffectBackground(material: .fullScreenUI, blending: .behindWindow)`: our material, never Apple's.
      let blur = TwinMaxMaterialView(frame: .zero)
      blur.material = .fullScreenUI
      blur.blendingMode = .behindWindow
      blur.state = .followsWindowActiveState
      addSubview(blur)
      glass = blur
      addSubview(fill)
    }
    observation = TwinObservation(value: { [weak app] in app?.showsStandInDesktop ?? false }, changed: { [weak self] _ in
      self?.updateStandIn()
    })
    updateStandIn()
  }

  /// The stand-in desktop under it, made and gone on a change (never in a layout pass).
  private func updateStandIn() {
    if app.showsStandInDesktop {
      if standIn == nil {
        let view = TwinStandInDesktop()
        view.frame = bounds
        addSubview(view, positioned: .below, relativeTo: nil)
        standIn = view
      }
    } else {
      standIn?.removeFromSuperview()
      standIn = nil
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    standIn?.frame = bounds
    glass?.frame = bounds
    // The fill's opacity in its colour, as today's `shape.fill(fill.opacity(a))`: a view faded by `alphaValue` rounds
    // its premultiplied channels the other way at a half (blue 250 for today's 249 in light, 31 for 29 in dark).
    let opacity: Double
    if #available(macOS 26, *), let view = glass as? TwinGlassView {
      view.cornerRadius = cornerRadius
      fill.frame = view.bounds
      opacity = Palette.glassFillOpacity(dark: ColorMath.isDark(appearance))
    } else {
      fill.frame = bounds
      opacity = 0.6
    }
    fill.alphaValue = 1
    fill.layer?.backgroundColor = NSColor.staticBackground.opacity(opacity).cgColor(in: appearance)
  }
}

/// The header (Window/MiniWindowHeaders.swift's `MiniWindowHeaderView`): 46 pt; its 36 pt row 5 pt down, 12 pt in, 10 pt
/// apart: the window's own lights (hidden in full screen), the title pill (the workspace breadcrumb for a page popped
/// out of the sidebar), then the ways out (`TwinMiniWindowActions`). On the window's drag surface (always shown).
@MainActor
final class TwinMiniWindowHeader: NSView {
  static let height: CGFloat = 46
  private let app: AppState
  private let tab: BrowserTab
  private let state: MiniWindowState
  private let chrome = TopBarChromeNSView()
  private let lights: TwinTrafficLights
  private let pill: TwinTitlePill
  private let actions: TwinMiniWindowActions
  private var observation: TwinObservation?

  init(app: AppState, tab: BrowserTab, state: MiniWindowState, workspaceList: MiniWindowWorkspaceList?) {
    self.app = app
    self.tab = tab
    self.state = state
    lights = TwinTrafficLights(app: app, prefix: "miniWindow", isKey: { [weak state] in state?.looksKey ?? true },
                               close: { [weak app, weak tab] in if let app, let tab { app.effects.closeMiniWindow(tab) } },
                               minimize: { [weak app, weak tab] in
                                 if let app, let tab { app.effects.miniWindows.window(for: tab.id)?.miniaturize(nil) }
                               })
    pill = TwinTitlePill(app: app, side: false)
    actions = TwinMiniWindowActions(app: app, tab: tab, state: state, workspaceList: workspaceList)
    super.init(frame: .zero)
    // Done hovered strikes the title through (not on a locked page or an applet, which go back instead).
    actions.onDoneHover = { [weak self] on in
      guard let self else { return }
      self.pill.strikethrough = on && !self.tab.locked && !self.tab.isApplet
    }
    wantsLayer = true
    chrome.alwaysShowTopBar = true
    // The strip a runner drags the window by (MiniWindowHeaderView's `TopBarWindowChrome(identifier:)`).
    chrome.setAccessibilityIdentifier("miniWindow.dragStrip")
    for view in [chrome, lights, pill, actions] as [NSView] { addSubview(view) }
    pill.miniWindow = true
    pill.showsWorkspace = !state.external
    pill.tab = tab
    observation = TwinObservation(value: { [weak state] in state?.isFullScreen ?? false }, changed: { [weak self] _ in
      guard let self else { return }
      self.isFullScreen = self.state.isFullScreen
      self.needsLayout = true
    })
    isFullScreen = state.isFullScreen
  }

  /// The window is in full screen (read outside layout: port rule 1).
  private var isFullScreen = false

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }
  /// Out of the accessibility tree while it isn't drawn (hidden, or faded out), as today's.
  override func accessibilityChildren() -> [Any]? { TwinAccessibility.isDrawn(self) ? super.accessibilityChildren() : [] }

  // MARK: The title-bar strip's drag (main 4fa0f854e, as `TwinTopBar`'s for the main window)

  // The window's top 32 pt (the title-bar strip, over the header's lights, title and ⌄) was the window server's to drag:
  // a click with a normal click's small wobble on ⌄ or back ran it and moved the window a few points. Today's root
  // hosting view answers AppKit's private question for the strip (`MiniWindowHostingView`); the twin keeps to public
  // API: while the pointer is over the header the window isn't movable (`NSWindow.isMovable`), so the window server
  // moves it from none of it, and the header's empty strip (`TopBarChromeNSView`) and its title (`TwinTitlePill`) drag
  // it with `performDrag`. Off the header it is movable again (the window's background, as today's).
  private var stripTracking: NSTrackingArea?
  /// The window this header made unmovable, to give back.
  private weak var heldWindow: NSWindow?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let stripTracking { removeTrackingArea(stripTracking) }
    // Pointer action: none — whether a press here may move the window
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                              owner: self)
    addTrackingArea(area)
    stripTracking = area
  }

  // Pointer action: none — whether a press here may move the window
  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    holdWindow(at: event.locationInWindow)
  }
  // Pointer action: none — whether a press here may move the window
  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    holdWindow(at: event.locationInWindow)
  }
  // Pointer action: none — whether a press here may move the window
  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    releaseWindow()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow !== window { releaseWindow() }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    // Shown under a still pointer: no enter comes.
    guard let window else { return }
    let point = window.mouseLocationOutsideOfEventStream
    if bounds.contains(convert(point, from: nil)) { holdWindow(at: point) }
  }

  /// Over the fig light's system zoom button the window stays movable: macOS's window menu leaves out Move & Resize and
  /// Fill & Arrange for a window that can't move (only Full Screen showed). The button takes its own press.
  private func holdWindow(at point: NSPoint) {
    guard let window else { return }
    if let superview, let hit = hitTest(superview.convert(point, from: nil)), hit.isInNativeZoomButton {
      releaseWindow()
      return
    }
    if window.isMovable { window.isMovable = false }
    heldWindow = window
  }

  private func releaseWindow() {
    guard let held = heldWindow else { return }
    heldWindow = nil
    if !held.isMovable { held.isMovable = true }
  }

  override func layout() {
    super.layout()
    chrome.frame = bounds
    let row = CGRect(x: 12, y: 5, width: max(0, bounds.width - 24), height: Metrics.tabPillHeight)
    var x = row.minX
    lights.isHidden = isFullScreen
    if !isFullScreen {
      let size = lights.intrinsicContentSize
      lights.frame = CGRect(x: x, y: row.midY - size.height / 2, width: size.width, height: size.height)
      x = lights.frame.maxX + 10
    }
    let actionsWidth = actions.fittingSize.width
    actions.frame = CGRect(x: row.maxX - actionsWidth, y: row.minY, width: actionsWidth, height: row.height)
    pill.frame = CGRect(x: x, y: row.midY - Metrics.topBarRowHeight / 2, width: max(0, actions.frame.minX - 10 - x), height: Metrics.topBarRowHeight)
  }
}

/// The header's ways out, one group (`MiniWindowActions`): ✓ (or the lock on a locked page), then the pop-in icon, or
/// "Keep in <workspace>" and ⌄ for a link from another app: 25 pt buttons in a 36 pt pill with 5 pt around them, on the
/// sidebar cards' embossed background; a hairline between two buttons, gone while either is hovered (0.1 s). The
/// buttons take a page row's look and shrink while held (85 %, words 95 %).
@MainActor
final class TwinMiniWindowActions: NSView {
  private let app: AppState
  private let tab: BrowserTab
  private let state: MiniWindowState
  private let workspaceList: MiniWindowWorkspaceList?
  private let background: TwinEmbossedCard
  private let done = TwinTabActionButton(symbol: "checkmark")
  private let popIn = TwinTabActionButton(symbol: "pip.exit")
  private let keep: KeepButton
  private let chevron = TwinTabActionButton(symbol: "chevron.down")
  private let chevronSurface = WorkspaceListChevronNSView()
  private let dividers = [TwinStillLayer(), TwinStillLayer()]
  private var tips: [TwinToolTip] = []
  private var hovered: Set<ObjectIdentifier> = []
  private var observation: TwinObservation?
  /// ✓ hovered (the header strikes the title through).
  var onDoneHover: ((Bool) -> Void)?
  /// ⌄ pressed, or the list opened: its tip stays away until the pointer leaves ⌄ (`WorkspaceListChevron.tipDismissed`).
  private var tipDismissed = false
  /// What `layout` (and `fittingSize`, asked in the header's) shows, read outside layout (port rule 1).
  private var locked = false
  private weak var workspace: Workspace?
  private var listShown = false

  init(app: AppState, tab: BrowserTab, state: MiniWindowState, workspaceList: MiniWindowWorkspaceList?) {
    self.app = app
    self.tab = tab
    self.state = state
    self.workspaceList = workspaceList
    background = TwinEmbossedCard(app: app)
    // The header's buttons keep the frame's fill (`EmbossedCardBackground(stepsUp: false)`, main ee733a16a).
    background.stepsUp = false
    keep = KeepButton(app: app, tab: tab)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(background)
    for button in [done, popIn, chevron] {
      button.pressScale = 0.85
      addSubview(button)
    }
    popIn.mirrored = true
    addSubview(keep)
    addSubview(chevronSurface)
    for d in dividers {
      d.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
      // Over the card whatever order AppKit keeps its subviews' layers in (the hairline
      // between ✓ and the pop-in didn't show; today's is there at rest).
      d.zPosition = 1
      layer?.addSublayer(d)
    }
    done.action = { [weak self] in
      guard let self else { return }
      if self.tab.locked || self.tab.isApplet { self.app.effects.returnFromMiniWindow(self.tab) } else { self.app.markDoneByPointer([self.tab]) }
    }
    popIn.action = { [weak self] in
      guard let self else { return }
      self.app.effects.returnFromMiniWindow(self.tab)
    }
    keep.action = { [weak self] in
      guard let self else { return }
      self.app.effects.returnFromMiniWindow(self.tab)
    }
    for (view, id) in [(done as NSView, "miniWindow.done"), (popIn, "miniWindow.popOutExit"), (keep, "miniWindow.openIn"),
                       (chevronSurface, "miniWindow.openIn.list")] {
      view.setAccessibilityIdentifier(id)
      E2EViewFramesTwin.tag(view, "\(id).\(tab.id.uuidString)")
    }
    for button in [done, popIn, chevron] as [TwinTabActionButton] {
      button.onHover = { [weak self, weak button] on in
        guard let self, let button else { return }
        if on { self.hovered.insert(ObjectIdentifier(button)) } else { self.hovered.remove(ObjectIdentifier(button)) }
        if button === self.done { self.onDoneHover?(on) }
        self.updateDividers()
      }
    }
    keep.onHover = { [weak self] on in
      guard let self else { return }
      if on { self.hovered.insert(ObjectIdentifier(self.keep)) } else { self.hovered.remove(ObjectIdentifier(self.keep)) }
      self.updateDividers()
    }
    // ⌄: the list's own press surface over the glyph (it opens and closes the list), its hover and press shown below.
    chevronSurface.pointer = true
    chevronSurface.list = workspaceList
    workspaceList?.attach(anchor: chevronSurface)
    chevronSurface.onHover = { [weak self] on in
      guard let self else { return }
      if on { self.hovered.insert(ObjectIdentifier(self.chevron)) } else { self.hovered.remove(ObjectIdentifier(self.chevron)) }
      self.chevron.forcedHover = on || self.listShown
      // Back on ⌄ while the list shows: still dismissed, or closing the list would bring the tip up under the pointer.
      self.tipDismissed = on && self.listShown
      self.updateDividers()
    }
    chevronSurface.onPress = { [weak self] pressed in if pressed { self?.tipDismissed = true } }
    tips = [
      TwinToolTip(on: done, app: app) { [weak self] in
        guard let self else { return [] }
        if self.tab.locked { return [DewToolTip("Locked: back to the main window", shortcut: self.app.keycaps(.doneMainPage))] }
        return [DewToolTip(self.tab.isApplet ? "Done: back to the main window" : "Mark as done", shortcut: self.app.keycaps(.doneMainPage))]
      },
      TwinToolTip(on: popIn, app: app) { [weak self] in
        guard let self else { return [] }
        return [DewToolTip("Back to the main window", shortcut: self.app.keycaps(.toggleMainPagePopOut))]
      },
      TwinToolTip(on: keep, app: app) { [weak self] in
        guard let self else { return [] }
        return [DewToolTip("Keep it in the main window", shortcut: self.app.keycaps(.toggleMainPagePopOut))]
      },
      TwinToolTip(on: chevronSurface, app: app) { [weak self] in
        guard let self, !self.state.showWorkspaceList, !self.tipDismissed else { return [] }
        return [DewToolTip("Another workspace", shortcut: self.app.keycaps(.moveMainPage))]
      },
    ]
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.tab.locked
      _ = self.tab.workspace?.id
      _ = self.tab.workspace?.title
      // The Keep button's icon image, once it loads (it draws what's read here: `TwinWorkspaceIcon.draw(_:loaded:…)`).
      if let icon = self.tab.workspace?.workspaceIcon { _ = TwinWorkspaceIcon.loadedImage(icon) }
      _ = self.state.showWorkspaceList
    }, changed: { [weak self] _ in
      guard let self else { return }
      self.readState()
      self.chevron.forcedHover = self.listShown || self.hovered.contains(ObjectIdentifier(self.chevron))
      self.needsLayout = true
      self.superview?.needsLayout = true
    })
    readState()
  }

  /// The page's lock and workspace and the list, for `layout`; the Keep button's words (outside layout).
  private func readState() {
    locked = tab.locked
    workspace = tab.workspace
    let shown = state.showWorkspaceList
    if shown, !listShown { tipDismissed = true }
    listShown = shown
    if state.external, let workspace { keep.show(workspace, loaded: TwinWorkspaceIcon.loadedImage(workspace.workspaceIcon)) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var external: Bool { state.external && workspace != nil }

  override var fittingSize: NSSize {
    let w = Metrics.leftIconWidth
    let inner = external ? w + 1 + keep.fittingSize.width + 1 + (workspaceList != nil ? w : 0) : w + 1 + w
    return NSSize(width: inner + 2 * Metrics.tabPadding, height: Metrics.tabPillHeight)
  }

  private func updateDividers() {
    let lit = { (view: NSView) in self.hovered.contains(ObjectIdentifier(view)) }
    let doneLit = lit(done)
    let hidden: [Bool] = external
      ? [doneLit || lit(keep), lit(keep) || lit(chevron) || listShown]
      : [doneLit || lit(popIn), true]
    for (d, hide) in zip(dividers, hidden) {
      TwinLayerMotion.set(d, "opacity", to: hide ? 0 : 1, animation: AnimationPolicy.app(.easeInOut(duration: 0.1)))
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    background.frame = bounds
    let w = Metrics.leftIconWidth
    let box = CGRect(x: Metrics.tabPadding, y: Metrics.tabPadding, width: bounds.width - 2 * Metrics.tabPadding,
                     height: Metrics.tabPillHeight - 2 * Metrics.tabPadding)
    var x = box.minX
    done.shownSymbol = locked ? "lock.fill" : "checkmark"
    done.frame = CGRect(x: x, y: box.minY, width: w, height: box.height)
    x += w
    for d in dividers { d.backgroundColor = NSColor.labelColor.opacity(0.12).cgColor(in: appearance) }
    func divider(_ k: Int) {
      dividers[k].frame = CGRect(x: x, y: box.midY - 7, width: 1, height: 14)
      x += 1
    }
    popIn.isHidden = external
    keep.isHidden = !external
    chevron.isHidden = !external || workspaceList == nil
    chevronSurface.isHidden = chevron.isHidden
    dividers[1].isHidden = !external
    divider(0)
    if external {
      let kw = keep.fittingSize.width
      keep.frame = CGRect(x: x, y: box.minY, width: kw, height: box.height)
      x += kw
      divider(1)
      if workspaceList != nil {
        chevron.frame = CGRect(x: x, y: box.minY, width: w, height: box.height)
        chevronSurface.frame = chevron.frame
      }
    } else {
      popIn.frame = CGRect(x: x, y: box.minY, width: w, height: box.height)
    }
    updateDividers()
  }

  /// "Keep in <workspace> <workspace icon>" (a page row's text action: 13 pt, primary 50 %, 60 % hovered, 6 pt in, at
  /// most 240 pt): the page stays in that workspace and shows in the main window. The icon ends the sentence
  /// (2026-11-29); a long name truncates before it.
  final class KeepButton: NSView {
    /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var action: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    private let app: AppState
    private let tab: BrowserTab
    private let lead = TwinLabel(labelWithString: "Keep in")
    private let icon = TwinStillLayer()
    private let name = TwinLabel(labelWithString: "")
    private var iconSize = CGSize(width: 13, height: 13)
    private var hovering = false
    /// The hover as last laid out: only a change of it eases, as today's `tabActionStyle`
    /// (`.animationWrapper(.easeInOut(duration: 0.1), value: hovering)`).
    private var shownHovering: Bool?
    private var pressed = false
    private var tracking: NSTrackingArea?
    private let content: NSView = TwinFirstMouseFromSuperview()

    init(app: AppState, tab: BrowserTab) {
      self.app = app
      self.tab = tab
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = Metrics.tabActionCornerRadius
      layer?.cornerCurve = .continuous
      content.wantsLayer = true
      addSubview(content)
      for label in [lead, name] {
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        content.addSubview(label)
      }
      icon.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
      content.layer?.addSublayer(icon)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var workspace: Workspace?
    /// The workspace's icon and its loaded image (an image or site icon), taken in `show` (layout reads only these: port
    /// rule 1).
    private var shownIcon: WorkspaceIcon?
    private var shownLoaded: NSImage?
    /// Dew's own workspaces' tile glyph, drawn in the icon's place (`SpecialWorkspaceGlyph`).
    private var shownGlyph: SpecialWorkspaceGlyph?

    /// `loaded`: `TwinWorkspaceIcon.loadedImage` of its icon, as the owner's observation read it.
    func show(_ workspace: Workspace, loaded: NSImage?) {
      self.workspace = workspace
      shownIcon = workspace.workspaceIcon
      shownGlyph = SpecialWorkspaceGlyph.glyph(for: workspace)
      shownLoaded = loaded
      // The icon's box as `layout` draws it (a glyph's 16 pt, else 13), known now: the header asks `fittingSize` before
      // this button's first layout, and the 13 pt it had then left the pill 3 pt short and the workspace's name cut
      // ("Shared with…") wherever nothing laid the header out again.
      if case .symbolOrEmoji = workspace.workspaceIcon { iconSize = CGSize(width: 16, height: 16) } else { iconSize = CGSize(width: 13, height: 13) }
      name.stringValue = workspace.displayTitle
      setAccessibilityLabel("Keep in \(workspace.displayTitle)")
      needsLayout = true
    }

    override var fittingSize: NSSize {
      let text = (lead.intrinsicContentSize.width - 4) + 4 + iconSize.width + 4 + (name.intrinsicContentSize.width - 4)
      return NSSize(width: min(240, text + 12), height: Metrics.tabPillHeight - 2 * Metrics.tabPadding)
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      // The fill and the words ease on the hover's 0.1 s only when the hover changed: a theme switch or any other layout
      // gives the new colours at once, as does the first layout.
      let hoverChanged = shownHovering.map { $0 != hovering } ?? false
      shownHovering = hovering
      let motion = hoverChanged ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil
      if let layer {
        TwinLayerMotion.replace(layer, "backgroundColor", to: NSColor.labelColor.opacity(hovering ? 0.08 : 0).cgColor(in: appearance), animation: motion)
      }
      // Primary 50 → 60 %: the words crossfade on the same curve.
      if let motion, let layer = content.layer {
        let fade = CATransition()
        fade.duration = motion.duration  // motion: the policy's curve (AnimationPolicy.app above)
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(fade, forKey: "twin.hover")
      }
      let ink = NSColor.labelColor.opacity(hovering ? 0.6 : 0.5)
      lead.textColor = ink
      name.textColor = ink
      content.frame = bounds
      // `OpenInWorkspaceIcon`: the workspace's icon at the text's size (glyphs 3 pt larger), images r3.
      if let shown = shownIcon {
        var box: CGFloat = 13
        if case .symbolOrEmoji = shown { box = 16 }
        if let drawn = TwinWorkspaceIcon.draw(shown, glyph: shownGlyph, loaded: shownLoaded, color: nil, fontSize: 13, weight: .regular, box: box, imageCornerRadius: 3,
                                              maxGlyphWidth: nil, appearance: appearance, scale: scale) {
          drawn.apply(to: icon)
          icon.contentsScale = scale
          iconSize = CGSize(width: box, height: box)
          var x: CGFloat = 6
          let ls = lead.intrinsicContentSize
          lead.frame = CGRect(x: x - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
          x += ls.width - 4 + 4
          // The name, cut short enough to leave the icon its 4 pt gap and box before the 6 pt edge.
          let ns = name.intrinsicContentSize
          let nameWidth = max(0, min(ns.width, bounds.width - 6 - box - x))
          name.frame = CGRect(x: x - 2, y: (bounds.height - ns.height) / 2, width: nameWidth, height: ns.height)
          x += nameWidth - 4 + 4
          icon.frame = drawn.frame.offsetBy(dx: x, dy: (bounds.height - box) / 2)
        }
      }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    private func setPressed(_ on: Bool) {
      guard on != pressed, let layer = content.layer else { return }
      pressed = on
      let s: CGFloat = on ? 0.95 : 0.9999
      let c = CGPoint(x: bounds.width * (0.5 - layer.anchorPoint.x), y: bounds.height * (0.5 - layer.anchorPoint.y))
      var t = CATransform3DMakeTranslation(c.x, c.y, 0)
      t = CATransform3DScale(t, s, s, 1)
      t = CATransform3DTranslate(t, -c.x, -c.y, 0)
      TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: t),
                              animation: AnimationPolicy.app(on ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3)))
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovering = true; onHover?(true); needsLayout = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovering = false; onHover?(false); needsLayout = true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) { setPressed(true) }
    // Pointer action: none — a button
    override func mouseDragged(with event: NSEvent) { setPressed(bounds.contains(convert(event.locationInWindow, from: nil))) }
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      setPressed(false)
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }
}

/// A link from another app's first mini-window (`MiniWindowExternalTip`): "Fresh from another app" (body semibold), where
/// links from other apps open and where this page is kept, that a site can always go to one workspace (a waypoint; not
/// for a private page), and its keys (callout, 80 %), 5 pt apart, white where it reads on the accent (else a dark ink), on
/// the accent (r9), 9 pt above and below, 12 pt in, 26 at the right for ✕; 290 pt wide; Apple's big shadow.
@MainActor
final class TwinMiniWindowTip: NSView {
  private let titleLabel = TwinLabel(labelWithString: "Fresh from another app")
  private let textLabel = TwinWrapLabel(wrappingLabelWithString: "")
  private let siteLabel = TwinWrapLabel(wrappingLabelWithString: "")
  private let keysLabel = TwinWrapLabel(wrappingLabelWithString: "")
  private let close = NSButton()
  private let dismiss: () -> Void
  private let app: AppState

  init(app: AppState, tab: BrowserTab, dismiss: @escaping () -> Void) {
    self.app = app
    self.dismiss = dismiss
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 9
    layer?.cornerCurve = .continuous
    // `withElevation(.high)`'s faint wide shadow (9 % r80 4 down), outside the tip only, so it can't tint the accent.
    wide.actions = ["bounds": NSNull(), "position": NSNull()]
    wideShape.actions = ["bounds": NSNull(), "position": NSNull(), "shadowPath": NSNull()]
    wideShape.shadowColor = NSColor.black.cgColor
    wideShape.shadowOpacity = 0.09
    wideShape.shadowRadius = 80
    wide.addSublayer(wideShape)
    wideMask.fillRule = .evenOdd
    wide.mask = wideMask
    layer?.insertSublayer(wide, at: 0)
    wideShape.shadowOffset = TwinShadow.offset(down: 4, for: wideShape)
    titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
    for label in [textLabel, siteLabel, keysLabel] { label.font = .systemFont(ofSize: 12) }
    let shortcuts = app.commandSystem?.env.shortcuts
    // Each half only with its key: a command without a shortcut has nothing to teach.
    let keys = [shortcuts?.glyphs(for: .toggleMainPagePopOut).map { "\($0) keeps it open" },
                shortcuts?.glyphs(for: .doneMainPage).map { "\($0) when you're done" }].compactMap { $0 }
    let home = tab.workspace?.displayTitle ?? "its workspace"
    textLabel.stringValue = "Links from other apps open in this small window. This one is kept in \(home)."
    // Not for a private page: rules are saved, and its site stays private (`openInWorkspace`).
    let site = tab.workspace?.isPrivate == true ? nil : LinkRule.siteText(for: tab.url)
    siteLabel.stringValue = site.map { "Always want \($0) in one workspace? Pick it in the list up here and keep Remember on. That's a waypoint." } ?? ""
    siteLabel.isHidden = site == nil
    keysLabel.stringValue = keys.joined(separator: " · ")
    keysLabel.isHidden = keys.isEmpty
    close.isBordered = false
    close.title = ""
    close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")?
      .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))
    close.target = self
    close.action = #selector(tapClose)
    TwinAccessibility.setIdentifier("miniWindow.tip.dismiss", on: close)
    // `.dewPlain`: the pointing hand.
    TwinPointer.button(close) { [weak self] in self?.close.isEnabled ?? false }
    for view in [titleLabel, textLabel, siteLabel, keysLabel, close] as [NSView] { addSubview(view) }
    setAccessibilityIdentifier("miniWindow.tip")
    E2EViewFramesTwin.tag(self, "miniWindow.tip.\(tab.id.uuidString)")
    E2EViewFramesTwin.tag(close, "miniWindow.tip.dismiss")
    accent = app.palette.accent
    accentObservation = TwinObservation(value: { [weak app] in app?.palette.accent }, changed: { [weak self] _ in
      guard let self else { return }
      self.accent = self.app.palette.accent
      self.needsLayout = true
    })
  }

  /// The accent it's drawn on, read outside layout (port rule 1).
  private var accent: NSColor = .clear
  private var accentObservation: TwinObservation?

  private let wide = TwinStillLayer()
  private let wideShape = TwinStillLayer()
  private let wideMask = TwinStillShapeLayer()

  private func layoutWideShadow() {
    let reach: CGFloat = 200
    wide.frame = bounds.insetBy(dx: -reach, dy: -reach)
    wideShape.frame = wide.bounds
    let shape = TwinShapes.continuous(CGRect(x: reach, y: reach, width: bounds.width, height: bounds.height), radius: 9)
    wideShape.shadowPath = shape
    let mask = CGMutablePath()
    mask.addRect(wide.bounds)
    mask.addPath(shape)
    wideMask.frame = wide.bounds
    wideMask.path = mask
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Today's `the mini-window's tip` sets `miniWindow.tip` on a container that isn't an element: each element in it carries the id
  /// (`TwinAccessibility.identified`).
  override func accessibilityChildren() -> [Any]? {
    TwinAccessibility.identified(accessibilityIdentifier(), super.accessibilityChildren() ?? [])
  }

  override var isFlipped: Bool { true }

  @objc private func tapClose() { dismiss() }

  override var fittingSize: NSSize {
    let width: CGFloat = 290
    let ts = titleLabel.intrinsicContentSize
    var h = 9 + ts.height
    for label in [textLabel, siteLabel, keysLabel] where !label.isHidden {
      h += 5 + label.sizeThatFits(NSSize(width: width - 12 - 26 + 4, height: .greatestFiniteMagnitude)).height
    }
    return NSSize(width: width, height: ceil(h + 9))
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let accent = self.accent
    layer?.backgroundColor = accent.cgColor(in: appearance)
    // Unclipped, here, once it's in its window: a view that clips to its bounds (AppKit's default) masks its layer once it
    // has a corner radius, and the mask cut both shadows away; and AppKit sets clipsToBounds back to true when the view
    // is added, so the init's false never held.
    clipsToBounds = false
    // `withElevation(.high)`'s near shadow (30 % r10 7 down) on its own layer, set here, once it's in its window: AppKit
    // resets a view's own layer shadow set before the view is added (measured:
    // shadowOpacity 0 after addSubview), so the shadow set in init never showed.
    layer?.shadowColor = NSColor.black.cgColor
    layer?.shadowOpacity = 0.3
    layer?.shadowRadius = 10
    // 7 down the screen: +y is down where the layer's contents are flipped (TwinShadow.offset reads the same), which
    // it can tell now it's in its view tree.
    layer?.shadowOffset = CGSize(width: 0, height: layer?.contentsAreFlipped() == true ? 7 : -7)
    layoutWideShadow()
    let ink = NSColor.white.readable(on: accent)
    titleLabel.textColor = ink
    textLabel.textColor = ink
    siteLabel.textColor = ink
    keysLabel.textColor = ink.opacity(0.8)
    close.contentTintColor = NSColor.white.readable(on: accent, minimum: Contrast.icon, opacity: 0.8).opacity(0.8)
    let ts = titleLabel.intrinsicContentSize
    titleLabel.frame = CGRect(x: 12 - 2, y: 9, width: min(ts.width, bounds.width - 12 - 26 + 4), height: ts.height)
    var y = titleLabel.frame.maxY
    for label in [textLabel, siteLabel, keysLabel] where !label.isHidden {
      let size = label.sizeThatFits(NSSize(width: bounds.width - 12 - 26 + 4, height: .greatestFiniteMagnitude))
      label.frame = CGRect(x: 12 - 2, y: y + 5, width: size.width, height: size.height)
      y = label.frame.maxY
    }
    close.frame = CGRect(x: bounds.width - 8 - 14, y: 8, width: 14, height: 14)
  }
}

extension TwinMiniWindowRoot {
  /// The page's question layer: black at 10 % over the page (its corners), taking clicks only while a question shows.
  final class QuestionLayer: NSView {
    /// Today's tap area takes no click into a window that isn't key or with Dew behind (its SwiftUI gesture ignores the
    /// window-activating click); a background test run's posted press is no such click (`TwinActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !TwinActivatingPress.isActivating(in: window) }
    var tap: (() -> Void)?
    var takesClicks = false
    var cornerRadius: CGFloat = 0 { didSet { layer?.cornerRadius = cornerRadius } }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.backgroundColor = NSColor.black.withAlphaComponent(0.1).cgColor
      layer?.masksToBounds = true
      layer?.cornerCurve = .continuous
      layer?.opacity = 0
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { takesClicks ? super.hitTest(point) : nil }
    /// The question's card is inside this layer: a click on the card that nothing in it takes comes up to here, and
    /// isn't a click beside it.
    private var clickOut = TwinClickOut()
    // Pointer action: none — a click beside the question answers no
    override func mouseDown(with event: NSEvent) { clickOut.down(event, on: self) }
    // Pointer action: none — a click beside the question answers no
    override func mouseUp(with event: NSEvent) { if clickOut.up(event, on: self) { tap?() } }
  }
}
