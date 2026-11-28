import AppKit
import DewCore

/// A row of a `TwinSettingsListPage`'s card: its height at a width.
@MainActor
protocol TwinListRow: NSView {
  func height(width: CGFloat) -> CGFloat
}

/// A list row drawn in the accent (`TwinSelectableRow`, `TwinTweakRow`): the page hands it the accent after each build and
/// on each change of it, so the row isn't made again for a new accent (Magic following the page in front made every row
/// again, a tweak's switch under a press too). The row doesn't read the palette as it's made: a read inside the page's
/// build made the accent part of what builds it.
@MainActor
protocol TwinAccentedRow: AnyObject {
  var accent: NSColor { get set }
}

/// A page of things to find, pick and remove (`SettingsListPage`, in AppKit: Websites › Data, AI › Agent access,
/// Tweaks): a grey intro line, a search field with a menu beside it, the list in one card that fills the page and
/// scrolls inside, and one action at the bottom right, which works on what's picked or, with nothing picked, on all
/// of it. Built again from `build` whenever what it reads changes, or the search does.
@MainActor
final class TwinSettingsListPage: NSView {
  enum ListState {
    case loading
    /// Nothing to list: why, centred where the list would be.
    case empty(String)
    case rows
  }

  struct Content {
    var intro: String
    var state: ListState
    var actionTitle: String
    var actionID: String
    var action: () -> Void
    var menu: TwinSettingsMenuButton.Model
    var rows: [TwinListRow]
    /// `showsActionWhenEmpty`: the action stays with nothing listed too (Data's "Clear all website data" with no search).
    var showsActionWhenEmpty = false
    /// `.disabled(actionDisabled)`: the action at half strength, without hover or click (Data's, loading or clearing).
    var actionDisabled = false
    /// A grey line over the page, 5 pt above it (`WebsiteDataManagerView`'s VStack: "This Chromium engine lists cookies
    /// only…"): its words and its E2E anchor.
    var notice: (text: String, id: String)?
  }

  private let app: AppState
  private let build: (TwinSettingsListPage) -> Content
  private let back: TwinBackLink?
  private let intro = TwinWrapLabel(wrappingLabelWithString: "")
  private let search: TwinPrefSearchField
  let menuButton: TwinSettingsMenuButton
  private let empty = TwinLabel(labelWithString: "")
  private let loading = TwinLoadingText(text: "loading")
  private let scroll = NSScrollView()
  private let column = TwinSettingsPage.Flipped()
  private let card = TwinStillLayer()
  private let edge = TwinStillShapeLayer()
  private var rows: [TwinListRow] = []
  private var hairlines: [CALayer] = []
  private let actionButton = TwinStandardButton()
  private let actionLabel = TwinLabel(labelWithString: "")
  private var action: (() -> Void)?
  private var state: ListState = .loading
  private var showsActionWhenEmpty = false
  private var actionDisabled = false
  /// `Content.notice`'s line (hidden without one).
  private let notice = TwinWrapLabel(wrappingLabelWithString: "")
  private var observation: TwinObservation?
  /// The accent, apart from what builds the rows (`TwinAccentedRow`).
  private var accentObservation: TwinObservation?
  private var content: Content?

  var searchText: String { search.text }

  /// In a sheet over Settings (`settingsInSheet`): no intro (the sheet's subtitle), the search field and menu as the card's
  /// top row over a hairline, the list (or why there's nothing) under them in the same card.
  private let inSheet: Bool
  private let topHairline = TwinStillLayer()

