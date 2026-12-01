import AppKit
import DewCore

// The Locked section's rows in the list (shown with Classic sidebar off): its Tidy and Clear line
// (Rows/WorkspaceActionsRow.swift's `WorkspaceActionsRow`, `LockLineMark`, `LockDropHint`) and "Drop here to lock"
// (Rows/TabListRowsViews.swift's `LockDropAreaView`), in AppKit. The Side section has no line: nothing is pinned there.

/// The colour changes of a line's drag states: an ease-in-out over 0.12 s as `targeted` changes.
@MainActor
private func lockMotion() -> Animation? { AnimationPolicy.app(.easeInOut(duration: 0.12)) }

/// A crossfade of drawn content over the same curve (the ink of a glyph or a label, which Core Animation can't interpolate
/// as a colour).
@MainActor
private func lockFade(_ layers: [CALayer?]) {
  guard lockMotion() != nil else { return }
  for layer in layers.compactMap({ $0 }) {
    let fade = CATransition()
    fade.duration = Motion.duration(0.12)  // lockMotion's length (it comes through the policy)
    fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.add(fade, forKey: "dew.lockFade")
  }
}

/// The lock Main's line starts with while pages are above it (`LockLineMark`): lock.fill, 11 pt medium, primary at 65 %,
/// centred in a favicon's box the line's 22 pt high; pointed at, "Pages above this line are pinned. Done and Clear leave
/// them." at its trailing side (not while the line is under the workspace row's panel).
@MainActor
final class LockLineMark: NSView {
  static let tip = "Pages above this line are pinned. Done and Clear leave them."
  private let glyph = StillLayer()
  private var lockTip: ToolTip?
  private let ink = NSColor.labelColor.opacity(0.65)

  init(app: AppState) {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("lockLineMark.init", launchTally) }
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    setAccessibilityElement(false)
    ViewAnchors.tag(self, "sidebar.lockLineMark")
    lockTip = ToolTip(on: self, app: app, side: .trailing) { [weak app] in
      guard let app else { return [] }
      return app.workspaceRow.coversActionsRow ? [] : [DewToolTip(Self.tip)]
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("lockLineMark.layout", launchTally) }
    super.layout()
    guard let image = SymbolImages.image("dew.pin.fill", pointSize: 11, weight: .medium, color: ink, appearance: effectiveAppearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    image.apply(to: glyph)
    glyph.bounds = CGRect(origin: .zero, size: image.size)
    glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }
}

/// A line that fills the room before a trailing piece, centred on the row's 22 pt: 0.5 pt at primary 14 %, or 1.5 pt in a
/// colour at 60 % while it's the drag's target (`Rectangle().frame(height:)` in an `HStack`), its change on the 0.12 s ease.
@MainActor
private final class LockLine {
  let layer = StillLayer()
  private var shownTargeted: Bool?

  /// Made anew: the next place shows its state at once.
  func reset() { shownTargeted = nil }

  func place(from minX: CGFloat, to maxX: CGFloat, row: (minY: CGFloat, height: CGFloat), targeted: Bool, color: NSColor,
             appearance: NSAppearance, in view: NSView) {
    let thickness: CGFloat = targeted ? 1.5 : 0.5
    let exact = CGRect(x: minX, y: row.minY + (row.height - thickness) / 2, width: max(0, maxX - minX), height: thickness)
    // The line's edges go on pixels: the 0.5 pt one isn't drawn at 1x, one pixel at 2x.
    let frame = Pixel.swiftUIEdges(exact, in: view) ?? CGRect(x: exact.minX, y: exact.midY, width: exact.width, height: 0)
    let motion = shownTargeted == nil || shownTargeted == targeted ? nil : lockMotion()
    shownTargeted = targeted
    LayerMotion.set(layer, frame: frame, animation: motion)
    let ink = (targeted ? color.opacity(0.6) : NSColor.labelColor.opacity(0.14)).cgColor(in: appearance)
    LayerMotion.replace(layer, "backgroundColor", to: ink, animation: motion)
  }
}

/// The Tidy and Clear line's row while a page is dragged from under it (`LockDropHint`): the line, then 8 pt on, lock.fill
/// (11 pt medium) and "Drop above to lock" (12 pt medium) 4 pt apart, primary at 50 %, all in the accent while the page is
/// on it or on the drop area above (`.lockedSection`); tabContentInset in, tabContentInset − 3 from the end.
@MainActor
final class LockDropHint: NSView {
  private let line = LockLine()
  private let glyph = StillLayer()
  private let label = Label(labelWithString: "Drop above to pin")
  private var targeted = false
  private var accent: NSColor = .controlAccentColor

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(line.layer)
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    label.font = .systemFont(ofSize: 12, weight: .medium)
    label.lineBreakMode = .byClipping
    addSubview(label)
    setAccessibilityElement(false)
    ViewAnchors.tag(self, "sidebar.lockDrop")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// (`.accessibilityHidden(true)`.)
  override func accessibilityChildren() -> [Any]? { [] }

