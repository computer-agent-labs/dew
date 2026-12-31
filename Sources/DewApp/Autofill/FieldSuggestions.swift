import AppKit
import DewCore

/// Over a page view (its frame, top left): the saved logins under the focused login field
/// (`CredentialsSuggestionsOverlay`), or the saved addresses and cards under an address or card field
/// (`AutofillSuggestionsOverlay`). The list hangs 2 pt under the field, its left at the field's (kept inside the page),
/// the script's CSS pixels turned into points (× devicePixelRatio / backing scale, so page zoom counts). It fades in
/// and out on the change's animation: at once when there's none, as with the controllers' changes. Clicks reach it
/// only while it shows.
@MainActor
final class SuggestionsOverlay: NSView {
  enum Source {
    case passwords(PasswordsSystem)
    case autofill(AutofillSystem)
  }

  private let source: Source
  private let tabID: UUID
  private let app: AppState
  private let cardShadow = CardShadow(style: .glassPanel)
  private var list: SuggestionList?
  private var observation: StateObservation?
  /// What the list shows, as `sync` read it (`layout()` reads only this).
  private var shown: Model?

  init(app: AppState, source: Source, tabID: UUID) {
    self.app = app
    self.source = source
    self.tabID = tabID
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(cardShadow)
    observation = StateObservation(value: { [weak self] in self?.model() }, changed: { [weak self] motion in self?.sync(motion: motion) })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Moved into a window: a list placed before it had one (made with its page, `PageSuggestions`) had no scale of its own
  /// to read, and is placed again.
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    sync()
  }

  /// The page's CSS px × its `devicePixelRatio` are its window's pixels: points at the window's own backing scale, not the
  /// main screen's (another screen, of another scale, can have the keyboard or the menu bar).
  private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

  /// The page's zoom (its CSS px to points) as it came with the ratio the page sent: that ratio over the window's scale
  /// then. It stays until the page sends a new ratio. A screen of another scale changes the ratio and the window's scale,
  /// which arrive at different moments, and the page's zoom level and width fit change the ratio, which comes with the
  /// field's place as the page lays out again; in between, the zoom that came is still the page's. Kept only once there's
  /// a window to read.
  private var zoomAsCame: (dpr: Double, zoom: CGFloat)?

  private func zoom(dpr: Double) -> CGFloat {
    if let came = zoomAsCame, came.dpr == dpr { return came.zoom }
    let zoom = CGFloat(dpr) / max(backingScale, 1)
    if window != nil { zoomAsCame = (dpr, zoom) }
    return zoom
  }

  /// What the list shows now: its rows, the highlighted one, where the field is (points, in the page), and its actions.
  struct Model: Equatable {
    var rows: [SuggestionList.Row]
    var trailing: SuggestionList.Row?
    var selected: Int
    var field: CGRect
    /// A new-password box's list: its first row has the button that unfolds `controls`.
    var isNewPassword = false
    var controls: PasswordsController.StrongControls?
  }

