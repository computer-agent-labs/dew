import Accessibility
import AppKit
import DewCore

/// The workspace's pinned extensions in the main page's title pill, between reload and Copy link
/// (Extensions/Views/ExtensionTitleRowViews.swift's `ExtensionPillCluster`, `ExtensionPillLayout`): `[ghost] [open, not
/// pinned] [puzzle] [pinned[1]] [pinned[0]]`, a 28 pt place each (the pill's 24 pt button centred in it) and 2 pt after
/// the last, the first pinned nearest Copy link, 30 pt tall. Three places at most: four or more pinned, the leftmost
/// pinned place is the puzzle holding the rest. The open popup hangs from its icon (or, for one in the puzzle, from the
/// puzzle). Icons coming and going fade on the change's curve (`.transition(.opacity)`); without one, at once.
@MainActor
final class TwinExtensionPillCluster: NSView {
  private let app: AppState
  private let system: ExtensionsSystem
  /// The workspace in front (`app.currentWorkspace`), set by the pill.
  var workspaceID: UUID {
    didSet {
      guard workspaceID != oldValue else { return }
      // Each icon, the puzzle and the ghost act on their own workspace (today's `ExtensionPillCluster` hands every child
      // the new one each pass): the old workspace's go at once, with no fade, and the new one's are made at their places.
      removeChildren()
      observation?.resync()
      sync()
    }
  }

  /// Every icon, the puzzle and the ghost (and any still fading out) gone at once: no frame reported, no popover left.
  private func removeChildren() {
    for view in icons.values { view.leave() }
    puzzle?.leave()
    icons = [:]
    puzzle = nil
    ghost = nil
    order = []
    for view in subviews { view.removeFromSuperview() }
  }
  /// The pinned icons and the open, unpinned one, by id (`t:` before the open one's: a pin that comes while it's open
  /// fades the open one out and the pinned one in, as today's two views do).
  private var icons: [String: TwinExtensionIconButton] = [:]
  private var puzzle: TwinExtensionPillOverflowButton?
  private var ghost: TwinExtensionGhost?
  private var order: [NSView] = []
  private var observation: TwinObservation?
  /// The icons it makes room for (`ExtensionPillLayout.places`), as last laid out.
  private(set) var places = 0

  init(app: AppState, system: ExtensionsSystem, workspaceID: UUID) {
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    super.init(frame: .zero)
    wantsLayer = true
    E2EViewFramesTwin.tag(self, "topbar.extensions")
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] motion in self?.sync(motion: motion) })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// What `sync` builds from, value-compared: a refresh that writes the same extensions back lays nothing out.
  private struct Shown: Equatable {
    var layout: ExtensionPillLayout
    var installed: [ExtensionInfo]
  }

  private func readShown() -> Shown {
    Shown(layout: system.pillLayout(in: workspaceID), installed: system.model.installed)
  }

  override var isFlipped: Bool { true }

  /// The icons as the model has them now; with `motion` (the change's animation), the ones that come and go fade in and
  /// out on it.
  private func sync(motion: Animation? = nil) {
    let model = system.model
    let layout = system.pillLayout(in: workspaceID)
    var shown: [NSView] = []
    if let id = layout.ghost, let info = model.info(id) {
      if ghost?.info.id != id {
        ghost?.removeFromSuperview()
        let view = TwinExtensionGhost(app: app, system: system, info: info, workspaceID: workspaceID)
        addSubview(view)
        ghost = view
      }
      shown.append(ghost!)
    } else if let old = ghost {
      ghost = nil
      old.removeFromSuperview()
    }
    var keep: Set<String> = []
    func button(_ info: ExtensionInfo, temporary: Bool) -> TwinExtensionIconButton {
      let key = (temporary ? "t:" : "") + info.id
      keep.insert(key)
      let view = icons[key] ?? {
        let view = TwinExtensionIconButton(app: app, system: system, workspaceID: workspaceID)
        addSubview(view)
        icons[key] = view
        Self.fadeIn(view, motion: motion)
        return view
      }()
      view.show(info, isTemporary: temporary)
      return view
    }
    if let id = layout.temporary, let info = model.info(id) { shown.append(button(info, temporary: true)) }
    if !layout.hidden.isEmpty {
      let view = puzzle ?? {
        let view = TwinExtensionPillOverflowButton(app: app, system: system, workspaceID: workspaceID)
        addSubview(view)
        puzzle = view
        Self.fadeIn(view, motion: motion)
        return view
      }()
      view.heldIDs = layout.hidden
      shown.append(view)
    } else if let old = puzzle {
      puzzle = nil
      old.leave()
      Self.fadeOut(old, motion: motion)
    }
    for info in layout.inline.reversed().compactMap(model.info) { shown.append(button(info, temporary: false)) }
    for (key, view) in icons where !keep.contains(key) {
      icons[key] = nil
      view.leave()
      Self.fadeOut(view, motion: motion)
    }
    order = shown
    places = layout.places
    invalidateIntrinsicContentSize()
    needsLayout = true
    superview?.needsLayout = true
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

  /// `.opacity` removal on `motion`: it stays where it was, taking no clicks, until it has faded; at once without one.
  private static func fadeOut(_ view: NSView, motion: Animation?) {
    guard let motion, let layer = view.layer, view.window != nil else {
      view.removeFromSuperview()
      return
    }
    TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
    DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak view] in view?.removeFromSuperview() }
  }

  /// Each place's width: a 24 pt button with 2 pt either side. An icon is a 15-17 pt picture filling its button where
  /// the pill's glyphs are 12-14 pt (reload, copy link), so on the pill's 24 pt pitch the gaps between icons came out 8
  /// pt beside reload's 10.5. 28 pt keeps the gaps about 12 pt; the button and its hover stay 24 pt, as the pill's.
  static let placeWidth: CGFloat = 28
  /// After the last place, before Copy link: its 14 pt glyph is wider than reload's, so the gap before it needs 2 pt more.
  static let trailing: CGFloat = 2

  /// The cluster's width for `places` icons (`placeWidth` each and `trailing`), nothing without one.
  static func width(places: Int) -> CGFloat { places > 0 ? CGFloat(places) * placeWidth + trailing : 0 }

  override var fittingSize: NSSize { NSSize(width: Self.width(places: order.count), height: order.isEmpty ? 0 : 30) }

  override var intrinsicContentSize: NSSize { fittingSize }

  override func layout() {
    super.layout()
    let w = TwinExtensionIconButton.width
    var x = (Self.placeWidth - w) / 2
    for view in order {
      // The puzzle fills the 30 pt row; an icon (17 pt, 6 pt above and below) is 29 pt, centred in it.
      view.frame = view === puzzle ? CGRect(x: x, y: 0, width: w, height: bounds.height)
        : CGRect(x: x, y: (bounds.height - 29) / 2, width: w, height: 29)
      x += Self.placeWidth
    }
  }
}

