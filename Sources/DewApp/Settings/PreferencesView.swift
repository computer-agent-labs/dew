import AppKit
import DewCore

/// The Settings sheet (UI/Preferences/PreferencesModalView.swift's `PreferencesModalView`, in AppKit): the red close
/// button and Settings' search field (300 × 28 pt, centred; its results a page in place of the tab's,
/// SettingsSearch.swift), the
/// icon tabs across 744 pt (the glyph 19 pt medium over the name 11 pt; the accent for the chosen one on the accent at
/// 10 %, 5 % hovered, r8), and the chosen tab's page, 784 × 470 pt, 20 pt in; 15 pt around, on the panel glass (r18) with
/// the panel outline.
///
/// Every tab's page is built. The pages under them (Site Search under General, Website data under Websites, Agent access
/// under AI) open as sheets over their tab (`SettingsSheet`), as do Waypoints and every question a
/// row asks; Settings under a sheet is blurred, dimmed and out of reach.
/// Plans and usage are on for the account (billing, the private side's: `DewCoreExtras.billingIsOn`).
@MainActor
private func billingIsOn(_ env: CommandEnvironment) -> Bool {
  env.backend.map { DewExtras.core?.billingIsOn($0) == true } ?? false
}

@MainActor
final class PreferencesView: NSView {
  private let env: CommandEnvironment
  private let app: AppState
  private var selected: PreferencesCategory
  private let glass: PanelGlass
  /// The panel's clip, 1 pt in (r17): the glass is cut there, so its rim's dark line lands on the panel's edge pixel
  /// and the outline's outer half shows what's under the panel (the glass reached the bounds: a light edge where the
  /// reference is dark; as Lazy Search's `clip`).
  private let glassClip = NSView()
  private let outline = StillShapeLayer()
  private let close = CloseButton()
  /// Settings' search: the title row's field, in place of "Dew Settings".
  private let search: PrefSearchField
  /// The held result, and the results page over the tab's while there's text.
  private var held = 0
  private var searchPage: SettingsSearchPage?
  /// Opened plain (the Dew Settings command, ⌘,), with no tab named: the field takes the focus once in the window.
  private let openedPlain: Bool
  private var focusedOnOpen = false
  /// Clicks in Settings' window: one on the field's padding gives it the keys, and passes on.
  private var clickMonitor: Any?
  private var tabs: [Tab] = []
  private var page: NSView?
  /// The tabs' accent and whether there's a tweak, read through `tabsObservation` (layout reads only what it stored).
  private var tabsObservation: StateObservation?

  private struct TabsState: Equatable {
    var accent: NSColor
    var hasTweaks: Bool
    /// Billing is on for the account: the Plan & usage tab shows.
    var hasBilling = false
  }

  static let pageHeight = SettingsMetrics.pageHeight

  init(env: CommandEnvironment, app: AppState, selected: PreferencesCategory?) {
    self.env = env
    self.app = app
    openedPlain = selected == nil
    search = PrefSearchField(app: app, placeholder: "Search settings")
    let wanted = selected ?? .general
    let missing = (wanted == .tweaks && env.context.tweakLibrary?.tweaks.isEmpty != false)
      || (wanted == .planAndUsage && (!billingIsOn(env) || AppExtras.settings == nil))
      || (wanted == .account && env.backend == nil)
    // A sub-page opens as a sheet over its tab: Site Search over General, and so on.
    let shown = missing ? .general : wanted
    self.selected = PreferencesModalView.sheetHost(shown) ?? shown
    glass = PanelGlass(app: app)
    super.init(frame: .zero)
    Self.byEnvironment.setObject(self, forKey: env)
    pendingSheet = subPageSheet(shown)
    wantsLayer = true
    glass.cornerRadius = SettingsMetrics.sheetRadius
    glass.rimInset = 1
    glassClip.wantsLayer = true
    glassClip.layer?.masksToBounds = true
    glassClip.layer?.cornerCurve = .continuous
    glassClip.addSubview(glass)
    addSubview(glassClip)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    // A cancel, as Esc is: back to the mini-window Settings was opened from (`ModalCenter.dismissCancelled`).
    close.action = { [weak env] in env?.modals.dismissCancelled() }
    addSubview(close)
    // The Shortcuts tab's search field's look, compact (primary 7 %, no focus ring), 300 × 28, r7, 9 in.
    search.compact = true
    search.compactHeight = Self.headerHeight
    search.compactRadius = 7
    search.compactInset = 9
    search.identify("preferences.search.field")
    ViewAnchors.anchor(search, "preferences.search")
    search.changed = { [weak self] in self?.searchChanged() }
    search.command = { [weak self] in self?.searchCommand($0) ?? false }
    addSubview(search)
    setAccessibilityIdentifier("preferences")
    let initial = tabsState()
    makeTabs(accent: initial.accent)
    // The chosen tab's accent follows the theme (a look picked in General › Theme), and the Tweaks tab comes and goes
    // with the tweaks (`isAvailable`, read again on each change).
    tabsObservation = StateObservation(value: { [weak self] in self?.tabsState() ?? TabsState(accent: .clear, hasTweaks: false) },
                                      changed: { [weak self] _ in self?.tabsChanged() })
    showPage()
  }

  private func tabsState() -> TabsState {
    TabsState(accent: app.palette.accent, hasTweaks: env.context.tweakLibrary?.tweaks.isEmpty == false,
              hasBilling: billingIsOn(env))
  }

  private func makeTabs(accent: NSColor) {
    for tab in tabs { tab.removeFromSuperview() }
    tabs = PreferencesCategory.allCases.filter(isAvailable).map { category in
      let tab = Tab(app: app, category: category)
      tab.accent = accent
      tab.isSelected = category.isSameTab(as: selected)
      // A tab click ends the search and drops the field's focus.
      tab.action = { [weak self] in
        self?.endSearch(unfocus: true)
        self?.select(category)
      }
      addUnderOverlays(tab)
      tab.isHidden = sheetLayer != nil
      return tab
    }
    needsLayout = true
  }