  private func model() -> Model? {
    switch source {
    case .passwords(let system):
      guard let s = system.controller.suggestions[tabID], s.visible, system.controller.isActive, let rect = s.pageRect else { return nil }
      let scale = zoom(dpr: s.devicePixelRatio)
      let field = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
      if s.isNewPassword {
        // A new-password box: the password itself, readable before the pick.
        let rows = s.strongPasswords.enumerated().map { index, password in
          SuggestionList.Row(icon: index == 0 ? "key.fill" : "textformat.abc", title: index == 0 ? "Use a strong password" : "Use one without symbols",
                             subtitle: password, subtitleIsPassword: true)
        }
        return Model(rows: rows, trailing: nil, selected: s.selectedIndex, field: field, isNewPassword: true, controls: s.controls)
      }
      // Passkeys first (the page's passkey autofill request, patch 0067), then a phone or security key, then logins.
      // On a one-time-code field, only the site's logins that have a code, and nothing else; a pick fills the code.
      var rows = s.passkeys.map { p in
        SuggestionList.Row(icon: "person.badge.key.fill", title: p.accountName.isEmpty ? "Passkey" : p.accountName,
                               subtitle: "Passkey for \(p.rpID)")
      }
      if s.offersOtherDevice {
        rows.append(SuggestionList.Row(icon: "iphone", title: "Use a phone or security key", subtitle: "Passkey on another device"))
      }
      rows += s.credentials.map { c in
        SuggestionList.Row(icon: s.isCode ? "lock.rotation" : "key.fill", title: c.username.isEmpty ? "(no username)" : c.username,
                               subtitle: s.isCode ? "One-time code from \(c.prettyHostWithLabel)" : "from \(c.prettyHostWithLabel)")
      }
      rows += s.kept.map { kept in
        SuggestionList.Row(icon: "key.fill", title: kept.kind == .suggested ? "Suggested password" : "Previous password",
                           subtitle: [kept.username, kept.date.formatted(date: .abbreviated, time: .omitted)].filter { !$0.isEmpty }.joined(separator: " · "))
      }
      if !s.isCode {
        rows.append(SuggestionList.Row(icon: "ellipsis.circle.fill", title: "More Passwords", subtitle: "from other websites"))
      }
      let trailing = s.showsImportRow
        ? SuggestionList.Row(icon: "square.and.arrow.down", title: "From Safari, Chrome…", subtitle: "Import passwords from other browsers") : nil
      return Model(rows: rows, trailing: trailing, selected: s.selectedIndex, field: field)
    case .autofill(let system):
      guard let s = system.controller.suggestions[tabID], s.visible, system.controller.isActive, let rect = s.pageRect else { return nil }
      let scale = zoom(dpr: s.devicePixelRatio)
      var rows = s.addresses.map { address -> SuggestionList.Row in
        let value = AutofillController.value(of: address, for: s.field)
        let rest = [address.label, address.summary].filter { !$0.isEmpty && $0 != value }.joined(separator: " · ")
        return SuggestionList.Row(icon: "house.fill", title: value, subtitle: rest.isEmpty ? address.title : rest)
      }
      // Brand and last four only; the number is read after Touch ID, to fill.
      rows += s.cards.map { card in
        SuggestionList.Row(icon: "creditcard.fill", title: card.displayName, subtitle: card.summary.isEmpty ? "Fill with Touch ID" : card.summary)
      }
      let trailing = SuggestionList.Row(icon: "ellipsis.circle.fill", title: s.kind == .card ? "Manage cards" : "Manage addresses",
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
        // Gone with the list: a touch while it fades picks nothing.
        list.touch?.stop()
        if case .passwords = source { UIAnchors.unregister(list, id: Self.passwordsProbeID) }
        Self.fadeOut(list, motion: motion)
      }
      list = nil
      cardShadow.isHidden = true
      return
    }
    if list == nil {
      let view = SuggestionList(app: app)
      defer { Self.fadeIn(view, motion: motion) }
      let tabID = tabID
      switch source {
      case .passwords(let system):
        // Under `--e2e`, the logins' list is anchored as `passwords.suggestions`.
        if UIAnchors.underE2E { UIAnchors.register(view, id: Self.passwordsProbeID) }
        view.choose = { [weak system] index in
          guard let controller = system?.controller else { return }
          // A strong password is the person's to pick: not `dew ui click` (an agent could then read it).
          if controller.suggestions[tabID]?.isNewPassword == true, !AutofillSystem.isPersonEvent(NSApp.currentEvent) { return }
          controller.selectRow(tabID: tabID, index: index)
        }
        view.hover = { [weak system] index in system?.controller.highlight(tabID: tabID, index: index) }
        view.keepAlive = { [weak system] in system?.controller.cancelHide(tabID) }
        // The person's too: an agent can't shape a password it isn't shown.
        view.changePassword = { [weak self, weak system] change in
          guard let controller = system?.controller else { return }
          if AutofillSystem.isPersonEvent(NSApp.currentEvent) {
            controller.cancelHide(tabID)
            change(controller, tabID)
          }
          self?.sync()
        }
        // Only a list the person opened waits for a touch (`PasswordsController.Suggestion.byPerson`, per field).
        view.touch = ListTouchID(host: view, picker: system.controller, tabID: tabID,
                                 authenticator: { [weak system] in system?.authenticator })
      case .autofill(let system):
        view.choose = { [weak system] index in
          // The person's click: not `dew ui click` (an agent mustn't fill what it can then read).
          guard AutofillSystem.isPersonEvent(NSApp.currentEvent) else { return }
          system?.controller.selectRow(tabID: tabID, index: index)
        }
        view.hover = { [weak system] index in system?.controller.highlight(tabID: tabID, index: index) }
        view.keepAlive = { [weak system] in system?.controller.cancelHide(tabID) }
        // The cards' list opens only for the person's own click or Tab (`AutofillController`).
        if let passwords = system.passwords {
          view.touch = ListTouchID(host: view, picker: system.controller, tabID: tabID,
                                   authenticator: { [weak passwords] in passwords?.authenticator })
        }
      }
      view.touch?.onChange = { [weak self] in self?.sync() }
      addSubview(view)
      list = view
    }
    list?.touch?.update()
    list?.show(model.rows, trailing: model.trailing, selected: model.selected, glyph: list?.touch?.glyph,
               hasControls: model.isNewPassword, controls: model.controls)
    needsLayout = true
  }