/// A pinned icon (`ExtensionIconButton`): 17 pt in a 24 pt button (the title pill's) in the tab-text
/// style (primary at 50 %, 60 % hovered, on primary 8 % hovered, easing 0.1 s; r6); the open popup's icon on primary 10 %
/// (r7). The page's action state: the icon the extension set and its badge. A tooltip below with the launcher's keys; a
/// right click: its name, Pin / Unpin, Manage extensions. The open popup hangs from the icon of the active window's current workspace,
/// which reports its frame in the window.
@MainActor
final class TwinExtensionIconButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  /// The title pill's buttons' width.
  static let width: CGFloat = 24
  private let app: AppState
  private let system: ExtensionsSystem
  private let workspaceID: UUID?
  private let interactive: Bool
  private(set) var info: ExtensionInfo?
  private var isTemporary = false
  /// A click on a non-interactive icon (the ghost's).
  var onTap: (() -> Void)?
  /// `.grayscale(_:)` on the icon (the ghost's 0.8), baked into its picture.
  var grayscale: CGFloat {
    get { icon.grayscale }
    set { icon.grayscale = newValue }
  }
  private let hover = TwinStillLayer()
  private let icon: TwinExtensionIcon
  private var badge: TwinExtensionBadge?
  private var hovering = false
  /// The hover as last laid out: only a change of it eases the fill, as today's `tabActionStyle`
  /// (`.animationWrapper(.easeInOut(duration: 0.1), value: hovering)`).
  private var shownHovering: Bool?
  private var pressed = false
  private var tracking: NSTrackingArea?
  private var tip: TwinToolTip?
  private var observation: TwinObservation?
  private var reported = false
  /// What it shows, read by `observation` (the port rule: `layout()` reads only this).
  private var state = State()

  /// The page's action state, whether its popup is open, and whether it reports its frame (`reportsFrame`).
  private struct State: Equatable {
    var action: ExtensionsSystem.ActionAppearance?
    var isOpen = false
    var needsApproval = false
    var reportsFrame = false
    /// Runs for this workspace's pages (today's `ExtensionIconButton.isActive`): Chrome has it on
    /// (`ExtensionInfo.isEnabled`, read live from the model, not waiting on new permissions) and Dew's scope has it on here
    /// (`ExtensionsModel.isActive`, all workspaces or this one). Its accessibility value, interactive buttons only.
    var isActive = false
  }

  init(app: AppState, system: ExtensionsSystem, workspaceID: UUID?, interactive: Bool = true) {
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    self.interactive = interactive
    icon = TwinExtensionIcon(system: system, id: "", size: 17)
    super.init(frame: .zero)
    wantsLayer = true
    hover.cornerRadius = Metrics.tabActionCornerRadius
    hover.cornerCurve = .continuous
    hover.actions = ["bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(hover)
    addSubview(icon)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    TwinPointer.button(self)
    tip = TwinToolTip(on: self, app: app, side: .below) { [weak self] in
      guard let self, let info = self.info else { return [] }
      let action = self.interactive ? self.system.actionAppearance(info.id, in: self.workspaceID, observe: false) : nil
      return [DewToolTip(Self.toolTip(name: info.name, title: action?.title), shortcut: self.app.keycaps(.favoriteExtensionsLauncher))]
    }
  }

  /// What the button shows follows the page's action state, the open popup, the approval look and which window and
  /// workspace are active; tracked once it knows its extension, laid out again only when one of them changed.
  private func observe() {
    if let observation {
      takeState()
      observation.resync()
      return
    }
    observation = TwinObservation(value: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.takeState() })
    takeState()
  }

  private func readState() -> State {
    guard let info else { return State() }
    var state = State()
    state.action = interactive ? system.actionAppearance(info.id, in: workspaceID) : nil
    state.isOpen = interactive && workspaceID.flatMap(system.openExtensionID(in:)) == info.id
    state.needsApproval = system.model.info(info.id)?.needsPermissionApproval == true
    state.reportsFrame = interactive && app.isActiveWindow && workspaceID != nil && workspaceID == system.currentWorkspaceID
    if interactive, let live = system.model.info(info.id), live.isEnabled, !live.needsPermissionApproval {
      state.isActive = system.model.isActive(info.id, in: workspaceID)
    }
    return state
  }

  private func takeState() {
    let old = state
    state = readState()
    badgeContent = Self.badgeContent(state.action?.badgeText ?? "")
    if info != nil, old.isActive != state.isActive || old.action?.badgeText != state.action?.badgeText {
      NSAccessibility.post(element: self, notification: .valueChanged)
    }
    needsLayout = true
  }

  // MARK: Accessibility (today's ExtensionIconButton)

  /// For the speed runner outside the app, which reads only ids and a few set values: whether it runs here, in two words
  /// (`.accessibilityValue(interactive ? (isActive ? "active" : "inactive") : "")`). The ghost's has none.
  override func accessibilityValue() -> Any? { interactive ? (state.isActive ? "active" : "inactive") : "" }

  /// The badge VoiceOver used to read as the value, now the button's custom content ("Badge", importance high; none
  /// without a badge). Kept from `takeState`, read by accessibility.
  private nonisolated(unsafe) var badgeContent: [AXCustomContent] = []

  private static func badgeContent(_ text: String) -> [AXCustomContent] {
    guard !text.isEmpty else { return [] }
    let content = AXCustomContent(label: "Badge", value: text)
    content.importance = .high
    return [content]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The extension's name, or the title it set for the page (setTitle) when that says more, as Chrome's tooltip does.
  static func toolTip(name: String, title: String?) -> String {
    guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != name else { return name }
    return title
  }

  func show(_ info: ExtensionInfo, isTemporary: Bool) {
    let changed = self.info?.id != info.id
    self.info = info
    self.isTemporary = isTemporary
    icon.id = info.id
    setAccessibilityLabel(info.name)
    observe()
    if changed, interactive {
      for view in subviews where view !== icon && view !== badge { view.removeFromSuperview() }
      // By the extension's id, never its name (the runner's check: how many are known, how many active).
      setAccessibilityIdentifier("extension.\(info.id)")
      E2EViewFramesTwin.tag(self, "extension.pinned.\(workspaceID?.uuidString ?? "global").\(info.id)")
    }
    needsLayout = true
  }

  /// Fading out of the cluster (`TwinExtensionPillCluster.fadeOut`): it's gone for clicks, VoiceOver, the popup's
  /// anchor and the E2E frames, and draws as it last did.
  private var leaving = false

  func leave() {
    leaving = true
    observation?.cancel()
    ancestorObservers.removeAll()
    E2EViewFramesTwin.untag(self)
    if let badge { E2EViewFramesTwin.untag(badge) }
    setAccessibilityElement(false)
    if reported, let info {
      system.reportIconFrame(info.id, frame: nil, owner: owner)
      reported = false
      lastReported = nil
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }

  private var isOpen: Bool { state.isOpen }

  /// The active window's icons only (more windows: the popup hangs from the window it opened in).
  private var reportsFrame: Bool { state.reportsFrame }

  override func layout() {
    super.layout()
    guard let info, !leaving else { return }
    // Unclipped, here, once it's in its window: the badge hangs past the button's bottom-right corner (1.5 pt past its
    // right edge in the pill's 24 pt), as today's overlay does, and a view that clips to its bounds (AppKit's default, set
    // back to true when the view is added) masks its layer to the rounded 7 pt corner below, which cut the badge's right
    // end and corner off. The open fill is the layer's own rounded background and the hover its own rounded sublayer.
    if clipsToBounds { clipsToBounds = false }
    let appearance = effectiveAppearance
    let action = state.action
    icon.image = action?.icon
    icon.frame = CGRect(x: (bounds.width - 17) / 2, y: (bounds.height - 17) / 2, width: 17, height: 17)
    // The open popup's icon: primary 10 % (r7) under the hover fill.
    layer?.cornerRadius = 7
    layer?.cornerCurve = .continuous
    layer?.backgroundColor = isOpen ? NSColor.labelColor.opacity(0.1).cgColor(in: appearance) : nil
    hover.frame = bounds
    // Only when the hover changed: a theme switch or any other layout gives the new colour at once, as does the first.
    let hoverChanged = shownHovering.map { $0 != hovering } ?? false
    shownHovering = hovering
    TwinLayerMotion.replace(hover, "backgroundColor", to: NSColor.labelColor.opacity(hovering ? 0.08 : 0).cgColor(in: appearance),
                            animation: hoverChanged ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil)
    // `tabActionStyle(.text)`: the label at primary 50 % (60 % hovered); a picture icon isn't tinted.
    icon.fallbackColor = NSColor.labelColor.opacity(hovering ? 0.6 : 0.5)
    icon.needsLayout = true
    if let action, !action.badgeText.isEmpty {
      if badge == nil {
        let view = TwinExtensionBadge()
        addSubview(view)
        badge = view
        E2EViewFramesTwin.tag(view, "extension.badge.\(workspaceID?.uuidString ?? "global").\(info.id)")
      }
      badge?.show(text: action.badgeText, background: action.badgeBackground, foreground: action.badgeTextColor)
      let s = badge!.fittingSize
      // Over the icon's corner as Chrome's: its middle on the icon's bottom edge, its right end 5 pt past the icon's,
      // longer badges growing leftward (`.overlay(alignment: .bottomTrailing)`'s guides).
      badge?.frame = CGRect(x: icon.frame.maxX + 5 - s.width, y: icon.frame.maxY - s.height / 2, width: s.width, height: s.height)
    } else {
      badge?.removeFromSuperview()
      badge = nil
    }
    report()
  }

  private var lastReported: CGRect?
  private let ancestorObservers = TwinG3ObserverBag()
  /// This icon, as the reporter (`IconFrameReporter`'s owner): going, it clears the frame only if it's still its own (the
  /// same extension's icon coming in its place, as an open one gets pinned, may have reported first).
  private let owner = UUID()

  /// `onGeometryChange(.global)`: the frame in the window's content (top left), again whenever it changes.
  private func report() {
    guard let info, !leaving else { return }
    if reportsFrame, let window, let content = window.contentView {
      let inWindow = convert(bounds, to: nil)
      let frame = CGRect(x: inWindow.minX, y: content.bounds.height - inWindow.maxY, width: inWindow.width, height: inWindow.height)
      guard frame != lastReported else { return }
      lastReported = frame
      system.reportIconFrame(info.id, frame: frame, owner: owner)
      reported = true
    } else if reported {
      system.reportIconFrame(info.id, frame: nil, owner: owner)
      reported = false
      lastReported = nil
    }
  }

  /// A move of any view it sits in (the sidebar sliding, a scroll, the window resizing) moves the icon too: it reports
  /// from its next layout, once every view has its place.
  private func watchAncestors() {
    ancestorObservers.removeAll()
    guard window != nil, !leaving else { return }
    var view = superview
    while let ancestor = view {
      for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
        ancestorObservers.add(NotificationCenter.default.addObserver(forName: name, object: ancestor, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.needsLayout = true }
        })
      }
      view = ancestor.superview
    }
  }

  /// Moved in its row at the same size (no layout of its own): it reports again.
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    needsLayout = true
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    watchAncestors()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    watchAncestors()
    if window == nil, reported, let info {
      system.reportIconFrame(info.id, frame: nil, owner: owner)
      reported = false
      lastReported = nil
    } else {
      needsLayout = true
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
  override func mouseEntered(with event: NSEvent) { hover(true) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hover(false) }

  /// The hover fill fades in `layout()`; the puzzle piece's ink (primary 50 → 60 %) crossfades on the same 0.1 s ease
  /// (a picture icon isn't tinted).
  private func hover(_ on: Bool) {
    hovering = on
    if let info, AnimationPolicy.app.enabled, icon.image == nil, system.icon(info.id) == nil, let layer = icon.layer {
      let fade = CATransition()
      fade.type = .fade
      fade.duration = Motion.duration(0.1)
      fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      layer.add(fade, forKey: "twin.tint")
    }
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { pressed = true }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    defer { pressed = false }
    guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    click()
  }
  override func accessibilityPerformPress() -> Bool { click(); return true }

  private func click() {
    guard let info, !leaving else { return }
    if interactive {
      report()
      system.togglePopup(info.id)
    } else {
      onTap?()
    }
  }

  // Pointer action: extension-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    guard interactive, let info else { return nil }
    var items: [DewMenuItem] = [.button(info.name, image: system.icon(info.id).map { TwinG3Images.resized($0, to: 16) }, enabled: false) {}]
    if isTemporary {
      items.append(.button("Pin", systemImage: "pin") { [weak self] in self?.system.model.setPinned(info.id, in: self?.workspaceID, pinned: true) })
    } else {
      items.append(.button("Unpin", systemImage: "pin.slash") { [weak self] in self?.system.model.setPinned(info.id, in: self?.workspaceID, pinned: false) })
    }
    items.append(.divider)
    items.append(.button("Manage extensions", systemImage: "puzzlepiece.extension") { [weak self] in self?.system.toggleManager() })
    return TwinMenus.menu(items)
  }
}

