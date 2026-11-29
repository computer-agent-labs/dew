import AppKit
import DewCore

/// Settings' search (UI/Preferences/SettingsSearch+SwiftUI.swift's `SettingsSearchPage`, in AppKit): the results
/// as a page in place of the tab's, a group per tab under its name, in the tabs' order,
/// each result a row of the group's card. The index and the matching are SettingsSearch.swift's, the jump
/// SettingsJump.swift's; TwinPreferences holds the text and the held row, and keeps the tab's page under this one.
@MainActor
final class TwinSettingsSearchPage: NSView {
  /// The title row's field (`SettingsSearchField.width`).
  static let fieldWidth: CGFloat = 300

  private let app: AppState
  private let env: CommandEnvironment
  private var page: TwinSettingsPage?
  private var rows: [TwinSettingsSearchRow] = []
  private(set) var results: [SettingsSearchEntry] = []
  private var query = ""
  /// The accent, read through `accentObservation`.
  private var accentObservation: TwinObservation?
  /// A row clicked outside its control.
  var pick: ((SettingsSearchEntry) -> Void)?

  /// The held row: lit, and scrolled into view as ↑↓ move it.
  var held = 0 {
    didSet {
      guard held != oldValue else { return }
      for (index, row) in rows.enumerated() { row.held = index == held }
      scrollToHeld()
    }
  }

