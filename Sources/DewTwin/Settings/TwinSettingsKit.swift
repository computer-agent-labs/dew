import AppKit
import DewCore

/// The Settings window's visual system (UI/Preferences/SettingsComponents.swift, in AppKit): a page is a scrolling
/// column of named groups (24 pt apart) that fades over its last 24 pt; a group is a small grey label (12 pt semibold,
/// primary 62 %, on the rows' text edge) 8 pt over a rounded card (primary 4.5 % with a primary 8 % edge, r10); a card's
/// rows are a title (13 pt) and an optional grey subtitle (11 pt) with one control on the right edge, 14 pt in and 10
/// above and below (at least 40 pt), split by hairlines (primary 7 %, from the text edge).
@MainActor
enum TwinSettings {
  static let titleFont = NSFont.systemFont(ofSize: 13)
  static let subtitleFont = NSFont.systemFont(ofSize: 11)
  static let groupLabelFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
  static var secondaryText: NSColor { NSColor.labelColor.opacity(0.62) }
  /// Between groups (`SettingsMetrics.groupSpacing`).
  static let groupSpacing: CGFloat = 24

  /// A row's control.
  enum Control {
    case none
    case toggle(id: String?, disabled: Bool, disabledValue: Bool, get: () -> Bool, set: (Bool) -> Void)
    /// A menu at the picker width: its choices' titles, the chosen one's index, and what a pick does.
    case picker(id: String?, titles: [String], selected: () -> Int, pick: (Int) -> Void)
    case button(title: String, prominent: Bool, id: String?, action: () -> Void)
    /// The whole row leads somewhere: its value and a chevron.
    case link(value: String?, id: String?, action: () -> Void)
    /// A small spinner (`ProgressView().controlSize(.small)`).
    case spinner
  }

  struct Row {
    var title: String
    var subtitle: String?
    var control: Control = .none
    /// A row made by hand (the theme's tiles), its height at a width.
    var custom: ((CGFloat) -> (view: NSView, height: CGFloat))?
    /// The hand-made row is made once and keeps itself up to date (it observes what it shows: Theme's and App icon's
    /// cards), its `custom` handing back that same view each time: a change elsewhere on the page refreshes the other rows
    /// in place (a clicked switch slides) instead of building every group again.
    var customIsLive = false
    /// A row that belongs to the one above it, 20 pt further in (`SettingsMetrics.nestedIndent`).
    var indent: CGFloat = 0
    /// The button is greyed (`.disabled`, `StandardButtonStyle.disabledOpacity`) and does nothing.
    var controlDisabled = false
    /// A picker's width other than `SettingsMetrics.pickerWidth` (180).
    var controlWidth: CGFloat?
    /// Can't be used right now (`settingsUnavailable`: Dew isn't the default browser): the row at 45 %, its controls
    /// disabled, taking no clicks.
    var unavailable = false
    /// The row's frame for E2E (`.e2eFrame(_:)` on today's row), when it has one.
    var frameID: String?
    /// The row's own accessibility id (`.accessibilityIdentifier(_:)` on today's row: Sync's `preferences.sync.status`):
    /// the row is then one AX element named by its title, its control inside it.
    var accessibilityID: String?
    /// A second E2E frame on the row's control (`.e2eFrame(_:)` on today's button, beside the kit's own
    /// `preferences.button.<id>`: `account.signIn`, `preferences.sync.syncNow`).
    var controlFrameID: String?
    /// The control's accessibility id in place of the kit's (`preferences.picker.<id>`, …): today's hand-made controls
    /// name themselves (`preferences.advanced.downloadLocation`).
    var controlAccessibilityID: String?
    /// A picker's dividers: a divider above each of these choices (`DewChoice.dividerBefore`).
    var pickerDividersBefore: Set<Int> = []
    /// A picker's SF Symbols, by choice (`DewChoice.systemImage`).
    var pickerSymbols: [Int: String] = [:]
    /// A button row's value, in grey before its button (Waypoints' "3 waypoints · 1 paused", `LinkRulesRow`), and its
    /// accessibility id.
    var buttonValue: String?
    var buttonValueID: String?
    /// A default's extension that didn't install (`SettingsDefaultPicker`): the subtitle in Dew's orange with ⚠︎, and
    /// the strip under the row (`installProblem`) with what happens meanwhile and Try again.
    var warning = false
    var installProblem: InstallProblem?
    /// A button before the control, 12 pt from it (`SettingsToggle`'s `button`: Auto mode's Configure).
    var sideButton: SideButton?
    /// The subtitle on one line, cut at its end (`.lineLimit(1)`: How Tidy sorts' text), and its accessibility id.
    var subtitleOneLine = false
    var subtitleID: String?
  }

  /// `SettingsToggle.SideButton`: its title, its id (`preferences.button.<id>`) and what it does.
  struct SideButton {
    var title: String
    var id: String
    var action: () -> Void
  }

  /// `SettingsInstallProblem`'s inputs: what happens meanwhile, whether a retry runs (a spinner and "Installing…" in
  /// place of Try again), its E2E id's word, and the retry.
  struct InstallProblem {
    var meanwhile: String
    var isRetrying: Bool
    var id: String
    var retry: () -> Void
  }

  struct Group {
    var title: String?
    var footer: String?
    var rows: [Row]
    /// Space under the group (`.padding(.bottom, …)`: Settings › AI's Agents).
    var bottom: CGFloat = 0
  }

  /// What a page shows apart from its values: its groups, rows, their kinds and words. The same shape after a change
  /// keeps the rows and refreshes their values (a clicked switch slides, as today's keeps its switch); another rebuilds.
  static func shape(_ groups: [Group]) -> String {
    groups.map { g in header(g) + g.rows.map(rowShape).joined(separator: ";") }.joined(separator: "\n")
  }

  /// A group's own words and spacing, apart from its rows.
  static func header(_ g: Group) -> String { "\(g.title ?? "")#\(g.footer ?? "")#\(g.bottom)#" }

