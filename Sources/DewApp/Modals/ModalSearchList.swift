import AppKit
import DewCore

/// A row of a list modal (Modals/Design/ModalSearchList.swift's `ModalOption`, its colour on NSColor).
struct ModalOption {
  var id = UUID()
  var title: String
  var subtitle: String?
  var rightText: String?
  var icon: IconSpec
  var iconColor: NSColor?
  var iconSize: CGFloat?
  var applyCircleMask = true
  var shortcutLabels: [String]?
  var disabled = false
  /// What the highlighted row says while ⌥ is held, and what ⌥⏎ or an ⌥-click does instead (the shelf picker's "Also
  /// here"). Nil: ⌥ chooses as a plain pick does.
  var optionRightText: String? = nil
  var optionAction: (@MainActor () -> Void)? = nil
  var action: @MainActor () -> Void

  /// ⌥ held for the event choosing it (⌥⏎, an ⌥-click), or now (`ModalOption.optionHeld`).
  @MainActor static var optionHeld: Bool {
    // Pointer action: none — ⌥ held as a row is chosen (⌥⏎ or an ⌥-click) takes its ⌥ choice; the click itself is the row's
    (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)
  }
}

/// The "icon + field + list" modal (Modals/Design/ModalSearchList.swift's `ModalSearchList`, in AppKit), on the panel glass
/// (r14, its rim 1 pt in) with the panel outline: a 60 pt field row (its icon, 20 pt medium, 15 pt before the field; a
/// fixed placeholder like "Free pages in" before what's typed, faded while it's empty), then the rows (at most 250 pt,
/// 8 pt under them): each its icon in a 30 pt box, its title (14 pt, 10 pt in) and subtitle, at 70 % unless
/// highlighted, its right text and key caps; the highlighted one on the hovered surface (r6, 8 pt in), pulsing 0.8 %
/// for 0.1 s. Typing filters (key labels first, then titles, then subtitles); ↑/↓ move, ⏎ or a click chooses: the row's
/// icon takes the field's place and its title the field, "Done 🎉" slides in for a modal that celebrates, and the modal
/// closes after 0.3 s (0.5 s celebrating) before the row acts. Esc closes it. A hint pill can come above it.
///
/// Options under the field (`settingsView`, the tags' colours): shown on opening (`showSettingsOnOpen`), or as the
/// highlighted row asks (`showSettingsOverride`), with a hairline under them; the field's icon in the highlighted row's
/// colour (`iconColorOverride`).
///
/// Not built yet: the popover and history styles, the settings gear (`Stub`).
@MainActor
final class ModalSearchList: NSView {
  struct Hint {
    var title: String
    var icon = "💡"
    var showAfter: TimeInterval = 2
    var fadeInDuration: TimeInterval = 1
  }

  enum Style { case compact, standard }

  private let env: CommandEnvironment
  private let app: AppState
  private let fixedPlaceholder: String?
  private let placeholder: String
  private let style: Style
  private let iconName: String?
  private let celebrating: Bool
  private let primary: Bool
  /// The highlighted row's `HoveredSurface`, drawn on the glass's fill (not in the scroll view, whose clip composited
  /// its blend layers with nothing under them): at the row, inside the list's visible part.
  private let highlightSurface = SurfaceLayer()
  /// The highlight's blend layers, straight on this view's layer (no holder: in a holder they blended with nothing
  /// under them and came out a dark tan in light, a light grey in dark; the dim's direct tone does the same, within ±2
  /// of the reference capture).
  private var highlightLayers: [CALayer] = []
  private var highlightKey = ""
  private let maxContentHeight: CGFloat
  private var options: [ModalOption]
  private let searchOverride: ((String) -> [ModalOption])?
  private let cancelAction: (() -> Void)?
  private let iconColorOverride: ((ModalOption?) -> NSColor?)?
  private let showSettingsOverride: ((ModalOption?) -> Bool?)?
  private let settingsView: NSView?
  private let settingsDivider = StillLayer()
  private var showSettings: Bool
  private var text: String
  private var highlight = 0
  private var byMouse = false
  /// `HighlightState`'s pointer: a hover takes the highlight only once the pointer has moved since the rows last changed
  /// under it (`RestingPointer`: the list appeared, the text changed, the keyboard scrolled it).
  private var pointer = RestingPointer()
  /// The row under the pointer, by index, read again as the list scrolls under a still pointer (momentum too) and on a
  /// row's enter or exit (`ScrollHover`): it takes the highlight as a row's enter did (`hovered`). A scroll under a
  /// pointer resting since the keys (or the rows) last moved under it reads nothing: the keys' highlight stays until the
  /// pointer really moves (`RestingPointer`, the rule a row's enter follows too). From then on the highlight follows the
  /// rows under the pointer as they scroll.
  private lazy var hover: ScrollHover<Int> = ScrollHover(scroll, scrolled: { [weak self] sync in
    guard let self else { return }
    self.placeHighlight()
    guard self.pointer.pointerMoved() else { return }
    sync()
  }, row: { [weak self] sample in
    guard let self, let row = sample.row(in: self.rows) else { return nil }
    return self.rows.firstIndex { $0 === row }
  }, changed: { [weak self] _, index in
    if let index { self?.hovered(index) }
  })
  private var taskComplete: ModalOption?
  /// ⌥ is held: the highlighted row says what its ⌥ choice does (`optionRightText`). Watched only while a row has one.
  private var optionHeld = false {
    didSet { if optionHeld != oldValue { rows.forEach { $0.optionHeld = optionHeld } } }
  }
  private var flagsMonitor: Any?
  private let glass: PanelGlass
  private let outline = StillShapeLayer()
  private let headerIcon = StillLayer()
  private let fixed = Label(labelWithString: "")
  private var navigable: NavigableField!
  private let done = Label(labelWithString: "Done 🎉")
  private let scroll = NSScrollView()
  private let list = FlippedList()
  private var rows: [Row] = []
  private var hintView: HintPill?
  /// The palette's colours as last read (layout reads this copy), and the header's icon drawn from what it
  /// shows (placed by `layout()`, its frame from the icon box's leading edge and the row's middle).
  private var colors: PaletteColors
  private var paletteObservation: StateObservation?
  private var headerDrawn: (image: CGImage, scale: CGFloat, frame: CGRect)?
  /// The rows' remote icons as they load (`CommandImageCache` entries are observable), made again with each set of rows.
  private var iconObservation: StateObservation?

  static let width: CGFloat = Metrics.modalWidthSkinny
  /// A one-line row's height.
  static let rowHeight: CGFloat = 60

  /// A row's height (`ModalOptionRow`: 15 pt above and below the taller of the 30 pt icon and the text, the 14 pt title and
  /// its subtitle 2 pt under it): 60 for one line, 66 with a subtitle.
  static func optionRowHeight(_ option: ModalOption, textWidth: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
    let title = textHeight(option.title, width: textWidth)
    let text = option.subtitle.map { title + 2 + textHeight($0, width: textWidth) } ?? title
    return 15 + max(30, text) + 15
  }

  /// A 14 pt text's height wrapped at `width` with no line limit (one line: the font's line height, rounded up).
  static func textHeight(_ string: String, width: CGFloat) -> CGFloat {
    let font = DewType.font(14)
    let line = ceil(font.ascender - font.descender + font.leading)
    guard width < .greatestFiniteMagnitude / 2, !string.isEmpty else { return line }
    let bounds = NSAttributedString(string: string, attributes: [.font: font, .paragraphStyle: wrapping])
      .boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
    return max(line, ceil(bounds.height))
  }

  /// The width `ModalOptionRow`'s title and subtitle wrap at in a row `rowWidth` wide: its 20 pt sides, the 30 pt icon,
  /// the HStack's 10 pt spacings (after the icon, before the Spacer) and the text's own 10 pt leading padding; a right
  /// text adds its second Spacer's 10 pt, its 10 pt and its 10 pt padding, the key caps 10 pt and their width.
  static func textWidth(rowWidth: CGFloat, rightTextWidth: CGFloat?, capsWidth: CGFloat) -> CGFloat {
    // A spacer keeps its minimum length (the system's 8 pt) even when the text wants the room: the notification row
    // wraps at ~400 pt, between Help's 391 pt line that fits and its own 405 pt line that doesn't.
    var w = rowWidth - 40 - 30 - 10 - 10 - 10 - 8
    if let rightTextWidth { w -= 30 + 8 + rightTextWidth }
    if capsWidth > 0 { w -= 10 + capsWidth }
    return max(0, w)
  }

  /// Lines broken with the standard strategy, which pushes a word down rather than leave one alone on the last line
  /// ("…appear in your / notification center", not "…your notification / center"). An NSTextField breaks greedily
  /// unless told (the notification and colour scheme rows wrapped a word late).
  static let wrapping: NSParagraphStyle = {
    let p = NSMutableParagraphStyle()
    p.lineBreakMode = .byWordWrapping
    p.lineBreakStrategy = .standard
    return p
  }()