  /// Fades in on `motion`: from clear to full; at once without one.
  private static func fadeIn(_ view: NSView, motion: Animation?) {
    guard let motion, let layer = view.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = 0
    CATransaction.commit()
    LayerMotion.set(layer, "opacity", to: 1, animation: motion)
  }

  /// `.opacity` removal on `motion`: it stays where it was, taking no clicks (it's no longer `list`), until it has faded.
  private static func fadeOut(_ view: NSView, motion: Animation?) {
    guard let motion, let layer = view.layer, view.window != nil else {
      view.removeFromSuperview()
      return
    }
    LayerMotion.set(layer, "opacity", to: 0, animation: motion)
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
    guard let list, let model = shown else { cardShadow.isHidden = true; return }
    let size = list.fittingSize
    // `.position(x: left + 150, y: bottom + min(height, 300) / 2 + 2)` for a 300 pt list.
    let left = min(max(model.field.minX, 0), max(bounds.width - 300, 0))
    let bottom = min(model.field.maxY, bounds.height - 40)
    let midY = bottom + min(size.height, 300) / 2 + 2
    var frame = CGRect(x: left + 150 - size.width / 2, y: midY - size.height / 2, width: size.width, height: size.height)
    if model.isNewPassword {
      if model.controls == nil { list.foldedHeight = size.height }
      let controls = StrongPasswordControls.height
      let folded = list.foldedHeight ?? size.height - controls
      let place = Self.newPasswordPlace(folded: folded, controls: controls, field: model.field, page: bounds.height)
      list.controlsAbove = place.above
      // Unfolded upward, its bottom stays.
      frame.origin.y = place.top + (place.above && model.controls != nil ? folded - size.height : 0)
      if model.controls != nil { frame.origin.y = max(8, min(frame.minY, bounds.height - 8 - size.height)) }
      if case .passwords(let system) = source { system.controller.strongControlsAbove[tabID] = place.above }
    }
    list.frame = frame
    cardShadow.isHidden = false
    cardShadow.show([CardShadow.Card(rect: frame, cornerRadius: SuggestionList.cornerRadius, coverRadius: SuggestionList.cornerRadius)],
                animation: nil)
  }