  /// One row's kind and words, apart from its values: a row of the same shape keeps its view (`refresh`).
  static func rowShape(_ r: Row) -> String {
    let kind: String
    switch r.control {
    case .none: kind = "none"
    case let .toggle(id, disabled, disabledValue, _, _): kind = "toggle:\(id ?? ""):\(disabled):\(disabledValue)"
    case let .picker(id, titles, _, _): kind = "picker:\(id ?? ""):\(titles.joined(separator: ","))"
    case let .button(title, prominent, id, _): kind = "button:\(title):\(prominent):\(id ?? "")"
    case let .link(value, id, _): kind = "link:\(value ?? ""):\(id ?? "")"
    case .spinner: kind = "spinner"
    }
    let menu = "\(r.pickerDividersBefore.sorted())\(r.pickerSymbols.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })"
    return "\(r.title)|\(r.subtitle ?? "")|\(kind)|\(r.custom == nil ? "" : r.customIsLive ? "live" : "custom")|\(r.indent)|\(r.controlDisabled)|\(r.controlWidth ?? -1)|\(r.unavailable)|\(r.frameID ?? "")|\(r.accessibilityID ?? "")|\(r.controlFrameID ?? "")|\(r.controlAccessibilityID ?? "")|\(menu)|\(r.buttonValueID ?? "")|\(r.warning)|\(r.installProblem.map { "\($0.id):\($0.isRetrying):\($0.meanwhile)" } ?? "")|\(r.sideButton.map { "\($0.title):\($0.id)" } ?? "")|\(r.subtitleOneLine)|\(r.subtitleID ?? "")"
  }
}

/// A tab's page (`SettingsPage`): the groups in a column that scrolls inside the fixed page height.
@MainActor
final class TwinSettingsPage: NSView {
  private let app: AppState
  private let scroll = NSScrollView()
  private let column = Flipped()
  private let fade = TwinStillGradientLayer()
  private let build: () -> [TwinSettings.Group]
  private var groups: [TwinSettingsGroupView] = []
  /// What the groups were built from: a change to it builds them again (SwiftUI's body re-reading what it shows).
  private var observation: TwinObservation?
  private var built: [TwinSettings.Group] = []
  /// The group (by title) the page opens scrolled to, at the top, on its first layout with a width; then `done`
  /// (today's `SettingsScrollMark`: the theme alert's Change Theme opens General at Look, the Theme row first).
  var opensScrolledTo: (group: String, done: () -> Void)?

  init(app: AppState, id: String?, build: @escaping () -> [TwinSettings.Group]) {
    self.app = app
    self.build = build
    super.init(frame: .zero)
    wantsLayer = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.documentView = column
    addSubview(scroll)
    // The last 24 pt fade to clear.
    fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
    scroll.wantsLayer = true
    scroll.layer?.mask = fade
    E2EViewFramesTwin.tag(scroll, id.map { "preferences.\($0).list" } ?? "preferences.page")
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      self.built = self.build()
      _ = self.app.palette.accent // the switches' colour
    }, changed: { [weak self] _ in self?.show() })
    show()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Built again from the settings (a value changed).
  func reload() {
    built = build()
    show()
  }

  /// Built again each time Dew comes to the front (`.onReceive(didBecomeActiveNotification)`: General's default-browser
  /// row, after System Settings).
  func reloadsOnActivation() {
    NotificationCenter.default.addObserver(self, selector: #selector(reloadIfShown), name: NSApplication.didBecomeActiveNotification, object: nil)
  }

  @objc private func reloadIfShown() {
    guard window != nil else { return }
    reload()
  }

  /// Built again when `name` is posted: a value changed outside the page (Nightly updates moved by the server).
  func reloads(on name: Notification.Name) {
    NotificationCenter.default.addObserver(self, selector: #selector(reloadIfShown), name: name, object: nil)
  }

  /// Each group's shape as last shown.
  private var shownShapes: [String] = []

  /// The groups shown from `built`. A field typed in keeps the keys: a kept row (`TwinKeptSettingsRow`) moved into a
  /// group made again leaves the window for a moment, which ended its field's editing (Pages & Links' rule field, clicked
  /// as the page's accent changed: the rule typed next went nowhere).
  private func show() {
    TwinKeptSettingsRow.keepingKeys(in: column) { showGroups() }
  }

  /// Group by group, in order: a group shown under the same header keeps its view. Same rows: they refresh in place
  /// (values, actions, and the accent: a new accent recolours each switch and button where it is, as today's controls
  /// keep their identity and only take the new tint). Rows came or went (a switch adding its nested rows: Use your files
  /// → Folders): it keeps the rows it still has, that switch included, so it slides as today's. Only a group whose header
  /// is new is made, and only a row whose shape changed. An accent change (Magic following the page in front) never
  /// replaces a control: a switch it replaced between the press and the release lost the click.
  private func showGroups() {
    let shapes = built.map { TwinSettings.shape([$0]) }
    let old = zip(groups, shownShapes).map { (view: $0, shape: $1) }
    var next = 0
    var shown: [TwinSettingsGroupView] = []
    for (k, group) in built.enumerated() {
      // The same group as shown first (untitled groups share a header: Account's), else one under the same header.
      let header = TwinSettings.header(group)
      if let found = old[next...].firstIndex(where: { $0.shape == shapes[k] }) ?? old[next...].firstIndex(where: { $0.view.header == header }) {
        for gone in old[next..<found] { gone.view.removeFromSuperview() }
        let view = old[found].view
        if shapes[k] == old[found].shape {
          view.refresh(group)
        } else {
          _ = view.update(group)
        }
        shown.append(view)
        next = found + 1
      } else {
        let view = makeGroup(group)
        column.addSubview(view)
        shown.append(view)
      }
    }
    for gone in old[next...] { gone.view.removeFromSuperview() }
    groups = shown
    shownShapes = shapes
    needsLayout = true
  }

  private func makeGroup(_ group: TwinSettings.Group) -> TwinSettingsGroupView {
    TwinSettingsGroupView(app: app, group: group) { [weak self] in self?.reload() }
  }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    fade.frame = scroll.bounds
    let h = max(1, bounds.height)
    fade.locations = [0, NSNumber(value: Double((h - 24) / h)), 1]
    var y: CGFloat = 4
    for (k, g) in groups.enumerated() {
      let gh = g.height(width: bounds.width)
      g.frame = CGRect(x: 0, y: y, width: bounds.width, height: gh)
      y += gh + built[k].bottom + (k + 1 < groups.count ? 24 : 0)
    }
    column.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, y + 24))
    if bounds.width > 0, let mark = opensScrolledTo,
       let index = built.firstIndex(where: { $0.title == mark.group }), index < groups.count {
      opensScrolledTo = nil
      let top = min(groups[index].frame.minY, max(0, column.frame.height - bounds.height))
      scroll.contentView.scroll(to: NSPoint(x: 0, y: top))
      scroll.reflectScrolledClipView(scroll.contentView)
      mark.done()
    }
  }

  final class Flipped: NSView { override var isFlipped: Bool { true } }
}