  private func tabsChanged() {
    let state = tabsState()
    // Billing turned off (signed out, or the server's word) while its page shows: Account in its place.
    if selected == .planAndUsage, !state.hasBilling { select(.account) }
    if tabs.map(\.category) != PreferencesCategory.allCases.filter(isAvailable) {
      makeTabs(accent: state.accent)
    } else {
      for tab in tabs { tab.accent = state.accent }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize {
    NSSize(width: 784 + 30, height: 15 + Self.headerHeight + 12 + Self.windowSlack + Self.tabHeight + 12 + Self.pageHeight + 15)
  }

  /// The title row: as tall as the search field (`SettingsSearchField.height`), the close button centred on it.
  static let headerHeight: CGFloat = 28

  /// 1 pt of the window's height that nothing is placed in (`fittingSize` only): it was a drop under the header, but
  /// the reference capture's tabs and page sit on the sums at 1× and 2× (measured 2026-11-27, macOS 27, foreground
  /// at both scales, and on macOS 15 and 26 at 1×: the app's were 1 pt low with it, the header exact). The
  /// window keeps the height it had, so it stays centred where the header matches.
  static let windowSlack: CGFloat = 1
  /// A tab: 7 + its 26 pt glyph + 3 + its name + 5, the name's line 14 pt for the 11 pt text (measured 19 Nov: the
  /// reference capture's tabs are 55 pt; the font's own line, 12.96, made them 53.96 and the page needed a 1 pt drop
  /// under them).
  static let tabHeight: CGFloat = 7 + 26 + 3 + 14 + 5

  /// `v` on the window's pixel grid (Settings' frames are whole points at 1×; unsnapped, the drops' fractions put the
  /// close button 0.33 pt low and the tabs on half points).
  private func px(_ v: CGFloat) -> CGFloat {
    let scale = window?.backingScaleFactor ?? 2
    return (v * scale).rounded() / scale
  }
  static let tabNameRaise: CGFloat = 0.5

  /// Tweaks shows once there's a tweak, and stays while it's open.
  private func isAvailable(_ category: PreferencesCategory) -> Bool {
    switch category {
    case .tweaks: return selected == .tweaks || env.context.tweakLibrary?.tweaks.isEmpty == false
    // Only while billing is on for the account; it stays while it's open.
    case .planAndUsage: return billingIsOn(env) && AppExtras.settings != nil
    // Account: only with Dew's server.
    case .account: return env.backend != nil
    // AI: a build without it has no AI tab; its agents' settings are in Advanced (`agentAccessHost`).
    case .dewAgent: return AppExtras.settings != nil
    default: return true
    }
  }

  /// A row's link: a sub-page opens as a sheet over this tab; another tab is shown.
  private func go(_ category: PreferencesCategory) {
    if let sub = subPageSheet(category) { present(sheet: sub) } else { select(category) }
  }

  /// Shows `category`'s tab from outside Settings' own rows (Dew Agent's out-of-credits card while Settings is open).
  func go(to category: PreferencesCategory) {
    endSearch(unfocus: true)
    select(category)
  }

  private func select(_ category: PreferencesCategory) {
    let left = selected
    selected = category
    // Leaving Tweaks with no tweak left takes its tab away.
    if left == .tweaks, category != .tweaks, !isAvailable(.tweaks) { makeTabs(accent: tabsState().accent) }
    showPage()
  }

  private func showPage() {
    env.modals.shownPreferencesCategory = shownSheet?.category ?? selected
    page?.removeFromSuperview()
    let view: NSView
    switch selected {
    case .general: view = GeneralPreferences.page(env: env, app: app) { [weak self] in self?.go($0) }
    case .siteSearch: view = SiteSearchPreferences(app: app, env: env) { [weak self] in self?.select(.general) }
    case .advanced: view = GeneralPreferences.advanced(env: env, app: app) { [weak self] in self?.go($0) }
    case .pagesAndLinks: view = GeneralPreferences.pagesAndLinks(env: env, app: app) { [weak self] in self?.go($0) }
    case .dewAgent:
      // A build without AI has no AI tab: Advanced, where its agents' settings are.
      view = AppExtras.settings?.aiPage(env: env, app: app) { [weak self] in self?.go($0) }
        ?? GeneralPreferences.advanced(env: env, app: app) { [weak self] in self?.go($0) }
    case .account: view = AccountPreferences.page(env: env, app: app)
    case .planAndUsage:
      view = AppExtras.settings?.planPage(env: env, app: app) { [weak self] in self?.present(sheet: $0) }
        ?? GeneralPreferences.page(env: env, app: app) { [weak self] in self?.go($0) }
    case .shortcuts: view = ShortcutsPage(env: env, app: app)
    case .profiles: view = ProfilesPage(app: app, env: env)
    case .passwordManager: view = PasswordsPage(app: app, env: env)
    case .tweaks:
      if let library = env.context.tweakLibrary {
        view = TweaksPreferences.page(library: library, app: app)
      } else {
        view = SettingsPage(app: app, id: nil) { [Settings.Group(title: nil, footer: nil, rows: [Settings.Row(title: "No tweaks yet.")])] }
      }
    case .websiteSettings(.settings):
      view = WebsitePreferences.page(env: env, app: app) { [weak self] in self?.go($0) }
    case .websiteSettings(.manageWebsiteData):
      view = WebsiteDataPreferences.page(env: env, app: app) { [weak self] in self?.select(.websiteSettings(.settings)) }
    case .agentAccess:
      view = AgentAccessPreferences.page(store: AgentGrantStore.current, app: app) { [weak self] in
        self?.select(PreferencesCategory.agentAccessHost)
      }
    }
    // Under the search's results and a sheet (or the blur easing off one), never over them.
    addUnderOverlays(view)
    view.isHidden = sheetLayer != nil || searchPage != nil
    page = view
    for tab in tabs { tab.isSelected = tab.category.isSameTab(as: selected) }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    glassClip.frame = bounds.insetBy(dx: 1, dy: 1)
    glassClip.layer?.cornerRadius = SettingsMetrics.sheetRadius - 1
    glass.frame = CGRect(x: -1, y: -1, width: bounds.width, height: bounds.height)
    outline.frame = bounds
    outline.path = Shapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: SettingsMetrics.sheetRadius - 0.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    var y: CGFloat = 15
    // The header row is as tall as the search field (28 pt, centred), the close button centred on it. (The 0.5 pt drop
    // the 15 pt title's line gave is gone with the title: the field is whole points.)
    let header = Self.headerHeight
    close.frame = CGRect(x: 15, y: px(y + (header - 12) / 2), width: 12, height: 12)
    search.frame = CGRect(x: px((bounds.width - SettingsSearchPage.fieldWidth) / 2), y: y, width: SettingsSearchPage.fieldWidth, height: header)
    y += header + 12
    // `HStack(spacing: 4)` of `.frame(maxWidth: .infinity)` tabs whose names don't shrink: a tab whose name is wider than
    // its share keeps the name's width, the others share what's left equally (they were all equal: "Passwords &
    // AutoFill" was cut to "sswords & Auto"); each is as tall as its glyph and name (7 + 26 + 3 + name + 5, not 60).
    let tabsWidth: CGFloat = 744
    let widths = Self.shareWidths(tabs.map { $0.nameWidth }, total: tabsWidth - CGFloat(max(0, tabs.count - 1)) * 4)
    y = px(y)
    let tabHeight = Self.tabHeight
    var x = (bounds.width - tabsWidth) / 2
    for (tab, width) in zip(tabs, widths) {
      // Each tab's edges on the pixel grid (65 and 66 pt in turn where the share is 65.5).
      tab.frame = CGRect(x: px(x), y: y, width: px(x + width) - px(x), height: tabHeight)
      x += width + 4
    }
    y += tabHeight + 12
    page?.frame = CGRect(x: 15 + 20, y: y, width: 784 - 40, height: Self.pageHeight)
    searchPage?.frame = CGRect(x: 15 + 20, y: y, width: 784 - 40, height: Self.pageHeight)
    sheetLayer?.frame = bounds
    closingLayer?.frame = bounds
    if pendingSheet != nil, window != nil, bounds.width > 0 {
      // Opened on a sub-page: its sheet once Settings is laid out (its still needs the page).
      DispatchQueue.main.async { [weak self] in
        guard let self, let sheet = self.pendingSheet else { return }
        self.pendingSheet = nil
        self.present(sheet: sheet, animated: false)
      }
    }
  }

  /// `view` under the search's results and a sheet (or the one fading off), never over them.
  private func addUnderOverlays(_ view: NSView) {
    let overlays: [NSView] = [searchPage as NSView?, sheetLayer as NSView?, closingLayer as NSView?].compactMap { $0 }
    if let lowest = subviews.first(where: { sub in overlays.contains { $0 === sub } }) {
      addSubview(view, positioned: .below, relativeTo: lowest)
    } else {
      addSubview(view)
    }
  }

  // MARK: Search (`SettingsSearchPage` and its wiring)

  /// What the text finds among this build's tabs, grouped by tab in the tabs' order: the held row is the top one on
  /// screen, and ↓ goes down the page.
  private var searchResults: [SettingsSearchEntry] {
    let entries = SettingsSearch.entries(available: isAvailable).filter { SettingsSearch.shownNow($0, env: env) }
    let found = SettingsSearch.search(search.text, in: entries)
    let order = PreferencesCategory.allCases
    return found.enumerated().sorted { a, b in
      let ta = order.firstIndex { a.element.tab.isSameTab(as: $0) } ?? 0, tb = order.firstIndex { b.element.tab.isSameTab(as: $0) } ?? 0
      return ta != tb ? ta < tb : a.offset < b.offset
    }.map(\.element)
  }

  /// The text changed: the first result held, the results shown while there's text, a jump's mark gone.
  private func searchChanged() {
    held = 0
    SettingsJump.clear()
    armSheet()
    updateSearchPage()
  }

  /// The results page while there's text and no sheet is up, over the tab's page (kept, hidden, so ending the search
  /// shows it as it was); no tab lit and the tabs with no match faded meanwhile.
  private func updateSearchPage() {
    let text = search.text
    let shown = !text.isEmpty && sheetLayer == nil
    let results = shown ? searchResults : []
    if shown {
      let resultsPage: SettingsSearchPage
      if let searchPage {
        resultsPage = searchPage
      } else {
        resultsPage = SettingsSearchPage(app: app, env: env)
        resultsPage.pick = { [weak self] entry in self?.jump(to: entry) }
        // Over the tab's page, under a sheet fading off.
        if let over = closingLayer { addSubview(resultsPage, positioned: .below, relativeTo: over) } else { addSubview(resultsPage) }
        searchPage = resultsPage
      }
      held = min(held, max(0, results.count - 1))
      resultsPage.show(query: text, results: results, held: held)
    } else {
      searchPage?.removeFromSuperview()
      searchPage = nil
    }
    // Under a sheet the sheet's own hiding holds.
    if sheetLayer == nil { page?.isHidden = shown }
    for tab in tabs {
      tab.isSelected = !shown && tab.category.isSameTab(as: selected)
      tab.faded = shown && !results.contains { $0.tab.isSameTab(as: tab.category) }
    }
    needsLayout = true
  }

  /// ↑ and ↓ move the held result, Return jumps to it (`searchKey`).
  private func searchCommand(_ selector: Selector) -> Bool {
    let up = selector == #selector(NSResponder.moveUp(_:))
    let down = selector == #selector(NSResponder.moveDown(_:))
    let enter = selector == #selector(NSResponder.insertNewline(_:))
    guard up || down || enter else { return false }
    // The results on screen, which ↑, ↓ and Return walk (not a fresh search, which could differ if the account changed).
    guard let found = searchPage?.results, !found.isEmpty else { return false }
    if up {
      held = max(0, held - 1)
    } else if down {
      held = min(found.count - 1, held + 1)
    } else {
      jump(to: found[min(held, found.count - 1)])
      return true
    }
    searchPage?.held = held
    return true
  }

  /// Clears the search, so the tab's page shows again (Esc, a tab clicked, a jump); `unfocus`, the field lets go of the
  /// keys too.
  private func endSearch(unfocus: Bool) {
    if unfocus, search.isFocused { window?.makeFirstResponder(nil) }
    // With text, `changed` runs `searchChanged`: the results go, the Esc hook with them.
    search.setText("")
    held = 0
    updateSearchPage()
  }

  /// To `entry`'s row: its tab, then (once the page has laid it out) scrolled a third down and marked with the guide's
  /// brackets. A row only shown while another switch is on lands on that switch; a tab's own entry only opens the tab.
  private func jump(to entry: SettingsSearchEntry) {
    // The row, or the switch that shows it while it's hidden (`SettingsSearch.landing`): its tab is the one to open.
    let chain = SettingsSearch.landing(entry, in: SettingsSearch.entries(available: isAvailable), env: env)
    let tab = chain.first?.tab ?? entry.tab
    endSearch(unfocus: true)
    if !selected.isSameTab(as: tab) { select(tab) }
    guard !entry.isTab else { return }
    let colour = app.palette.accent
    let animated = env.context.boolPreference(.enableAnimations)
    // The new tab's page is laid out on the next turns: look for the row for up to half a second, while the person
    // hasn't moved on (typed again, picked another tab or result).
    let me = SettingsJump.begin()
    func attempt(_ left: Int) {
      guard let window, SettingsJump.isLatest(me), search.text.isEmpty, selected.isSameTab(as: tab) else { return }
      if let found = SettingsJump.target(chain, in: window) {
        SettingsJump.reveal(found.view, colour: colour, animated: animated)
      } else if left > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { attempt(left - 1) }
      }
    }
    DispatchQueue.main.async { attempt(16) }
  }

  /// The field takes the keys (⌘F, a plain open).
  private func focusSearch() {
    search.focus()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    clickMonitor = nil
    guard window != nil else {
      SettingsJump.clear()
      return
    }
    // Pointer action: none — a click on the field's padding gives it the keys, and goes on (plumbing)
    clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
      guard let self, event.window === self.window else { return event }
      self.searchClick(at: self.convert(event.locationInWindow, from: nil))
      return event
    }
    // Opened plain: the field has the focus, so typing searches at once. Opened at a named tab, a
    // sub-page or a scroll target it doesn't; ⌘F focuses it.
    guard openedPlain, !focusedOnOpen, pendingSheet == nil, sheetLayer == nil, env.settingsScrollTarget == nil else { return }
    focusedOnOpen = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.window != nil, self.sheetLayer == nil else { return }
      self.search.focus()
    }
  }

  /// A click in Settings' window: on the field's padding (round the text) it takes the keys too.
  private func searchClick(at point: NSPoint) {
    guard sheetLayer == nil, search.frame.contains(point), !search.isFocused else { return }
    DispatchQueue.main.async { [weak self] in self?.search.focus() }
  }

  /// ⌘F, on any tab (Shortcuts' own search stays a click away): Settings' search. Not under a sheet or while a shortcut
  /// is being recorded.
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
    if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f", window != nil {
      guard sheetLayer == nil, env.keyboard.recording == nil else { return super.performKeyEquivalent(with: event) }
      focusSearch()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  // MARK: Sheets over Settings (`SettingsSheet`)

  /// Each window's Settings (by its command environment), for a row that asks over it (`\.settingsSheets`).
  private static let byEnvironment = NSMapTable<CommandEnvironment, PreferencesView>.weakToWeakObjects()

  /// The Settings showing for `env`, to open a sheet over; nil outside Settings (the row then asks as before).
  static func sheets(for env: CommandEnvironment) -> PreferencesView? {
    guard let shown = byEnvironment.object(forKey: env), shown.window != nil else { return nil }
    return shown
  }

  private var sheetLayer: SettingsSheetLayer?
  private var closingLayer: SettingsSheetLayer?
  /// The sheet Settings opened with (a sub-page), shown once laid out.
  private var pendingSheet: SettingsSheet?
  /// Settings as a blurred still while a sheet is up (made as the first sheet opens, kept while another replaces it).
  private var settingsStill: CGImage?
  var shownSheet: SettingsSheet? { sheetLayer?.sheet ?? pendingSheet }

  /// Settings' own views, hidden (out of reach and of VoiceOver) under a sheet.
  private var settingsViews: [NSView] { [close, search] + tabs + [page].compactMap { $0 } }

  /// A sub-page as a sheet over its tab (they were pages of their own, with a "‹ General" link back). Nil for a tab.
  private func subPageSheet(_ category: PreferencesCategory) -> SettingsSheet? {
    switch category {
    case .siteSearch:
      var sheet = SettingsSheet(id: "siteSearch", kind: .panel(title: "Site Search", content: SiteSearchPreferences(app: app, env: env, back: nil),
                                                                   footer: nil))
      sheet.subtitle = "Type a keyword in Lazy Search, then press Tab, to search its site."
      sheet.category = category
      return sheet
    case .websiteSettings(.manageWebsiteData):
      var sheet = SettingsSheet(id: "websiteData", kind: .panel(title: "Website data", content: WebsiteDataPreferences.page(env: env, app: app, back: nil),
                                                                    footer: nil))
      sheet.subtitle = WebsiteDataPreferences.intro
      sheet.category = category
      return sheet
    case .agentAccess:
      var sheet = SettingsSheet(id: "agentAccess",
                                    kind: .panel(title: "Agent access", content: AgentAccessPreferences.page(store: AgentGrantStore.current, app: app, back: nil),
                                                 footer: nil))
      sheet.subtitle = AgentAccessPreferences.intro
      sheet.category = category
      return sheet
    default:
      return nil
    }
  }

  /// Dew's sign-in card over Settings, which stays on Account.
  func signIn() {
    present(sheet: SettingsSheet(id: "signIn", kind: .signIn))
  }

  /// A question over Settings, which stays open under it. `onClose` runs after any of its buttons.
  func ask(_ id: String, _ operation: SensitiveOperation, onClose: (() -> Void)? = nil) {
    present(sheet: SettingsSheet(id: id, kind: .dialog(operation), onClose: onClose))
  }

  /// Shows `sheet` over Settings (in place of one already up).
  func present(sheet: SettingsSheet, animated: Bool = true) {
    let close: () -> Void = { [weak self] in self?.closeSheet() }
    let view: NSView
    switch sheet.kind {
    case let .panel(title, content, footer):
      view = SettingsPanelSheet(app: app, id: sheet.id, title: title, subtitle: sheet.subtitle, content: content, footer: footer,
                                contentHeight: sheet.contentHeight, close: close)
    case .dialog(let operation):
      view = DialogHost(card: dialogCard(operation, close: close))
    case .signIn:
      // Sign-in finishes late (a link, a code check): its close ends this card only, never a sheet shown since.
      let card = SignInModal(app: app, env: env, close: { [weak self, token = sheet.token] in self?.closeSheetIfShowing(token) })
      let host = DialogHost(card: card)
      ViewAnchors.tag(host, "preferences.sheet.signIn")
      view = host
    case .card(let card, _):
      view = DialogHost(card: card)
    }
    let replacing = sheetLayer
    if replacing == nil { settingsStill = SettingsSheetLayer.blurredStill(of: self, hiding: [glass]) }
    let layer = SettingsSheetLayer(sheet: sheet, sheetView: view, settingsStill: settingsStill) { [weak self] in
      guard let self, let sheet = self.sheetLayer?.sheet else { return }
      Self.sheetClickOut(sheet, keyboardShortcut: false, close: { self.closeSheet() })
    }
    layer.frame = bounds
    addSubview(layer)
    sheetLayer = layer
    replacing?.removeFromSuperview()
    if replacing == nil {
      if animated {
        layer.startHidden()
        layer.fadeStill(in: true) { [weak self, weak layer] in
          guard let self, let layer, self.sheetLayer === layer else { return }
          for v in self.settingsViews { v.isHidden = true }
        }
      } else {
        for v in settingsViews { v.isHidden = true }
      }
    }
    armSheet()
    updateSearchPage()
    needsLayout = true
  }

  private func closeSheetIfShowing(_ token: UUID) {
    if sheetLayer?.sheet.token == token { closeSheet() }
  }

  /// Closes the sheet (Settings stays on its tab), then runs its `onClose`.
  func closeSheet() {
    guard let closing = sheetLayer else { return }
    sheetLayer = nil
    settingsStill = nil
    for v in settingsViews { v.isHidden = false }
    // The sheet and the dim go at once; the blur eases off Settings.
    closing.sheetView.removeFromSuperview()
    for v in closing.subviews { v.removeFromSuperview() }
    closingLayer?.removeFromSuperview()
    closingLayer = closing
    closing.fadeStill(in: false) { [weak self, weak closing] in
      closing?.removeFromSuperview()
      if self?.closingLayer === closing { self?.closingLayer = nil }
    }
    armSheet()
    updateSearchPage()
    closing.sheet.onClose?()
  }

  /// Esc and a click on the window's backdrop reach the sheet before Settings (`ModalCenter.childClickOut`); every
  /// `ModalCenter.present` clears the hook. `dew ui state` names the sub-page a sheet shows.
  private func armSheet() {
    if sheetLayer == nil {
      // Esc with text in the search clears it (and shows the tab again); with none, Settings closes. Esc only: a
      // click on the window's backdrop still closes Settings.
      env.modals.childClickOut = search.text.isEmpty ? nil : { [weak self] keyboardShortcut in
        guard keyboardShortcut, let self else { return false }
        self.endSearch(unfocus: false)
        return true
      }
    } else {
      env.modals.childClickOut = { [weak self] keyboardShortcut in
        guard let self, let sheet = self.sheetLayer?.sheet else { return false }
        Self.sheetClickOut(sheet, keyboardShortcut: keyboardShortcut, close: { self.closeSheet() })
        return true
      }
    }
    env.modals.shownPreferencesCategory = sheetLayer?.sheet.category ?? selected
    // A sign-in link opened while the sign-in card is up asks there (BackendWiring's `handleDewURL`).
    env.modals.shownSettingsSheetID = sheetLayer?.sheet.id
  }

  /// Esc or a click outside a sheet: a panel closes; a confirmation runs its Cancel button on Esc and ignores clicks, as
  /// the alert it replaces did.
  static func sheetClickOut(_ sheet: SettingsSheet, keyboardShortcut: Bool, close: () -> Void) {
    switch sheet.kind {
    case .panel, .signIn:
      close()
    case .card(_, let holdsOpen):
      if !holdsOpen() { close() }
    case .dialog(let operation):
      guard keyboardShortcut else { return }
      operation.buttons.last { $0.style == .cancelAction && $0.shortcutEnabled }?.action()
      close()
    }
  }

  /// A confirmation over Settings in the app's alert look (`ModalDialogView`, skinny or wide), each button closing it.
  private func dialogCard(_ operation: SensitiveOperation, close: @escaping () -> Void) -> NSView {
    let buttons = CommandDialogs.buttons(operation.presentedButtons { close() }, modals: env.modals)
    if operation.large {
      return WideDialog(app: app, title: operation.presentedTitle, iconSpec: operation.presentedIcon, text: operation.message,
                            buttons: buttons, identifier: "modal.dialog")
    }
    return PromptCard(app: app, title: operation.presentedTitle, iconSpec: operation.presentedIcon, text: operation.message,
                          buttons: buttons, content: operation.option.map { SensitiveOptionView(app: app, option: $0) }, keyRowAlways: false,
                          identifier: "modal.dialog")
  }

  /// A dialog over Settings with its shadow (black 25 %, 24 pt, 10 pt down), at the card's own size.
  final class DialogHost: NSView {
    private let card: NSView
    private let shadowLayer = StillShapeLayer()
    init(card: NSView) {
      self.card = card
      super.init(frame: .zero)
      wantsLayer = true
      layer?.masksToBounds = false
      shadowLayer.actions = ["shadowPath": NSNull(), "path": NSNull()]
      layer?.addSublayer(shadowLayer)
      addSubview(card)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { card.fittingSize }
    override func layout() {
      super.layout()
      card.frame = bounds
      // A card whose size follows its step (the sign-in card's `sizeChanged`): the sheet layer centres it again.
      if bounds.size != card.fittingSize { superview?.needsLayout = true }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      shadowLayer.frame = bounds
      shadowLayer.shadowPath = Shapes.continuous(bounds.insetBy(dx: 1, dy: 1), radius: 17)
      shadowLayer.shadowColor = NSColor.black.cgColor
      shadowLayer.shadowOpacity = 0.25
      shadowLayer.shadowRadius = 24
      shadowLayer.shadowOffset = Shadow.offset(down: 10, for: shadowLayer)
      CATransaction.commit()
    }
  }

  /// Under a sheet, VoiceOver reads only the sheet.
  override func accessibilityChildren() -> [Any]? {
    if let sheetLayer { return [sheetLayer] }
    return super.accessibilityChildren()
  }

  /// A line of text's height as SwiftUI's Text lays it out (ascender, descender and leading).
  static func lineHeight(_ font: NSFont) -> CGFloat { font.ascender - font.descender + font.leading }

  /// SwiftUI's HStack sharing for children that fill (`maxWidth: .infinity`) but won't go under `minimums`: the least
  /// flexible first, each offered an equal share of what's left and taking at least its minimum.
  static func shareWidths(_ minimums: [CGFloat], total: CGFloat) -> [CGFloat] {
    var widths = Array(repeating: CGFloat(0), count: minimums.count)
    var remaining = total
    var left = minimums.count
    for i in minimums.indices.sorted(by: { minimums[$0] > minimums[$1] }) {
      let share = remaining / CGFloat(max(1, left))
      widths[i] = max(share, minimums[i])
      remaining -= widths[i]
      left -= 1
    }
    return widths
  }

  /// A tab: its glyph over its name.
  final class Tab: NSView {
    /// Takes the first click into a window that isn't key (`StandardButton`'s note).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    let category: PreferencesCategory
    var action: (() -> Void)?
    var isSelected = false { didSet { needsLayout = true } }
    /// No result in this tab while the search's results show: the glyph and name at 45 %.
    var faded = false { didSet { if faded != oldValue { needsLayout = true } } }
    /// The theme's accent, as the sheet last read it (layout reads this, not the palette).
    var accent: NSColor = .controlAccentColor { didSet { if accent != oldValue { needsLayout = true } } }
    private let app: AppState
    private let glyph = StillLayer()
    private let name = Label(labelWithString: "")
    private var hovering = false
    private var tracking: NSTrackingArea?
    /// The name's own width (`fixedSize`): the least the tab takes.
    var nameWidth: CGFloat { max(0, name.intrinsicContentSize.width - 4) }

    init(app: AppState, category: PreferencesCategory) {
      self.app = app
      self.category = category
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.cornerCurve = .continuous
      layer?.addSublayer(glyph)
      name.font = .systemFont(ofSize: 11)
      name.stringValue = category.name
      // The tab's name, no text of its own (the tab is the button).
      name.setAccessibilityElement(false)
      addSubview(name)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      setAccessibilityLabel(category.name)
      setAccessibilityIdentifier("preferences.category.\(category.name)")
      ViewAnchors.tag(self, "preferences.category.\(category.name)")
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let color = isSelected ? accent : NSColor.labelColor.opacity(0.75)
      layer?.backgroundColor = accent.opacity(isSelected ? 0.1 : (hovering ? 0.05 : 0)).cgColor(in: appearance)
      if let drawn = IconGlyph.draw(category.icon, .init(color: color, fontSize: 19, weight: .medium, size: 26, height: 26), cache: nil, offline: true,
                                        appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
        drawn.apply(to: glyph)
        glyph.contentsScale = window?.backingScaleFactor ?? 2
        // On the window's pixel grid (a half to the right and down; on a half it drew a pixel off and blurred: shared
        // cause 2).
        glyph.frame = TextPixels.snapped(drawn.frame.offsetBy(dx: (bounds.width - 26) / 2, dy: 7), in: self)
      }
      name.textColor = color
      glyph.opacity = faded ? 0.45 : 1
      name.alphaValue = faded ? 0.45 : 1
      let ns = name.intrinsicContentSize
      name.frame = CGRect(x: (bounds.width - ns.width) / 2, y: 7 + 26 + 3 - PreferencesView.tabNameRaise, width: ns.width, height: ns.height)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }

    /// VoiceOver's press, as a click.
    override func accessibilityPerformPress() -> Bool {
      action?()
      return action != nil
    }
  }

  /// `PrefCloseButton`: a 12 pt mild-danger light, its × (8 pt bold, black at 50 % multiplied) on hover.
  final class CloseButton: NSView {
    /// Takes the first click into a window that isn't key (`StandardButton`'s note).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var action: (() -> Void)?
    private let fill = StillLayer()
    private let glyph = StillLayer()
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      fill.cornerRadius = 6
      layer?.addSublayer(fill)
      glyph.compositingFilter = "multiplyBlendMode"
      glyph.opacity = 0
      layer?.addSublayer(glyph)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      setAccessibilityLabel("Close")
      setAccessibilityIdentifier("preferences.close")
      ViewAnchors.tag(self, "preferences.close")
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      fill.frame = bounds
      fill.backgroundColor = NSColor.mildDanger.cgColor(in: effectiveAppearance)
      if let image = SymbolImages.image("multiply", pointSize: 8, weight: .bold, color: NSColor.black.withAlphaComponent(0.5), appearance: effectiveAppearance,
                                       scale: window?.backingScaleFactor ?? 2) {
        image.apply(to: glyph)
        glyph.frame = CGRect(x: (bounds.width - image.size.width) / 2, y: (bounds.height - image.size.height) / 2, width: image.size.width,
                             height: image.size.height)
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

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { glyph.opacity = 1 }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { glyph.opacity = 0 }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
    }

    /// VoiceOver's press, as a click.
    override func accessibilityPerformPress() -> Bool {
      action?()
      return action != nil
    }
  }
}