  /// Where a new-password box's list goes, folded, and whether its controls unfold above the password's row: under the box
  /// when that has room for them too, else above it, where they unfold upward. The row, its button and the pointer on it
  /// stay put either way. With room on neither side, the side the folded list fits, unfolding over the box.
  static func newPasswordPlace(folded: CGFloat, controls: CGFloat, field: CGRect, page: CGFloat) -> (top: CGFloat, above: Bool) {
    let gap: CGFloat = 2, margin: CGFloat = 8
    let under = field.maxY + gap, over = min(field.minY, page) - gap - folded
    if under + folded + controls <= page - margin { return (under, false) }
    if over - controls >= margin { return (over, true) }
    if under + folded <= page - margin { return (under, true) }
    if over >= margin { return (over, false) }
    return (max(margin, page - margin - folded), true)
  }
}

/// The list under a page's login, address or card field, drawn as a list modal (`ModalSearchList`, design rule K24):
/// 300 pt, on the app's panel glass in the app's appearance, r14, rim 1 pt in and a 1 pt primary 5 % outline; no accent
/// in the panel (design rule C2). The rows scroll (at most 200 pt shown) the panel's whole width, as Lazy Search's, with
/// 8 pt of room above and below them inside the scroll, so a key at either end keeps its side and shadow (design rule S7);
/// then a divider and the last row 6 pt apart. A row: its key 8 pt in from the panel's sides (`LazySearchRow.keyFrame`),
/// its icon (13 pt in a 16 pt box, primary at 80 %), 7 pt, its title (medium) over its subtitle (secondary) 2 pt apart,
/// 10 × 12 pt in from the key. The highlighted one is Lazy Search's raised glass key (`LazySearchRaisedRow`, r8, design
/// rule G14) with ⏎ on the bar's glass key (`BarKeys`), or where a touch picks it the Touch ID glyph in ⏎'s place
/// (`ListTouchID`). Hovering highlights; a click chooses.
@MainActor
final class SuggestionList: NSView {
  struct Row: Equatable {
    var icon: String
    var title: String
    var subtitle: String
    /// A password: monospaced, so each character reads.
    var subtitleIsPassword = false
  }

  static let cornerRadius: CGFloat = 14
  static let width: CGFloat = 300