  /// A right text's width (14 pt, one line).
  static func rightTextWidth(_ string: String) -> CGFloat {
    ceil(NSAttributedString(string: string, attributes: [.font: DewType.font(14)]).size().width)
  }

  /// An option's keys: the tips' glass keys (`HintGlassKey`, design rule K16: never the accent), 20 pt faces 4 pt
  /// apart, in macOS's order (⌥⌘←).
  static let keyHeight: CGFloat = 20
  static let keySpacing: CGFloat = 4
  static func glassKeys(_ labels: [String], appearance: NSAppearance, scale: CGFloat) -> [Keycap.Drawn] {
    let more = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    return ShortcutModifiers.menuOrdered(labels).compactMap { HintGlassKey.drawn($0, height: keyHeight, more: more, appearance: appearance, scale: scale) }
  }

  /// The option's keys' width (`glassKeys`).
  static func capsWidth(_ option: ModalOption, colors: PaletteColors, appearance: NSAppearance, scale: CGFloat) -> CGFloat {
    guard let labels = option.shortcutLabels, !labels.isEmpty else { return 0 }
    // Measured, not drawn (`HintGlassKey.size`: the face `drawn` lays out).
    return labels.reduce(0) { $0 + HintGlassKey.size(key: $1, height: keyHeight).width } + keySpacing * CGFloat(labels.count - 1)
  }

  /// Each shown row's top, and the rows' end last (`rows.count + 1` values), from `rebuild()`.
  private var rowTops: [CGFloat] = [0]
  /// The card width `rowTops` were measured at: the modal layer gives the card its own width (not `width`, the skinny
  /// one), and the rows' wrapped heights follow it.
  private var rowTopsWidth: CGFloat = 0

  private func computeRowTops(_ options: [ModalOption], width: CGFloat) {
    var tops: [CGFloat] = [0]
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    for option in options {
      let text = Self.textWidth(rowWidth: width, rightTextWidth: option.rightText.map(Self.rightTextWidth),
                                capsWidth: Self.capsWidth(option, colors: colors, appearance: appearance, scale: scale))
      tops.append(tops[tops.count - 1] + Self.optionRowHeight(option, textWidth: text))
    }
    rowTops = tops
    rowTopsWidth = width
  }
  private func rowFrame(_ k: Int, width: CGFloat) -> CGRect {
    guard k + 1 < rowTops.count else { return CGRect(x: 0, y: CGFloat(k) * Self.rowHeight, width: width, height: Self.rowHeight) }
    return CGRect(x: 0, y: rowTops[k], width: width, height: rowTops[k + 1] - rowTops[k])
  }

  /// Draws the rows again when a drawn icon's outline is made (`CommandIcons.changed`).
  private var iconsWatch: CommandIconsWatch?

