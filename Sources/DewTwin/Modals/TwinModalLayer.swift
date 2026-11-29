import AppKit
import DewCore

/// The command system's backdrop showing now (`CommandSystem.modalBackdrop`): in the twin the modal layer, which draws its
/// own backdrop (today's `ModalBackdropNSView`, inside `CommandModalLayer`).
typealias ModalBackdropNSView = TwinModalLayer

/// The command system's modal layer (Modals/CommandModalLayer.swift's `CommandModalLayer`, `CommandModalLayerHost` and
/// `ModalBackdropLayer`, in AppKit): the backdrop, fading in on slowSmooth and out on fastSnap, then the current modal
/// centred at its width (`ModalLayout`), its top `topOffset` plus the top bar below the window's top, with the floating
/// glass panel's shadow around it. Clicks and hover pass through while no command modal shows. Built afresh for each
/// presentation (`modalID`), as today's `.id(modalID)`, but the command bar: the main window's layer keeps its card
/// between openings (today's `KeptCommandBar`), hidden while closed, opened again with each opening's new model.
///
/// Every command modal today has, or today's backend-stub card where this build lacks its system; the "not built" card
/// only for a case no route knows (logged). Not built yet: the blurred backdrop before macOS 26, the shadow before
/// macOS 26 (`TwinStub`).
@MainActor
final class TwinModalLayer: NSView {
  private let app: AppState
  private let system: CommandSystem
  private let backdrop = Backdrop()
  private let panelShadow = TwinCardShadow(style: .glassPanel)
  /// The panel's shadow frame for E2E (`glassPanelShadow`'s `.e2eFrame("glassPanel.shadow")`): the glass it goes round.
  private let panelShadowFrame = TwinThemePickerPanel.Probe()
  private var content: NSView?
  /// The last command bar this layer showed (Lazy Search, ⌘K's command list, ⌘T's and Space's bars: all `.lazySearch`):
  /// its card stays in the layer, hidden (`TwinLazySearch.close`), and the next opening shows it again with that opening's
  /// model (`reopen`). The main window's layer only: a mini-window's makes its bar afresh each time (a kept card there would
  /// stay in every mini-window). `DEW_COMMAND_CARD_FRESH=1` (`CommandModalLayer.rebuildsCommandBar`): made afresh.
  private var keptBar: TwinLazySearch?
  /// The tour's first step, while it has Lazy Search open: its line over the bar, in the bar's own 💡 pill
  /// (CommandModalLayer's `ModalHintPill(title: hints.lazySearchLine)` overlay), and what it says.
  private var tourLine: TwinModalSearchList.HintPill?
  private var tourLineText: String?
  /// The line as its observation last read it (`layout()` reads this, not the hints).
  private var wantedTourLine: String?
  private var tourLineObservation: TwinObservation?
  /// Lazy Search's answer over the bar (LazySearchView's `LazySearchAnswerAboveBar` overlay): for the bar shown now, its
  /// model and opening; not while the tour's line has that place.
  private var answerAboveBar: TwinLazySearchAnswerAboveBar?
  /// The contextual tip beside a Lazy Search row (CommandModalLayer's `LazySearchSideTipModifier`): what its observation
  /// last read (the tip and the option it's about), the bar and model it reads them from, the card and the row's spot.
  private struct SideTipWanted: Equatable {
    var model: HintCardModel
    var optionID: String
  }
  private var wantedSideTip: SideTipWanted?
  private var sideTipObservation: TwinObservation?
  private weak var sideTipBar: TwinLazySearch?
  private weak var sideTipLazyModel: LazySearchModel?
  private var sideTip: TwinLazySearchSideTip?
  /// The row the tip is about (`lazySearch.tipTargetRow`, today's `.e2eFrame` on the measured row).
  private let sideTipRow = HintAnchorSpot()
  /// Where the bar was last placed and how far down the window its top is (`barTopOffset`).
  private var sideTipBarFrame: CGRect?
  private var sideTipBarTop: CGFloat = 0
  private var keepsCommandBar: Bool { miniWindowTabID == nil && !CommandModalLayer.rebuildsCommandBar }
  /// The content last placed (the import panel's stage changes ease; a new one is placed at once).
  private weak var placedContent: NSView?
  /// What the content was built for: the presentation, and for the account's modal whether it's signed in (it's the
  /// sign-in modal signed out, following the account while it shows, as today's `ProfileModalView`).
  private var contentKey: ContentKey?
  private struct ContentKey: Equatable {
    var id: UUID
    var signedIn: Bool?
  }
  /// The modal shown, as `sync()` last read it (`layout()` reads this, not the modal centre).
  private var shownModal: Modal?
  private var shown = false
  private var fade = 0
  /// E2E (`motion-length`): the backdrop's opacity on screen now (the render server's, mid-fade), as today's
  /// `ModalBackdropNSView.e2eHostOpacity`.
  var e2eBackdropOpacity: Float { backdrop.isHidden ? 0 : backdrop.layer.map { $0.presentation()?.opacity ?? $0.opacity } ?? 0 }
  /// Today's `ModalBackdropNSView.e2eHostOpacity`, for the shared tests (`CommandSystem.modalBackdrop`).
  var e2eHostOpacity: Float { e2eBackdropOpacity }
  /// The modal the backdrop is behind, and the one it went early for (`hideNow`), until a sync for another (or none):
  /// today's `ModalBackdropNSView.presentation` / `fadedPresentation`.
  private var presentation: UUID?
  private var fadedPresentation: UUID?
  private(set) var topBarHeight: CGFloat = 0
  private var observation: TwinObservation?
  /// Ctrl-Tab's recent pages (`RecentPagesSwitcherView`), in the main window's layer.
  private var recentPages: TwinRecentPagesSwitcher?
  /// A mini-window's own layer (`CommandModalLayer(miniWindowTabID:)`): the command modals presented while it was key
  /// (Save password?, credentials, …), over its page; nil, the main window's.
  private let miniWindowTabID: UUID?

  /// The max glass twin (today's `CommandModalHostingView`): in a window lying opaque over its desktop picture, the main
  /// window's layer reports itself opaque, so a close's redraw stops at it instead of reaching the window frame; `nomodalopaque` turns it off, the `modalopaque` measuring switch on everywhere. Asked of this layer's own
  /// window (`liesOpaque`), never of another window's. Its layer stays non-opaque, so nothing turns black. Never a
  /// mini-window's layer (its window is see-through).
  override var isOpaque: Bool {
    guard miniWindowTabID == nil else { return super.isOpaque }
    return MaxGlass.tests.contains("modalopaque")
      || (MaxGlassWallpaperView.liesOpaque(window) && !MaxGlass.tests.contains("nomodalopaque"))
      || super.isOpaque
  }

