import AppKit
import DewCore

/// A section's label in the page list (Rows/TabListRowsViews.swift's `TabListDividerView`, in AppKit): "Main" or "Side"
/// at 12 pt semibold, primary at 60 %, the section's colour (accent, accentAlt for Side) while that area has the
/// focus, and then its symbol 6 pt after it, coming in at 80 % on the interactive spring; on the frame's fill, its text
/// 1 pt short of the page rows' inset, 11 pt down (3 at the list's top).
@MainActor
final class TwinSectionLabel: NSView {
  private let app: AppState
  private(set) var section: TabListSection
  private(set) var atTop: Bool
  private let label = TwinLabel(labelWithString: "")
  /// The symbol: comes and goes as a whole (opacity, scale); inside it, the shown glyph and the one fading out under it
  /// (LayerSymbol's two stacked glyph layers, each fading on the change's curve).
  private let icon = TwinStillLayer()
  private let glyph = TwinStillLayer()
  private let fading = TwinStillLayer()
  private var observation: TwinObservation?
  private var wasFocused: Bool?
  /// The curve of the change that last asked for a layout (TwinMotion's: the change's own animation; nil under
  /// `.disablesAnimations`): a symbol change moves on it. Today's label is in its own row's hosting view, so it takes the
  /// change's own transaction, not RootView's fastSnap (opening the split swaps it at once; ⌘ or the handle closing it
  /// fades on their fastSnap; focus mode's toggle on slowSmooth).
  private var changeMotion: Animation?
  private var laidSymbol: String?
  /// The icon's drawn side (it's placed from the label on every layout, drawn or not).
  private var iconSide: CGFloat = 0