  /// `back`: the title and action of the link above the page (`SettingsBackLink`), 8 pt over it. `inSheet`: in a sheet.
  init(app: AppState, placeholder: String, back: (title: String, id: String, action: () -> Void)? = nil, inSheet: Bool = false,
       build: @escaping (TwinSettingsListPage) -> Content) {
    self.app = app
    self.build = build
    self.inSheet = inSheet
    self.back = back.map { TwinBackLink(title: $0.title, id: $0.id, action: $0.action) }
    search = TwinPrefSearchField(app: app, placeholder: placeholder)
    menuButton = TwinSettingsMenuButton(app: app)
    super.init(frame: .zero)
    search.compact = inSheet
    menuButton.inSheet = inSheet
    wantsLayer = true
    if let b = self.back { addSubview(b) }
    intro.font = TwinSettings.subtitleFont
    addSubview(intro)
    notice.font = TwinSettings.subtitleFont
    notice.isHidden = true
    addSubview(notice)
    search.changed = { [weak self] in self?.reload() }
    addSubview(search)
    addSubview(menuButton)
    empty.font = TwinSettings.titleFont
    empty.alignment = .center
    addSubview(empty)
    addSubview(loading)
    card.cornerRadius = 10
    card.cornerCurve = .continuous
    layer?.addSublayer(card)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = column
    scroll.wantsLayer = true
    scroll.layer?.cornerRadius = 10
    scroll.layer?.cornerCurve = .continuous
    scroll.layer?.masksToBounds = true
    addSubview(scroll)
    edge.fillColor = nil
    edge.lineWidth = 1
    layer?.addSublayer(edge)
    topHairline.isHidden = !inSheet
    layer?.addSublayer(topHairline)
    intro.isHidden = inSheet
    actionLabel.font = TwinSettings.titleFont
    actionButton.content.addSubview(actionLabel)
    actionButton.action = { [weak self] in self?.action?() }
    addSubview(actionButton)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      self.content = self.build(self)
    }, changed: { [weak self] _ in self?.show() })
    accentObservation = TwinObservation(value: { [weak app] in app?.palette.accent }, changed: { [weak self] _ in self?.takeAccent() })
    show()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The accent now, on each row drawn in it, where it is.
  private func takeAccent() {
    let accent = app.palette.accent
    for row in rows { (row as? TwinAccentedRow)?.accent = accent }
  }

  func reload() {
    content = build(self)
    show()
  }

  private func show() {
    guard let content else { return }
    intro.stringValue = content.intro
    state = content.state
    action = content.action
    showsActionWhenEmpty = content.showsActionWhenEmpty
    actionDisabled = content.actionDisabled
    actionButton.isEnabled = !content.actionDisabled
    notice.stringValue = content.notice?.text ?? ""
    notice.isHidden = content.notice == nil
    if let id = content.notice?.id {
      TwinAccessibility.setIdentifier(id, on: notice)
      E2EViewFramesTwin.tag(notice, id)
    }
    menuButton.model = content.menu
    let old = actionLabel.stringValue
    actionLabel.stringValue = content.actionTitle
    actionButton.setAccessibilityLabel(content.actionTitle)
    actionButton.setAccessibilityIdentifier("preferences.button.\(content.actionID)")
    E2EViewFramesTwin.tag(actionButton, "preferences.button.\(content.actionID)")
    for r in rows { r.removeFromSuperview() }
    for h in hairlines { h.removeFromSuperlayer() }
    rows = content.rows
    takeAccent()
    hairlines = []
    for r in rows { column.addSubview(r) }
    for _ in rows.dropFirst() {
      let line = TwinStillLayer()
      column.layer?.addSublayer(line)
      hairlines.append(line)
    }
    column.wantsLayer = true
    if case let .empty(text) = state { empty.stringValue = text }
    loading.isHidden = { if case .loading = state { return false } else { return true } }()
    if case .loading = state { loading.start() } else { loading.stop() }
    // The action's width springs to its new title (`.animationWrapper(.interactiveSpring(), value: actionTitle)`).
    layoutAction(animated: !old.isEmpty && old != content.actionTitle)
    needsLayout = true
  }

  private var actionSize: CGSize {
    let ls = actionLabel.intrinsicContentSize
    return CGSize(width: ls.width - 4 + 8 + 20, height: ls.height + 4)
  }

  private func layoutAction(animated: Bool) {
    let s = actionSize
    let frame = CGRect(x: bounds.width - s.width, y: bounds.height - (inSheet ? 0 : 10) - s.height, width: s.width, height: s.height)
    TwinLayerMotion.set(actionButton, frame: frame, animation: animated ? AnimationPolicy.app(.interactiveSpring()) : nil)
    let ls = actionLabel.intrinsicContentSize
    actionLabel.frame = CGRect(x: (s.width - ls.width) / 2, y: (s.height - ls.height) / 2, width: ls.width, height: ls.height)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let width = bounds.width
    var y: CGFloat = 0
    if let back {
      let bs = back.fittingSize
      back.frame = CGRect(x: 0, y: 0, width: bs.width, height: bs.height)
      y = bs.height + 8
    }
    // The notice over the page (secondary, wrapping), 5 pt above it.
    if !notice.isHidden {
      notice.textColor = .secondaryLabelColor
      let nh = ceil(notice.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
      notice.frame = CGRect(x: -2, y: y, width: width + 4, height: nh)
      y += nh + 5
    }
    var cardTop = y
    if inSheet {
      // The card's top row: the search field and the menu, 8 pt apart, 14 × 10 pt in, a hairline under it.
      let fs = search.fittingSize
      let ms = menuButton.fittingSize
      let lineHeight = max(fs.height, ms.height)
      menuButton.frame = CGRect(x: width - 14 - ms.width, y: y + 10 + (lineHeight - ms.height) / 2, width: ms.width, height: ms.height)
      search.frame = CGRect(x: 14, y: y + 10 + (lineHeight - fs.height) / 2, width: max(0, menuButton.frame.minX - 8 - 14), height: fs.height)
      y += 10 + lineHeight + 10
      topHairline.frame = CGRect(x: 14, y: y, width: width - 28, height: 1)
      topHairline.backgroundColor = NSColor.labelColor.opacity(0.07).cgColor(in: appearance)
      y += 1
    } else {
      // The intro, 6 pt above and below, 14 pt in; then 5 pt.
      intro.textColor = TwinSettings.secondaryText
      let ih = ceil(intro.sizeThatFits(NSSize(width: width - 28 + 4, height: .greatestFiniteMagnitude)).height)
      intro.frame = CGRect(x: 14 - 2, y: y + 6, width: width - 28 + 4, height: ih)
      y += 6 + ih + 6 + 5
      // The search field and the menu (32 pt), on one baseline, 5 pt apart; 10 pt over the list.
      let fs = search.fittingSize
      let ms = menuButton.fittingSize
      let lineHeight = max(fs.height, ms.height)
      menuButton.frame = CGRect(x: width - ms.width, y: y + (lineHeight - ms.height) / 2, width: ms.width, height: ms.height)
      search.frame = CGRect(x: 0, y: y + (lineHeight - fs.height) / 2, width: max(0, menuButton.frame.minX - 5), height: fs.height)
      y += lineHeight + 10
      cardTop = y
    }
    // The action at the bottom right (10 pt under it; in a sheet, at the bottom, 12 pt under the card), 5 pt under the
    // list. Nothing to act on: no button, the card taking its room (unless the page keeps it, `showsActionWhenEmpty`).
    layoutAction(animated: false)
    let isEmpty: Bool = { if case .empty = state { return true } else { return false } }()
    actionButton.isHidden = isEmpty && !showsActionWhenEmpty
    let listBottom = actionButton.isHidden ? bounds.height - (inSheet ? 0 : 10) : actionButton.frame.minY - (inSheet ? 12 : 5)
    let listRect = CGRect(x: 0, y: y, width: width, height: max(0, listBottom - y))
    let showsRows: Bool = { if case .rows = state { return true } else { return false } }()
    scroll.isHidden = !showsRows
    // In a sheet the card is always there: the search row is in it.
    let cardRect = inSheet ? CGRect(x: 0, y: cardTop, width: width, height: max(0, listBottom - cardTop)) : listRect
    card.isHidden = !(showsRows || inSheet)
    edge.isHidden = card.isHidden
    empty.isHidden = { if case .empty = state { return false } else { return true } }()
    if !empty.isHidden {
      empty.textColor = TwinSettings.secondaryText
      let es = empty.intrinsicContentSize
      empty.frame = CGRect(x: listRect.midX - es.width / 2, y: listRect.midY - es.height / 2, width: es.width, height: es.height)
    }
    if !loading.isHidden {
      let ls = loading.fittingSize
      loading.frame = CGRect(x: listRect.midX - ls.width / 2, y: listRect.midY - ls.height / 2, width: ls.width, height: ls.height)
    }
    card.frame = cardRect
    card.backgroundColor = NSColor.labelColor.opacity(0.045).cgColor(in: appearance)
    edge.frame = bounds
    edge.path = TwinShapes.continuous(cardRect.insetBy(dx: 0.5, dy: 0.5), radius: 9.5)
    edge.strokeColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
    scroll.frame = listRect
    // The rows, 1 pt in from the card, hairlines between them.
    var ry: CGFloat = 1
    let rw = width - 2
    for (k, row) in rows.enumerated() {
      if k > 0 {
        hairlines[k - 1].frame = CGRect(x: 1 + 14, y: ry, width: rw - 14, height: 1)
        hairlines[k - 1].backgroundColor = NSColor.labelColor.opacity(0.07).cgColor(in: appearance)
        ry += 1
      }
      let h = row.height(width: rw)
      row.frame = CGRect(x: 1, y: ry, width: rw, height: h)
      ry += h
    }
    column.frame = CGRect(x: 0, y: 0, width: width, height: max(listRect.height, ry + 1))
    // Disabled, SwiftUI's half opacity on the fill and on the title each (`StandardButtonMetrics.disabledOpacity`).
    let dim: CGFloat = actionDisabled ? StandardButtonMetrics.disabledOpacity : 1
    actionButton.color = NSColor.secondaryLabelColor.opacity(0.3 * dim)
    actionButton.hoveredColor = NSColor.secondaryLabelColor.opacity(0.2 * dim)
    actionLabel.textColor = NSColor.labelColor.opacity(dim)
  }
}