/// Settings › General (UI/Preferences/GeneralPreferencesView.swift's `GeneralPreferencesView`): Basics (default browser,
/// downloads, quitting, hints), Search (the engines, Site Search, the blur) and Look (the theme, animations, the top bar).
@MainActor
enum GeneralPreferences {
  /// `GeneralPreferencesView.siteSearchValue`: beside Site Search's chevron, how many keywords are the person's own and
  /// how many built-in ones are turned off ("2 of your own, 1 off"); nothing while neither.
  static func siteSearchValue(_ own: Int, off: Int) -> String? {
    let parts = (own == 0 ? [] : ["\(own) of your own"]) + (off == 0 ? [] : ["\(off) off"])
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }

  /// Basics' "Nightly updates" (`GeneralPreferencesView`): only in builds that carry a beta feed
  /// (`NightlyUpdates.isAvailable`), the switch read from and written to `NightlyUpdates` (app-wide, standard defaults).
  static func nightlyUpdatesRows() -> [Settings.Row] {
    guard NightlyUpdates.isAvailable() else { return [] }
    return [
      Settings.Row(title: "Nightly updates", subtitle: "Get new versions every 3 hours, before everyone else. They may have more bugs.",
                       control: .toggle(id: nil, disabled: false, disabledValue: false, get: { NightlyUpdates.isOn() },
                                        set: { NightlyUpdates.set($0) })),
    ]
  }