  init(app: AppState, section: TabListSection, atTop: Bool) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("sectionLabel.init", launchTally) }
    self.app = app
    self.section = section
    self.atTop = atTop
    super.init(frame: .zero)
    wantsLayer = true
    label.font = .systemFont(ofSize: 12, weight: .semibold)
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    icon.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(icon)
    for l in [fading, glyph] {
      l.contentsGravity = .resizeAspect
      icon.addSublayer(l)
    }
    fading.opacity = 0
    shown = readShown()
    observation = TwinObservation(value: { [weak self] in self?.readShown() ?? Shown() }, changed: { [weak self] motion in
      guard let self else { return }
      self.shown = self.readShown()
      // Kept only for a change the label can show now: one it wasn't on screen for shows at once when it comes back.
      let disables = (self.observation?.flags ?? []).contains(.disablesAnimations)
      self.changeMotion = disables || self.window == nil || self.isHiddenOrHasHiddenAncestor ? nil : motion
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("sectionLabel.moveToWindow", launchTally) }
    super.viewDidMoveToWindow()
    changeMotion = nil
  }

  func show(_ section: TabListSection, atTop: Bool) {
    if section != self.section {
      wasFocused = nil
      changeMotion = nil
      E2EViewFramesTwin.untag(label, id: Self.e2eID(self.section))
    }
    self.section = section
    self.atTop = atTop
    needsLayout = true
  }

  /// The title as it showed in `old`, over it, fading out on `motion` and gone when its fade ends (in the layer's own
  /// time). Named as `TwinLayerMotion`'s stills are, for E2E's `expectMotion`.
  private func fadeTint(from old: NSColor, motion: Animation) {
    let copy = TwinLabel(labelWithString: label.stringValue)
    copy.font = label.font
    copy.lineBreakMode = label.lineBreakMode
    copy.textColor = old
    copy.frame = label.frame
    copy.setAccessibilityElement(false)
    copy.wantsLayer = true
    addSubview(copy, positioned: .above, relativeTo: label)
    guard let layer = copy.layer else { return copy.removeFromSuperview() }
    layer.name = "twin.fading"
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak copy] in MainActor.assumeIsolated { copy?.removeFromSuperview() } }
    TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
    CATransaction.commit()
  }

  /// The title's E2E id (`TabListDividerView`'s).
  static func e2eID(_ section: TabListSection) -> String { section == .main ? "sidebar.section.main" : "sidebar.section.side" }

  private var title: String {
    switch section {
    case .main: return "Main"
    case .side: return "Side"
    }
  }

  private var symbol: String {
    switch section {
    case .main: return shown.splitSide ? "rectangle.lefthalf.inset.fill" : "rectangle.inset.fill"
    case .side: return "rectangle.righthalf.inset.fill"
    }
  }

  private var isFocused: Bool {
    switch section {
    case .main: return shown.focus == .primary
    case .side: return shown.focus == .secondary
    }
  }

  /// What the label shows, read in its observation: `layout()` reads only this.
  private struct Shown: Equatable {
    var focus: FocusedPane?
    var splitSide = false
    var colors = TwinPaletteColors()
  }

  private var shown = Shown()

  private func readShown() -> Shown {
    Shown(focus: app.currentWorkspace?.liveState.focusedOn, splitSide: app.splitScreenShowsSideTab, colors: TwinPaletteColors(app.palette))
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("sectionLabel.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    let colors = shown.colors
    layer?.backgroundColor = colors.frameFill.cgColor(in: appearance)
    let focused = isFocused
    let color: NSColor = focused ? (section == .side ? colors.accentAlt : colors.accent) : NSColor.labelColor.opacity(0.6)
    if label.stringValue != title { label.stringValue = title }
    // Today's title tints on the interactive spring as its area takes or loses the focus (`.colorMultiply(color)` inside
    // `.animationWrapper(.interactiveSpring(), value: isFocused)`): a copy of the title in its old tint fades out over it
    // as it fades in, a blend of the two colours. A live copy, not a still: the title draws with the sidebar's vibrancy,
    // which a still of it lost (60 % grey came out near black). Any other change of colour (the theme's) is at once.
    let tint = window != nil && wasFocused != nil && wasFocused != focused ? AnimationPolicy.app(.interactiveSpring()) : nil
    if label.textColor != color {
      if let tint, let old = label.textColor { fadeTint(from: old, motion: tint) }
      label.textColor = color
      if tint != nil { TwinLayerMotion.fadeIn(label, animation: tint) }
    }
    E2EViewFramesTwin.tag(label, Self.e2eID(section))
    let s = label.intrinsicContentSize
    let x = Metrics.tabContentInset - 1 - 2
    let top: CGFloat = atTop ? 3 : 11
    label.frame = CGRect(x: x, y: top, width: min(s.width, max(0, bounds.width - x - Metrics.tabContentInset)), height: s.height)
    // The symbol, on the title's line, coming in and out at 80 % (`.opacity.combined(with: .scale(0.8))`). It shows only
    // while its area has the focus: drawn then, and left as it was while it fades out (today's leaving icon keeps its colour).
    // A new symbol while it shows (Main's as split screen opens or closes) cross-fades as LayerSymbol's, on the change's
    // own curve (above); at once without one, or for a change the label wasn't laid out for while in a window.
    let scale = window?.backingScaleFactor ?? 2
    let motion = window == nil ? nil : changeMotion.flatMap { AnimationPolicy.app($0) }
    changeMotion = nil
    if focused || glyph.contents == nil,
       let image = TwinSymbols.image(symbol, pointSize: 12, weight: .semibold, color: color, appearance: appearance, scale: scale) {
      // Drawn again only when the image is another (TwinSymbols caches by symbol, resolved colour and scale): a layout in
      // between leaves a cross-fade running; a new scale or appearance draws it again.
      if glyph.contents as AnyObject? !== image.image || image.outline != nil || image.opaqueImage != nil {
        if let laid = laidSymbol, laid != symbol, wasFocused == true, focused, glyph.contents != nil, let motion {
          // The old glyph fades out from where it shows as the new one fades in over it, each on the change's curve.
          TwinSymbols.clear(glyph)
          fading.contents = glyph.contents
          fading.contentsScale = glyph.contentsScale
          let shown = CGFloat(glyph.presentation()?.opacity ?? glyph.opacity)
          TwinLayerMotion.set(fading, "opacity", to: shown, animation: nil)
          TwinLayerMotion.set(fading, "opacity", to: 0, animation: motion)
          glyph.contents = image.image
          TwinLayerMotion.set(glyph, "opacity", to: 0, animation: nil)
          TwinLayerMotion.set(glyph, "opacity", to: 1, animation: motion)
        } else {
          TwinLayerMotion.set(fading, "opacity", to: 0, animation: nil)
          TwinLayerMotion.set(glyph, "opacity", to: 1, animation: nil)
          image.apply(to: glyph)
        }
        laidSymbol = symbol
      }
      glyph.contentsScale = image.scale
      iconSide = max(image.size.width, image.size.height)
    }
    // Placed from the label on every layout: a leaving icon moves with its row (a section re-used at the list's top).
    icon.bounds = CGRect(x: 0, y: 0, width: iconSide, height: iconSide)
    icon.position = CGPoint(x: label.frame.maxX - 2 + 6 + iconSide / 2, y: label.frame.midY)
    for l in [fading, glyph] { l.frame = icon.bounds }
    let animation = wasFocused == nil || wasFocused == focused ? nil : AnimationPolicy.app(.interactiveSpring())
    wasFocused = focused
    TwinLayerMotion.set(icon, "opacity", to: focused ? 1 : 0, animation: animation)
    TwinLayerMotion.replace(icon, "transform.scale", to: focused ? 1 : 0.8, animation: animation)
  }
}