/// `SettingsBackLink`: a 11 pt semibold ‹ and the tab's title in grey, 14 pt in.
@MainActor
final class TwinBackLink: NSView {
  /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let chevron = TwinStillLayer()
  private let label = TwinLabel(labelWithString: "")
  private let action: () -> Void

  init(title: String, id: String, action: @escaping () -> Void) {
    self.action = action
    super.init(frame: .zero)
    wantsLayer = true
    chevron.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(chevron)
    label.font = TwinSettings.titleFont
    label.stringValue = title
    addSubview(label)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel(title)
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
    TwinPointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var glyph: TwinSymbols.Rendered? {
    TwinSymbols.image("chevron.left", pointSize: 11, weight: .semibold, color: .secondaryLabelColor, appearance: effectiveAppearance,
                      scale: window?.backingScaleFactor ?? 2)
  }

  override var fittingSize: NSSize {
    let ls = label.intrinsicContentSize
    let g = glyph?.size ?? .zero
    return NSSize(width: 14 + g.width + 4 + ls.width - 4, height: max(ls.height, g.height))
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 14
    if let g = glyph {
      chevron.contents = g.image
      chevron.contentsScale = g.scale
      chevron.frame = CGRect(x: x, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
      x += g.size.width + 4
    }
    label.textColor = .secondaryLabelColor
    let ls = label.intrinsicContentSize
    label.frame = CGRect(x: x - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if NSPointInRect(convert(event.locationInWindow, from: nil), CGRect(x: 14, y: 0, width: bounds.width - 14, height: bounds.height)) { action() }
  }
}

/// `LoadingEllipsisText`: the word in grey with one to three dots, a dot more every 0.4 s.
@MainActor
final class TwinLoadingText: NSView {
  private let label = TwinLabel(labelWithString: "")
  private let text: String
  private var timer: Timer?

  init(text: String) {
    self.text = text
    super.init(frame: .zero)
    label.font = .systemFont(ofSize: NSFont.systemFontSize)
    addSubview(label)
    tick()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var fittingSize: NSSize {
    // As wide as with three dots, so the word doesn't move.
    let wide = TwinLabel(labelWithString: text + "...")
    wide.font = label.font
    return wide.intrinsicContentSize
  }

  func start() {
    guard timer == nil else { return }
    timer = Timer.scheduledTimer(timeInterval: 0.4, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
  }

  func stop() {
    timer?.invalidate()
    timer = nil
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { stop() }
  }

  @objc private func tick() {
    let count = Int(Date().timeIntervalSinceReferenceDate / 0.4) % 4
    label.stringValue = text + String(repeating: ".", count: count)
    label.textColor = .secondaryLabelColor
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: -2, y: 0, width: s.width, height: s.height)
  }
}

/// A row of a list page (`SettingsSelectableRow`): an icon (17 pt), the title over a grey subtitle, and a checkmark in
/// the accent when picked; 14 pt in, 7 above and below; the accent at 12 % when picked, 6 % while hovered.
@MainActor
final class TwinSelectableRow: NSView, TwinListRow, TwinAccentedRow {
  /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let app: AppState
  private let icon = TwinStillLayer()
  private let iconSpec: IconSpec
  /// The command bar's icon cache, taken as the row is made (port rule 1: `layout()` reads no app state).
  private let imageCache: CommandImageCache?
  private let title = TwinLabel(labelWithString: "")
  private let subtitle = TwinWrapLabel(wrappingLabelWithString: "")
  private let check = TwinStillLayer()
  private let selected: Bool
  private let hoverEnabled: () -> Bool
  private let toggle: () -> Void
  private var hovering = false
  private var tracking: NSTrackingArea?
  /// The accent, from its page (`TwinAccentedRow`: set before the row is first laid out, and again when it changes): layout
  /// reads this, not the palette.
  var accent: NSColor = .controlAccentColor { didSet { if accent != oldValue { needsLayout = true } } }

  init(app: AppState, icon: IconSpec, title: String, subtitle: String, selected: Bool, id: String?, hoverEnabled: @escaping () -> Bool,
       toggle: @escaping () -> Void) {
    self.app = app
    iconSpec = icon
    imageCache = app.commandSystem?.imageCache
    self.selected = selected
    self.hoverEnabled = hoverEnabled
    self.toggle = toggle
    super.init(frame: .zero)
    wantsLayer = true
    self.icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(self.icon)
    check.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(check)
    self.title.font = TwinSettings.titleFont
    self.title.stringValue = title
    self.title.lineBreakMode = .byTruncatingTail
    addSubview(self.title)
    self.subtitle.font = TwinSettings.subtitleFont
    self.subtitle.stringValue = subtitle
    self.subtitle.isHidden = subtitle.isEmpty
    addSubview(self.subtitle)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    setAccessibilityLabel(title)
    setAccessibilityIdentifier("preferences.row.\(id ?? title)")
    E2EViewFramesTwin.tag(self, "preferences.row.\(id ?? title)")
    TwinPointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var textWidth: CGFloat { max(0, bounds.width - 14 - 17 - 10 - 8 - 14 - (selected ? 14 : 0)) }

  func height(width: CGFloat) -> CGFloat {
    let w = max(0, width - 14 - 17 - 10 - 8 - 14 - (selected ? 14 : 0))
    var h = ceil(title.intrinsicContentSize.height)
    if !subtitle.isHidden { h += 3 + ceil(subtitle.sizeThatFits(NSSize(width: w + 4, height: .greatestFiniteMagnitude)).height) }
    return max(17, h) + 14
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    layer?.backgroundColor = accent.opacity(selected ? 0.12 : hovering ? 0.06 : 0).cgColor(in: appearance)
    if let drawn = TwinIconGlyph.draw(iconSpec, .init(color: nil, fontSize: 13, size: 17, height: 17), cache: imageCache,
                                      offline: false, appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.contentsScale = scale
      icon.frame = drawn.frame.offsetBy(dx: 14, dy: (bounds.height - 17) / 2)
    }
    var end = bounds.width - 14
    check.isHidden = !selected
    if selected, let c = TwinSymbols.image("checkmark", pointSize: 13, color: accent, appearance: appearance, scale: scale) {
      c.apply(to: check)
      check.frame = CGRect(x: end - c.size.width, y: (bounds.height - c.size.height) / 2, width: c.size.width, height: c.size.height)
      end = check.frame.minX
    }
    let lead: CGFloat = 14 + 17 + 10
    let w = max(0, end - 8 - lead)
    title.textColor = .labelColor
    subtitle.textColor = TwinSettings.secondaryText
    let ts = title.intrinsicContentSize
    let ss = subtitle.isHidden ? .zero : subtitle.sizeThatFits(NSSize(width: w + 4, height: .greatestFiniteMagnitude))
    let block = ts.height + (subtitle.isHidden ? 0 : 3 + ss.height)
    let top = (bounds.height - block) / 2
    title.frame = CGRect(x: lead - 2, y: top, width: min(ts.width, w + 4), height: ts.height)
    subtitle.frame = CGRect(x: lead - 2, y: top + ts.height + 3, width: w + 4, height: ss.height)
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
  override func mouseEntered(with event: NSEvent) {
    guard hoverEnabled() else { return }
    hovering = true
    needsLayout = true
  }

  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) {
    guard hoverEnabled() else { return }
    hovering = false
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { toggle() }
  }
}

/// The menu beside a list page's search field (`SettingsMenuButton`): what's chosen and a chevron in grey, 10 pt in,
/// 32 pt high, on the theme's background a step lighter (the accent at 10 % over it while hovered), r5; a click opens
/// the choices in a popover under it, when there's more than one.
@MainActor
final class TwinSettingsMenuButton: NSView, NSPopoverDelegate {
  /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  struct Cell {
    var title: String
    var selected: Bool
    var id: String?
    /// A profile's badge before the name.
    var badge: BrowserProfile?
    var select: () -> Void
  }

  struct Model {
    var title: String
    var hasChoices: Bool
    var id: String
    var cells: [Cell]
  }

  private let app: AppState
  private let label = TwinLabel(labelWithString: "")
  private let chevron = TwinStillLayer()
  private let hover = TwinStillLayer()
  private var hovering = false
  private var tracking: NSTrackingArea?
  private var popover: DewPopover?
  /// The popover is open (the rows under it don't light up).
  var isPresented: Bool { popover != nil }
  /// The palette it's drawn in, read through `colorsObservation` while it's in a window (layout reads only this).
  private var colors = TwinSettingsChoiceColors()
  private var colorsObservation: TwinObservation?

  var model = Model(title: "", hasChoices: false, id: "", cells: []) {
    didSet {
      label.stringValue = model.title
      setAccessibilityIdentifier("preferences.menu.\(model.id)")
      E2EViewFramesTwin.tag(self, "preferences.menu.\(model.id)")
      if !model.hasChoices { close() }
      needsLayout = true
    }
  }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 5
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    layer?.addSublayer(hover)
    label.font = .systemFont(ofSize: NSFont.systemFontSize)
    addSubview(label)
    chevron.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(chevron)
    setAccessibilityRole(.popUpButton)
    setAccessibilityElement(true)
    TwinPointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// In a sheet (`settingsInSheet`): 24 pt high on the primary at 7 %, r6, as the sheet's search field.
  var inSheet = false {
    didSet {
      layer?.cornerRadius = inSheet ? 6 : 5
      needsLayout = true
    }
  }

  /// The up-down arrows every other menu in Settings has: `chevron.up.chevron.down`, 9 pt semibold, grey.
  private var glyph: TwinSymbols.Rendered? {
    TwinSymbols.image("chevron.up.chevron.down", pointSize: 9, weight: .semibold, color: .secondaryLabelColor, appearance: effectiveAppearance,
                      scale: window?.backingScaleFactor ?? 2)
  }

  override var fittingSize: NSSize {
    NSSize(width: 10 + label.intrinsicContentSize.width - 4 + 6 + (glyph?.size.width ?? 0) + 10, height: inSheet ? 24 : 32)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    colorsObservation?.cancel()
    colorsObservation = nil
    guard window != nil else { return }
    let read: @MainActor @Sendable () -> TwinSettingsChoiceColors = { [weak self] in TwinSettingsChoiceColors(app: self?.app) }
    colors = read()
    needsLayout = true
    colorsObservation = TwinObservation(value: read, changed: { [weak self] _ in
      self?.colors = read()
      self?.needsLayout = true
    })
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    layer?.backgroundColor = (inSheet ? NSColor.labelColor.opacity(0.07) : colors.background.highlighted(.low)).cgColor(in: appearance)
    hover.frame = bounds
    hover.backgroundColor = colors.accent.opacity(hovering ? 0.1 : 0).cgColor(in: appearance)
    label.textColor = .labelColor
    let ls = label.intrinsicContentSize
    label.frame = CGRect(x: 10 - 2, y: (bounds.height - ls.height) / 2, width: ls.width, height: ls.height)
    if let g = glyph {
      chevron.contents = g.image
      chevron.contentsScale = g.scale
      chevron.frame = CGRect(x: label.frame.maxX - 2 + 6, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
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
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard bounds.contains(convert(event.locationInWindow, from: nil)), model.hasChoices else { return }
    if popover != nil { close() } else { open() }
  }

  private func open() {
    let list = TwinMenuCellList(app: app, cells: model.cells) { [weak self] in self?.close() }
    list.frame = CGRect(origin: .zero, size: list.fittingSize)
    // On the frame's frost, as today's `dewPopover` gives content with no fill of its own (`DewPopoverFallbackFill`).
    let controller = DewPopoverFallbackFill.controller(list, app: app)
    let popover = DewPopover()
    popover.contentViewController = controller
    popover.contentSize = list.frame.size
    popover.behavior = .transient
    popover.animates = app.preferences.enableAnimations
    popover.delegate = self
    popover.appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    self.popover = popover
    popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
  }

  func close() {
    guard let popover else { return }
    self.popover = nil
    popover.delegate = nil
    popover.performClose(nil)
  }

  func popoverDidClose(_ notification: Notification) { popover = nil }
}

/// The choices in a menu's popover (`SettingsMenuCell`s in a column): each 200 × 32, 10 pt in, its badge (18 pt) 5 pt
/// before the name (body medium, primary when chosen or hovered, else grey).
@MainActor
final class TwinMenuCellList: NSView {
  private var cells: [CellView] = []

  init(app: AppState, cells: [TwinSettingsMenuButton.Cell], close: @escaping () -> Void) {
    super.init(frame: .zero)
    self.cells = cells.map { CellView(app: app, cell: $0, close: close) }
    for c in self.cells { addSubview(c) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize { NSSize(width: 200, height: CGFloat(cells.count) * 32) }

  override func layout() {
    super.layout()
    for (k, c) in cells.enumerated() { c.frame = CGRect(x: 0, y: CGFloat(k) * 32, width: 200, height: 32) }
  }

  @MainActor
  final class CellView: NSView {
    /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let cell: TwinSettingsMenuButton.Cell
    private let close: () -> Void
    private let label = TwinLabel(labelWithString: "")
    private let badge = TwinStillLayer()
    private let initial = TwinLabel(labelWithString: "")
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(app: AppState, cell: TwinSettingsMenuButton.Cell, close: @escaping () -> Void) {
      self.cell = cell
      self.close = close
      super.init(frame: .zero)
      wantsLayer = true
      label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
      label.stringValue = cell.title
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
      if let profile = cell.badge {
        badge.cornerRadius = 9
        layer?.addSublayer(badge)
        initial.font = NSFont(descriptor: NSFont.systemFont(ofSize: 18 * 0.55, weight: .semibold).fontDescriptor.withDesign(.rounded) ?? NSFont.systemFont(ofSize: 10).fontDescriptor,
                              size: 18 * 0.55)
        initial.stringValue = profile.initial
        initial.alignment = .center
        addSubview(initial)
      }
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      setAccessibilityLabel(cell.title)
      setAccessibilityIdentifier("preferences.menuCell.\(cell.id ?? cell.title)")
      E2EViewFramesTwin.tag(self, "preferences.menuCell.\(cell.id ?? cell.title)")
      TwinPointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      var x: CGFloat = 10
      if let profile = cell.badge {
        let color = TwinWorkspaceSettings.ProfileButton.color(profile.color)
        badge.backgroundColor = color.cgColor(in: appearance)
        badge.frame = CGRect(x: x, y: (bounds.height - 18) / 2, width: 18, height: 18)
        initial.textColor = NSColor.white.readable(on: color)
        let s = initial.intrinsicContentSize
        initial.frame = CGRect(x: x + (18 - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
        x += 18 + 5
      }
      label.textColor = cell.selected || hovering ? .labelColor : .secondaryLabelColor
      let ls = label.intrinsicContentSize
      label.frame = CGRect(x: x - 2, y: (bounds.height - ls.height) / 2, width: min(ls.width, bounds.width - 10 - x + 4), height: ls.height)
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
      guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      cell.select()
      close()
    }
  }
}

// MARK: - The pages

/// Settings › Tweaks (`TweaksPreferencesView`): every tweak kept, found by name or site, narrowed to one kind with the
/// menu, each with its switch and, once it has changed, its versions; picked by clicking, removed with the button.
@MainActor
enum TwinTweaksPreferences {
  static func page(library: BrowserLibrary, app: AppState) -> NSView {
    @MainActor final class State { var kind: String?; var toRemove: Set<UUID> = [] }
    let st = State()
    return TwinSettingsListPage(app: app, placeholder: "Search tweaks") { page in
      let tweaks = library.tweaks
      let kinds = TweaksSettingsText.kinds(tweaks)
      if let k = st.kind, !kinds.contains(k) { st.kind = nil }
      let shown = TweaksSettingsText.shown(tweaks, kind: st.kind, search: page.searchText)
      let picked = st.toRemove.filter { id in tweaks.contains { $0.id == id } }
      let allOff = library.tweaksAllOff
      let choose = { [weak page] (k: String?) in
        st.kind = k
        st.toRemove = []
        page?.reload()
      }
      var cells = [TwinSettingsMenuButton.Cell(title: TweaksSettingsText.kindTitle(nil), selected: st.kind == nil, id: "tweaks.kind.all") { choose(nil) }]
      for k in kinds {
        cells.append(TwinSettingsMenuButton.Cell(title: TweaksSettingsText.kindTitle(k), selected: st.kind == k, id: "tweaks.kind.\(k)") { choose(k) })
      }
      let rows: [TwinListRow] = shown.map { tweak in
        TwinTweakRow(app: app, tweak: tweak, subtitle: TweaksSettingsText.rowSubtitle(library, tweak), allOff: allOff, selected: st.toRemove.contains(tweak.id),
                     hoverEnabled: { [weak page] in !(page?.menuButton.isPresented ?? false) },
                     toggle: { [weak page] in
                       if st.toRemove.contains(tweak.id) { st.toRemove.remove(tweak.id) } else { st.toRemove.insert(tweak.id) }
                       page?.reload()
                     },
                     showsOn: library.tweakShowsOn(tweak), setOn: { library.setTweak(tweak.id, on: $0) },
                     restore: { _ = library.restoreTweak(tweak.id, version: $0) })
      }
      let search = page.searchText
      return .init(intro: TweaksSettingsText.intro(off: library.tweaksOff, held: library.tweaksHeldThisLaunch),
                   state: shown.isEmpty ? .empty(tweaks.isEmpty ? "No tweaks yet" : "No tweaks match “\(search)”") : .rows,
                   actionTitle: TweaksSettingsText.actionTitle(picked: picked.count, allOff: allOff), actionID: "tweaks.action",
                   action: { [weak page] in
                     if picked.isEmpty {
                       library.setAllTweaksOff(!library.tweaksAllOff)
                     } else {
                       picked.forEach { library.removeTweak(id: $0) }
                       st.toRemove = []
                     }
                     page?.reload()
                   },
                   menu: .init(title: TweaksSettingsText.kindTitle(st.kind), hasChoices: kinds.count > 1, id: "tweaks.kind", cells: cells),
                   rows: rows)
    }
  }
}

/// A tweak's row (`TweakRow`): its emoji (16 pt in 20) 8 pt before the name and subtitle, a checkmark when picked, then
/// its versions (once it has changed) and its switch, 8 pt apart; at 75 % while it or every tweak is off.
@MainActor
final class TwinTweakRow: NSView, TwinListRow, TwinAccentedRow, NSPopoverDelegate {
  /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let app: AppState
  private let tweak: Tweak
  private let selected: Bool
  private let hoverEnabled: () -> Bool
  private let toggle: () -> Void
  private let restore: (Int) -> Void
  private let emoji = TwinLabel(labelWithString: "")
  private let title = TwinLabel(labelWithString: "")
  private let subtitle = TwinWrapLabel(wrappingLabelWithString: "")
  private let check = TwinStillLayer()
  private let versions = TwinStillLayer()
  /// The versions button's box for its tooltip (`.dewToolTip("Versions")`); clicks go to the row.
  private let versionsHost = TwinClickThroughView()
  private var versionsTip: TwinToolTip?
  /// The name's button inside its padding (7 × 14 pt), up to 8 pt before the versions or the switch: the pointing hand.
  private var nameRect = CGRect.zero
  private let toggleSwitch = NSSwitch()
  private var hovering = false
  private var tracking: NSTrackingArea?
  private var popover: DewPopover?
  /// The accent, from its page (`TwinAccentedRow`: set before the row is first laid out, and again when it changes):
  /// layout reads this, not the palette; its switch takes it where it is.
  var accent: NSColor = .controlAccentColor {
    didSet {
      guard accent != oldValue else { return }
      TwinAccent.apply(allOff ? .secondaryLabelColor : accent, to: toggleSwitch)  // `.tint(allOff ? .secondary : theme.accent)`
      needsLayout = true
    }
  }
  /// Every tweak is off: the switch is grey whatever the accent.
  private let allOff: Bool

  init(app: AppState, tweak: Tweak, subtitle: String, allOff: Bool, selected: Bool, hoverEnabled: @escaping () -> Bool, toggle: @escaping () -> Void,
       showsOn: Bool, setOn: @escaping (Bool) -> Void, restore: @escaping (Int) -> Void) {
    self.app = app
    self.tweak = tweak
    self.selected = selected
    self.hoverEnabled = hoverEnabled
    self.toggle = toggle
    self.restore = restore
    self.allOff = allOff
    super.init(frame: .zero)
    wantsLayer = true
    alphaValue = allOff || !tweak.isOn ? 0.75 : 1
    emoji.font = .systemFont(ofSize: 16)
    emoji.alignment = .center
    emoji.stringValue = tweak.recipe.emoji
    addSubview(emoji)
    title.font = TwinSettings.titleFont
    title.stringValue = tweak.recipe.name
    title.lineBreakMode = .byTruncatingTail
    addSubview(title)
    self.subtitle.font = TwinSettings.subtitleFont
    self.subtitle.stringValue = subtitle
    addSubview(self.subtitle)
    check.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(check)
    versions.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    versions.isHidden = tweak.versions.isEmpty
    layer?.addSublayer(versions)
    toggleSwitch.controlSize = .small
    toggleSwitch.state = showsOn ? .on : .off
    toggleSwitch.isEnabled = tweak.recipe.knownKind != nil
    TwinAccent.apply(allOff ? .secondaryLabelColor : accent, to: toggleSwitch)  // `.tint(allOff ? .secondary : theme.accent)`
    let target = TwinSettingsRowView.ActionTarget { [weak toggleSwitch] in setOn(toggleSwitch?.state == .on) }
    toggleSwitch.target = target
    toggleSwitch.action = #selector(TwinSettingsRowView.ActionTarget.run)
    objc_setAssociatedObject(toggleSwitch, "twin.action", target, .OBJC_ASSOCIATION_RETAIN)
    let id = "tweak.\(tweak.id.uuidString)"
    toggleSwitch.setAccessibilityLabel(tweak.recipe.name)
    TwinAccessibility.setIdentifier("preferences.toggle.\(id)", on: toggleSwitch)
    E2EViewFramesTwin.tag(toggleSwitch, "preferences.toggle.\(id)")
    addSubview(toggleSwitch)
    // The name's button and the versions': the pointing hand; the switch keeps the arrow.
    TwinPointer.region(self) { [weak self] point in
      guard let self else { return false }
      return self.nameRect.contains(point) || (!self.tweak.versions.isEmpty && self.versionsRect.contains(point))
    }
    setAccessibilityIdentifier("preferences.row.\(id)")
    E2EViewFramesTwin.tag(self, "preferences.row.\(id)")
    // The versions button (`.accessibilityLabel("Versions")`, `preferences.versions.<id>`): there from the start, so a
    // test and VoiceOver find it; its clicks still reach the row, which opens the versions.
    if !tweak.versions.isEmpty {
      versionsHost.setAccessibilityElement(true)
      versionsHost.setAccessibilityRole(.button)
      versionsHost.setAccessibilityLabel("Versions")
      versionsHost.setAccessibilityIdentifier("preferences.versions.\(id)")
      E2EViewFramesTwin.tag(versionsHost, "preferences.versions.\(id)")
      versionsHost.press = { [weak self] in self?.showVersions() }
      addSubview(versionsHost)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var trailing: CGFloat {
    toggleSwitch.intrinsicContentSize.width + 8 + (tweak.versions.isEmpty ? 0 : 24 + 8)
  }

  func height(width: CGFloat) -> CGFloat {
    let w = max(0, width - 14 - 28 - 8 - (selected ? 14 : 0) - 8 - trailing - 14)
    let h = ceil(title.intrinsicContentSize.height) + 3 + ceil(subtitle.sizeThatFits(NSSize(width: w + 4, height: .greatestFiniteMagnitude)).height)
    return max(toggleSwitch.intrinsicContentSize.height, h) + 14
  }

  private var versionsRect: CGRect {
    let x = bounds.width - 14 - toggleSwitch.intrinsicContentSize.width - 8 - 24
    return CGRect(x: x, y: (bounds.height - 24) / 2, width: 24, height: 24)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    layer?.backgroundColor = accent.opacity(selected ? 0.12 : hovering ? 0.06 : 0).cgColor(in: appearance)
    let sw = toggleSwitch.intrinsicContentSize
    toggleSwitch.frame = CGRect(x: bounds.width - 14 - sw.width, y: (bounds.height - sw.height) / 2, width: sw.width, height: sw.height)
    var end = toggleSwitch.frame.minX - 8
    if !tweak.versions.isEmpty, let g = TwinSymbols.image("clock.arrow.circlepath", pointSize: 13, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
      let r = versionsRect
      g.apply(to: versions)
      versions.frame = CGRect(x: r.midX - g.size.width / 2, y: r.midY - g.size.height / 2, width: g.size.width, height: g.size.height)
      if versionsTip == nil { versionsTip = TwinToolTip(on: versionsHost, app: app, text: { "Versions" }) }
      versionsHost.frame = r
      end = r.minX - 8
    }
    nameRect = CGRect(x: 14, y: 7, width: max(0, end - 14), height: max(0, bounds.height - 14))
    check.isHidden = !selected
    if selected, let c = TwinSymbols.image("checkmark", pointSize: 13, color: accent, appearance: appearance, scale: scale) {
      c.apply(to: check)
      check.frame = CGRect(x: end - c.size.width, y: (bounds.height - c.size.height) / 2, width: c.size.width, height: c.size.height)
      end = check.frame.minX
    }
    let es = emoji.intrinsicContentSize
    emoji.frame = CGRect(x: 14 + (20 - es.width) / 2, y: (bounds.height - es.height) / 2, width: es.width, height: es.height)
    let lead: CGFloat = 14 + 20 + 8
    let w = max(0, end - 8 - lead)
    title.textColor = .labelColor
    subtitle.textColor = TwinSettings.secondaryText
    let ts = title.intrinsicContentSize
    let ss = subtitle.sizeThatFits(NSSize(width: w + 4, height: .greatestFiniteMagnitude))
    let top = (bounds.height - ts.height - 3 - ss.height) / 2
    title.frame = CGRect(x: lead - 2, y: top, width: min(ts.width, w + 4), height: ts.height)
    subtitle.frame = CGRect(x: lead - 2, y: top + ts.height + 3, width: w + 4, height: ss.height)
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
  override func mouseEntered(with event: NSEvent) {
    guard hoverEnabled() else { return }
    hovering = true
    needsLayout = true
  }

  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) {
    guard hoverEnabled() else { return }
    hovering = false
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    guard bounds.contains(p) else { return }
    if !tweak.versions.isEmpty, versionsRect.contains(p) { return showVersions() }
    // The name's button ends 8 pt before the versions (or the switch).
    let limit = tweak.versions.isEmpty ? toggleSwitch.frame.minX - 8 : versionsRect.minX - 8
    if p.x < limit { toggle() }
  }

  private func showVersions() {
    if let popover { popover.performClose(nil); return }
    let id = "tweak.\(tweak.id.uuidString)"
    var cells = [TwinSettingsMenuButton.Cell(title: TweaksSettingsText.versionTitle(tweak.version, savedAt: tweak.updatedAt, by: tweak.source.by, current: true),
                                             selected: true, id: "\(id).version.\(tweak.version)") {}]
    for v in tweak.versions {
      cells.append(TwinSettingsMenuButton.Cell(title: TweaksSettingsText.versionTitle(v.version, savedAt: v.savedAt, by: v.by, current: false),
                                               selected: false, id: "\(id).version.\(v.version)") { [restore] in restore(v.version) })
    }
    let list = TwinMenuCellList(app: app, cells: cells) { [weak self] in self?.popover?.performClose(nil) }
    list.frame = CGRect(origin: .zero, size: list.fittingSize)
    // On the frame's frost, as today's `dewPopover` gives content with no fill of its own (`DewPopoverFallbackFill`).
    let controller = DewPopoverFallbackFill.controller(list, app: app)
    let popover = DewPopover()
    popover.contentViewController = controller
    popover.contentSize = list.frame.size
    popover.behavior = .transient
    popover.animates = app.preferences.enableAnimations
    popover.delegate = self
    popover.appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    self.popover = popover
    popover.show(relativeTo: versionsRect, of: self, preferredEdge: .maxY)
  }

  func popoverDidClose(_ notification: Notification) { popover = nil }
}

/// Settings › Websites › Data (`WebsiteDataManagerView`): the chosen profile's sites with stored data (loaded when the
/// page opens and again for each profile picked), picked to clear, or all of the profile's after asking; while it clears,
/// "Clearing…" and nothing else to press; a clear that didn't reach everything says so in an alert.
@MainActor
enum TwinWebsiteDataPreferences {
  /// Its intro line (a sheet's subtitle).
  static let intro = "Websites store data that can track you. Clearing it can sign you out."

  /// `back` nil: in a sheet over Settings (its ✕ closes it).
  static func page(env: CommandEnvironment, app: AppState, back: (() -> Void)?) -> NSView {
    @MainActor final class State {
      /// The chosen profile's list (nil: loading).
      var inventory: WebsiteDataInventory?
      var selectedStore: UUID?
      var toClear: Set<String> = []
      var clearing = false
      /// Counts loads: only the latest lands (today's `.task(id: selectedStore)` cancels the one before).
      var loads = 0
    }
    let st = State()
    let storeProfile = { (id: UUID?) -> BrowserProfile in
      let profiles = env.context.profiles
      return profiles.first { $0.id == (id ?? BrowserProfile.personalID) } ?? profiles.first(where: \.isPersonal) ?? .personal()
    }
    let profileTitle = { (id: UUID?) in "\(storeProfile(id).name) profile" }
    // `load(_:)`: the profile's inventory, kept while it's still the one chosen.
    let load = { @MainActor (store: UUID?) async -> Void in
      st.loads += 1
      let token = st.loads
      let result = await env.context.websiteDataInventory(profileID: store)
      guard token == st.loads, st.selectedStore == store else { return }
      st.inventory = result
    }
    // `visibleRecords`: the list, narrowed by the search.
    let visibleRecords = { (search: String) -> [WebsiteDataRecord] in
      let records = st.inventory?.records ?? []
      let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      return query.isEmpty ? records : records.filter { $0.domain.contains(query) }
    }
    let list = TwinSettingsListPage(app: app, placeholder: "Search websites", back: back.map { (title: "Websites", id: "preferences.websites.settings", action: $0) }, inSheet: back == nil) { page in
      let visible = visibleRecords(page.searchText)
      let noun = st.toClear.count == 1 ? "website" : "websites"
      let buttonTitle = st.clearing ? "Clearing…" : st.toClear.isEmpty ? "Clear all website data" : "Clear data for \(st.toClear.count) \(noun)"
      let clear = { [weak page] in
        guard !st.clearing else { return }
        let store = st.selectedStore
        let domains = st.toClear.isEmpty ? nil : Array(st.toClear)
        st.clearing = true
        page?.reload()
        Task { @MainActor in
          let result = await env.context.clearWebsiteData(domains: domains, profileID: store)
          await load(store)
          if st.selectedStore == store { st.toClear.formIntersection(visibleRecords(page?.searchText ?? "").map(\.domain)) }
          let problem: String?
          switch result {
          case .cleared: problem = nil
          case .partial: problem = "Cookies were cleared. Some other website data may still be stored."
          case .failed: problem = "Dew couldn't finish clearing the selected website data."
          }
          st.clearing = false
          page?.reload()
          // `.alert("Website data", …)` with OK.
          guard let problem, let window = page?.window else { return }
          let alert = NSAlert()
          alert.messageText = "Website data"
          alert.informativeText = problem
          alert.addButton(withTitle: "OK")
          alert.beginSheetModal(for: window) { _ in }
        }
      }
      // Every profile, Personal first, each loaded when picked (`.disabled(clearing)`: no choosing while it clears).
      let cells = env.context.profiles.map { profile -> TwinSettingsMenuButton.Cell in
        let id = profile.isPersonal ? nil : profile.id
        return TwinSettingsMenuButton.Cell(title: profile.name, selected: st.selectedStore == id, id: nil, badge: profile) { [weak page] in
          guard !st.clearing, id != st.selectedStore else { return }
          st.inventory = nil
          st.selectedStore = id
          st.toClear = []
          page?.reload()
          Task { @MainActor in
            await load(id)
            page?.reload()
          }
        }
      }
      let rows: [TwinListRow] = visible.map { record in
        TwinSelectableRow(app: app, icon: URL(string: "https://\(record.domain)").map { .favicon(page: $0, fallback: "globe") } ?? .symbol("globe"),
                          title: record.domain, subtitle: record.kinds.joined(separator: ", "), selected: st.toClear.contains(record.domain), id: nil,
                          hoverEnabled: { [weak page] in !(page?.menuButton.isPresented ?? false) }) { [weak page] in
          guard !st.clearing else { return }
          if st.toClear.contains(record.domain) { st.toClear.remove(record.domain) } else { st.toClear.insert(record.domain) }
          page?.reload()
        }
      }
      let search = page.searchText
      let limited = st.inventory?.includesSiteStorage == false
      return .init(intro: Self.intro,
                   state: st.inventory == nil ? .loading : visible.isEmpty ? .empty(search.isEmpty ? "No website data listed" : "No websites match “\(search)”") : .rows,
                   actionTitle: buttonTitle, actionID: "websites.clearData",
                   action: { [weak page] in
                     guard !st.clearing, st.inventory != nil else { return }
                     guard st.toClear.isEmpty else { return clear() }
                     // Nothing picked clears the whole profile, every login in it: asked first.
                     guard let window = page?.window else { return }
                     let alert = NSAlert()
                     alert.messageText = "Clear all website data?"
                     alert.informativeText = "You'll be signed out of every website in the \(profileTitle(st.selectedStore))."
                     let button = alert.addButton(withTitle: "Clear all website data")
                     button.hasDestructiveAction = true
                     alert.addButton(withTitle: "Cancel")
                     alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { clear() } }
                   },
                   menu: .init(title: profileTitle(st.selectedStore), hasChoices: env.context.profiles.count > 1 && !st.clearing, id: "websites.profile", cells: cells),
                   rows: rows,
                   showsActionWhenEmpty: search.isEmpty,
                   actionDisabled: st.inventory == nil || st.clearing,
                   notice: limited ? (text: "This Chromium engine lists cookies only. Other website data may still be stored.",
                                      id: "preferences.websiteData.limitedInventory") : nil)
    }
    Task { @MainActor [weak list] in
      await load(st.selectedStore)
      list?.reload()
    }
    return list
  }
}

/// Settings › AI › Agent access (`AgentAccessView`): what the person answered when agents asked, one row per agent and
/// site, found by site, narrowed to one agent with the menu, picked by clicking, removed with the button.
@MainActor
enum TwinAgentAccessPreferences {
  /// Its intro line (a sheet's subtitle).
  static let intro = "Dew asks the first time an agent uses a site. Remove an answer to be asked again."

  /// `back` nil: in a sheet over Settings (its ✕ closes it).
  static func page(store: AgentGrantStore?, app: AppState, back: (() -> Void)?) -> NSView {
    @MainActor final class State { var agentKey: String?; var toRemove: Set<String> = [] }
    let st = State()
    store?.prune()
    return TwinSettingsListPage(app: app, placeholder: "Search sites", back: back.map { (title: PreferencesCategory.agentAccess.name, id: "preferences.agentAccess.back", action: $0) }, inSheet: back == nil) { page in
      let groups = store?.byAgent ?? []
      // The chosen agent with nothing left: back to all agents.
      if let key = st.agentKey, !groups.contains(where: { $0.agentKey == key }) { st.agentKey = nil }
      let agent = groups.first { $0.agentKey == st.agentKey }
      let all = AgentAccessText.rows(agent?.grants ?? groups.flatMap(\.grants), names: AgentAccessText.names(groups))
      let query = page.searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let rows = query.isEmpty ? all : all.filter { $0.title.lowercased().contains(query) }
      let picked = AgentAccessText.picked(st.toRemove, in: store)
      let choose = { [weak page] (key: String?) in
        st.agentKey = key
        st.toRemove = []
        page?.reload()
      }
      var cells = [TwinSettingsMenuButton.Cell(title: "All agents", selected: agent == nil, id: "agentAccess.all") { choose(nil) }]
      for group in groups {
        cells.append(TwinSettingsMenuButton.Cell(title: group.agentName, selected: agent?.agentKey == group.agentKey, id: "agentAccess.\(group.agentKey)") {
          choose(group.agentKey)
        })
      }
      let views: [TwinListRow] = rows.map { row in
        TwinSelectableRow(app: app, icon: AgentAccessText.icon(row.grants[0]), title: row.title, subtitle: AgentAccessText.subtitle(row, showingAgent: agent == nil),
                          selected: st.toRemove.contains(row.id), id: row.elementID, hoverEnabled: { [weak page] in !(page?.menuButton.isPresented ?? false) }) { [weak page] in
          if st.toRemove.contains(row.id) { st.toRemove.remove(row.id) } else { st.toRemove.insert(row.id) }
          page?.reload()
        }
      }
      let search = page.searchText
      return .init(intro: Self.intro,
                   state: rows.isEmpty ? .empty(groups.isEmpty ? "No agent has asked yet. Sites show here after you answer." : "No sites match “\(search)”") : .rows,
                   actionTitle: AgentAccessText.actionTitle(picked: picked.count, agentName: agent?.agentName), actionID: "agentAccess.remove",
                   action: { [weak page] in
                     guard let store else { return }
                     if !picked.isEmpty {
                       picked.flatMap(\.grants).forEach { store.remove(id: $0.id) }
                     } else if let key = agent?.agentKey {
                       store.removeAll(agentKey: key)
                     } else {
                       store.byAgent.forEach { store.removeAll(agentKey: $0.agentKey) }
                     }
                     st.toRemove = []
                     page?.reload()
                   },
                   menu: .init(title: agent?.agentName ?? "All agents", hasChoices: groups.count > 1, id: "agentAccess.agent", cells: cells),
                   rows: views)
    }
  }
}

/// A view that only marks a place (a tooltip's host over a drawn button): clicks go to the view under it.
final class TwinClickThroughView: NSView {
  /// What VoiceOver's press does, when it stands for a button (the tweak's Versions).
  var press: (() -> Void)?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func accessibilityPerformPress() -> Bool {
    guard let press else { return false }
    press()
    return true
  }
}
