import AppKit
import DewCore

/// Over a page view (its frame, top left): the saved logins under the focused login field
/// (Passwords/Views/CredentialsSuggestionsView.swift's `CredentialsSuggestionsOverlay`), or the saved addresses and cards
/// under an address or card field (Autofill/Views/AutofillSuggestionsView.swift's `AutofillSuggestionsOverlay`). The list
/// hangs 2 pt under the field, its left at the field's (kept inside the page), the script's CSS pixels turned into points
/// (× devicePixelRatio / backing scale, so page zoom counts). It fades in and out on the change's animation
/// (`.transition(.opacity)`): at once when there's none, as the controllers' changes are today. Clicks reach it only while
/// it shows.
@MainActor
final class TwinSuggestionsOverlay: NSView {
  enum Source {
    case passwords(PasswordsSystem)
    case autofill(AutofillSystem)
  }

  private let source: Source
  private let tabID: UUID
  private let app: AppState
  private let cardShadow = TwinCardShadow(style: .glassPanel)
  private let elevation = TwinG3Elevation(high: false)
  private var list: TwinSuggestionList?
  private var observation: TwinObservation?
  /// What the list shows, as `sync` read it (the port rule: `layout()` reads only this).
  private var shown: Model?

  init(app: AppState, source: Source, tabID: UUID) {
    self.app = app
    self.source = source
    self.tabID = tabID
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(cardShadow)
    if let host = layer { elevation.install(in: host) }
    observation = TwinObservation(value: { [weak self] in self?.model() }, changed: { [weak self] motion in self?.sync(motion: motion) })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// What the list shows now: its rows, the highlighted one, where the field is (points, in the page), and its actions.
  struct Model: Equatable {
    var rows: [TwinSuggestionList.Row]
    var trailing: TwinSuggestionList.Row?
    var selected: Int
    var field: CGRect
  }

  private func model() -> Model? {
    switch source {
    case .passwords(let system):
      guard let s = system.controller.suggestions[tabID], s.visible, system.controller.isActive, let rect = s.pageRect else { return nil }
      let scale = CGFloat(s.devicePixelRatio) / max(system.backingScale(), 1)
      // On a one-time-code field, only the site's logins that have a code, and nothing else; a pick fills the code.
      var rows = s.credentials.map { c in
        TwinSuggestionList.Row(icon: s.isCode ? "lock.rotation" : "key.fill", title: c.username.isEmpty ? "(no username)" : c.username,
                               subtitle: s.isCode ? "One-time code from \(c.prettyHostWithLabel)" : "from \(c.prettyHostWithLabel)")
      }
      if !s.isCode {
        rows.append(TwinSuggestionList.Row(icon: "ellipsis.circle.fill", title: "More Passwords", subtitle: "from other websites"))
      }
      let trailing = s.showsImportRow
        ? TwinSuggestionList.Row(icon: "square.and.arrow.down", title: "From Safari, Chrome…", subtitle: "Import passwords from other browsers") : nil
      return Model(rows: rows, trailing: trailing, selected: s.selectedIndex,
                   field: CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale))
    case .autofill(let system):
      guard let s = system.controller.suggestions[tabID], s.visible, system.controller.isActive, let rect = s.pageRect else { return nil }
      let scale = CGFloat(s.devicePixelRatio) / max(system.passwords?.backingScale() ?? 2, 1)
      var rows = s.addresses.map { address -> TwinSuggestionList.Row in
        let value = AutofillController.value(of: address, for: s.field)
        let rest = [address.label, address.summary].filter { !$0.isEmpty && $0 != value }.joined(separator: " · ")
        return TwinSuggestionList.Row(icon: "house.fill", title: value, subtitle: rest.isEmpty ? address.title : rest)
      }
      // Brand and last four only; the number is read after Touch ID, to fill.
      rows += s.cards.map { card in
        TwinSuggestionList.Row(icon: "creditcard.fill", title: card.displayName, subtitle: card.summary.isEmpty ? "Fill with Touch ID" : card.summary)
      }
      let trailing = TwinSuggestionList.Row(icon: "ellipsis.circle.fill", title: s.kind == .card ? "Manage cards" : "Manage addresses",
                                            subtitle: "In Settings")
      return Model(rows: rows, trailing: trailing, selected: s.selectedIndex,
                   field: CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale))
    }
  }

  static let passwordsProbeID = "passwords.suggestions"

  private func sync(motion: Animation? = nil) {
    shown = model()
    guard let model = shown else {
      if let list {
        if case .passwords = source { UIAnchors.unregister(list, id: Self.passwordsProbeID) }
        Self.fadeOut(list, motion: motion)
      }
      list = nil
      cardShadow.isHidden = true
      elevation.show(nil, in: bounds)
      return
    }
    if list == nil {
      let view = TwinSuggestionList(app: app)
      defer { Self.fadeIn(view, motion: motion) }
      let tabID = tabID
      switch source {
      case .passwords(let system):
        // Under `--e2e`, today's `.e2eFrame("passwords.suggestions")` on the logins' list.
        if UIAnchors.underE2E { UIAnchors.register(view, id: Self.passwordsProbeID) }
        view.choose = { [weak system] index in system?.controller.selectRow(tabID: tabID, index: index) }
        view.hover = { [weak system] index in system?.controller.highlight(tabID: tabID, index: index) }
        view.keepAlive = { [weak system] in system?.controller.cancelHide(tabID) }
      case .autofill(let system):
        view.choose = { [weak system] index in
          // The person's click: not `dew ui click` (an agent mustn't fill what it can then read).
          guard AutofillSystem.isPersonEvent(NSApp.currentEvent) else { return }
          system?.controller.selectRow(tabID: tabID, index: index)
        }
        view.hover = { [weak system] index in system?.controller.highlight(tabID: tabID, index: index) }
        view.keepAlive = { [weak system] in system?.controller.cancelHide(tabID) }
      }
      addSubview(view)
      list = view
    }
    list?.show(model.rows, trailing: model.trailing, selected: model.selected)
    needsLayout = true
  }

  /// SwiftUI's `.opacity` insertion on `motion`: from clear to full; at once without one.
  private static func fadeIn(_ view: NSView, motion: Animation?) {
    guard let motion, let layer = view.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = 0
    CATransaction.commit()
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
  }

  /// `.opacity` removal on `motion`: it stays where it was, taking no clicks (it's no longer `list`), until it has faded.
  private static func fadeOut(_ view: NSView, motion: Animation?) {
    guard let motion, let layer = view.layer, view.window != nil else {
      view.removeFromSuperview()
      return
    }
    TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
    DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak view] in view?.removeFromSuperview() }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let list, !list.isHidden else { return nil }
    let local = convert(point, from: superview)
    return list.frame.contains(local) ? super.hitTest(point) : nil
  }

  override func layout() {
    super.layout()
    cardShadow.frame = bounds
    guard let list, let model = shown else { cardShadow.isHidden = true; elevation.show(nil, in: bounds); return }
    let size = list.fittingSize
    // `.position(x: left + 150, y: bottom + min(height, 300) / 2 + 2)` for a 300 pt list.
    let left = min(max(model.field.minX, 0), max(bounds.width - 300, 0))
    let bottom = min(model.field.maxY, bounds.height - 40)
    let midY = bottom + min(size.height, 300) / 2 + 2
    let frame = CGRect(x: left + 150 - size.width / 2, y: midY - size.height / 2, width: size.width, height: size.height)
    list.frame = frame
    if LiquidGlass.isAvailable {
      cardShadow.isHidden = false
      cardShadow.show([TwinCardShadow.Card(rect: frame, cornerRadius: TwinSuggestionList.cornerRadius, coverRadius: TwinSuggestionList.cornerRadius)],
                  animation: nil)
    } else {
      cardShadow.isHidden = true
    }
    // `glassPanelShadow(else: .low)`: before macOS 26 the list's low elevation.
    elevation.show(LiquidGlass.isAvailable ? nil : TwinShapes.continuous(frame, radius: TwinSuggestionList.cornerRadius), in: bounds)
  }
}