/// "New Page" / "New Side Page" (Rows/TabListRowsViews.swift's `CreatePageButtonView`, in AppKit): a pill-tall row 2 pt
/// in from top and bottom, ＋ (15 pt medium in a 15 pt column) then the name in secondary, at 80 % until hovered;
/// hovered, the ＋ takes the accent (accentAlt in Side) and the row its colour at 10 % (r10); 0.2 s ease between. Its
/// keys in a tooltip on its right. With the Locked section (Classic sidebar off) it's always there, reads "New Main Page"
/// next to a Side section, stays while a page is dragged and is lit when it's the drop's target with no slot to show;
/// with Classic sidebar on, as before: hidden during a drag and when the section already holds a fresh New Page.
@MainActor
final class TwinCreatePageRow: NSView, TwinHoversUnderModal {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let app: AppState
  /// nil: the empty workspace's button.
  private(set) var section: TabListSection?
  private let plus = TwinStillLayer()
  private let label = TwinLabel(labelWithString: "")
  private let chip = TwinStillLayer()
  private var hovering = false
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  private var hoverTip: TwinToolTip?
  /// The workspace whose list it's in when that isn't the one shown (a swipe's neighbour preview,
  /// `CreatePageButtonView.workspace`): its label is that workspace's.
  weak var workspace: Workspace? {
    didSet {
      guard workspace !== oldValue else { return }
      observeState()
      readState()
    }
  }
  private var shownWorkspace: Workspace? { workspace ?? app.currentWorkspace }