  static func page(env: CommandEnvironment, app: AppState, navigate: @escaping (PreferencesCategory) -> Void) -> NSView {
    let ctx = env.context
    let settings = env.settings
    weak var page: SettingsPage?
    // `ThemePickerRow`: the setup's pictures of each look, on its example app, drawn once each and shown as stills
    // (`SettingsLookPicture`; `DEW_SETTINGS_LIVE_PREVIEWS=1` keeps the live copy); Custom's card opens the
    // theme picker. `AppIconPickerRow`: Dew's Dock icon, light or dark with the Mac. Each made once for the page (they
    // observe what they show), not on each call of the rows' size closures: a layout made three of each, each Theme row
    // five setup pictures.
    let theme = ThemePickerRow(app: app, selection: .init(get: { ctx.colorScheme }, set: { ctx.colorScheme = $0 }),
                                   thumbnail: { look, w in SettingsLookPicture(app: app, look: look, width: w) },
                                   editCustom: { ctx.showThemePicker() }, locked: ctx.themeLockedByIncognito)
    let appIcon = AppIconPickerRow(app: app, choices: AppIconController.shared.choices)
    let built = SettingsPage(app: app, id: "general") {
      let status = ctx.defaultBrowserStatus
      let folder = ctx.downloadsFolder
      // A custom engine (or one only Dew's older builds offered) shows as the pick, not an empty menu.
      let engines = SearchEngine.settingsChoices(current: settings.settings.preferredSearchEngine)
      return [
        Settings.Group(title: "Basics", footer: nil, rows: [
          Settings.Row(title: "Default browser", subtitle: status.isDew ? "Dew is your default browser." : "Links from other apps open in another browser.",
                           control: status.isDew ? .none : .button(title: "Set as default", prominent: false, id: "setDefault") {
                             // Once macOS's prompt is answered, the row reads the status again (`status = ctx.defaultBrowserStatus`).
                             Task { @MainActor in
                               _ = await ctx.makeDefaultBrowser()
                               page?.reload()
                             }
                           }),
          Settings.Row(title: "Save downloads to", subtitle: nil, control: .picker(id: "advanced.downloadLocation",
            titles: [(folder ?? Preferences.defaultDownloadsFolder).lastPathComponent, "Other", "Ask each time"],
            selected: { folder != nil ? 0 : 2 }, pick: { index in
              switch index {
              case 0: ctx.downloadsFolder = folder ?? Preferences.defaultDownloadsFolder
              case 2: ctx.downloadsFolder = nil
              default:
                let panel = DownloadFolderPanel.make(message: "Choose a new downloads folder", directory: folder)
                panel.begin { response in
                  MainActor.assumeIsolated {
                    guard response == .OK, let url = panel.url else { return }
                    ctx.downloadsFolder = url
                  }
                }
              }
            }), controlAccessibilityID: "preferences.advanced.downloadLocation", pickerDividersBefore: [2], pickerSymbols: [0: "folder"]),
          Settings.Row(title: "Ask before quitting", subtitle: "⌘Q asks first, so you don't quit by accident.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { !settings.settings.blockAccidentalQuitProtection },
                                            set: { settings.settings.blockAccidentalQuitProtection = !$0 })),
          Settings.Row(title: "Tips and shortcut hints", subtitle: "Small notes that point out features and their keys.",
                           // The one Tips switch (`enableNudges`, as `dew settings tips`): off, no tour offer, no hints and no
                           // shortcut nudges. The row keeps its id from when it was bound to `reduceHints`, which it no longer writes.
                           control: .toggle(id: "Fewer hints", disabled: false, disabledValue: false, get: { ctx.boolPreference(.enableNudges) },
                                            set: { ctx.setBoolPreference(.enableNudges, $0) })),
          // `reduceHints` (`dew settings reduce-hints`): fewer tips and no shortcut nudges while Tips is on, and tooltips
          // and page previews wait 1.5 s whatever Tips is.
          Settings.Row(title: "Reduce informational hints", subtitle: "Fewer tips and shortcut hints. Tooltips wait a little longer.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(.reduceHints) },
                                            set: { ctx.setBoolPreference(.reduceHints, $0) })),
          Settings.Row(title: "Page previews", subtitle: "Rest the pointer on a page in the sidebar to see it.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(.pagePreviews) },
                                            set: { ctx.setBoolPreference(.pagePreviews, $0) })),
          Settings.Row(title: "Suggestions", subtitle: "Dew suggests a change when you repeat something.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(.suggestions) },
                                            set: { ctx.setBoolPreference(.suggestions, $0) })),
          // GeneralPreferencesView's "Share usage stats" (docs/analytics.md): the switch AppState hands to the analytics client.
          Settings.Row(title: "Share usage stats", subtitle: "Tells the Dew team which features you use. Never your pages, sites or typing.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(.shareUsageStats) },
                                            set: { ctx.setBoolPreference(.shareUsageStats, $0) }),
                           // Its ⓘ: What Dew shares over Settings (`UsageStatsSheet`).
                           info: { [weak env, weak app] in
                             guard let env, let app else { return }
                             PreferencesView.sheets(for: env)?.present(sheet: UsageStatsSheet.sheet(app: app))
                           }),
        ] + nightlyUpdatesRows()),
        Settings.Group(title: "Search", footer: nil, rows: [
          Settings.Row(title: "Search engine", subtitle: "Where Lazy Search sends a search.", control: .picker(id: nil, titles: engines.map(\.displayTitle),
            selected: { engines.firstIndex(of: settings.settings.preferredSearchEngine) ?? 0 },
            pick: { settings.settings.preferredSearchEngine = engines[$0] })),
          // `SettingsLinkRow`: on to Site Search, its own keywords' count beside the chevron.
          Settings.Row(title: "Site Search", subtitle: "Type a keyword, then Tab, to search one site: “yt” for YouTube.",
                           control: .link(value: siteSearchValue(settings.settings.siteSearchShortcuts.count,
                                                           off: SiteSearchKeywords.shownOff(settings.settings).count), id: "general.siteSearch") {
                             navigate(.siteSearch)
                           }),
          Settings.Row(title: "Blur behind Lazy Search", subtitle: "Softens the page behind it, so you can focus on the search.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { settings.settings.allowBlurBehindModals },
                                            set: { settings.settings.allowBlurBehindModals = $0 })),
        ]),
        Settings.Group(title: "Look", footer: nil, rows: [
          Settings.Row(title: "Theme", custom: { width in (theme, theme.height(width: width)) }, customIsLive: true),
          Settings.Row(title: "App icon", custom: { width in (appIcon, appIcon.height(width: width)) }, customIsLive: true),
          Settings.Row(title: "Animations", subtitle: "Turn them off to make Dew feel snappier.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(.enableAnimations) },
                                            set: { ctx.setBoolPreference(.enableAnimations, $0) })),
          // Every window's, this Mac's only (`SidebarPlacement`; GeneralPreferencesView's "Sidebar position").
          Settings.Row(title: "Sidebar position", subtitle: "Which side of the window the sidebar sits on.",
                           control: .picker(id: nil, titles: SidebarPlacement.allCases.map(\.title),
                                            selected: { SidebarPlacement.allCases.firstIndex(of: ctx.sidebarPlacement) ?? 0 },
                                            pick: { ctx.sidebarPlacement = SidebarPlacement.allCases[$0] })),
          Settings.Row(title: "Always show the top bar", subtitle: "When off, move the pointer to the top of the window to bring it back.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { !ctx.boolPreference(.enableAutoHideTopbar) },
                                            set: { ctx.setBoolPreference(.enableAutoHideTopbar, !$0) })),
          Settings.Row(title: "Website name in the top bar", subtitle: "Hover it to see the full address.",
                           control: .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(.showUrlInTitleBar) },
                                            set: { ctx.setBoolPreference(.showUrlInTitleBar, $0) })),
          // "Your buttons": edited in the bars themselves (Settings closes).
          Settings.Row(title: "Buttons", subtitle: "Add your own, hide some, or move them.",
                           control: .button(title: "Customize Buttons", prominent: false, id: "editButtons") { ctx.customizeButtons() }),
        ] + buttonResets(env: env, app: app)),
      ]
    }
    // Coming back from System Settings (or a link router's own) reads the default browser again.
    built.reloadsOnActivation()
    // Nightly updates moved by the server's channel while the page is open (`NightlyUpdates.applyServerChannel`).
    built.reloads(on: NightlyUpdates.didChange)
    // The theme alert's Change Theme opens the page at Look, Theme first.
    if env.settingsScrollTarget == "settings.theme" {
      built.opensScrolledTo = ("Look", { env.settingsScrollTarget = nil })
    }
    page = built
    return built
  }

  /// Under Buttons, while something differs from Dew's own: Reset buttons (every place, the sidebar's rows, page rows
  /// and the hidden parts; Customize Buttons' panel shows only the bars) and Reset icons (the commands' icons, which only
  /// Dew Agent and `dew buttons` set). Each asks first, then applies as `dew buttons reset` / `reset-icons` does: synced,
  /// with a toast whose Undo puts it back (`DewCommands.resetButtons`). Read here, so the page's observation shows and
  /// hides them as the layout changes.
  static func buttonResets(env: CommandEnvironment, app: AppState) -> [Settings.Row] {
    let layout = app.preferences.buttonLayout
    func confirm(_ edit: ButtonEdit, icons: Int?) {
      let reset: @MainActor () -> Void = { [weak app] in if let app { DewCommands.resetButtons(edit, app: app) } }
      if let sheets = PreferencesView.sheets(for: env) {
        sheets.ask(edit == .reset ? "resetButtons" : "resetIcons", AlertCatalogue.resetButtons(icons: icons, reset: reset, cancel: {}))
      } else {
        env.modals.present(.sensitiveOperation(AlertCatalogue.resetButtons(icons: icons, reset: reset, cancel: {})))
      }
    }
    var rows: [Settings.Row] = []
    if !layout.placesAreStandard {
      rows.append(Settings.Row(title: "Button layout", subtitle: "Changed from Dew's own.",
                               control: .button(title: "Reset buttons", prominent: false, id: "resetButtons") { confirm(.reset, icons: nil) },
                               indent: 20))
    }
    if !layout.icons.isEmpty {
      let count = layout.icons.count
      rows.append(Settings.Row(title: "Command icons", subtitle: "Some commands show your own icon.",
                               control: .button(title: "Reset icons (\(count))", prominent: false, id: "resetIcons") {
                                 confirm(.resetIcons, icons: count)
                               }, indent: 20))
    }
    return rows
  }

  /// Settings › Advanced (`AdvancedPreferencesView`): Performance (unloading pages and after how long, fading their icons, 120 FPS's menu, hardware
  /// video on YouTube), Experimental (the workspace row, protected video in WebKit), and in a build without AI, History
  /// (Hindsight, `HindsightSettings`).
  static func advanced(env: CommandEnvironment, app: AppState, navigate: @escaping (PreferencesCategory) -> Void) -> NSView {
    let ctx = env.context
    let pref = { (key: AppPreference) -> Settings.Control in
      .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(key) }, set: { ctx.setBoolPreference(key, $0) })
    }
    // "Unload after" (`PageUnloadDelay`), under its switch while it's on: how long a page you left stays loaded. Read while
    // the page builds, so a change made elsewhere (`dew settings`, Dew Agent's card) rebuilds it.
    let unloadAfter = { (current: PageUnloadDelay) in
      Settings.Row(title: "Unload after", subtitle: "How long a page you left stays loaded. Shorter saves memory.",
                   control: .picker(id: "Unload after", titles: PageUnloadDelay.allCases.map(\.title),
                                    selected: { PageUnloadDelay.allCases.firstIndex(of: current) ?? 0 },
                                    pick: { ctx.pageUnloadDelay = PageUnloadDelay.allCases[$0] }),
                   indent: 20)
    }
    // Hindsight's group, in a build without AI (whose AI page has it).
    let hindsightState = HindsightSettingsState()
    weak var built: SettingsPage?
    let history = { () -> [Settings.Group] in
      guard PreferencesCategory.hindsightHost == .advanced, let hindsight = env.context.hindsight else { return [] }
      return [HindsightSettings.group(hindsight, app: app, env: env, state: hindsightState) { built }]
    }
    // The outside agents' group, in a build without AI (whose AI page has it): "Let agents control Dew", with Manage
    // opening Connected agents over Settings, and Agent access once an agent has asked.
    let agentsState = AgentsSettingsState()
    let agents = { () -> [Settings.Group] in
      guard PreferencesCategory.agentAccessHost == .advanced else { return [] }
      return [AgentsSettings.group(env: env, app: app, state: agentsState, title: "Outside agents", footer: nil, navigate: navigate)]
    }
    let page = SettingsPage(app: app, id: "advanced") {
      [
        Settings.Group(title: "Performance", footer: nil, rows: [
          Settings.Row(title: "Unload unused pages", subtitle: "Pages you haven't used in a while unload to free up memory.",
                           control: pref(.enableAutomaticPageSuspension)),
        ] + (ctx.boolPreference(.enableAutomaticPageSuspension) ? [unloadAfter(ctx.pageUnloadDelay)] : []) + [
          Settings.Row(title: "Fade icons of unloaded pages", subtitle: "So you can see which pages are loaded.", control: pref(.onlyColorLoadedTabIcons)),
          // Off, Always or When plugged in (`HighRefreshRate`). It switches at once on an engine with
          // Chromium patch 0027; otherwise it asks for a restart.
          Settings.Row(title: "High refresh rate (120 FPS)", subtitle: "On ProMotion displays. When plugged in uses 60 FPS on battery.",
                           control: .picker(id: "High refresh rate (120 FPS)", titles: HighRefreshRate.allCases.map(\.title),
                                            selected: { HighRefreshRate.allCases.firstIndex(of: ctx.highRefreshRate) ?? 0 },
                                            pick: { index in
                                              let mode = HighRefreshRate.allCases[index]
                                              guard mode != ctx.highRefreshRate else { return }
                                              guard !ctx.setHighRefreshRate(mode) else { return }
                                              if let sheets = PreferencesView.sheets(for: env) {
                                                sheets.ask("preferencesChanged", AlertCatalogue.preferencesChangedQuestion(env: env))
                                              } else {
                                                env.modals.present(.modalAlert(AlertCatalogue.preferencesChanged(env: env, laterReturnsTo: .advanced), large: false))
                                              }
                                            })),
          Settings.Row(title: "Hardware video on YouTube",
                           subtitle: YouTubeVideoCodec.hardwareDecodesAV1 ? "This Mac already plays YouTube's AV1 in hardware."
                             : "Uses less battery. Reload YouTube to apply.",
                           control: .toggle(id: nil, disabled: YouTubeVideoCodec.hardwareDecodesAV1, disabledValue: false,
                                            get: { ctx.boolPreference(.preferHardwareVideoOnYouTube) },
                                            set: { ctx.setBoolPreference(.preferHardwareVideoOnYouTube, $0) })),
          Settings.Row(title: "Preload top sites while typing",
                           subtitle: "Starts loading your top match in Lazy Search before you press Return. Off in private browsing.",
                           control: pref(.preloadTopSites)),
        ]),
        Settings.Group(title: "Experimental", footer: nil, rows: (ctx.showsClassicSidebar ? [
          // Only for the accounts with its flag (`DewFlag.classicSidebar`).
          Settings.Row(title: Preferences.classicSidebarTitle(),
                           subtitle: "Keeps the sidebar as it is. Turn it off to try what's new: workspaces in a row under the title, and pinned pages in their own section above Tidy and Clear.",
                           control: pref(.classicSidebar)),
        ] : []) + [
          Settings.Row(title: "Play protected video with WebKit",
                           subtitle: "Streaming sites open in a WebKit page so their protected video plays. If it can't play there, Dew tries Chromium, then offers Safari or Chrome.",
                           control: pref(.playProtectedVideoWithWebKit)),
          // `BrowserLibrary.ownProfileID(of:)`: the page's menu gets a Profile list (`TabRowMenu.profileItems`).
          Settings.Row(title: "Per-page profiles", subtitle: "Set a page's profile from its menu. Other pages use their workspace's.",
                           control: pref(.perPageProfiles)),
        ]),
      ] + agents() + history() + (ctx.showsDeveloperMode ? [
        // Developer mode (`DeveloperMode`): only where its switch shows (a dev build, or an account with the flag).
        Settings.Group(title: "Developer", footer: nil, rows: [
          Settings.Row(title: "Developer mode", subtitle: "Adds a Developer menu and command bar section with tools for testing pages and extensions.",
                           control: pref(.developerMode)),
        ]),
      ] : [])
    }
    built = page
    // Opened for the switch (`settingsScrollTarget`): the page opens at Developer.
    if env.settingsScrollTarget == "settings.developer-mode" {
      page.opensScrolledTo = ("Developer", { env.settingsScrollTarget = nil })
    }
    return page
  }

  /// Settings › Pages & Links (`PagesAndLinksPreferencesView`): links from other apps (where they preview and go), hover
  /// and peek, and pages.
  static func pagesAndLinks(env: CommandEnvironment, app: AppState, navigate: @escaping (PreferencesCategory) -> Void) -> NSView {
    let ctx = env.context
    let editor = app.commandSystem?.sitePreferences.map { SitePreferenceEditor(host: nil, store: $0.store, engine: $0.engine) }
    let pref = { (key: AppPreference) -> Settings.Control in
      .toggle(id: nil, disabled: false, disabledValue: false, get: { ctx.boolPreference(key) }, set: { ctx.setBoolPreference(key, $0) })
    }
    // The new waypoint being typed, kept by the tab while its sheet closes and opens again.
    let ruleState = LinkRulesState()
    // Kept across the page's builds (`customIsLive`): a switch flipped elsewhere refreshes the rows in place, so it slides.
    let appsRow = KeptSettingsRow()
    weak var page: SettingsPage?
    let built = SettingsPage(app: app, id: "pagesAndLinks") {
      let status = ctx.defaultBrowserStatus
      let routes = status.routesLinksToDew
      let modes = LinkPreviewMode.allCases
      var links: [Settings.Row] = []
      if !status.isDew {
        links.append(Settings.Row(title: "Dew isn't your default browser",
                                      subtitle: status.routesLinksToDew ? "Your link router sends links here, so these settings apply. Set it in General."
                                        : "Links from other apps skip these settings. Set it in General.",
                                      control: .link(value: nil, id: "externalLinks.setDefault") { navigate(.general) }))
      }
      // Read here so a pick in Waypoints' footer (the same setting) shows on this row when the sheet closes.
      _ = ctx.linkPreviewMode
      var preview = Settings.Row(title: LinkPreviewMode.settingTitle, subtitle: LinkPreviewMode.settingSubtitle,
                                     control: .picker(id: "Preview links in the mini-window first", titles: modes.map(\.title),
                                                      selected: { modes.firstIndex(of: ctx.linkPreviewMode) ?? 0 }, pick: { ctx.linkPreviewMode = modes[$0] }),
                                     unavailable: !routes)
      // Help's and agents' anchor on the picker (`.uiAnchor("settings.link-preview")`): the `link-preview` setting.
      preview.controlFrameID = "settings.link-preview"
      links.append(preview)
      // Waypoints (`LinkRulesRow`): the count and the button that opens the rules in a sheet
      // over Settings. The row isn't greyed while Dew doesn't get the links, so its rules can still be seen, greyed.
      _ = ctx.archivedWorkspaces.count   // the count's paused part follows archiving
      var waypoints = Settings.Row(title: LinkRulesCopy.title, subtitle: LinkRulesCopy.subtitle,
                                       control: .button(title: "Set waypoints", prominent: false, id: "linkRules.manage") {
                                         guard let sheets = PreferencesView.sheets(for: env) else { return }
                                         sheets.present(sheet: Waypoints.sheet(app: app, env: env, editor: editor, state: ruleState, routes: routes) {
                                           sheets.closeSheet()
                                           navigate(.general)
                                         })
                                       })
      waypoints.buttonValue = LinkRulesCopy.summary(ctx)
      waypoints.buttonValueID = "preferences.linkRules.summary"
      // Help's and agents' anchor on the button (`.uiAnchor("preferences.waypoints")`, dew point --ui).
      waypoints.controlFrameID = "preferences.waypoints"
      links.append(waypoints)
      let apps = appsRow.show(ctx.appsOpenedWithoutAsking) {
        AppsOpenedWithoutAskingView(context: ctx) { page?.reload() }
      } height: { $0.height(width: $1) }
      links.append(Settings.Row(title: "Apps that open without asking", custom: { width in (apps, apps.height(width: width)) },
                                    customIsLive: true))
      var groups = [
        Settings.Group(title: "Links from other apps", footer: nil, rows: links),
        Settings.Group(title: "Hover and peek", footer: nil, rows: [
          Settings.Row(title: "Show a link's address on hover", subtitle: "The address shows at the bottom of the page.",
                           control: .toggle(id: "Preview URL", disabled: false, disabledValue: false, get: { ctx.boolPreference(.showLinksOnHover) },
                                            set: { ctx.setBoolPreference(.showLinksOnHover, $0) })),
          Settings.Row(title: "Peek links from favorites", subtitle: "Links to other sites show over the favorite. ⌘-click opens them as a page.",
                           control: pref(.peekFavoriteLinks)),
          Settings.Row(title: "Peek links from pinned pages", subtitle: "Links to other sites show over the pinned page. ⌘-click opens them as a page.",
                           control: pref(.peekPinnedPageLinks)),
        ]),
        // On localhost pages, which folder serves them.
        Settings.Group(title: "Pages from this Mac", footer: nil, rows: [
          Settings.Row(title: "Show the project behind local pages",
                           subtitle: "On localhost pages, Dew reads which folder serves them. Nothing leaves your Mac.",
                           control: pref(.localProjects)),
          Settings.Row(title: "Keep dev servers running when Dew quits",
                           subtitle: "Servers Dew starts stop when Dew quits, unless this is on.",
                           control: pref(.localProjectsKeepServers)),
        ]),
      ]
      // Only with Classic sidebar on: off, the Locked section keeps locked pages on top (`PinnedSection`).
      guard ctx.boolPreference(.classicSidebar) else { return groups }
      groups.append(
        Settings.Group(title: "Pages", footer: nil, rows: [
          Settings.Row(title: "Keep pinned pages on top", subtitle: "Pinned pages stay at the top of their workspace.",
                           control: .toggle(id: "Auto-order locked pages", disabled: false, disabledValue: false,
                                            get: { ctx.boolPreference(.orderedPinnedTabList) }, set: { on in
                                              if on {
                                                // Over Settings, which stays open on this tab (it closed for good when the alert
                                                // replaced it).
                                                let alert = AlertCatalogue.pinnedAtTheTop(context: ctx)
                                                if let sheets = PreferencesView.sheets(for: env) {
                                                  sheets.ask("lockedAtTheTop", alert) { page?.reload() }
                                                } else {
                                                  env.modals.present(.sensitiveOperation(alert))
                                                }
                                              } else {
                                                ctx.setBoolPreference(.orderedPinnedTabList, false)
                                              }
                                            })),
        ]))
      return groups
    }
    page = built
    return built
  }



}