/// Images resized as the menus show them (`NSImage.resized(to:)` of ExtensionTitleRowViews.swift).
enum TwinG3Images {
  static func resized(_ image: NSImage, to side: CGFloat) -> NSImage {
    NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      image.draw(in: rect)
      return true
    }
  }
}

extension TwinExtensionIconButton: AXCustomContentProvider {
  nonisolated var accessibilityCustomContent: [AXCustomContent]! {
    get { badgeContent }
    set { badgeContent = newValue ?? [] }
  }
}

/// An extension's badge (`ExtensionActionBadge`, chrome.action.setBadgeText) drawn like Chrome's: at most four characters,
/// 8.5 pt semibold, monospaced digits, 2.5 pt in, at least 12 × 11 pt and at most the button's width (24 pt: wider text
/// shrinks, to 60 %, rather than covering the next icon or losing characters), r3.5, in the extension's colours (drawn
/// opaque), else a neutral one with the most contrasting text. The text is drawn here, centred by its own width and
/// line height as today's `Text` is: an `NSTextField` label set it 1.5-2 pt right of the middle (its cell's insets),
/// which showed once the badge was no longer cut off.
@MainActor
final class TwinExtensionBadge: NSView {
  private var text = ""
  private var font = NSFont.monospacedDigitSystemFont(ofSize: 8.5, weight: .semibold)
  private var background: RGBA?
  private var foreground: RGBA?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 3.5
    layer?.cornerCurve = .continuous
    layerContentsRedrawPolicy = .onSetNeedsDisplay
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The pinned button's width (`ExtensionActionBadge.maxWidth`).
  static let maxWidth: CGFloat = TwinExtensionIconButton.width
  private static let fontSize: CGFloat = 8.5

  private static func width(_ text: String, _ font: NSFont) -> CGFloat { (text as NSString).size(withAttributes: [.font: font]).width }

  func show(text: String, background: RGBA?, foreground: RGBA?) {
    let shown = String(text.prefix(4))
    if self.text != shown {
      self.text = shown
      // `.minimumScaleFactor(0.6)`: the text's room is the badge's most less its 2.5 pt either side.
      let full = NSFont.monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .semibold)
      let natural = Self.width(shown, full)
      let room = Self.maxWidth - 5
      font = natural > room ? .monospacedDigitSystemFont(ofSize: Self.fontSize * max(0.6, room / natural), weight: .semibold) : full
      needsDisplay = true
    }
    if self.background != background || self.foreground != foreground {
      self.background = background
      self.foreground = foreground
      needsLayout = true
      needsDisplay = true
    }
  }

  /// Chrome's default (`kColorExtensionIconBadgeBackgroundDefault`).
  private func fill(dark: Bool) -> RGBA {
    if let background { return RGBA(r: background.r, g: background.g, b: background.b) }
    return dark ? RGBA(r: 0x47 / 255, g: 0x47 / 255, b: 0x47 / 255) : RGBA(r: 0xE3 / 255, g: 0xE3 / 255, b: 0xE3 / 255)
  }

  static func relativeLuminance(_ c: RGBA) -> Double {
    func channel(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
  }

  /// `.frame(minWidth: 12, maxWidth: 24, minHeight: 11).fixedSize()` round the text and its 2.5 pt either side: as wide
  /// as the text at full size, capped (the text then shrinks into it).
  override var fittingSize: NSSize {
    let full = NSFont.monospacedDigitSystemFont(ofSize: Self.fontSize, weight: .semibold)
    let lineHeight = (text as NSString).size(withAttributes: [.font: font]).height
    return NSSize(width: min(Self.maxWidth, max(12, Self.width(text, full) + 5)), height: max(11, lineHeight))
  }

  private var dark: Bool { ColorMath.isDark(effectiveAppearance) }

  override func layout() {
    super.layout()
    layer?.backgroundColor = fill(dark: dark).nsColor.cgColor
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let fill = fill(dark: dark)
    let ink = foreground ?? (Self.relativeLuminance(fill) > 0.18 ? RGBA(r: 0, g: 0, b: 0) : RGBA(r: 1, g: 1, b: 1))
    // The fill under the text too (the layer's rounded clip trims it): text on an opaque fill draws as today's does.
    fill.nsColor.setFill()
    bounds.fill()
    let string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink.nsColor])
    let s = string.size()
    string.draw(at: NSPoint(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2))
  }
}

/// The title pill's puzzle (`ExtensionPillOverflowButton`), in the first pinned place once four or more are pinned:
/// `puzzlepiece.extension` at 13 pt semibold in a 24 × 30 pt tab-icon button, on primary 10 % (r7, 3 pt in above and
/// below) while its dropdown shows or the open popup is one of its own. Its dropdown (a popover under it) holds the pinned
/// ones that don't show, as Workspace Settings' tiles (a click opens one, its badge unpins it), with no title or "+".
/// Their popups hang from it: the active window's current workspace's puzzle reports its frame
/// (`ExtensionsSystem.reportPuzzleFrame`).
@MainActor
final class TwinExtensionPillOverflowButton: NSView, NSPopoverDelegate {
  private let app: AppState
  private let system: ExtensionsSystem
  private let workspaceID: UUID
  /// The pinned ones it holds, in pin order.
  var heldIDs: [String] = [] {
    didSet {
      guard heldIDs != oldValue else { return }
      list?.show(heldIDs)
      observation?.resync()
      takeState()
    }
  }
  private let button = TwinTabActionButton(symbol: "puzzlepiece.extension")
  private let chip = TwinStillLayer()
  private var popover: DewPopover?
  private var list: TwinExtensionPillOverflowList?
  private var tip: TwinToolTip?
  private var observation: TwinObservation?
  private var state = State()
  private var leaving = false
  /// This puzzle, as the reporter: going, it clears the frame only if it's still its own (another window's may have
  /// reported since).
  private let owner = UUID()
  private var lastReported: CGRect?
  private let ancestorObservers = TwinG3ObserverBag()