/// A Settings card's look (`.settingsCard()`): the fill (r10), its edge and the hairlines between rows, 14 pt in. One
/// source for every card drawn by hand: `TwinSettingsGroupView` and Settings › Shortcuts' `TwinShortcutCard`.
@MainActor
enum TwinSettingsCardLook {
  /// The layers' fixed parts, once.
  static func setUp(card: CALayer, edge: CAShapeLayer) {
    card.cornerRadius = 10
    card.cornerCurve = .continuous
    card.masksToBounds = true
    edge.fillColor = nil
    edge.lineWidth = 1
  }

  /// The card filling `cardRect`, its edge on a layer as big as the view (`bounds`).
  static func layout(card: CALayer, edge: CAShapeLayer, cardRect: CGRect, bounds: CGRect, appearance: NSAppearance) {
    card.frame = cardRect
    card.backgroundColor = NSColor.labelColor.opacity(0.045).cgColor(in: appearance)
    edge.frame = bounds
    edge.path = TwinShapes.continuous(cardRect.insetBy(dx: 0.5, dy: 0.5), radius: 9.5)
    edge.strokeColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
  }

  /// A hairline at `y` across a card `width` wide.
  static func layout(hairline: CALayer, y: CGFloat, width: CGFloat, appearance: NSAppearance) {
    hairline.frame = CGRect(x: 14, y: y, width: width - 14, height: 1)
    hairline.backgroundColor = NSColor.labelColor.opacity(0.07).cgColor(in: appearance)
  }
}

/// A named group (`SettingsGroup`).
@MainActor
final class TwinSettingsGroupView: NSView {
  private let app: AppState
  private var group: TwinSettings.Group
  private let changed: () -> Void
  private let label = TwinLabel(labelWithString: "")
  private let footer = TwinWrapLabel(wrappingLabelWithString: "")
  private let card = TwinStillLayer()
  private let edge = TwinStillShapeLayer()
  private var rows: [TwinSettingsRowView] = []
  private var hairlines: [CALayer] = []

  /// The group's title, footer and spacing as shown (`TwinSettings.header`): the page keeps the view for a group of the
  /// same header.
  var header: String { TwinSettings.header(group) }

  /// The same rows with new values (`TwinSettings.shape` unchanged).
  func refresh(_ group: TwinSettings.Group) {
    self.group = group
    for (view, row) in zip(rows, group.rows) { view.refresh(row) }
  }

  /// Rows came, went or changed kind under the same title and footer: each row of the same shape as one shown keeps its
  /// view (in order) with new values, the others are made, the gone ones leave. False: the title, footer or spacing
  /// changed (the group is made again).
  func update(_ new: TwinSettings.Group) -> Bool {
    guard TwinSettings.header(new) == TwinSettings.header(group) else { return false }
    let old = zip(rows, group.rows.map(TwinSettings.rowShape)).map { (view: $0, shape: $1) }
    var next = 0
    var kept: [TwinSettingsRowView] = []
    for row in new.rows {
      let shape = TwinSettings.rowShape(row)
      // A hand-made row keeps its row view too: `refresh` puts in the view its `custom` hands back when that's another
      // one (the sync tiles, made per build), and leaves a kept one in the window (a site-search row, a look card).
      if let found = old[next...].firstIndex(where: { $0.shape == shape }) {
        for gone in old[next..<found] { gone.view.removeFromSuperview() }
        old[found].view.refresh(row)
        kept.append(old[found].view)
        next = found + 1
      } else {
        let view = TwinSettingsRowView(app: app, row: row, changed: changed)
        addSubview(view)
        kept.append(view)
      }
    }
    for gone in old[next...] { gone.view.removeFromSuperview() }
    rows = kept
    group = new
    while hairlines.count < max(0, rows.count - 1) {
      let line = TwinStillLayer()
      layer?.addSublayer(line)
      hairlines.append(line)
    }
    while hairlines.count > max(0, rows.count - 1) { hairlines.removeLast().removeFromSuperlayer() }
    needsLayout = true
    return true
  }