/// What Pages & Links' "Always open in" reads as it's made (`LinkRulesView`): its rules, the workspaces they can name,
/// the archived ones (a paused rule), the current one (the add row's pick). Of a workspace only what the rows show (its
/// name with its icon, and whether it's Dew's own or incognito): a page loading, opening or being visited changes
/// its summary's count and time, and the list made again for that took the keys from the field being typed in.
struct LinkRulesKey: Equatable {
  struct Place: Equatable {
    var id: UUID
    var title: String
    var isSpecial: Bool
    var isPrivate: Bool

    init(_ workspace: WorkspaceSummary) {
      id = workspace.id
      title = IconText.titleWithIcon(workspace)
      isSpecial = workspace.isSpecial
      isPrivate = workspace.isPrivate
    }
  }

  var workspaces: [Place]
  var archived: [Place]
  var rules: [LinkRule]
  var current: UUID?
}

/// A hand-made Settings row kept across its page's builds (`Settings.Row.customIsLive`): it holds the row's view and
/// makes it again only when `key` (what that view reads as it's made) changed. So a switch flipped elsewhere on the
/// page refreshes the rows in place and slides, and the row itself still follows what it shows.
@MainActor
final class KeptSettingsRow: NSView {
  private var content: NSView?
  private var sameKey: (Any) -> Bool = { _ in false }
  private var measure: (CGFloat) -> CGFloat = { _ in 0 }

