import AppKit
import DewCore

// Today's setup statics that shared code names (OnboardingSystem, SetupFlowTests), with today's values. Today's
// declare them on SwiftUI views (SetupAdDemoPage.swift, SetupBasicsPages.swift); the twin's basics steps draw with these.

/// Browse in peace's made-up page (`PreviewAdPage`): its title, rests and the burst's parts, as designed.
enum PreviewAdPage {
  static let pageTitle = "Pastéis de nata at home"
  /// How long the page shows the ad before an ad blocker that's on pops it, and how long the note stays.
  static let restBeforePop: Duration = .milliseconds(1000)
  static let noteStays: Duration = .milliseconds(1600)
  /// The text's settling after the pop, before the note shows.
  static let settle = 0.3
  /// The burst's parts, as designed (each played through `Motion.duration`).
  static let inflate = 0.8, pop = 0.06, spray = 0.42
  /// This setup's first pop has played: a later visit shows the clean page (reset by each new setup).
  @MainActor static var popped = false
  /// The post's first paragraphs (a real-looking page, not grey bars).
  static let copy = [
    "Crisp, flaky pastry and a just-set custard, scorched in spots: the tart every Lisbon café sells by the dozen. "
      + "You need a very hot oven, a little patience, and a muffin tin.",
    "Start with the pastry. Roll it thin, brush it with soft butter, then roll it up tight into a log and chill it for "
      + "an hour, so the layers stay crisp.",
  ]
}

/// One choice among a few on Search your way (`SetupWideTile`): two to a row, a name never shrunk or cut.
enum SetupWideTile {
  static let spacing: CGFloat = 10
  static let width: CGFloat = (TwinSetupMetrics.columnWidth - spacing) / 2
  static let height: CGFloat = 64
  static let fontSize: CGFloat = 13.5
  /// The room for a name: the tile less its 14 pt inset, the 22 pt icon and its 10 pt gap, and 10 pt at its end (the check
  /// sits in the corner, above the name's line).
  static let nameWidth = width - 14 - 22 - 10 - 10

  /// `title` fits a tile at its full size.
  static func fits(_ title: String) -> Bool {
    (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width <= nameWidth
  }
}

/// The AI step's lines (SetupBasicsPages.swift's `AIColumn.groups`): what each of Settings › AI's headline capabilities
/// does, in a line.
enum AIColumn {
  static let groups: [(symbol: String, title: String, detail: String)] = [
    ("bubble.left.and.text.bubble.right", "Dew Agent", "Ask questions or run tasks"),
    ("terminal", "Agents", "Work with Claude Code & Codex"),
    ("folder", "Organizing", "Names and tidies your pages"),
  ]
}

/// A setting row's detail line (`SetupRowDetail`): its size and its room.
enum SetupRowDetail {
  static let size: CGFloat = 11.5

  /// The column less the row's 12 pt insets, its 24 pt icon, three 11 pt gaps, the spacer's 6 pt and the switch (30 pt)
  /// or the chevron (22 pt).
  static func width(chevron: Bool) -> CGFloat {
    TwinSetupMetrics.columnWidth - 2 * 12 - 24 - 3 * 11 - 6 - (chevron ? 22 : 30)
  }

  /// `text` fits the line at its size.
  static func fits(_ text: String, chevron: Bool = false) -> Bool {
    (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width <= width(chevron: chevron)
  }
}

// MARK: - The parts (SetupBasicsPages.swift's)

/// A group's name over its choices (`SetupSectionLabel`): 12 pt medium grey, 8 pt under it.
@MainActor
final class TwinSetupSectionLabel: TwinSetupDecor {
  private let label: NSTextField

  init(_ text: String) {
    label = TwinSetupText.line(text, font: .systemFont(ofSize: 12, weight: .medium), color: .secondaryLabelColor)
    super.init(frame: .zero)
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { TwinSetupText.size(label).height + 8 }

  override func layout() {
    super.layout()
    label.textColor = .secondaryLabelColor
    let s = TwinSetupText.size(label)
    TwinSetupText.place(label, x: 0, y: 0, width: min(s.width, bounds.width))
  }
}

/// One choice among a few (`SetupWideTile`): its icon (22 pt) beside its name (13.5 pt semibold, one line), 10 pt apart and
/// 14 pt in, on a choice's card (12 pt corners), the picked one raised with the ring and its check (16 pt, 6 pt in, in the
/// top trailing corner).
@MainActor
final class TwinSetupWideTile: TwinSetupButton {
  var selected: Bool { didSet { if selected != oldValue { apply() } } }
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let favicon: TwinSetupFaviconView
  private let label: NSTextField
  private let radio = TwinSetupRadio(on: true, size: 16)

  init(id: String, title: String, icon: SetupPreviewSpec.Icon, selected: Bool, pick: @escaping () -> Void) {
    self.selected = selected
    favicon = TwinSetupFaviconView(icon, size: 22)
    label = TwinSetupText.line(title, font: .systemFont(ofSize: SetupWideTile.fontSize, weight: .semibold))
    super.init(press: .signIn, action: pick)
    addSubview(card)
    addSubview(favicon)
    addSubview(label)
    addSubview(radio)
    setAccessibilityLabel(title)
    E2EViewFramesTwin.tag(self, id)
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func apply() {
    card.selected = selected
    radio.isHidden = !selected
    setAccessibilitySelected(selected)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    card.frame = bounds
    label.textColor = .labelColor
    favicon.frame = CGRect(x: 14, y: (bounds.height - 22) / 2, width: 22, height: 22)
    let ls = TwinSetupText.size(label)
    let x = favicon.frame.maxX + 10
    TwinSetupText.place(label, x: x, y: (bounds.height - ls.height) / 2, width: min(ls.width, max(0, bounds.width - x)))
    radio.frame = CGRect(x: bounds.width - 6 - 16, y: 6, width: 16, height: 16)
  }
}

/// A setting across the column (`SetupSettingRow`): its icon in a 24 pt box, its name (13.5 pt semibold), over a line
/// (11.5 pt grey, one line) when it has one, then a switch, or the picked value (13 pt grey, one line) 8 pt before a
/// chevron in a faint circle when a click opens its choices; 12 pt in, 11 apart, 48 tall, on a choice's card. The whole
/// row flips the switch or opens them.
@MainActor
final class TwinSetupSettingRow: TwinSetupButton {
  struct State: Equatable {
    /// Empty: no line under the name.
    var detail: String
    var toggle: Bool?
    var symbol: String
    var symbolColor: NSColor
    /// The picked value beside the chevron (the password manager's name).
    var value: String? = nil
  }