  /// Whether the open popup is one of its own, and whether it reports its frame (the active window's current workspace).
  private struct State: Equatable {
    var open = false
    var reports = false
  }

  init(app: AppState, system: ExtensionsSystem, workspaceID: UUID) {
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    super.init(frame: .zero)
    wantsLayer = true
    chip.cornerRadius = 7
    chip.cornerCurve = .continuous
    chip.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(chip)
    button.weight = .semibold
    button.setAccessibilityLabel("More extensions")
    button.setAccessibilityIdentifier("extension.overflow")
    button.action = { [weak self] in self?.toggle() }
    // A SwiftUI button: a Full Keyboard Access stop (Tab reaches it, Space opens its dropdown, a focus ring on it).
    button.keyboardFocusable = true
    addSubview(button)
    tip = TwinToolTip(on: button, app: app) { [DewToolTip("More extensions")] }
    E2EViewFramesTwin.tag(self, "extension.overflow.\(workspaceID.uuidString)")
    observation = TwinObservation(value: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.takeState() })
    state = readState()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func isAccessibilityElement() -> Bool { false }
  override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }

  private func readState() -> State {
    State(open: system.openExtensionID(in: workspaceID).map { heldIDs.contains($0) } ?? false,
          reports: app.isActiveWindow && workspaceID == system.currentWorkspaceID)
  }

  private func takeState() {
    let old = state
    state = readState()
    if state.reports != old.reports {
      // Its window gone to the back: its frame goes, unless another window's puzzle reported since. Back in front: its
      // puzzle is the one popups hang from now (`.onChange(of: reports)`), reported again at the next layout.
      if !state.reports, lastReported != nil { system.reportPuzzleFrame(nil, owner: owner) }
      lastReported = nil
    }
    needsLayout = true
  }

  /// Fading out of the pill: gone for clicks, VoiceOver, the popup's anchor and the E2E frames; its dropdown closes.
  func leave() {
    leaving = true
    observation?.cancel()
    ancestorObservers.removeAll()
    E2EViewFramesTwin.untag(self)
    button.setAccessibilityElement(false)
    button.keyboardFocusable = false
    popover?.close()
    system.reportPuzzleFrame(nil, owner: owner)
    lastReported = nil
  }

  override func layout() {
    super.layout()
    button.frame = bounds
    let lit = (popover?.isShown == true) || state.open
    chip.isHidden = !lit
    chip.frame = bounds.insetBy(dx: 0, dy: 3)
    chip.backgroundColor = NSColor.labelColor.opacity(0.1).cgColor(in: effectiveAppearance)
    report()
    // Its dropdown hangs from it: moved in the window (the pill folding again, the window resizing), it follows.
    if let popover, popover.isShown, window != nil {
      let inWindow = convert(bounds, to: nil)
      if inWindow != placedAt {
        placedAt = inWindow
        popover.reposition()
      }
    }
  }

  /// Where in its window the open dropdown was last placed from.
  private var placedAt: CGRect?

  /// `onGeometryChange(.global)`: the frame in the window's content (top left), again whenever it changes.
  private func report() {
    guard !leaving, state.reports, let window, let content = window.contentView else { return }
    let inWindow = convert(bounds, to: nil)
    let frame = CGRect(x: inWindow.minX, y: content.bounds.height - inWindow.maxY, width: inWindow.width, height: inWindow.height)
    guard frame != lastReported else { return }
    lastReported = frame
    system.reportPuzzleFrame(frame, owner: owner)
  }

  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    needsLayout = true
  }

  /// A move of any view it sits in (the window resizing, the pill re-centring) moves the puzzle too.
  private func watchAncestors() {
    ancestorObservers.removeAll()
    guard window != nil, !leaving else { return }
    var view = superview
    while let ancestor = view {
      for name in [NSView.frameDidChangeNotification, NSView.boundsDidChangeNotification] {
        ancestorObservers.add(NotificationCenter.default.addObserver(forName: name, object: ancestor, queue: .main) { [weak self] _ in
          MainActor.assumeIsolated { self?.needsLayout = true }
        })
      }
      view = ancestor.superview
    }
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    watchAncestors()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    watchAncestors()
    if window == nil {
      // `.onDisappear { reportPuzzleFrame(nil, owner:) }`.
      system.reportPuzzleFrame(nil, owner: owner)
      lastReported = nil
      popover?.close()
    } else {
      needsLayout = true
    }
  }

  /// `.dewPopover(isPresented: $showing, arrowEdge: .bottom)`.
  private func toggle() {
    if let popover, popover.isShown {
      popover.close()
      return
    }
    let content = TwinExtensionPillOverflowList(app: app, system: system, workspaceID: workspaceID) { [weak self] in self?.popover?.close() }
    content.show(heldIDs)
    let controller = NSViewController()
    controller.view = content
    let popover = DewPopover()
    popover.behavior = .transient
    // In the window's light or dark, not the page band's (`inWindowAppearance`), again at a theme switch.
    content.appearanceChanged = { [weak popover] in popover?.appearance = $0 }
    content.followAppearance()
    popover.contentViewController = controller
    popover.contentSize = content.fittingSize
    content.sizeChanged = { [weak popover, weak content] in
      guard let content else { return }
      content.frame.size = content.fittingSize
      popover?.contentSize = content.fittingSize
    }
    popover.delegate = self
    popover.show(relativeTo: bounds, of: self, side: .bottom)
    self.popover = popover
    list = content
    placedAt = window.map { _ in convert(bounds, to: nil) }
    // The dropdown's window takes the keyboard as it opens; with Full Keyboard Access its first tile has it, ringed, as
    // today's SwiftUI dropdown's has.
    if let first = content.firstKeyView { content.window?.makeFirstResponder(first) }
    needsLayout = true
  }

  func popoverDidClose(_ notification: Notification) {
    popover = nil
    list = nil
    placedAt = nil
    needsLayout = true
  }
}

/// The puzzle's dropdown: the pinned ones that don't show in the pill as Workspace Settings' tiles (48 × 32 pt, 8 pt
/// apart, `ExtensionSettingsTile`), 5 pt kept on the right and below for their pin badges, 12 pt in; on the popover's own
/// glass filled with the theme's background (before macOS 26, the blur behind the window).
@MainActor
final class TwinExtensionPillOverflowList: NSView {
  private let app: AppState
  private let system: ExtensionsSystem
  private let workspaceID: UUID
  private let close: () -> Void
  private var tiles: [String: TwinExtensionSettingsTile] = [:]
  private var ordered: [TwinExtensionSettingsTile] = []
  private var oldSurface: TwinG3GlassPanelSurface?
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?
  /// Its size changed (a tile came or went): the popover follows.
  var sizeChanged: (() -> Void)?

