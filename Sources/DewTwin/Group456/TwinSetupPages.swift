import AppKit
import DewCore

// The setup after sign-in in the card (Onboarding/SetupPages.swift and OnboardingSystem+SwiftUI.swift, in AppKit and Core
// Animation): the step's column on the left, the app on the right (the member card on the last
// step). The app stays put from step to step and changes with what each one sets; the column fades from one step to the
// next. `OnboardingSystem` (shared) holds where it is and drives what each page sets.

// MARK: - OnboardingSystem's twin side

extension OnboardingSystem {
  /// The setup in the card (OnboardingSystem+SwiftUI.swift's `view(cornerRadius:)`).
  func twinView(app: AppState, cornerRadius: CGFloat) -> TwinSetupView {
    TwinSetupView(app: app, system: self, cornerRadius: cornerRadius)
  }

  /// Magic's tint in the preview (`magicTint`): a violet (the new page's gradient leaves the brand accent as it is).
  var twinMagicTint: SetupPreviewColor { SetupPreviewColor(TwinSetupLookThumbnail.defaultMagicTint) }

  /// The app on the right, as the page shows it (`previewSpec`): the example profile until an import landed or the user
  /// started fresh, then their own library; what the page sets marked on it.
  var twinPreviewSpec: SetupPreviewSpec {
    let usesLibrary = startedFresh || importLanded || importSummary != nil
    let library = app.map { SetupPreviewSpec.library($0.library) } ?? .example
    var spec = usesLibrary ? library : .example
    switch model.page {
    case .importData:
      switch model.importStage {
      case .pick:
        break
      case .what, .importing:
        let targets = Set(importRows.filter(isOn).compactMap(\.target))
        spec.highlights = spec.highlights(for: targets)
        spec.badges = true
      case .done:
        // The same rings and badges, turned green.
        let landed = importRows.filter { importSummary?.succeeded.isDisjoint(with: $0.types) == false }
        spec.highlights = spec.highlights(for: Set(landed.compactMap(\.target)))
        spec.badges = true
        spec.checkBadges = true
      }
    case .apps:
      // The applets there before setup, then the picks as they'll land.
      if let app { spec = SetupPreviewSpec.library(app.library, excludingApplets: Set(addedApplets.values)) }
      let picks = pickedApps.compactMap { id in Self.appChoices.first { $0.id == id } }
      spec = spec.withApplets(adding: picks.map { .asset($0.icon) })
      spec.dashedEmpty = true
      // The page quieter, so the applets read first.
      spec.pageVeil = 0.2
      // Zoomed in on the applets, no ring round them (2026-11-18): the frame stays, the sidebar's top fills it.
      spec.focus = SetupPreviewSpec.appletsFocus
    case .browsing:
      // The made-up article with its spam ad, which the ad blocker pops.
      spec = spec.showingArticle(title: PreviewAdPage.pageTitle, icon: .asset("crumb"))
      spec.adBlocked = adBlockerOn
      // New Page's key in the shortcut mode picked.
      spec.newPageKeys = SetupShortcutExample.keys(settings.shortcutMappingMode)
    case .appIcon:
      // The Dock under the window, the icon picked in it.
      spec.overlay = .dock(icon: appIcon.rawValue)
    case .look, .basics, .ai, .defaultBrowser, .welcome:
      break
    }
    if model.page != .importData, colorScheme == .magic { spec.frameTint = twinMagicTint.opacity(0.15) }
    if model.page != .importData, colorScheme == .custom {
      let theme = customTheme
      spec.customTheme = theme
      // The lit workspace in the theme's accent (none when its main colour is near grey: the example's rose stays).
      if let light = theme.accent(dark: false), let dark = theme.accent(dark: true) {
        spec.accent = SetupPreviewColor(red: light.r, green: light.g, blue: light.b, opacity: light.a).opacity(0.45)
        spec.accentDark = SetupPreviewColor(red: dark.r, green: dark.g, blue: dark.b, opacity: dark.a).opacity(0.45)
      }
    }
    if model.page == .basics {
      spec.overlay = .lazySearch(twinLazySearchLook)
    }
    // macOS's prompt, until Dew is the default (then there's nothing to confirm). While the real one is up, not the
    // picture (two prompts at once, the picture's looking like the one to click): the preview waits for it instead.
    if model.page == .defaultBrowser, !dewIsDefault {
      spec.overlay = askingForDefault ? .macOSAsking : .defaultBrowserAlert(current: defaultBrowserName ?? "Safari")
    }
    return spec
  }

  private var twinLazySearchLook: SetupPreviewSpec.LazySearch {
    let search = settings.preferredSearchEngine
    return SetupPreviewSpec.LazySearch(search: search.displayTitle, searchIcon: Self.twinIcon(for: search), ai: aiOn)
  }

  /// A search engine's icon (`icon(for:)`): bundled for the usual ones, else its site's.
  static func twinIcon(for engine: SearchEngine) -> SetupPreviewSpec.Icon {
    switch engine {
    case .google: return .asset("google")
    case .perplexity: return .asset("perplexity")
    case .chatGPT: return .asset("chatgpt")
    case .duckDuckGo: return .asset("duckduckgo")
    case .bing: return .asset("bing")
    default: return .site(page: URL(string: engine.searchURLTemplate), favicon: nil)
    }
  }
}

// MARK: - The setup view

/// The setup in the card (SetupPages.swift's `SetupView`, in AppKit): `TwinSetupCard` with the step's column on the left
/// and, on the right, the app (`TwinSetupAppPreview`, the spec `OnboardingSystem.twinPreviewSpec` gives) or, on the last
/// step, the member card. A new column (the page, and on the import page its stage) comes in from 12 pt to the side it
/// goes (ease-out 0.25 s after 0.08 s) while the old one fades out (ease-in 0.12 s); the app changes with the step under
/// ease-in-out 0.3 s; the member card comes in from 96 % (ease-in-out 0.35 s) as the app fades. `pageDidAppear` runs on
/// every page, the first included.
@MainActor
final class TwinSetupView: NSView {
  private let app: AppState
  let system: OnboardingSystem
  /// The window's corners (`WindowCorners`): the card is the window.
  var cornerRadius: CGFloat { didSet { card.cornerRadius = cornerRadius } }
  private let card: TwinSetupCard
  private var column: NSView?
  private var columnKey = ""
  private var page: OnboardingPage
  private var showsWelcome = false
  private var preview: TwinSetupAppPreview?
  private var member: NSView?
  private var memberCard: TwinMemberCardView?
  private var shownSpec: SetupPreviewSpec?
  private var pageTag: NSView?
  private var observation: TwinObservation?

  private var model: OnboardingModel { system.model }

  init(app: AppState, system: OnboardingSystem, cornerRadius: CGFloat) {
    self.app = app
    self.system = system
    self.cornerRadius = cornerRadius
    card = TwinSetupCard(app: app, cornerRadius: cornerRadius)
    page = system.model.page
    super.init(frame: CGRect(origin: .zero, size: TwinSetupMetrics.cardSize))
    wantsLayer = true
    addSubview(card)
    E2EViewFramesTwin.tag(self, "setup.card")
    // The card at the setup's size before the first column and the app go in its slots (they take the slots' bounds):
    // unlaid, the slots were 0 × 0 and the column laid itself out in no room, its parts shifted up by half the content
    // (Start fresh ~90 pt from the top). A setup opened again in the card window is placed at this same size, so
    // nothing laid it out again until some later pass: a click read from that frame went to the header's place (account/
    // setup "opened again mid-setup": Pick your apps never came; earlier "Start fresh again in sight — nil").
    card.frame = bounds
    card.needsLayout = true
    card.layoutSubtreeIfNeeded()
    needsLayout = true
    showColumn(key: currentColumnKey, animated: false)
    showRight(welcome: page == .welcome, animated: false)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.currentColumnKey
      _ = self.model.isBack
      if self.model.page == .welcome {
        _ = self.system.memberName
        _ = self.system.memberSince
        _ = self.system.memberLook.mascot
        _ = self.system.memberCardTiltForSnapshots
      } else {
        _ = self.system.twinPreviewSpec
      }
    }, changed: { [weak self] motion in self?.update(motion) })
    // `.onChange(of: model.page, initial: true)`.
    system.pageDidAppear()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func removeFromSuperview() {
    observation?.cancel()
    super.removeFromSuperview()
  }

  /// The column shown: the page, and on the import page its stage.
  private var currentColumnKey: String {
    if model.page == .look, system.editingCustomTheme { return "look.custom" }
    return model.page == .importData ? "import.\(model.importStage == .pick ? "pick" : "what")" : model.page.rawValue
  }

  private func update(_ motion: Animation?) {
    let key = currentColumnKey
    let keyChanged = key != columnKey
    let welcome = model.page == .welcome
    let welcomeChanged = welcome != showsWelcome
    if keyChanged { showColumn(key: key, animated: true) }
    if welcomeChanged {
      showRight(welcome: welcome, animated: true)
    } else if welcome {
      memberCard?.update(.init(name: system.memberName, memberSince: system.memberSince, mascot: system.memberLook.mascot))
      if memberCard?.fixedTilt != system.memberCardTiltForSnapshots { memberCard?.fixedTilt = system.memberCardTiltForSnapshots }
    } else {
      let spec = system.twinPreviewSpec
      if spec != shownSpec {
        shownSpec = spec
        // `.animationWrapper(.easeInOut(duration: 0.3), value: columnKey)`: the app changes with the step on its curve.
        TwinMotion.with(keyChanged ? AnimationPolicy.app(.easeInOut(duration: 0.3)) : motion) {
          if let preview = self.preview { preview.spec = spec }
        }
      }
    }
    if model.page != page {
      page = model.page
      system.pageDidAppear()
    }
  }

  // MARK: The column

  private func showColumn(key: String, animated: Bool) {
    let old = column
    let new = makeColumn()
    columnKey = key
    column = new
    card.columnSlot.addSubview(new)
    new.frame = card.columnSlot.bounds
    new.layoutSubtreeIfNeeded()
    if let old {
      if let leaving = old as? TwinSetupLeavable { leaving.isLeaving = true }
      // The transition's own animations (`.opacity.animation(.easeIn(duration: 0.12))` out, `.opacity.combined(with:
      // .offset(x: ±12)).animation(.easeOut(duration: 0.25).delay(0.08))` in): not the policy's (`animationWrapper`
      // only takes the transaction's animation away), so the column fades with animations off too, as today's. At the
      // app's length (`Motion`), the in's 0.08 s delay too, as today's `Motion.scaled(…)`.
      TwinSetupTransition.remove(old, animation: animated ? Motion.scaled(Animation.easeIn(duration: 0.12)) : nil, gated: false)
    }
    if animated {
      TwinSetupTransition.insert(new, animation: Motion.scaled(Animation.easeOut(duration: 0.25).delay(0.08)), dx: model.isBack ? -12 : 12, gated: false)
    }
    // A probe naming the column shown (`setup.page.<key>`), over the card, never hit.
    pageTag?.removeFromSuperview()
    let tag = TwinSetupDecor()
    addSubview(tag)
    tag.frame = bounds
    E2EViewFramesTwin.tag(tag, "setup.page.\(key)")
    pageTag = tag
  }

  private func makeColumn() -> NSView {
    switch model.page {
    case .importData:
      return model.importStage == .pick ? TwinImportPickColumn(app: app, system: system) : TwinImportWhatColumn(app: app, system: system)
    case .apps: return TwinPickAppsColumn(app: app, system: system)
    case .look:
      // Personal picked: the theme picker in the column (`PersonalLookColumn`).
      if system.editingCustomTheme { return TwinPersonalLookColumn(app: app, system: system) }
      return TwinLookColumn(app: app, system: system)
    case .appIcon: return TwinAppIconColumn(app: app, system: system)
    case .basics: return TwinSearchColumn(app: app, system: system)
    case .browsing: return TwinBrowsingColumn(app: app, system: system)
    // The AI step's column is its own port (pending, with the setup screens' port): nothing drawn yet.
    case .ai: return NSView()
    case .defaultBrowser: return TwinDefaultBrowserColumn(app: app, system: system)
    case .welcome: return TwinWelcomeColumn(app: app, system: system)
    }
  }

  // MARK: The right side

  private func showRight(welcome: Bool, animated: Bool) {
    showsWelcome = welcome
    // `.animationWrapper(.easeInOut(duration: 0.35), value: model.page == .welcome)`.
    let animation = animated ? AnimationPolicy.app(.easeInOut(duration: 0.35)) : nil
    let slot = card.rightSlot
    if welcome {
      // `MemberCard`: it fills the right side and tilts toward the pointer anywhere over it.
      let cardView = TwinMemberCardView(content: .init(name: system.memberName, memberSince: system.memberSince, mascot: system.memberLook.mascot),
                                        idPrefix: "setup")
      cardView.followsPointer = system.memberCardFollowsPointer
      cardView.fixedTilt = system.memberCardTiltForSnapshots
      slot.addSubview(cardView)
      cardView.frame = slot.bounds
      cardView.autoresizingMask = [.width, .height]
      cardView.layoutSubtreeIfNeeded()
      TwinSetupTransition.insert(cardView, animation: animation, scale: 0.96)
      member = cardView
      memberCard = cardView
      if let preview { TwinSetupTransition.remove(preview, animation: animation) }
      preview = nil
      shownSpec = nil
    } else {
      let spec = system.twinPreviewSpec
      let picture = TwinSetupAppPreview(app: app, spec: spec)
      shownSpec = spec
      slot.addSubview(picture)
      picture.frame = slot.bounds
      E2EViewFramesTwin.tag(picture, "setup.preview")
      TwinSetupTransition.insert(picture, animation: animation)
      preview = picture
      if let member { TwinSetupTransition.remove(member, animation: animation, scale: 0.96) }
      member = nil
      memberCard = nil
    }
  }

  override func layout() {
    super.layout()
    card.frame = bounds
    pageTag?.frame = bounds
  }
}