  private let title: String
  private var state: State
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let icon: TwinSetupSymbol
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField
  private let valueLabel: NSTextField
  private let toggleSwitch: TwinSetupSwitch?
  private let chevron: TwinSetupSymbol?
  private let chevronDisc = TwinSetupLayers.quiet(CAShapeLayer())

  init(id: String, title: String, state: State, chevron: Bool = false, action: @escaping () -> Void) {
    self.title = title
    self.state = state
    icon = TwinSetupSymbol(state.symbol, pointSize: 17, weight: .medium, color: state.symbolColor, frameWidth: 24)
    titleLabel = TwinSetupText.line(title, font: .systemFont(ofSize: 13.5, weight: .semibold))
    detailLabel = TwinSetupText.line(state.detail, font: .systemFont(ofSize: SetupRowDetail.size), color: .secondaryLabelColor)
    valueLabel = TwinSetupText.line(state.value ?? "", font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
    toggleSwitch = state.toggle.map { TwinSetupSwitch(on: $0) }
    self.chevron = state.toggle == nil && chevron
      ? TwinSetupSymbol("chevron.up.chevron.down", pointSize: 10, weight: .bold, color: .secondaryLabelColor) : nil
    super.init(press: .signIn, action: action)
    addSubview(card)
    addSubview(icon)
    addSubview(titleLabel)
    addSubview(detailLabel)
    addSubview(valueLabel)
    if let toggleSwitch { addSubview(toggleSwitch) }
    if let chevronView = self.chevron {
      layer?.addSublayer(chevronDisc)
      addSubview(chevronView)
    }
    E2EViewFramesTwin.tag(self, id)
    applyAccessibility()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func applyAccessibility() {
    setAccessibilityLabel(title)
    setAccessibilityValue(state.toggle.map { $0 ? "On" : "Off" } ?? state.value ?? state.detail)
  }

  func update(_ new: State, animation: Animation?) {
    guard new != state else { return }
    state = new
    icon.name = new.symbol
    icon.color = new.symbolColor
    detailLabel.stringValue = new.detail
    valueLabel.stringValue = new.value ?? ""
    if let on = new.toggle { toggleSwitch?.update(on: on, animation: animation) }
    applyAccessibility()
    needsLayout = true
  }

  override func height(width: CGFloat) -> CGFloat { 48 }

  override func layout() {
    super.layout()
    card.frame = bounds
    icon.frame = CGRect(x: 12, y: (bounds.height - 24) / 2, width: 24, height: 24)
    var trailing = bounds.width - 12
    if let toggleSwitch {
      toggleSwitch.frame = CGRect(x: trailing - 30, y: (bounds.height - 18) / 2, width: 30, height: 18)
      trailing -= 30
    } else if let chevron {
      let disc = CGRect(x: trailing - 22, y: (bounds.height - 22) / 2, width: 22, height: 22)
      chevronDisc.path = CGPath(ellipseIn: disc, transform: nil)
      chevronDisc.fillColor = NSColor.labelColor.opacity(0.06).cgColor(in: effectiveAppearance)
      let s = chevron.intrinsicContentSize
      chevron.frame = CGRect(x: disc.midX - s.width / 2, y: disc.midY - s.height / 2, width: s.width, height: s.height)
      trailing -= 22
    }
    let x: CGFloat = 12 + 24 + 11
    let titleWidth = TwinSetupText.size(titleLabel).width
    // The picked value, 8 pt before the chevron, giving way to the name.
    let hasValue = chevron != nil && !(state.value ?? "").isEmpty
    valueLabel.isHidden = !hasValue
    if hasValue {
      valueLabel.textColor = .secondaryLabelColor
      let vs = TwinSetupText.size(valueLabel)
      let width = min(vs.width, max(0, trailing - 8 - 6 - 11 - x - titleWidth))
      TwinSetupText.place(valueLabel, x: trailing - 8 - width, y: (bounds.height - vs.height) / 2, width: width)
      trailing -= 8 + width
    }
    let room = max(0, trailing - 6 - 11 - x)
    titleLabel.textColor = .labelColor
    detailLabel.textColor = .secondaryLabelColor
    let ts = TwinSetupText.size(titleLabel), ds = TwinSetupText.size(detailLabel)
    // No line under the name: the name alone, centred.
    let hasDetail = !state.detail.isEmpty
    detailLabel.isHidden = !hasDetail
    let top = hasDetail ? (bounds.height - (ts.height + 1 + ds.height)) / 2 : (bounds.height - ts.height) / 2
    TwinSetupText.place(titleLabel, x: x, y: top, width: min(ts.width, room))
    if hasDetail { TwinSetupText.place(detailLabel, x: x, y: top + ts.height + 1, width: min(ds.width, room)) }
  }
}

/// A key as a keycap (`SetupKeycap`): 10.5 pt semibold rounded at 80 %, 5 pt either side, at least 18 × 18, on primary 7 %
/// with a 0.5 pt primary 12 % edge, 4.5 pt continuous corners.
@MainActor
final class TwinSetupKeycap: TwinSetupDecor {
  private let label: NSTextField
  private let fill = TwinSetupLayers.quiet(CAShapeLayer())

  init(_ text: String) {
    let font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
    label = TwinSetupText.line(text, font: font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: 10.5) } ?? font)
    super.init(frame: .zero)
    layer?.addSublayer(fill)
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var intrinsicContentSize: NSSize {
    let s = TwinSetupText.size(label)
    return NSSize(width: max(18, s.width + 10), height: max(18, s.height))
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    // The fill: the layer's own background in Core Animation's continuous corner (TwinShapes.fill); the outline stays on
    // the path.
    TwinShapes.fill(fill, bounds, radius: 4.5)
    fill.path = TwinShapes.continuous(bounds, radius: 4.5)
    fill.fillColor = nil
    fill.backgroundColor = NSColor.labelColor.opacity(0.07).cgColor(in: appearance)
    fill.strokeColor = NSColor.labelColor.opacity(0.12).cgColor(in: appearance)
    fill.lineWidth = 0.5
    label.textColor = NSColor.labelColor.opacity(0.8)
    let s = TwinSetupText.size(label)
    TwinSetupText.place(label, x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width)
  }
}

/// A column's content laid out top to bottom by its own code (`frames`), as the SwiftUI stacks do.
@MainActor
final class TwinSetupStack: TwinSetupBox {
  /// Each part's frame at a width, and the stack's height.
  private let frames: (CGFloat) -> (frames: [(NSView, CGRect)], height: CGFloat)