  init(app: AppState, env: CommandEnvironment) {
    self.app = app
    self.env = env
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Settings search results")
    setAccessibilityIdentifier("preferences.search.page")
    E2EViewFramesTwin.tag(self, "preferences.search.page")
    accentObservation = TwinObservation(value: { [weak app] in app?.palette.accent }, changed: { [weak self] _ in
      guard let self else { return }
      for row in self.rows { row.accent = self.app.palette.accent }
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The results for `query` (already in the tabs' order), the held one lit. The rows are made again only when the
  /// results change: a control flipped keeps the page as it is.
  func show(query: String, results: [SettingsSearchEntry], held: Int) {
    if results != self.results || query != self.query || page == nil {
      self.query = query
      self.results = results
      let accent = app.palette.accent
      rows = results.map { entry in
        let row = TwinSettingsSearchRow(app: app, env: env, entry: entry, query: query, accent: accent)
        row.pick = { [weak self] in self?.pick?(entry) }
        return row
      }
      page?.removeFromSuperview()
      let groups = Self.groups(query: query, results: results, rows: rows)
      let made = TwinSettingsPage(app: app, id: "search") { groups }
      addSubview(made)
      page = made
      needsLayout = true
    }
    self.held = held
    for (index, row) in rows.enumerated() { row.held = index == held }
  }

  /// A group per tab with results, under the tab's name; nothing found, one card saying so.
  private static func groups(query: String, results: [SettingsSearchEntry], rows: [TwinSettingsSearchRow]) -> [TwinSettings.Group] {
    func custom(_ view: NSView, id: String) -> TwinSettings.Row {
      // The row's title is never shown (a hand-made row) and names no setting, so the page's row isn't anchored as one.
      var row = TwinSettings.Row(title: id)
      row.custom = { _ in (view, TwinSettingsSearchRow.height) }
      row.customIsLive = true
      return row
    }
    guard !results.isEmpty else {
      let empty = TwinLabel(labelWithString: "No settings match “\(query)”.")
      empty.font = TwinSettings.titleFont
      empty.textColor = TwinSettings.secondaryText
      empty.alignment = .center
      return [TwinSettings.Group(title: nil, footer: nil, rows: [custom(Centred(empty), id: "search.empty")])]
    }
    let tabs = PreferencesCategory.allCases.filter { tab in results.contains { $0.tab.isSameTab(as: tab) } }
    return tabs.map { tab in
      let inTab = zip(results, rows).filter { $0.0.tab.isSameTab(as: tab) }
      return TwinSettings.Group(title: tab.name, footer: nil, rows: inTab.map { custom($0.1, id: $0.0.anchor) })
    }
  }

  /// A label centred in its row.
  private final class Centred: NSView {
    let label: NSTextField
    init(_ label: NSTextField) {
      self.label = label
      super.init(frame: .zero)
      addSubview(label)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
      super.layout()
      let size = label.intrinsicContentSize
      label.frame = CGRect(x: 0, y: (bounds.height - size.height) / 2, width: bounds.width, height: size.height)
    }
  }

  override func layout() {
    super.layout()
    page?.frame = bounds
    scrollToHeld()
  }

  /// The held row in view, only as far as it takes (8 pt to spare).
  private func scrollToHeld() {
    guard rows.indices.contains(held), rows[held].window != nil else { return }
    rows[held].scrollToVisible(rows[held].bounds.insetBy(dx: 0, dy: -8))
  }
}

/// One result (`SettingsSearchResultRow`): the tab's icon (13 pt), the label (13 pt, the typed parts bold), its place
/// ("General › Look", 11 pt, primary 62 %) and on the right the setting's own switch or menu (changed right there, the
/// results stay) or a chevron. A click elsewhere on the row jumps. Held: the page row's emboss on the accent at 14 %, r8.
@MainActor
final class TwinSettingsSearchRow: NSView {
  /// Today's tap area takes no click into a window that isn't key or with Dew behind (its SwiftUI gesture ignores the
  /// window-activating click); a background test run's posted press is no such click (`TwinActivatingPress`).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !TwinActivatingPress.isActivating(in: window) }
  // No first mouse, as today's result row: an `.onTapGesture`, which SwiftUI keeps from the click that makes the
  // window key (the first-click spec's tap areas). Its words are its own (a label says yes to that click and hands it
  // on); its switch or menu answers for itself.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    if let control, hit === control || hit.isDescendant(of: control) { return hit }
    return self
  }
  static let height: CGFloat = 44
  static let menuWidth: CGFloat = 150

  let entry: SettingsSearchEntry
  private let app: AppState
  private let env: CommandEnvironment
  private let fill = TwinStillShapeLayer()
  private let emboss = TwinEmboss()
  private let icon = TwinStillLayer()
  private let label = TwinLabel(labelWithString: "")
  private let path = TwinLabel(labelWithString: "")
  private let chevron = TwinStillLayer()
  private var control: NSView?
  var pick: (() -> Void)?
  var held = false { didSet { if held != oldValue { needsLayout = true } } }
  var accent: NSColor { didSet { if accent != oldValue { tint(); needsLayout = true } } }

  init(app: AppState, env: CommandEnvironment, entry: SettingsSearchEntry, query: String, accent: NSColor) {
    self.app = app
    self.env = env
    self.entry = entry
    self.accent = accent
    super.init(frame: .zero)
    wantsLayer = true
    for l in [fill, icon, chevron] as [CALayer] {
      l.actions = ["path": NSNull(), "fillColor": NSNull(), "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    }
    layer?.addSublayer(emboss.shadow)
    layer?.addSublayer(fill)
    layer?.addSublayer(emboss.light)
    layer?.addSublayer(icon)
    label.attributedStringValue = Self.label(entry.label, query: query)
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    label.setAccessibilityElement(false)
    addSubview(label)
    path.font = TwinSettings.subtitleFont
    path.textColor = TwinSettings.secondaryText
    path.stringValue = entry.path
    path.lineBreakMode = .byTruncatingTail
    path.maximumNumberOfLines = 1
    path.setAccessibilityElement(false)
    addSubview(path)
    makeControl()
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel([entry.label, entry.path].joined(separator: ", "))
    setAccessibilityIdentifier("preferences.search.result.\(entry.anchor)")
    E2EViewFramesTwin.tag(self, "preferences.search.result.\(entry.anchor)")
    TwinPointer.button(self)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The label with each word's start that a typed word begins in bold (`SettingsSearch.matchedRanges`).
  static func label(_ text: String, query: String) -> NSAttributedString {
    let out = NSMutableAttributedString(string: text, attributes: [.font: TwinSettings.titleFont, .foregroundColor: NSColor.labelColor])
    let bold = NSFont.systemFont(ofSize: TwinSettings.titleFont.pointSize, weight: .bold)
    for range in SettingsSearch.matchedRanges(in: text, for: query) {
      out.addAttribute(.font, value: bold, range: NSRange(range, in: text))
    }
    return out
  }

  /// The setting's own switch or menu (`SettingsSearch.liveControl`), read and written through `DewSettings.set` as the
  /// page's row is; nil, a chevron.
  private func makeControl() {
    let env = self.env
    switch SettingsSearch.liveControl(entry) {
    case .toggle(let setting):
      let toggle = TwinSettingsSwitch()
      toggle.controlSize = .small
      toggle.state = setting.get(env) == "true" ? .on : .off
      let target = TwinSettingsRowView.ActionTarget { [weak toggle] in
        guard let toggle else { return }
        _ = try? DewSettings.set(setting.key, to: toggle.state == .on ? "true" : "false", env: env)
        // What the setting is now (it can refuse).
        toggle.state = setting.get(env) == "true" ? .on : .off
      }
      toggle.target = target
      toggle.action = #selector(TwinSettingsRowView.ActionTarget.run)
      objc_setAssociatedObject(toggle, "twin.action", target, .OBJC_ASSOCIATION_RETAIN)
      toggle.setAccessibilityLabel(entry.label)
      toggle.setAccessibilityIdentifier("preferences.search.toggle.\(setting.key)")
      E2EViewFramesTwin.tag(toggle, "preferences.search.toggle.\(setting.key)")
      control = toggle
    case let .menu(setting, choices):
      let popup = TwinLazyPopUp()
      popup.isBordered = true
      popup.controlSize = .regular
      let selected = { choices.firstIndex { $0.value == setting.get(env) } }
      popup.set(choices.map { TwinLazyPopUp.Choice($0.title) }, selected: selected())
      popup.picked = { index in _ = try? DewSettings.set(setting.key, to: choices[index].value, env: env) }
      popup.selected = selected
      TwinAccessibility.setLabel(entry.label, on: popup)
      TwinAccessibility.setIdentifier("preferences.search.picker.\(setting.key)", on: popup)
      E2EViewFramesTwin.tag(popup, "preferences.search.picker.\(setting.key)")
      control = popup
    case nil:
      layer?.addSublayer(chevron)
    }
    if let control { addSubview(control) }
    tint()
  }

  private func tint() {
    if let toggle = control as? TwinSettingsSwitch { TwinSettingsSwitch.tint(accent, toggle) }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let dark = ColorMath.isDark(appearance)
    // The held row: the page row's emboss over the accent at 14 %.
    fill.isHidden = !held
    fill.frame = bounds
    fill.path = TwinShapes.continuous(bounds, radius: 8)
    fill.fillColor = accent.opacity(0.14).cgColor(in: appearance)
    emboss.update(rect: bounds, cornerRadius: 8, dark: dark, isOn: held)
    var x: CGFloat = 10
    let iconColor = held ? accent : NSColor.labelColor.opacity(0.55)
    if let drawn = TwinIconGlyph.draw(entry.tab.icon, .init(color: iconColor, fontSize: 13, weight: .medium, size: 18, height: 18), cache: nil,
                                      offline: true, appearance: appearance, scale: scale) {
      drawn.apply(to: icon)
      icon.frame = TwinTextPixels.snapped(drawn.frame.offsetBy(dx: x, dy: (bounds.height - 18) / 2), in: self)
    }
    x += 18 + 10
    var end = bounds.width - 10
    if let control {
      let size: CGSize
      if let popup = control as? TwinLazyPopUp {
        size = CGSize(width: Self.menuWidth, height: popup.idealSize.height)
      } else {
        size = control.fittingSize
      }
      control.frame = CGRect(x: end - size.width, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
      end = control.frame.minX - 8
    } else if let image = TwinSymbols.image("chevron.right", pointSize: 11, weight: .semibold, color: NSColor.labelColor.opacity(0.4),
                                            appearance: appearance, scale: scale) {
      image.apply(to: chevron)
      chevron.frame = CGRect(x: end - image.size.width, y: (bounds.height - image.size.height) / 2, width: image.size.width,
                             height: image.size.height)
      end = chevron.frame.minX - 8
    }
    // `VStack(alignment: .leading, spacing: 1)` of the label and the path, centred in the row.
    let ls = label.intrinsicContentSize, ps = path.intrinsicContentSize
    let top = (bounds.height - ls.height - 1 - ps.height) / 2
    label.frame = CGRect(x: x - 2, y: top, width: max(0, min(ls.width, end - x + 4)), height: ls.height)
    path.frame = CGRect(x: x - 2, y: top + ls.height + 1, width: max(0, min(ps.width, end - x + 4)), height: ps.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { pick?() }
  }

  /// VoiceOver's press, as a click.
  override func accessibilityPerformPress() -> Bool {
    pick?()
    return true
  }
}