  init(app: AppState, group: TwinSettings.Group, changed: @escaping () -> Void) {
    self.app = app
    self.group = group
    self.changed = changed
    super.init(frame: .zero)
    wantsLayer = true
    label.font = TwinSettings.groupLabelFont
    label.stringValue = group.title ?? ""
    label.isHidden = group.title == nil
    // `.accessibilityAddTraits(.isHeader)`: VoiceOver reads it as the group's heading.
    label.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
    // Today's heading is named by its words (`AXHeading label="Basics"`).
    label.setAccessibilityLabel(group.title)
    addSubview(label)
    TwinSettingsCardLook.setUp(card: card, edge: edge)
    layer?.addSublayer(card)
    layer?.addSublayer(edge)
    footer.font = TwinSettings.subtitleFont
    footer.isSelectable = false  // as the rows' subtitles: today's `Text` isn't selectable
    footer.stringValue = group.footer ?? ""
    footer.isHidden = group.footer == nil
    addSubview(footer)
    rows = group.rows.map { TwinSettingsRowView(app: app, row: $0, changed: changed) }
    for row in rows { addSubview(row) }
    for _ in rows.dropFirst() {
      let line = TwinStillLayer()
      layer?.addSublayer(line)
      hairlines.append(line)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat {
    var h: CGFloat = 0
    if !label.isHidden { h += ceil(label.intrinsicContentSize.height) + 8 }
    h += rows.reduce(0) { $0 + $1.height(width: width) } + CGFloat(max(0, rows.count - 1))
    if !footer.isHidden { h += 8 + ceil(footer.sizeThatFits(NSSize(width: width - 28 + 4, height: .greatestFiniteMagnitude)).height) }
    return h
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    var y: CGFloat = 0
    if !label.isHidden {
      label.textColor = TwinSettings.secondaryText
      let ls = label.intrinsicContentSize
      label.frame = CGRect(x: 14 - 2, y: 0, width: ls.width, height: ls.height)
      y += ceil(ls.height) + 8
    }
    let top = y
    for (k, row) in rows.enumerated() {
      if k > 0 {
        TwinSettingsCardLook.layout(hairline: hairlines[k - 1], y: y, width: bounds.width, appearance: appearance)
        y += 1
      }
      let h = row.height(width: bounds.width)
      row.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
    let cardRect = CGRect(x: 0, y: top, width: bounds.width, height: y - top)
    card.isHidden = rows.isEmpty
    edge.isHidden = rows.isEmpty
    TwinSettingsCardLook.layout(card: card, edge: edge, cardRect: cardRect, bounds: bounds, appearance: appearance)
    if !footer.isHidden {
      footer.textColor = TwinSettings.secondaryText
      let fs = footer.sizeThatFits(NSSize(width: bounds.width - 28 + 4, height: .greatestFiniteMagnitude))
      footer.frame = CGRect(x: 14 - 2, y: y + 8, width: bounds.width - 28 + 4, height: fs.height)
    }
  }
}

/// One row (`SettingsRow`, `SettingsToggle`, `SettingsPicker`, `SettingsButton`, `SettingsLinkRow`).
@MainActor
final class TwinSettingsRowView: NSView {
  private let app: AppState
  private var row: TwinSettings.Row
  private let changed: () -> Void

  /// The row's new values in place: a switch keeps its view (it slides on a click, as today's), a menu its pick; the
  /// actions are the new row's.
  func refresh(_ newRow: TwinSettings.Row) {
    row = newRow
    switch newRow.control {
    case let .toggle(_, disabled, disabledValue, get, set):
      guard let toggle = control as? NSSwitch else { return }
      TwinSettingsSwitch.tint(disabled || newRow.unavailable ? .secondaryLabelColor : app.palette.accent, toggle)
      let on: NSControl.StateValue = (disabled ? disabledValue : get()) ? .on : .off
      if toggle.state != on { toggle.state = on }
      // A row that can't be used keeps its switch greyed (`disable` at its making), now that an accent change refreshes it
      // in place instead of making it again.
      let enabled = !disabled && !newRow.unavailable
      if toggle.isEnabled != enabled { toggle.isEnabled = enabled }
      let changed = self.changed
      let target = ActionTarget { [weak toggle] in
        guard let toggle else { return }
        set(toggle.state == .on)
        changed()
      }
      toggle.target = target
      toggle.action = #selector(ActionTarget.run)
      objc_setAssociatedObject(toggle, "twin.action", target, .OBJC_ASSOCIATION_RETAIN)
    case let .picker(_, titles, selected, pick):
      guard let popup = control as? TwinLazyPopUp else { return }
      popup.set(Self.choices(titles, dividersBefore: newRow.pickerDividersBefore, symbols: newRow.pickerSymbols), selected: selected())
      let changed = self.changed
      popup.picked = { pick($0); changed() }
      popup.selected = selected
    case let .button(_, prominent, _, action):
      guard let button = control as? TwinStandardButton else { return }
      tintButton(button, prominent: prominent)
      if let text = newRow.buttonValue, value.stringValue != text { value.stringValue = text }
      if !newRow.controlDisabled {
        let changed = self.changed
        button.action = { action(); changed() }
      }
    case .none, .link, .spinner:
      break
    }
    if let side, let button = newRow.sideButton {
      let changed = self.changed
      side.action = { button.action(); changed() }
    }
    // A live hand-made row hands back the view it made; one that made another takes its place.
    if let make = newRow.custom {
      let made = make(max(1, bounds.width - newRow.indent)).view
      if made !== custom {
        custom?.removeFromSuperview()
        custom = made
        addSubview(made)
      }
    }
    needsLayout = true
  }

  /// The colour the button was last given, before `opacity` (which makes a new dynamic colour each time, never equal), so
  /// the button is recoloured (and laid out) only when its colour really changed.
  private var buttonTint: NSColor?

  /// `.simple(…, slim: true)`: the colour at 30 %, at 20 % while hovered; a prominent button's colour is the accent, so
  /// a new accent recolours it in place (`refresh`).
  private func tintButton(_ button: TwinStandardButton, prominent: Bool) {
    let color = prominent ? app.palette.accent : NSColor.secondaryLabelColor
    guard buttonTint.map({ $0 === color || $0 == color }) != true else { return }
    buttonTint = color
    button.color = color.opacity(0.3)
    button.hoveredColor = color.opacity(0.2)
  }

  private let title = TwinLabel(labelWithString: "")
  private let subtitle = TwinWrapLabel(wrappingLabelWithString: "")
  /// A default's extension that didn't install: its strip under the row's text and control (`SettingsDefaultPicker`).
  private var strip: TwinSettingsInstallStrip?
  private var control: NSView?
  /// `sideButton`'s button, before the control.
  private var side: TwinStandardButton?
  private var custom: NSView?
  private let chevron = TwinStillLayer()
  private let value = TwinLabel(labelWithString: "")
  private var hovering = false
  private var tracking: NSTrackingArea?

  init(app: AppState, row: TwinSettings.Row, changed: @escaping () -> Void) {
    self.app = app
    self.row = row
    self.changed = changed
    super.init(frame: .zero)
    wantsLayer = true
    title.font = TwinSettings.titleFont
    title.stringValue = row.title
    addSubview(title)
    subtitle.font = TwinSettings.subtitleFont
    // A wrapping label is selectable by default; today's `Text` isn't (no selection, no "show menu" for VoiceOver).
    subtitle.isSelectable = false
    subtitle.stringValue = row.subtitle ?? ""
    subtitle.isHidden = (row.subtitle ?? "").isEmpty
    if row.subtitleOneLine {
      subtitle.maximumNumberOfLines = 1
      subtitle.lineBreakMode = .byTruncatingTail
      subtitle.cell?.truncatesLastVisibleLine = true
    }
    if let id = row.subtitleID { TwinAccessibility.setIdentifier(id, on: subtitle) }
    addSubview(subtitle)
    if row.warning, let text = row.subtitle { subtitle.attributedStringValue = TwinSettingsInstallStrip.warning(text) }
    if let problem = row.installProblem {
      let strip = TwinSettingsInstallStrip(problem)
      addSubview(strip)
      self.strip = strip
    }
    switch row.control {
    case .none:
      break
    case let .toggle(id, disabled, disabledValue, get, set):
      let toggle = TwinSettingsSwitch()
      toggle.controlSize = .small
      // `SettingsToggle`'s `.tint(disabled || !isEnabled ? .secondary : CommandTheme(palette).accent)`: a row that can't
      // be used (`settingsUnavailable`'s `.disabled`) is `!isEnabled` too.
      TwinSettingsSwitch.tint(disabled || row.unavailable ? .secondaryLabelColor : app.palette.accent, toggle)
      toggle.state = (disabled ? disabledValue : get()) ? .on : .off
      toggle.isEnabled = !disabled
      let target = ActionTarget { [weak toggle] in
        guard let toggle else { return }
        set(toggle.state == .on)
        changed()
      }
      toggle.target = target
      toggle.action = #selector(ActionTarget.run)
      objc_setAssociatedObject(toggle, "twin.action", target, .OBJC_ASSOCIATION_RETAIN)
      toggle.setAccessibilityLabel(row.title)
      TwinAccessibility.setIdentifier("preferences.toggle.\(id ?? row.title)", on: toggle)
      E2EViewFramesTwin.tag(toggle, "preferences.toggle.\(id ?? row.title)")
      control = toggle
    case let .picker(id, titles, selected, pick):
      // `DewPopUpPicker` (main a29e95050): its menu holds the chosen item until it opens.
      let popup = TwinLazyPopUp()
      popup.isBordered = true
      popup.controlSize = .regular
      popup.set(Self.choices(titles, dividersBefore: row.pickerDividersBefore, symbols: row.pickerSymbols), selected: selected())
      popup.picked = { pick($0); changed() }
      popup.selected = selected
      // On its cell too: VoiceOver reads a popup through its cell.
      TwinAccessibility.setLabel(row.title, on: popup)
      TwinAccessibility.setIdentifier("preferences.picker.\(id ?? row.title)", on: popup)
      E2EViewFramesTwin.tag(popup, "preferences.picker.\(id ?? row.title)")
      control = popup
    case .spinner:
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.isIndeterminate = true
      spinner.startAnimation(nil)
      control = spinner
    case let .button(buttonTitle, prominent, id, action):
      let button = TwinStandardButton()
      let label = TwinLabel(labelWithString: buttonTitle)
      label.font = TwinSettings.titleFont
      button.content.addSubview(label)
      tintButton(button, prominent: prominent)
      if row.controlDisabled {
        button.alphaValue = 0.5
        button.scaleAmount = nil
        button.animatesHover = false
        button.setAccessibilityEnabled(false)
      } else {
        button.action = { action(); changed() }
      }
      button.setAccessibilityLabel(buttonTitle)
      button.setAccessibilityIdentifier("preferences.button.\(id ?? buttonTitle)")
      E2EViewFramesTwin.tag(button, "preferences.button.\(id ?? buttonTitle)")
      control = button
      if let text = row.buttonValue {
        value.stringValue = text
        value.font = TwinSettings.titleFont
        value.textColor = .secondaryLabelColor
        if let id = row.buttonValueID { TwinAccessibility.setIdentifier(id, on: value) }
        addSubview(value)
      }
    case let .link(linkValue, id, _):
      value.stringValue = linkValue ?? ""
      value.font = TwinSettings.titleFont
      value.textColor = .secondaryLabelColor
      value.isHidden = linkValue == nil
      addSubview(value)
      layer?.addSublayer(chevron)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
      // `SettingsLinkRow`'s `Button` reads its texts as its name: "Site Search, Type a keyword…", then the value.
      setAccessibilityLabel([row.title, row.subtitle ?? "", linkValue ?? ""].filter { !$0.isEmpty }.joined(separator: ", "))
      for text in [title, subtitle, value] { text.setAccessibilityElement(false) }
      setAccessibilityIdentifier("preferences.link.\(id ?? row.title)")
      E2EViewFramesTwin.tag(self, "preferences.link.\(id ?? row.title)")
      TwinPointer.button(self) { [weak self] in self.map { !$0.row.unavailable } ?? false }
    }
    if let control {
      addSubview(control)
      if let id = row.controlAccessibilityID { TwinAccessibility.setIdentifier(id, on: control) }
      if let id = row.controlFrameID { E2EViewFramesTwin.tag(control, id) }
    }
    if let button = row.sideButton {
      let side = TwinSettingsButton.make(app: app, title: button.title, id: button.id) { button.action(); changed() }
      addSubview(side)
      self.side = side
    }
    if let frameID = row.frameID { E2EViewFramesTwin.tag(self, frameID) }
    if let anchor = E2EViewFramesTwin.settingAnchor(forRowTitle: row.title) { E2EViewFramesTwin.anchor(self, anchor) }
    if let id = row.accessibilityID {
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel(row.title)
      setAccessibilityIdentifier(id)
    }
    if let make = row.custom {
      let made = make(600)
      custom = made.view
      addSubview(made.view)
      title.isHidden = true
      subtitle.isHidden = true
    }
    if row.unavailable {
      alphaValue = 0.45
      Self.disable(self)
      (control as? TwinStandardButton)?.isEnabled = false
    }
  }

  /// A picker's menu, as `DewPicker` draws its choices: each title tagged with its index (what `selected` and `pick`
  /// count), a divider above the ones `dividersBefore` names, an SF Symbol before the ones `symbols` names. A real pop-up
  /// button, so `dew ui click` lists its choices (dividers left out, the chosen one checked) and `dew ui pick` chooses
  /// one with Dew in the background, on macOS 27 too.
  /// A picker row's choices (`DewChoice`s: titles, dividers, symbols) for its pop-up.
  static func choices(_ titles: [String], dividersBefore: Set<Int>, symbols: [Int: String]) -> [TwinLazyPopUp.Choice] {
    titles.enumerated().map { index, title in
      TwinLazyPopUp.Choice(title, symbol: symbols[index], dividerBefore: dividersBefore.contains(index))
    }
  }

  /// A menu item's SF Symbol (`DewChoice.systemImage`) from `TwinSymbols`' cache: a template, so the menu draws it in
  /// its own colours (highlighted too), at the menu font's size.
  static func menuImage(_ symbol: String) -> NSImage? {
    guard let drawn = TwinSymbols.image(symbol, pointSize: NSFont.menuFont(ofSize: 0).pointSize, color: .black,
                                        appearance: NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing(),
                                        scale: NSScreen.main?.backingScaleFactor ?? 2) else { return nil }
    let image = NSImage(cgImage: drawn.image, size: drawn.size)
    image.isTemplate = true
    return image
  }

  /// `.disabled(true)`: every control in the row greyed.
  private static func disable(_ view: NSView) {
    for sub in view.subviews {
      (sub as? NSControl)?.isEnabled = false
      disable(sub)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { row.unavailable ? nil : super.hitTest(point) }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var controlSize: CGSize {
    guard let control else { return .zero }
    if let button = control as? TwinStandardButton, let label = button.content.subviews.first as? NSTextField {
      let s = label.intrinsicContentSize
      return CGSize(width: s.width - 4 + 8 + 20, height: s.height + 4)
    }
    // `.fixedSize()` in a `.frame(width: 180, alignment: .trailing)` slot: `DewPopUpPicker`'s ideal size, as wide as its
    // widest choice (main a29e95050; before it, SwiftUI's menu picker took the chosen title's), on the slot's right.
    if let popup = control as? TwinLazyPopUp { return popup.idealSize }
    if control is NSProgressIndicator { return CGSize(width: 16, height: 16) }
    return control.intrinsicContentSize
  }

  /// What today's `Spacer(minLength: 8)` between the words and the control keeps besides the gap `layout()` leaves: the
  /// spacer's 8 pt and the stack's spacing on its far side. `SettingsRow` (`HStack(spacing: 12)`): 12 + 8 + 12 = 32 pt
  /// from the words to the control, 20 pt from the row's edge with none (an `EmptyView` takes no spacing); a link row
  /// (`HStack(spacing: 8)`): 8 + 8 + 8 = 24 pt to its value or chevron. The twin had kept 12 (8 for a link), so a long
  /// subtitle wrapped a word or two later than today's (Account's Delete account, "with it" on its first line).
  private var spacerGap: CGFloat {
    if case .link = row.control { return 16 }
    return 20
  }

  /// The control's slot: a picker keeps its 180 pt (`SettingsPicker`'s frame) whatever its title's width.
  private var slotWidth: CGFloat {
    if control is NSPopUpButton { return row.controlWidth ?? 180 }
    return controlSize.width
  }

  /// A centred child's top on the pixel grid as SwiftUI puts it: half a pixel goes up (a 20 pt switch in a 53 pt row
  /// is 16 pt down, not 16.5; frames read in both apps, 19 Nov).
  private func snapCentre(_ v: CGFloat) -> CGFloat {
    let scale = window?.backingScaleFactor ?? 2
    return ((v * scale) - 0.5).rounded(.up) / scale
  }

  func height(width: CGFloat) -> CGFloat {
    if let make = row.custom { return make(width - row.indent).height }
    let top = topHeight(width: width)
    // The strip: 14 pt in at the sides, 2 pt into the row above it, 10 pt under it.
    guard let strip else { return top }
    return top - 2 + strip.height(width: width - 28 - row.indent) + 10
  }

  /// Where the words' room ends in a row `width` wide, before `spacerGap`: what `layout()` leaves of the row once its
  /// chevron and value (a link), its control and a button's value are placed, so the height is measured at the width the
  /// words are laid out at.
  private func textEnd(width: CGFloat) -> CGFloat {
    var end = width - 14
    if case .link = row.control {
      if let image = TwinSymbols.image("chevron.right", pointSize: 11, weight: .semibold, color: .secondaryLabelColor,
                                       appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2) {
        end -= image.size.width + 8
      }
      if !value.isHidden { end -= value.intrinsicContentSize.width - 4 + 8 }
    }
    if let control {
      end = (control is NSPopUpButton ? end - slotWidth : end - controlSize.width) - 12
      if case .button = row.control, value.superview === self { end -= value.intrinsicContentSize.width - 4 + 12 }
    }
    if let side { end -= TwinSettingsButton.size(side).width + 12 }
    return end
  }

  /// The subtitle's size at a text width: one line for `subtitleOneLine` (as wide as the text has room for).
  private func subtitleSize(_ textWidth: CGFloat) -> CGSize {
    guard row.subtitleOneLine else { return subtitle.sizeThatFits(NSSize(width: textWidth + 4, height: .greatestFiniteMagnitude)) }
    let font = subtitle.font ?? TwinSettings.subtitleFont
    return CGSize(width: textWidth + 4, height: ceil(font.ascender - font.descender + font.leading))
  }

  /// The row's own part (its text and control), above a strip.
  private func topHeight(width: CGFloat) -> CGFloat {
    let textWidth = max(0, textEnd(width: width) - 14 - row.indent - spacerGap)
    var h = ceil(title.intrinsicContentSize.height)
    if !subtitle.isHidden { h += 3 + ceil(subtitleSize(textWidth).height) }
    // A picker taller than the text sets the row's height (`settingsRowPadding`: 10 pt above and below the HStack).
    if control is NSPopUpButton { h = max(h, controlSize.height) }
    return max(40, h + 20)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    if let custom, let make = row.custom {
      custom.frame = CGRect(x: row.indent, y: 0, width: bounds.width - row.indent, height: make(bounds.width - row.indent).height)
      return
    }
    let rowHeight = strip == nil ? bounds.height : topHeight(width: bounds.width)
    var end = bounds.width - 14
    if case .link = row.control {
      layer?.backgroundColor = NSColor.labelColor.opacity(hovering ? 0.04 : 0).cgColor(in: appearance)
      if let image = TwinSymbols.image("chevron.right", pointSize: 11, weight: .semibold, color: .secondaryLabelColor, appearance: appearance,
                                       scale: window?.backingScaleFactor ?? 2) {
        image.apply(to: chevron)
        end -= image.size.width
        chevron.frame = CGRect(x: end, y: (rowHeight - image.size.height) / 2, width: image.size.width, height: image.size.height)
        end -= 8
      }
      if !value.isHidden {
        let vs = value.intrinsicContentSize
        end -= vs.width - 4
        value.frame = CGRect(x: end - 2, y: (rowHeight - vs.height) / 2, width: vs.width, height: vs.height)
        end -= 8
      }
    }
    if let control {
      let s = controlSize
      control.frame = CGRect(x: end - s.width, y: snapCentre((rowHeight - s.height) / 2), width: s.width, height: s.height)
      if let button = control as? TwinStandardButton, let label = button.content.subviews.first as? NSTextField {
        let ls = label.intrinsicContentSize
        label.frame = CGRect(x: (s.width - ls.width) / 2, y: (s.height - ls.height) / 2, width: ls.width, height: ls.height)
      }
      end = (control is NSPopUpButton ? control.frame.maxX - slotWidth : control.frame.minX) - 12
      if case .button = row.control, value.superview === self {
        let vs = value.intrinsicContentSize
        end -= vs.width - 4
        value.frame = CGRect(x: end - 2, y: (rowHeight - vs.height) / 2, width: vs.width, height: vs.height)
        end -= 12
      }
    }
    if let side {
      let s = TwinSettingsButton.size(side)
      TwinSettingsButton.place(side, at: CGPoint(x: end - s.width, y: snapCentre((rowHeight - s.height) / 2)))
      end = side.frame.minX - 12
    }
    title.textColor = .labelColor
    if !row.warning { subtitle.textColor = TwinSettings.secondaryText }
    let ts = title.intrinsicContentSize
    let lead = 14 + row.indent
    let textWidth = max(0, end - lead - spacerGap)
    let ss = subtitle.isHidden ? .zero : subtitleSize(textWidth)
    let block = ts.height + (subtitle.isHidden ? 0 : 3 + ss.height)
    let top = snapCentre((rowHeight - block) / 2)
    title.frame = CGRect(x: lead - 2, y: top, width: min(ts.width, textWidth + 4), height: ts.height)
    subtitle.frame = CGRect(x: lead - 2, y: top + ts.height + 3, width: textWidth + 4, height: ss.height)
    if let strip {
      let sw = bounds.width - 28 - row.indent
      strip.frame = CGRect(x: 14 + row.indent, y: rowHeight - 2, width: sw, height: strip.height(width: sw))
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    guard case .link = row.control else { return }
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
  /// A link row is a button (today's SwiftUI Button): it takes its own mouse-down (not passed on up the chain), acts on a
  /// release inside it after that press, and takes the first click in an inactive window, as the hosting view does.
  private var linkPressed = false
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
    if case .link = row.control { return true }
    return super.acceptsFirstMouse(for: event)
  }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    guard case .link = row.control else { return super.mouseDown(with: event) }
    linkPressed = true
  }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard case let .link(_, _, action) = row.control else { return }
    defer { linkPressed = false }
    guard linkPressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    action()
  }

  /// VoiceOver's press on a link row, as a click.
  override func accessibilityPerformPress() -> Bool {
    guard case let .link(_, _, action) = row.control, !row.unavailable else { return false }
    action()
    return true
  }

  /// A control's action as a closure.
  final class ActionTarget: NSObject {
    let perform: () -> Void
    init(_ perform: @escaping () -> Void) { self.perform = perform }
    @objc func run() { perform() }
  }
}

/// SwiftUI's switch `Toggle` to VoiceOver: a checkbox of subrole AXToggle. NSSwitch answers AXButton / AXSwitch from its
/// own getters, which a role or subrole set on it doesn't change (axdump md walk at 16011266d: `AXButton/AXSwitch`).
final class TwinSettingsSwitch: NSSwitch {
  override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
  override func accessibilitySubrole() -> NSAccessibility.Subrole? { .toggle }

  /// The tint while its window is key. SwiftUI's `.tint` reaches the NSSwitch only while the window is key (the control
  /// is active): in an inactive window, as while Settings › Shortcuts' recording popover has the keys, today's switches
  /// draw the Mac's grey track (measured 19 Nov: ~430k px over 2/255 on that still).
  var activeTint: NSColor? { didSet { applyTint() } }
  private var keyObservers: [NSObjectProtocol] = []

  static func tint(_ color: NSColor?, _ toggle: NSSwitch) {
    if let toggle = toggle as? TwinSettingsSwitch { toggle.activeTint = color } else { TwinAccent.apply(color, to: toggle) }
  }

  private func applyTint() { TwinAccent.apply(window?.isKeyWindow == false ? nil : activeTint, to: self) }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    for o in keyObservers { NotificationCenter.default.removeObserver(o) }
    keyObservers = []
    guard let window else { return }
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.applyTint() }
      })
    }
    applyTint()
  }
}