  init(env: CommandEnvironment, app: AppState, fixedPlaceholder: String? = nil, placeholder: String = "", initialText: String? = nil,
       style: Style = .standard, iconName: String? = nil, celebratingCompletion: Bool = false, primary: Bool = true, maxContentHeight: CGFloat = 250,
       options: [ModalOption], searchOptionsOverride: ((String) -> [ModalOption])? = nil, hint: Hint? = nil, cancel: (() -> Void)? = nil,
       iconColorOverride: ((ModalOption?) -> NSColor?)? = nil, showSettingsOnOpen: Bool = false,
       showSettingsOverride: ((ModalOption?) -> Bool?)? = nil, settingsView: NSView? = nil) {
    self.env = env
    self.app = app
    self.fixedPlaceholder = fixedPlaceholder
    self.placeholder = placeholder
    self.style = style
    self.iconName = iconName
    celebrating = celebratingCompletion
    self.primary = primary
    self.maxContentHeight = maxContentHeight
    self.options = options
    searchOverride = searchOptionsOverride
    cancelAction = cancel
    self.iconColorOverride = iconColorOverride
    self.showSettingsOverride = showSettingsOverride
    self.settingsView = settingsView
    showSettings = showSettingsOnOpen
    text = initialText ?? ""
    glass = PanelGlass(app: app)
    colors = PaletteColors(app.palette)
    super.init(frame: .zero)
    // A drawn icon's outline made after the rows drew: drawn again then (`CommandIcons.changed`).
    iconsWatch = CommandIconsWatch { [weak self] in self?.rebuild() }
    wantsLayer = true
    glass.cornerRadius = 14
    glass.rimInset = 1
    addSubview(glass)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    headerIcon.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(headerIcon)
    // Over the glass subview's layer (a sublayer of the view's own layer is drawn under its subviews').
    headerIcon.zPosition = 10
    DewType.track(fixed, 20)
    addSubview(fixed)
    navigable = NavigableField(config())
    addSubview(navigable.field)
    DewType.track(done, 14)
    done.isHidden = true
    addSubview(done)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.documentView = list
    addSubview(scroll)
    // The highlighted row's ground on this view's own layer, over the glass (z 1) and under the rows (the scroll view at
    // z 2), so its blend layers blend with the drawn glass. Inside the glass's fill it took the fill's 65 % / 85 % and was
    // placed in the fill's space, below the rows: no row-1 highlight in any list (logged frame).
    highlightSurface.zPosition = 1
    scroll.wantsLayer = true
    scroll.layer?.zPosition = 2
    layer?.addSublayer(highlightSurface)
    // A scroll places the highlight's ground again and reads the row under the pointer (`hover`).
    _ = hover
    if let hint {
      let pill = HintPill(app: app, hint: hint)
      addSubview(pill)
      hintView = pill
    }
    if let settingsView {
      addSubview(settingsView)
      settingsDivider.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull(), "backgroundColor": NSNull()]
      layer?.addSublayer(settingsDivider)
    }
    setAccessibilityIdentifier("modal.list")
    // Made as the list is: it appears under the pointer where it is now (`HighlightState.init`).
    pointer.rest()
    if let forced = showSettingsOverride?(searched.first) { showSettings = forced }
    paletteObservation = PaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      guard let self else { return }
      self.colors = colors
      self.highlightKey = ""
      self.rebuild()
    }
    rebuild()
    // A Text size change: the rows measured and shown again at the new size.
    DewType.observe(self) { [weak self] in self?.rebuild() }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    rebuild()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    rebuild()
  }

  /// The header's icon: the chosen option's once one is chosen, else the list's symbol in `iconColorOverride`'s colour
  /// for the highlighted option (or primary). Drawn here, from `rebuild` and the highlight's moves, not in `layout()`.
  private func drawHeader() {
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    if let option = taskComplete {
      headerDrawn = IconGlyph.draw(option.icon, .init(color: option.iconColor, fontSize: 20, weight: .medium, size: 20, height: 20),
                                       cache: app.commandSystem?.imageCache, offline: false, appearance: appearance, scale: scale)
        .map { ($0.image, scale, $0.frame.offsetBy(dx: 0, dy: -10)) }
    } else if let iconName {
      let options = searched
      let color = iconColorOverride?(options.indices.contains(highlight) ? options[highlight] : nil) ?? .labelColor
      headerDrawn = SymbolImages.image(iconName, pointSize: 20, weight: .medium, color: color, appearance: appearance, scale: scale)
        .map { ($0.image, $0.scale, CGRect(x: 0, y: -$0.size.height / 2, width: $0.size.width, height: $0.size.height)) }
    } else {
      headerDrawn = nil
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// `ModalSearchList.filter`.
  private var searched: [ModalOption] {
    var result: [ModalOption] = []
    if text.isEmpty {
      result = options
    } else if !options.isEmpty {
      let lower = text.lowercased()
      var shortcuts: [ModalOption] = [], titles: [ModalOption] = [], subtitles: [ModalOption] = []
      for option in options {
        if let labels = option.shortcutLabels, labels.map({ $0.lowercased() }).contains(lower) { shortcuts.append(option); continue }
        if option.title.lowercased().contains(lower) { titles.append(option); continue }
        if option.subtitle?.lowercased().contains(lower) ?? false { subtitles.append(option) }
      }
      shortcuts.sort { ($0.shortcutLabels?.count ?? 0) < ($1.shortcutLabels?.count ?? 0) }
      result = shortcuts + titles + subtitles
    }
    if let searchOverride { result += searchOverride(text) }
    return result
  }

  private func config() -> NavigableField.Config {
    NavigableField.Config(placeholder: placeholder, text: { [weak self] in self?.text ?? "" }, setText: { [weak self] value in
      guard let self, value != self.text else { return }
      // `HighlightState.resting(_:)`: the text changes the rows under the pointer; rested here, before they're drawn.
      self.pointer.rest()
      self.text = value
      let moved = self.highlight != 0
      self.highlight = 0
      // `onChange(of: text)`, then `onChange(of: highlight.index)` when the highlight went back to the top.
      let first = self.searched.first
      if self.showSettingsOverride?(first) == false { self.showSettings = false }
      if moved, let forced = self.showSettingsOverride?(first) { self.showSettings = forced }
      self.rebuild()
    }, fontSize: 20, insertionColor: primary ? colors.accent : colors.accentAlt, numberOfOptions: searched.count,
    highlightedIndex: { [weak self] in self?.highlight ?? 0 }, setHighlightedIndex: { [weak self] index in
      guard let self else { return }
      self.setHighlight(index, byMouse: false)
    }, choose: { [weak self] index in self?.choose(index) }, cancel: { [weak self] in self?.dismiss() }, disabled: taskComplete != nil)
  }

  private func setHighlight(_ index: Int, byMouse mouse: Bool) {
    guard index != highlight else { return }
    let previous = highlight
    highlight = index
    for (k, row) in rows.enumerated() { row.setHighlighted(k == index) }
    placeHighlight()
    if showSettingsOverride != nil || iconColorOverride != nil {
      let options = searched
      if let forced = showSettingsOverride?(options.indices.contains(index) ? options[index] : nil) { showSettings = forced }
      drawHeader()
      superview?.needsLayout = true
      needsLayout = true
    }
    guard !mouse else { return }
    // `ModalOptionList`: keyboard moves keep the next row in view.
    let options = searched
    guard !options.isEmpty else { return }
    let target = index > previous ? min(index + 1, options.count - 1) : max(index - 1, 0)
    // The keyboard scrolls the rows under the pointer.
    pointer.rest()
    list.scrollToVisible(rowFrame(target, width: list.bounds.width))
  }

  /// A row's hover (`HighlightState.hover`): it takes the highlight once the pointer has moved since the rows last
  /// changed under it.
  private func hovered(_ index: Int) {
    guard pointer.pointerMoved(), index != highlight else { return }
    setHighlight(index, byMouse: true)
  }

  /// A move on a row (`ModalOptionList`'s one `.onContinuousHover` on the list): while a hover is held back, the first
  /// move counts in the row the pointer rested on too, which sends no new enter, so that row takes the highlight without
  /// the pointer leaving it. Once the pointer has moved, a move does nothing.
  private func movedOnRow(_ index: Int) {
    guard pointer.restingAt != nil else { return }
    hovered(index)
  }

  /// A row's enter or exit at `windowPoint`: the hover is read from there (`hover`); an exit lights no row.
  private func pointerCrossed(at windowPoint: NSPoint, entered: Bool) {
    if entered { hover.sync(at: windowPoint) } else { hover.left(at: windowPoint) }
  }

  private func choose(_ index: Int) {
    let options = searched
    guard !options.isEmpty, taskComplete == nil else { return }
    let option = options[min(index, options.count - 1)]
    guard !option.disabled else { return }
    let action = ModalOption.optionHeld ? (option.optionAction ?? option.action) : option.action
    taskComplete = option
    text = option.title
    navigable.update(config())
    // The header's icon swaps on fastSnap (`.animationWrapper(.fastSnap, value: taskComplete != nil)`: a cross-fade).
    if let duration = AnimationPolicy.app(.fastSnap)?.duration, duration > 0 {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = duration  // motion: the policy's fastSnap (at the app's length)
      headerIcon.add(fade, forKey: "dew.headerSwap")
    }
    rebuild()
    // "Done 🎉" comes in from the trailing edge (`.transition(.move(edge: .trailing))` on easeOut 0.1).
    if celebrating {
      done.wantsLayer = true
      if let layer = done.layer, AnimationPolicy.app.enabled {
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = done.intrinsicContentSize.width + 10
        slide.toValue = 0
        slide.duration = Motion.duration(0.1)  // at the app's length
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(slide, forKey: "dew.done")
      }
    }
    let delay = celebrating ? env.timing.modalCelebrateDelay : env.timing.modalChooseDelay
    let modalID = env.modals.modalID
    let env = self.env
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      // Closed meanwhile (Esc, a click out) or replaced: the choice is dropped.
      guard env.modals.modalID == modalID else { return }
      env.modals.dismiss()
      action()
    }
  }

  /// `ModalSearchList`'s `.onAppear` / `.onDisappear`: only a list with an ⌥ choice watches the key, while it's shown.
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
      flagsMonitor = nil
      optionHeld = false
    } else if flagsMonitor == nil, options.contains(where: { $0.optionAction != nil }) {
      flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
        self?.optionHeld = event.modifierFlags.contains(.option)
        return event
      }
    }
  }

  private func dismiss() {
    if let cancelAction { cancelAction() } else { env.modals.dismiss() }
  }

  override func cancelOperation(_ sender: Any?) { dismiss() }

  /// New options in place of the old (worked out again when what they read changes), what's typed kept.
  func replaceOptions(_ options: [ModalOption]) {
    self.options = options
    rebuild()
  }

  private func rebuild() {
    let options = taskComplete == nil ? searched : []
    while rows.count < options.count {
      let row = Row(app: app)
      let k = rows.count
      row.pointerCrossed = { [weak self] point, entered in self?.pointerCrossed(at: point, entered: entered) }
      row.onMove = { [weak self] in self?.movedOnRow(k) }
      row.onClick = { [weak self] in self?.choose(k) }
      list.addSubview(row)
      rows.append(row)
    }
    while rows.count > options.count { rows.removeLast().removeFromSuperview() }
    // Before its first layout: the width the modal layer will give it (`ModalLayout.dimensions`, 548 for most).
    computeRowTops(options, width: bounds.width > 0 ? bounds.width : ModalLayout.dimensions(for: env.modals.modal).width ?? Self.width)
    let cache = app.commandSystem?.imageCache
    for (k, (row, option)) in zip(rows, options).enumerated() {
      row.show(option, highlighted: k == highlight, primary: primary, colors: colors, cache: cache)
      row.optionHeld = optionHeld
    }
    // Follow the rows' remote icons as they load: draw the rows again when one comes, or when a look ends with none (a
    // page's row then shows the Dew mark, not the square for "still looking": `IconGlyph.remote` reads both).
    let urls = options.compactMap(\.icon.imageURL)
    iconObservation?.cancel()
    iconObservation = urls.isEmpty || cache == nil ? nil : StateObservation(value: { [weak cache] () -> [String] in
      urls.map { url in
        let image = cache?.image(for: url, offline: false)
        return "\(image.map { ObjectIdentifier($0).hashValue } ?? 0)|\(cache?.foundNothing(for: url) == true)"
      }
    }, changed: { [weak self] _ in self?.rebuild() })
    drawHeader()
    navigable?.update(config())
    superview?.needsLayout = true
    needsLayout = true
  }

  private var listHeight: CGFloat {
    // `ModalOptionList`'s `.padding(.bottom, 8)` is inside what it measures: an empty list is 8 pt, not nothing (the edit
    // pinned URL card, whose list is empty until the address changes, was 8 pt short).
    guard taskComplete == nil else { return 0 }
    return min((rowTops.last ?? 0) + 8, maxContentHeight)
  }

  private var hintHeight: CGFloat { hintView.map { $0.fittingSize.height + 6 } ?? 0 }

  /// The card under the hint pill, in its own space: what `glassPanelShadow` shadows (the largest glass, so not the pill;
  /// round both, the pill had the shadow over it and the gap between them none, edit-pinned-url).
  var cardFrame: CGRect {
    let top = hintView.map { $0.fittingSize.height + 6 } ?? 0
    return CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
  }

  /// The options under the field and their hairline, while shown.
  private var settingsHeight: CGFloat {
    guard showSettings, let settingsView else { return 0 }
    return settingsView.fittingSize.height + 1
  }

  override var fittingSize: NSSize {
    NSSize(width: Self.width, height: hintHeight + 60 + settingsHeight + listHeight)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    var top: CGFloat = 0
    if let hintView {
      let size = hintView.fittingSize
      hintView.frame = CGRect(x: 0, y: 0, width: bounds.width, height: size.height)
      top = size.height + 6
    }
    let card = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    glass.frame = card
    outline.frame = bounds
    outline.path = Shapes.continuous(card.insetBy(dx: 0.5, dy: 0.5), radius: 13.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    // The field row: 20.5 pt in; the icon in a 25 pt box (4 pt more in compact), 15 pt after it in standard.
    var x = card.minX + 20.5 + (style == .compact ? 4 : 0)
    let rowMid = card.minY + 30
    headerIcon.isHidden = headerDrawn == nil
    if let drawn = headerDrawn {
      headerIcon.contents = drawn.image
      headerIcon.contentsScale = drawn.scale
      headerIcon.frame = drawn.frame.offsetBy(dx: x, dy: rowMid)
    }
    x += 25 + (style == .standard ? 15 : 0) + 12 - 5
    // To the card's trailing edge: the field fills the row, and "Done 🎉" and the gear sit over it (checked
    // 27 Nov: change-search-engine's field was 16 pt short of the reference capture's).
    let fieldEnd = card.maxX
    if let fixedPlaceholder {
      fixed.isHidden = false
      fixed.stringValue = fixedPlaceholder + (fixedPlaceholder.last == "#" ? "" : " ")
      fixed.textColor = text.isEmpty ? NSColor.secondaryLabelColor.opacity(0.5) : .labelColor
      let fs = fixed.intrinsicContentSize
      fixed.frame = CGRect(x: x - 2, y: rowMid - fs.height / 2, width: fs.width, height: fs.height)
      x += fs.width - 4
    } else {
      fixed.isHidden = true
    }
    let field = navigable.field
    let fh = field.intrinsicContentSize.height
    // By its alignment rect: its cell's own inset falls outside it. The rect's origin on a whole pixel, a half going
    // right and down: the row's 20.5 pt start left it on a half and its words drew half a pixel left at 1x
    // (change-search-engine, notifications).
    let scale = window?.backingScaleFactor ?? 2
    let fx = Pixel.round(x, scale: scale), fy = Pixel.round(rowMid - fh / 2, scale: scale)
    field.frame = field.frame(forAlignmentRect: CGRect(x: fx, y: fy, width: max(0, fieldEnd - fx), height: fh))
    done.isHidden = !(celebrating && taskComplete != nil)
    if !done.isHidden {
      let ds = done.intrinsicContentSize
      done.frame = CGRect(x: card.maxX - 10 - ds.width + 2, y: rowMid - ds.height / 2, width: ds.width, height: ds.height)
    }
    // The options under the field, and a hairline (`Divider`) under them.
    if let settingsView {
      settingsView.isHidden = !showSettings
      settingsDivider.isHidden = !showSettings
      if showSettings {
        let h = settingsView.fittingSize.height
        settingsView.frame = CGRect(x: card.minX, y: card.minY + 60, width: card.width, height: h)
        settingsDivider.backgroundColor = NSColor.separatorColor.cgColor(in: appearance)
        settingsDivider.frame = CGRect(x: card.minX, y: card.minY + 60 + h, width: card.width, height: 1)
      }
    }
    // The rows, measured at the card's own width.
    if card.width != rowTopsWidth {
      computeRowTops(taskComplete == nil ? searched : [], width: card.width)
      // The card's height follows its rows' (`listHeight`): the layer lays it out again at its new fitting size.
      superview?.needsLayout = true
    }
    scroll.isHidden = taskComplete != nil
    scroll.frame = CGRect(x: card.minX, y: card.minY + 60 + settingsHeight, width: card.width, height: listHeight)
    list.frame = CGRect(x: 0, y: 0, width: card.width, height: (rowTops.last ?? 0) + 8)
    for (k, row) in rows.enumerated() { row.frame = rowFrame(k, width: card.width) }
    // Rows made, gone or moved under a still pointer: its row is read again once this pass is done.
    hover.syncSoon()
    // The scroll view's clip takes its frame in the scroll view's own layout: placed before it, the highlight's visible
    // part came out empty and the first row showed no highlight at rest.
    scroll.layoutSubtreeIfNeeded()
    placeHighlight()
  }

  /// The highlighted row's ground on the glass's fill, in `HoveredSurface`'s blend modes, its 6 pt corners on each layer
  /// (a mask would composite them apart again).
  private func placeHighlight() {
    let appearance = effectiveAppearance
    let shows = !scroll.isHidden && rows.indices.contains(highlight) && taskComplete == nil
    highlightSurface.isHidden = true
    for l in highlightLayers { l.isHidden = !shows }
    guard shows else { return }
    let tint = primary ? colors.accent : colors.accentAlt
    let key = "\(tint.rgba(for: appearance))|\(appearance.name.rawValue)"
    if key != highlightKey {
      highlightKey = key
      highlightLayers.forEach { $0.removeFromSuperlayer() }
      highlightLayers = CommandSurfaces.hovered(tint: tint, appearance: appearance, raw: true)
      for (k, l) in highlightLayers.enumerated() {
        l.cornerRadius = 6
        l.cornerCurve = .continuous
        l.zPosition = 1 + CGFloat(k) * 0.01
        l.name = k == 0 ? "pixel.list.highlight" : nil
        layer?.addSublayer(l)
      }
    }
    let row = rowFrame(highlight, width: list.bounds.width).insetBy(dx: 8, dy: 0)
    let visible = list.convert(row, to: self).intersection(scroll.frame)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for l in highlightLayers { l.frame = visible.isNull ? .zero : visible }
    CATransaction.commit()
  }

  final class FlippedList: NSView { override var isFlipped: Bool { true } }

  /// `ModalOptionRow`: 20 pt in, 15 above and below.
  final class Row: NSView {
    /// A tap area takes no click into a window that isn't key or with Dew behind (the window-activating click only
    /// brings the window forward); a background test run's posted press is no such click (`ActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !ActivatingPress.isActivating(in: window) }
    /// The pointer came onto (`entered`) or left the row, at that point in the window: its list reads the row under the
    /// pointer (`ScrollHover`).
    var pointerCrossed: ((_ windowPoint: NSPoint, _ entered: Bool) -> Void)?
    /// A move on the row (its list's held-back hover, `RestingPointer`); nil for a list that doesn't need it.
    var onMove: (() -> Void)?
    var onClick: (() -> Void)?
    private let app: AppState
    private let surface = SurfaceLayer()
    private let icon = StillLayer()
    private let title = Label(labelWithString: "")
    private let subtitle = Label(labelWithString: "")
    private let right = Label(labelWithString: "")
    private var caps: [CALayer] = []
    private var option: ModalOption?
    private var highlighted = false
    /// ⌥ held (the list's): the highlighted row shows its `optionRightText`.
    var optionHeld = false { didSet { if optionHeld != oldValue, highlighted { needsLayout = true } } }
    private var primary = true
    private var surfaceKey = ""
    private var tracking: NSTrackingArea?
    /// The palette's colours and the option's icon as `show` last gave them (layout reads only these).
    private var colors = PaletteColors()
    private var iconDrawn: (image: CGImage, scale: CGFloat, frame: CGRect)?

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      wantsLayer = true
      surface.masksToBounds = true
      surface.cornerRadius = 6
      surface.cornerCurve = .continuous
      layer?.addSublayer(surface)
      icon.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(icon)
      for label in [title, subtitle, right] {
        DewType.track(label, 14)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        addSubview(label)
      }
      // `Text` with no line limit: the title and subtitle wrap at the row's text width (they were cut with "…").
      for label in [title, subtitle] {
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
      }
      subtitle.textColor = .secondaryLabelColor
      right.textColor = .secondaryLabelColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ option: ModalOption, highlighted: Bool, primary: Bool, colors: PaletteColors, cache: CommandImageCache?) {
      self.option = option
      self.primary = primary
      self.highlighted = highlighted
      self.colors = colors
      let scale = window?.backingScaleFactor ?? 2
      let size = iconSize(option)
      iconDrawn = IconGlyph.draw(option.icon, .init(color: option.iconColor, fontSize: size, size: 30, height: 30,
                                                        imageCornerRadius: option.applyCircleMask ? 15 : nil),
                                     cache: cache, offline: false, appearance: effectiveAppearance, scale: scale)
        .map { ($0.image, scale, $0.frame) }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(option.title)
      needsLayout = true
    }

    func setHighlighted(_ on: Bool) {
      guard on != highlighted else { return }
      highlighted = on
      needsLayout = true
      // The row pulses as it lights: 0.8 % for 0.1 s, on fastSnap.
      guard on, let layer else { return }
      let c = CGPoint(x: bounds.width * (0.5 - layer.anchorPoint.x), y: bounds.height * (0.5 - layer.anchorPoint.y))
      var grown = CATransform3DMakeTranslation(c.x, c.y, 0)
      grown = CATransform3DScale(grown, 1.008, 1.008, 1)
      grown = CATransform3DTranslate(grown, -c.x, -c.y, 0)
      LayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: grown), animation: AnimationPolicy.app(.fastSnap))
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
        guard let layer = self?.layer else { return }
        LayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), animation: AnimationPolicy.app(.fastSnap))
      }
    }

    /// `ModalOptionRow.iconSize`: 27 pt for a lettered circle, 20 for other circles, else 16.
    private func iconSize(_ option: ModalOption) -> CGFloat {
      if let size = option.iconSize { return size }
      let name: String?
      switch option.icon {
      case .symbol(let s): name = s
      case .favicon(_, let fallback), .image(_, let fallback): name = fallback
      default: name = nil
      }
      if let name, name.contains("circle.fill") {
        let chars = Array(name)
        return chars.count > 1 && chars[1] == "." ? 27 : 20
      }
      return 16
    }

    override func layout() {
      super.layout()
      guard let option else { return }
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      surface.isHidden = true  // the list draws the highlighted row's ground on the glass (`placeHighlight`)
      surface.frame = CGRect(x: 8, y: 0, width: bounds.width - 16, height: bounds.height)
      let tint = primary ? colors.accent : colors.accentAlt
      let key = "\(tint.rgba(for: appearance))|\(appearance.name.rawValue)"
      if highlighted, key != surfaceKey {
        surfaceKey = key
        let flat = StillLayer()
        flat.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
        flat.backgroundColor = CommandSurfaces.hoveredColor(tint: tint, over: colors.background, appearance: appearance).cgColor
        surface.show([flat])
      }
      var x: CGFloat = 20
      icon.isHidden = iconDrawn == nil
      if let drawn = iconDrawn {
        icon.contents = drawn.image
        icon.contentsScale = drawn.scale
        icon.frame = drawn.frame.offsetBy(dx: x, dy: (bounds.height - 30) / 2)
      }
      x += 30 + 10 + 10
      var end = bounds.width - 20
      for cap in caps { cap.removeFromSuperlayer() }
      caps = []
      if let labels = option.shortcutLabels, let host = layer {
        // The glass keys (`glassKeys`), their face centred on the row less the side's room under it.
        let drawn = ModalSearchList.glassKeys(labels, appearance: appearance, scale: scale)
        let w = drawn.reduce(0) { $0 + $1.layout.width } + ModalSearchList.keySpacing * CGFloat(max(drawn.count - 1, 0))
        end -= w
        _ = Keycap.place(drawn, in: &caps, parent: host, x: end, midY: (bounds.height - HintGlassKey.travel) / 2, scale: scale,
                             spacing: ModalSearchList.keySpacing)
      }
      if let rightText = highlighted && optionHeld ? (option.optionRightText ?? option.rightText) : option.rightText {
        right.isHidden = false
        right.stringValue = rightText
        let rs = right.intrinsicContentSize
        end -= rs.width - 4
        right.frame = CGRect(x: end - 2, y: (bounds.height - rs.height) / 2, width: rs.width, height: rs.height)
        end -= 10
      } else {
        right.isHidden = true
      }
      title.attributedStringValue = NSAttributedString(string: option.title, attributes: [
        .font: DewType.font(14), .foregroundColor: NSColor.labelColor, .paragraphStyle: ModalSearchList.wrapping])
      subtitle.isHidden = option.subtitle == nil
      subtitle.attributedStringValue = NSAttributedString(string: option.subtitle ?? "", attributes: [
        .font: DewType.font(14), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: ModalSearchList.wrapping])
      let wrap = ModalSearchList.textWidth(rowWidth: bounds.width, rightTextWidth: option.rightText.map(ModalSearchList.rightTextWidth),
                                               capsWidth: ModalSearchList.capsWidth(option, colors: colors, appearance: appearance, scale: scale))
      let th = ModalSearchList.textHeight(option.title, width: wrap)
      let sh = option.subtitle.map { ModalSearchList.textHeight($0, width: wrap) } ?? 0
      let tw = min(ceil(title.intrinsicContentSize.width) - 4, wrap)
      let sw = min(ceil(subtitle.intrinsicContentSize.width) - 4, wrap)
      let textHeight = th + (option.subtitle == nil ? 0 : 2 + sh)
      let top = (bounds.height - textHeight) / 2
      title.frame = CGRect(x: x - 2, y: top, width: max(0, tw + 4), height: th)
      subtitle.frame = CGRect(x: x - 2, y: top + th + 2, width: max(0, sw + 4), height: sh)
      for label in [title, subtitle] { label.alphaValue = highlighted ? 1 : 0.7 }
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — highlights the row
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // The highlight follows the pointer onto a row (`pointerCrossed`'s enter), once the pointer has moved since the rows last
    // changed under it (`RestingPointer`). The list reads the row under the pointer: an enter or exit can come late or
    // out of order as it scrolls.
    // Pointer action: none — highlights the row
    override func mouseEntered(with event: NSEvent) { pointerCrossed?(event.locationInWindow, true) }
    // Pointer action: none — highlights the row
    override func mouseExited(with event: NSEvent) { pointerCrossed?(event.locationInWindow, false) }
    // A move on the row counts only while its list holds a hover back: the first move highlights the row the pointer
    // rested on; after that, nudging the pointer on a row leaves the highlight where it is.
    // Pointer action: none — highlights the row the pointer rested on, at its first move
    override func mouseMoved(with event: NSEvent) { if let onMove { onMove() } else { super.mouseMoved(with: event) } }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }
  }

  /// `ModalHintPill`: its icon (24 pt in 30) and title (14 pt), 10 pt in and 5 above and below, on the panel glass (r14),
  /// coming up 50 pt and fading in after `showAfter`.
  final class HintPill: NSView {
    private let glass: PanelGlass
    /// `panelOverlay`'s outline, 0.5 pt in (label colour at 5 %), as the dialog card's.
    private let outline = StillShapeLayer()
    private let icon = StillLayer()
    private let label = Label(labelWithString: "")
    private let hint: Hint

    init(app: AppState, hint: Hint) {
      self.hint = hint
      glass = PanelGlass(app: app)
      super.init(frame: .zero)
      wantsLayer = true
      // The panel's look at r14: the glass clipped 1 pt in (r13) and the outline on the edge 0.5 pt in; the pill's
      // glass ran to its frame, 1 px wider each side, with no outline.
      glass.cornerRadius = 13
      glass.rimInset = 0
      addSubview(glass)
      outline.fillColor = nil
      outline.lineWidth = 1
      outline.zPosition = 2
      layer?.addSublayer(outline)
      // Over the glass (a sublayer of its own can end up under the subviews' layers: the 🔒 was hidden).
      icon.zPosition = 1
      layer?.addSublayer(icon)
      // Its runs carry their own fonts, made again at a new Text size.
      label.attributedStringValue = Self.title(hint.title)
      addSubview(label)
      DewType.observe(self) { [weak self] in
        guard let self else { return }
        self.label.attributedStringValue = Self.title(self.hint.title)
        self.superview?.needsLayout = true
        self.needsLayout = true
      }
      layer?.opacity = 0
      DispatchQueue.main.asyncAfter(deadline: .now() + hint.showAfter) { [weak self] in
        guard let self, let layer = self.layer else { return }
        let motion = AnimationPolicy.app(.easeInOut(duration: hint.fadeInDuration))
        LayerMotion.set(layer, "opacity", to: 1, animation: motion)
        LayerMotion.replace(layer, "transform.translation.y", to: 0, animation: motion)
      }
      layer?.setValue(50, forKeyPath: "transform.translation.y")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `Text(LocalizedStringKey(title)).font(.system(size: 14)).foregroundColor(.primary)`: the markdown at 14 pt in the
    /// primary colour, leading (the prompts' markdown is 13 pt, secondary and centred, and a `textColor` set after an
    /// attributed string doesn't reach its runs: the hint was drawn small and grey).
    static func title(_ text: String) -> NSAttributedString {
      let out = NSMutableAttributedString(attributedString: PromptCard.markdown(text))
      let all = NSRange(location: 0, length: out.length)
      out.enumerateAttribute(.font, in: all) { value, range, _ in
        guard let font = value as? NSFont else { return }
        out.addAttribute(.font, value: NSFont(descriptor: font.fontDescriptor, size: DewType.size(14)) ?? DewType.font(14), range: range)
      }
      out.enumerateAttribute(.link, in: all) { value, range, _ in
        if value == nil { out.addAttribute(.foregroundColor, value: NSColor.labelColor, range: range) }
      }
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = .left
      paragraph.lineBreakMode = .byTruncatingTail
      out.addAttribute(.paragraphStyle, value: paragraph, range: all)
      return out
    }

    /// Takes the pointer (a list's own pill); the tour's line over Lazy Search's bar doesn't (`.allowsHitTesting(false)`).
    var takesClicks = true

    override func hitTest(_ point: NSPoint) -> NSView? { takesClicks ? super.hitTest(point) : nil }

    override var isFlipped: Bool { true }
    override var fittingSize: NSSize { NSSize(width: ModalSearchList.width, height: 30 + 10) }

    override func layout() {
      super.layout()
      glass.frame = bounds.insetBy(dx: 1, dy: 1)
      let appearance = effectiveAppearance
      outline.frame = bounds
      outline.path = Shapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 13.5)
      outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
      if let drawn = IconGlyph.draw(.symbol(hint.icon), .init(color: nil, fontSize: 24, size: 30, height: 30), cache: nil, offline: true,
                                        appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
        drawn.apply(to: icon)
        icon.contentsScale = window?.backingScaleFactor ?? 2
        icon.frame = drawn.frame.offsetBy(dx: 10, dy: 5)
      }
      let ls = label.intrinsicContentSize
      label.frame = CGRect(x: 10 + 30 + 10 - 2, y: (bounds.height - ls.height) / 2, width: min(ls.width, bounds.width - 50 - 10), height: ls.height)
    }
  }
}