/// `CredentialsListView` / `AutofillListView`: 300 pt, 8 pt in, on the panel glass filled with the accent (dark), r14;
/// the rows scroll (at most 200 pt), then a divider and the last row 6 pt apart. A row: its icon (13 pt in a 16 pt box,
/// primary at 80 %), 7 pt, its title (medium) over its subtitle (subheadline, secondary) 2 pt apart, ⏎ on the highlighted
/// one, which sits on the ultra-dark surface (r6); 10 × 12 pt in. The ink is light on a dark accent and dark on a light
/// one from macOS 26 (the glass is nearly opaque there), light before. Hovering highlights; a click chooses.
@MainActor
final class TwinSuggestionList: NSView {
  struct Row: Equatable {
    var icon: String
    var title: String
    var subtitle: String
  }

  static let cornerRadius: CGFloat = 14
  static let rowCornerRadius: CGFloat = cornerRadius - 8
  static let width: CGFloat = 300

  private let app: AppState
  var choose: ((Int) -> Void)?
  var hover: ((Int) -> Void)?
  var keepAlive: (() -> Void)?
  private let glass: TwinPanelGlass
  private var oldPanel: TwinG3OnboardingGlassPanel?
  /// Flipped, as the list: its frames (the rows' scroll at the top, the divider and the last row under them) are laid out
  /// top-down. A plain view put the import row at the top and the logins under it (cmd/passwords' click on the
  /// first row chose Import).
  private let clip = FlippedView()
  private let scroll = NSScrollView()
  private let document = FlippedView()
  private var rowViews: [RowView] = []
  private let divider = TwinStillLayer()
  private var trailingView: RowView?
  private var selected = -1
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  /// The accent the panel is filled with, read by `observation` (the port rule: not in `layout()`).
  private var accent: NSColor