  init(app: AppState, system: CommandSystem, miniWindowTabID: UUID? = nil) {
    self.app = app
    self.system = system
    self.miniWindowTabID = miniWindowTabID
    super.init(frame: .zero)
    TwinLayerTabLinks.install()
    wantsLayer = true
    backdrop.alphaValue = 0
    backdrop.isHidden = true
    backdrop.tap = { [weak system] in system?.env.modals.clickOut(keyboardShortcut: false) }
    backdrop.app = app
    addSubview(backdrop)
    addSubview(panelShadow)
    addSubview(panelShadowFrame)
    E2EViewFramesTwin.tag(panelShadowFrame, "glassPanel.shadow")
    // Ctrl-Tab's recent pages, over the backdrop and under a modal (the main window's only).
    if miniWindowTabID == nil {
      let switcher = TwinRecentPagesSwitcher(app: app, env: system.env)
      // (Under the modal's shadow, which goes with the modal.)
      addSubview(switcher, positioned: .below, relativeTo: panelShadow)
      recentPages = switcher
    }
    if miniWindowTabID == nil {
      // Where a key that opens the bar lays the bar out at once (`CommandSystem.modalHostingView`): this window's
      // layer (`AppState.commandLayerView`; today's is `CommandLayer`'s, beside the root), or with
      // `DEW_COMMAND_LAYER_IN_ROOT=1` the root's (`modalHostingViewInRoot`). The twin's is this view in either arm.
      app.commandLayerView = self
      system.modalHostingViewInRoot = self
      // DEW_TWIN_COUNTS=1: each command modal and who presented it, into twin-input.log.
      TwinInputLog.watchModals(system.env)
    }
    // Value-compared: `modal` changes only with a new `modalID` (`ModalCenter.present`).
    observation = TwinObservation(value: { [weak self] () -> TwinReads in
      var r = TwinReads()
      guard let self else { return r }
      let modals = self.system.env.modals
      r.add(modals.modal != nil)
      r.add(modals.modalID)
      r.add(modals.showingInMiniWindowTabID)
      r.add(modals.blurBackground)
      r.add(self.system.env.settings.settings.allowBlurBehindModals)
      r.add(self.profileSignedIn(modals.modal))
      r.add(self.isActiveWindowsLayer)
      return r
    }, changed: { [weak self] _ in self?.sync() })
    wantedTourLine = app.hints?.lazySearchLine
    tourLineObservation = TwinObservation(value: { [weak app] in app?.hints?.lazySearchLine }, changed: { [weak self] _ in
      guard let self else { return }
      self.wantedTourLine = self.app.hints?.lazySearchLine
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// A main window's layer shows the command modals only while its window is the active one (today's `CommandLayerRoot`
  /// has `CommandModalLayer` only then). The root takes this layer out when its window stops being active, but on its
  /// own observation's turn: a bar presented in the same turn as another window became active (the window opened, the
  /// bar at once: ui/your buttons' second-window ⏎) was built here too, in the window left behind, and its field took
  /// the command bar's place (`CommandBarFieldRegistry.field`) from the active window's, which then never took the
  /// keyboard. A mini-window's layer is its own.
  private var isActiveWindowsLayer: Bool { miniWindowTabID != nil || app.isActiveWindow }

  /// Shows the modal already up as it goes into its window, as today's layer does when it appears: this layer is made
  /// when its window becomes the active one, and a modal presented before that (in the same turn: the observation's
  /// first reading already had it) was never shown here, nor its bar's field given the keyboard.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { sync() }
  }

  /// `CommandModalHostingView.hitTest`: only while a command modal or the recent pages show.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let recent = miniWindowTabID == nil && system.env.recentPages.isVisible
    return recent || isActiveWindowsLayer && CommandModalLayer.showsContent(system.env.modals, miniWindowTabID: miniWindowTabID)
      ? super.hitTest(point) : nil
  }

  /// The key that opened the command bar lays it out at once (`KeyboardMonitor.layOutCommandBar`), so its field takes the
  /// keys typed while it opens: the presentation is read now, not when the turn's updates run. ⌘T's bar, shown in this
  /// (the main window's) layer (`opensNewPage`), brings the whole window up to date first
  /// (`TwinRootView.catchUpForCommandBar`): its New Page, a new one or a kept one it reuses, the top bar and the sidebar's
  /// row go to the screen in one commit with the bar, as today's. Every other bar (⌘K, Space, ⌘L, a mini-window's) lays
  /// out only itself, as today's lays out only the modal host: a page switch still waiting (j's 100 ms debounce) shows
  /// when its refresh runs, under the bar.
  override func layoutSubtreeIfNeeded() {
    let modals = system.env.modals
    if miniWindowTabID == nil, modals.modalID != contentKey?.id, Self.opensNewPage(modals),
       let root = superview as? TwinRootView, root.catchUpForCommandBar(), contentKey?.id == modals.modalID {
      // The catch-up's flush ran this layer's update (`sync`) and the root's pass laid it out: only what's left.
      super.layoutSubtreeIfNeeded()
      return
    }
    sync()
    super.layoutSubtreeIfNeeded()
  }

  /// The modal is ⌘T's bar, shown in the main window. It's known by the modal itself, not by state kept for it:
  /// `newPageCommand` (⌘T and "New page in side", which make or reuse the New Page first) and `openCommandBar(.newPage)`
  /// are the only ones that present Lazy Search with `createLastTab`, and its request has no `tabID`, so it never shows
  /// in a mini-window (`Modal.canShowInMiniWindow`); the check is that it isn't (`showingInMiniWindowTabID`). Read for
  /// one opening only (its `modalID`, before this layer has synced it): a later bar is another modal with its own
  /// request, so nothing carries over to it.
  static func opensNewPage(_ modals: ModalCenter) -> Bool {
    guard case .lazySearch(let request)? = modals.modal else { return false }
    return request.createLastTab && modals.showingInMiniWindowTabID == nil
  }

  /// For the command bar's commit lines and first-commit check (`TwinCommandBarCommits`): the bar is this layer's
  /// content, in the window and shown, and laid out (this layer and the bar have no layout pending).
  var commandBarCommitState: (bar: Bool, barLaidOut: Bool) {
    guard let bar = content as? TwinLazySearch, bar.window != nil, !bar.isHiddenOrHasHiddenAncestor else { return (false, false) }
    return (true, !needsLayout && !bar.needsLayout)
  }

  /// Where the layer is: the window's size, and the top bar's bottom (modals sit below it).
  func place(size: CGSize, topBarHeight: CGFloat) {
    self.topBarHeight = topBarHeight
    frame = CGRect(origin: .zero, size: size)
    needsLayout = true
  }

  /// The tour's line over Lazy Search's bar by its own height and a gap (40 pt, 6 pt: `ModalHintPill.lineHeight`), over the
  /// bar, not in its layout, taking no clicks; it comes up and fades in with the bar, over 0.2 s (main 2dc439b91: the ask
  /// moving from the card to here should read as one; it came 0.25 s after, over 0.3 s), as the bar's own pill.
  private func placeTourLine(over bar: CGRect?) {
    let line = bar == nil ? nil : wantedTourLine
    if line != tourLineText {
      tourLine?.removeFromSuperview()
      tourLine = nil
      tourLineText = line
      if let line {
        let pill = TwinModalSearchList.HintPill(app: app, hint: .init(title: line, showAfter: 0, fadeInDuration: 0.2))
        pill.takesClicks = false
        E2EViewFramesTwin.tag(pill, "lazySearch.tourLine")
        addSubview(pill)
        tourLine = pill
      }
    }
    guard let bar, let tourLine else { return }
    tourLine.frame = CGRect(x: bar.minX, y: bar.minY - 40 - 6, width: bar.width, height: 40)
  }

  /// Lazy Search's answer over its bar (LazySearchView's `.overlay(alignment: .top)`, hung from the card's top edge): the
  /// bar's width, 8 pt over it, as tall as it is, its bottom fixed (its credit opens upward). Only for the bar shown now
  /// (`isShown`), while it has an answer, and not while the tour's line is over the bar (`lazySearchAboveBarTaken`). Made
  /// afresh for each opening (today's `.id(sessionID)`); `top` is the room over the bar (`lazySearchRoomAboveBar`).
  private func placeAnswerAboveBar(over bar: CGRect?, top: CGFloat) {
    let search = content as? TwinLazySearch
    guard let bar, let search, search.isShown, wantedTourLine == nil else {
      answerAboveBar?.stop()
      answerAboveBar?.removeFromSuperview()
      answerAboveBar = nil
      return
    }
    let view: TwinLazySearchAnswerAboveBar
    if let shownView = answerAboveBar, shownView.model === search.model, shownView.sessionID == contentKey?.id {
      view = shownView
    } else {
      answerAboveBar?.stop()
      answerAboveBar?.removeFromSuperview()
      view = TwinLazySearchAnswerAboveBar(app: app, system: system, model: search.model, sessionID: contentKey?.id)
      view.changed = { [weak self] in self?.needsLayout = true }
      addSubview(view, positioned: .above, relativeTo: search)
      answerAboveBar = view
    }
    view.roomAboveBar = top
    let height = view.prepare(width: bar.width)
    view.isHidden = height <= 0
    guard height > 0 else { return }
    view.frame = CGRect(x: bar.minX, y: bar.minY - 8 - height, width: bar.width, height: height)
    view.needsLayout = true
  }

  /// `y` on the window's pixel grid (SwiftUI rounds a view's origin to its display's pixels).
  private func pixelAligned(_ y: CGFloat) -> CGFloat {
    let scale = window?.backingScaleFactor ?? 2
    return (y * scale).rounded() / scale
  }

  /// The account's modal: whether it's signed in (nil for another modal).
  private func profileSignedIn(_ modal: Modal?) -> Bool? {
    guard case .profileView = modal else { return nil }
    guard let account = system.env.backend?.account else { return false }
    return account.isSignedIn && account.profile != nil
  }

  /// The backdrop gone now, with no fade, ahead of the sync that clears the modal (`CommandSystem.hideModalLayerUntilCommitted`):
  /// the layer is hidden with the Workspaces sheet, and a fade out still running when the layer showed again a frame or so
  /// later brought the dim back for a moment (the close's flicker, 2026-11-17; today's `ModalBackdropNSView.hideNow`, main's
  /// 15fea3f0a).
  func hideNow() {
    guard shown else { return }
    fadedPresentation = presentation
    shown = false
    fade += 1
    backdrop.layer?.removeAllAnimations()
    backdrop.layer?.opacity = 0
    backdrop.alphaValue = 0
    backdrop.isHidden = true
  }

  private func sync() {
    let modals = system.env.modals
    let shows = isActiveWindowsLayer && modals.modal != nil && CommandModalLayer.showsContent(modals, miniWindowTabID: miniWindowTabID)
    shownModal = shows ? modals.modal : nil
    // The main window's backdrop signs in with the command system while it shows (today's `registerWith`): the one the
    // Workspaces sheet's close takes down at once (`hideNow`).
    if shows, miniWindowTabID == nil { system.modalBackdrop = self }
    // Gone ahead of its modal's clearing (`hideNow`): a sync before the clear still says shown for that modal, and must not
    // bring it back. Any other sync ends the hold: the clear's, or a modal presented since (today's `update`).
    var heldGone = false
    if let faded = fadedPresentation {
      if shows && modals.modalID == faded { heldGone = true } else { fadedPresentation = nil }
    }
    if shows, !heldGone { presentation = modals.modalID }
    // The backdrop, faded by the render server.
    if !heldGone, shows != shown {
      shown = shows
      fade += 1
      let generation = fade
      if shows {
        backdrop.restart(blur: system.env.settings.settings.allowBlurBehindModals && modals.blurBackground)
        backdrop.isHidden = false
      }
      // Not gated, as today's `NSAnimationContext` fade isn't (it runs with Allow Animations off: a fix for today, not here).
      // At the app's length (`Motion`), as today's `NSAnimationContext.animate(shown ? Motion.slowSmooth : Motion.fastSnap)`;
      // the hide below waits for its end.
      let animation: Animation? = shows ? Motion.slowSmooth : Motion.fastSnap
      TwinLayerMotion.set(backdrop.layer!, "opacity", to: shows ? 1 : 0, animation: animation, gated: false)
      backdrop.alphaValue = shows ? 1 : 0
      DispatchQueue.main.asyncAfter(deadline: .now() + (animation?.duration ?? 0)) { [weak self] in
        guard let self, self.fade == generation, !self.shown else { return }
        self.backdrop.isHidden = true
      }
    }
    // The modal, made afresh for each presentation (the kept command bar opened again).
    let key = shows ? ContentKey(id: modals.modalID, signedIn: profileSignedIn(modals.modal)) : nil
    if key != contentKey {
      if let kept = keptBar, content === kept {
        // The kept command bar closes, or gives way to another modal: hidden, not taken out. Another command bar in its
        // place (⌘T, then ⌘K) is the same card opened again at once: its field keeps the keyboard meanwhile, as today's.
        var nextIsBar = false
        if shows, keepsCommandBar, let next = modals.modal, case .lazySearch = next { nextIsBar = true }
        if !nextIsBar {
          // Closing (or another modal): its field editor lets go of the keys, as a removed bar's does.
          Self.releaseKeyboard(leaving: content, in: window)
          kept.close()
        }
      } else {
        (content as? TwinLazySearch)?.dismantle()
        Self.releaseKeyboard(leaving: content, in: window)
        content?.removeFromSuperview()
      }
      content = nil
      contentKey = key
      if shows, let modal = modals.modal {
        let view: NSView
        if case .lazySearch(let request) = modal {
          let model = system.lazySearchModel(modalID: modals.modalID, request: request)
          if keepsCommandBar, let kept = keptBar {
            kept.reopen(model: model, sessionID: modals.modalID)
            view = kept
          } else {
            let bar = TwinLazySearch(system: system, app: app, model: model, sessionID: modals.modalID)
            if keepsCommandBar { keptBar = bar }
            view = bar
          }
        } else if let dialog = TwinCommandDialogs.view(for: modal, env: system.env, app: app) {
          // `ModalDialogView`s: no `contentModal.title` frame.
          (dialog as? TwinPromptCard)?.untagTitle()
          view = dialog
        } else if let list = TwinListModals.view(for: modal, env: system.env, app: app) {
          view = list
        } else if let picker = TwinShelfPicker.view(for: modal, env: system.env, app: app) {
          view = picker
        } else if let group3 = PasswordCommandModals.view(for: modal, system: system, app: app) {
          view = group3
        } else if let group2 = TwinGroup2Modals.view(for: modal, env: system.env, app: app) {
          view = group2
        } else if let shelves = TwinShelvesModals.view(for: modal, env: system.env, app: app) {
          view = shelves
        } else if case .syncBrowserView(let importTypes) = modal, let importer = system.importer {
          view = TwinSyncBrowserModalView(app: app, importer: importer, flow: importer.flow(modalID: modals.modalID, importTypes: importTypes))
        } else if let stub = TwinCommandDialogs.missingSystemStub(for: modal, env: system.env, app: app) {
          (stub as? TwinPromptCard)?.untagTitle()
          view = stub
        } else if TwinCommandDialogs.showsNothing(modal) {
          // An extension's prompt without the extension runtime, or its request already answered: nothing (today's
          // `if let … { }` with no else).
          view = TwinEmptyModal()
        } else {
          // Only a case no route above knows (today's `default: ModalStubView`).
          view = TwinModalStub.card(app: app, title: modal.screenName) { [weak system] in system?.env.modals.dismiss() }
          TwinStub.notBuilt("command modal \(modal.screenName)")
        }
        if view.superview !== self { addSubview(view) }
        content = view
        // The main window's command bar opening: what its first commit holds (and, with DEW_TWIN_COUNTS=1, each commit's).
        if miniWindowTabID == nil, view is TwinLazySearch { TwinCommandBarCommits.opened(session: modals.modalID, layer: self) }
      }
    }
    watchSideTip()
    needsLayout = true
  }

  // MARK: The side tip

  /// Follows the bar shown now (and its model: a kept bar reopens with another): which tip it has, read under observation.
  private func watchSideTip() {
    let bar = content as? TwinLazySearch
    guard bar !== sideTipBar || bar?.model !== sideTipLazyModel else { return }
    sideTipBar?.onListMoved = nil
    sideTipBar = bar
    sideTipLazyModel = bar?.model
    bar?.onListMoved = { [weak self] in self?.placeSideTip() }
    sideTipObservation = bar == nil ? nil : TwinObservation(value: { [weak self] in self?.readSideTip() }, changed: { [weak self] _ in
      guard let self else { return }
      self.wantedSideTip = self.readSideTip()
      self.placeSideTip()
    })
    wantedSideTip = readSideTip()
  }

  /// Site Search's tip while a site search is offered on Tab (beside the row Tab targets), else Ask Hindsight's while a
  /// Hindsight row shows (beside the first); none while the tour's line is over the bar (`hints.lazySearchLine`).
  private func readSideTip() -> SideTipWanted? {
    guard let bar = sideTipBar, let hints = app.hints, hints.lazySearchLine == nil else { return nil }
    let model = bar.model
    guard let tip = hints.lazySearchSideTip(for: model) else { return nil }
    let optionID: String?
    switch tip.hint {
    case .siteSearch:
      optionID = model.tabTargetIndex.flatMap { i in model.flatOptions.indices.contains(i) ? model.flatOptions[i].id : nil }
    case .hindsight:
      optionID = model.flatOptions.first(where: \.fromHindsight)?.id
    default:
      optionID = nil
    }
    return optionID.map { SideTipWanted(model: tip, optionID: $0) }
  }

  private static let sideTipGap: CGFloat = 10
  private static let sideTipEstimatedHeight: CGFloat = 96
  private static let sideTipDefaultY: CGFloat = 22
  private static let sideTipMaxY: CGFloat = 54

  /// The tip beside its row when the window has room on the bar's right (the whole card, 10 pt from the bar, 8 pt to
  /// spare) and its tip can reach the row's middle without being pushed past it; else centred over the bar (92 pt up,
  /// never above the window's top). Only while the row is in the list's visible part. Its ✓ retires it.
  private func placeSideTip() {
    guard shown, let barFrame = sideTipBarFrame, let bar = sideTipBar, bar === content, let wanted = wantedSideTip, let hints = app.hints,
          let target = bar.tipTarget(optionID: wanted.optionID), !target.row.isEmpty, !target.viewport.isEmpty,
          target.row.midY >= target.viewport.minY, target.row.midY <= target.viewport.maxY else {
      removeSideTip()
      return
    }
    let row = target.row
    let rightSpace = (bounds.width - barFrame.width) / 2
    let fitsWidth = rightSpace >= TwinLazySearchSideTip.sideWidth + Self.sideTipGap + 8
    var side: (cardY: CGFloat, tipY: CGFloat)?
    if fitsWidth {
      let maxCardY = max(0, bounds.height - sideTipBarTop - Self.sideTipEstimatedHeight - 12)
      let cardY = max(0, min(row.midY - Self.sideTipDefaultY, maxCardY))
      let ideal = row.midY - cardY
      if ideal >= Self.sideTipDefaultY - 1, ideal <= Self.sideTipMaxY + 1 {
        side = (cardY, min(max(ideal, Self.sideTipDefaultY), Self.sideTipMaxY))
      }
    }
    // Over the bar, unless the answer is there: it waits for the answer to go (`model.answerAboveBar == nil`; the answer's
    // view lays this layer out again as it comes and goes).
    if side == nil, answerAboveBar?.hasAnswer == true, answerAboveBar?.model === bar.model {
      removeSideTip()
      return
    }
    let card: TwinLazySearchSideTip
    if let shownTip = sideTip, shownTip.model == wanted.model {
      shownTip.set(side: side == nil ? nil : .leading, tipY: side?.tipY ?? Self.sideTipDefaultY)
      card = shownTip
    } else {
      sideTip?.removeFromSuperview()
      let hint = wanted.model.hint
      card = TwinLazySearchSideTip(app: app, model: wanted.model, side: side == nil ? nil : .leading,
                                   tipY: side?.tipY ?? Self.sideTipDefaultY, gotIt: { [weak hints] in
        hints?.retireContextualTip(hint, mastered: false)
      }, turnOffTips: { [weak hints, weak app] in hints?.turnOffTips(in: app) })
      addSubview(card)
      sideTip = card
    }
    let size = card.size
    if let side {
      card.frame = CGRect(x: barFrame.maxX + Self.sideTipGap, y: barFrame.minY + side.cardY, width: size.width, height: size.height)
    } else {
      card.frame = CGRect(x: (barFrame.midX - size.width / 2).rounded(), y: barFrame.minY + max(-92, -sideTipBarTop + 8),
                          width: size.width, height: size.height)
    }
    // The measured row, for the E2E suites.
    if sideTipRow.superview !== self { addSubview(sideTipRow) }
    sideTipRow.frame = row.offsetBy(dx: barFrame.minX, dy: barFrame.minY)
    E2EViewFramesTwin.tag(sideTipRow, "lazySearch.tipTargetRow")
  }

  private func removeSideTip() {
    sideTip?.removeFromSuperview()
    sideTip = nil
    if sideTipRow.superview != nil {
      E2EViewFramesTwin.untag(sideTipRow)
      sideTipRow.removeFromSuperview()
    }
  }

  /// A modal leaving with the keyboard gives it up first, as today's does when SwiftUI takes its field away. AppKit leaves
  /// a removed field's editor as the window's first responder: the next bar's field then never took the keys (they
  /// waited for it in `KeyboardMonitor`, ⌘⌫ reached nothing), and the page never got them back (`refocusDisplayedPage`
  /// skips while an NSTextView has them). An editor already left behind that way (its field out of the window) goes too.
  static func releaseKeyboard(leaving view: NSView?, in window: NSWindow?) {
    guard let window, let responder = window.firstResponder as? NSView else { return }
    let editor = responder as? NSTextView
    let holder = (editor?.isFieldEditor == true ? editor?.delegate as? NSView : nil) ?? responder
    let leaving = view.map { holder === $0 || holder.isDescendant(of: $0) } ?? false
    if leaving || holder.window !== window { window.makeFirstResponder(nil) }
  }

  override func layout() {
    let t0 = CACurrentMediaTime()
    defer {
      CommandModalHostingView.layouts += 1
      CommandModalHostingView.layoutMs += (CACurrentMediaTime() - t0) * 1000
    }
    super.layout()
    backdrop.frame = bounds
    recentPages?.frame = bounds
    guard let content, let modal = shownModal, !(content is TwinEmptyModal) else {
      placeTourLine(over: nil)
      placeAnswerAboveBar(over: nil, top: 0)
      sideTipBarFrame = nil
      removeSideTip()
      panelShadow.isHidden = true
      panelShadowFrame.isHidden = true
      return
    }
    let dimensions = ModalLayout.dimensions(for: modal)
    // The import sheet is offered what's left under its top: its height is the same on every step, less in a short window
    // (today's layer passes it `min(568, window − top − 24)`, main 33cce6829).
    (content as? TwinSyncBrowserModalView)?.offeredHeight = bounds.height - ModalLayout.topOffset(for: modal, windowHeight: bounds.height)
      - (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0)
    // A dialog card is its own width (`ModalDialogView`'s frame), centred.
    // A wide dialog is 590 pt (`ModalDialogStyle.wide`), centred on its modal's box, which may be narrower.
    let wide = content is TwinWideDialog || content is TwinAutoSyncModal || content is TwinMoveLinkRulesModal || content is any WideModal
    // A skinny card may widen to hold its buttons' row or its title (`TwinModalButtonRow`): the card's own width, no
    // wider than the layer less 20 pt each side (a mini-window's page: `ModalCardWidth.room`).
    TwinPromptCard.fitAll(in: content, room: bounds.width - 40)
    let width = (content as? TwinPromptCard)?.cardWidth ?? (wide ? TwinWideDialog.width : content is TwinAppletPicker ? TwinAppletPicker.width
      : content is TwinPreferences || content is TwinG3Modal || content is TwinSyncBrowserModalView ? content.fittingSize.width
      : dimensions.width.map { min($0, bounds.width) } ?? 480)
    let height: CGFloat
    if let search = content as? TwinLazySearch {
      if search.frame.width != width { search.frame.size.width = width; search.layoutSubtreeIfNeeded() }
      height = dimensions.height ?? search.fittingHeight
    } else if content is TwinPromptCard || wide {
      (content as? TwinPromptCard)?.maxHeight = dimensions.height
      // A wide dialog is offered what's left under its top, as today's layer pads the card down inside a window-tall
      // frame: its content gives way (Move links' list, `ScrollView.frame(maxHeight: 280)`, shrinks) so the card ends at
      // the window's bottom with its buttons showing; uncapped, the card ran past it and hid Move / Not now.
      let offered = dimensions.height ?? bounds.height - ModalLayout.topOffset(for: modal, windowHeight: bounds.height)
        - (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0)
      (content as? TwinWideDialog)?.maxHeight = offered
      (content as? TwinMoveLinkRulesModal)?.maxHeight = offered
      (content as? any WideModal)?.maxHeight = offered
      height = content.fittingSize.height
    } else if content is TwinModalSearchList || content is TwinRenameTabModal || content is TwinAppletPicker || content is TwinPreferences
                || content is TwinG3Modal {
      // The sign-in card gets the window's height less its top (the padding over it), and fits its texts to that.
      if let signIn = content as? TwinSignInModal {
        signIn.maxHeight = bounds.height - ModalLayout.topOffset(for: modal, windowHeight: bounds.height)
          - (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0) - signIn.extraTop(windowHeight: bounds.height)
      }
      height = content.fittingSize.height
    } else {
      height = dimensions.height ?? content.fittingSize.height
    }
    if content is TwinSpinner {
      // The whole window, frosted; no answer left over the bar it took the place of.
      content.frame = bounds
      panelShadow.isHidden = true
      panelShadowFrame.isHidden = true
      placeAnswerAboveBar(over: nil, top: 0)
      return
    }
    let top = ModalLayout.topOffset(for: modal, windowHeight: bounds.height) + (ModalLayout.addsTopBarHeight(modal) ? topBarHeight : 0)
      + ((content as? TwinG3Modal)?.extraTop(windowHeight: bounds.height) ?? 0)
    // In a box of a set height (auto-sync's 548; the screen share prompt's and ask-for-name's 350), a dialog card sits in
    // its middle (`.frame(width:height:)` centres it): the skinny card too, which sat ~30 pt high.
    let boxed = wide || content is TwinPromptCard ? dimensions.height.map { (($0 - height) / 2).rounded() } ?? 0 : 0
    // The Workspaces sheet takes its size from the window (`WorkspaceOverviewLayout`).
    let frame = content is TwinWorkspaceOverview
      ? TwinWorkspaceOverview.frame(in: bounds, topBarHeight: topBarHeight, top: top)
      : TwinGroup2Modals.frame(for: content, in: bounds, topBarHeight: topBarHeight, top: top)
        // On the pixel grid, as SwiftUI places today's modal: Lazy Search's top (26 % of the window) falls between pixels,
        // and a card off the grid leaves its clip views to align their content themselves, which AppKit skips now and
        // then after the card's height changes (⌘K's card after Space's): the list and the field half a point low.
        ?? CGRect(x: ((bounds.width - width) / 2).rounded(), y: pixelAligned(top + boxed), width: width, height: height)
    // Lazy Search's card follows History's edits on their motion (`TwinLazySearch.heightMotion`), only in place.
    let searchMotion: Animation? = (content as? TwinLazySearch).flatMap { search in
      placedContent === content && content.frame.width == frame.width && content.frame.minY == frame.minY ? search.heightMotion : nil
    }
    let placeMotion = searchMotion
    placedContent = content
    TwinLayerMotion.set(content, frame: frame, animation: placeMotion)
    placeTourLine(over: content is TwinLazySearch && shown ? frame : nil)
    placeAnswerAboveBar(over: content is TwinLazySearch && shown ? frame : nil, top: top)
    // The side tip beside the bar's row, or over the bar (`.lazySearchSideTip(…)`, only while the bar shows).
    watchSideTip()
    sideTipBarFrame = content is TwinLazySearch ? frame : nil
    sideTipBarTop = top
    placeSideTip()
    // Lazy Search's card draws its shadow round its own frame (`lazySearchDrawsOwnShadow`; not with
    // `DEW_LAZY_SEARCH_LAYOUT_EVERY_KEY=1`, nor before macOS 26): placed here, on the card's motion, and none of the layer's.
    let search = content as? TwinLazySearch
    search?.drawsOwnShadow = !LazySearchView.layoutEveryKey && LiquidGlass.isAvailable
    // The room Lazy Search's centred card leaves at the window's sides, where its shadow fades out instead of ending at the
    // window's edge (`CommandModalLayer.sideRoom`, `panelShadowRoom`): only Lazy Search fills its frame's width, and only
    // a set width counts. Nothing moves or resizes for it.
    let sideRoom: TwinShadowFade = modal.isLazySearch ? dimensions.width.map { barWidth in
      let gap = max(0, (bounds.width - min(barWidth, bounds.width)) / 2)
      return TwinShadowFade(leading: gap, trailing: gap)
    } ?? .none : .none
    if let search, search.drawsOwnShadow {
      panelShadow.isHidden = true
      panelShadowFrame.isHidden = true
      search.placeOwnShadow(animation: placeMotion, fade: sideRoom)
      return
    }
    // `glassPanelShadow`: around the panel's glass, 1 pt in (its rim inset), outside it only.
    if content.frame.width <= 0 || content.frame.height <= 0 || (content as? TwinG3Modal)?.drawsOwnShadow == true {
      // Nothing drawn (an empty prompt): no shadow round nothing (today's shadow follows its content's shape).
      panelShadow.isHidden = true
      panelShadowFrame.isHidden = true
    } else if LiquidGlass.isAvailable {
      panelShadow.isHidden = false
      panelShadow.frame = bounds
      // The import panel's corners are r18 (its glass's rim 1 pt in).
      let radius: CGFloat = content is TwinSyncBrowserModalView ? TwinSyncBrowserModalView.cornerRadius - 1
        : content is TwinPreferencesListModal ? TwinPreferencesListModal.cornerRadius - 1
        : content is TwinWorkspaceOverview ? TwinWorkspaceOverview.cornerRadius - 1
        // A prompt card is r18, its glass 1 pt in (today's panelOverlay), bare or wrapped (`TwinG3Modal.isR18Panel`: import
        // passwords, save card, save address, add card, sign-in).
        : content is TwinPromptCard || (content as? TwinG3Modal)?.isR18Panel == true || wide ? 17 : 13
      // A search list's hint pill isn't in it: the largest glass is (`glassPanelShadow`).
      let panel = (content as? TwinModalSearchList).map { $0.cardFrame.offsetBy(dx: content.frame.minX, dy: content.frame.minY) } ?? content.frame
      panelShadow.show([TwinCardShadow.Card(rect: panel.insetBy(dx: 1, dy: 1), cornerRadius: radius, coverRadius: radius)], fade: sideRoom,
                       animation: placeMotion)
      panelShadowFrame.isHidden = false
      panelShadowFrame.frame = panel.insetBy(dx: 1, dy: 1)
    } else {
      panelShadow.isHidden = true
      panelShadowFrame.isHidden = true
      TwinStub.notBuilt("modal elevation before macOS 26")
    }
  }

  /// The backdrop (`ModalBackdrop`): the luminosity tone and the darker surface, drawn as the one plain veil they come to
  /// (`TwinCommandSurfaces.backdropTone`); a click on it clicks out. `-TwinBackdropBlend2 direct` (measuring only): the
  /// three blend layers straight on this view's own layer, as `TwinShellModals.Backdrop`'s tone, with group opacity off
  /// so the fade doesn't draw them as a group over clear either.
  final class Backdrop: NSView {
    /// The first click into a window that isn't key (or with Dew behind) clicks out, as today's command modal backdrop
    /// (`ModalBackdropToneView`) takes it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var tap: (() -> Void)?
    weak var app: AppState?
    private let surface = TwinSurfaceLayer()
    /// The blend layers of `-TwinBackdropBlend2 direct` on this view's own layer (empty for the veil).
    private var directTone: [CALayer] = []
    /// `PageFrost` (blur behind the modal, macOS 26): the frame's glass over the whole window, the theme's frame colour at
    /// its glass fill, no rim (it was the tone instead: the rename modal's backdrop 182 against today's 189).
    private var frost: TwinPanelGlass?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      // `-TwinBackdropCI YES` (a measuring switch with `-TwinBackdropBlend2 direct`): the blend layers drawn through Core
      // Image.
      if UserDefaults.standard.bool(forKey: "TwinBackdropCI") { layerUsesCoreImageFilters = true }
      layer?.addSublayer(surface)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func restart(blur: Bool) {
      pressedAt = nil  // a press cut off by the last modal closing never closes this one
      if blur, LiquidGlass.isAvailable, let app {
        let view = frost ?? {
          let view = TwinPanelGlass(app: app)
          view.cornerRadius = 0
          view.showsRim = false
          addSubview(view, positioned: .below, relativeTo: nil)
          frost = view
          return view
        }()
        view.isHidden = false
        surface.isHidden = true
        removeDirectTone()
        needsLayout = true
        // Each showing starts afresh: the frost back, the peek allowed 0.1 s in (`.task`).
        blurred = true
        peekTimer?.cancel()
        peeking = false
        peekEnabled = false
        view.layer?.removeAllAnimations()
        view.layer?.opacity = 1
        let enable = DispatchWorkItem { [weak self] in self?.peekEnabled = true }
        enableTimer?.cancel()
        enableTimer = enable
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: enable)
        return
      }
      blurred = false
      if blur { TwinStub.notBuilt("blurred backdrop before macOS 26") }
      frost?.isHidden = true
      showTone()
    }

    /// The tone for the current appearance: the veil in the holder, or (`direct`) the blend layers on this view's layer.
    private func showTone() {
      let blend = TwinCommandSurfaces.backdropBlend
      let layers = TwinCommandSurfaces.backdropTone(appearance: effectiveAppearance, blend: blend)
      removeDirectTone()
      guard blend != .veil, let layer else {
        surface.isHidden = false
        surface.show(layers)
        return
      }
      surface.isHidden = true
      surface.show([])
      // Each layer's opacity on its own during the fade: a group would be drawn over clear, where the blends see nothing.
      layer.allowsGroupOpacity = false
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for tone in layers {
        tone.frame = bounds
        layer.addSublayer(tone)
      }
      CATransaction.commit()
      directTone = layers
    }

    private func removeDirectTone() {
      guard !directTone.isEmpty else { return }
      for tone in directTone { tone.removeFromSuperlayer() }
      directTone = []
      layer?.allowsGroupOpacity = true
    }

    /// Today's `Color.dynamic` follows a light/dark flip while the modal is up: the tone is made again for the new
    /// appearance (the frost follows on its own). Not in `layout()`.
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      guard !blurred, !isHidden else { return }
      showTone()
    }