/// The list modals (the command modals that are a `ModalSearchList`) and their options.
@MainActor
enum ListModals {
  static func view(for modal: Modal, env: CommandEnvironment, app: AppState) -> NSView? {
    let list = { (fixed: String?, placeholder: String, icon: String?, celebrating: Bool, primary: Bool, max: CGFloat, initial: String?,
                  style: ModalSearchList.Style, options: [ModalOption], search: ((String) -> [ModalOption])?,
                  hint: ModalSearchList.Hint?) in
      ModalSearchList(env: env, app: app, fixedPlaceholder: fixed, placeholder: placeholder, initialText: initial, style: style, iconName: icon,
                          celebratingCompletion: celebrating, primary: primary, maxContentHeight: max, options: options,
                          searchOptionsOverride: search, hint: hint)
    }
    switch modal {
    case .renameTab(let tabID):
      return RenameTabModal(env: env, app: app, tabID: tabID)
    case .favoritePicker:
      return FavoritePickerView(env: env, app: app)
    case .spinner(let reason):
      return Spinner(app: app, reason: reason)
    case .accountPreferences(let category):
      return PreferencesView(env: env, app: app, selected: category)
    case .clearTabs:
      // "Free pages": unload the web content of every loaded page in a set of workspaces, keeping the pages.
      let all = env.context.visibleWorkspaces.map(\.id)
      let current = env.context.currentWorkspaceID.map { [$0] } ?? []
      let others = all.filter { $0 != env.context.currentWorkspaceID }
      let icon = IconSpec.symbol("arrow.triangle.2.circlepath")
      return list("Free pages in", "", "bolt.fill", true, true, 250, nil, .standard, [
        ModalOption(title: "this workspace", icon: icon, shortcutLabels: ["1"]) { env.context.freeTabs(inWorkspaces: current) },
        ModalOption(title: "all other workspaces", icon: icon, shortcutLabels: ["2"]) { env.context.freeTabs(inWorkspaces: others) },
        ModalOption(title: "all workspaces", icon: icon, shortcutLabels: ["3"]) { env.context.freeTabs(inWorkspaces: all) },
      ], nil, nil)
    case .editPinnedUrl(let tabID):
      let tab = env.context.tab(tabID)
      let pinned = tab?.pinnedURL?.absoluteString ?? ""
      return list(nil, "", "dew.pin", true, tab.map { !$0.isInSideView } ?? true, 250, tab?.pinnedURL?.absoluteString, .compact, [], { text in
        guard text != pinned else { return [] }
        return [ModalOption(title: "Save pinned URL", icon: .symbol("")) { env.context.editPinnedURL(tabID, urlString: text) }]
      }, ModalSearchList.Hint(title: "Reset this pinned page to the link below", icon: "📌", showAfter: 0.5, fadeInDuration: 0.5))
    case .changeSearchEngine:
      let current = env.settings.settings.preferredSearchEngine
      let options = SearchEngine.allCases.filter(\.usableAsDefault).enumerated().map { index, engine -> ModalOption in
        if case .custom = engine, case .custom = current {
          return ModalOption(title: "Edit custom search engine", icon: .symbol("magnifyingglass")) { env.modals.present(.editCustomSearchEngine) }
        }
        return ModalOption(title: engine.displayTitle, subtitle: engine.displaySubtitle.isEmpty ? nil : engine.displaySubtitle, icon: engine.icon,
                               shortcutLabels: ["\(index + 1)"]) {
          if case .custom = engine { env.modals.present(.editCustomSearchEngine) } else { env.settings.settings.preferredSearchEngine = engine }
        }
      }
      return list(nil, "Choose a search engine", "magnifyingglass", true, true, 250, nil, .standard, options, nil, nil)
    case .editCustomSearchEngine:
      // `EditCustomSearchEngineModalView`: the custom engine's address, "%s" where the words go ("[searchTerms]" is read
      // as it); shown as Chrome writes it.
      var initial = ""
      if case .custom = env.settings.settings.preferredSearchEngine { initial = env.settings.settings.preferredSearchEngine.displaySubtitle }
      let placeholder = SearchEngine.google.searchURLTemplate.replacingOccurrences(of: SearchEngine.legacyPlaceholder, with: SearchEngine.placeholder)
      return list(nil, placeholder, "magnifyingglass", true, true, 250, initial, .standard, [], { query in
        guard !query.isEmpty else {
          return [ModalOption(title: "Go back", icon: .symbol("arrowshape.turn.up.backward.fill")) { env.modals.present(.changeSearchEngine) }]
        }
        // A web address: "kagi.com/search?q=" gets https://; "hello" isn't one (`SearchEngine.customTemplate`).
        guard let custom = SearchEngine.customTemplate(typed: query) else { return [] }
        let query = custom.template, url = custom.url
        // Without a place for the words every search would open the same page.
        guard query.contains(SearchEngine.placeholder) else {
          return [ModalOption(title: "Put %s where the words go", subtitle: query, icon: .favicon(page: url, fallback: "globe"),
                                  disabled: true) {}]
        }
        return [ModalOption(title: url.websiteName?.capitalizingFirstLetter() ?? "Custom Engine", subtitle: query,
                                icon: .favicon(page: url, fallback: "globe")) {
          env.settings.settings.preferredSearchEngine = SearchEngine(rawValue: query)
        }]
      }, nil)
    case .changePreferredColorScheme:
      let options = ColorSchemeSetting.allCases.enumerated().map { index, setting in
        ModalOption(title: setting.title, subtitle: setting.subtitle.isEmpty ? nil : setting.subtitle, icon: .symbol(setting.icon),
                        shortcutLabels: ["\(index + 1)"]) {
          env.context.colorScheme = setting
          if setting == .custom { env.context.showThemePicker() }
        }
      }
      return list("Change color scheme to", "", "arrow.up.arrow.down", true, true, 250, nil, .standard, options, nil, nil)
    case .changeNotificationSetting:
      let options = WebNotificationSetting.allCases.enumerated().map { index, setting in
        ModalOption(title: setting.title, subtitle: setting.text, icon: .symbol(setting.icon), shortcutLabels: ["\(index + 1)"]) {
          env.context.notificationSetting = setting
        }
      }
      return list(nil, "Choose your notification settings", "bell.circle.fill", true, true, 250, nil, .standard, options, nil, nil)
    case .workspaceMoveView(let target):
      return workspaceMove(target, env: env, list: list)
    case .pageProfileView(let target):
      // Settings › Advanced › Experimental "Per-page profiles": the profiles as the page menu's Profile lists them, the
      // workspace's own marked, the one the pages load in now saying so.
      let ids = target.tabIDs
      let options = env.context.pageProfileChoices(ids).enumerated().map { index, choice in
        ModalOption(title: choice.isWorkspaces ? "\(choice.name) (default)" : choice.name, rightText: choice.isCurrent ? "Current" : nil,
                    icon: .symbol("person.crop.circle"), shortcutLabels: index < 9 ? ["\(index + 1)"] : nil) {
          env.context.setPageProfile(choice.id, tabIDs: ids)
          env.context.selectedTabIDs = []
        }
      }
      return list("Change page profile to", "", "person.crop.circle", true, true, 250, nil, .standard, options, nil, nil)
    case .help:
      // "Your reports" says how many have news, following answers that come while Help is open.
      let view = list(nil, "What are you looking for?", "questionmark.circle.fill", true, true, 500, nil, .standard, helpOptions(env: env), nil, nil)
      let observation = StateObservation(value: { [weak env] in env?.backend?.reports.unread ?? 0 }, changed: { [weak view, weak env] _ in
        guard let env else { return }
        view?.replaceOptions(helpOptions(env: env))
      })
      objc_setAssociatedObject(view, &helpObservationKey, observation, .OBJC_ASSOCIATION_RETAIN)
      return view
    default:
      return nil
    }
  }