  init(app: AppState, system: ExtensionsSystem, workspaceID: UUID, close: @escaping () -> Void) {
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    self.close = close
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    if !LiquidGlass.isAvailable {
      let surface = TwinG3GlassPanelSurface(app: app)
      addSubview(surface)
      oldSurface = surface
    }
    E2EViewFramesTwin.tag(self, "extension.overflow.list")
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.followAppearance()
      self?.needsLayout = true
    }
  }

  /// The popover's appearance, given to it as the theme switches (`followAppearance`).
  var appearanceChanged: ((NSAppearance?) -> Void)?

  /// The window's light or dark (`inWindowAppearance`; the high-contrast one with Increase contrast), on the list and its
  /// popover.
  func followAppearance() {
    let dark = app.palette.resolvedColorScheme == .dark
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let look = NSAppearance(named: contrast ? (dark ? .accessibilityHighContrastDarkAqua : .accessibilityHighContrastAqua)
                            : (dark ? .darkAqua : .aqua))
    guard appearance?.name != look?.name else { return }
    appearance = look
    appearanceChanged?(look)
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The tiles for `ids`, in their order.
  func show(_ ids: [String]) {
    let infos = ids.compactMap(system.model.info)
    var keep: Set<String> = []
    ordered = infos.map { info in
      keep.insert(info.id)
      let tile = tiles[info.id] ?? {
        let tile = TwinExtensionSettingsTile(app: app, system: system, workspaceID: workspaceID)
        tile.onOpen = { [weak self] in self?.close() }
        addSubview(tile)
        tiles[info.id] = tile
        return tile
      }()
      tile.show(info)
      return tile
    }
    for (id, tile) in tiles where !keep.contains(id) {
      tile.removeFromSuperview()
      tiles[id] = nil
    }
    let size = fittingSize
    if frame.size != size {
      frame.size = size
      sizeChanged?()
    }
    needsLayout = true
  }

  /// The first tile, when it takes the keyboard (Full Keyboard Access on).
  var firstKeyView: NSView? { ordered.first.flatMap { $0.acceptsFirstResponder ? $0 : nil } }

  override var fittingSize: NSSize {
    let n = CGFloat(ordered.count)
    let tile = TwinPinnedExtensionsSection.tile
    return NSSize(width: 12 + n * tile.width + max(0, n - 1) * 8 + 5 + 12, height: 12 + tile.height + 5 + 12)
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    // `popoverFill(theme.background)`: the popover's own colour, over the arrow too; none before macOS 26.
    DewPopoverFill.paint(.frostFrom26(opaqueBefore26: false), DewPopoverFill.Colors(colors), under: self,
                         appearance: effectiveAppearance)
    oldSurface?.frame = bounds
    oldSurface?.needsLayout = true
    let tile = TwinPinnedExtensionsSection.tile
    for (index, view) in ordered.enumerated() {
      view.frame = CGRect(x: 12 + CGFloat(index) * (tile.width + 8), y: 12, width: tile.width + 5, height: tile.height + 5)
    }
  }
}

/// The greyed icon of a just-installed extension (`NewExtensionGhost`, 80 % grey at 50 %) anchoring "New extension!"
/// under the title pill, once the top bar is on screen (0.4 s after; a floating one is held shown for it,
/// `ExtensionsSystem.holdTopBarForPrompt`, until it's answered or gone). Not while Dew is behind another app: it would take
/// the person's keyboard there (`PanelKeyboard`); it waits, and greets them when they come back to Dew. A click pins it
/// and opens its popup.
@MainActor
final class TwinExtensionGhost: NSView, NSPopoverDelegate {
  let info: ExtensionInfo
  private let app: AppState
  private let system: ExtensionsSystem
  private let workspaceID: UUID
  private let button: TwinExtensionIconButton
  /// Whether the top bar is on screen (`currentShowTopBar`, an observable read: the popover hides while it's away and comes
  /// back with it).
  private var topBarShown: Bool { app.layout.currentShowTopBar }
  private var popover: DewPopover?
  private var timer: DispatchWorkItem?
  /// `presented`: the popover is wanted (shown while the sidebar is on screen).
  private var presented = false
  private var sidebarWatch: TwinObservation?

  init(app: AppState, system: ExtensionsSystem, info: ExtensionInfo, workspaceID: UUID) {
    self.info = info
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    button = TwinExtensionIconButton(app: app, system: system, workspaceID: workspaceID, interactive: false)
    super.init(frame: .zero)
    wantsLayer = true
    button.show(info, isTemporary: false)
    button.onTap = { [weak self] in self?.pinAndOpen() }
    addSubview(button)
    // `.grayscale(0.8).opacity(0.5)`: the grey baked into its icon (the port rule: no Core Image filter at rest); the rest of
    // the ghost is grey already (its hover fill is primary at 8 %, it has no badge).
    button.grayscale = 0.8
    alphaValue = 0.5
    E2EViewFramesTwin.tag(self, "extension.newGhost.\(workspaceID.uuidString).\(info.id)")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    button.frame = bounds
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    timer?.cancel()
    // Gone from the window (another workspace, the row rebuilt): the popover goes, the "new" state stays; back, it shows
    // again if it was wanted. Pinned or gone some other way (Workspace Settings' badge, an uninstall): the top bar is free
    // to hide again (`.onDisappear { releaseTopBar() }`).
    guard window != nil else {
      closeQuietly()
      releaseTopBar()
      return
    }
    watchSidebar()
    sidebarChanged()
  }

  /// `.task(id: [topBarShown, front.isFront])`: the top bar's check and whether Dew is in front (`PanelKeyboard.FrontApp`).
  private func watchSidebar() {
    sidebarWatch = TwinObservation(value: { [weak self] in [self?.topBarShown ?? false, PanelKeyboard.FrontApp.shared.isFront] },
                                   changed: { [weak self] _ in self?.sidebarChanged() })
  }

  /// `.popover(isPresented: presented && topBarShown)` and `.task(id: [topBarShown, front.isFront])`.
  private func sidebarChanged() {
    guard window != nil else { return }
    if topBarShown {
      if presented, popover == nil { present() } else if !presented { schedule() }
    } else {
      closeQuietly()
    }
  }

  /// `.task(id: [topBarShown, front.isFront])`: wanted 0.4 s after the top bar is on screen with Dew in front.
  private func schedule() {
    timer?.cancel()
    guard topBarShown, PanelKeyboard.FrontApp.shared.isFront, !presented else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self, self.window != nil, self.popover == nil, self.topBarShown, PanelKeyboard.FrontApp.shared.isFront else { return }
      self.presented = true
      self.present()
    }
    timer = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
  }

  private func present() {
    let content = TwinNewExtensionPopover(app: app, system: system, info: info, workspaceID: workspaceID) { [weak self] in self?.close() }
    let controller = NSViewController()
    controller.view = content
    let popover = DewPopover()
    // the new-extension ghost holds other controls: its click closes it and goes on (today's anchorClickPassesThrough).
    popover.anchorClickOnlyCloses = false
    popover.behavior = .transient
    popover.contentViewController = controller
    popover.contentSize = content.fittingSize
    popover.delegate = self
    // `arrowEdge: .bottom`: under the title pill.
    popover.show(relativeTo: bounds, of: self, side: .bottom)
    self.popover = popover
  }

  /// The person's close (Pin, a click on the ghost): `presented` goes false.
  private func close() {
    presented = false
    popover?.close()
  }

  /// Closed by the ghost itself (the sidebar went, the ghost left), not by the person: detached first, so its fade-out's
  /// close reaches no one.
  private func closeQuietly() {
    guard let popover else { return }
    popover.delegate = nil
    self.popover = nil
    popover.close()
  }

  func popoverDidClose(_ notification: Notification) {
    popover = nil
    // A transient close is the person's too. `.onChange(of: presented) { if !shown { dismissNewExtension(); releaseTopBar() } }`.
    presented = false
    system.model.dismissNewExtension()
    releaseTopBar()
  }

  /// Lets go of this window's top bar only (another window's prompt may hold its own).
  private func releaseTopBar() {
    if app.layout.showingExtensionPrompt { withAppAnimation(.fastSnap) { app.layout.showingExtensionPrompt = false } }
  }

  private func pinAndOpen() {
    close()
    system.model.setPinned(info.id, in: workspaceID, pinned: true)
    system.model.dismissNewExtension()
    system.togglePopup(info.id)
  }
}