// MARK: - A step's column

/// A step's column with its header, following the setup's state (the header's step, count and chevron, and what the
/// step's own column reads): `readState` reads it, `refresh` shows it (under the change's animation).
@MainActor
class TwinSetupPageColumn: TwinSetupColumn {
  let app: AppState
  let system: OnboardingSystem
  private var observation: TwinObservation?

  init(app: AppState, system: OnboardingSystem, title: String, subtitle: String, primary: TwinSetupPrimaryButton,
       secondary: TwinSetupSecondaryButton? = nil) {
    self.app = app
    self.system = system
    let model = system.model
    // Not while macOS asks about the default browser: its prompt would stay up over the pages after.
    let header = TwinSetupStepHeader(step: model.step, count: model.stepCount, canGoBack: model.canGoBack && !system.askingForDefault,
                                     showsBack: model.showsBack) {
      [weak system] in system?.goBack()
    }
    super.init(header: header, title: title, subtitle: subtitle, primary: primary, secondary: secondary, content: NSView())
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Shows the state and starts following it (the last thing a column's init does).
  func start() {
    refresh(animation: nil)
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] motion in self?.refresh(animation: motion) })
  }

  func readState() {
    let model = system.model
    _ = model.step
    _ = model.stepCount
    _ = model.canGoBack
    _ = model.showsBack
    _ = system.askingForDefault
  }

  func refresh(animation: Animation?) {
    let model = system.model
    header.update(step: model.step, count: model.stepCount, canGoBack: model.canGoBack && !system.askingForDefault, showsBack: model.showsBack,
                  animation: animation)
  }

  override func removeFromSuperview() {
    observation?.cancel()
    super.removeFromSuperview()
  }
}

// MARK: - Import: pick a browser

/// Bring it all over (SetupPages.swift's `ImportPickColumn`): the browsers on this Mac as rows to pick (their icon at
/// 32 pt, what each has, a radio; dimmed to 60 % with nothing to bring); with more than four, three and a "More browsers"
/// row (the next three icons fanned, their names) that opens them all in a scrolling list (four rows high) on ease-in-out
/// 0.25 s. Continue with the one picked, or Start fresh.
@MainActor
private final class TwinImportPickColumn: TwinSetupPageColumn {
  /// Rows shown before "More browsers".
  private static let shownBeforeMore = 3
  private var contentKey: String?

  init(app: AppState, system: OnboardingSystem) {
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      if system.selectedBrowser == nil { system.startFresh() } else { Task { await system.showWhatComesOver() } }
    }
    let secondary = TwinSetupSecondaryButton(title: "Start fresh", id: "setup.startFresh") { [weak system] in system?.startFresh() }
    super.init(app: app, system: system, title: "Bring it all over", subtitle: "Tabs, passwords and history, as you had them.",
               primary: primary, secondary: secondary)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func readState() {
    super.readState()
    _ = system.selectedBrowser
    _ = key()
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    let picked = system.selectedBrowser
    primary.update(title: picked.map { "Continue with \($0.displayName)" } ?? "Continue", progress: nil, animation: animation)
    let key = key()
    guard key != contentKey else {
      // Only the pick changed: today's list keeps its rows (and its scroll offset), only the radios and rings change.
      updateSelection()
      return
    }
    let first = contentKey == nil
    contentKey = key
    rows = [:]
    setContent(makeContent(), animation: first ? nil : animation)
  }

  /// Each browser's row, to change its pick in place.
  private var rows: [ImportBrowser: (button: TwinSetupHostButton, row: TwinSetupChoiceRow, radio: TwinSetupRadio)] = [:]

  private func updateSelection() {
    let picked = system.selectedBrowser
    for (browser, parts) in rows {
      let selected = browser == picked
      parts.row.selected = selected
      parts.radio.on = selected
      parts.button.setAccessibilitySelected(selected)
    }
  }

  private func icon(_ browser: ImportBrowser) -> NSImage? {
    system.importer?.iconImage(for: browser)
  }

  /// What the list shows: the browsers, whether all show, and the icons loaded.
  private func key() -> String {
    // Not the pick: that changes the rows in place (`updateSelection`).
    var parts = ["\(system.showsAllSources)"]
    for source in system.sources {
      let image = icon(source.browser).map { "\(ObjectIdentifier($0).hashValue)" } ?? "-"
      parts.append("\(source.browser.rawValue)|\(source.hasData)|\(SetupImport.detail(source))|\(image)")
    }
    return parts.joined(separator: ";")
  }

  private func makeContent() -> NSView {
    let sources = system.sources
    if sources.isEmpty {
      return TwinTextRow("No other browser on this Mac has anything to bring. Start fresh, and pick your apps next.",
                         font: .systemFont(ofSize: 12.5), color: .secondaryLabelColor)
    }
    if system.showsAllSources || sources.count <= Self.shownBeforeMore + 1 {
      return TwinSetupSourceList(rows: sources.map { row($0) as TwinListRow })
    }
    let stack = TwinVStack()
    for (k, source) in sources.prefix(Self.shownBeforeMore).enumerated() { stack.add(row(source), spacing: k == 0 ? 0 : 10) }
    stack.add(moreRow(Array(sources.dropFirst(Self.shownBeforeMore))), spacing: 10)
    return stack
  }

  private func row(_ source: ImportBrowserOption) -> TwinSetupHostButton {
    let selected = system.selectedBrowser == source.browser
    let detail = SetupImport.detail(source)
    let radio = TwinSetupRadio(on: selected)
    let content = TwinSetupChoiceRow(selected: selected, title: source.browser.displayName, detail: detail,
                                     leading: TwinSetupAppIcon(image: icon(source.browser), size: 32, fallback: source.browser.iconFallback),
                                     trailing: radio)
    content.alphaValue = source.hasData ? 1 : 0.6
    let browser = source.browser
    let button = TwinSetupHostButton(press: .signIn, child: content) { [weak system] in system?.chooseSource(browser) }
    button.setAccessibilityLabel("\(source.browser.displayName), \(detail)")
    // VoiceOver says which browser is picked (the radio only shows it).
    button.setAccessibilitySelected(selected)
    E2EViewFramesTwin.tag(button, "setup.source.\(source.browser.rawValue)")
    rows[browser] = (button, content, radio)
    return button
  }

  /// "Zen, Brave, Firefox, Dia and 4 more": as many names as fit the row's line.
  static func moreCaption(_ names: [String]) -> String {
    for shown in stride(from: min(4, names.count), through: 1, by: -1) {
      let rest = names.count - shown
      let caption = names.prefix(shown).joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
      if caption.count <= 34 { return caption }
    }
    return "\(names.count) more"
  }

  private func moreRow(_ rest: [ImportBrowserOption]) -> TwinSetupHostButton {
    let names = Self.moreCaption(rest.map(\.browser.displayName))
    // The first three, in the caption's order.
    let content = TwinSetupChoiceRow(title: "More browsers", detail: names,
                                     leading: TwinSetupIconCluster(images: rest.prefix(3).map { icon($0.browser) }),
                                     trailing: TwinSetupSymbol("chevron.right", pointSize: 11, weight: .semibold, color: .secondaryLabelColor,
                                                               frameWidth: 18))
    let button = TwinSetupHostButton(press: .signIn, child: content) { [weak system] in
      guard let system else { return }
      withAppAnimation(.easeInOut(duration: 0.25)) { system.showsAllSources = true }
    }
    button.setAccessibilityLabel("More browsers, \(names)")
    E2EViewFramesTwin.tag(button, "setup.moreSources")
    return button
  }
}

/// Every browser in a scrolling list, at most four rows high (`ScrollView` with `.frame(maxHeight: 4 × 56 + 3 × 10 + 2)`),
/// the rows 10 apart and 1 pt in, the scroller as the system shows it.
@MainActor
private final class TwinSetupSourceList: NSScrollView, TwinSetupFlexible {
  private let stack = TwinVStack()

  init(rows: [TwinListRow]) {
    super.init(frame: .zero)
    drawsBackground = false
    hasVerticalScroller = true
    hasHorizontalScroller = false
    autohidesScrollers = true
    borderType = .noBorder
    stack.inset = NSEdgeInsets(top: 1, left: 1, bottom: 1, right: 1)
    for (k, row) in rows.enumerated() { stack.add(row, spacing: k == 0 ? 0 : 10) }
    documentView = stack
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func heightRange(width: CGFloat) -> ClosedRange<CGFloat> { 0...(4 * 56 + 3 * 10 + 2) }

  override func layout() {
    super.layout()
    let w = contentSize.width
    stack.frame = CGRect(x: 0, y: 0, width: w, height: stack.height(width: w))
  }
}

/// App icons by URL, read once (SetupPages.swift's `SetupIconCache`; Launch Services is slow enough to feel in a list).
@MainActor
enum TwinSetupIconCache {
  private static var images: [URL: NSImage] = [:]

  static func image(at url: URL?) -> NSImage? {
    guard let url else { return nil }
    if let image = images[url] { return image }
    let image = NSWorkspace.shared.icon(forFile: url.path)
    images[url] = image
    return image
  }
}

// MARK: - Import: what comes over, bringing it over, all moved in

/// What comes over, then All moved in (SetupPages.swift's `ImportWhatColumn`): the browser's kinds as ticked rows (25 pt,
/// 10 pt in, a hairline between them 37 pt in) in a well, each with its badge (where it lands in the picture) or a plain
/// symbol, its name (and Dew's word for it), its count and a tick; while the import runs, a spinner on the kind being read
/// and a green check on the ones read, the main action filling with the progress; done, what landed lit and green, the
/// rest dimmed. Under the list, one callout: the heads-up for the first prompt, the wait for a switch in System Settings,
/// what went wrong and what to do (never silent), or that the browser kept everything. Above the kinds, a browser with
/// two or more profiles lists each (ticked unless left out), until it's done.
@MainActor
private final class TwinImportWhatColumn: TwinSetupPageColumn {
  fileprivate struct RowState: Equatable {
    var id: String
    var symbol: String
    var badge: Bool
    var done: Bool
    var title: String
    var landsAs: String?
    var trailingText: String?
    var trailingMono: Bool
    var control: TwinSetupImportItem.Control?
    var lit: Bool
    var on: Bool
  }

  private struct ActionSpec: Equatable {
    var title: String
    var id: String
    var permission: ImportPermission?
    var kind = TwinSetupCalloutAction.Kind.link
  }

  private struct Callout: Equatable {
    var icon: String
    var title: String
    var detail: String
    var done = false
    var actions: [ActionSpec] = []
    var e2e: String?
  }

  fileprivate struct ProfileState: Equatable {
    var id: String
    var name: String
    var on: Bool
    /// Where it lands while it's on: "Personal", a Dew profile's name, or "Its own profile".
    var destination: String?
  }