  private nonisolated(unsafe) static var helpObservationKey: UInt8 = 0

  /// `HelpModalView`'s options. Without Dew Agent (`AppExtras.appChat` nil) no Ask how; without a server
  /// (`env.backend` nil) none of the reports, which go to the Dew team. Their number keys count what's left.
  private static func helpOptions(env: CommandEnvironment) -> [ModalOption] {
    let unread = env.backend?.reports.unread ?? 0
    let reports = unread == 0 ? "See what you've sent and the Dew team's answers."
      : unread == 1 ? "1 report has news. Open it to read." : "\(unread) reports have news. Open them to read."
    let reporting = env.backend != nil
    var rows: [(title: String, subtitle: String?, icon: String, run: @MainActor () -> Void)] = []
    if AppExtras.appChat != nil {
      rows.append(("Ask how to do anything", "Dew Agent answers from Dew's own Help, and can change settings for you.",
                   "questionmark.bubble.fill", { env.run(.askHowTo) }))
    }
    if reporting {
      rows.append(("Report a problem", "Tell the Dew team what went wrong.", "exclamationmark.bubble.fill", { env.run(.openFeedbackForm) }))
      rows.append(("Dew is slow right now", "Catch what Dew is doing, and send it with a report.", "tortoise.fill", { env.run(.reportSlow) }))
      rows.append(("Suggest an idea", "Tell the Dew team what you'd like Dew to do.", "lightbulb.fill", { env.run(.suggestIdea) }))
      rows.append(("Your reports", reports, "tray.full.fill", { env.run(.showReports) }))
    }
    rows.append(("Shortcuts cheat sheet", nil, "keyboard", { env.run(.toggleCheatSheet) }))
    rows.append(("Restart walkthrough", nil, "checklist", { env.run(.restartWalkthrough) }))
    var options = rows.enumerated().map { index, row in
      ModalOption(title: row.title, subtitle: row.subtitle, icon: .symbol(row.icon), shortcutLabels: ["\(index + 1)"], action: row.run)
    }
    options.append(ModalOption(title: "Search all Dew functions", icon: .symbol("square.2.stack.3d"),
                               shortcutLabels: env.shortcuts.keycaps(for: .lazySearchCommands)) { env.run(.lazySearchCommands) })
    return options
  }