/// "New extension!" (`NewExtensionPopover`): its title (14 pt bold) and the name (caption 2, secondary, one line) 2 pt
/// apart, the icon (28 pt) on the right; 10 pt down, "📌 Pin to top bar" (main-alt). 220 pt, 15 × 17 pt in, on the
/// popover's own glass filled with the theme's background.
@MainActor
final class TwinNewExtensionPopover: NSView {
  private let app: AppState
  private let title = twinG3Label("New extension!", font: .boldSystemFont(ofSize: 14), lines: 1)
  private let name = twinG3Label("", font: .systemFont(ofSize: 10), color: .secondaryLabelColor, lines: 1)
  private let icon: TwinExtensionIcon
  private let pin: TwinExtensionNavButton
  private var oldSurface: TwinG3GlassPanelSurface?
  private var tip: TwinToolTip?
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var colors: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, system: ExtensionsSystem, info: ExtensionInfo, workspaceID: UUID, dismiss: @escaping () -> Void) {
    self.app = app
    colors = TwinPaletteColors(app.palette)
    icon = TwinExtensionIcon(system: system, id: info.id, size: 28)
    pin = TwinExtensionNavButton(app: app, title: "Pin to top bar", icon: "pin.fill", style: .mainAlt)
    super.init(frame: CGRect(x: 0, y: 0, width: 220, height: 100))
    wantsLayer = true
    // Before macOS 26: a blur behind the window under the popover's content (`GlassPanelSurface(.behindWindow)`).
    if !LiquidGlass.isAvailable {
      let surface = TwinG3GlassPanelSurface(app: app)
      addSubview(surface)
      oldSurface = surface
    }
    name.stringValue = info.name
    // `.dewToolTipReveal(name)`: the whole name when it's cut off.
    tip = TwinToolTip(on: name, app: app) { [weak name] in
      guard let name, name.intrinsicContentSize.width > name.frame.width + 0.5 else { return [] }
      return [DewToolTip(info.name)]
    }
    pin.action = { [weak system] in
      system?.model.setPinned(info.id, in: workspaceID, pinned: true)
      system?.model.dismissNewExtension()
      dismiss()
    }
    for view in [title, name, icon, pin] as [NSView] { addSubview(view) }
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var topHeight: CGFloat {
    max(28, ceil(title.intrinsicContentSize.height) + 2 + ceil(name.intrinsicContentSize.height))
  }

  override var fittingSize: NSSize { NSSize(width: 220, height: 17 + topHeight + 10 + pin.fittingSize.height + 17) }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    // `popoverFill(theme.background)`: the theme's background at the frame's glass fill on the popover's frame view (the
    // bubble's clip), so it covers the arrow too, as Workspace Settings' does; on this view alone the arrow was left
    // empty (an outline only).
    DewPopoverFill.paint(.frostFrom26(opaqueBefore26: false), DewPopoverFill.Colors(colors), under: self,
                         appearance: effectiveAppearance)
    oldSurface?.frame = bounds
    oldSurface?.needsLayout = true
    let inner = bounds.insetBy(dx: 15, dy: 17)
    icon.frame = CGRect(x: inner.maxX - 28, y: inner.minY, width: 28, height: 28)
    let t = title.intrinsicContentSize
    title.frame = CGRect(x: inner.minX - 2, y: inner.minY, width: min(t.width, inner.width - 36 + 4), height: ceil(t.height))
    let n = name.intrinsicContentSize
    name.frame = CGRect(x: inner.minX - 2, y: title.frame.maxY + 2, width: min(n.width, inner.width - 36 + 4), height: ceil(n.height))
    let p = pin.fittingSize.height
    pin.frame = CGRect(x: inner.minX, y: inner.minY + topHeight + 10, width: inner.width, height: p)
  }
}