  /// The row with its view for `key`: the one it holds while `key` is the same, else a new one from `make`. A field of
  /// the old view that had the keys hands them to the new view's field of the same id (`resumeID`), with what was typed
  /// in it and where the caret was. When the new view has that field, the old one goes without ending its editing to
  /// its delegate: a field that saves when its editing ends (an Air Traffic rule's) doesn't save half-typed words.
  func show<Key: Equatable, Content: NSView>(_ key: Key, make: () -> Content,
                                             height: @escaping (Content, CGFloat) -> CGFloat) -> KeptSettingsRow {
    if content == nil || !sameKey(key) {
      sameKey = { ($0 as? Key) == key }
      let typing = content.flatMap(Self.typing(in:))
      let made = make()
      if let typing, Self.field(typing.id, in: made) != nil { typing.field.delegate = nil }
      content?.removeFromSuperview()
      addSubview(made)
      content = made
      measure = { [weak made] width in made.map { height($0, width) } ?? 0 }
      needsLayout = true
      if let typing { Self.resume(typing, in: made) }
    }
    return self
  }

  /// What a field is found again by in the new view: its `identifier` when it has one (a field whose accessibility id
  /// carries what it shows, as an Air Traffic rule's carries its text, sets one that stays), else its accessibility id.
  static func resumeID(_ field: NSTextField) -> String {
    if let id = field.identifier?.rawValue, !id.isEmpty { return id }
    return field.accessibilityIdentifier()
  }