    override func layout() {
      super.layout()
      surface.frame = bounds
      frost?.frame = bounds
      for tone in directTone { tone.frame = bounds }
    }

    /// A click out is a press and a release both on the backdrop (today's `.onTapGesture`): a mouse-up whose mouse-down
    /// went elsewhere, or was dropped (a first click into an inactive window), closes nothing.
    /// A release over the modal (or anything else over the backdrop), or after a drag, closes nothing either, as a tap
    /// gesture doesn't.
    private var pressedAt: NSPoint?
    // Pointer action: backdrop-click
    override func mouseDown(with event: NSEvent) { pressedAt = event.locationInWindow }
    // Pointer action: backdrop-click
    override func mouseDragged(with event: NSEvent) {
      guard let start = pressedAt else { return }
      if hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 10 { pressedAt = nil }
    }
    // Pointer action: backdrop-click
    override func mouseUp(with event: NSEvent) {
      guard pressedAt != nil else { return }
      pressedAt = nil
      // The window's content view takes a point in its superview's (the window's) coordinates.
      guard let hit = window?.contentView?.hitTest(event.locationInWindow), hit === self || hit.isDescendant(of: self) else { return }
      tap?()
    }

    // MARK: The peek (`ModalBackdrop`'s hover): the frost clears 0.1 s after the pointer rests on the backdrop itself (not
    // on the modal over it), slowSmooth; it's back on fastSnap when the pointer leaves.

