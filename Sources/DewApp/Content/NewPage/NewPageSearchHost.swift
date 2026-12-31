import AppKit
import DewCore

/// A New Page's own Lazy Search: the same bar (`LazySearch`) and model (`LazySearchModel`) as the floating one, laid on
/// the New Page's picture (`NewPageSearchLook`) instead of over the window. One per New Page view
/// (`NewPage.showSearch`), main or Side, for the page it shows.
///
/// The session is the command system's: the New Page's bar request (`createLastTab`) is presented as always, and the
/// modal layer leaves it to this host (`CommandEnvironment.isEmbeddedNewPageSearch`). The keys, the
/// first commit, type-ahead, the indexes, the spare browser and preloads follow it as they follow the floating bar.
/// Another bar or a dialog over the page sets the field aside with its text and caret (`LazySearch.setAside`); once
/// nothing is up the page's search comes back (`CommandEnvironment.restoreEmbeddedNewPageSearch`), with the same model
/// when it's still in use (`keptModel`), else a fresh one (a finish that left the page shown). Leaving the page keeps
/// what was typed with the page (`TabLiveState.searchDraft`), and showing it again brings it back (`bringBackDraft`).
///
/// The glass (never solid): the picture stays sharp, and the field, rows and answer lie on `EmbossedCard`s in their
/// page-glass mode (`EmbossedCard.PageGlass`): the New Page's own blurred picture inside their shape, a tint of the
/// palette's background over it at the lowest level that passes design rule C10 (`NewPageSearchContrast.tint`), and the
/// emboss. The field is carved into its card as a well (`CardSlice`), the rows on a card of their own under it, 2.5 %
/// of the column wider each side (`NewPageSearchLook.Spec.cards`). The highlighted row is that glass one level up
/// (`LazySearchRaisedRow`). While the blur is still being worked out, the tint is the one that passes over the sharp
/// picture (`NewPageSearchContrast.tint(pending:)`).
///
/// Beside the bar, on glass of its own, a toggle (`NewPageModeToggle`): Search, Ask and Commands. ⇥ goes through them
/// while nothing is typed, and the field's end says where to. Ask is Dew Agent's own field (`NewPageAskField`) over the
/// search's; the card grows down for the row under it (the agent, its model and mode, Attach). Commands lists nothing until
/// something is typed. The search's session stays the page's meanwhile: its field hands the keyboard over
/// (`NavigableNSTextField.givesKeyboard`), and Esc, ⌘T and ⌘L work as in it. A question starts a thread, on screen in
/// Ask Dew's panel, and the New Page is back at its search.
///
/// The typing frost (`TypingFrost`): while this page's search has something in its field
/// (`LazySearchModel.frostsItsNewPage`: text, or a mode or site-search chip; the field's focus, the window going inactive
/// or another bar over the page don't touch it) the New Page lays the glass's own blur and the picture's color at 75 % over
/// its whole picture (`NewPage.setTypingFrost`), and each card melts into it (`EmbossedCard.setTyping`): the same wash over
/// its frost, its tint the picture's color lifted toward white (`NewPageSearchContrast.typingTint`; in dark solved over
/// the picture under this page's cards, with a brighter gray ink), its tight drop shadow down to a hint, and in light a
/// very light soft shadow all round so every edge reads (`TypingFrost.halo`). All fade in and out on slowSmooth (a 0.15 s
/// crossfade under Reduce Motion, design rule M7). Nothing typed: the picture is clear, the cards the raised glass with
/// their full emboss.
@MainActor
final class NewPageSearchHost: NSView {
  private let app: AppState
  let inSide: Bool
  /// The bar kept warm across New Pages in this pane (`reopen`), closed while parked.
  private var keptSearch: LazySearch?
  /// The bar shown for this page (nil while at rest before any session, or while parked).
  var search: LazySearch? { keptSearch?.isShown == true ? keptSearch : nil }
  private let spec = NewPageSearchLook.spec
  /// The field card's and the rows' card's frames as laid out (E2E: the captures log them).
  var cardFrames: (field: CGRect?, rows: CGRect?) { (fieldCard?.frame, rowsCard?.frame) }
  /// The page it's for: another page in this view parks the bar, what was typed kept with the page.
  private weak var tab: BrowserTab?
  private var tabID: UUID?
  /// The session shown (nil: none, or set aside under another bar or a dialog).
  private var sessionID: UUID?
  /// The glass: the field's card, the rows' own card, the answer strip's, the toggle's, and the carved well.
  private var fieldCard: EmbossedCard?
  private var rowsCard: EmbossedCard?
  private var answerCard: EmbossedCard?
  private var toggleCard: EmbossedCard?
  private var well: CardSlice?
  /// The offer to make Dew the default browser, at the page's bottom while it's due (`DefaultBrowserNudge`).
  private var defaultBar: NewPageDefaultBar?
  private var defaultBarShown = false
  /// The toggle, and the mode last laid out; Ask's field, made at the first Ask, in a clip that opens and closes with the
  /// card.
  private let toggle: NewPageModeToggle
  private var shownMode: NewPageSearchMode?
  /// "tab to Ask Dew", at the field's end while nothing is typed: a button too.
  private let nextChip = LazySearch.FieldKeyChip(animatesHover: true, loud: true)
  private var ask: (any NewPageAskField)?
  private let askClip = AskClip()
  private var asking: Bool { shownMode == .ask && ask != nil }
  /// The frost the mode's change brings is as quick as the change.
  private var frostsQuickly = false
  /// The next layout moves on this: the mode changed.
  private var modeMotion: Animation?
  private var answer: LazySearchAnswerAboveBar?
  /// The tour's line over the field (`HintSystem.lazySearchLine`: "Type “page two” and pick it"), in the answer's place,
  /// as over the floating bar (`CommandModalLayer.placeTourLine`), while this page's session is shown; and what it says.
  private var tourLine: ModalSearchList.HintPill?
  private var tourLineText: String?
  /// Lazy Search's contextual tip (Site Search's, Ask Hindsight's) for this page's session, as the floating bar has it
  /// (`LazySearchSideTips`, the same code): beside its row where the pane has room right of the rows' card, else over
  /// the field's card where it fits whole. Where it was last placed (nil: no session shown).
  private lazy var sideTips = LazySearchSideTips(app: app, holder: self) { [weak self] in self?.placeSideTip() }
  private var sideTipPlace: LazySearchSideTips.Place?
  /// The field before any session (the Side Page not focused yet, the first frame of a click): the field with its
  /// placeholder, which a click turns into the search; a mode picked on the toggle brings the search in and goes there
  /// (`pick`). No model before a session: a New Page restored at launch reads no tabs or history for it.
  private let restField = Label(labelWithString: "")
  private var observation: StateObservation?
  private var restoreQueued = false
  /// The search's typing state as last laid out (rows show while typing).
  private var typing = false
  private var laidOut = false
  /// The next layout moves nothing: a mode came or went with the bar's new height (`LazySearch.onEmbeddedHeightChange`).
  private var layOutAtOnce = false
  /// Asks the New Page to work out the blur for the glass, whether that blur is still pending, the blur and where it lies
  /// (the picture's box, in this view: it fills the New Page), and the picture shown.
  var glass: ((Bool) -> Void)?
  var frostPending: (() -> Bool)?
  var glassFrost: (() -> (image: CGImage, box: CGRect)?)?
  var backdropLook: (() -> NewPageBackdrop.Look?)?
  /// Turns the New Page's typing frost on or off, on the animation given (nil: at once).
  var typingFrost: ((Bool, Animation?) -> Void)?
  /// Tells the New Page how far the tour's line over the field lifts the carved mark, on the animation given. Not the
  /// answer strip, which shows only while something is typed and the frost covers the mark.
  var markLift: ((CGFloat, Animation?) -> Void)?
  /// The typing frost as last asked for.
  private var frostShown = false
  /// The typing tint last solved while typing (kept across fade-out when clearing the field; skipped at rest).
  private var lastTypingTint: (look: NewPageBackdrop.Look, dark: Bool, pending: Bool, tint: NewPageSearchContrast.Tint)?
  /// The band's height over the page: the search's room starts under it.
  var topInset: CGFloat = 0 { didSet { if topInset != oldValue { needsLayout = true } } }