  /// `WorkspaceMoveModalView`: the workspaces the pages can move to (private pages only to private workspaces), then
  /// "Create new workspace" (named after what's typed, its icon its first letter's circle or a favourite emoji; with
  /// nothing typed, named for its pages).
  private static func workspaceMove(_ target: ModalTarget, env: CommandEnvironment,
                                    list: (String?, String, String?, Bool, Bool, CGFloat, String?, ModalSearchList.Style, [ModalOption],
                                           ((String) -> [ModalOption])?, ModalSearchList.Hint?) -> ModalSearchList) -> NSView {
    let primary: Bool = {
      switch target {
      case .selection: return true
      case .tab(let id): return env.context.tab(id).map { !$0.isInSideView } ?? true
      }
    }()
    let movesPrivate = target.tabIDs.first.flatMap { env.context.tab($0)?.isPrivate } ?? (env.context.currentWorkspace?.isPrivate ?? false)
    let move = { (workspaceID: UUID) in
      let ids = target.tabIDs
      // The pages that open again there (other cookies) with unsaved changes ask first.
      env.context.askBeforeMoving(ids, toWorkspace: workspaceID) {
        // The batch starts at its first step that registers an Undo (a pinned page spared first doesn't).
        let before = env.context.undoChangeCount
        for tabID in ids {
          if let parentID = env.context.tab(tabID)?.parentID, ids.contains(parentID) { continue }
          env.context.moveTab(tabID, toWorkspace: workspaceID, stackUndo: env.context.undoChangeCount > before)
        }
        env.context.selectedTabIDs = []
      }
    }
    // One of the tour's practice pages is among them: those stay in the Playground, so there's nowhere to offer. Not
    // Agents (`Workspace.isMoveTarget`), nor the one every page is already in (a mixed selection can go to any of theirs).
    let movesPractice = target.tabIDs.contains { PlaygroundPages.isPractice(env.context.tab($0)?.url) }
    let homes = Set(target.tabIDs.map { env.context.tab($0)?.workspaceID })
    let workspaces = movesPractice ? [] : env.context.visibleWorkspaces.filter {
      $0.isPrivate == movesPrivate && $0.isMoveTarget && homes != [$0.id]
    }
    let options = workspaces.enumerated().map { index, workspace in
      ModalOption(title: workspace.title, icon: workspace.iconSpec, shortcutLabels: ["\(index + 1)"]) { move(workspace.id) }
    }
    let createID = UUID()
    let favorites = ["🐵", "💼", "📖", "💻", "💬", "📆", "🧬", "❤️", "✉️", "🧭", "🦄", "🎲", "📈", "✅", "📝", "👀", "🥑", "🧠", "🚀", "😇"]
    return list("Move page to", "", "arrow.up.arrow.down", true, primary, 250, nil, .standard, options, { text in
      if movesPractice { return [] }
      return [ModalOption(id: createID, title: "Create new workspace", icon: .symbol("plus"), applyCircleMask: false, shortcutLabels: ["+"]) {
        let newID: UUID?
        if text.isEmpty, movesPrivate {
          newID = env.context.createPrivateWorkspace()
        } else if text.isEmpty, let app = env.context as? AppState {
          // Named for its pages, then by Dew Agent (never a throwaway quick workspace). The pages whose
          // parent isn't moving too (they go with it).
          let ids = target.tabIDs
          let rootIDs = ids.filter { id in env.context.tab(id)?.parentID.map { !ids.contains($0) } ?? true }
          let pages = rootIDs.compactMap { id in app.library.allTabs.first { $0.id == id } }
          app.actions.createWorkspace(movingIn: pages)
          env.context.selectedTabIDs = []
          return
        } else if text.isEmpty {
          return
        } else {
          let icon: String
          if let first = text.first, first.isLetter || first.isNumber { icon = "\(first.lowercased()).circle.fill" } else { icon = favorites.randomElement() ?? "🫥" }
          newID = env.context.createWorkspace(title: text, icon: icon, isPrivate: movesPrivate, switchTo: true)
        }
        guard let newID else { return }
        move(newID)
        if !text.isEmpty, let app = env.context as? AppState, let workspace = app.library.workspaces.first(where: { $0.id == newID }) {
          AppExtras.modals?.magicRename(workspace, app: app)
        }
      }]
    }, nil)
  }
}