/// The strip under a default's row whose extension didn't install (`SettingsInstallProblem`): "<meanwhile> Dew tries again
/// next time it opens." (11 pt, the label colour at 75 %, wrapping), and at its right Try again (the rows' bordered button,
/// `preferences.button.<id>.retry`), or while that runs a small spinner and "Installing…" (at least 22 pt high); 10 pt in
/// on the left, 6 on the right, 5 above and below, on Dew's orange at 12 % (r7).
@MainActor
final class TwinSettingsInstallStrip: NSView {
  private let text = TwinWrapLabel(wrappingLabelWithString: "")
  private let button: TwinStandardButton?
  private let buttonLabel: TwinLabel?
  private let spinner: NSProgressIndicator?
  private let installing: TwinLabel?
  private let fill = CALayer()

  /// The row's subtitle as a problem Dew is fixing: ⚠︎ and the words, in Dew's orange (`SettingsRowText`'s `warning`).
  static func warning(_ subtitle: String) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let font = TwinSettings.subtitleFont
    if let image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: .regular)) {
      let attachment = NSTextAttachment()
      attachment.image = image
      out.append(NSAttributedString(attachment: attachment))
      out.append(NSAttributedString(string: " "))
    }
    out.append(NSAttributedString(string: subtitle))
    out.addAttributes([.font: font, .foregroundColor: Swatch.orange], range: NSRange(location: 0, length: out.length))
    return out
  }

  init(_ problem: TwinSettings.InstallProblem) {
    if problem.isRetrying {
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .mini
      spinner.isIndeterminate = true
      spinner.startAnimation(nil)
      self.spinner = spinner
      let label = TwinLabel(labelWithString: "Installing…")
      label.font = TwinSettings.subtitleFont
      label.textColor = TwinSettings.secondaryText
      installing = label
      button = nil
      buttonLabel = nil
    } else {
      let button = TwinStandardButton()
      let label = TwinLabel(labelWithString: "Try again")
      label.font = TwinSettings.titleFont
      button.content.addSubview(label)
      button.color = NSColor.secondaryLabelColor.opacity(0.3)
      button.hoveredColor = NSColor.secondaryLabelColor.opacity(0.2)
      button.action = problem.retry
      button.setAccessibilityLabel("Try again")
      button.setAccessibilityIdentifier("preferences.button.\(problem.id).retry")
      E2EViewFramesTwin.tag(button, "preferences.button.\(problem.id).retry")
      self.button = button
      buttonLabel = label
      spinner = nil
      installing = nil
    }
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(fill)
    text.isSelectable = false
    text.font = TwinSettings.subtitleFont
    text.stringValue = "\(problem.meanwhile) Dew tries again next time it opens."
    addSubview(text)
    for view in [button, spinner, installing] as [NSView?] { if let view { addSubview(view) } }
    E2EViewFramesTwin.tag(self, "preferences.\(problem.id).problem")
    if let spinner { E2EViewFramesTwin.tag(spinner, "preferences.\(problem.id).installing") }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var trailingSize: CGSize {
    if let buttonLabel {
      let s = buttonLabel.intrinsicContentSize
      return CGSize(width: s.width - 4 + 8 + 20, height: s.height + 4)
    }
    let s = installing?.intrinsicContentSize ?? .zero
    return CGSize(width: 12 + 6 + s.width - 4, height: max(22, s.height))
  }

  private func textHeight(_ width: CGFloat) -> CGFloat {
    let w = max(0, width - 10 - 6 - trailingSize.width - 8)
    return ceil(text.sizeThatFits(NSSize(width: w + 4, height: .greatestFiniteMagnitude)).height)
  }

  func height(width: CGFloat) -> CGFloat { max(textHeight(width), trailingSize.height) + 10 }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    TwinShapes.fill(fill, bounds, radius: 7)
    fill.backgroundColor = Swatch.orange.opacity(0.12).cgColor(in: appearance)
    CATransaction.commit()
    text.textColor = NSColor.labelColor.opacity(0.75)
    let t = trailingSize
    let tx = bounds.width - 6 - t.width
    let th = textHeight(bounds.width)
    text.frame = CGRect(x: 10 - 2, y: (bounds.height - th) / 2, width: max(0, tx - 8 - 10) + 4, height: th)
    if let button, let buttonLabel {
      button.frame = CGRect(x: tx, y: (bounds.height - t.height) / 2, width: t.width, height: t.height)
      let ls = buttonLabel.intrinsicContentSize
      buttonLabel.frame = CGRect(x: (t.width - ls.width) / 2, y: (t.height - ls.height) / 2, width: ls.width, height: ls.height)
    }
    if let spinner, let installing {
      spinner.frame = CGRect(x: tx, y: (bounds.height - 12) / 2, width: 12, height: 12)
      let s = installing.intrinsicContentSize
      installing.frame = CGRect(x: tx + 12 + 6 - 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