  init(parts: [NSView], frames: @escaping (CGFloat) -> (frames: [(NSView, CGRect)], height: CGFloat)) {
    self.frames = frames
    super.init(frame: .zero)
    for part in parts { addSubview(part) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func height(width: CGFloat) -> CGFloat { frames(width).height }

  override func layout() {
    super.layout()
    for (view, frame) in frames(bounds.width).frames { view.frame = frame }
  }
}

// MARK: - Search your way

/// Search your way (SetupBasicsPages.swift's `SearchColumn`; 2026-11-19: still cramped): the
/// search engines Setup offers (`SearchEngine.setupChoices`: Brave Search in Ecosia's place) as wide tiles, two to a
/// row, 10 apart. No AI switch: AI is its own step.
@MainActor
final class TwinSearchColumn: TwinSetupPageColumn {
  private let tiles: [(SearchEngine, TwinSetupWideTile)]

  /// A tile's test id: the engine's saved value, or its name for Brave Search (saved as its address).
  static func id(_ engine: SearchEngine) -> String { engine == .brave ? "brave" : engine.rawValue }

  init(app: AppState, system: OnboardingSystem) {
    let settings = system.settings
    tiles = SearchEngine.setupChoices.map { engine in
      (engine, TwinSetupWideTile(id: "setup.search.\(TwinSearchColumn.id(engine))", title: engine.displayTitle,
                                 icon: OnboardingSystem.twinIcon(for: engine), selected: settings.preferredSearchEngine == engine) {
        [weak system] in system?.setSearchEngine(engine)
      })
    }
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(app: app, system: system, title: "Search your way", subtitle: "", primary: primary)
    let views = tiles.map(\.1)
    let stack = TwinSetupStack(parts: views) { _ in
      let w = SetupWideTile.width, h = SetupWideTile.height, gap = SetupWideTile.spacing
      let frames = views.enumerated().map { k, tile in
        (tile as NSView, CGRect(x: CGFloat(k % 2) * (w + gap), y: CGFloat(k / 2) * (h + gap), width: w, height: h))
      }
      let rows = (views.count + 1) / 2
      return (frames, CGFloat(rows) * h + CGFloat(max(0, rows - 1)) * gap)
    }
    setContent(stack, animation: nil)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func readState() {
    super.readState()
    _ = system.settings.preferredSearchEngine
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    let picked = system.settings.preferredSearchEngine
    for (engine, tile) in tiles { tile.selected = picked == engine }
  }
}

// MARK: - AI

/// AI, your call (SetupBasicsPages.swift's `AIColumn`): the one switch Settings › AI has above every feature's, then
/// "What it does" 20 pt under it and Settings' groups as 44 pt rows 8 apart (a 15 pt medium grey symbol in a 24 pt box,
/// its name 13.5 pt semibold over its line 11.5 pt grey, 11 apart, 12 pt in, on a choice's card), dimmed to 45 % while
/// AI is off (ease-in-out 0.2 s at the app's length, a raw `.animation`, so not gated).
@MainActor
final class TwinAIColumn: TwinSetupPageColumn {
  private let ai: TwinSetupSettingRow
  private let groups = TwinSetupBox()
  private var shownOn: Bool?

  init(app: AppState, system: OnboardingSystem) {
    ai = TwinSetupSettingRow(id: "setup.basics.ai", title: "AI features", state: TwinAIColumn.aiState(system)) { [weak system] in
      guard let system else { return }
      system.setAI(!system.aiOn)
    }
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(app: app, system: system, title: "AI, your call", subtitle: "", primary: primary)
    let rows = AIColumn.groups.map { TwinSetupAIGroupRow(symbol: $0.symbol, title: $0.title, detail: $0.detail) }
    for row in rows { groups.addSubview(row) }
    let label = TwinSetupSectionLabel("What it does")
    let ai = self.ai, groups = self.groups
    let stack = TwinSetupStack(parts: [ai, label, groups]) { width in
      var out: [(NSView, CGRect)] = [(ai, CGRect(x: 0, y: 0, width: width, height: 48))]
      var y: CGFloat = 48 + 20
      let lh = label.height(width: width)
      out.append((label, CGRect(x: 0, y: y, width: width, height: lh)))
      y += lh
      for (k, row) in rows.enumerated() { row.frame = CGRect(x: 0, y: CGFloat(k) * (44 + 8), width: TwinSetupMetrics.columnWidth, height: 44) }
      let gh = CGFloat(rows.count) * 44 + CGFloat(max(0, rows.count - 1)) * 8
      out.append((groups, CGRect(x: 0, y: y, width: width, height: gh)))
      return (out, y + gh)
    }
    setContent(stack, animation: nil)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private static func aiState(_ system: OnboardingSystem) -> TwinSetupSettingRow.State {
    let on = system.aiOn
    return .init(detail: "", toggle: on, symbol: "slider.horizontal.3", symbolColor: on ? TwinSetupColors.fig : .secondaryLabelColor)
  }

  override func readState() {
    super.readState()
    _ = system.aiOn
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    ai.update(Self.aiState(system), animation: animation)
    let on = system.aiOn
    guard on != shownOn, let layer = groups.layer else { return }
    // `.opacity(on ? 1 : 0.45).animation(Motion.scaled(.easeInOut(duration: 0.2)), value: on)`: at once the first time.
    let animated = shownOn != nil
    shownOn = on
    TwinLayerMotion.set(layer, "opacity", to: on ? 1 : 0.45, animation: animated ? Motion.scaled(.easeInOut(duration: 0.2)) : nil, gated: false)
  }
}

/// One of the AI step's groups (`AIColumn`'s rows): what a group of Settings › AI does, read as one element.
@MainActor
final class TwinSetupAIGroupRow: TwinSetupDecor {
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let icon: TwinSetupSymbol
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField

  init(symbol: String, title: String, detail: String) {
    icon = TwinSetupSymbol(symbol, pointSize: 15, weight: .medium, color: .secondaryLabelColor, frameWidth: 24)
    titleLabel = TwinSetupText.line(title, font: .systemFont(ofSize: 13.5, weight: .semibold))
    detailLabel = TwinSetupText.line(detail, font: .systemFont(ofSize: SetupRowDetail.size), color: .secondaryLabelColor)
    super.init(frame: .zero)
    addSubview(card)
    addSubview(icon)
    addSubview(titleLabel)
    addSubview(detailLabel)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel("\(title), \(detail)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    card.frame = bounds
    icon.color = .secondaryLabelColor
    icon.frame = CGRect(x: 12, y: (bounds.height - 24) / 2, width: 24, height: 24)
    titleLabel.textColor = .labelColor
    detailLabel.textColor = .secondaryLabelColor
    let x: CGFloat = 12 + 24 + 11
    let room = max(0, bounds.width - 12 - x)
    let ts = TwinSetupText.size(titleLabel), ds = TwinSetupText.size(detailLabel)
    let top = (bounds.height - (ts.height + 1 + ds.height)) / 2
    TwinSetupText.place(titleLabel, x: x, y: top, width: min(ts.width, room))
    TwinSetupText.place(detailLabel, x: x, y: top + ts.height + 1, width: min(ds.width, room))
  }
}

// MARK: - Browse in peace

/// Browse in peace (SetupBasicsPages.swift's `BrowsingColumn`): the ad blocker's switch (off, or back to what blocked ads
/// before), Passwords (what fills them in; a click opens the choices in Dew's glass under the row, picked once it has
/// closed), and Shortcuts as two cards, Modern and Traditional, each with a new page's key.
@MainActor
final class TwinBrowsingColumn: TwinSetupPageColumn {
  private let adBlocker: TwinSetupSettingRow
  private let passwords: TwinSetupSettingRow
  private let cards: [(ShortcutMappingMode, TwinSetupShortcutCard)]
  private let passwordsMenu = TwinSetupGlassMenuPresenter()

  init(app: AppState, system: OnboardingSystem) {
    adBlocker = TwinSetupSettingRow(id: "setup.basics.adBlocker", title: "Ad blocker", state: TwinBrowsingColumn.adBlockerState(system)) { [weak system] in
      guard let system else { return }
      system.setAdBlocker(on: !system.adBlockerOn)
    }
    passwords = TwinSetupSettingRow(id: "setup.basics.passwords", title: "Passwords", state: TwinBrowsingColumn.passwordsState(system), chevron: true) {}
    cards = [ShortcutMappingMode.modern, .traditional].map { mode in
      (mode, TwinSetupShortcutCard(mode: mode, on: system.settings.shortcutMappingMode == mode) { [weak system] in system?.setShortcutMode(mode) })
    }
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(app: app, system: system, title: "Browse in peace", subtitle: "", primary: primary)
    passwords.action = { [weak self] in
      guard let self else { return }
      self.passwordsMenu.toggle(id: "setup.passwordsMenu", choices: Self.passwordChoices(self.system), under: self.passwords)
    }
    let label = TwinSetupSectionLabel("Shortcuts")
    let ad = adBlocker, pw = passwords, cardViews = cards.map(\.1)
    let stack = TwinSetupStack(parts: [ad, pw, label] + cardViews) { width in
      var out: [(NSView, CGRect)] = [(ad, CGRect(x: 0, y: 0, width: width, height: 48))]
      var y: CGFloat = 48 + 16
      out.append((pw, CGRect(x: 0, y: y, width: width, height: 48)))
      y += 48 + 22
      let lh = label.height(width: width)
      out.append((label, CGRect(x: 0, y: y, width: width, height: lh)))
      y += lh
      let cw = (TwinSetupMetrics.columnWidth - 10) / 2
      let ch = cardViews.map { $0.height(width: cw) }.max() ?? 0
      for (k, card) in cardViews.enumerated() { out.append((card, CGRect(x: CGFloat(k) * (cw + 10), y: y, width: cw, height: ch))) }
      return (out, y + ch)
    }
    setContent(stack, animation: nil)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// `.onAppear { system.adBlockerStartsOff() }`: the step starts with the blocker off, once a setup
  /// (so they have the time to see the ad go away when they turn it on).
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { system.adBlockerStartsOff() }
  }

  private static func adBlockerState(_ system: OnboardingSystem) -> TwinSetupSettingRow.State {
    let on = system.adBlockerOn
    return .init(detail: "", toggle: on, symbol: on ? "checkmark.shield" : "shield.slash", symbolColor: on ? .systemGreen : .secondaryLabelColor)
  }

  private static func passwordsState(_ system: OnboardingSystem) -> TwinSetupSettingRow.State {
    let provider = system.extensionDefaults
    // An extension not installed yet installs quietly behind the setup, with no store page (`DefaultExtensionInstalls`):
    // the row shows the pick at once, as it will once it's in (Dew Keychain fills meanwhile).
    let current = provider?.shownDefault(.passwordManager) ?? ExtensionDefaults.builtIn
    let name = provider?.passwordManagerChoices.first { $0.id == current }?.title
    // What fills them in, beside the chevron (`SetupPasswordsRow.value`).
    let value: String
    switch current {
    case ExtensionDefaults.builtIn: value = "Dew Keychain"
    case ExtensionDefaults.off: value = "Off"
    default: value = name ?? "Extension"
    }
    let off = current == ExtensionDefaults.off
    return .init(detail: "", toggle: nil, symbol: off ? "key.slash" : "key", symbolColor: off ? .secondaryLabelColor : .accentMain,
                 value: value)
  }

  private static func passwordChoices(_ system: OnboardingSystem) -> [TwinSetupGlassMenu.Choice] {
    guard let provider = system.extensionDefaults else { return [] }
    let current = provider.shownDefault(.passwordManager)
    return provider.passwordManagerChoices.map { choice in
      let builtIn = choice.id == ExtensionDefaults.builtIn
      return TwinSetupGlassMenu.Choice(id: choice.id, title: choice.title, subtitle: nil,
                                       icon: builtIn ? nil : choice.icon, logo: builtIn, selected: choice.id == current) {
        provider.setDefaultInSetup(choice.id, kind: .passwordManager)
      }
    }
  }

  override func readState() {
    super.readState()
    _ = Self.adBlockerState(system)
    _ = Self.passwordsState(system)
    _ = system.settings.shortcutMappingMode
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    adBlocker.update(Self.adBlockerState(system), animation: animation)
    passwords.update(Self.passwordsState(system), animation: animation)
    for (mode, card) in cards { card.on = system.settings.shortcutMappingMode == mode }
  }

  override func removeFromSuperview() {
    passwordsMenu.close()
    super.removeFromSuperview()
  }
}

/// A shortcut mode's card on Browse in peace: its name (13.5 pt semibold) over a new page's keys as keycaps with "New
/// page" (11.5 pt grey, 3 pt after them); 10 pt in, 6 apart, on a choice's card (12 pt corners), the picked one with its
/// check (16 pt, 8 pt in).
@MainActor
final class TwinSetupShortcutCard: TwinSetupButton {
  var on: Bool { didSet { if on != oldValue { apply() } } }
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let title: NSTextField
  private let keycaps: [TwinSetupKeycap]
  private let does: NSTextField
  private let radio = TwinSetupRadio(on: true, size: 16)

  init(mode: ShortcutMappingMode, on: Bool, pick: @escaping () -> Void) {
    self.on = on
    title = TwinSetupText.line(mode.title, font: .systemFont(ofSize: 13.5, weight: .semibold))
    keycaps = SetupShortcutExample.keys(mode).map { TwinSetupKeycap($0) }
    does = TwinSetupText.line(SetupShortcutExample.does, font: .systemFont(ofSize: 11.5), color: .secondaryLabelColor)
    super.init(press: .signIn, action: pick)
    addSubview(card)
    for view in [title, does] as [NSView] { addSubview(view) }
    for keycap in keycaps { addSubview(keycap) }
    addSubview(radio)
    setAccessibilityLabel(mode.title)
    E2EViewFramesTwin.tag(self, "setup.shortcuts.\(mode.rawValue)")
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

  override func height(width: CGFloat) -> CGFloat {
    10 + TwinSetupText.size(title).height + 6 + 18 + 10
  }

  override func layout() {
    super.layout()
    card.frame = bounds
    title.textColor = .labelColor
    does.textColor = .secondaryLabelColor
    let room = bounds.width - 20
    let ts = TwinSetupText.size(title)
    TwinSetupText.place(title, x: 10, y: 10, width: min(ts.width, room))
    var x: CGFloat = 10
    let keysY = 10 + ts.height + 6
    for keycap in keycaps {
      let s = keycap.intrinsicContentSize
      keycap.frame = CGRect(x: x, y: keysY, width: s.width, height: 18)
      x += s.width + 4
    }
    let ds = TwinSetupText.size(does)
    TwinSetupText.place(does, x: x - 4 + 3 + 4, y: keysY + (18 - ds.height) / 2, width: min(ds.width, max(0, bounds.width - 10 - x - 3)))
    radio.frame = CGRect(x: bounds.width - 8 - 16, y: 8, width: 16, height: 16)
  }
}

// MARK: - Dew's glass menu

/// A setup menu in Dew's glass (`SetupGlassMenu`), not AppKit's: the choices as rows with their icons, the current one
/// ticked; the pointer or ↑ ↓ light a row, Return, Space or a click picks it, Esc closes. 280 pt wide, 6 pt in, rows 2 apart,
/// at most six rows high (it scrolls past that).
@MainActor
final class TwinSetupGlassMenu: NSView {
  struct Choice {
    let id: String
    let title: String
    var subtitle: String?
    var icon: IconSpec?
    var logo = false
    let selected: Bool
    let pick: () -> Void
  }

  static let width: CGFloat = 280
  private let id: String
  private let choices: [Choice]
  /// The row's pick, handed back to run once the menu has gone.
  private let picked: (@escaping () -> Void) -> Void
  private var rows: [Row] = []
  private let scroll = NSScrollView()
  private let document = TwinFlippedView()
  private var lit: Int? { didSet { if lit != oldValue { for (k, row) in rows.enumerated() { row.lit = k == lit } } } }

  init(id: String, choices: [Choice], picked: @escaping (@escaping () -> Void) -> Void) {
    self.id = id
    self.choices = choices
    self.picked = picked
    super.init(frame: .zero)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = document
    addSubview(scroll)
    for (k, choice) in choices.enumerated() {
      let row = Row(menuID: id, choice: choice) { [weak self] in self?.pick(k) }
      row.onHover = { [weak self] in self?.lit = k }
      document.addSubview(row)
      rows.append(row)
    }
    lit = choices.firstIndex(where: \.selected)
    for (k, row) in rows.enumerated() { row.lit = k == lit }
    setAccessibilityElement(true)
    setAccessibilityRole(.menu)
    E2EViewFramesTwin.tag(self, id)
    frame.size = fittingSize
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  private var contentHeight: CGFloat {
    12 + rows.map(\.height).reduce(0, +) + CGFloat(max(0, rows.count - 1)) * 2
  }

  override var fittingSize: NSSize { NSSize(width: Self.width, height: min(contentHeight, 6 * 40 + 12)) }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    document.frame = CGRect(x: 0, y: 0, width: bounds.width, height: contentHeight)
    var y: CGFloat = 6
    for row in rows {
      row.frame = CGRect(x: 6, y: y, width: bounds.width - 12, height: row.height)
      y += row.height + 2
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { DispatchQueue.main.async { [weak self] in self?.window?.makeFirstResponder(self) } }
  }

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 125: move(1)
    case 126: move(-1)
    case 36, 76, 49: if let lit { pick(lit) }
    case 53: picked {}
    default: super.keyDown(with: event)
    }
  }

  private func move(_ step: Int) {
    guard !rows.isEmpty else { return }
    lit = lit.map { min(max(0, $0 + step), rows.count - 1) } ?? (step > 0 ? 0 : rows.count - 1)
  }

  private func pick(_ index: Int) { picked(choices[index].pick) }

  /// A row: its icon (Dew's logo, or the choice's, in 18 pt), its name (13 pt medium) over its subtitle (11 pt grey), the
  /// tick (11 pt bold, the accent) when it's the current one; 9 pt in, 32 tall (40 with a subtitle), lit at primary 8 %.
  @MainActor
  final class Row: TwinSetupButton {
    let height: CGFloat
    var lit = false { didSet { if lit != oldValue { applyLit() } } }
    var onHover: (() -> Void)?
    private let fill = TwinSetupLayers.quiet(CALayer())
    private let iconLayer = TwinSetupLayers.quiet(TwinStillLayer())
    private let iconSpec: IconSpec?
    private let logo: Bool
    private let titleLabel: NSTextField
    private let subtitleLabel: NSTextField?
    private let tick: TwinSetupSymbol?
    private var tracking: NSTrackingArea?

    init(menuID: String, choice: Choice, action: @escaping () -> Void) {
      height = choice.subtitle == nil ? 32 : 40
      iconSpec = choice.icon
      logo = choice.logo
      titleLabel = TwinSetupText.line(choice.title, font: .systemFont(ofSize: 13, weight: .medium))
      subtitleLabel = choice.subtitle.map { TwinSetupText.line($0, font: .systemFont(ofSize: 11), color: .secondaryLabelColor) }
      tick = choice.selected ? TwinSetupSymbol("checkmark", pointSize: 11, weight: .bold, color: .accentMain) : nil
      super.init(press: .plain, action: action)
      layer?.addSublayer(fill)
      layer?.addSublayer(iconLayer)
      iconLayer.contentsGravity = .resizeAspect
      addSubview(titleLabel)
      if let subtitleLabel { addSubview(subtitleLabel) }
      if let tick { addSubview(tick) }
      setAccessibilityLabel(choice.title)
      setAccessibilitySelected(choice.selected)
      E2EViewFramesTwin.tag(self, "\(menuID).\(choice.id)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — lights the row
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — lights the row
    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      onHover?()
    }

    private func applyLit() {
      let color = NSColor.labelColor.opacity(lit ? 0.08 : 0).cgColor(in: effectiveAppearance)
      TwinLayerMotion.replace(fill, "fillColor", to: color, animation: AnimationPolicy.app(.easeOut(duration: 0.1)))
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      TwinShapes.fill(fill, bounds, radius: Metrics.tabRowCornerRadius - 2)
      fill.backgroundColor = NSColor.labelColor.opacity(lit ? 0.08 : 0).cgColor(in: appearance)
      let box = CGRect(x: 9, y: (bounds.height - 18) / 2, width: 18, height: 18)
      iconLayer.frame = box
      let scale = window?.backingScaleFactor ?? 2
      if logo {
        TwinSymbols.clear(iconLayer); iconLayer.contents = TwinSetupLogo.image()
      } else if let iconSpec, let drawn = TwinIconGlyph.draw(iconSpec, .init(color: nil, fontSize: 14, size: 18, height: 18), cache: nil,
                                                             offline: false, appearance: appearance, scale: scale) {
        drawn.apply(to: iconLayer)
        iconLayer.frame = drawn.frame.offsetBy(dx: box.minX, dy: box.minY)
      } else {
        TwinSymbols.clear(iconLayer); iconLayer.contents = nil
      }
      let x = box.maxX + 10
      var trailing = bounds.width - 9
      if let tick {
        let s = tick.intrinsicContentSize
        tick.frame = CGRect(x: trailing - s.width, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        trailing -= s.width + 8
      }
      let room = max(0, trailing - x)
      titleLabel.textColor = .labelColor
      let ts = TwinSetupText.size(titleLabel)
      if let subtitleLabel {
        subtitleLabel.textColor = .secondaryLabelColor
        let ss = TwinSetupText.size(subtitleLabel)
        let top = (bounds.height - ts.height - ss.height) / 2
        TwinSetupText.place(titleLabel, x: x, y: top, width: min(ts.width, room))
        TwinSetupText.place(subtitleLabel, x: x, y: top + ts.height, width: min(ss.width, room))
      } else {
        TwinSetupText.place(titleLabel, x: x, y: (bounds.height - ts.height) / 2, width: min(ts.width, room))
      }
    }
  }
}

/// A view whose origin is its top left.
final class TwinFlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// Shows a `TwinSetupGlassMenu` in Dew's own popover under a row (`dewPopover(arrowEdge: .bottom)`): a second click on the
/// row closes it; a pick runs once the popover has closed, so what it opens (an extension's Web Store page) has nothing
/// over it.
@MainActor
final class TwinSetupGlassMenuPresenter: NSObject, NSPopoverDelegate {
  private var popover: DewPopover?
  private var pending: (() -> Void)?

  func toggle(id: String, choices: [TwinSetupGlassMenu.Choice], under anchor: NSView) {
    if popover != nil { close(); return }
    guard !choices.isEmpty else { return }
    let menu = TwinSetupGlassMenu(id: id, choices: choices) { [weak self] pick in
      self?.pending = pick
      self?.popover?.close()
    }
    menu.frame = CGRect(origin: .zero, size: menu.fittingSize)
    // On the frame's frost in the window's theme (Setup shows in the main window), as today's `dewPopover` gives content
    // with no fill of its own (`DewPopoverFallbackFill`).
    let controller = NSViewController()
    controller.view = DewPopoverFallbackFill(menu, app: (NSApp.delegate as? AppDelegate)?.appState)
    let popover = DewPopover()
    popover.behavior = .transient
    popover.contentViewController = controller
    popover.contentSize = menu.fittingSize
    popover.delegate = self
    self.popover = popover
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: anchor.isFlipped ? .maxY : .minY)
  }

  func close() { popover?.close() }

  func popoverDidClose(_ notification: Notification) {
    popover = nil
    let pick = pending
    pending = nil
    pick?()
  }
}

// MARK: - Pick your icon

/// Pick your icon (SetupPages.swift's `AppIconColumn`): Settings' App icon choices as 96 × 92 tiles, three to a row 11
/// apart, each the icon (58 pt, its Dark one in Dark) over its name (12.5 pt semibold), 4 pt apart; picked, it's on the
/// Dock at once.
@MainActor
final class TwinAppIconColumn: TwinSetupPageColumn {
  private let tiles: [(AppIconController.Choice, TwinSetupAppIconTile)]

  init(app: AppState, system: OnboardingSystem) {
    tiles = AppIconController.Choice.allCases.map { choice in
      (choice, TwinSetupAppIconTile(choice: choice, on: system.appIcon == choice) { [weak system] in system?.appIcon = choice })
    }
    let primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    super.init(app: app, system: system, title: "Pick your icon", subtitle: "",
               primary: primary)
    let views = tiles.map(\.1)
    let stack = TwinSetupStack(parts: views) { _ in
      let frames = views.enumerated().map { k, tile in
        (tile as NSView, CGRect(x: CGFloat(k % 3) * (96 + 11), y: CGFloat(k / 3) * (92 + 11), width: 96, height: 92))
      }
      let rows = (views.count + 2) / 3
      return (frames, CGFloat(rows) * 92 + CGFloat(max(0, rows - 1)) * 11)
    }
    setContent(stack, animation: nil)
    start()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func readState() {
    super.readState()
    _ = system.appIcon
  }

  override func refresh(animation: Animation?) {
    super.refresh(animation: animation)
    for (choice, tile) in tiles { tile.on = system.appIcon == choice }
  }
}

/// An app icon's tile (`AppIconColumn.tile`).
@MainActor
final class TwinSetupAppIconTile: TwinSetupButton {
  var on: Bool { didSet { if on != oldValue { apply() } } }
  private let choice: AppIconController.Choice
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  private let picture = TwinSetupLayers.quiet(TwinStillLayer())
  private let title: NSTextField
  private let radio = TwinSetupRadio(on: true, size: 14)

  init(choice: AppIconController.Choice, on: Bool, pick: @escaping () -> Void) {
    self.choice = choice
    self.on = on
    title = TwinSetupText.line(choice.title, font: .systemFont(ofSize: 12.5, weight: .semibold))
    super.init(press: .signIn, action: pick)
    addSubview(card)
    picture.contentsGravity = .resize
    picture.minificationFilter = .trilinear
    // Over the card (a subview, whose layer AppKit keeps in the subviews' order among this view's sublayers): under it, the
    // card's fill (white at 85 % picked, in light) washed the icons out.
    picture.zPosition = 1
    layer?.addSublayer(picture)
    addSubview(title)
    addSubview(radio)
    setAccessibilityLabel("\(choice.title) app icon")
    E2EViewFramesTwin.tag(self, "setup.appIcon.\(choice.rawValue)")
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

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    card.frame = bounds
    title.textColor = .labelColor
    let ts = TwinSetupText.size(title)
    let top = (bounds.height - (58 + 4 + ts.height)) / 2
    picture.frame = CGRect(x: (bounds.width - 58) / 2, y: top, width: 58, height: 58)
    picture.contents = choice.image(dark: isDark)
    let tw = min(ts.width, bounds.width - 8)
    TwinSetupText.place(title, x: (bounds.width - tw) / 2, y: top + 58 + 4, width: tw)
    radio.frame = CGRect(x: bounds.width - 5 - 14, y: 5, width: 14, height: 14)
  }
}

// MARK: - Look: Personal

/// Personal's tile on Pick your look (SetupPages.swift's `LookColumn.personalTile`): the app small in the Custom theme's
/// colours, its name with the tick when it's the one, a line under it, and a chevron, as it opens the picker; 310 × 89,
/// 10 pt in, 14 apart, on a choice's card.
@MainActor
final class TwinSetupPersonalTile: TwinSetupButton {
  private var on = false
  private let card = TwinSetupSelectableCard(selected: false, cornerRadius: 12)
  let thumbnail: TwinSetupLookThumbnail
  private let titleLabel: NSTextField
  private let detailLabel: NSTextField
  private let radio = TwinSetupRadio(on: true, size: 16)
  private let chevron = TwinSetupSymbol("chevron.right", pointSize: 12, weight: .semibold, color: .secondaryLabelColor)

  init(app: AppState, spec: SetupPreviewSpec, magicTint: NSColor, action: @escaping () -> Void) {
    thumbnail = TwinSetupLookThumbnail(app: app, look: .custom, spec: spec, magicTint: magicTint)
    titleLabel = TwinSetupText.line(ColorSchemeSetting.custom.title, font: .systemFont(ofSize: 13.5, weight: .semibold))
    detailLabel = TwinSetupText.line("Your own colors", font: .systemFont(ofSize: 11), color: .secondaryLabelColor)
    super.init(press: .signIn, action: action)
    addSubview(card)
    addSubview(thumbnail)
    addSubview(titleLabel)
    addSubview(detailLabel)
    addSubview(radio)
    addSubview(chevron)
    radio.isHidden = true
    setAccessibilityLabel(ColorSchemeSetting.custom.title)
    E2EViewFramesTwin.tag(self, "setup.look.custom")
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
    thumbnail.frame = CGRect(x: inner.minX, y: (bounds.height - ts.height) / 2, width: ts.width, height: ts.height)
    let cs = chevron.intrinsicContentSize
    chevron.frame = CGRect(x: inner.maxX - cs.width, y: (bounds.height - cs.height) / 2, width: cs.width, height: cs.height)
    let x = thumbnail.frame.maxX + 14
    let room = max(0, chevron.frame.minX - 8 - x)
    titleLabel.textColor = .labelColor
    let tsz = TwinSetupText.size(titleLabel)
    // One line (`.lineLimit(1)`).
    let dsz = TwinSetupText.size(detailLabel)
    let dh = dsz.height
    let rowH = max(tsz.height, on ? 16 : 0)
    let top = (bounds.height - (rowH + 2 + dh)) / 2
    TwinSetupText.place(titleLabel, x: x, y: top + (rowH - tsz.height) / 2, width: min(tsz.width, room))
    radio.frame = CGRect(x: x + min(tsz.width, room) + 6, y: top + (rowH - 16) / 2, width: 16, height: 16)
    TwinSetupText.place(detailLabel, x: x, y: top + rowH + 2, width: min(dsz.width, room), height: dh)
  }
}

/// Personal picked (SetupPages.swift's `PersonalLookColumn`): the theme picker in the column on its own glass, scaled to
/// fit the room, the app on the right in the colours as they
/// change; Continue, and See the other looks back to the tiles.
@MainActor
final class TwinPersonalLookColumn: TwinSetupBox, TwinSetupLeavable {
  private let system: OnboardingSystem
  private let header: TwinSetupStepHeader
  private let panelShadow = TwinCardShadow(style: .glassPanel)
  private let panel = TwinSetupClip()
  private let glass: TwinPanelGlass
  private let picker: TwinThemePickerView
  private let primary: TwinSetupPrimaryButton
  private let secondary: TwinSetupSecondaryButton
  private var observation: TwinObservation?
  var isLeaving = false

  init(app: AppState, system: OnboardingSystem) {
    self.system = system
    let model = system.model
    header = TwinSetupStepHeader(step: model.step, count: model.stepCount, canGoBack: model.canGoBack && !system.askingForDefault,
                                 showsBack: model.showsBack) { [weak system] in system?.goBack() }
    glass = TwinPanelGlass(app: app)
    picker = TwinThemePickerView(app: app)
    primary = TwinSetupPrimaryButton(title: "Continue") { [weak system] in
      guard let system else { return }
      Task { await system.model.next() }
    }
    secondary = TwinSetupSecondaryButton(title: "See the other looks", id: "setup.look.others") { [weak system] in system?.closeCustomTheme() }
    super.init(frame: .zero)
    addSubview(header)
    addSubview(panelShadow)
    glass.cornerRadius = TwinThemePickerPanel.cornerRadius
    glass.rimInset = 0
    panel.wantsLayer = true
    panel.layer?.cornerRadius = TwinThemePickerPanel.cornerRadius
    panel.layer?.cornerCurve = .continuous
    panel.layer?.masksToBounds = true
    panel.addSubview(glass)
    panel.addSubview(picker)
    addSubview(panel)
    addSubview(primary)
    addSubview(secondary)
    E2EViewFramesTwin.tag(panel, "setup.look.picker")
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      let model = self.system.model
      _ = model.step
      _ = model.stepCount
      _ = model.canGoBack
      _ = model.showsBack
    }, changed: { [weak self] motion in
      guard let self else { return }
      let model = self.system.model
      self.header.update(step: model.step, count: model.stepCount, canGoBack: model.canGoBack && !self.system.askingForDefault,
                         showsBack: model.showsBack, animation: motion)
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { isLeaving ? nil : super.hitTest(point) }

  override func removeFromSuperview() {
    observation?.cancel()
    super.removeFromSuperview()
  }

  override func layout() {
    super.layout()
    let x: CGFloat = 34, w = TwinSetupMetrics.columnWidth
    header.frame = CGRect(x: x, y: 30 + 26, width: w, height: 26)
    let secondaryY = bounds.height - 24 - 30
    secondary.frame = CGRect(x: x, y: secondaryY, width: w, height: 30)
    primary.frame = CGRect(x: x, y: secondaryY - 4 - 40, width: w, height: 40)
    // The room between the header and Continue (16 pt under the header, 14 over Continue).
    let room = CGRect(x: x, y: header.frame.maxY + 16, width: w, height: max(0, primary.frame.minY - 14 - header.frame.maxY - 16))
    // The picker with its own margins (`TwinThemePickerView.size`), scaled down as a whole to fit the room, as the
    // window's panel scales it in a short window.
    let natural = TwinThemePickerView.size
    let scale = min(1, room.height / natural.height, room.width / natural.width)
    let frame = CGRect(x: room.minX + (room.width - natural.width * scale) / 2, y: room.minY, width: natural.width * scale,
                       height: natural.height * scale)
    panel.frame = frame
    panel.bounds = CGRect(origin: .zero, size: natural)
    glass.frame = panel.bounds
    picker.frame = panel.bounds
    panelShadow.frame = frame
    panelShadow.show([TwinCardShadow.Card(rect: CGRect(origin: .zero, size: frame.size), cornerRadius: TwinThemePickerPanel.cornerRadius,
                                     coverRadius: TwinThemePickerPanel.cornerRadius)], animation: nil)
  }
}

/// A flipped view that clips (the Personal picker's glass panel).
final class TwinSetupClip: NSView {
  override var isFlipped: Bool { true }
}