  private struct ContentState: Equatable {
    var scanning: Bool
    var profiles: [ProfileState]
    var rows: [RowState]
    var callout: Callout?
    var hits: Bool
  }

  private var shown: ContentState?
  /// The profiles' list shown (its scroll stays where it was when the content is made again: a `ScrollView` keeps it).
  private weak var profilesView: TwinSetupImportProfiles?

  init(app: AppState, system: OnboardingSystem) {
    super.init(app: app, system: system, title: "What comes over", subtitle: "", primary: TwinSetupPrimaryButton(title: "Bring it over") {})
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var flow: ImportFlow? { system.importFlow }
  private var stage: OnboardingImportStage { system.model.importStage }
  private var done: Bool { stage == .done }
  private var sourceName: String { system.selectedSourceName }

  override func readState() {
    super.readState()
    _ = contentState()
    _ = primaryState()
    _ = sourceName
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    titleView.update(title: done ? "All moved in" : "What comes over",
                     subtitle: done ? "Right where you had it." : "Untick anything you’d rather leave in \(sourceName).")
    let p = primaryState()
    primary.update(title: p.title, progress: p.progress, action: p.action, animation: animation)
    let state = contentState()
    guard state != shown else { return }
    let first = shown == nil
    shown = state
    setContent(makeContent(state), animation: first ? nil : animation)
  }

  private func primaryState() -> (title: String, progress: Double?, action: () -> Void) {
    switch stage {
    case .done:
      return ("Continue", nil, { [weak system = self.system] in system?.leaveImport() })
    case .importing:
      let progress = flow?.progress
      let title = progress?.phase == .saving ? "Putting it in place…" : progress?.phase == .waitingForKeychain ? "Waiting for your password…"
        : progress == nil ? "Checking with your Mac…" : "Bringing it over…"
      return (title, progress?.fraction ?? 0, {})
    case .pick, .what:
      if flow?.nothingSelected ?? true {
        return ("Continue without it", nil, { [weak system = self.system] in system?.startFresh() })
      }
      return ("Bring it over", nil, { [weak system = self.system] in system?.bringItOver() })
    }
  }

  private func contentState() -> ContentState {
    let rows = system.importRows
    let summary = system.importSummary
    let states = rows.map { row -> RowState in
      let on = system.isOn(row)
      let landed = summary?.succeeded.isDisjoint(with: row.types) == false
      let failed = done && !landed && !(summary?.failures.filter { row.types.contains($0.key) && $0.value != .unsupported }.isEmpty ?? true)
      var text: String?
      var mono = false
      var control: TwinSetupImportItem.Control?
      if done {
        if failed {
          text = "Didn’t come over"
        } else if !landed {
          text = "Left in \(sourceName)"
        } else if let count = row.count {
          text = count
          mono = true
        }
      } else {
        if let count = row.count {
          text = count
          mono = true
        }
        let progress = flow?.progress
        if stage == .importing, on, let progress, row.types.isSubset(of: Set(progress.done)) {
          control = .check
        } else if stage == .importing, on, let current = progress?.current, row.types.contains(current) {
          control = .spinner
        } else {
          control = .box(on)
        }
      }
      // Done: what landed is lit, the rest (skipped, left out) dimmed.
      return RowState(id: row.id, symbol: row.symbol, badge: done ? landed : row.target != nil, done: done, title: row.title, landsAs: row.landsAs,
                      trailingText: text, trailingMono: mono, control: control, lit: done ? landed : on, on: on)
    }
    // A browser with two or more profiles: each one, ticked (all come over unless unticked). The first
    // ticked goes into Personal, each other into a Dew profile of its name. Hidden once it's done, and with one profile.
    let profiles = done ? [] : system.importProfiles.map { profile -> ProfileState in
      let on = system.isProfileOn(profile)
      return ProfileState(id: profile.id, name: profile.name, on: on, destination: on ? system.importDestination(profile) ?? "Its own profile" : nil)
    }
    return ContentState(scanning: flow?.scanning == true && rows.allSatisfy { $0.count == nil }, profiles: profiles, rows: states,
                        callout: callout(), hits: stage == .what)
  }

  /// One slot under the list (`callout`).
  private func callout() -> Callout? {
    guard let flow, let browser = flow.browser else { return nil }
    if let problem = flow.problem, flow.access != .waitingForBrowserData, flow.access != .waitingForFullDiskAccess {
      return Callout(icon: "exclamationmark", title: done ? "Not everything came over" : "Nothing came over", detail: problem.message,
                     actions: problemActions(problem, flow: flow), e2e: "setup.importProblem")
    } else if flow.access == .waitingForBrowserData {
      return Callout(icon: "lock.fill", title: "Dew needs access to \(browser.displayName)’s data", detail: "Turn it on in System Settings.",
                     actions: waitActions(flow, settings: .browserData), e2e: "setup.importWaiting")
    } else if flow.access == .waitingForFullDiskAccess {
      return Callout(icon: "lock.shield.fill", title: "Waiting for Full Disk Access", detail: "Drag Dew into the list that opened, then turn it on",
                     actions: waitActions(flow, settings: .fullDiskAccess), e2e: "setup.importWaiting")
    } else if done {
      return Callout(icon: "checkmark", title: "\(browser.displayName) stays as it was", detail: "Nothing there was changed or deleted.", done: true)
    } else if let prompt = flow.activePrompt ?? flow.upcomingPrompts.first {
      switch prompt {
      case .keychain:
        return Callout(icon: "key.fill", title: "Your Mac will ask for your password", detail: "The one you unlock it with. Then click **Allow**",
                       e2e: "setup.importHeadsUp")
      case .browserData:
        // macOS 27: the folder's open panel (Authorize), Files & Folders only after a closed panel.
        return Callout(icon: "lock.fill", title: "Let Dew read \(browser.displayName)’s data",
                       detail: "Choose **Authorize** in the window that opens", e2e: "setup.importHeadsUp")
      case .fullDiskAccess:
        return Callout(icon: "lock.shield.fill", title: "Let Dew read \(browser.displayName)", detail: "Choose **Authorize** in the window that opens",
                       e2e: "setup.importHeadsUp")
      }
    }
    return nil
  }

  private func problemActions(_ problem: ImportProblem, flow: ImportFlow) -> [ActionSpec] {
    var actions: [ActionSpec] = []
    if problem.canRetry { actions.append(ActionSpec(title: "Try again", id: "retry")) }
    if let permission = problem.settingsPermission { actions.append(ActionSpec(title: "Open Settings", id: "settings", permission: permission)) }
    if flow.mayNeedRelaunch { actions.append(ActionSpec(title: "Quit & Reopen", id: "relaunch")) }
    actions.append(ActionSpec(title: problem.canContinueWithout ? "Continue without" : "Skip", id: "continue"))
    return actions
  }

  /// One row that never wraps: the step to take, the one beside it, and the way out. Once a retry still found it off
  /// (macOS may only tell a reopened Dew), Quit & Reopen takes Try again's place.
  private func waitActions(_ flow: ImportFlow, settings: ImportPermission) -> [ActionSpec] {
    [ActionSpec(title: "Open Settings", id: "settings", permission: settings, kind: .filled),
     flow.mayNeedRelaunch ? ActionSpec(title: "Quit & Reopen", id: "relaunch", kind: .tinted) : ActionSpec(title: "Try again", id: "retry", kind: .tinted),
     ActionSpec(title: "Skip", id: "continue", kind: .quiet)]
  }

  private func run(_ spec: ActionSpec) -> () -> Void {
    switch spec.id {
    case "retry": return { [weak system = self.system] in system?.retryImport() }
    case "settings":
      let permission = spec.permission
      return { [weak system = self.system] in if let permission { system?.openSettings(for: permission) } }
    case "relaunch": return { [weak system = self.system] in system?.relaunchToContinue() }
    default: return { [weak system = self.system] in system?.continueWithoutRest() }
    }
  }

  private func makeContent(_ state: ContentState) -> NSView {
    let stack = TwinVStack()
    if !state.profiles.isEmpty {
      let rows = state.profiles.enumerated().map { index, profile -> TwinSetupImportProfileItem in
        let item = TwinSetupImportProfileItem(state: profile, last: index == state.profiles.count - 1) { [weak system = self.system] in
          guard let system, let model = system.importProfiles.first(where: { $0.id == profile.id }) else { return }
          system.toggleProfile(model)
        }
        item.allowsHits = state.hits
        E2EViewFramesTwin.tag(item, "setup.importProfile.\(profile.name)")
        return item
      }
      let profiles = TwinSetupImportProfiles(items: rows, scrolledTo: profilesView?.scrolledTo ?? 0)
      profilesView = profiles
      E2EViewFramesTwin.tag(profiles, "setup.importProfiles")
      stack.add(profiles, spacing: 0)
    }
    let items = state.rows.enumerated().map { index, row -> TwinSetupImportItem in
      let rowModel = system.importRows.first { $0.id == row.id }
      let item = TwinSetupImportItem(state: row, last: index == state.rows.count - 1) { [weak system = self.system] in
        if let system, let rowModel { system.toggle(rowModel) }
      }
      item.allowsHits = state.hits
      E2EViewFramesTwin.tag(item, "setup.importItem.\(row.id)")
      return item
    }
    let list = TwinSetupImportList(scanning: state.scanning, items: items)
    E2EViewFramesTwin.tag(list, "setup.importItems")
    stack.add(list, spacing: state.profiles.isEmpty ? 0 : 14)
    if let c = state.callout {
      let view = TwinSetupPromptCallout(icon: c.icon, title: c.title, detail: c.detail, done: c.done,
                                        actions: c.actions.map { TwinSetupCalloutAction(title: $0.title, id: $0.id, kind: $0.kind, run: run($0)) })
      if let id = c.e2e { E2EViewFramesTwin.tag(view, id) }
      stack.add(view, spacing: 14)
    }
    return stack
  }
}

/// What comes over's list in its well, 2 pt in above and below: the rows, or a small spinner (100 pt high) while the
/// browser is still being counted.
@MainActor
private final class TwinSetupImportList: TwinSetupBox {
  private let well = TwinSetupListWell()
  private let items: [TwinSetupImportItem]
  private let spinner: NSProgressIndicator?