  private let app: AppState
  var choose: ((Int) -> Void)?
  var hover: ((Int) -> Void)?
  var keepAlive: (() -> Void)?
  /// Touch ID on the highlighted row (`ListTouchID`); nil where the list has none.
  var touch: ListTouchID?
  /// The person works a strong password's button, slider or switch.
  var changePassword: ((@MainActor (PasswordsController, UUID) -> Void) -> Void)?
  /// Unfolds `controls`: over the first row, not in it, so VoiceOver reaches both.
  private(set) var controlsButton: TabActionIconButton?
  var passwordRow: NSView? { rowViews.first { $0.passwordView != nil } }
  private(set) var controls: StrongPasswordControls?
  private var controlsTip: ToolTip?
  /// The controls go over the first row, not under it (`SuggestionsOverlay.newPasswordPlace`).
  var controlsAbove = false { didSet { if controlsAbove != oldValue { needsLayout = true } } }
  /// How tall the list was before they unfolded.
  var foldedHeight: CGFloat?
  private let glass: PanelGlass
  /// Flipped, as the list: its frames (the rows' scroll at the top, the divider and the last row under them) are laid out
  /// top-down. A plain view would put the import row at the top and the logins under it, so a click on the first row
  /// would choose Import.
  private let clip = FlippedView()
  private let scroll = NSScrollView()
  private let document = FlippedView()
  private var rowViews: [RowView] = []
  private let divider = StillLayer()
  private var trailingView: RowView?
  private var selected = -1
  /// The lists drawn with a password in a row, one fading out included.
  private static let withPassword = NSHashTable<SuggestionList>.weakObjects()
  /// `window` has such a list: a `dew screenshot` of it has the password covered (`DewCommands.windowImage`).
  static func showsPassword(in window: NSWindow) -> Bool { withPassword.allObjects.contains { $0.window === window } }
  /// Where those passwords are, in the window's coordinates (bottom-left), 2 pt around each. Nil when one's place can't be
  /// told: an animation is moving it, or something it's in, so what's on screen is somewhere between two places.
  static func passwordFrames(in window: NSWindow) -> [NSRect]? {
    var frames: [NSRect] = []
    for list in withPassword.allObjects where list.window === window && !list.isHiddenOrHasHiddenAncestor {
      for view in list.rowViews.compactMap(\.passwordView) {
        guard let layer = view.layer, !isMoving(layer) else { return nil }
        frames.append(view.convert(view.bounds, to: nil).insetBy(dx: -2, dy: -2))
      }
    }
    return frames.sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
  }
  private static func isMoving(_ layer: CALayer) -> Bool {
    sequence(first: layer, next: \.superlayer).contains { layer in
      (layer.animationKeys() ?? []).contains { key in
        // A group or a transition: it may move it.
        guard let path = (layer.animation(forKey: key) as? CAPropertyAnimation)?.keyPath else { return true }
        return ["position", "bounds", "transform", "sublayerTransform", "anchorPoint"].contains { path.hasPrefix($0) }
      }
    }
  }
  /// Where the pointer was when the keys (or the page) last moved the selection: neither a row's enter nor a scroll
  /// under it takes the selection until it has moved from there (`RestingPointer`, as the list modals' rows).
  private var pointer = RestingPointer()
  /// The scrolling row under the pointer, by index, read again as the rows scroll under a still pointer (momentum too)
  /// and on a row's enter (`ScrollHover`): it takes the selection (`hover`), once the pointer has moved since the keys
  /// last moved it. From then on the selection follows the rows under the pointer as they scroll.
  private lazy var rowHover: ScrollHover<Int> = ScrollHover(scroll, scrolled: { [weak self] sync in
    guard let self, self.pointer.pointerMoved() else { return }
    sync()
  }, row: { [weak self] sample in
    guard let self, let row = sample.row(in: self.rowViews) else { return nil }
    return self.rowViews.firstIndex { $0 === row }
  }, changed: { [weak self] _, index in
    guard let self, let index, self.pointer.pointerMoved() else { return }
    self.hover?(index)
  })
  private var tracking: NSTrackingArea?
  /// The panel's 1 pt outline, as a list modal's (`ModalSearchList`).
  private let outline = StillShapeLayer()