/// `ExtensionNavButton`: its symbol and title 4 pt apart (13 pt semibold; 12 pt bloated), full width,
/// 8 pt in (10 bloated), r7; main / main-alt / a colour: the background on it, a step lighter hovered; cancel: secondary on
/// the background two steps up; hollow: a 1.5 pt edge in the colour.
@MainActor
final class TwinExtensionNavButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  enum Style { case main, mainAlt, cancel, plainFilled(NSColor), hollow(NSColor) }
  var action: (() -> Void)?
  private let app: AppState
  private let style: Style
  private let bloated: Bool
  /// A `TwinLabel`: its natural width holds the cell's 2 pt either side (a plain label's is the bare text's on macOS 26,
  /// which cut "Pin to left panel" to "Pin to left pa…").
  private let label = TwinLabel(labelWithString: "")
  private let glyph = TwinStillLayer()
  private let icon: String?
  private let edge = TwinStillShapeLayer()
  private var hovered = false
  private var tracking: NSTrackingArea?
  /// The theme's colours (the port rule: read by `paletteObservation`, not in `layout()`).
  private var palette: TwinPaletteColors
  private var paletteObservation: TwinObservation?

  init(app: AppState, title: String, icon: String?, style: Style, bloated: Bool = false) {
    self.app = app
    palette = TwinPaletteColors(app.palette)
    self.style = style
    self.bloated = bloated
    self.icon = icon
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 7
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    label.stringValue = title
    label.font = .systemFont(ofSize: bloated ? 12 : 13, weight: .semibold)
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    edge.fillColor = nil
    edge.lineWidth = 1.5
    layer?.addSublayer(edge)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    TwinPointer.button(self)
    paletteObservation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.palette = colors
      self?.needsLayout = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var pad: CGFloat { bloated ? 10 : 8 }

  /// The symbol's size at the title's point size and weight (its colour doesn't change it).
  private var glyphSize: CGSize {
    guard let icon, let g = TwinSymbols.image(icon, pointSize: bloated ? 12 : 13, weight: .semibold, color: .labelColor,
                                              appearance: effectiveAppearance, scale: window?.backingScaleFactor ?? 2) else { return .zero }
    return g.size
  }

  /// The HStack's height is its taller part's: `pin.fill` at 13 pt stands taller than the title's line (34 pt today, not 32).
  override var fittingSize: NSSize {
    let g = glyphSize
    let content = CGSize(width: label.intrinsicContentSize.width + (g.width > 0 ? g.width + 4 : 0),
                         height: max(ceil(label.intrinsicContentSize.height), ceil(g.height)))
    return NSSize(width: content.width + pad * 2, height: content.height + pad * 2)
  }

  private var colors: (background: NSColor, foreground: NSColor) {
    switch style {
    case .main: return (palette.accent.highlighted(hovered ? .low : nil), palette.background)
    case .mainAlt: return (palette.accentAlt.highlighted(hovered ? .low : nil), palette.background)
    case .cancel: return (palette.background.highlighted(.low).highlighted(hovered ? .low : nil), .secondaryLabelColor)
    case .plainFilled(let color): return (color.highlighted(hovered ? .low : nil), palette.background)
    case .hollow(let color): return (.clear, color)
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let c = colors
    layer?.backgroundColor = c.background.cgColor(in: appearance)
    label.textColor = c.foreground
    if case .hollow(let color) = style {
      edge.isHidden = false
      edge.frame = bounds
      edge.path = TwinShapes.continuous(bounds.insetBy(dx: 0.75, dy: 0.75), radius: 6.25)
      edge.strokeColor = color.cgColor(in: appearance)
    } else {
      edge.isHidden = true
    }
    let l = label.intrinsicContentSize
    var gw: CGFloat = 0
    if let icon, let g = TwinSymbols.image(icon, pointSize: bloated ? 12 : 13, weight: .semibold, color: c.foreground, appearance: appearance,
                                           scale: window?.backingScaleFactor ?? 2) {
      g.apply(to: glyph)
      gw = g.size.width + 4
      let x = ((bounds.width - gw - (l.width - 4)) / 2).rounded()
      glyph.frame = CGRect(x: x, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
    }
    let start = gw > 0 ? glyph.frame.maxX + 4 : ((bounds.width - (l.width - 4)) / 2).rounded()
    label.frame = CGRect(x: start - 2, y: (bounds.height - l.height) / 2, width: min(l.width, bounds.width - pad * 2 - gw + 4), height: l.height)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // `.cmdHover`: the hover look while the pointer is on it.
  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovered = false; needsLayout = true }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
  override func accessibilityPerformPress() -> Bool { action?(); return true }
}

// MARK: - Workspace settings

/// The workspace settings popover's "Extensions" section (`PinnedExtensionsSettingsSection`): its title (headline, medium),
/// a line when none are on, then the workspace's extensions as 48 × 32 tiles (8 pt apart, rows 10 pt apart; 5 pt kept on
/// the right and below for the pin badges), "+" last; past three rows it scrolls, three rows high. A click on a tile opens
/// the extension (the settings close first: its popup hangs from the top bar); its badge pins or unpins it.
@MainActor
final class TwinPinnedExtensionsSection: NSView {
  static let tile = CGSize(width: 48, height: 32)
  static let perRow = 5
  static let scrollHeight = 3 * tile.height + 2 * 10 + 5
  private let app: AppState
  private let system: ExtensionsSystem
  private let workspaceID: UUID
  private let title = twinG3Label("Extensions", font: .systemFont(ofSize: 13, weight: .medium), lines: 1)
  private let empty = twinG3Label("", color: .secondaryLabelColor)
  private let scroll = NSScrollView()
  private let grid = TwinExtensionSuggestionsFlipped()
  private var tiles: [String: TwinExtensionSettingsTile] = [:]
  private var ordered: [NSView] = []
  private let add: TwinAddExtensionTile
  private var observation: TwinObservation?

  init(app: AppState, system: ExtensionsSystem, workspaceID: UUID) {
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    add = TwinAddExtensionTile(app: app, system: system, workspaceID: workspaceID)
    super.init(frame: .zero)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = grid
    addSubview(title)
    addSubview(empty)
    addSubview(scroll)
    grid.addSubview(add)
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in self?.sync() })
    sync()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// What `sync` builds from, value-compared (the tiles show `ExtensionInfo`s: a renamed one rebuilds).
  private struct Shown: Equatable {
    var active: [ExtensionInfo]
    var noneInstalled: Bool
    var listed: Bool
    var pinned: [String]
  }

  private func readShown() -> Shown {
    Shown(active: system.model.activeExtensions(in: workspaceID), noneInstalled: system.model.installed.isEmpty,
          listed: system.model.isInstalledListCurrent,
          pinned: system.model.pinnedExtensions(in: workspaceID).map(\.id))
  }

  override var isFlipped: Bool { true }

  private func sync() {
    let active = system.model.activeExtensions(in: workspaceID).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    // Only once the engine has listed them (today's `isInstalledListCurrent`): before its first listing after launch the
    // list is empty, and "No extensions are on…" showed until it came, then went, the popover shrinking 24 pt.
    empty.isHidden = !active.isEmpty || !system.model.isInstalledListCurrent
    empty.stringValue = system.model.installed.isEmpty ? "You have no extensions installed." : "No extensions are on in this workspace."
    var keep: Set<String> = []
    ordered = active.map { info in
      keep.insert(info.id)
      let tile = tiles[info.id] ?? {
        let tile = TwinExtensionSettingsTile(app: app, system: system, workspaceID: workspaceID)
        grid.addSubview(tile)
        tiles[info.id] = tile
        return tile
      }()
      tile.show(info)
      return tile
    } + [add]
    for (id, tile) in tiles where !keep.contains(id) {
      tile.removeFromSuperview()
      tiles[id] = nil
    }
    needsLayout = true
    superview?.needsLayout = true
  }

  private func gridHeight(width: CGFloat) -> CGFloat {
    let columns = max(1, Int((width - 5 + 8) / (Self.tile.width + 8)))
    let rows = (ordered.count + columns - 1) / columns
    return CGFloat(rows) * Self.tile.height + CGFloat(max(0, rows - 1)) * 10 + 5
  }

  /// The section's height at a width.
  func height(width: CGFloat) -> CGFloat {
    var h = ceil(title.intrinsicContentSize.height) + 8
    if !empty.isHidden {
      empty.preferredMaxLayoutWidth = width
      h += ceil(empty.intrinsicContentSize.height) + 8
    }
    h += ordered.count > Self.perRow * 3 ? Self.scrollHeight : gridHeight(width: width)
    return h
  }

  override func layout() {
    super.layout()
    let t = title.intrinsicContentSize
    title.frame = CGRect(x: -2, y: 0, width: t.width, height: ceil(t.height))
    var y = ceil(t.height) + 8
    if !empty.isHidden {
      empty.preferredMaxLayoutWidth = bounds.width
      let h = ceil(empty.intrinsicContentSize.height)
      empty.frame = CGRect(x: -2, y: y, width: bounds.width + 4, height: h)
      y += h + 8
    }
    let full = gridHeight(width: bounds.width)
    let shown = ordered.count > Self.perRow * 3 ? Self.scrollHeight : full
    scroll.frame = CGRect(x: 0, y: y, width: bounds.width, height: shown)
    grid.frame = CGRect(x: 0, y: 0, width: bounds.width, height: full)
    // `LazyVGrid(.adaptive(minimum: 48), spacing: 8)` in the width less the badges' 5 pt: columns at equal widths, each tile
    // at its leading edge.
    let usable = bounds.width - 5
    let columns = max(1, Int((usable + 8) / (Self.tile.width + 8)))
    let columnWidth = (usable - CGFloat(columns - 1) * 8) / CGFloat(columns)
    for (index, view) in ordered.enumerated() {
      let column = index % columns, row = index / columns
      view.frame = CGRect(x: CGFloat(column) * (columnWidth + 8), y: CGFloat(row) * (Self.tile.height + 10),
                          width: Self.tile.width + 5, height: Self.tile.height + 5)
    }
  }
}

/// A flipped plain view (a scroll view's document; the extension popover's glass host).
final class TwinExtensionSuggestionsFlipped: NSView {
  override var isFlipped: Bool { true }
}

/// One extension of the workspace (`ExtensionSettingsTile`): its icon (18 pt) on a 48 × 32 tile of primary at 6 % (10 %
/// hovered, easing 0.1 s; r8); its pin badge (15 pt circle, 5 pt past the bottom right corner: the accent with the pin in the
/// background colour when pinned, else the background with a primary 18 % edge and the pin at 55 %).
@MainActor
final class TwinExtensionSettingsTile: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let app: AppState
  private let system: ExtensionsSystem
  private let workspaceID: UUID
  private let plate = TwinStillLayer()
  private let icon: TwinExtensionIcon
  private let pin = PinBadge()
  private var info: ExtensionInfo?
  /// Closes what the tile is in before the extension opens (the pill's puzzle dropdown); nil: Workspace Settings.
  var onOpen: (() -> Void)?
  private var hovered = false
  /// The hover as last laid out: only a change of it eases the plate, as today's `value: hovered`.
  private var shownHovered: Bool?
  private var tracking: NSTrackingArea?
  private var tip: TwinToolTip?
  /// Whether it's pinned here and the theme's colours, read by `observation` (the port rule: not in `layout()`).
  private var look = Look()
  private var observation: TwinObservation?

  private struct Look: Equatable {
    var pinned = false
    var colors = TwinPaletteColors()
  }

  init(app: AppState, system: ExtensionsSystem, workspaceID: UUID) {
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    icon = TwinExtensionIcon(system: system, id: "", size: 18)
    super.init(frame: .zero)
    wantsLayer = true
    plate.cornerRadius = 8
    plate.cornerCurve = .continuous
    plate.actions = ["bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(plate)
    addSubview(icon)
    addSubview(pin)
    pin.tap = { [weak self] in
      guard let self, let info = self.info else { return }
      self.system.model.setPinned(info.id, in: workspaceID, pinned: !self.system.model.isPinned(info.id, in: workspaceID))
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityHelp("Opens the extension")
    tip = TwinToolTip(on: self, app: app) { [weak self] in self?.info.map { [DewToolTip($0.name)] } ?? [] }
    observation = TwinObservation(value: { [weak self] in self?.readLook() }, changed: { [weak self] _ in self?.takeLook() })
    look = readLook()
  }

  private func readLook() -> Look {
    Look(pinned: info.map { system.model.isPinned($0.id, in: workspaceID) } ?? false, colors: TwinPaletteColors(app.palette))
  }

  private func takeLook() {
    look = readLook()
    needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func show(_ info: ExtensionInfo) {
    let first = self.info == nil
    self.info = info
    icon.id = info.id
    setAccessibilityLabel(info.name)
    if first {
      E2EViewFramesTwin.tag(self, "workspaceSettings.extension.\(info.id)")
      E2EViewFramesTwin.tag(pin, "workspaceSettings.extensionPin.\(info.id)")
    }
    look = readLook()
    observation?.resync()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let info else { return }
    let appearance = effectiveAppearance
    let tile = CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile)
    plate.frame = tile
    // Only when the hover changed: a theme switch or any other layout gives the new colour at once, as does the first.
    let hoverChanged = shownHovered.map { $0 != hovered } ?? false
    shownHovered = hovered
    TwinLayerMotion.replace(plate, "backgroundColor", to: NSColor.labelColor.opacity(hovered ? 0.1 : 0.06).cgColor(in: appearance),
                            animation: hoverChanged ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil)
    icon.frame = CGRect(x: (tile.width - 18) / 2, y: (tile.height - 18) / 2, width: 18, height: 18)
    pin.show(pinned: look.pinned, accent: look.colors.accent, background: look.colors.background, name: info.name)
    pin.frame = CGRect(x: tile.maxX - 15 + 5, y: tile.maxY - 15 + 5, width: 15, height: 15)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    if pin.frame.contains(local) { return pin }
    return CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile).contains(local) ? self : nil
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile),
                              options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovered = false; needsLayout = true }
  /// `.dewPointerStyle(.link)`.
  override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile).contains(convert(event.locationInWindow, from: nil)) { open() }
  }
  override func accessibilityPerformPress() -> Bool { open(); return true }

  // A SwiftUI button: with Full Keyboard Access a Tab stop (then its pin badge), AppKit's focus ring round the tile's
  // r8 plate; Space or Return opens it.
  override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled && info != nil }
  // Not under Workspace Settings' icon picker, which fades the section to 0 over it.
  override var canBecomeKeyView: Bool { acceptsFirstResponder && TwinAccessibility.isDrawn(self) }
  override var focusRingMaskBounds: NSRect { CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile) }
  override func drawFocusRingMask() {
    NSBezierPath(roundedRect: CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile), xRadius: 8, yRadius: 8).fill()
  }
  override func keyDown(with event: NSEvent) {
    guard TwinExtensionSettingsTile.isPress(event) else { return super.keyDown(with: event) }
    open()
  }

  /// Space or Return with no ⌘, ⌥ or ⌃: a focused button's press.
  static func isPress(_ event: NSEvent) -> Bool {
    event.modifierFlags.intersection([.command, .option, .control]).isEmpty && [" ", "\r"].contains(event.charactersIgnoringModifiers ?? "")
  }

  /// The settings close first: the extension's popup hangs from the top bar, under them.
  private func open() {
    guard let info else { return }
    if let onOpen { onOpen() } else { app.library.workspace(withID: workspaceID)?.liveState.editingAttribute = nil }
    let id = info.id
    Task { @MainActor [weak system] in system?.togglePopup(id) }
  }

  final class PinBadge: NSView {
    /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var tap: (() -> Void)?
    private let circle = TwinStillShapeLayer()
    private let glyph = TwinStillLayer()
    private var tracking: NSTrackingArea?

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      circle.lineWidth = 1
      for layer in [circle, glyph] as [CALayer] { layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "path": NSNull()] }
      layer?.addSublayer(circle)
      layer?.addSublayer(glyph)
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(pinned: Bool, accent: NSColor, background: NSColor, name: String) {
      let appearance = effectiveAppearance
      circle.frame = CGRect(x: 0, y: 0, width: 15, height: 15)
      circle.path = CGPath(ellipseIn: CGRect(x: 0.5, y: 0.5, width: 14, height: 14), transform: nil)
      circle.fillColor = (pinned ? accent : background).cgColor(in: appearance)
      circle.strokeColor = pinned ? nil : NSColor.labelColor.opacity(0.18).cgColor(in: appearance)
      if let g = TwinSymbols.image(pinned ? "pin.fill" : "pin", pointSize: 7.5, weight: .bold,
                                   color: pinned ? background : NSColor.labelColor.opacity(0.55), appearance: appearance,
                                   scale: window?.backingScaleFactor ?? 2) {
        g.apply(to: glyph)
        glyph.frame = CGRect(x: (15 - g.size.width) / 2, y: (15 - g.size.height) / 2, width: g.size.width, height: g.size.height)
      }
      setAccessibilityLabel(pinned ? "Unpin \(name)" : "Pin \(name)")
      setAccessibilitySelected(pinned)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the pointer's look
      let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { tap?() }
    }
    override func accessibilityPerformPress() -> Bool { tap?(); return true }

    // Its own SwiftUI button: a Full Keyboard Access stop after its tile, ringed round its circle; Space or Return pins or
    // unpins.
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled && tap != nil }
    override var canBecomeKeyView: Bool { acceptsFirstResponder && TwinAccessibility.isDrawn(self) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }
    override func keyDown(with event: NSEvent) {
      guard TwinExtensionSettingsTile.isPress(event) else { return super.keyDown(with: event) }
      tap?()
    }
  }
}