/// Rename a page (Modals/Views/RenameTabModalView.swift's `RenameTabModalView`, in AppKit): one 60 pt field row on the
/// theme's background (r14, the panel outline): the page's icon (25 pt, secondary while the field is empty) in a 31 pt
/// well (the background a step lighter, r5), 12 pt before the field (20 pt light, the page's title as placeholder). ⏎
/// renames it (trimmed), "Done 🎉" slides in, and the modal closes 0.5 s later; ⎋ closes it.
@MainActor
final class RenameTabModal: NSView {
  private let env: CommandEnvironment
  private let app: AppState
  private let tabID: UUID
  private var text: String
  private var taskComplete = false
  private let well = StillLayer()
  private let icon = StillLayer()
  private let outline = StillShapeLayer()
  private let done = Label(labelWithString: "Done 🎉")
  private var navigable: NavigableField!
  /// The palette's colours and the page's icon as last read (`layout()` reads only these).
  private var colors: PaletteColors
  private var paletteObservation: StateObservation?
  private var iconObservation: StateObservation?
  private var iconDrawn: (image: CGImage, scale: CGFloat, frame: CGRect)?

  init(env: CommandEnvironment, app: AppState, tabID: UUID) {
    self.env = env
    self.app = app
    self.tabID = tabID
    text = env.context.tab(tabID)?.overriddenTitle ?? ""
    colors = PaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 14
    layer?.cornerCurve = .continuous
    for l in [well, icon] {
      l.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
      layer?.addSublayer(l)
      l.zPosition = 10
    }
    well.cornerRadius = 5
    well.cornerCurve = .continuous
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.zPosition = 5
    layer?.addSublayer(outline)
    DewType.track(done, 14)
    done.isHidden = true
    addSubview(done)
    navigable = NavigableField(config())
    addSubview(navigable.field)
    setAccessibilityIdentifier("modal.renameTab")
    paletteObservation = PaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
    // The page's icon as it loads or changes (its favicon, the cache's image of it).
    iconObservation = StateObservation(value: { [weak self] () -> Reads in
      var r = Reads()
      guard let self else { return r }
      let tab = self.env.context.tab(self.tabID)
      r.add(tab?.faviconURL)
      r.add(tab?.isPrivate)
      if let url = tab?.faviconURL { r.add(self.app.commandSystem?.imageCache.image(for: url, offline: tab?.isPrivate == true)) }
      return r
    }, changed: { [weak self] _ in self?.drawIcon() })
    drawIcon()
  }