  /// Back to its resting look while hidden: each drag starts from rest, with nothing to animate from.
  func reset() {
    targeted = false
    line.reset()
  }

  func show(targeted: Bool, accent: NSColor) {
    if targeted != self.targeted, !isHidden { lockFade([label.layer, glyph]) }
    self.targeted = targeted
    self.accent = accent
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let ink = targeted ? accent : NSColor.labelColor.opacity(0.5)
    let end = bounds.width - (Metrics.tabContentInset - 3)
    let size = label.intrinsicContentSize
    // A label's natural width carries 2 pt either side of its text.
    let textWidth = ceil(size.width) - 4
    label.textColor = ink
    label.frame = CGRect(x: end - textWidth - 2, y: ((bounds.height - size.height) / 2).rounded(), width: ceil(size.width), height: size.height)
    var groupStart = end - textWidth
    if let image = SymbolImages.image("dew.pin.fill", pointSize: 11, weight: .medium, color: ink, appearance: appearance,
                                     scale: window?.backingScaleFactor ?? 2) {
      image.apply(to: glyph)
      glyph.bounds = CGRect(origin: .zero, size: image.size)
      let x = groupStart - 4 - image.size.width
      glyph.position = CGPoint(x: x + image.size.width / 2, y: bounds.midY)
      groupStart = x
    }
    line.place(from: Metrics.tabContentInset, to: groupStart - 8, row: (0, bounds.height), targeted: targeted, color: accent,
               appearance: appearance, in: self)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// The Tidy and Clear line as a row of the list (the Locked section's end): the line's 22 pt, with `actionsRoomBelow`
/// under it, and as much above it unless it's the list's first row (`TabListRowMetrics.actionsRowHeight(atTop:)`).
@MainActor
final class ActionsListRow: NSView {
  let actions: WorkspaceActions
  private var atTop: Bool

  init(app: AppState, workspace: Workspace?, atTop: Bool) {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("actionsRow.init", launchTally) }
    actions = WorkspaceActions(app: app)
    actions.workspace = workspace
    self.atTop = atTop
    super.init(frame: .zero)
    addSubview(actions)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func show(workspace: Workspace?, atTop: Bool) {
    if actions.workspace !== workspace { actions.workspace = workspace }
    guard atTop != self.atTop else { return }
    self.atTop = atTop
    needsLayout = true
  }

  override func layout() {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("actionsRow.layout", launchTally) }
    super.layout()
    let top = atTop ? 0 : TabListRowMetrics.actionsRoomBelow
    actions.frame = CGRect(x: 0, y: top, width: bounds.width, height: TabListRowMetrics.actionsHeight)
  }
}

/// "Drop here to lock" (`LockDropAreaView`): lock.fill (11 pt semibold) and the text (13 pt medium) 6 pt apart, centred, in
/// the accent a mild step lighter, in the dashed outline lit while a page is over it (`.lockedSection`); 5 pt above and
/// below it in its row (`TabListRowMetrics.lockDropAreaHeight`). In a swipe's preview (`preview`, `\.sidebarPreview`):
/// never lit, no Tips anchor (a neighbouring preview shows mid-swipe) and its own test id.
///
/// Shown while a page is dragged, and while the pointer rests between the workspace's title and the
/// hairline with nothing locked yet (`TabListController.lockDropAreaHoverTarget`): with the pointer on it, a trailing
/// tooltip says what locking does (`LockDropAreaCell`'s `showsTooltip`: the list's `hoveringLockDropTooltip`, no drag,
/// not the tour's sidebar step, the line not under the workspace row's panel). The list hears that hover, not the
/// view: the tooltip follows it (`externalHover`) and starts as a freshly revealed area comes in under the pointer
/// (`showOnAppear`), waiting its lane's full delay (`.dewToolTipLane()`).
@MainActor
final class LockDropArea: NSView {
  static let tip = "Pinned pages stay open above this line. Done and Clear leave them."
  private let app: AppState
  private let preview: Bool
  /// The list's workspace (`LockDropAreaCell(workspace:)`); nil: the window's current one.
  weak var workspace: Workspace? {
    didSet { if workspace !== oldValue { watchTip() } }
  }
  private var lockTip: ToolTip?
  private let outline = DropOutline()
  private let glyph = StillLayer()
  private let label = Label(labelWithString: "Drop here to pin")
  /// The outline's rect, where its e2e frame is.
  private let frameHost = PassThroughView()
  private var observation: StateObservation?