  init(app: AppState) {
    self.app = app
    glass = PanelGlass(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    glass.cornerRadius = Self.cornerRadius
    glass.rimInset = 1
    addSubview(glass)
    clip.wantsLayer = true
    // Inside the rim, as `PanelGlass` asks of a caller that clips itself (Lazy Search's, Settings'): a cut row never
    // draws past the rim's edge.
    clip.layer?.cornerRadius = Self.cornerRadius - 1
    clip.layer?.cornerCurve = .continuous
    clip.layer?.masksToBounds = true
    addSubview(clip)
    scroll.drawsBackground = false
    // No scroller, as the list modals': it would run down the rim and the corners.
    scroll.hasVerticalScroller = false
    scroll.documentView = document
    // A scroll reads the row under the pointer (`rowHover`).
    _ = rowHover
    clip.addSubview(scroll)
    clip.layer?.addSublayer(divider)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    outline.actions = ["path": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(outline)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The outline's and the divider's ink follow the app's appearance.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  /// `glyph`: the Touch ID glyph the highlighted row shows in ⏎'s place (a touch picks it); nil: ⏎.
  func show(_ rows: [Row], trailing: Row?, selected: Int, glyph: TouchIDGlyph? = nil, hasControls: Bool = false,
            controls: PasswordsController.StrongControls? = nil) {
    // The keys (or the page) moved the selection: the pointer takes it again once it moves, at its next row, and the
    // rows scroll to it. A row the pointer took is on screen already: scrolling to it would move the next row under a
    // still pointer, and that one would take the selection in turn (`ModalSearchList.setHighlight`'s `!mouse`).
    let scrollTo = selected != self.selected && selected != rowHover.current
    if scrollTo {
      pointer.rest()
      rowHover.forget()
    }
    self.selected = selected
    if rows.contains(where: \.subtitleIsPassword) { Self.withPassword.add(self) } else { Self.withPassword.remove(self) }
    while rowViews.count < rows.count {
      let index = rowViews.count
      let view = RowView(app: app)
      view.tap = { [weak self] in self?.choose?(index) }
      // Read from the pointer: an enter can come late or out of order as the rows scroll.
      view.enter = { [weak self] in self?.rowHover.sync() }
      view.press = { [weak self] in self?.keepAlive?() }
      document.addSubview(view)
      rowViews.append(view)
    }
    while rowViews.count > rows.count { rowViews.removeLast().removeFromSuperview() }
    for (index, row) in rows.enumerated() { rowViews[index].show(row, selected: index == selected, glyph: index == selected ? glyph : nil,
                                                                   hasButton: hasControls && index == 0) }
    showControls(controls, button: hasControls && (selected == 0 || controls != nil))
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
    // `.onChange(of: selectedIndex) { scroller.scrollTo(index) }`: the highlighted row into view with its room, so its
    // key's side and shadow show whole.
    if scrollTo, selected >= 0, selected < rowViews.count {
      document.scrollToVisible(rowViews[selected].frame.insetBy(dx: 0, dy: -Self.inset))
    }
  }

  private func showControls(_ shown: PasswordsController.StrongControls?, button hasButton: Bool) {
    if hasButton, controlsButton == nil {
      let button = TabActionIconButton(symbol: "slider.horizontal.3")
      button.setAccessibilityLabel(Self.controlsTitle)
      button.action = { [weak self] in self?.changePassword? { $0.toggleStrongControls(tabID: $1) } }
      controlsTip = ToolTip(on: button, app: app, text: { Self.controlsTitle })
      document.addSubview(button)
      controlsButton = button
    }
    controlsButton?.isHidden = !hasButton
    controlsButton?.isOn = shown != nil
    if hasButton { controlsButton?.setAccessibilityExpanded(shown != nil) }
    let wasOpen = controls != nil
    if let shown {
      let view = controls ?? StrongPasswordControls(app: app)
      if controls == nil {
        view.setLength = { [weak self] length in self?.changePassword? { $0.setStrongPassword(tabID: $1, length: length) } }
        view.setSymbols = { [weak self] on in self?.changePassword? { $0.setStrongPassword(tabID: $1, symbols: on) } }
        document.addSubview(view)
        controls = view
      }
      view.show(shown)
    } else {
      controls?.removeFromSuperview()
      controls = nil
    }
    if wasOpen != (controls != nil) { NSAccessibility.post(element: self, notification: .layoutChanged) }
  }
  private static let controlsTitle = "Length and symbols"

  private var rowsHeight: CGFloat { CGFloat(rowViews.count) * RowView.height + (controls == nil ? 0 : StrongPasswordControls.height) }

  /// Unfolded, it's whole: a scroll would move the password's row.
  private var shownRowsHeight: CGFloat { controls == nil ? min(rowsHeight, 200) : rowsHeight }

  override var fittingSize: NSSize {
    var h = Self.inset + shownRowsHeight + Self.inset
    if trailingView != nil { h += 6 + 1 + 6 + RowView.height }
    return NSSize(width: Self.width, height: h)
  }

  /// The room above and below the rows, inside the scroll: a key at either end keeps its side and shadow (design rule
  /// S7), whether the rows rest or scroll.
  private static let inset: CGFloat = 8

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    glass.frame = bounds
    outline.frame = bounds
    outline.path = Shapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: Self.cornerRadius - 0.5)
    outline.strokeColor = NSColor.line.cgColor(in: appearance)
    clip.frame = bounds.insetBy(dx: 1, dy: 1)
    // `clip`'s parts in the list's own points: everything inside it sits 1 pt up and left.
    let o: CGFloat = -1
    let shown = shownRowsHeight
    // Over the divider, 6 pt: the room there.
    let below: CGFloat = trailingView == nil ? Self.inset : 6
    scroll.frame = CGRect(x: o, y: o, width: bounds.width, height: Self.inset + shown + below)
    document.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.inset + rowsHeight + below)
    let rowsTop = Self.inset + (controls != nil && controlsAbove ? StrongPasswordControls.height : 0)
    for (index, view) in rowViews.enumerated() {
      view.frame = CGRect(x: 0, y: rowsTop + CGFloat(index) * RowView.height, width: bounds.width, height: RowView.height)
    }
    if let controlsButton, let row = rowViews.first {
      // The row says first whether its ⏎ shows.
      row.layoutSubtreeIfNeeded()
      let size = controlsButton.fittingSize
      controlsButton.frame = CGRect(x: row.buttonRight - size.width, y: row.frame.minY + ((row.frame.height - size.height) / 2).rounded(),
                                    width: size.width, height: size.height)
    }
    controls?.isAbove = controlsAbove
    controls?.frame = CGRect(x: 0, y: controlsAbove ? Self.inset : Self.inset + CGFloat(rowViews.count) * RowView.height, width: bounds.width, height: StrongPasswordControls.height)
    var y = Self.inset + shown
    if let trailingView {
      y += 6
      let pixel = 1 / max(1, window?.backingScaleFactor ?? 2)
      divider.isHidden = false
      divider.backgroundColor = NSColor.line.cgColor(in: appearance)
      divider.frame = CGRect(x: 8 + o, y: y + o, width: bounds.width - 16, height: max(pixel, 1))
      y += 1 + 6
      trailingView.frame = CGRect(x: o, y: y + o, width: bounds.width, height: RowView.height)
    } else {
      divider.isHidden = true
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    touch?.hostWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    touch?.hostDidMoveToWindow()
  }

  override func viewDidHide() {
    super.viewDidHide()
    touch?.hostDidHide()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    touch?.hostDidUnhide()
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
    /// The first click into a window that isn't key (or with Dew behind) presses it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let app: AppState
    static var height: CGFloat { DewType.height(10 + 16 + 2 + 14 + 10, lines: 2) }
    var tap: (() -> Void)?
    var enter: (() -> Void)?
    var press: (() -> Void)?
    /// The highlight, made the first time the row is highlighted.
    private var raised: LazySearchRaisedRow?
    private let icon = StillLayer()
    private let title = wrappingLabel("", size: 13, weight: .medium, lines: 1)
    // Design exception C10: the subtitle is in the list modals' secondary ink, as Lazy Search's: in light mode over a dark
    // page it measures about 3.6:1 on the panel's glass, under 4.5:1. Kept to match the list modals, and still higher
    // than the list's earlier look (2026-12-17).
    private let subtitle = wrappingLabel("", size: 11, color: .textSecondary, lines: 1)
    /// ⏎ on the highlighted row, on the bar's glass key.
    private let returnKey = BarKeys()
    /// ⏎ is drawn on the row (the specs check the slot is never empty).
    var showsReturnKey: Bool { !returnKey.layer.isHidden }
    private var row: Row?
    /// The password, where the row shows one.
    var passwordView: NSView? { row?.subtitleIsPassword == true ? subtitle : nil }
    private var picked = false
    /// The first row of a new-password box's list, picked: room for its button (`controlsButton`).
    private var hasButton = false
    /// Where that button ends.
    var buttonRight: CGFloat {
      let right = LazySearchRow.keyFrame(width: bounds.width, height: bounds.height).maxX - 12
      return showsReturnKey ? right - returnKey.size.width - 5 : right
    }
    /// The Touch ID glyph, in ⏎'s place on the highlighted row.
    private var glyph: TouchIDGlyph?
    private var tracking: NSTrackingArea?

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      wantsLayer = true
      icon.actions = ["opacity": NSNull(), "bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
      layer?.addSublayer(icon)
      returnKey.layer.isHidden = true
      layer?.addSublayer(returnKey.layer)
      addSubview(title)
      addSubview(subtitle)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The icon and ⏎ are drawn for the appearance.
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsLayout = true
    }

    /// An automated run's own screenshots keep the password, unless the test is about this.
    private static var hidesPasswords: Bool { !AppDelegate.isAutomatedRun || WindowCaptureHiding.inAutomatedRuns }

    func show(_ row: Row, selected: Bool, glyph: TouchIDGlyph? = nil, hasButton: Bool = false) {
      guard row != self.row || selected != picked || glyph !== self.glyph || hasButton != self.hasButton else { return }
      if glyph !== self.glyph {
        // Moved to another row (or replaced): only this row's own copy goes.
        if self.glyph?.superview === self { self.glyph?.removeFromSuperview() }
        self.glyph = glyph
        if let glyph, glyph.superview !== self { addSubview(glyph) }
      }
      self.row = row
      picked = selected
      self.hasButton = hasButton
      title.stringValue = row.title
      subtitle.font = DewType.font(11, design: row.subtitleIsPassword ? .monospaced : .default)
      // Out of captures of the window before it's drawn (`WindowCaptureHiding`). Only the password: a Mac whose captures
      // can't leave out one view keeps the window in them, since a sign-up form may well be on a shared screen.
      if row.subtitleIsPassword || WindowCaptureHiding.isHidden(subtitle) {
        WindowCaptureHiding.hide(subtitle, row.subtitleIsPassword && Self.hidesPasswords)
      }
      subtitle.stringValue = row.subtitle
      setAccessibilityLabel(row.title)
      setAccessibilitySelected(selected)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      // Lazy Search's highlighted row: the raised glass key (design rules G14 and K24).
      let key = LazySearchRow.keyFrame(width: bounds.width, height: bounds.height)
      LazySearchRaisedRow.place(&raised, in: self, app: app, frame: key, on: picked)
      title.textColor = .textPrimary
      if let row, let drawn = IconGlyph.draw(.symbol(row.icon), .init(color: NSColor.textSecondary, fontSize: 13, size: 16, height: 16),
                                                 cache: nil, offline: true, appearance: appearance, scale: scale) {
        drawn.apply(to: icon)
        icon.contentsScale = scale
        icon.frame = drawn.frame.offsetBy(dx: key.minX + 12, dy: (bounds.height - 16) / 2)
      }
      var right = key.maxX - 12
      let x = key.minX + 12 + 16 + 7, buttonRoom: CGFloat = picked && hasButton ? Metrics.leftIconWidth + 4 : 0
      if picked, let glyph {
        // A touch picks this row: the glyph in ⏎'s place (⏎ still picks it), 10 pt above and below it as in the cards'
        // strip, and clear of the words. Before macOS has drawn it once, nothing of it shows: ⏎ is drawn there meanwhile.
        let frame = CGRect(x: right - ListTouchID.glyphSize, y: ((bounds.height - ListTouchID.glyphSize) / 2).rounded(),
                           width: ListTouchID.glyphSize, height: ListTouchID.glyphSize)
        if glyph.frame != frame { glyph.frame = frame }
      }
      if picked, let glyph, !glyph.showsNothing {
        returnKey.layer.isHidden = true
        right -= ListTouchID.glyphSize + ListTouchID.glyphGap
      } else if picked {
        // The bar's glass key, as Lazy Search's rows show their keys (design rule K16).
        returnKey.update(["return"], emphasized: true, appearance: appearance, scale: scale)
        // It goes before a long password is cut (design rule W10).
        let words = right - returnKey.size.width - 5 - buttonRoom - x + 4
        returnKey.layer.isHidden = hasButton && subtitle.intrinsicContentSize.width > words
      } else {
        returnKey.layer.isHidden = true
      }
      if showsReturnKey {
        right -= returnKey.size.width
        returnKey.place(at: CGPoint(x: right, y: ((bounds.height - returnKey.size.height) / 2).rounded()))
      }
      if buttonRoom > 0 { right = buttonRight - buttonRoom }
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