  /// Runs `rebuild` (a page's groups made again around its kept rows) and gives the keys back to the field in `view`
  /// that had them, so a focused field keeps them through its page's update. A kept row moved into a new group's row
  /// leaves the window for a moment, and that ends its field's editing: it ends without the field's delegate (nothing
  /// half-typed saved, nothing it does on an end), then the keys come back to the field of the same id (`resumeID`, the
  /// same field or a new one) with its words and caret. A field still editing afterwards is left as is.
  static func keepingKeys(in view: NSView, _ rebuild: () -> Void) {
    guard let typing = typing(in: view) else { return rebuild() }
    let delegate = typing.field.delegate
    typing.field.delegate = nil
    rebuild()
    // A field that went with its view keeps the nil `show` gave it.
    if typing.field.window != nil, typing.field.delegate == nil { typing.field.delegate = delegate }
    guard let window = view.window else { return }
    if typing.field.window === window, let editor = typing.field.currentEditor(), window.firstResponder === editor { return }
    resume(typing, in: view)
  }

  private typealias Typing = (id: String, field: NSTextField, text: String, selection: NSRange)

  /// A field in `view` with the keys: its id (`resumeID`), the field, its words and the selection in it.
  private static func typing(in view: NSView) -> Typing? {
    guard let editor = view.window?.firstResponder as? NSTextView, editor.isFieldEditor,
          let field = editor.delegate as? NSTextField, field.isDescendant(of: view) else { return nil }
    let id = resumeID(field)
    guard !id.isEmpty else { return nil }
    return (id, field, field.stringValue, editor.selectedRange())
  }

  /// The keys back in the field of `view` with that id (none: they stay where they went).
  private static func resume(_ typing: Typing, in view: NSView) {
    guard let window = view.window, let field = field(typing.id, in: view) else { return }
    if field.stringValue != typing.text { field.stringValue = typing.text }
    if window.firstResponder !== field.currentEditor() { window.makeFirstResponder(field) }
    guard let editor = field.currentEditor() else { return }
    let length = (field.stringValue as NSString).length
    let start = min(typing.selection.location, length)
    editor.selectedRange = NSRange(location: start, length: min(typing.selection.length, length - start))
  }

  private static func field(_ id: String, in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField, field.isEditable, resumeID(field) == id { return field }
    for sub in view.subviews { if let found = field(id, in: sub) { return found } }
    return nil
  }

  func height(width: CGFloat) -> CGFloat { measure(width) }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    content?.frame = bounds
  }
}

extension NSView {
  /// Runs `body` on the view and hands it back (a builder's side effect).
  @discardableResult
  func with(_ body: (Self) -> Void) -> Self {
    body(self)
    return self
  }
}