  init(scanning: Bool, items: [TwinSetupImportItem]) {
    self.items = scanning ? [] : items
    if scanning {
      let indicator = NSProgressIndicator()
      indicator.style = .spinning
      indicator.controlSize = .small
      indicator.isIndeterminate = true
      indicator.sizeToFit()
      indicator.startAnimation(nil)
      spinner = indicator
    } else {
      spinner = nil
    }
    super.init(frame: .zero)
    addSubview(well)
    if let spinner { addSubview(spinner) }
    for item in self.items { addSubview(item) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat {
    (spinner != nil ? 100 : CGFloat(items.count) * 25) + 4
  }

  override func layout() {
    super.layout()
    well.frame = bounds
    if let spinner {
      let s = spinner.frame.size
      spinner.frame = CGRect(x: (bounds.width - s.width) / 2, y: 2 + (100 - s.height) / 2, width: s.width, height: s.height)
    }
    for (k, item) in items.enumerated() { item.frame = CGRect(x: 0, y: 2 + CGFloat(k) * 25, width: bounds.width, height: 25) }
  }
}

/// The browser's profiles in their well (`ImportWhatColumn.profiles`), 2 pt in above and below: 25 pt rows, more than
/// three scrolling in a 87 pt window (3 rows and half of the next, the scroller as the system shows it).
@MainActor
private final class TwinSetupImportProfiles: TwinSetupBox {
  private let well = TwinSetupListWell()
  private let items: [TwinSetupImportProfileItem]
  private let scroll: NSScrollView?
  private let document = TwinVStack()
  private var pendingScroll: CGFloat?

  /// How far it's scrolled.
  var scrolledTo: CGFloat { scroll?.contentView.bounds.minY ?? 0 }

  init(items: [TwinSetupImportProfileItem], scrolledTo: CGFloat = 0) {
    self.items = items
    pendingScroll = scrolledTo > 0 ? scrolledTo : nil
    if items.count > 3 {
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.hasHorizontalScroller = false
      scroll.autohidesScrollers = true
      scroll.borderType = .noBorder
      self.scroll = scroll
    } else {
      scroll = nil
    }
    super.init(frame: .zero)
    addSubview(well)
    if let scroll {
      for item in items { document.add(item, spacing: 0) }
      scroll.documentView = document
      addSubview(scroll)
    } else {
      for item in items { addSubview(item) }
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat {
    (scroll != nil ? 25 * 3 + 12 : CGFloat(items.count) * 25) + 4
  }

  override func layout() {
    super.layout()
    well.frame = bounds
    if let scroll {
      scroll.frame = CGRect(x: 0, y: 2, width: bounds.width, height: bounds.height - 4)
      let w = scroll.contentSize.width
      document.frame = CGRect(x: 0, y: 0, width: w, height: CGFloat(items.count) * 25)
      if let y = pendingScroll {
        pendingScroll = nil
        let top = min(y, max(0, document.frame.height - scroll.contentSize.height))
        scroll.contentView.scroll(to: CGPoint(x: 0, y: top))
        scroll.reflectScrolledClipView(scroll.contentView)
      }
    } else {
      for (k, item) in items.enumerated() { item.frame = CGRect(x: 0, y: 2 + CGFloat(k) * 25, width: bounds.width, height: 25) }
    }
  }
}

/// One profile (`ImportWhatColumn.profileRow`): its person symbol (14 pt medium grey, 18 wide), 9 pt, its name (12.5 pt
/// semibold) and, while it's on, where it lands after an arrow (9 pt bold, tertiary; 12.5 pt grey), then the tick in a
/// 14 pt box 2 pt in. Dimmed to 55 % while it's off. A plain button: it takes clicks only while the kinds can be picked.
@MainActor
fileprivate final class TwinSetupImportProfileItem: TwinSetupButton {
  private let line = TwinSetupBox()
  private let symbol = TwinSetupSymbol("person.crop.circle", pointSize: 14, weight: .medium, color: .secondaryLabelColor, frameWidth: 18)
  private let nameLabel: NSTextField
  private let arrow: TwinSetupSymbol?
  private let destinationLabel: NSTextField?
  private let checkbox: TwinSetupCheckbox
  private let divider = TwinSetupLayers.quiet(TwinStillLayer())
  private let last: Bool

  fileprivate init(state: TwinImportWhatColumn.ProfileState, last: Bool, action: @escaping () -> Void) {
    self.last = last
    nameLabel = TwinSetupText.line(state.name, font: .systemFont(ofSize: 12.5, weight: .semibold))
    arrow = state.destination.map { _ in TwinSetupSymbol("arrow.right", pointSize: 9, weight: .bold, color: .tertiaryLabelColor) }
    destinationLabel = state.destination.map { TwinSetupText.line($0, font: .systemFont(ofSize: 12.5), color: .secondaryLabelColor) }
    checkbox = TwinSetupCheckbox(on: state.on)
    // `.buttonStyle(.dewPlain)`: the pointing hand (`TwinSetupButton`'s).
    super.init(press: .plain, action: action)
    line.alphaValue = state.on ? 1 : 0.55
    addSubview(line)
    for view in [symbol, nameLabel, arrow, destinationLabel, checkbox].compactMap({ $0 }) { line.addSubview(view) }
    layer?.addSublayer(divider)
    setAccessibilityLabel([state.name, state.destination].compactMap { $0 }.joined(separator: ", "))
    setAccessibilityValue(state.on ? "On" : "Off")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { 25 }

  override func layout() {
    super.layout()
    line.frame = bounds
    let h = bounds.height
    let ss = symbol.intrinsicContentSize
    symbol.frame = CGRect(x: 10, y: (h - ss.height) / 2, width: 18, height: ss.height)
    // From the right: the 14 pt box 10 in, 2 pt before it, then the stack's 9, the spacer's 4 and 9 again.
    checkbox.frame = CGRect(x: bounds.width - 10 - 14, y: (h - 14) / 2, width: 14, height: 14)
    let titleRight = bounds.width - 10 - 16 - 9 - 4 - 9
    var x: CGFloat = 10 + 18 + 9
    let ns = TwinSetupText.size(nameLabel)
    // The name and where it lands share the line as SwiftUI's `HStack` shares it: short of room, the shorter text (the
    // less flexible) gets up to half of what's left after the arrow, the other the rest; each cut off at its end.
    var nameWidth = min(ns.width, max(0, titleRight - x))
    var destinationWidth: CGFloat = 0
    let a = arrow?.intrinsicContentSize ?? .zero
    let ds = destinationLabel.map { TwinSetupText.size($0) } ?? .zero
    if arrow != nil {
      let room = max(0, titleRight - x - 5 - a.width - 5)
      if ns.width + ds.width <= room {
        nameWidth = ns.width
        destinationWidth = ds.width
      } else if ns.width <= ds.width {
        nameWidth = min(ns.width, room / 2)
        destinationWidth = room - nameWidth
      } else {
        destinationWidth = min(ds.width, room / 2)
        nameWidth = room - destinationWidth
      }
    }
    TwinSetupText.place(nameLabel, x: x, y: (h - ns.height) / 2, width: nameWidth)
    x += nameWidth
    if let arrow, let destinationLabel {
      arrow.frame = CGRect(x: x + 5, y: (h - a.height) / 2, width: a.width, height: a.height)
      x = arrow.frame.maxX + 5
      TwinSetupText.place(destinationLabel, x: x, y: (h - ds.height) / 2, width: destinationWidth)
    }
    divider.isHidden = last
    divider.frame = CGRect(x: 37, y: h - 0.5, width: max(0, bounds.width - 37), height: 0.5)
    divider.backgroundColor = NSColor.labelColor.opacity(0.06).cgColor(in: effectiveAppearance)
  }
}

/// One kind in What comes over (`ImportWhatColumn.row`): a disc where the row has its badge in the picture (green once it
/// landed), a plain outline symbol otherwise (14 pt medium grey, 18 wide); 9 pt; its name (12.5 pt semibold) with Dew's
/// word after an arrow (9 pt bold, tertiary), or, done, Dew's word alone; then its count (11.5 pt, even digits, grey) and
/// the tick (or the spinner, or a green check) in a 14 pt box; done, what happened instead. Dimmed to 55 % unless it's on
/// (done: unless it landed). A plain button: it takes clicks only while the kinds can be picked.
@MainActor
fileprivate final class TwinSetupImportItem: TwinSetupButton {
  enum Control: Equatable { case check, spinner, box(Bool) }

  private let line = TwinSetupBox()
  private let leading: NSView
  private let titleLabel: NSTextField
  private let arrow: TwinSetupSymbol?
  private let landsLabel: NSTextField?
  private let trailingLabel: NSTextField?
  private let control: NSView?
  private let divider = TwinSetupLayers.quiet(TwinStillLayer())
  private let last: Bool

  fileprivate init(state: TwinImportWhatColumn.RowState, last: Bool, action: @escaping () -> Void) {
    self.last = last
    if state.badge {
      leading = TwinSetupRowBadge(symbol: state.symbol, done: state.done)
    } else {
      leading = TwinSetupSymbol(TwinSetupImportItem.outline(state.symbol), pointSize: 14, weight: .medium, color: .secondaryLabelColor, frameWidth: 18)
    }
    let font = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    if state.done {
      titleLabel = TwinSetupText.line(state.landsAs ?? state.title, font: font)
      arrow = nil
      landsLabel = nil
    } else {
      titleLabel = TwinSetupText.line(state.title, font: font)
      arrow = state.landsAs.map { _ in TwinSetupSymbol("arrow.right", pointSize: 9, weight: .bold, color: .tertiaryLabelColor) }
      landsLabel = state.landsAs.map { TwinSetupText.line($0, font: .systemFont(ofSize: 12.5), color: .secondaryLabelColor) }
    }
    trailingLabel = state.trailingText.map {
      TwinSetupText.line($0, font: state.trailingMono ? .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular) : .systemFont(ofSize: 11.5),
                         color: .secondaryLabelColor)
    }
    switch state.control {
    case .check?: control = TwinSetupSymbol("checkmark.circle.fill", pointSize: 15, color: .systemGreen)
    case .spinner?:
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .mini
      spinner.isIndeterminate = true
      spinner.sizeToFit()
      spinner.startAnimation(nil)
      control = spinner
    case .box(let on)?: control = TwinSetupCheckbox(on: on)
    case nil: control = nil
    }
    super.init(press: .plain, action: action)
    line.alphaValue = state.lit ? 1 : 0.55
    addSubview(line)
    for view in [leading, titleLabel, arrow, landsLabel, trailingLabel, control].compactMap({ $0 }) { line.addSubview(view) }
    layer?.addSublayer(divider)
    setAccessibilityLabel([state.done ? state.landsAs ?? state.title : state.title, state.done ? nil : state.landsAs, state.trailingText]
      .compactMap { $0 }.joined(separator: ", "))
    // VoiceOver says whether it comes over (the tick only shows it); done, the row's own words say what landed.
    setAccessibilityValue(state.done ? "" : state.on ? "On" : "Off")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// A plain row's symbol, in outline (the discs keep the filled ones).
  static func outline(_ symbol: String) -> String {
    symbol == "key.fill" ? "key.horizontal" : symbol.replacingOccurrences(of: ".fill", with: "")
  }

  override func height(width: CGFloat) -> CGFloat { 25 }

  override func layout() {
    super.layout()
    line.frame = bounds
    let h = bounds.height
    let ls = leading.intrinsicContentSize
    leading.frame = CGRect(x: 10, y: (h - ls.height) / 2, width: 18, height: ls.height)
    // From the right: the control's 14 pt box (2 pt before it), then the trailing text 9 pt before that; the spacer keeps
    // 4 pt, with the stack's 9 either side of it.
    var right = bounds.width - 10
    var trailingLeft: CGFloat?
    if let control {
      let box = CGRect(x: right - 14, y: (h - 14) / 2, width: 14, height: 14)
      let s = control is NSProgressIndicator ? control.frame.size : control.intrinsicContentSize
      control.frame = CGRect(x: box.midX - s.width / 2, y: box.midY - s.height / 2, width: s.width, height: s.height)
      right -= 16
      trailingLeft = right
      right -= 9
    }
    if let trailingLabel {
      let s = TwinSetupText.size(trailingLabel)
      TwinSetupText.place(trailingLabel, x: right - s.width, y: (h - s.height) / 2, width: s.width)
      trailingLeft = right - s.width
    }
    let titleRight = (trailingLeft.map { $0 - 9 } ?? bounds.width - 10) - 4 - 9
    var x: CGFloat = 10 + 18 + 9
    let ts = TwinSetupText.size(titleLabel)
    let ty = (h - ts.height) / 2
    TwinSetupText.place(titleLabel, x: x, y: ty, width: max(0, min(ts.width, titleRight - x)))
    x += min(ts.width, max(0, titleRight - x))
    if let arrow, let landsLabel {
      let a = arrow.intrinsicContentSize
      arrow.frame = CGRect(x: x + 5, y: (h - a.height) / 2, width: a.width, height: a.height)
      x = arrow.frame.maxX + 5
      let s = TwinSetupText.size(landsLabel)
      TwinSetupText.place(landsLabel, x: x, y: (h - s.height) / 2, width: max(0, min(s.width, titleRight - x)))
    }
    divider.isHidden = last
    divider.frame = CGRect(x: 37, y: h - 0.5, width: max(0, bounds.width - 37), height: 0.5)
    divider.backgroundColor = NSColor.labelColor.opacity(0.06).cgColor(in: effectiveAppearance)
  }
}

// MARK: - Pick your apps

/// Pick your apps (SetupPages.swift's `PickAppsColumn`): popular apps of the applet catalog as 70 × 66 tiles, four to a
/// row 10 apart, each its logo on a white 28 pt tile and its name; picked, raised with the ring and a tick; under them
/// how many are picked and how many places are left. Add them, or Not now.
@MainActor
private final class TwinPickAppsColumn: TwinSetupPageColumn {
  private let grid: TwinSetupAppsGrid

  init(app: AppState, system: OnboardingSystem) {
    grid = TwinSetupAppsGrid(system: system)
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    let secondary = TwinSetupSecondaryButton(title: "Not now", id: "setup.skipApps") { [weak system] in system?.skipApps() }
    super.init(app: app, system: system, title: "Pick your apps", subtitle: "One click away, at the top of your sidebar.", primary: primary,
               secondary: secondary)
    setContent(grid, animation: nil)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func readState() {
    super.readState()
    _ = system.pickedApps
    _ = system.appletPlaces
    _ = system.newPickCount
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    // The picks not yet in the sidebar: back on this page (or after a relaunch), the ones already added aren't counted.
    let adding = system.newPickCount
    primary.update(title: adding == 0 ? "Continue" : "Add \(adding) app\(adding == 1 ? "" : "s")", progress: nil, animation: animation)
    grid.update(picked: system.pickedApps, count: countText)
  }

  private var countText: String {
    let picked = system.pickedApps.count
    let left = system.appletPlaces - picked
    let places = system.appletPlaces
    if picked == 0 { return places == 0 ? "Your applets are full" : "Room for \(places) app\(places == 1 ? "" : "s")" }
    return left > 0 ? "\(picked) picked · room for \(left) more" : "\(picked) picked · that’s all of them"
  }
}

/// The apps' tiles (a 4 × 70 pt grid, 10 apart), then 16 pt down how many are picked (12 pt grey, full width).
@MainActor
private final class TwinSetupAppsGrid: TwinSetupBox {
  private var tiles: [TwinSetupAppTile] = []
  private let countBox = TwinSetupDecor()
  private let countLabel = TwinSetupText.line("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)

  init(system: OnboardingSystem) {
    super.init(frame: .zero)
    for choice in OnboardingSystem.appChoices {
      let id = choice.id
      let tile = TwinSetupAppTile(choice: choice) { [weak system] in system?.togglePick(id) }
      E2EViewFramesTwin.tag(tile, "setup.app.\(choice.icon)")
      addSubview(tile)
      tiles.append(tile)
    }
    countBox.addSubview(countLabel)
    addSubview(countBox)
    E2EViewFramesTwin.tag(countBox, "setup.appsCount")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var rows: Int { (tiles.count + 3) / 4 }
  private var gridHeight: CGFloat { CGFloat(rows) * 66 + CGFloat(max(0, rows - 1)) * 10 }

  func update(picked: [String], count: String) {
    for tile in tiles { tile.on = picked.contains(tile.choice.id) }
    if countLabel.stringValue != count {
      countLabel.stringValue = count
      needsLayout = true
    }
  }

  override func height(width: CGFloat) -> CGFloat { gridHeight + 16 + TwinSetupText.size(countLabel).height }

  override func layout() {
    super.layout()
    // The grid's four fixed columns, centred.
    let gridWidth: CGFloat = 4 * 70 + 3 * 10
    let x0 = (bounds.width - gridWidth) / 2
    for (k, tile) in tiles.enumerated() {
      tile.frame = CGRect(x: x0 + CGFloat(k % 4) * 80, y: CGFloat(k / 4) * 76, width: 70, height: 66)
    }
    let ch = TwinSetupText.size(countLabel).height
    countBox.frame = CGRect(x: 0, y: gridHeight + 16, width: bounds.width, height: ch)
    countLabel.textColor = .secondaryLabelColor
    TwinSetupText.place(countLabel, x: 0, y: 0, width: min(bounds.width, TwinSetupText.size(countLabel).width))
  }
}

/// An app's tile: every logo on the same white tile (28 pt, r7.5, black 12 % shadow r1.5 1 down), like an app icon, so
/// they read as one set; its name 5 pt under it (12 pt medium, 85 % until picked); on a choice's card, the tick (14 pt)
/// 5 pt in at the top right when picked.
@MainActor
private final class TwinSetupAppTile: TwinSetupButton {
  let choice: OnboardingSystem.AppChoice
  var on = false { didSet { if on != oldValue { apply() } } }
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let plate = TwinSetupLayers.quiet(TwinStillLayer())
  private let favicon: TwinSetupFaviconView
  private let nameLabel: NSTextField
  private let radio = TwinSetupRadio(on: true, size: 14)

  init(choice: OnboardingSystem.AppChoice, action: @escaping () -> Void) {
    self.choice = choice
    favicon = TwinSetupFaviconView(.asset(choice.icon), size: 18, forcesLight: true)
    nameLabel = TwinSetupText.line(choice.name, font: .systemFont(ofSize: 12, weight: .medium))
    super.init(press: .signIn, action: action)
    addSubview(card)
    plate.backgroundColor = NSColor.white.cgColor
    plate.cornerRadius = 7.5
    plate.cornerCurve = .continuous
    plate.shadowColor = NSColor.black.cgColor
    plate.shadowOpacity = 0.12
    plate.shadowRadius = 1.5
    layer?.addSublayer(plate)
    plate.shadowOffset = TwinShadow.offset(down: 1, for: plate)
    favicon.appearance = NSAppearance(named: .aqua)
    addSubview(favicon)
    addSubview(nameLabel)
    addSubview(radio)
    setAccessibilityLabel(choice.name)
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func apply() {
    card.selected = on
    radio.isHidden = !on
    setAccessibilitySelected(on)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    card.frame = bounds
    let ns = TwinSetupText.size(nameLabel)
    let total = 28 + 5 + ns.height
    let top = (bounds.height - total) / 2
    let square = CGRect(x: (bounds.width - 28) / 2, y: top, width: 28, height: 28)
    plate.frame = square
    plate.shadowPath = TwinShapes.continuous(CGRect(origin: .zero, size: square.size), radius: 7.5)
    favicon.frame = square
    nameLabel.textColor = NSColor.labelColor.opacity(on ? 1 : 0.85)
    let w = min(ns.width, bounds.width)
    TwinSetupText.place(nameLabel, x: (bounds.width - w) / 2, y: square.maxY + 5, width: w)
    // Clear of the icon: 14 pt, 5 pt in.
    radio.frame = CGRect(x: bounds.width - 5 - 14, y: 5, width: 14, height: 14)
  }
}

// MARK: - Look

/// Pick your look (SetupPages.swift's `LookColumn`): Magic, Light, Dark and System as 150 × 125 tiles, two by two 10 apart,
/// each the app small in that look (`TwinSetupLookThumbnail`, without the page's tint), its name (13.5 pt semibold), the
/// tick (16 pt) when it's the one, and what it means (11 pt grey). Picking one sets the colour scheme at once.
@MainActor
private final class TwinLookColumn: TwinSetupPageColumn {
  private var tiles: [TwinSetupLookTile] = []

  init(app: AppState, system: OnboardingSystem) {
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(app: app, system: system, title: "Pick your look", subtitle: "Change it any time in Settings.", primary: primary)
    // Magic and System side by side, Personal under them (main's 900f2d86e: Light and Dark are the picker's sun and moon).
    let looks: [(ColorSchemeSetting, String)] = [(.magic, "Tinted by each site"), (.system, "Follows your Mac")]
    tiles = looks.map { look, detail in
      TwinSetupLookTile(app: app, look: look, detail: detail, spec: tileSpec, magicTint: TwinSetupLookThumbnail.defaultMagicTint) { [weak system] in
        system?.colorScheme = look
      }
    }
    personal = TwinSetupPersonalTile(app: app, spec: tileSpec, magicTint: TwinSetupLookThumbnail.defaultMagicTint) { [weak system] in
      system?.editCustomTheme()
    }
    setContent(TwinSetupLookGrid(tiles: tiles, personal: personal), animation: nil)
    start()
  }

  private var personal: TwinSetupPersonalTile?

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// The little app in a look: the preview's, without what the page marks on it.
  private var tileSpec: SetupPreviewSpec {
    var spec = system.twinPreviewSpec
    spec.frameTint = nil
    spec.customTheme = nil
    spec.accent = nil
    spec.accentDark = nil
    return spec
  }

  override func readState() {
    super.readState()
    _ = system.colorScheme
    _ = tileSpec
    _ = system.editingCustomTheme
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    let spec = tileSpec
    let scheme = system.colorScheme
    for tile in tiles { tile.update(on: scheme == tile.look, spec: spec, magicTint: system.twinMagicTint.nsColor) }
    personal?.update(on: scheme == .custom, spec: spec, magicTint: system.twinMagicTint.nsColor)
  }
}

/// Magic and System side by side, 10 apart, and Personal across under them.
@MainActor
private final class TwinSetupLookGrid: TwinSetupBox {
  private let tiles: [TwinSetupLookTile]
  private let personal: TwinSetupPersonalTile?

  init(tiles: [TwinSetupLookTile], personal: TwinSetupPersonalTile?) {
    self.tiles = tiles
    self.personal = personal
    super.init(frame: .zero)
    for tile in tiles { addSubview(tile) }
    if let personal { addSubview(personal) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { 125 + (personal == nil ? 0 : 10 + 89) }

  override func layout() {
    super.layout()
    for (k, tile) in tiles.enumerated() {
      tile.frame = CGRect(x: CGFloat(k % 2) * 160, y: CGFloat(k / 2) * 135, width: 150, height: 125)
    }
    personal?.frame = CGRect(x: 0, y: 135, width: 310, height: 89)
  }
}

/// One look's tile, 10 pt in: the thumbnail (130 × 69) at the top; at the bottom its name with the tick on the right, and
/// 2 pt under it what it means.
@MainActor
private final class TwinSetupLookTile: TwinSetupButton {
  let look: ColorSchemeSetting
  private var on = false
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let thumbnail: TwinSetupLookThumbnail
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField
  private let radio = TwinSetupRadio(on: true, size: 16)

  init(app: AppState, look: ColorSchemeSetting, detail: String, spec: SetupPreviewSpec, magicTint: NSColor, action: @escaping () -> Void) {
    self.look = look
    thumbnail = TwinSetupLookThumbnail(app: app, look: look, spec: spec, magicTint: magicTint)
    titleLabel = TwinSetupText.line(look.title, font: .systemFont(ofSize: 13.5, weight: .semibold))
    detailLabel = TwinSetupText.line(detail, font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    super.init(press: .signIn, action: action)
    addSubview(card)
    addSubview(thumbnail)
    addSubview(titleLabel)
    addSubview(detailLabel)
    addSubview(radio)
    radio.isHidden = true
    setAccessibilityLabel("\(look.title), \(detail)")
    E2EViewFramesTwin.tag(self, "setup.look.\(look.rawValue)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func update(on: Bool, spec: SetupPreviewSpec, magicTint: NSColor) {
    if on != self.on {
      self.on = on
      card.selected = on
      radio.isHidden = !on
      setAccessibilitySelected(on)
      needsLayout = true
    }
    if thumbnail.spec != spec { thumbnail.spec = spec }
    if thumbnail.magicTint != magicTint { thumbnail.magicTint = magicTint }
  }

  override func layout() {
    super.layout()
    card.frame = bounds
    let inner = bounds.insetBy(dx: 10, dy: 10)
    let ts = thumbnail.intrinsicContentSize
    thumbnail.frame = CGRect(x: inner.minX, y: inner.minY, width: ts.width, height: ts.height)
    titleLabel.textColor = .labelColor
    detailLabel.textColor = .secondaryLabelColor
    let ds = TwinSetupText.size(detailLabel)
    TwinSetupText.place(detailLabel, x: inner.minX, y: inner.maxY - ds.height, width: min(ds.width, inner.width))
    let tsz = TwinSetupText.size(titleLabel)
    let rowH = max(tsz.height, on ? 16 : 0)
    let rowY = inner.maxY - ds.height - 2 - rowH
    TwinSetupText.place(titleLabel, x: inner.minX, y: rowY + (rowH - tsz.height) / 2, width: min(tsz.width, inner.width - (on ? 16 : 0)))
    radio.frame = CGRect(x: inner.maxX - 16, y: rowY + (rowH - 16) / 2, width: 16, height: 16)
  }
}

// MARK: - The basics

/// The basics (SetupPages.swift's `BasicsColumn`): five 150 × 80 tiles, two to a row 10 apart: Search (a menu of the
/// engines), Ad blocker and AI (switches), Passwords and Shortcuts (menus). Each says the setting, its
/// value and what it means; the whole tile opens the menu or flips the switch.
@MainActor
private final class TwinBasicsColumn: TwinSetupPageColumn {
  fileprivate struct TileState: Equatable {
    var detail: String
    var toggle: Bool?
    var value: TwinSetupBasicsValue.State
  }

  private let tiles: [TwinSetupBasicsTile]

  init(app: AppState, system: OnboardingSystem) {
    let initial = TwinBasicsColumn.states(system)
    tiles = [
      TwinSetupBasicsTile(id: "search", label: "Search", state: initial[0], choices: { [weak system] in system.map { TwinBasicsColumn.searchChoices($0) } ?? [] }),
      TwinSetupBasicsTile(id: "adBlocker", label: "Ad blocker", state: initial[1], flip: { [weak system] in
        guard let provider = system?.extensionDefaults else { return }
        let on = provider.currentAdBlocker != ExtensionDefaults.off
        provider.setDefaultAdBlocker(on ? ExtensionDefaults.off : ExtensionDefaults.builtIn)
      }),
      TwinSetupBasicsTile(id: "ai", label: "AI", state: initial[2], flip: { [weak system] in
        guard let system else { return }
        system.setAI(!system.aiOn)
      }),
      TwinSetupBasicsTile(id: "passwords", label: "Passwords", state: initial[3], choices: { [weak system] in system.map { TwinBasicsColumn.passwordChoices($0) } ?? [] }),
      TwinSetupBasicsTile(id: "shortcuts", label: "Shortcuts", state: initial[4], choices: { [weak system] in system.map { TwinBasicsColumn.shortcutChoices($0) } ?? [] }),
    ]
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(app: app, system: system, title: "The basics", subtitle: "Good to go as is. Change them in Settings.", primary: primary)
    setContent(TwinSetupBasicsGrid(tiles: tiles), animation: nil)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func readState() {
    super.readState()
    _ = Self.states(system)
    TwinSetupLogo.observe()
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    for (tile, state) in zip(tiles, Self.states(system)) { tile.update(state, animation: animation) }
  }

  /// The five tiles' details, switches and values, in order: Search, Ad blocker, AI, Passwords, Shortcuts.
  static func states(_ system: OnboardingSystem) -> [TileState] {
    let settings = system.settings
    let provider = system.extensionDefaults
    // Search.
    let search = TileState(detail: "From the address bar", value: .init(text: settings.preferredSearchEngine.displayTitle,
                                                                        icon: OnboardingSystem.twinIcon(for: settings.preferredSearchEngine)))
    // The ad blocker: on unless it's off; an extension's name when one blocks.
    let blocker = provider?.currentAdBlocker ?? ExtensionDefaults.builtIn
    let blocks = blocker != ExtensionDefaults.off
    let extensionName = blocker == ExtensionDefaults.builtIn || !blocks ? nil : provider?.adBlockerChoices.first { $0.id == blocker }?.title
    let adBlocker = TileState(detail: blocks ? extensionName ?? "Blocks ads and trackers" : "Shows ads", toggle: blocks,
                              value: .init(text: blocks ? "On" : "Off", symbol: blocks ? "checkmark.shield.fill" : "shield.slash",
                                           color: blocks ? .systemGreen : .secondaryLabelColor))
    let aiOn = system.aiOn
    let ai = TileState(detail: "Dew Agent, previews, names", toggle: aiOn,
                       value: .init(text: aiOn ? "On" : "Off", symbol: "sparkles", color: aiOn ? TwinSetupColors.grape : .secondaryLabelColor))
    // Passwords: Dew's own (with the logo), none, or an extension.
    let current = provider?.currentPasswordManager ?? ExtensionDefaults.builtIn
    let choice = provider?.passwordManagerChoices.first { $0.id == current }
    let passwordsDetail: String
    switch current {
    case ExtensionDefaults.builtIn:
      // "2,145 from Chrome" when the import brought passwords; with a browser's name too long for the line ("ChatGPT
      // Atlas"), "2,145 imported"; else what the built-in one is.
      if let imported = system.importedPasswords {
        let from = "\(imported.count) from \(imported.source)"
        passwordsDetail = TwinSetupBasicsDetail.fits(from) ? from : "\(imported.count) imported"
      } else {
        passwordsDetail = "Built in, synced"
      }
    case ExtensionDefaults.off: passwordsDetail = "Not filled in"
    default: passwordsDetail = "An extension"
    }
    let passwordsValue: TwinSetupBasicsValue.State = current == ExtensionDefaults.builtIn
      ? .init(text: "Dew", logo: true)
      : .init(text: current == ExtensionDefaults.off ? "None" : choice?.title ?? "Extension", symbol: "key.fill", color: .secondaryLabelColor)
    let passwords = TileState(detail: passwordsDetail, value: passwordsValue)
    let shortcuts = TileState(detail: settings.shortcutMappingMode == .modern ? "Single keys, no ⌘" : "Like other browsers",
                              value: .init(text: settings.shortcutMappingMode.title, symbol: "keyboard", color: .labelColor))
    return [search, adBlocker, ai, passwords, shortcuts]
  }

  // The menus: the real choices, the current one ticked.

  static func searchChoices(_ system: OnboardingSystem) -> [TwinSetupMenuChoice] {
    SearchEngine.allCases.filter(\.usableAsInitialDefault).map { engine in
      TwinSetupMenuChoice(title: engine.displayTitle, icon: OnboardingSystem.twinIcon(for: engine),
                          selected: system.settings.preferredSearchEngine == engine) { [weak system] in system?.setSearchEngine(engine) }
    }
  }

  static func passwordChoices(_ system: OnboardingSystem) -> [TwinSetupMenuChoice] {
    guard let provider = system.extensionDefaults else { return [] }
    let current = provider.currentPasswordManager
    return provider.passwordManagerChoices.map { choice in
      TwinSetupMenuChoice(title: choice.title, selected: choice.id == current) { provider.setDefaultPasswordManager(choice.id) }
    }
  }

  static func shortcutChoices(_ system: OnboardingSystem) -> [TwinSetupMenuChoice] {
    [TwinSetupMenuChoice(title: "Modern: single keys, no ⌘", selected: system.settings.shortcutMappingMode == .modern) { [weak system] in
      system?.setShortcutMode(.modern)
    },
     TwinSetupMenuChoice(title: "Traditional: ⌘ keys, as in other browsers", selected: system.settings.shortcutMappingMode == .traditional) {
       [weak system] in system?.setShortcutMode(.traditional)
     }]
  }
}

/// The basics' tiles, two to a row, 10 apart.
@MainActor
private final class TwinSetupBasicsGrid: TwinSetupBox {
  private let tiles: [TwinSetupBasicsTile]

  init(tiles: [TwinSetupBasicsTile]) {
    self.tiles = tiles
    super.init(frame: .zero)
    for tile in tiles { addSubview(tile) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat {
    let rows = CGFloat((tiles.count + 1) / 2)
    return rows * 80 + max(0, rows - 1) * 10
  }

  override func layout() {
    super.layout()
    for (k, tile) in tiles.enumerated() {
      tile.frame = CGRect(x: CGFloat(k % 2) * 160, y: CGFloat(k / 2) * 90, width: 150, height: 80)
    }
  }
}

/// A basic's value (SetupPages.swift's `SetupBasicsValue`): its icon (a favicon, 14 pt for a solid square mark like
/// Perplexity's so it weighs the same as the airy ones, else 16; a 13 pt semibold symbol in its colour; or the logo) in a
/// 16 pt box, 6 pt, and its name, the tile's biggest text (16 pt semibold, down to 75 % before it's cut).
@MainActor
fileprivate final class TwinSetupBasicsValue: TwinSetupDecor {
  struct State: Equatable {
    var text: String
    var icon: SetupPreviewSpec.Icon?
    var symbol: String?
    var color: NSColor = .secondaryLabelColor
    var logo = false
  }

  let state: State
  private let favicon: TwinSetupFaviconView?
  private let symbolView: TwinSetupSymbol?
  private let logoLayer: CALayer?
  private let label: NSTextField
  /// Follows the icon pick for `logoLayer` (the port rule: its picture is set here, never in `layout()`).
  private var logoObservation: TwinObservation?

  init(_ state: State) {
    self.state = state
    favicon = state.icon.map { TwinSetupFaviconView($0, size: $0 == .asset("perplexity") ? 14 : 16) }
    symbolView = state.symbol.map { TwinSetupSymbol($0, pointSize: 13, weight: .semibold, color: state.color, frameWidth: 16) }
    logoLayer = state.logo ? TwinSetupLayers.quiet(TwinStillLayer()) : nil
    label = TwinSetupText.line(state.text, font: .systemFont(ofSize: 16, weight: .semibold))
    super.init(frame: .zero)
    if let favicon { addSubview(favicon) }
    if let symbolView { addSubview(symbolView) }
    if let logoLayer {
      logoLayer.contentsGravity = .resizeAspect
      logoLayer.contents = TwinSetupLogo.image()
      layer?.addSublayer(logoLayer)
      logoObservation = TwinObservation(value: { TwinSetupLogo.shown }, changed: { [weak logoLayer] _ in logoLayer?.contents = TwinSetupLogo.image() })
    }
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var parts: Int { [favicon != nil, symbolView != nil, logoLayer != nil].filter { $0 }.count }

  override var intrinsicContentSize: NSSize {
    NSSize(width: CGFloat(parts) * (16 + 6) + TwinSetupText.size(label).width, height: max(16, TwinSetupText.size(label).height))
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 0
    let midY = bounds.height / 2
    if let favicon {
      favicon.frame = CGRect(x: x, y: midY - 8, width: 16, height: 16)
      x += 16 + 6
    }
    if let symbolView {
      let s = symbolView.intrinsicContentSize
      symbolView.frame = CGRect(x: x, y: midY - s.height / 2, width: 16, height: s.height)
      x += 16 + 6
    }
    if let logoLayer {
      logoLayer.frame = CGRect(x: x, y: midY - 8, width: 16, height: 16)
      x += 16 + 6
    }
    let room = max(0, bounds.width - x)
    label.font = TwinSetupText.fitting([state.text], font: .systemFont(ofSize: 16, weight: .semibold), width: room, minimumScale: 0.75)
    label.textColor = .labelColor
    let s = TwinSetupText.size(label)
    TwinSetupText.place(label, x: x, y: midY - s.height / 2, width: min(s.width, room))
  }
}

/// A basic's last line fits (SetupPages.swift's `SetupBasicsDetail`): 11.5 pt in the tile's 130 pt, so no tile's line
/// shrinks or is cut off.
enum TwinSetupBasicsDetail {
  static let size: CGFloat = 11.5
  static let width: CGFloat = 130

  static func fits(_ text: String) -> Bool {
    (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width <= width
  }
}

/// One of the basics (SetupPages.swift's `SetupBasicsTile`), three levels of type: the setting (12 pt medium grey), 4 pt,
/// its value with a switch or the menu's chevrons on the right (a 24 pt row the menu hangs from), 4 pt, what it means
/// (11.5 pt grey, one line); 10 pt in across, 9 down, on a choice's card. The whole tile opens the menu or flips the
/// switch.
@MainActor
private final class TwinSetupBasicsTile: TwinSetupButton {
  let id: String
  private let label: String
  private let choices: (() -> [TwinSetupMenuChoice])?
  private let flip: (() -> Void)?
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let labelField: NSTextField
  private let detailLabel: NSTextField
  private let anchor = TwinSetupMenuAnchor()
  private var valueView: TwinSetupBasicsValue
  private let toggleSwitch: TwinSetupSwitch?
  private let chevron: TwinSetupSymbol?

  init(id: String, label: String, state: TwinBasicsColumn.TileState, choices: (() -> [TwinSetupMenuChoice])? = nil, flip: (() -> Void)? = nil) {
    self.id = id
    self.label = label
    self.choices = choices
    self.flip = flip
    labelField = TwinSetupText.line(label, font: .systemFont(ofSize: 12, weight: .medium), color: .secondaryLabelColor)
    detailLabel = TwinSetupText.line(state.detail, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor)
    valueView = TwinSetupBasicsValue(state.value)
    if let on = state.toggle {
      toggleSwitch = TwinSetupSwitch(on: on)
      chevron = nil
    } else {
      toggleSwitch = nil
      chevron = TwinSetupSymbol("chevron.up.chevron.down", pointSize: 10, weight: .bold, color: .secondaryLabelColor)
    }
    super.init(press: .signIn, action: {})
    action = { [weak self] in
      guard let self else { return }
      if let flip = self.flip { flip() } else if let choices = self.choices { TwinSetupMenu.show(choices(), under: self.anchor) }
    }
    // A tile whose press opens its menu: with Dew in the background `dew ui click` lists the choices instead.
    if flip == nil, let choices { opensMenu { TwinSetupMenu.items(choices()) } }
    addSubview(card)
    addSubview(labelField)
    addSubview(anchor)
    anchor.addSubview(valueView)
    if let toggleSwitch { anchor.addSubview(toggleSwitch) }
    if let chevron { anchor.addSubview(chevron) }
    addSubview(detailLabel)
    applyAccessibility(state)
    E2EViewFramesTwin.tag(self, "setup.basics.\(id)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func applyAccessibility(_ state: TwinBasicsColumn.TileState) {
    setAccessibilityLabel("\(label), \(state.value.text), \(state.detail)")
  }

  func update(_ state: TwinBasicsColumn.TileState, animation: Animation?) {
    if state.value != valueView.state {
      valueView.removeFromSuperview()
      valueView = TwinSetupBasicsValue(state.value)
      anchor.addSubview(valueView)
      needsLayout = true
    }
    if detailLabel.stringValue != state.detail {
      detailLabel.stringValue = state.detail
      needsLayout = true
    }
    if let on = state.toggle { toggleSwitch?.update(on: on, animation: animation) }
    applyAccessibility(state)
  }

  override func layout() {
    super.layout()
    card.frame = bounds
    labelField.textColor = .secondaryLabelColor
    detailLabel.textColor = .secondaryLabelColor
    let w = bounds.width - 20
    let ls = TwinSetupText.size(labelField)
    TwinSetupText.place(labelField, x: 10, y: 9, width: min(ls.width, w))
    anchor.frame = CGRect(x: 10, y: 9 + ls.height + 4, width: w, height: 24)
    var trailing: CGFloat = 0
    if let toggleSwitch {
      toggleSwitch.frame = CGRect(x: w - 30, y: (24 - 18) / 2, width: 30, height: 18)
      trailing = 30
    } else if let chevron {
      let s = chevron.intrinsicContentSize
      chevron.frame = CGRect(x: w - s.width, y: (24 - s.height) / 2, width: s.width, height: s.height)
      trailing = s.width
    }
    let vs = valueView.intrinsicContentSize
    let vw = min(vs.width, max(0, w - trailing - 6))
    valueView.frame = CGRect(x: 0, y: (24 - vs.height) / 2, width: vw, height: vs.height)
    let ds = TwinSetupText.size(detailLabel)
    TwinSetupText.place(detailLabel, x: 10, y: anchor.frame.maxY + 4, width: min(ds.width, w))
  }
}

/// A choice in a basic's menu (SetupPages.swift's `SetupMenuChoice`).
struct TwinSetupMenuChoice {
  let title: String
  var icon: SetupPreviewSpec.Icon?
  let selected: Bool
  let pick: () -> Void
}

/// The view a basic's menu hangs from (SetupPages.swift's `SetupMenuAnchor`: the tile's 24 pt value row).
@MainActor
final class TwinSetupMenuAnchor: TwinSetupDecor {}

/// A basic's menu, under its row (SetupPages.swift's `SetupMenu`: an AppKit menu, the system's look, keys and
/// checkmarks; the icons at 16 pt).
@MainActor
enum TwinSetupMenu {
  static func show(_ choices: [TwinSetupMenuChoice], under view: NSView?) {
    guard let view, !choices.isEmpty else { return }
    let menu = NSMenu()
    let target = Target(choices: choices)
    for (index, choice) in choices.enumerated() {
      let item = NSMenuItem(title: choice.title, action: #selector(Target.pick(_:)), keyEquivalent: "")
      item.target = target
      item.tag = index
      item.state = choice.selected ? .on : .off
      item.image = choice.icon.flatMap(image(for:))
      menu.addItem(item)
    }
    // Just under the row: below its bottom edge (flipped here).
    withExtendedLifetime(target) {
      _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
    }
  }

  /// The choices as `dew ui` lists and picks them (`NSView.opensMenu(_:)`): what the menu shows.
  static func items(_ choices: [TwinSetupMenuChoice]) -> [DewMenuItem] {
    choices.map { choice in
      .button(choice.title, image: choice.icon.flatMap(image(for:)), checked: choice.selected) { choice.pick() }
    }
  }

  private static func image(for icon: SetupPreviewSpec.Icon) -> NSImage? {
    let image: NSImage?
    switch icon {
    case .asset(let name): image = NSImage(named: "signin-fav-\(name)")
    case .dew: image = NSApp.applicationIconImage
    case let .site(page, favicon):
      // A site's icon not fetched yet (Ecosia's, the first time the menu opens): a magnifier, so the row lines up.
      image = FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: false)
        ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
    }
    guard let copy = image?.copy() as? NSImage else { return nil }
    copy.size = NSSize(width: 16, height: 16)
    return copy
  }

  @MainActor final class Target: NSObject {
    let choices: [TwinSetupMenuChoice]
    init(choices: [TwinSetupMenuChoice]) { self.choices = choices }
    @objc func pick(_ sender: NSMenuItem) { choices[sender.tag].pick() }
  }
}

// MARK: - Default browser

/// Make it the default (SetupPages.swift's `DefaultBrowserColumn`): today's browser (its icon at 80 pt, its name) → Dew,
/// on the same neutral glass as the other steps' lists, stretching down to the callout (macOS will ask you to confirm;
/// or, declined, where to pick it later). Already the default: Dew alone with a green check, and Continue.
@MainActor
private final class TwinDefaultBrowserColumn: TwinSetupPageColumn {
  private var contentKey: String?
  /// Not now goes on even while macOS asks: someone who never answers isn't held on the page. macOS's prompt stays (Dew
  /// can't take it away), and its answer still counts when it comes.
  private lazy var notNow = TwinSetupSecondaryButton(title: "Not now", id: "setup.notNow") { [weak system = self.system] in
    guard let system else { return }
    if system.askingForDefault { system.notNowWhileAsking() } else { system.model.advance() }
  }

  init(app: AppState, system: OnboardingSystem) {
    let primary = TwinSetupPrimaryButton(title: "Make Dew my default") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(app: app, system: system, title: "Make it the default", subtitle: "Links from Mail and Slack open in Dew.", primary: primary)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func readState() {
    super.readState()
    _ = system.dewIsDefault
    _ = system.askingForDefault
    _ = system.defaultBrowserName
    _ = system.defaultBrowserURL
    _ = system.defaultDeclined
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    let already = system.dewIsDefault
    titleView.update(title: "Make it the default", subtitle: already ? "Dew opens your links already." : "Links from Mail and Slack open in Dew.")
    primary.update(title: already ? "Continue" : system.askingForDefault ? "Waiting for your Mac…" : "Make Dew my default", progress: nil,
                   animation: animation)
    setSecondary(already ? nil : notNow)
    let key = "\(already)|\(system.defaultBrowserName ?? "-")|\(system.defaultBrowserURL?.path ?? "-")|\(system.defaultDeclined)"
    guard key != contentKey else { return }
    let first = contentKey == nil
    contentKey = key
    setContent(TwinSetupDefaultBrowserContent(already: already, name: system.defaultBrowserName, url: system.defaultBrowserURL,
                                              declined: system.defaultDeclined), animation: first ? nil : animation)
  }
}

/// The switch on its glass (stretching), 14 pt, then the callout and 5 pt under it (15 pt above the button, as on the
/// import's step).
@MainActor
private final class TwinSetupDefaultBrowserContent: TwinSetupBox, TwinSetupFlexible {
  private let box = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let current: (icon: TwinSetupAppIcon, name: NSTextField, tag: TwinSetupDecor)?
  private let arrow: TwinSetupSymbol?
  private let dew = TwinSetupAppIcon(image: TwinSetupAppIcon.dew, size: 80)
  private let dewName = TwinSetupText.line("Dew", font: .systemFont(ofSize: 13.5, weight: .semibold))
  private let check: CALayer?
  private let callout: TwinSetupPromptCallout?

  init(already: Bool, name: String?, url: URL?, declined: Bool) {
    if !already, let name {
      current = (TwinSetupAppIcon(image: TwinSetupIconCache.image(at: url), size: 80),
                 TwinSetupText.line(name, font: .systemFont(ofSize: 13.5), color: .secondaryLabelColor), TwinSetupDecor())
      arrow = TwinSetupSymbol("arrow.right", pointSize: 19, weight: .semibold, color: .secondaryLabelColor)
    } else {
      current = nil
      arrow = nil
    }
    check = already ? TwinSetupLayers.quiet(TwinStillLayer()) : nil
    if declined && !already {
      callout = TwinSetupPromptCallout(icon: "exclamationmark", title: "Dew isn’t your default yet",
                                       detail: "Try again, or pick it later in System Settings › Desktop & Dock")
    } else if !already {
      callout = TwinSetupPromptCallout(icon: "cursorarrow", title: "Your Mac will ask you to confirm", detail: "Then click **Use “Dew”**")
    } else {
      callout = nil
    }
    super.init(frame: .zero)
    addSubview(box)
    if let current {
      current.tag.addSubview(current.icon)
      current.tag.addSubview(current.name)
      addSubview(current.tag)
      E2EViewFramesTwin.tag(current.tag, "setup.currentDefault")
    }
    if let arrow { addSubview(arrow) }
    addSubview(dew)
    addSubview(dewName)
    if let check { layer?.addSublayer(check) }
    if let callout { addSubview(callout) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private var columnHeight: CGFloat { 80 + 8 + TwinSetupText.size(dewName).height }

  func heightRange(width: CGFloat) -> ClosedRange<CGFloat> {
    let calloutPart = callout.map { $0.height(width: width) + 5 } ?? 0
    return (columnHeight + 14 + calloutPart)...CGFloat.greatestFiniteMagnitude
  }

  override func height(width: CGFloat) -> CGFloat { heightRange(width: width).lowerBound }

  override func layout() {
    super.layout()
    let calloutH = callout.map { $0.height(width: bounds.width) } ?? 0
    let boxH = max(0, bounds.height - 14 - (callout == nil ? 0 : calloutH + 5))
    box.frame = CGRect(x: 0, y: 0, width: bounds.width, height: boxH)
    if let callout { callout.frame = CGRect(x: 0, y: boxH + 14, width: bounds.width, height: calloutH) }
    // The HStack (22 apart), centred in the box: [today's browser] → [Dew].
    let nameH = TwinSetupText.size(dewName).height
    let colH = 80 + 8 + nameH
    let currentW = current.map { max(80, TwinSetupText.size($0.name).width) } ?? 0
    let arrowS = arrow?.intrinsicContentSize ?? .zero
    let arrowBlock = CGSize(width: arrowS.width, height: arrowS.height + 25)
    let dewW = max(80, TwinSetupText.size(dewName).width)
    let total = (current != nil ? currentW + 22 + arrowBlock.width + 22 : 0) + dewW
    var x = (bounds.width - total) / 2
    let midY = boxH / 2
    if let current {
      current.tag.frame = CGRect(x: x, y: midY - colH / 2, width: currentW, height: colH)
      current.icon.frame = CGRect(x: (currentW - 80) / 2, y: 0, width: 80, height: 80)
      current.name.textColor = .secondaryLabelColor
      let ns = TwinSetupText.size(current.name)
      TwinSetupText.place(current.name, x: (currentW - min(ns.width, currentW)) / 2, y: 88, width: min(ns.width, currentW))
      x += currentW + 22
      if let arrow {
        // The arrow sits 25 pt above the middle (its bottom padding), level with the icons.
        arrow.frame = CGRect(x: x, y: midY - arrowBlock.height / 2, width: arrowS.width, height: arrowS.height)
        x += arrowS.width + 22
      }
    }
    dew.frame = CGRect(x: x + (dewW - 80) / 2, y: midY - colH / 2, width: 80, height: 80)
    dewName.textColor = .labelColor
    let ds = TwinSetupText.size(dewName)
    TwinSetupText.place(dewName, x: x + (dewW - ds.width) / 2, y: dew.frame.maxY + 8, width: ds.width)
    if let check {
      // The green check at the icon's bottom right, 4 pt out.
      let config = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular).applying(NSImage.SymbolConfiguration(paletteColors: [.white, .systemGreen]))
      if let symbol = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let size = symbol.size
        check.contents = TwinRaster.draw(size: size, scale: scale, appearance: effectiveAppearance) { symbol.draw(in: CGRect(origin: .zero, size: size)) }
        check.contentsScale = scale
        check.frame = CGRect(x: dew.frame.maxX - size.width + 4, y: dew.frame.maxY - size.height + 4, width: size.width, height: size.height)
      }
    }
  }
}

// MARK: - Welcome

/// The finale (SetupPages.swift's `WelcomeColumn`), bookending the sign-in: its logo where the steps were (37 pt down),
/// then between two equal spaces "you’re in, <first name>" (the brand font 50 bold at its own line height, down to 60 %,
/// the sign-in's three strokes after it) 40 pt down and "Welcome home. Here’s your member card." 14 pt under it; then,
/// unless Dew is in the Dock already, "Keep Dew in the Dock" (an 18 pt tick, 13 pt) 20 pt above what follows; then, when
/// the import brought enough pages and AI is on (`offersSetup`), "Set Up with Dew" (the tick, on at first) 20 pt above
/// Let's go.
@MainActor
private final class TwinWelcomeColumn: TwinSetupBox, TwinSetupLeavable {
  private let system: OnboardingSystem
  private let logo = TwinSignInLogo()
  private let titleView: TwinSetupWelcomeTitle
  private let subtitle = TwinSetupText.wrapping("Welcome home. Here’s your member card.", font: .systemFont(ofSize: 13.5), color: .secondaryLabelColor)
  private let keepInDock: TwinSetupKeepInDock
  private let setUpWithDew: TwinSetupDewAgentTick
  private let primary: TwinSetupPrimaryButton
  private var observation: TwinObservation?
  var isLeaving = false

  init(app: AppState, system: OnboardingSystem) {
    self.system = system
    titleView = TwinSetupWelcomeTitle(firstName: system.firstName)
    keepInDock = TwinSetupKeepInDock(on: system.keepInDock) { [weak system] in system?.keepInDock.toggle() }
    setUpWithDew = TwinSetupDewAgentTick(on: system.setUpWithDew) { [weak system] in system?.setUpWithDew.toggle() }
    primary = TwinSetupPrimaryButton(title: "Let’s go", icon: "arrow.right") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(frame: .zero)
    addSubview(logo)
    addSubview(titleView)
    addSubview(subtitle)
    addSubview(keepInDock)
    addSubview(setUpWithDew)
    addSubview(primary)
    E2EViewFramesTwin.tag(titleView, "setup.welcomeTitle")
    E2EViewFramesTwin.tag(keepInDock, "setup.keepInDock")
    E2EViewFramesTwin.tag(setUpWithDew, "setup.setUpWithDew")
    refresh()
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.system.firstName
      _ = self.system.offersKeepInDock
      _ = self.system.keepInDock
      _ = self.system.offersSetup
      _ = self.system.setUpWithDew
      _ = self.system.importSummary?.tabs
      TwinSetupLogo.observe()
    }, changed: { [weak self] _ in self?.refresh() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { isLeaving ? nil : super.hitTest(point) }

  override func removeFromSuperview() {
    observation?.cancel()
    super.removeFromSuperview()
  }

  private func refresh() {
    titleView.update(firstName: system.firstName)
    keepInDock.isHidden = !system.offersKeepInDock
    keepInDock.on = system.keepInDock
    setUpWithDew.isHidden = !system.offersSetup
    setUpWithDew.update(on: system.setUpWithDew, pages: system.importSummary?.tabs ?? 0)
    logo.needsLayout = true
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let x: CGFloat = 34
    let w = TwinSetupMetrics.columnWidth
    let top: CGFloat = 30
    let bottom = bounds.height - 24
    let ls = logo.fittingSize
    logo.frame = CGRect(x: x, y: top + 37, width: ls.width, height: ls.height)
    let titleH = titleView.height(width: w)
    subtitle.textColor = .secondaryLabelColor
    let subH = TwinSetupText.height(subtitle, width: w)
    let dockH: CGFloat = keepInDock.isHidden ? 0 : 18 + 20
    let dewAgentH: CGFloat = setUpWithDew.isHidden ? 0 : setUpWithDew.height(width: w) + 20
    // From the bottom: the quiet action's room, Let's go, Set Up with Dew, the Dock's tick.
    let primaryY = bottom - TwinSetupMetrics.secondaryRoom - 40
    primary.frame = CGRect(x: x, y: primaryY, width: w, height: 40)
    let dewAgentY = primaryY - dewAgentH
    if !setUpWithDew.isHidden {
      setUpWithDew.frame = CGRect(x: x, y: dewAgentY, width: setUpWithDew.width(in: w), height: dewAgentH - 20)
    }
    let dockY = dewAgentY - dockH
    if !keepInDock.isHidden {
      let ks = keepInDock.intrinsicContentSize
      keepInDock.frame = CGRect(x: x, y: dockY, width: ks.width, height: 18)
    }
    // The two spacers share what's left.
    let free = max(0, dockY - logo.frame.maxY - titleH - 14 - subH)
    let titleY = logo.frame.maxY + free / 2
    titleView.frame = CGRect(x: x, y: titleY, width: w, height: titleH)
    TwinSetupText.place(subtitle, x: x, y: titleView.frame.maxY + 14, width: w, height: subH)
  }
}

/// "you’re in, <name>" on two lines, 40 pt under what's above it (its frame keeps the 40 pt, as the padded view's), with
/// the sign-in's three strokes (`SignInSpark` at 50: grape, raspberry and mandarin capsules) at its top right.
@MainActor
private final class TwinSetupWelcomeTitle: TwinSetupDecor {
  private let label = TwinLabel(labelWithString: "")
  private var strokes: [CAShapeLayer] = []
  private let size: CGFloat = 50
  private(set) var firstName: String
  private var fittedWidth: CGFloat = -1

  init(firstName: String) {
    self.firstName = firstName
    super.init(frame: .zero)
    label.maximumNumberOfLines = 2
    label.lineBreakMode = .byTruncatingTail
    label.cell?.truncatesLastVisibleLine = true
    addSubview(label)
    for color in [TwinSetupColors.grape, NSColor(srgbRed: 1, green: 0.3, blue: 0.439, alpha: 1), NSColor(srgbRed: 1, green: 0.588, blue: 0.22, alpha: 1)] {
      let stroke = TwinSetupLayers.quiet(TwinStillShapeLayer())
      stroke.fillColor = color.cgColor
      layer?.addSublayer(stroke)
      strokes.append(stroke)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    apply(width: TwinSetupMetrics.columnWidth)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func update(firstName: String) {
    guard firstName != self.firstName else { return }
    self.firstName = firstName
    fittedWidth = -1
    needsLayout = true
    superview?.needsLayout = true
  }

  private var lines: [String] { ["you’re in,", firstName] }

  /// The text set at the size that fits `width` (`minimumScaleFactor(0.6)`), at the font's own line height. Today's
  /// `.lineSpacing(-50 × 0.18)` changes nothing: SwiftUI doesn't take a negative line spacing (measured on macOS 27: the
  /// lines 57 pt apart, the brand font 50's natural 56.65), so the two lines aren't drawn closer here either.
  private func apply(width: CGFloat) {
    guard width != fittedWidth else { return }
    fittedWidth = width
    let font = TwinSetupText.fitting(lines, font: TwinSignInFonts.display(size, bold: true), width: width, minimumScale: 0.6)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    label.attributedStringValue = NSAttributedString(string: lines.joined(separator: "\n"),
                                                     attributes: [.font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor.labelColor])
    setAccessibilityLabel(lines.joined(separator: " "))
  }

  override func height(width: CGFloat) -> CGFloat {
    apply(width: width)
    return 40 + label.intrinsicContentSize.height
  }

  override func layout() {
    super.layout()
    apply(width: bounds.width)
    label.textColor = .labelColor
    let s = label.intrinsicContentSize
    let textW = min(bounds.width, max(0, s.width - 4))
    label.frame = CGRect(x: -2, y: 40, width: textW + 4, height: s.height)
    // The spark (`SignInSpark`): its 0.06 × 0.22 box at the text's top right, moved (0.22, −0.08) × size; each capsule
    // 0.06 × size wide, turned about its middle.
    let box = CGPoint(x: textW - size * 0.03 + size * 0.22, y: 40 + size * 0.11 - size * 0.08)
    let specs: [(h: CGFloat, angle: CGFloat, dx: CGFloat, dy: CGFloat)] = [(0.22, 10, -0.06, -0.04), (0.2, 55, 0.06, 0.04), (0.16, 95, 0.1, 0.2)]
    for (k, spec) in specs.enumerated() {
      let w = size * 0.06, h = size * spec.h
      let path = CGMutablePath()
      path.addRoundedRect(in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h), cornerWidth: w / 2, cornerHeight: w / 2)
      strokes[k].path = path
      strokes[k].position = CGPoint(x: box.x + size * spec.dx, y: box.y + size * spec.dy)
      strokes[k].setAffineTransform(CGAffineTransform(rotationAngle: spec.angle * .pi / 180))
    }
  }
}

/// "Set Up with Dew" (`WelcomeColumn`, `offersSetup`): the 18 pt tick at the top, 9 pt, then the command's name (13 pt)
/// and 2 pt under it "Sorts your N pages. You check it first." (12 pt grey, wrapping). Today's is a `.dewPlain` button (the
/// pointing hand); VoiceOver hears On or Off.
@MainActor
private final class TwinSetupDewAgentTick: TwinSetupButton {
  private let checkbox: TwinSetupCheckbox
  private let title = TwinSetupText.line("Set Up with Dew", font: .systemFont(ofSize: 13))
  private let detail = TwinSetupText.wrapping("", font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
  private var pages = -1

  init(on: Bool, action: @escaping () -> Void) {
    checkbox = TwinSetupCheckbox(on: on, size: 18)
    super.init(press: .plain, action: action)
    addSubview(checkbox)
    addSubview(title)
    addSubview(detail)
    setAccessibilityLabel("Set Up with Dew")
    setAccessibilityValue(on ? "On" : "Off")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  func update(on: Bool, pages: Int) {
    checkbox.on = on
    setAccessibilityValue(on ? "On" : "Off")
    guard pages != self.pages else { return }
    self.pages = pages
    detail.stringValue = "Sorts your \(pages) pages. You check it first."
    // SwiftUI joins the label's words: the name, then the line under it.
    setAccessibilityLabel("Set Up with Dew, " + detail.stringValue)
    needsLayout = true
    superview?.needsLayout = true
  }

  /// The text column's width in a column `width` wide: what's left after the tick and 9 pt.
  private func textWidth(_ width: CGFloat) -> CGFloat { max(0, width - 18 - 9) }

  /// Its own width (a button hugs its label): the tick, 9 pt, the wider of the two lines, as wrapped in `width`.
  func width(in width: CGFloat) -> CGFloat {
    let room = textWidth(width)
    let detailW = min(room, ceil(detail.sizeThatFits(NSSize(width: room + 4, height: .greatestFiniteMagnitude)).width) - 4)
    return 18 + 9 + max(min(room, TwinSetupText.size(title).width), detailW)
  }

  override func height(width: CGFloat) -> CGFloat {
    let room = textWidth(width)
    return max(18, TwinSetupText.size(title).height + 2 + TwinSetupText.height(detail, width: room))
  }

  override func layout() {
    super.layout()
    checkbox.frame = CGRect(x: 0, y: 0, width: 18, height: 18)
    title.textColor = .labelColor
    detail.textColor = .secondaryLabelColor
    let room = max(0, bounds.width - 27)
    let ts = TwinSetupText.size(title)
    TwinSetupText.place(title, x: 27, y: 0, width: min(room, ts.width))
    TwinSetupText.place(detail, x: 27, y: ts.height + 2, width: room, height: TwinSetupText.height(detail, width: room))
  }
}

/// "Keep Dew in the Dock": the 18 pt tick, 9 pt, 13 pt text; a plain button; VoiceOver hears On or Off.
@MainActor
private final class TwinSetupKeepInDock: TwinSetupButton {
  var on: Bool { didSet { checkbox.on = on; setAccessibilityValue(on ? "On" : "Off") } }
  private let checkbox: TwinSetupCheckbox
  private let label = TwinSetupText.line("Keep Dew in the Dock", font: .systemFont(ofSize: 13))

  init(on: Bool, action: @escaping () -> Void) {
    self.on = on
    checkbox = TwinSetupCheckbox(on: on, size: 18)
    super.init(press: .plain, action: action)
    addSubview(checkbox)
    addSubview(label)
    setAccessibilityLabel("Keep Dew in the Dock")
    setAccessibilityValue(on ? "On" : "Off")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize { NSSize(width: 18 + 9 + TwinSetupText.size(label).width, height: 18) }

  override func layout() {
    super.layout()
    checkbox.frame = CGRect(x: 0, y: (bounds.height - 18) / 2, width: 18, height: 18)
    label.textColor = .labelColor
    let s = TwinSetupText.size(label)
    TwinSetupText.place(label, x: 27, y: (bounds.height - s.height) / 2, width: s.width)
  }
}