  init(app: AppState, section: TabListSection?) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("createPage.init", launchTally) }
    self.app = app
    self.section = section
    super.init(frame: .zero)
    TwinToolTipLane.mark(self)  // `CreatePageButtonView`'s `.dewToolTipLane()`: its controls' tooltips keep clear of the whole row.
    wantsLayer = true
    chip.cornerRadius = 10
    chip.cornerCurve = .continuous
    for l in [chip, plus] { l.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]; layer?.addSublayer(l) }
    label.font = .systemFont(ofSize: 13)
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1
    addSubview(label)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    TwinPointer.button(self)
    hoverTip = TwinToolTip(on: self, app: app, side: .trailing) { [weak self] in
      guard let self, !self.isHiddenForFreshPage else { return [] }
      let keys = self.app.keycaps(self.inSide ? .newPageInSide : .newPage)
      return keys.isEmpty ? [] : [DewToolTip("or just use", shortcut: keys)]
    }
    observeState()
    readState()
  }

  private let observeLater = TwinObserveLater()

  /// Watches what the button shows, for its workspace now; made on the next turn: a swipe's preview and a reused cell set
  /// its workspace inside a layout (`TwinObserveLater`). `readState` reads it at once meanwhile.
  private func observeState() {
    observation?.cancel()
    observation = nil
    observeLater.start { [weak self] in
      self?.startObserving()
      self?.readState()
      self?.needsLayout = true
    }
  }

  private func startObserving() {
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.hasFreshNewPage
      _ = self.app.sidebar.isDragging
      _ = self.app.palette.accent
      _ = self.app.palette.accentAlt
      _ = self.app.preferences.lockedSectionEnabled
      _ = self.app.currentWorkspace
      _ = self.shownWorkspace?.secondaryTabs.isEmpty
      _ = self.app.sidebar.tabDrag?.hoveredTarget
      _ = self.app.sidebar.tabDrag?.draggedPosition
    }, changed: { [weak self] _ in
      self?.readState()
      self?.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Its words are the button's name (today's Button combines its label): no text element of their own.
  override func accessibilityChildren() -> [Any]? { [] }
  /// Today's button is the pill, 2 pt in from the row's top (axdump at 16011266d: `[60,417 247x36]` in a 40 pt row; the
  /// twin's was the whole row).
  override func accessibilityFrame() -> NSRect {
    guard let window else { return super.accessibilityFrame() }
    return window.convertToScreen(convert(CGRect(x: 0, y: 2, width: bounds.width, height: Metrics.tabPillHeight), to: nil))
  }
  /// VoiceOver's press: the click's New Page.
  override func accessibilityPerformPress() -> Bool {
    guard !isHiddenForFreshPage else { return false }
    app.actions.newPage(inSide: inSide)
    return true
  }

  func show(_ section: TabListSection?) {
    // Another section: what it watches is that section's (its fresh New Page).
    if section != self.section {
      self.section = section
      observeState()
    }
    readState()
    needsLayout = true
  }

  private var inSide: Bool { section == .side }
  private var hasFreshNewPage: Bool { shownWorkspace?.holdsFreshNewPage(inSide: inSide) ?? false }

  /// What layout shows, read in `readState` (never in `layout`).
  private struct Shown: Equatable {
    /// Classic sidebar on: no Locked section, the button as it was before it.
    var classicSidebar = true
    var hasSidePages = false
    /// The drag's target with no slot to show (its list has no other page): the button itself is where the page goes.
    var lit = false
    var dragging = false
    var freshPage = false
    var accent = NSColor.clear
    var accentAlt = NSColor.clear
  }
  private var shown = Shown()
  private var isHiddenForFreshPage: Bool { shown.classicSidebar && shown.freshPage }

  /// "New Page", or with a Side section "New Main Page" / "New Side Page" (`CreatePageButtonView.title`).
  static func title(for section: TabListSection?, hasSidePages: Bool) -> String {
    if section == .side { return "New Side Page" }
    return hasSidePages && section == .main ? "New Main Page" : "New Page"
  }

  private var title: String { Self.title(for: section, hasSidePages: !shown.classicSidebar && shown.hasSidePages) }

  private func readState() {
    let drag = app.sidebar.tabDrag
    let now = Shown(classicSidebar: !app.preferences.lockedSectionEnabled,
                    hasSidePages: shownWorkspace?.secondaryTabs.isEmpty == false,
                    lit: section.map { drag?.hoveredTarget == .createPage($0) && drag?.draggedPosition == nil } ?? false,
                    dragging: app.sidebar.isDragging, freshPage: hasFreshNewPage,
                    accent: app.palette.accent, accentAlt: app.palette.accentAlt)
    guard now != shown else { return }
    shown = now
    if now.dragging, hovering { hovering = false }
    needsLayout = true
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("createPage.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    let hidden = isHiddenForFreshPage
    for view in [label] { view.isHidden = hidden }
    plus.isHidden = hidden
    chip.isHidden = hidden
    let title = self.title
    setAccessibilityIdentifier(inSide ? "sidebar.newSidePage" : "sidebar.newPage")
    setAccessibilityLabel(title)
    // Hidden (`EmptyView()`): no button to accessibility either.
    setAccessibilityElement(!hidden)
    guard !hidden else { return }
    let pill = CGRect(x: 0, y: 2, width: bounds.width, height: Metrics.tabPillHeight)
    let on = hovering || shown.lit
    let iconColor: NSColor = on ? (inSide ? shown.accentAlt : shown.accent) : .secondaryLabelColor
    chip.frame = pill
    chip.backgroundColor = iconColor.opacity(on ? 0.1 : 0).cgColor(in: appearance)
    let scale = window?.backingScaleFactor ?? 2
    if let image = TwinSymbols.image("plus", pointSize: 15, weight: .medium, color: iconColor, appearance: appearance, scale: scale) {
      image.apply(to: plus)
      // On whole pixels, as SwiftUI centres it (it was a pixel high).
      plus.frame = TwinPixel.centred(image.size, on: CGPoint(x: Metrics.tabContentInset + 7.5, y: pill.midY), scale: scale)
    }
    if label.stringValue != title { label.stringValue = title }
    label.textColor = .secondaryLabelColor
    let s = label.intrinsicContentSize
    let x = Metrics.tabContentInset + 15 + 10 - 2
    label.frame = CGRect(x: x, y: pill.midY - s.height / 2, width: min(s.width, max(0, bounds.width - x)), height: s.height)
    // Quiet until hovered (or lit); with Classic sidebar on, gone during a drag.
    layer?.opacity = shown.classicSidebar && shown.dragging ? 0 : 1
    chip.opacity = 1
    // The label's own alpha (its layer may not be made yet: "New Side Page" stayed at full ink).
    plus.opacity = on ? 1 : 0.8
    label.alphaValue = on ? 1 : 0.8
  }

  private func setHover(_ on: Bool) {
    let on = on && !app.sidebar.isDragging
    guard on != hovering else { return }
    hovering = on
    let fade = CATransition()
    fade.duration = AnimationPolicy.app.enabled ? Motion.duration(0.2) : 0
    fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer?.add(fade, forKey: "twin.hover")
    needsLayout = true
  }

  override func updateTrackingAreas() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("createPage.trackingAreas", launchTally) }
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { setHover(true) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { setHover(false) }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard !isHiddenForFreshPage, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    app.actions.newPage(inSide: inSide)
  }
}