    private var blurred = false
    private var peekEnabled = false
    private var peeking = false
    private var peekTimer: DispatchWorkItem?
    private var enableTimer: DispatchWorkItem?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: dialog-blur
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: dialog-blur
    override func mouseEntered(with event: NSEvent) { hover(event) }
    // Pointer action: dialog-blur
    override func mouseMoved(with event: NSEvent) { hover(event) }
    // Pointer action: dialog-blur
    override func mouseExited(with event: NSEvent) { setHovering(false) }

    /// On the backdrop only when it's what the pointer would click (the modal over it takes its own hover).
    private func hover(_ event: NSEvent) {
      guard let content = window?.contentView else { return }
      let hit = content.hitTest(content.convert(event.locationInWindow, from: nil))
      setHovering(hit.map { $0 === self || $0.isDescendant(of: self) } ?? false)
    }

    private var hovering = false

    private func setHovering(_ on: Bool) {
      guard on != hovering else { return }
      hovering = on
      peekTimer?.cancel()
      peekTimer = nil
      guard blurred, peekEnabled else { return }
      if on {
        let work = DispatchWorkItem { [weak self] in self?.setPeeking(true) }
        peekTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
      } else {
        setPeeking(false)
      }
    }

    private func setPeeking(_ on: Bool) {
      guard on != peeking, let layer = frost?.layer else { return }
      peeking = on
      TwinLayerMotion.set(layer, "opacity", to: on ? 0 : 1, animation: AnimationPolicy.app(on ? .slowSmooth : .fastSnap))
    }
  }
}