  /// The page's icon (25 pt, secondary while the field is empty), drawn as it or the field's emptiness changes; placed by
  /// `layout()`.
  private func drawIcon() {
    let tab = env.context.tab(tabID)
    let spec: IconSpec = tab?.faviconURL.map { .image($0, fallback: "safari") } ?? .symbol("safari")
    let scale = window?.backingScaleFactor ?? 2
    // A symbol (`safari`, or a favicon's fallback) at the body size: 13 pt, centred in the 25 pt box (it was drawn at
    // 25 pt).
    iconDrawn = IconGlyph.draw(spec, .init(color: text.isEmpty ? .secondaryLabelColor : .labelColor, fontSize: NSFont.systemFontSize, size: 25, height: 25),
                                   cache: app.commandSystem?.imageCache, offline: tab?.isPrivate == true, appearance: effectiveAppearance, scale: scale)
      .map { ($0.image, scale, $0.frame) }
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    drawIcon()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    drawIcon()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize { NSSize(width: 548, height: 60) }

  private func config() -> NavigableField.Config {
    NavigableField.Config(placeholder: env.context.tab(tabID)?.title ?? "", text: { [weak self] in self?.text ?? "" }, setText: { [weak self] value in
      guard let self, value != self.text else { return }
      let wasEmpty = self.text.isEmpty
      self.text = value
      if wasEmpty != value.isEmpty { self.drawIcon() }
    }, fontSize: 20, fontWeight: .light, insertionColor: colors.accent, numberOfOptions: 1, wrapAround: false,
    highlightedIndex: { 0 }, setHighlightedIndex: { _ in }, allowComplete: false, choose: { [weak self] _ in self?.commit() },
    cancel: { [weak self] in self?.env.modals.dismiss() }, disabled: taskComplete)
  }

  private func commit() {
    guard !taskComplete else { return }
    env.context.renameTab(tabID, title: text.trimmingCharacters(in: .whitespaces))
    taskComplete = true
    navigable.update(config())
    done.isHidden = false
    if let layer = done.layer ?? { done.wantsLayer = true; return done.layer }() {
      let slide = CABasicAnimation(keyPath: "transform.translation.x")
      slide.fromValue = 60
      slide.toValue = 0
      slide.duration = AnimationPolicy.app.enabled ? Motion.duration(0.1) : 0
      slide.timingFunction = CAMediaTimingFunction(controlPoints: 0, 0, 0.58, 1)
      layer.add(slide, forKey: "dew.done")
    }
    let modalID = env.modals.modalID
    let env = self.env
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      // Another modal opened meanwhile (⌘K) stays up.
      if env.modals.modalID == modalID { env.modals.dismiss() }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let background = colors.background
    layer?.backgroundColor = background.cgColor(in: appearance)
    outline.frame = bounds
    outline.path = Shapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 13.5)
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    let mid = bounds.height / 2
    well.frame = CGRect(x: 20.5, y: mid - 15.5, width: 31, height: 31)
    well.backgroundColor = background.highlighted(.low).cgColor(in: appearance)
    if let drawn = iconDrawn {
      icon.contents = drawn.image
      icon.contentsScale = drawn.scale
      icon.frame = drawn.frame.offsetBy(dx: well.frame.midX - 12.5, dy: well.frame.midY - 12.5)
    }
    // The field starts 8 pt after the well's 12 pt trailing padding and fills the row to the panel's trailing edge
    // ("Done 🎉" sits over it); its origin on a whole pixel (checked 27 Nov: the field started 8.5 pt left of
    // the reference capture's and ended 16 pt short, and at 1x its field editor, on a half point, grew a point each
    // way and drew the words a pixel high).
    let scale = window?.backingScaleFactor ?? 2
    let x = Pixel.round(well.frame.maxX + 12 + 8, scale: scale)
    let end = bounds.width
    let fh = navigable.field.intrinsicContentSize.height
    navigable.field.frame = navigable.field.frame(forAlignmentRect: CGRect(x: x, y: Pixel.round(mid - fh / 2, scale: scale),
                                                                           width: max(0, end - x), height: fh))
    let ds = done.intrinsicContentSize
    done.frame = CGRect(x: bounds.width - 10 - ds.width + 2, y: mid - ds.height / 2, width: ds.width, height: ds.height)
  }
}

/// A long job's overlay (Modals/Views/SpinnerModalView.swift's `SpinnerModalView`, in AppKit): the whole window frosted
/// (the frame's glass), fading in over 0.3 s, with the reason's emoji (50 pt bold), its
/// words (28 pt bold) and a dot more each second, and, after 3 s, "This could take up to a few minutes." (title 3 light,
/// secondary) springing up from nothing.
@MainActor
final class Spinner: NSView {
  private let app: AppState
  private let reason: SpinnerReason
  private let fill = GlassFillView()
  private var glass: NSView?
  private let emoji = StillLayer()
  private let label = Label(labelWithString: "")
  private let note = WrapLabel(wrappingLabelWithString: "This could take up to a few minutes.")
  /// The first dot comes as the overlay appears, then one a second.
  private var dots = 1
  /// The note has sprung up (3 s on); until then it's held at 1 % on its centre.
  private var noteGrown = false
  private var timer: Timer?
  private let started = Date()
  /// The palette's colours as last read.
  private var colors: PaletteColors
  private var paletteObservation: StateObservation?
  private var fadedIn = false

  init(app: AppState, reason: SpinnerReason) {
    self.app = app
    self.reason = reason
    colors = PaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    let view = GlassView()
    view.contentView = fill
    addSubview(view)
    glass = view
    layer?.addSublayer(emoji)
    emoji.zPosition = 10
    DewType.track(label, 28, weight: .bold)
    label.alignment = .center
    DewType.track(note, 15, weight: .light)
    note.textColor = .secondaryLabelColor
    note.alignment = .center
    note.alphaValue = 1
    addSubview(label)
    addSubview(note)
    note.wantsLayer = true
    paletteObservation = PaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.tick() }
    }
    setAccessibilityIdentifier("modal.spinner")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { timer?.invalidate(); timer = nil }
    if window != nil, !fadedIn { fadeIn() }
  }

  /// The frost fades in over 0.3 s (easeInOut) as the overlay first shows; at once with Allow Animations off. In Core
  /// Animation, on the frost's own layer: the view's alpha stays 1, the motion runs from 0 on the render server.
  private func fadeIn() {
    fadedIn = true
    let background = glass ?? fill
    background.wantsLayer = true
    guard AnimationPolicy.app.enabled, let layer = background.layer else { return }
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = 0
    fade.toValue = 1
    fade.duration = Motion.duration(0.3)  // at the app's length
    fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.42, 0, 0.58, 1)
    fade.fillMode = .backwards
    layer.add(fade, forKey: "dew.spinner.fadeIn")
  }

  private func tick() {
    dots = (dots + 1) % 4
    if !noteGrown, Date().timeIntervalSince(started) >= 3, let layer = note.layer {
      noteGrown = true
      let spring = AnimationPolicy.app(.spring(response: 0.5, dampingFraction: 0.825))
      for key in ["transform.scale", "transform.translation.x", "transform.translation.y"] {
        LayerMotion.replace(layer, key, to: key == "transform.scale" ? 1 : 0, animation: spring)
      }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    glass?.frame = bounds
    fill.frame = glass?.bounds ?? bounds
    if glass != nil {
      // The opacity in the colour, not on the view.
      fill.layer?.backgroundColor = colors.background.opacity(colors.frameGlassFillOpacity(dark: ColorMath.isDark(appearance))).cgColor(in: appearance)
      fill.alphaValue = 1
    } else {
      fill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.2).cgColor
    }
    label.stringValue = reason.text + String(repeating: ".", count: dots)
    let ls = label.intrinsicContentSize
    let ns = note.sizeThatFits(NSSize(width: min(600, bounds.width - 20), height: .greatestFiniteMagnitude))
    var emojiSize = CGSize(width: 55, height: 55)
    if let drawn = IconGlyph.draw(.symbol(reason.emoji), .init(color: nil, fontSize: 50, weight: .bold, size: 55, height: 55), cache: nil, offline: true,
                                      appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
      drawn.apply(to: emoji)
      emoji.contentsScale = window?.backingScaleFactor ?? 2
      emojiSize = drawn.frame.size
    }
    let stack = 55 + 25 + ls.height + 10 + ns.height
    var y = (bounds.height - stack) / 2
    emoji.frame = CGRect(x: (bounds.width - emojiSize.width) / 2, y: y + (55 - emojiSize.height) / 2, width: emojiSize.width, height: emojiSize.height)
    y += 55 + 25
    label.frame = CGRect(x: (bounds.width - ls.width) / 2, y: y, width: ls.width, height: ls.height)
    y += ls.height + 10
    note.frame = CGRect(x: (bounds.width - ns.width) / 2, y: y, width: ns.width, height: ns.height)
    // `.scaleEffect(longAppear ? 1 : 0.01)` on its centre. Set again on each pass: the note's layer is AppKit's, and the
    // scale set once in `init` was gone by the first capture (the note showed at once); the layer's
    // anchor is its corner, so a translation keeps the 1 % note on its centre.
    if !noteGrown, let layer = note.layer {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.setValue(0.01, forKeyPath: "transform.scale")
      layer.setValue(ns.width / 2 * 0.99, forKeyPath: "transform.translation.x")
      layer.setValue(ns.height / 2 * 0.99, forKeyPath: "transform.translation.y")
      CATransaction.commit()
    }
  }
}