/// "+" (`AddExtensionTile`): 14 pt medium at primary 75 % on the tile's plate; its menu: another installed extension added to
/// this workspace, "Find extensions" (the Chrome Web Store), "Manage extensions".
@MainActor
final class TwinAddExtensionTile: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let app: AppState
  private let system: ExtensionsSystem
  private let workspaceID: UUID
  private let plate = TwinStillLayer()
  private let glyph = TwinStillLayer()
  private var hovered = false
  /// The hover as last laid out: only a change of it eases the plate, as today's `value: hovered`.
  private var shownHovered: Bool?
  private var tracking: NSTrackingArea?

  init(app: AppState, system: ExtensionsSystem, workspaceID: UUID) {
    self.app = app
    self.system = system
    self.workspaceID = workspaceID
    super.init(frame: .zero)
    wantsLayer = true
    plate.cornerRadius = 8
    plate.cornerCurve = .continuous
    plate.actions = ["bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(plate)
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Add extensions")
    opensMenu { [weak self] in self?.items ?? [] }
    E2EViewFramesTwin.tag(self, "workspaceSettings.addExtension")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let tile = CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile)
    plate.frame = tile
    // Only when the hover changed: a theme switch or any other layout gives the new colour at once, as does the first.
    let hoverChanged = shownHovered.map { $0 != hovered } ?? false
    shownHovered = hovered
    TwinLayerMotion.replace(plate, "backgroundColor", to: NSColor.labelColor.opacity(hovered ? 0.1 : 0.06).cgColor(in: appearance),
                            animation: hoverChanged ? AnimationPolicy.app(.easeInOut(duration: 0.1)) : nil)
    if let g = TwinSymbols.image("plus", pointSize: 14, weight: .medium, color: NSColor.labelColor.opacity(0.75), appearance: appearance,
                                 scale: window?.backingScaleFactor ?? 2) {
      g.apply(to: glyph)
      glyph.frame = CGRect(x: (tile.width - g.size.width) / 2, y: (tile.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile).contains(convert(point, from: superview)) ? self : nil
  }

  private var items: [DewMenuItem] {
    var items: [DewMenuItem] = []
    let others = system.model.disabled(in: workspaceID)
    let workspaceID = workspaceID
    if !others.isEmpty {
      items.append(.section("Add to this workspace", others.map { info in
        .button(info.name, image: system.icon(info.id).map { TwinG3Images.resized($0, to: 17) }) { [weak system] in
          guard let system else { return }
          system.model.enableInWorkspace(info.id, workspace: workspaceID)
          // Chrome's on/off follows, as from the manager (for the workspace in front; these settings may be another's):
          // added to the workspace in front, it runs in its pages now, not after the next workspace switch.
          Task { await system.model.syncChromeEnabledState(for: system.currentWorkspaceID) }
        }
      }))
      items.append(.divider)
    }
    items.append(.button("Find extensions", systemImage: "magnifyingglass") { [weak app] in
      app?.library.workspace(withID: workspaceID)?.liveState.editingAttribute = nil
      app?.createTab(url: URL(string: "https://chromewebstore.google.com")!, options: TabOpenOptions(workspaceID: workspaceID))
    })
    items.append(.button("Manage extensions", systemImage: "puzzlepiece.extension") { [weak app, weak system] in
      app?.library.workspace(withID: workspaceID)?.liveState.editingAttribute = nil
      system?.toggleManager()
    })
    return items
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: CGRect(origin: .zero, size: TwinPinnedExtensionsSection.tile),
                              options: [.mouseEnteredAndExited, .activeAlways, .cursorUpdate], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovered = false; needsLayout = true }
  override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
  /// `.opensMenu(items)`: the menu opens on the press, under the tile.
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    TwinMenus.menu(items).popUp(positioning: nil, at: CGPoint(x: 0, y: TwinPinnedExtensionsSection.tile.height + 2), in: self)
  }
  override func accessibilityPerformPress() -> Bool {
    TwinMenus.menu(items).popUp(positioning: nil, at: CGPoint(x: 0, y: TwinPinnedExtensionsSection.tile.height + 2), in: self)
    return true
  }
}

/// Notification observers removed when the bag goes (with the view that holds it).
final class TwinG3ObserverBag {
  private var tokens: [NSObjectProtocol] = []

  func add(_ token: NSObjectProtocol) { tokens.append(token) }

  func removeAll() {
    for token in tokens { NotificationCenter.default.removeObserver(token) }
    tokens = []
  }

  deinit { removeAll() }
}