/// What a command modal shows when today's shows nothing (an `if let` with no else): no card, no shadow.
@MainActor
final class TwinEmptyModal: NSView {
  override var fittingSize: NSSize { .zero }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A modal not ported yet (Modals/CommandModalLayer.swift's `ModalStubView`): the skinny dialog card with the hammer, its
/// name, "This screen isn't in this build." and a "Got it!" main button that closes it.
@MainActor
enum TwinModalStub {
  static func card(app: AppState, title: String, dismiss: @escaping () -> Void) -> NSView {
    let card = TwinPromptCard(app: app, title: title, iconSpec: .symbol("hammer.fill"), text: "This screen isn't in this build.",
                              buttons: [TwinPromptCard.Button(title: "Got it!", role: .mainAction, action: dismiss)], keyRowAlways: false, identifier: "modal.dialog")
    // A `ModalDialogView`: no content card title frame.
    card.untagTitle()
    return card
  }
}

/// The command modals that are `ModalDialogView`s (Modals/CommandModalLayer.swift's `CommandModalContent`): the skinny
/// dialog card (`TwinPromptCard`) with the modal's copy and buttons.
@MainActor
enum TwinCommandDialogs {
  /// `modals`: the window's (`ModalActionButtonView`'s `commandEnvironment`). A Cancel that closes the modal is a cancel as
  /// Esc is: back to the mini-window it was opened from (`ModalCenter.cancelling`).
  static func buttons(_ buttons: [ModalButton], modals: ModalCenter?) -> [TwinPromptCard.Button] {
    buttons.map { button in
      let action: @MainActor () -> Void
      if button.style == .cancelAction, let modals {
        action = { @MainActor [weak modals] in
          guard let modals else { return button.action() }
          modals.cancelling { button.action() }
        }
      } else {
        action = button.action
      }
      return TwinPromptCard.Button(title: button.title, role: button.style, keys: button.keyboardShortcuts, shortcutEnabled: button.shortcutEnabled, isEnabled: button.isEnabled,
                                   icon: button.icon, alsoTagged: "modal.button.\(button.title)", action: action)
    }
  }

  /// The extension modals today draws nothing for when the routes above gave nothing: no extension runtime, or a request
  /// prompt whose request is gone.
  static func showsNothing(_ modal: Modal) -> Bool {
    switch modal {
    case .extensionRequestPrompt, .extensionPermissionsPrompt, .extensionPopup: return true
    // Organize's sheet with its session already gone (today's `if let … { }`, no else).
    case .organizeQuick: return true
    default: return false
    }
  }

  static func backendStub(title: String, icon: IconSpec, text: String, env: CommandEnvironment, app: AppState) -> NSView {
    TwinPromptCard(app: app, title: title, iconSpec: icon, text: text,
                   buttons: buttons([ModalButton(title: "Got it!", style: .mainAction) { [env] in env.modals.dismiss() }], modals: env.modals), keyRowAlways: false, identifier: "modal.dialog")
  }

  static let backendReason = "This needs the Dew backend and isn't in this build."
  static let extensionRuntimeReason = "This needs the extension runtime and isn't in this build."

  /// Today's `BackendStubModalView` fallbacks for the modals whose system this build hasn't got (CommandModalLayer's
  /// `if let … else BackendStubModalView`): the routes above return nil for them.
  static func missingSystemStub(for modal: Modal, env: CommandEnvironment, app: AppState) -> NSView? {
    switch modal {
    case .syncBrowserView:
      return backendStub(title: "Migrate browser", icon: .symbol("arrow.triangle.2.circlepath.circle.fill"), text: backendReason, env: env, app: app)
    case .importView(.passwords):
      return backendStub(title: "Import your passwords into Dew!", icon: .symbol("key.fill"), text: backendReason, env: env, app: app)
    case .viewCredentials:
      return backendStub(title: "Search credentials", icon: .symbol("key.fill"), text: backendReason, env: env, app: app)
    case .viewCardCredentials:
      return backendStub(title: "View cards", icon: .symbol("creditcard.fill"), text: backendReason, env: env, app: app)
    case .chooseDefaultAdBlocker:
      return backendStub(title: "Choose an ad blocker", icon: .symbol("shield.checkerboard"), text: extensionRuntimeReason, env: env, app: app)
    case .chooseDefaultPasswordManager:
      return backendStub(title: "Choose a password manager", icon: .symbol("key.fill"), text: extensionRuntimeReason, env: env, app: app)
    case .installExtensionPrompt(let name, let icon, _):
      return backendStub(title: "Install \(name)", icon: icon, text: extensionRuntimeReason, env: env, app: app)
    default:
      return nil
    }
  }

  /// `AskForNameModalView`: the dialog with the name's field and, under it, why it couldn't be saved (callout, alert).
  static func askForName(env: CommandEnvironment, app: AppState) -> NSView {
    let field = TwinG3Field(app: app, placeholder: "Name")
    let errorLabel = TwinWrapLabel(wrappingLabelWithString: "")
    errorLabel.font = .preferredFont(forTextStyle: .callout)
    errorLabel.textColor = .alert
    errorLabel.isHidden = true
    let stack = TwinG3Stack([field, errorLabel], spacing: 6)
    weak var card: NSView?
    let save = { [weak env] in
      guard let env, let backend = env.backend else { return }
      let name = field.value
      guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
      Task { @MainActor in
        do {
          try await backend.account.updateName(name)
          env.modals.dismiss()
        } catch {
          errorLabel.stringValue = DewAPIError.from(error).errorDescription ?? ""
          errorLabel.isHidden = false
          stack.needsLayout = true
          card?.needsLayout = true
          card?.superview?.needsLayout = true
        }
      }
    }
    field.onSubmit = save
    let view = TwinPromptCard(app: app, title: "How should we call you?", iconSpec: .symbol("hand.wave.fill"),
                              text: "Your Dew account doesn’t have a name yet. It shows in Settings › Account and in Dew Agent.",
                              buttons: buttons([ModalButton(title: "Done", style: .mainAction) { save() },
                                                ModalButton(title: "Later", style: .cancelAction) { [env] in env.modals.dismiss() }], modals: env.modals),
                              content: stack, keyRowAlways: false, identifier: "modal.dialog")
    card = view
    DispatchQueue.main.async { field.focus() }
    return view
  }

  static func view(for modal: Modal, env: CommandEnvironment, app: AppState) -> NSView? {
    switch modal {
    case .sensitiveOperation(let operation):
      if operation.large {
        // `style: .wide`.
        return TwinWideDialog(app: app, title: operation.presentedTitle, iconSpec: operation.presentedIcon, text: operation.message,
                              buttons: buttons(operation.presentedButtons { [env] in env.modals.dismiss() }, modals: env.modals), identifier: "modal.dialog")
      }
      return TwinPromptCard(app: app, title: operation.presentedTitle, iconSpec: operation.presentedIcon, text: operation.message,
                            buttons: buttons(operation.presentedButtons { [env] in env.modals.dismiss() }, modals: env.modals), keyRowAlways: false, identifier: "modal.dialog")
    case .modalAlert(let content, let large):
      if large {
        return TwinWideDialog(app: app, title: content.title, iconSpec: content.icon, iconFlipped: content.horizontalFlipIcon, text: content.text,
                              buttons: buttons(content.buttons, modals: env.modals), identifier: "modal.dialog")
      }
      return TwinPromptCard(app: app, title: content.title, iconSpec: content.icon, iconFlipped: content.horizontalFlipIcon, text: content.text,
                            buttons: buttons(content.buttons, modals: env.modals), keyRowAlways: false, identifier: "modal.dialog")
    // `BackendStubModalView`s, as today's: the screen's title and icon, why it isn't here, Got it!.
    case .moveLinkRules(let workspaceID):
      return TwinMoveLinkRulesModal(app: app, env: env, workspaceID: workspaceID)
    case .organizeQuick:
      // Organize's sheet: the private side's (`ModalsExtras.organizeQuick`).
      return AppExtras.modals?.organizeQuick(app: app, env: env)
    case .askForName:
      return askForName(env: env, app: app)
    case .workspaceOverview:
      return TwinWorkspaceOverview(app: app, env: env)
    case .signIn:
      return TwinSignInModal(app: app, env: env)
    case .profileView:
      return TwinProfileModal.view(env: env, app: app)
    case .autoSyncPreferences:
      return TwinAutoSyncModal(app: app, env: env)
    case .preferencesList:
      // `SitePreferencesModalView` ("Website settings"); without site settings, the stub.
      guard let sites = app.commandSystem?.sitePreferences else { return nil }
      return TwinPreferencesListModal(sites: sites, env: env, app: app)
    case .workspaceInvite:
      return backendStub(title: "Share workspace", icon: .symbol("person.2.fill"), text: "This needs the Dew backend and isn't in this build.", env: env, app: app)
    case .planUpdated:
      return backendStub(title: "You're in!", icon: .symbol("🎉"), text: "This needs the Dew backend and isn't in this build.", env: env, app: app)
    case .proFallbackModal:
      return backendStub(title: "You found a Pro feature! 🧡", icon: .symbol("star.fill"), text: "This needs the Dew backend and isn't in this build.", env: env, app: app)
    case .downloadingUpdateModal:
      return backendStub(title: "An update was found!", icon: .symbol("🙌"), text: "This needs the Dew backend and isn't in this build.", env: env, app: app)
    case .openOtherApp(_, _, let appName):
      return backendStub(title: "Opening \(appName)", icon: .symbol("arrow.up.forward.app.fill"), text: "This isn't in this build.", env: env, app: app)
    case .quitting:
      return TwinPromptCard(app: app, title: "Quitting Dew?", iconSpec: .symbol("👋"), titleKeys: ["command", "Q"],
                            text: AlertCatalogue.quitting(activeDownloads: env.context.activeDownloadCount,
                                                         dewAgentChats: env.context.dewAgentRunningChatCount), buttons: [],
                            keyRowAlways: false, emptyButtonRow: true, identifier: "modal.dialog")
    case .setSearchEngine(let engine):
      return TwinPromptCard(app: app, title: "Change default search engine", iconSpec: engine.logoIcon,
                            text: "Set **\(engine.name)** as your default search engine?", buttons: buttons([
                              // The title already says default.
                              ModalButton(title: "Use \(engine.name)", style: .mainAction) { [env] in
                                env.settings.settings.preferredSearchEngine = engine
                                env.modals.dismiss()
                              },
                              ModalButton(title: "Cancel", style: .cancelAction) { [env] in env.modals.dismiss() },
                            ], modals: env.modals), keyRowAlways: false, identifier: "modal.dialog")
    case .displayCapturePermissionPrompt(let host, let share, let deny):
      return TwinPromptCard(app: app, title: "Share your screen?", iconSpec: .symbol("rectangle.inset.filled.on.rectangle"),
                            text: "\(host) is requesting to share your screen", buttons: buttons([
                              ModalButton(title: share.title, style: .mainAction, action: share.injecting { [env] in env.modals.dismiss() }.action),
                              ModalButton(title: deny.title, style: .cancelAction, action: deny.injecting { [env] in env.modals.dismiss() }.action),
                            ], modals: env.modals), keyRowAlways: false, identifier: "modal.dialog")
    case .deleteWorkspace(let selection):
      let copy = AlertCatalogue.deleteWorkspace(selection, context: env.context)
      return TwinPromptCard(app: app, title: "Are you sure?", iconSpec: .symbol("trash.fill"), iconColor: .mildDanger, text: copy.text,
                            buttons: buttons([
                              ModalButton(title: copy.mainTitle, style: .mildDanger) { [env] in deleteWorkspaces(selection, env: env) },
                              ModalButton(title: "Cancel", style: .cancelAction) { [env] in env.modals.present(.archivedWorkspaces) },
                            ], modals: env.modals), keyRowAlways: false, identifier: "modal.dialog")
    default:
      return nil
    }
  }

  /// `CommandModalContent.deleteWorkspaces`.
  static func deleteWorkspaces(_ selection: DeleteWorkspaceSelection, env: CommandEnvironment) {
    let ctx = env.context
    switch selection {
    case .single(let id):
      ctx.deleteWorkspace(id, undoable: false)
      if ctx.archivedWorkspaces.isEmpty { env.modals.dismiss() } else { env.modals.present(.archivedWorkspaces) }
    case .multiple:
      for workspace in ctx.archivedWorkspaces { ctx.deleteWorkspace(workspace.id, undoable: false) }
      env.modals.dismiss()
    }
  }
}

/// `CommandModalHostingView`'s layout counters (Modals/CommandModalLayer.swift; CommandTrackSuites'
/// `lazySearchLayoutTests`): the twin's modal layer (`TwinModalLayer`) is the window's modal host, and counts its layout
/// passes and their main-thread time here.
@MainActor enum CommandModalHostingView {
  static var layouts = 0
  static var layoutMs = 0.0
}