  init(app: AppState) {
    self.app = app
    accent = app.palette.accent
    glass = TwinPanelGlass(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    glass.cornerRadius = Self.cornerRadius
    // `.environment(\.colorScheme, .dark)` around the glass.
    glass.appearance = NSAppearance(named: .darkAqua)
    addSubview(glass)
    // Before macOS 26: a frosted panel in the accent, in the panel's corners (`.smoothCornerRadius`).
    if !LiquidGlass.isAvailable {
      let panel = TwinG3OnboardingGlassPanel(app: app, background: app.palette.accent)
      panel.appearance = NSAppearance(named: .darkAqua)
      panel.wantsLayer = true
      panel.layer?.cornerRadius = Self.cornerRadius
      panel.layer?.cornerCurve = .continuous
      panel.layer?.masksToBounds = true
      addSubview(panel)
      oldPanel = panel
      glass.isHidden = true
    }
    clip.wantsLayer = true
    clip.layer?.cornerRadius = Self.cornerRadius
    clip.layer?.cornerCurve = .continuous
    clip.layer?.masksToBounds = true
    addSubview(clip)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.documentView = document
    clip.addSubview(scroll)
    clip.layer?.addSublayer(divider)
    observation = TwinObservation(value: { [weak app] in app.map { TwinPaletteColors($0.palette) } }, changed: { [weak self] _ in
      guard let self else { return }
      self.accent = self.app.palette.accent
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `inkScheme`.
  private var ink: NSAppearance {
    guard LiquidGlass.isAvailable, let dark = NSAppearance(named: .darkAqua) else { return NSAppearance(named: .darkAqua)! }
    return accent.preferredColorScheme(for: dark) == .dark ? dark : NSAppearance(named: .aqua)!
  }

  func show(_ rows: [Row], trailing: Row?, selected: Int) {
    let scrollTo = selected != self.selected
    self.selected = selected
    while rowViews.count < rows.count {
      let index = rowViews.count
      let view = RowView(app: app)
      view.tap = { [weak self] in self?.choose?(index) }
      view.enter = { [weak self] in self?.hover?(index) }
      view.press = { [weak self] in self?.keepAlive?() }
      document.addSubview(view)
      rowViews.append(view)
    }
    while rowViews.count > rows.count { rowViews.removeLast().removeFromSuperview() }
    for (index, row) in rows.enumerated() { rowViews[index].show(row, selected: index == selected) }
    if let trailing {
      if trailingView == nil {
        let view = RowView(app: app)
        view.press = { [weak self] in self?.keepAlive?() }
        clip.addSubview(view)
        trailingView = view
      }
      // Its index follows the rows above it.
      let index = rows.count
      trailingView?.tap = { [weak self] in self?.choose?(index) }
      trailingView?.enter = { [weak self] in self?.hover?(index) }
      trailingView?.show(trailing, selected: selected == rows.count)
    } else {
      trailingView?.removeFromSuperview()
      trailingView = nil
    }
    needsLayout = true
    layoutSubtreeIfNeeded()
    // `.onChange(of: selectedIndex) { scroller.scrollTo(index) }`: the highlighted row into view.
    if scrollTo, selected >= 0, selected < rowViews.count {
      document.scrollToVisible(rowViews[selected].frame)
    }
  }

  private var rowsHeight: CGFloat { CGFloat(rowViews.count) * RowView.height }

  override var fittingSize: NSSize {
    var h = 8 + min(rowsHeight, 200) + 8
    if trailingView != nil { h += 6 + 1 + 6 + RowView.height }
    return NSSize(width: Self.width, height: h)
  }

  override func layout() {
    super.layout()
    let appearance = ink
    glass.frame = bounds
    // `PanelGlass(fill: theme.accent)`; before macOS 26 the old frosted panel in the accent.
    glass.fillColor = accent
    oldPanel?.frame = bounds
    oldPanel?.background = accent
    clip.frame = bounds
    let shown = min(rowsHeight, 200)
    scroll.frame = CGRect(x: 8, y: 8, width: bounds.width - 16, height: shown)
    document.frame = CGRect(x: 0, y: 0, width: bounds.width - 16, height: rowsHeight)
    for (index, view) in rowViews.enumerated() {
      view.appearance = appearance
      view.frame = CGRect(x: 0, y: CGFloat(index) * RowView.height, width: bounds.width - 16, height: RowView.height)
    }
    var y = 8 + shown
    if let trailingView {
      y += 6
      let pixel = 1 / max(1, window?.backingScaleFactor ?? 2)
      divider.isHidden = false
      divider.backgroundColor = NSColor.separatorColor.cgColor(in: appearance)
      divider.frame = CGRect(x: 8, y: y, width: bounds.width - 16, height: max(pixel, 1))
      y += 1 + 6
      trailingView.appearance = appearance
      trailingView.frame = CGRect(x: 8, y: y, width: bounds.width - 16, height: RowView.height)
    } else {
      divider.isHidden = true
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — keeps the suggestions up
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — keeps the suggestions up
  override func mouseEntered(with event: NSEvent) { keepAlive?() }

  final class FlippedView: NSView {
    override var isFlipped: Bool { true }
  }

  final class RowView: NSView {
    /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let app: AppState
    static let height: CGFloat = 10 + 16 + 2 + 14 + 10
    var tap: (() -> Void)?
    var enter: (() -> Void)?
    var press: (() -> Void)?
    private let surface = TwinStillLayer()
    private let luminosity = TwinStillLayer()
    private let burn = TwinStillLayer()
    private let icon = TwinStillLayer()
    private let title = twinG3Label("", font: .systemFont(ofSize: 13, weight: .medium), lines: 1)
    private let subtitle = twinG3Label("", font: .systemFont(ofSize: 11), color: .secondaryLabelColor, lines: 1)
    private var caps: [CALayer] = []
    private var row: Row?
    private var picked = false
    private var tracking: NSTrackingArea?

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      wantsLayer = true
      // `UltraDarkSurface`: black 10 % in luminosity, then #DADADA 92 % colour burn.
      surface.cornerRadius = TwinSuggestionList.rowCornerRadius
      surface.cornerCurve = .continuous
      surface.masksToBounds = true
      luminosity.backgroundColor = NSColor.black.withAlphaComponent(0.1).cgColor
      luminosity.compositingFilter = TwinCommandSurfaces.ciName("luminosityBlendMode")  // SwiftUI's luminosity
      burn.backgroundColor = NSColor(srgbRed: 0xDA / 255, green: 0xDA / 255, blue: 0xDA / 255, alpha: 0.92).cgColor
      burn.compositingFilter = "colorBurnBlendMode"
      surface.addSublayer(luminosity)
      surface.addSublayer(burn)
      for layer in [surface, luminosity, burn, icon] { layer.actions = ["opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "contents": NSNull()] }
      layer?.addSublayer(surface)
      layer?.addSublayer(icon)
      addSubview(title)
      addSubview(subtitle)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      TwinPointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ row: Row, selected: Bool) {
      guard row != self.row || selected != picked else { return }
      self.row = row
      picked = selected
      title.stringValue = row.title
      subtitle.stringValue = row.subtitle
      setAccessibilityLabel(row.title)
      setAccessibilitySelected(selected)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      surface.frame = bounds
      luminosity.frame = bounds
      burn.frame = bounds
      surface.opacity = picked ? 1 : 0
      title.textColor = .labelColor
      if let row, let drawn = TwinIconGlyph.draw(.symbol(row.icon), .init(color: NSColor.labelColor.opacity(0.8), fontSize: 13, size: 16, height: 16),
                                                 cache: nil, offline: true, appearance: appearance, scale: scale) {
        drawn.apply(to: icon)
        icon.contentsScale = scale
        icon.frame = drawn.frame.offsetBy(dx: 12, dy: (bounds.height - 16) / 2)
      }
      for cap in caps { cap.removeFromSuperlayer() }
      caps = []
      var right = bounds.width - 12
      if picked, let host = layer, let drawn = TwinKeycap.image("return", highlighted: true, size: 20, style: .text,
                                                                // `.text` caps take no theme colour (the port rule: no palette read here).
                                                                colors: TwinPaletteColors(), appearance: appearance, scale: scale) {
        right -= drawn.layout.width
        _ = TwinKeycap.place([drawn], in: &caps, parent: host, x: right, midY: bounds.midY, scale: scale)
      }
      let x: CGFloat = 12 + 16 + 7
      let t = title.intrinsicContentSize, s = subtitle.intrinsicContentSize
      let top = (bounds.height - (16 + 2 + 14)) / 2
      title.frame = CGRect(x: x - 2, y: top + (16 - t.height) / 2, width: max(0, min(t.width, right - x + 4)), height: t.height)
      subtitle.frame = CGRect(x: x - 2, y: top + 16 + 2 + (14 - s.height) / 2, width: max(0, min(s.width, right - x + 4)), height: s.height)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — highlights the suggestion
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — highlights the suggestion
    override func mouseEntered(with event: NSEvent) { enter?() }
    /// A press keeps the list alive through the field's blur (clicks can arrive without a prior hover).
    // Pointer action: none — keeps the suggestions up while pressed
    override func mouseDown(with event: NSEvent) { press?() }
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { tap?() }
    }
    override func accessibilityPerformPress() -> Bool { tap?(); return true }
  }
}