  init(app: AppState, preview: Bool = false) {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("lockDropArea.init", launchTally) }
    self.app = app
    self.preview = preview
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(frameHost)
    ViewAnchors.tag(frameHost, preview ? "sidebar.lockDropArea.preview" : "sidebar.lockDropArea")
    // The tour's sidebar step rings it, one part at a time (`.hintAnchor(.sidebarLocked, when: !preview)`).
    if !preview { HintAnchors.tag(frameHost, .sidebarLocked) }
    layer?.addSublayer(outline.layer)
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    label.font = .systemFont(ofSize: 13, weight: .medium)
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    setAccessibilityElement(false)
    shown = Shown(app, preview: preview)
    observation = StateObservation(value: { [weak self] in self.map { Shown($0.app, preview: $0.preview) } ?? Shown() },
                                  changed: { [weak self] _ in
      guard let self else { return }
      self.shown = Shown(self.app, preview: self.preview)
      self.needsLayout = true
    })
    // A preview's never shows (`showsTooltip` false: no rows, no external hover).
    if !preview {
      ToolTipLane.mark(self)
      let tip = ToolTip(on: self, app: app, side: .trailing) { [weak self] in
        self?.showsTooltip == true ? [DewToolTip(Self.tip)] : []
      }
      tip.showOnAppear = true
      lockTip = tip
      watchTip()
    }
  }

  /// `LockDropAreaCell`'s `hovered`: the list has the pointer on the revealed area, no page is dragged, the tour isn't
  /// on the sidebar's sections and the workspace row's panel doesn't cover the line.
  private var showsTooltip: Bool {
    let showsSections = (workspace ?? app.currentWorkspace)?.liveState.showsSections == true
    return app.sidebar.tabDrag == nil && !showsSections && app.sidebar.hoveringLockDropTooltip && !app.workspaceRow.coversActionsRow
  }

  /// The tooltip's hover is the list's (`externalHover: showsTooltip`), observed again with the workspace it reads.
  private func watchTip() {
    lockTip?.externalHover = { [weak self] in self?.showsTooltip }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    appeared()
  }

  /// Given a row (a new one, or a reused view given this one) or come into a window: a hover the list already has on it
  /// starts the tooltip's wait (`showOnAppear`).
  func appeared() {
    if window != nil { lockTip?.appeared() }
  }

  /// Whether a page is over it and the accent, kept from their observation: `layout()` reads only these. A preview's is
  /// never lit (`LockDropAreaView(isTargeted: false)`).
  private struct Shown: Equatable {
    var lit = false
    var color = NSColor.clear
    init() {}
    @MainActor init(_ app: AppState, preview: Bool) {
      lit = !preview && app.sidebar.tabDrag?.hoveredTarget == .lockedSection
      color = app.palette.accent
    }
  }
  private var shown = Shown()

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// (`.accessibilityHidden(true)`.)
  override func accessibilityChildren() -> [Any]? { [] }

  override func layout() {
    let launchTally = LaunchTally.begin()
    defer { LaunchTally.end("lockDropArea.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    let color = shown.color
    let lit = shown.lit
    let inset = TabListRowMetrics.emptyDropAreaVerticalInset
    let area = CGRect(x: 0, y: inset, width: bounds.width, height: max(0, bounds.height - 2 * inset))
    frameHost.frame = area
    outline.update(area, in: bounds, color: color, lit: lit, appearance: appearance)
    let ink = color.highlighted(.mild)
    label.textColor = ink
    let size = label.intrinsicContentSize
    var glyphWidth: CGFloat = 0
    let image = SymbolImages.image("dew.pin.fill", pointSize: 11, weight: .semibold, color: ink, appearance: appearance,
                                  scale: window?.backingScaleFactor ?? 2)
    if let image { glyphWidth = image.size.width + 6 }
    // The text's own width (a label's natural width carries 2 pt either side), as wide as the area lets it be.
    let textWidth = min(ceil(size.width) - 4, max(0, area.width - glyphWidth))
    let groupStart = (area.midX - (glyphWidth + textWidth) / 2).rounded()
    if let image {
      image.apply(to: glyph)
      glyph.bounds = CGRect(origin: .zero, size: image.size)
      glyph.position = CGPoint(x: groupStart + image.size.width / 2, y: area.midY)
    }
    label.frame = CGRect(x: groupStart + glyphWidth - 2, y: area.minY + ((area.height - size.height) / 2).rounded(), width: textWidth + 4,
                         height: size.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// A view that only marks a rect (an e2e frame's): it takes no pointer events.
@MainActor
private final class PassThroughView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