  /// The ink at `share` toward the appearance's text (black in light, white in dark), resolved where it's drawn: the
  /// contrast gate's secondary ink (`NewPageSearchContrast.secondaryInk`).
  static func ink(_ share: Double) -> NSColor {
    // color: the contrast gate's ink, the one `NewPageSearchContrast` solves the glass's tint for
    .dynamic { appearance in ColorMath.isDark(appearance) ? NSColor(white: 1, alpha: share) : NSColor(white: 0, alpha: share) }
  }

  /// The gray ink on the page's glass while something is typed (secondary text, the placeholder under a mode chip): the
  /// contrast gate's 64 %, brighter in dark (`NewPageSearchContrast.typingSecondaryInk`).
  static let typingSecondaryInk: NSColor = .dynamic { appearance in
    let dark = ColorMath.isDark(appearance)
    // color: the contrast gate's solved ink (`NewPageSearchContrast`)
    return NSColor(white: dark ? 1 : 0, alpha: NewPageSearchContrast.typingSecondaryInk(dark: dark))
  }

  /// Every host, for the command system (the opening key's layout, kept models).
  private static let hosts = NSHashTable<NewPageSearchHost>.weakObjects()

  init(app: AppState, inSide: Bool) {
    self.app = app
    self.inSide = inSide
    toggle = NewPageModeToggle(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    restField.lineBreakMode = .byTruncatingTail
    restField.isHidden = true
    addSubview(restField)
    askClip.isHidden = true
    addSubview(askClip)
    toggle.pick = { [weak self] in self?.pick($0) }
    toggle.isHidden = true
    addSubview(toggle)
    nextChip.action = { [weak self] in self?.nextMode.map { self?.pick($0) } }
    nextChip.isHidden = true
    nextChip.setAccessibilityIdentifier("newPageSearch.nextMode")
    ViewAnchors.tag(nextChip, "newPageSearch.nextMode")
    addSubview(nextChip)
    setAccessibilityIdentifier("newPageSearch")
    ViewAnchors.tag(self, "newPageSearch.host")
    Self.hosts.add(self)
    startObservation()
  }

  private func startObservation() {
    guard observation == nil else { return }
    observation = StateObservation(value: { [weak self] () -> Reads in
      var r = Reads()
      guard let self, let env = self.app.commandSystem?.env else { return r }
      r.add(env.modals.modalID)
      r.add(env.modals.modal != nil)
      r.add(self.app.isActiveWindow)
      // The keyboard back from a mini-window: a search that didn't come back while it was there does now.
      r.add(self.app.isKeyWindow)
      // The Side Page's search goes when the split screen closes under it (or another side view takes its place).
      if self.inSide { r.add(self.app.sidePageShown) }
      // The glass's tint follows the palette's background (Magic: the picture's color).
      r.add(self.app.palette.background)
      r.add(self.app.hints?.lazySearchLine)
      if !self.inSide {
        r.add(self.app.services.defaultBrowserNudge.phase)
        r.add(self.app.services.defaultBrowserNudge.browser)
        r.add(self.app.hints?.tourRuns)
        r.add(self.app.palette.accent)
      }
      if let model = self.search?.model {
        r.add(model.searchText.isEmpty)
        r.add(model.filter == nil && model.siteSearch == nil && model.omniboxExtension == nil)
        r.add(model.newPageMode)
        r.add(model.newPageWaitsForWords)
        // Words that reached the search while it asks (dictated): Ask's.
        if model.newPageMode == .ask { r.add(model.searchText) }
        r.add(model.answerAboveBar?.id)
      }
      return r
    }, changed: { [weak self] _ in self?.sync() })
  }

  private func stopObservation() {
    observation?.cancel()
    observation = nil
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  // MARK: The session

  /// Shows the search for `tab` (the page card's page): another page takes its words with it (`keepDraft`) and parks the
  /// bar for reuse, and the session of the page that went goes (`pageLeft`).
  func show(tab: BrowserTab) {
    let hadOtherTab = tabID != nil && tabID != tab.id
    if tabID != tab.id {
      parkSearch()
      // The page comes from this window's other pane, whose card may update after this one: its words come along now.
      for other in Self.hosts.allObjects where other !== self && other.app === app && other.tabID == tab.id { other.parkSearch() }
      self.tab = tab
      tabID = tab.id
      if hadOtherTab { pageLeft() }
      if !inSide { app.services.defaultBrowserNudge.refresh() }
    }
    fieldCard?.setParked(false)
    isHidden = false
    sync()
    startObservation()
  }

  /// The page left (another page, Dew's own page): hidden with its `StateObservation` stopped, keeping the host, field
  /// card, well and closed `LazySearch` warm for the next New Page in this pane.
  func park() {
    let hadTab = tabID != nil
    parkSearch()
    setFrost(false, animation: nil)
    lastTypingTint = nil
    fieldCard?.setParked(true)
    rowsCard?.removeFromSuperview()
    rowsCard = nil
    answerCard?.removeFromSuperview()
    answerCard = nil
    toggleCard?.removeFromSuperview()
    toggleCard = nil
    dropDefaultBar()
    tab = nil
    tabID = nil
    stopObservation()
    let wasHidden = isHidden
    isHidden = true
    if wasHidden, hadTab { pageLeft() }
  }

  /// The page went permanently (e.g. `IncognitoNewPage` removed): nothing is kept, and its session goes.
  func tearDown() {
    dropSearch()
    setFrost(false, animation: nil)
    lastTypingTint = nil
    fieldCard?.setParked(true)
    dropDefaultBar()
    tab = nil
    tabID = nil
    stopObservation()
    pageLeft()
  }

  /// This page's view left the window or was hidden (its card took another page, the split closed): nothing stays up for
  /// a page that isn't shown.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { pageLeft() }
  }

  override func viewDidHide() {
    super.viewDidHide()
    pageLeft()
  }

  /// The New Page's own search whose page left its pane goes (dismissed, nothing discarded), on the next turn: not in the
  /// middle of the card's own update (`CommandEnvironment.dropEmbeddedNewPageSearchIfNotItsPages`, which checks again).
  private func pageLeft() {
    DispatchQueue.main.async { [app] in
      MainActor.assumeIsolated { _ = app.commandSystem?.env.dropEmbeddedNewPageSearchIfNotItsPages() }
    }
  }

  /// Closes the kept bar for reuse on the next New Page, clearing per-session overlays.
  private func parkSearch() {
    if let bar = keptSearch, bar.isShown {
      bar.setAside()
      keepDraft(of: bar)
      bar.close()
    }
    clearSessionOverlays()
  }

  /// The page goes out of view: what's in its search stays with it (nothing once it's used, or with an empty field). Not
  /// once its window closed, which kept it already (`AppState.windowDidClose`).
  private func keepDraft(of bar: LazySearch) {
    guard let live = tab?.liveState, live.searchModel === bar.model else { return }
    var draft = bar.model.draft
    draft?.selection = bar.setAsideSelection
    live.searchDraft = draft
    live.searchModel = nil
  }

  /// The page shown again had something typed in its search: it's there at once, at rest, as when a click left it. Its
  /// session, when it comes, goes on with the same model (`keptModel`). Only while commands act on this window: the model
  /// reads its pages and whether it's incognito from there (another window's would search for an incognito page's words).
  private func bringBackDraft() {
    guard search == nil, let tab, tab.liveState.searchDraft != nil,
          let system = app.commandSystem, (system.env.context as? AppState) === app, let draft = tab.takeSearchDraft() else { return }
    // Another bar with the keyboard meanwhile (the other pane's search, a floating one) keeps its place.
    let typedIn = CommandBarFieldRegistry.field
    showBar(system.newPageModel(for: tab.id, inSide: inSide, draft: draft), sessionID: nil, system: system)
    if CommandBarFieldRegistry.field == nil { CommandBarFieldRegistry.field = typedIn }
    followMode()
    observation?.resync()
  }

  private func dropSearch() {
    if let bar = keptSearch {
      bar.setAside()
      if bar.isShown { keepDraft(of: bar) }
      bar.close()
      bar.dismantle()
      bar.removeFromSuperview()
    }
    keptSearch = nil
    clearSessionOverlays()
  }

  private func clearSessionOverlays() {
    sessionID = nil
    answer?.stop()
    answer?.removeFromSuperview()
    answer = nil
    tourLine?.removeFromSuperview()
    tourLine = nil
    tourLineText = nil
    sideTipPlace = nil
    sideTips.follow(nil)
    sideTips.place(nil)
    typing = false
    laidOut = false
    layOutAtOnce = false
    shownMode = nil
    modeMotion = nil
    hideAsk(animation: nil)
  }

  /// The New Page's own session for this page, presented in this (the active) window.
  private func wantedSession() -> (id: UUID, request: LazySearchRequest)? {
    guard let env = app.commandSystem?.env, app.isActiveWindow, window != nil, let tabID,
          !app.newPageSearchWaitsForFirstCommit else { return nil }
    let modals = env.modals
    guard env.isEmbeddedNewPageSearch(modals.modal), case .lazySearch(let request)? = modals.modal,
          (request.modifiers?.contains(.side) == true) == inSide, request.newPageID == tabID else { return nil }
    return (modals.modalID, request)
  }

  /// Follows the command system's session: shows it, sets the bar aside under another, or asks for it back once
  /// nothing is up.
  func sync() {
    guard let system = app.commandSystem else { return }
    bringBackDraft()
    if let session = wantedSession() {
      if session.id != sessionID { attach(session: session.id, request: session.request, system: system) }
    } else if sessionID != nil {
      // Another bar or a dialog took the session (or the window stopped being the active one): the field keeps its words.
      search?.setAside()
      if let ask {
        if CommandBarFieldRegistry.standIn === ask.textView { CommandBarFieldRegistry.standIn = nil }
        if let window, window.firstResponder === ask.textView { window.makeFirstResponder(nil) }
      }
      sessionID = nil
      answer?.stop()
      answer?.removeFromSuperview()
      answer = nil
    }
    if system.env.modals.modal == nil { queueRestore() }
    // This Side Page's session while the split screen doesn't show it: nothing stays up for a page that isn't shown.
    if inSide, !app.sidePageShown, case .lazySearch(let request)? = system.env.modals.modal, request.newPageID != nil,
       request.newPageID == tabID {
      pageLeft()
    }
    typing = searchIsTyping
    followMode()
    needsLayout = true
    updateTypingFrost()
  }

  // MARK: The modes

  /// A mode picked on the toggle: the search comes in when it isn't (at rest, or left), then goes to it.
  private func pick(_ mode: NewPageSearchMode) {
    refocus()
    guard let system = app.commandSystem, system.env.isEmbeddedNewPageSearch(system.env.modals.modal),
          let model = system.currentLazySearchModel else { return }
    model.setNewPageMode(mode)
  }

  /// The mode ⇥ goes to from here, while nothing is typed; at rest, from Search.
  private var nextMode: NewPageSearchMode? {
    guard let model = search?.model else {
      return app.commandSystem?.env.newPageSearchModes(isPrivate: isIncognito).dropFirst().first
    }
    return model.stepsNewPageMode && !(asking && ask?.hasWords == true) ? model.nextNewPageMode() : nil
  }

  private var isIncognito: Bool { tab.map { app.runtime.isPrivate($0) } ?? false }

  /// The search went to another mode in this key or click: the bar, the card and the keyboard follow in the same turn, so
  /// the next key is the new mode's.
  private func modeChanged() {
    guard search?.model.newPageMode != shownMode else { return }
    search?.showNow()
    followMode()
    layoutSubtreeIfNeeded()
    if sessionID != nil, !leavesKeyboard { search?.retakeKeyboard() }
  }

  /// Takes up the search's mode: Ask's field in or out, and the words that came with it.
  private func followMode() {
    guard let model = search?.model else { return }
    if model.newPageMode != shownMode {
      let first = shownMode == nil
      shownMode = model.newPageMode
      // Opened, a site's search left: no mode was switched here, nothing moves.
      modeMotion = first || shownMode == nil || window == nil ? nil
        : Motion.reduceMotion ? Animation.easeInOut(duration: 0.15) : Motion.fastSnap
      frostsQuickly = modeMotion != nil
      if shownMode == .ask { showAsk(animation: modeMotion) } else { hideAsk(animation: modeMotion) }
      needsLayout = true
    }
    if asking, let taken = model.takeWordsForAsk() { ask?.take(taken.words, byAgent: taken.byAgent, notTyped: taken.notTyped) }
  }

  private func showAsk(animation: Animation?) {
    guard let ask = ask ?? makeAsk() else { return }
    askGoing += 1
    askClip.isHidden = false
    askClip.takesClicks = true
    ask.showWords(true)
    // The words are there at once, in the search's place, and the card's edge uncovers the rest as it opens. With Reduce
    // Motion the card is open at once, and it all fades in (design rule M7).
    if let layer = ask.under.layer {
      if !askShown { LayerMotion.set(layer, "opacity", to: 0, animation: nil) }
      LayerMotion.set(layer, "opacity", to: 1, animation: animation)
    }
    if let layer = askClip.layer {
      if !askShown, Motion.reduceMotion { LayerMotion.set(layer, "opacity", to: 0, animation: nil) }
      LayerMotion.set(layer, "opacity", to: 1, animation: Motion.reduceMotion ? animation : nil)
    }
    askShown = true
    if sessionID != nil { CommandBarFieldRegistry.standIn = ask.textView }
  }

  /// Ask's words go at once, and what's under them as the card closes over it. It takes no click or key meanwhile.
  private func hideAsk(animation: Animation?) {
    guard let ask, askShown, let layer = askClip.layer else { return }
    askShown = false
    ask.showWords(false)
    askGoing += 1
    askClip.takesClicks = false
    let going = askGoing
    if let under = ask.under.layer { LayerMotion.set(under, "opacity", to: 0, animation: animation) }
    if CommandBarFieldRegistry.standIn === ask.textView { CommandBarFieldRegistry.standIn = nil }
    if Motion.reduceMotion { LayerMotion.set(layer, "opacity", to: 0, animation: animation) }
    LayerMotion.after(animation, on: layer) { [weak self] in
      guard let self, self.askGoing == going else { return }
      self.askClip.isHidden = true
      self.ask?.under.isHidden = true
      self.ask?.under.reset()
      for key in self.askSlide ?? [] { layer.removeAnimation(forKey: key) }
      self.askSlide = nil
    }
  }

  /// Whether Ask shows, and which change of it: one going that another change followed hides nothing.
  private var askShown = false
  /// The motions closing it (`LayerMotion.slide`).
  private var askSlide: [String]?
  private var askGoing = 0

  private func makeAsk() -> (any NewPageAskField)? {
    let look = NewPageAskLook(fontSize: spec.fontSize, rowHeight: spec.fieldHeight, placeholderInk: Self.ink(NewPageSearchContrast.secondaryInk))
    guard let made = AppExtras.newPageAsk?.newPageAskField(in: app, look: look) else { return nil }
    made.onHeightChange = { [weak self] in self?.needsLayout = true }
    made.onWordsChange = { [weak self] in self?.needsLayout = true }
    // With a question written ⇥ does nothing: it goes through the modes only from an empty field, as in the search.
    made.onTab = { [weak self] back in self?.ask?.hasWords == true || self?.search?.model.handleTab(backward: back) == true }
    made.onDeleteWhenEmpty = { [weak self] in self?.search?.model.setNewPageMode(.search) }
    made.onEscape = { [weak self] in self?.app.commandSystem?.env.modals.clickOut(keyboardShortcut: true) }
    made.onAsked = { [weak self] in self?.asked() }
    made.onFieldChange = { [weak self] in _ = self?.giveAskKeyboard() }
    askClip.addSubview(made)
    made.under.onHeightChange = { [weak self] in self?.needsLayout = true }
    made.under.isHidden = true
    addSubview(made.under)
    ask = made
    return made
  }

  /// A question went: its thread has the screen and the keyboard, and the New Page is a search again.
  private func asked() {
    leavesKeyboard = true
    search?.model.setNewPageMode(.search)
    leavesKeyboard = false
  }

  /// A change of mode that doesn't bring the keyboard here.
  private var leavesKeyboard = false

  /// Ask's field takes the keyboard in the search field's place, its caret where it was.
  private func giveAskKeyboard() -> Bool {
    guard asking, let ask, let window, sessionID != nil else { return false }
    CommandBarFieldRegistry.standIn = ask.textView
    return window.firstResponder === ask.textView || window.makeFirstResponder(ask.textView)
  }

  /// The typing frost follows what's in the field (`LazySearchModel.frostsItsNewPage`), set aside under another bar or
  /// not: on from the first key, off once the field is cleared or the page's search goes.
  private func updateTypingFrost() {
    let on = search?.model.frostsItsNewPage ?? false
    setFrost(on, animation: window == nil ? nil : Motion.reduceMotion ? Animation.easeInOut(duration: 0.15)
             : frostsQuickly ? Animation.easeOut(duration: 0.15) : Motion.slowSmooth)
  }

  private func setFrost(_ on: Bool, animation: Animation?) {
    guard on != frostShown else { return }
    frostShown = on
    typingFrost?(on, animation)
    for card in [fieldCard, rowsCard, answerCard, toggleCard, defaultBar?.card].compactMap({ $0 }) { card.setTyping(on, animation: animation) }
  }

  /// Something is typed, or a mode is on: read fresh at each layout, since the rows coming or going (the bar's
  /// `onEmbeddedHeightChange`) lays this view out without a `sync`.
  private var searchIsTyping: Bool { search.map { $0.model.hasSomethingInField && !$0.model.newPageWaitsForWords } ?? false }

  /// The session `id` is this page's: its bar shows it (the kept model's again under the same text, `keptModel`).
  private func attach(session id: UUID, request: LazySearchRequest, system: CommandSystem) {
    let model = system.lazySearchModel(modalID: id, request: request)
    sessionID = id
    if let bar = keptSearch, bar.isShown, bar.model === model { bar.resume(sessionID: id) } else { showBar(model, sessionID: id, system: system) }
    followMode()
    // Back in Ask (`restore`): the keyboard is its field's.
    if asking { search?.retakeKeyboard() }
    answer?.stop()
    answer?.removeFromSuperview()
    answer = nil
    // Its first commit is recorded as the floating bar's is (the first-commit and typing checks).
    CommandBarCommits.opened(session: id, layer: self)
    observation?.resync()
    laidOut = false
    needsLayout = true
  }

  /// The page's bar showing `model`: the kept one opened again, else one made.
  private func showBar(_ model: LazySearchModel, sessionID id: UUID?, system: CommandSystem) {
    tab?.liveState.searchModel = model
    model.onNewPageModeChange = { [weak self, weak model] in
      guard let self, let model, self.search?.model === model else { return }
      self.modeChanged()
    }
    defer {
      if let caret = model.restoredCaret {
        model.restoredCaret = nil
        keptSearch?.placeRestoredCaret(caret)
      }
    }
    if let bar = keptSearch { return bar.reopen(model: model, sessionID: id) }
    let bar = LazySearch(system: system, app: app, model: model, sessionID: id, embedded: spec)
    bar.onEmbeddedHeightChange = { [weak self] modeChanged in
      if modeChanged { self?.layOutAtOnce = true }
      self?.needsLayout = true
    }
    bar.onAlreadyHere = { [weak self] in self?.showAlreadyHere() }
    bar.givesKeyboard = { [weak self] in self?.giveAskKeyboard() ?? false }
    bar.setAccessibilityIdentifier("newPageSearch.bar")
    ViewAnchors.tag(bar, "newPageSearch.bar")
    addSubview(bar)
    keptSearch = bar
  }

  /// ⌘T on this New Page, already shown: the search presses down and springs back about its field's card, as a key does
  /// (design rule M2, the flat press: 0.98), its text selected meanwhile. With Reduce Motion a veil fades on the field's
  /// card and off instead (design rule M7); with animations off, nothing moves.
  private let alreadyHerePress = PressBounce(scale: 0.98)
  private(set) var alreadyHereCount = 0

  private func showAlreadyHere() {
    alreadyHereCount += 1
    guard AnimationPolicy.app.enabled, let card = fieldCard, !card.isHidden, let layer else { return }
    let frame = card.layer?.frame ?? card.frame
    guard Motion.reduceMotion else {
      // About the card's center, in the space the layer's transform works in (unflipped).
      let y = layer.isGeometryFlipped ? layer.bounds.height - frame.midY : frame.midY
      return alreadyHerePress.tap(self, about: CGPoint(x: frame.midX, y: y))
    }
    let veil = CALayer()
    veil.frame = frame
    veil.cornerRadius = 18
    veil.cornerCurve = .continuous
    veil.backgroundColor = app.palette.levels.background4Glass.cgColor(in: effectiveAppearance)
    veil.opacity = 0
    veil.zPosition = 3
    let fade = CAKeyframeAnimation(keyPath: "opacity")
    fade.values = [0, 1, 0]
    fade.duration = Motion.duration(0.15)
    fade.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .easeInEaseOut)]
    CATransaction.begin()
    CATransaction.setCompletionBlock { veil.removeFromSuperlayer() }
    layer.addSublayer(veil)
    veil.add(fade, forKey: "dew.alreadyHere")
    CATransaction.commit()
  }

  /// Nothing is up over the window: the focused pane's New Page gets its search back on the next turn (a finish's own
  /// cleanup, a ⇧ pick dropping the New Page, runs first).
  private func queueRestore() {
    guard !restoreQueued, app.isActiveWindow, window != nil else { return }
    restoreQueued = true
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.restoreQueued = false
        guard let env = self.app.commandSystem?.env, env.modals.modal == nil, self.app.isActiveWindow, self.window != nil,
              !self.isHiddenOrHasHiddenAncestor else { return }
        env.restoreEmbeddedNewPageSearch()
      }
    }
  }

  /// The model this pane's page search is still using (set aside under another bar), for the session coming back: what
  /// was typed and the caret stay. Not once it's done (a finish closed it: a fresh one) or for another page.
  static func keptModel(for request: LazySearchRequest, env: CommandEnvironment) -> LazySearchModel? {
    guard env.isEmbeddedNewPageSearch(.lazySearch(request)) else { return nil }
    let inSide = request.modifiers?.contains(.side) == true
    let paneTab = inSide ? env.context.secondaryTabID : env.context.primaryTabID
    for host in hosts.allObjects where host.inSide == inSide && host.window != nil && !host.isHiddenOrHasHiddenAncestor
      && host.tabID == paneTab && host.tabID == request.newPageID {
      if let model = host.search?.model, !model.disabled, model.env === env { return model }
    }
    return nil
  }

  /// The key that opened the New Page's search lays it out now (`KeyboardMonitor.layOutCommandBar`): its field is in the
  /// window and takes the keyboard before the next key is read. Skips hosts already synced and laid out on open.
  static func layOutOpening(_ session: UUID) {
    for host in hosts.allObjects where host.window != nil && !host.isHiddenOrHasHiddenAncestor {
      let wants = host.wantedSession()?.id == session
      if !wants, host.sessionID == nil { continue }
      if wants, host.sessionID == session, host.laidOut, !host.needsLayout, host.search?.needsLayout != true { continue }
      host.sync()
      guard host.sessionID == session else { continue }
      host.layoutSubtreeIfNeeded()
      host.search?.layoutSubtreeIfNeeded()
    }
  }

  // MARK: Clicks

  /// A click on the page. On its search (the field's card, the rows' card, the answer's, a parked field) it keeps the
  /// field and its text and never closes anything, or moves the search here from the other pane (`refocus`). Around it,
  /// under Modern, it's a click out: the search is left with what's typed and its mode, Dew has the keys
  /// (`CommandEnvironment.leaveNewPagesOwnSearchOnClickOut`), and once left only a click on its field brings it back.
  /// Classic: a click anywhere on the page is a click on its search, as before.
  // Pointer action: new-page-click-out
  override func mouseDown(with event: NSEvent) {
    guard let env = app.commandSystem?.env, env.shortcuts.mappingMode == .modern,
          !onSearch(convert(event.locationInWindow, from: nil)) else { return refocus() }
    env.leaveNewPagesOwnSearchOnClickOut()
  }

  /// `point` (in this view) is on the search's glass: the field's card, the rows' card, the answer's, or the bar itself.
  private func onSearch(_ point: NSPoint) -> Bool {
    if asking, let under = ask?.under, !under.isHidden, under.glassCards.contains(where: { !$0.isHidden && $0.convert($0.bounds, to: self).contains(point) }) {
      return true
    }
    let parts: [NSView?] = [search, fieldCard, rowsCard, answerCard, tourLine, sideTips.card, toggle, toggleCard]
    return parts.contains { view in view.map { $0.superview === self && !$0.isHidden && $0.frame.contains(point) } ?? false }
  }

  /// What a click on the picture does (`mouseDown`): the field takes the keyboard back, its caret where it was, or the
  /// other pane's search opens here, in this host's pane.
  func refocus() {
    guard let env = app.commandSystem?.env else { return }
    if let search, sessionID != nil {
      search.retakeKeyboard()
      return
    }
    // The other pane's New Page: its pane is focused and its search opens there.
    if let workspace = app.currentWorkspace { workspace.liveState.focusedOn = inSide ? .secondary : .primary }
    if env.isEmbeddedNewPageSearch(env.modals.modal) { env.modals.dismiss() }
    if env.modals.modal == nil { env.openEmbeddedNewPageSearch(inSide: inSide) }
  }

  /// A parked search (set aside: the other pane's New Page has the session, or a bar is over it) takes no click: a click
  /// on its field or rows is a click on this page (`refocus`), which brings its session here first. Only a press: the
  /// scroll wheel over its rows still scrolls them. Left under Modern (nothing up: a click out, Esc), a press on anything
  /// of its own that takes a press (a chip, a row, its ✕, a button, a link: `LazySearch.takesItsOwnPress`) brings it
  /// back first and then is that control's, as with the search in: a row opens. The field and
  /// the glass only bring it back. Parked for the other pane's New Page, or under another bar, as before.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, let hit = super.hitTest(point) else { return nil }
    // Ask's field, left: a press on it brings the search back first, as the search's own controls do below.
    if sessionID == nil, hit.isDescendant(of: askClip), Self.isPress(NSApp.currentEvent) { return backForItsControl() ? hit : self }
    if sessionID == nil, let search, hit !== self, hit.isDescendant(of: search), Self.isPress(NSApp.currentEvent) {
      return search.takesItsOwnPress(hit) && backForItsControl() ? hit : self
    }
    return hit
  }

  /// Left under Modern: the search comes back for a press on its control (`hitTest`); true once it's this page's again
  /// (also on a second hit test of the same press, its session still on its way here).
  private func backForItsControl() -> Bool {
    guard let env = app.commandSystem?.env, env.shortcuts.mappingMode == .modern, env.context.miniWindowTabID == nil,
          let tabID else { return false }
    if env.modals.modal == nil { refocus() }
    guard env.isEmbeddedNewPageSearch(env.modals.modal), case .lazySearch(let request)? = env.modals.modal else { return false }
    return request.newPageID == tabID
  }

  private static func isPress(_ event: NSEvent?) -> Bool {
    guard let event else { return false }
    return [.leftMouseDown, .rightMouseDown, .otherMouseDown].contains(event.type)
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? 2
    let area = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    guard area.width > 0, area.height > 0 else { return }
    typing = searchIsTyping
    glass?(true)
    // The blur not in yet: the glass lies on the sharp picture meanwhile, its tint raised.
    let pending = frostPending?() ?? false
    // Rows reveal and retract from the field on fastSnap; nothing moves on the first layout or under Reduce Motion
    // (design rule M7: the rows' own views come and go at once there).
    // A mode coming or going changes the rows at once, as the field (`LazySearch.bounceIntoMode`).
    // The toggle's: the card grows or closes and the toggle slides, together.
    let modeMotion = laidOut ? self.modeMotion : nil
    self.modeMotion = nil
    let motion: Animation? = modeMotion != nil ? (Motion.reduceMotion ? nil : modeMotion)
      : laidOut && !Motion.reduceMotion && !layOutAtOnce ? Motion.fastSnap : nil
    laidOut = true
    layOutAtOnce = false

    let column = spec.columnWidth(in: area.width)
    // The bar's row (the well and the toggle beside it), and the rows' width: the column and the overhang each side,
    // centered under it (shrunk first in a narrow pane).
    let wellWidth = spec.wellWidth(column: column)
    let listWidth = spec.listWidth(column: column, in: area.width)
    let fieldHeight = spec.fieldHeight
    // The tour's line over the field, else the answer strip.
    let line = sessionID == nil ? nil : app.hints?.lazySearchLine
    let answerHeight = line == nil ? placeAnswer(width: wellWidth) : hideAnswer()
    let lineRoom = line == nil ? 0 : Self.tourLineHeight + Self.tourLineGap + spec.fieldPad + 16
    let answerRoom = answerHeight > 0 ? answerHeight + 16 : lineRoom
    var top = spec.fieldTop(in: area)
    if answerRoom > 0 { top = max(top, area.minY + answerRoom) }
    top = min(top, area.maxY - fieldHeight - 12)
    let pad = NewPageSearchLook.Spec.pad
    search?.embeddedListGap = spec.listGap
    search?.embeddedListRoom = max(0, area.maxY - 24 - (top + fieldHeight + spec.listGap) - pad)
    search?.embeddedHeaderInset = (listWidth - wellWidth) / 2
    let frames = spec.frames(in: area, barHeight: search?.fittingHeight ?? fieldHeight, top: top)
    let barFrame = frames.bar
    let row = frames.well
    if let search {
      LayerMotion.set(search, frame: barFrame, animation: motion)
      search.isHidden = false
    }
    // The field at rest, before any session: the field with its placeholder and the toggle where the bar has them (the
    // field by its alignment rect, as the bar's), so the first click moves nothing.
    let atRest = search == nil
    restField.isHidden = !atRest
    let modes = search?.model.newPageModes ?? app.commandSystem?.env.newPageSearchModes(isPrivate: isIncognito) ?? []
    let fieldRect = placeToggle(modes, row: row, animation: modeMotion)
    let wordsX = fieldRect.minX + NewPageSearchLook.Spec.wordsInset
    let placeholder = isIncognito || modes.contains(.ask) ? LazySearchModel.privatePlaceholder : LazySearchModel.defaultPlaceholder
    let placeholderWidth = (placeholder as NSString).size(withAttributes: [.font: DewType.font(spec.fontSize)]).width
    // Where ⇥ goes, at the field's end, where the placeholder keeps its room.
    let next = nextMode
    if let next {
      nextChip.show(token: "tab", word: next.tabHint, down: false, tint: nil, locked: false, appearance: appearance, scale: scale,
                    levels: app.palette.levels)
    }
    let hintSize = nextChip.fittingSize
    nextChip.isHidden = next == nil || fieldRect.maxX - 4 - hintSize.width - wordsX < placeholderWidth + 12
    nextChip.frame = CGRect(x: (fieldRect.maxX - 4 - hintSize.width).rounded(), y: (fieldRect.midY - hintSize.height / 2).rounded(),
                            width: hintSize.width, height: hintSize.height)
    // The words end as far in as they start, or 8 before the hint.
    let taken = row.maxX - fieldRect.maxX + (nextChip.isHidden ? NewPageSearchLook.Spec.wordsInset : hintSize.width + 12)
    search?.embeddedTrailing = taken
    let isShort = placeholderWidth > fieldRect.maxX - Self.askInset - wordsX
    search?.embeddedShortPlaceholder = isShort
    if atRest {
      let fieldEnd = row.maxX - taken
      DewType.track(restField, spec.fontSize)
      restField.textColor = Self.ink(NewPageSearchContrast.secondaryInk)
      // The model's own placeholder: asking has its own mode on the toggle, and an incognito page says nothing of it
      // (Ask Dew is off there).
      restField.stringValue = isShort ? LazySearchModel.shortPlaceholder : placeholder
      let h = ceil(restField.intrinsicContentSize.height)
      restField.frame = Pixel.origin(restField.frame(forAlignmentRect: CGRect(x: wordsX, y: fieldRect.midY - h / 2,
                                                                               width: max(0, fieldEnd - wordsX), height: h)),
                                     scale: scale)
    }
    let listShown = (search?.fittingHeight ?? fieldHeight) > fieldHeight + 1
    // Ask's field over the search's, its words where the search's start; the card grows down with it.
    var cardRect = fieldRect, wellRect = fieldRect
    if asking, let ask {
      let clipX = fieldRect.minX + Self.askInset
      let width = max(0, fieldRect.width - 2 * Self.askInset)
      let height = ask.height(width: width)
      wellRect.size.height = height - ask.underHeight(width: width)
      // As far under that row as it is under the well.
      cardRect.size.height = min(height + Self.askFoot, max(fieldHeight, area.maxY - 24 - fieldRect.minY))
      // Its own frame is its whole size from the start: the clip opens over it, so its parts are uncovered in place.
      ask.frame = CGRect(x: 0, y: 0, width: width, height: height)
      let clip = CGRect(x: clipX, y: fieldRect.minY, width: width + Self.askInset, height: cardRect.height)
      if let slide = askSlide {
        // Back while it was closing: it opens from where it is.
        askSlide = nil
        var closed = askClip.frame
        closed.size.height = fieldHeight
        LayerMotion.handBack(askClip, slide: slide, to: closed)
      } else if modeMotion != nil {
        // From the closed card's height, wherever it was last.
        LayerMotion.set(askClip, frame: CGRect(x: clip.minX, y: clip.minY, width: clip.width, height: fieldHeight), animation: nil)
      }
      LayerMotion.set(askClip, frame: clip, animation: motion)
      ask.layoutSubtreeIfNeeded()
    } else if !askClip.isHidden, askSlide == nil, modeMotion != nil {
      // Its frame stays until it's gone: closed at once, AppKit stopped drawing the words the card hadn't covered yet.
      var closed = askClip.frame
      closed.size.height = fieldHeight
      askSlide = LayerMotion.slide(askClip, toward: closed, animation: motion)
    }
    // The glass: the field card round the well and the rows' card under it, 8 round the rows, the overhang past it each side.
    let cards = spec.cards(field: cardRect, bar: barFrame, rowsShown: listShown)
    fieldCard = place(card: fieldCard, at: cards.field, radius: Self.barRadius, motion: motion)
    // The carved well: the concave recipe in the field's card, concentric with it.
    let slice = well ?? {
      let slice = CardSlice()
      slice.cornerRadius = Self.barRadius - spec.fieldPad
      well = slice
      return slice
    }()
    addSubview(slice, positioned: .above, relativeTo: fieldCard)
    slice.frame = wellRect
    slice.show(SidebarRow.CardEdges(top: true, bottom: true, tinted: true, shift: -(FolderMetrics.indent - FolderMetrics.cardInset)),
               palette: app.palette)
    let listComes = rowsCard == nil && cards.rows != nil
    rowsCard = place(card: rowsCard, at: cards.rows, radius: 18, motion: motion)
    // Commands' list fades in as the card over it closes, never whole under a card still open.
    if listComes, let rowsCard, let modeMotion {
      LayerMotion.fadeIn(rowsCard, animation: modeMotion)
      search?.fadeListIn(modeMotion)
    }
    // What Ask shows under its card, as wide as it, down to the page's end.
    if asking, let under = ask?.under {
      let y = cards.field.maxY + Self.underGap
      let height = under.height(width: cards.field.width, room: max(0, area.maxY - 24 - y))
      let comes = under.isHidden
      under.isHidden = height <= 0
      LayerMotion.set(under, frame: CGRect(x: cards.field.minX, y: y, width: cards.field.width, height: height), animation: comes ? nil : motion)
      under.layoutSubtreeIfNeeded()
    }
    // The answer strip over the field's card, on glass of its own.
    if let answer, answerHeight > 0 {
      let frame = CGRect(x: fieldRect.minX, y: fieldRect.minY - spec.fieldPad - 8 - answerHeight, width: wellWidth, height: answerHeight)
      answer.frame = frame
      answer.isHidden = false
      answerCard = place(card: answerCard, at: frame.insetBy(dx: -spec.fieldPad, dy: -4), radius: 14, motion: nil)
    } else {
      answerCard = place(card: answerCard, at: nil, radius: 14, motion: nil)
    }
    placeTourLine(line, over: cards.field)
    markLift?(tourLine.map { cards.field.minY - $0.frame.minY } ?? 0, motion)
    // The side tip, for the session shown: beside its row, or over the field's card where the answer isn't.
    sideTips.follow(sessionID == nil ? nil : search)
    sideTipPlace = sessionID == nil || search == nil ? nil
      : .init(bar: barFrame, glassEdge: (cards.rows ?? cards.field).maxX, room: area, over: .clear(of: cards.field),
              overTaken: answerHeight > 0)
    sideTips.place(sideTipPlace)
    updateTypingFrost()
    frostsQuickly = false
    placeDefaultBar(in: area, under: cards.field, covered: frostShown || listShown || (asking && ask?.hasWords == true))
    applyGlass(pending: pending, appearance: appearance, dark: dark)
    // Order: the glass, the well, then the bar, Ask's field, the toggle, the answer and the tour's line over them.
    if let search {
      // Ask's field keeps its place while it asks (moved in the order, it would lose the keyboard): the bar goes under it.
      if asking {
        addSubview(search, positioned: .below, relativeTo: askClip)
      } else {
        addSubview(search, positioned: .above, relativeTo: nil)
        addSubview(askClip, positioned: .above, relativeTo: search)
      }
    }
    addSubview(toggle, positioned: .above, relativeTo: nil)
    addSubview(nextChip, positioned: .above, relativeTo: nil)
    if let answer { addSubview(answer, positioned: .above, relativeTo: search) }
    if let tourLine { addSubview(tourLine, positioned: .above, relativeTo: nil) }
    sideTips.bringToFront()
  }

  /// The bar's corners: Lazy Search's (design rule R2).
  static let barRadius: CGFloat = 14
  /// Ask's words and its row under them, in from the well's edges as the search's words are; the glass under that row.
  private static let askInset = NewPageSearchLook.Spec.wordsInset
  private static let askFoot: CGFloat = 4
  /// From Ask's card to what's under it.
  private static let underGap: CGFloat = 24
  /// The toggle's gap from the bar, and the least field left beside it: a narrower pane has none (⇥ still goes through
  /// the modes).
  private static let toggleGap: CGFloat = 8
  private static let leastField: CGFloat = 220

  /// The toggle on its glass at the end of the bar's `row`, as tall as the bar; what's left of the row for the field. It
  /// stays while something is typed, so the bar keeps its width.
  private func placeToggle(_ modes: [NewPageSearchMode], row: CGRect, animation: Animation?) -> CGRect {
    let pad = spec.fieldPad
    let glass = CGSize(width: NewPageModeToggle.width(modes.count) + 2 * pad, height: row.height + 2 * pad)
    var field = row
    field.size.width -= glass.width + Self.toggleGap
    guard modes.count > 1, field.width >= Self.leastField else {
      toggle.isHidden = true
      toggleCard = place(card: toggleCard, at: nil, radius: Self.barRadius, motion: nil)
      return row
    }
    let slides = !toggle.isHidden && !Motion.reduceMotion
    let rect = CGRect(origin: CGPoint(x: row.maxX + pad - glass.width, y: row.minY - pad), size: glass)
    toggleCard = place(card: toggleCard, at: rect, radius: Self.barRadius, motion: nil)
    toggle.isHidden = false
    toggle.frame = rect.insetBy(dx: pad, dy: pad)
    toggle.show(modes, picked: search?.model.newPageMode ?? .search, animation: slides ? animation : nil)
    return field
  }

  /// The offer to make Dew the default browser, centered at the pane's bottom: not beside the main page, on an incognito
  /// page or during the tour, and out of the way while something is typed or listed, or where the pane has no room.
  private func placeDefaultBar(in area: CGRect, under field: CGRect, covered: Bool) {
    let phase = app.services.defaultBrowserNudge.phase
    let wanted = phase != .hidden && !covered && !inSide && !isIncognito && app.hints?.tourRuns != true
    var frame: CGRect?
    if wanted {
      let bar = defaultBar ?? {
        let made = NewPageDefaultBar(app: app)
        made.card.cornerRadius = Self.barRadius
        made.card.setTyping(frostShown, animation: nil)
        made.layer?.opacity = 0
        made.isHidden = true
        addSubview(made, positioned: .below, relativeTo: nil)
        defaultBar = made
        return made
      }()
      bar.show(phase, browser: app.services.defaultBrowserNudge.browser)
      let height = NewPageDefaultBar.height, top = area.maxY - NewPageDefaultBar.gap - height
      if top >= field.maxY + 24, let width = bar.width(in: area.width - 2 * NewPageSearchLook.Spec.margin(in: area.width)) {
        frame = CGRect(x: (area.midX - width / 2).rounded(), y: top, width: width, height: height)
      }
    }
    guard let bar = defaultBar, let layer = bar.layer else { return }
    let fade: Animation? = window == nil ? nil : .easeOut(duration: 0.15)
    if let frame {
      bar.isHidden = false
      if bar.frame != frame { bar.frame = frame }
      defaultBarShown = true
      LayerMotion.set(layer, "opacity", to: 1, animation: fade)
    } else {
      bar.show(.hidden)
      guard defaultBarShown else { return }
      defaultBarShown = false
      LayerMotion.set(layer, "opacity", to: 0, animation: fade)
      LayerMotion.after(fade, on: layer) { [weak self, weak bar] in
        if let self, !self.defaultBarShown { bar?.isHidden = true }
      }
    }
    bar.markForToasts(frame != nil)
  }

  private func dropDefaultBar() {
    defaultBar?.markForToasts(false)
    defaultBar?.removeFromSuperview()
    defaultBar = nil
    defaultBarShown = false
  }

  /// The side tip again where it was last placed (the tip wanted changed, or its row moved).
  private func placeSideTip() { sideTips.place(sideTipPlace) }

  /// The tour's line's height and its gap over the field's card (`ModalHintPill.lineHeight`, as over the floating bar).
  static let tourLineHeight: CGFloat = 40
  static let tourLineGap: CGFloat = 6

  /// The tour's line over the field's card, the card's width, taking no clicks; it comes up and fades in over 0.2 s as
  /// over the floating bar, so the ask moving from the tour's card to here reads as one move. Gone with the session.
  private func placeTourLine(_ line: String?, over card: CGRect) {
    if line != tourLineText {
      tourLine?.removeFromSuperview()
      tourLine = nil
      tourLineText = line
      if let line {
        let pill = ModalSearchList.HintPill(app: app, hint: .init(title: line, showAfter: 0, fadeInDuration: 0.2))
        pill.takesClicks = false
        ViewAnchors.tag(pill, "lazySearch.tourLine")
        addSubview(pill)
        tourLine = pill
      }
    }
    tourLine?.frame = CGRect(x: card.minX, y: card.minY - Self.tourLineGap - Self.tourLineHeight, width: card.width,
                             height: Self.tourLineHeight)
  }

  /// No answer strip while the tour's line has its place: 0.
  private func hideAnswer() -> CGFloat {
    answer?.isHidden = true
    return 0
  }

  /// The glass's tints for this picture and appearance: at rest over the clear picture's blur (`NewPageSearchContrast.tint`),
  /// and while typing over the frosted page (`typingTint`, the picture's color a step up), the page's blur and wash inside
  /// each card, and the highlighted row's face on the tint it's on.
  private func applyGlass(pending: Bool, appearance: NSAppearance, dark: Bool) {
    let background = app.palette.background.rgba(for: appearance)
    // color: the theme's background made opaque, for the glass's contrast maths
    let opaque = RGBA(r: background.r, g: background.g, b: background.b)
    let picture = backdropLook?()
    let rest = picture.map { NewPageSearchContrast.tint(on: $0, background: opaque, dark: dark, pending: pending) }
      ?? NewPageSearchContrast.Tint(color: opaque, opacity: NewPageSearchContrast.start(dark: dark))
    // The typing frost's wash, the picture's own color, and the card's lifted tint over it, solved in dark over the
    // picture under the cards only (their real frames in this pane). At rest (`!frostShown`) `typingTint`'s layer has
    // opacity 0, so skip solving it on open and keep the last solved tint while fading out.
    let wash = picture.map { NewPageSearchContrast.pictureWash(on: $0, dark: dark) }
    let typed: NewPageSearchContrast.Tint
    if frostShown, let look = picture, let wash {
      let cards = [fieldCard, rowsCard, answerCard, toggleCard].compactMap { $0?.frame }.reduce(CGRect.null) { $0.union($1) }
      let solved = NewPageSearchContrast.typingTint(on: look, wash: wash, dark: dark, pending: pending, size: bounds.size,
                                                    cards: cards.isNull ? nil : cards)
      lastTypingTint = (look, dark, pending, solved)
      typed = solved
    } else if let last = lastTypingTint, let picture, last.look == picture, last.dark == dark, last.pending == pending {
      typed = last.tint
    } else {
      typed = rest
    }
    // color: the glass's tint, solved from the picture under it
    func color(_ t: NewPageSearchContrast.Tint, alpha: Double) -> NSColor { NSColor(red: t.color.r, green: t.color.g, blue: t.color.b, alpha: alpha) }
    // color: the typing frost's wash, the picture's own color
    let washColor = wash.map { NSColor(red: $0.r, green: $0.g, blue: $0.b, alpha: TypingFrost.washOpacity) }
    // Every card frosts the picture under it.
    let blur = pending ? nil : glassFrost?()
    let under = asking ? ask?.under.glassCards ?? [] : []
    for card in [fieldCard, rowsCard, answerCard, toggleCard, defaultBar?.card].compactMap({ $0 }) + under {
      // The offer's card lies in its bar, and Ask Dew's under the field lie in their own view.
      let frame = card === defaultBar?.card ? defaultBar?.frame ?? .zero : card.superview === self ? card.frame : card.convert(card.bounds, to: self)
      card.pageGlass = EmbossedCard.PageGlass(frost: blur?.image, frostFrame: blur.map { $0.box.offsetBy(dx: -frame.minX, dy: -frame.minY) } ?? .zero,
                                              tint: color(rest, alpha: rest.opacity), wash: washColor,
                                              typingTint: color(typed, alpha: typed.opacity))
    }
    search?.embeddedRowBackground = color(frostShown ? typed : rest, alpha: 1)
  }

  /// Shows `card` at `frame` (made when first needed), or takes it away for nil.
  private func place(card: EmbossedCard?, at frame: CGRect?, radius: CGFloat, motion: Animation?) -> EmbossedCard? {
    guard let frame else {
      card?.removeFromSuperview()
      return nil
    }
    let shown = card ?? {
      let made = EmbossedCard(app: app)
      made.overPage = true
      made.setTyping(frostShown, animation: nil)
      addSubview(made, positioned: .below, relativeTo: nil)
      return made
    }()
    shown.cornerRadius = radius
    if shown.superview == nil { addSubview(shown, positioned: .below, relativeTo: nil) }
    if card == nil { shown.frame = frame } else { shown.resize(to: frame, animation: motion) }
    return shown
  }

  /// The on-Mac answer's strip for this session (`LazySearchAnswerAboveBar`, plain): its height at `width`, 0 for none.
  private func placeAnswer(width: CGFloat) -> CGFloat {
    guard let search, let sessionID, let system = app.commandSystem, search.model.answerAboveBar != nil else {
      answer?.isHidden = true
      return 0
    }
    let strip = answer ?? {
      let made = LazySearchAnswerAboveBar(app: app, system: system, model: search.model, sessionID: sessionID)
      made.plain = true
      made.changed = { [weak self] in self?.needsLayout = true }
      addSubview(made)
      answer = made
      return made
    }()
    let height = strip.prepare(width: width)
    strip.isHidden = height <= 0
    return max(0, height)
  }
}

/// Ask's field's clip: it opens and closes with the search's card, the field inside it whole and still.
private final class AskClip: NSView {
  var takesClicks = false

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { takesClicks ? super.hitTest(point) : nil }
}

extension NewPageSearchHost: CommandBarCommitHost {
  /// For the first-commit record (`CommandBarCommits`): the bar shown in its window, and laid out.
  var commandBarCommitState: (bar: Bool, barLaidOut: Bool) {
    guard let search, search.window != nil, !search.isHiddenOrHasHiddenAncestor else { return (false, false) }
    return (true, !needsLayout && !search.needsLayout)
  }
}
