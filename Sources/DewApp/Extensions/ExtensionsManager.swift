import AppKit
import DewCore

/// The right panel's "Extensions" (Extensions/Views/ExtensionsManager.swift's `ExtensionsManager`, ⌥E): the header
/// (‹ Back · Extensions ⓘ · +), the info nudge, Passwords and the ad blocker on the grids' first two columns, then the drop
/// zones "Active everywhere" / "Active in <workspace>" / "Disabled" with draggable tiles about three a row, their pins
/// and menus. "+" opens a menu: the Chrome Web Store, or Load unpacked…. With nothing installed (once the engine has
/// listed), a line and the Web Store take the sections' place. 15 pt in, 10 pt apart; the nudge comes and goes on an
/// interactive spring.
@MainActor
final class ExtensionsManager: NSView {
  enum DropTarget: Hashable { case global, workspace, disabled }

  /// About three tiles a row in the panel's usual width (400 pt), more in a wider one (`ExtensionsManager`'s).
  static let tileMinWidth: CGFloat = 96
  static let tileMaxWidth: CGFloat = 140
  static let tileSpacing: CGFloat = 8

  /// The tiles' columns in `width`: as many as fit `tileMinWidth` wide with `tileSpacing` between, sharing the width up
  /// to `tileMaxWidth` each. The grids and the two default tiles all take their width from here, so every tile matches.
  static func tileColumns(width: CGFloat) -> (count: Int, width: CGFloat) {
    guard width > 0 else { return (1, tileMinWidth) }
    let count = max(1, Int((width + tileSpacing) / (tileMinWidth + tileSpacing)))
    let shared = (width - tileSpacing * CGFloat(count - 1)) / CGFloat(count)
    return (count, min(tileMaxWidth, shared).rounded(.down))
  }

  /// What the scroll view shows: the sections, the empty panel, or nothing until the engine's first listing (about two
  /// seconds after launch), so "No extensions left" never flashes.
  private enum BodyKind: Equatable { case none, empty(unpacked: Int, toAdd: Int), sections }

  private let app: AppState
  private let system: ExtensionsSystem
  /// The info card: closed until its header button opens it.
  private var showInfo = false
  private let header: Header
  private let nudge: InfoNudge
  private let scroll = NSScrollView()
  private let document = ExtensionSuggestionsFlipped()
  private var sectionsView: Sections?
  private var emptyView: EmptyState?
  private var shownKind: BodyKind?
  private var observation: StateObservation?
  private var bodyObservation: StateObservation?
  private var springing = false
  private var nudgeFade = 0

  init(app: AppState, system: ExtensionsSystem) {
    self.app = app
    self.system = system
    header = Header(app: app)
    nudge = InfoNudge(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = document
    // The sections fill the room beside any scroll bar (`.frame(maxWidth: .infinity)` inside the ScrollView, `bodyWidth`):
    // the scroll bars' style changing lays them out again.
    NotificationCenter.default.addObserver(self, selector: #selector(scrollerStyleChanged),
                                           name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
    for view in [header, nudge, scroll] as [NSView] { addSubview(view) }
    header.back = { [weak system] in system?.context.toggleSideView(.extensions) }
    header.webStore = { [weak system] in system?.openWebStore() }
    header.loadUnpacked = { [weak system] in system?.loadUnpacked() }
    header.info = { [weak self] in
      guard let self else { return }
      self.setInfo(!self.showInfo)
    }
    nudge.gotIt = { [weak self] in
      guard let self else { return }
      self.setInfo(false)
    }
    observation = PaletteColors.observe({ [weak app] in app?.palette }) { [weak self] _ in self?.needsLayout = true }
    bodyObservation = StateObservation(value: { [weak self] in self?.bodyKind() }, changed: { [weak self] _ in self?.rebuildBody() })
    rebuildBody()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  @objc private func scrollerStyleChanged() { needsLayout = true }

  /// The width the sections fill in a `full`-wide, `viewport`-tall scroll view: all of it, or, when they scroll with
  /// legacy scroll bars (a Mac with no trackpad), the room beside the bar (about three tiles of 109 pt a row at 400 pt,
  /// not 114).
  private func bodyWidth(full: CGFloat, viewport: CGFloat) -> CGFloat {
    guard NSScroller.preferredScrollerStyle == .legacy else { return full }
    let height = sectionsView?.height(width: full) ?? emptyView?.height(width: full) ?? 0
    guard height > viewport else { return full }
    return max(0, full - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy))
  }

  private func bodyKind() -> BodyKind {
    let model = system.model
    if !model.installed.isEmpty { return .sections }
    guard model.isInstalledListCurrent else { return .none }
    return .empty(unpacked: system.unpackedRecord.entries.count, toAdd: system.unpackedToAdd)
  }

  /// `.animationWrapper(.interactiveSpring(), value: showInfo)`: the nudge fades and the rest moves.
  private func setInfo(_ on: Bool) {
    // A second click on a nudge already going changes nothing.
    guard on != showInfo else { return }
    showInfo = on
    nudge.acceptsClicks = on
    // The ⓘ crossfades to its new look on the same spring.
    header.infoAnimation = AnimationPolicy.app(.interactiveSpring())
    withAppAnimation(.interactiveSpring()) {
      self.springing = true
      self.layoutBody(animation: AnimationPolicy.app(.interactiveSpring()))
      self.springing = false
    }
  }

  private func rebuildBody() {
    let kind = bodyKind()
    guard kind != shownKind else { return }
    shownKind = kind
    sectionsView?.removeFromSuperview()
    emptyView?.removeFromSuperview()
    sectionsView = nil
    emptyView = nil
    switch kind {
    case .sections:
      let view = Sections(app: app, system: system)
      view.sizeChanged = { [weak self] in self?.needsLayout = true }
      document.addSubview(view)
      sectionsView = view
    case .empty:
      let view = EmptyState(app: app, system: system)
      document.addSubview(view)
      emptyView = view
    case .none:
      break
    }
    header.showInfo = showInfo
    needsLayout = true
  }

  override func layout() {
    super.layout()
    layoutBody(animation: nil)
  }

  private func layoutBody(animation: Animation?) {
    let inner = bounds.insetBy(dx: 15, dy: 15)
    header.showInfo = showInfo
    let hh = header.height(width: inner.width)
    let nh = nudge.height(width: inner.width)
    // Taller than the panel (a narrow one with the nudge open): the scroll view gets nothing and the rest, centred,
    // runs over at the top and the bottom alike.
    let overflow = max(0, hh + 10 + (showInfo ? nh + 10 : 0) - inner.height)
    let top = inner.minY - (overflow / 2).rounded()
    header.frame = CGRect(x: inner.minX, y: top, width: inner.width, height: hh)
    var y = top + hh + 10
    LayerMotion.set(nudge, frame: CGRect(x: inner.minX, y: y, width: inner.width, height: nh), animation: animation)
    // A plain layout pass leaves a running fade alone; the nudge hides once it has faded out.
    let opacity: CGFloat = showInfo ? 1 : 0
    if let layer = nudge.layer, CGFloat(layer.opacity) != opacity { LayerMotion.set(layer, "opacity", to: opacity, animation: animation) }
    if showInfo {
      nudgeFade += 1
      nudge.isHidden = false
      y += nh + 10
    } else if !nudge.isHidden {
      if let animation {
        nudgeFade += 1
        let generation = nudgeFade
        DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak self] in
          guard let self, self.nudgeFade == generation, !self.showInfo else { return }
          self.nudge.isHidden = true
        }
      } else if nudge.layer?.animationKeys()?.isEmpty ?? true {
        nudge.isHidden = true
      }
    }
    let viewport = max(0, inner.maxY - y)
    LayerMotion.set(scroll, frame: CGRect(x: inner.minX, y: y, width: inner.width, height: viewport), animation: animation)
    // The room beside any scroll bar, whatever the content's own width.
    let width = bodyWidth(full: inner.width, viewport: viewport)
    let ch = sectionsView?.height(width: width) ?? emptyView?.height(width: width) ?? 0
    document.frame = CGRect(x: 0, y: 0, width: width, height: ch)
    (sectionsView as NSView?)?.frame = document.bounds
    (emptyView as NSView?)?.frame = document.bounds
  }

  // MARK: Header

  /// ‹ Back (body, 3 pt, 4 pt up) on the left; on the right "+" (title, secondary, "Add extensions"), a menu of the Chrome
  /// Web Store and, under a divider, Load unpacked…; in the middle the title (title 2, bold, two lines, 60 pt in, 10 pt
  /// above and below) and the ⓘ toggle (title 2; the information blue filled while open or hovered, else secondary at
  /// 70 %).
  final class Header: NSView {
    var back: (() -> Void)?
    var webStore: (() -> Void)?
    var info: (() -> Void)?
    var loadUnpacked: (() -> Void)?
    var showInfo = false { didSet { if showInfo != oldValue { needsLayout = true } } }
    /// The animation the next ⓘ change happens under (a click on it springs; a hover doesn't).
    var infoAnimation: Animation?
    private let app: AppState
    private let backButton = ModalTextButton(title: "Back", symbol: "chevron.left", spacing: 3)
    private let plus = ModalGlyphButton(symbol: "plus.app.fill", pointSize: 22)
    private let title = wrappingLabel("Extensions", font: .boldSystemFont(ofSize: 17), alignment: .center, lines: 2)
    private let infoButton = ModalGlyphButton(symbol: "questionmark.circle", pointSize: 17)
    private var infoHovered = false
    private var tracking: NSTrackingArea?

    init(app: AppState) {
      self.app = app
      super.init(frame: .zero)
      backButton.action = { [weak self] in self?.back?() }
      ViewAnchors.tag(backButton, "extensions.back")
      plus.setTip(app, "Add extensions")
      plus.action = { [weak self] in self?.openAdd() }
      plus.opensMenu { [weak self] in self?.addItems ?? [] }
      ViewAnchors.tag(plus, "extensions.add")
      infoButton.style = .plain
      infoButton.action = { [weak self] in self?.info?() }
      ViewAnchors.tag(infoButton, "extensions.info.toggle")
      for view in [backButton, plus, title, infoButton] as [NSView] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// "+": the two ways to add an extension; Load unpacked…, a developer's option, under the divider.
    private var addItems: [DewMenuItem] {
      [
        .button("Chrome Web Store", systemImage: "bag.fill") { [weak self] in self?.webStore?() },
        .divider,
        .button("Load unpacked", systemImage: "folder.fill") { [weak self] in self?.loadUnpacked?() },
      ]
    }

    private func openAdd() {
      Menus.menu(addItems).popUp(positioning: nil, at: CGPoint(x: 0, y: plus.bounds.maxY + 2), in: plus)
    }

    func height(width: CGFloat) -> CGFloat {
      title.preferredMaxLayoutWidth = max(0, width - 120 - 6 - 20)
      return max(ceil(title.intrinsicContentSize.height) + 20, backButton.fittingSize.height + 4, 30)
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseMoved(with event: NSEvent) {
      let over = infoButton.frame.contains(convert(event.locationInWindow, from: nil))
      if over != infoHovered { infoHovered = over; needsLayout = true }
    }

    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) {
      if infoHovered { infoHovered = false; needsLayout = true }
    }

    override func layout() {
      super.layout()
      let h = bounds.height
      let b = backButton.fittingSize
      backButton.frame = CGRect(x: 0, y: (h - b.height) / 2 - 2, width: b.width, height: b.height)
      let p = plus.glyphSize
      // Centred on whole pixels, a half going down: the + and the ⓘ sat 1 px high.
      let scale = window?.backingScaleFactor ?? 2
      plus.frame = CGRect(x: bounds.width - p.width, y: Pixel.round((h - p.height) / 2, scale: scale), width: p.width, height: p.height)
      let lit = showInfo || infoHovered
      infoButton.show(symbol: "questionmark.circle\(lit ? ".fill" : "")", color: lit ? .information : NSColor.secondaryLabelColor.opacity(0.7),
                      animation: infoAnimation)
      infoAnimation = nil
      title.preferredMaxLayoutWidth = max(0, bounds.width - 120 - 6 - 20)
      let t = title.intrinsicContentSize
      let i = infoButton.glyphSize
      let tw = min(ceil(t.width), title.preferredMaxLayoutWidth)
      let rowWidth = tw + 6 + i.width
      let x = ((bounds.width - rowWidth) / 2).rounded()
      title.frame = CGRect(x: x - 2, y: (h - ceil(t.height)) / 2, width: tw + 4, height: ceil(t.height))
      infoButton.frame = CGRect(x: x + tw + 6, y: Pixel.round((h - i.height) / 2, scale: scale), width: i.width, height: i.height)
    }
  }

  // MARK: Info nudge

  /// "Extensions in Dew": the bulb (title, rounded, bold, the information blue) and the title (title 2, rounded, bold, 15
  /// pt above the rows), centred; the three rows (emoji and title in title 3 rounded; the text in body, secondary), 20 pt
  /// apart; "Got it!" on the right (rounded semibold, 7 pt in, 120 pt at most, on the blue, r5). 25 × 20 pt in, the blue at
  /// 10 %, r8.
  final class InfoNudge: NSView {
    /// The first click into a window that isn't key (or with Dew behind) presses it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var gotIt: (() -> Void)?
    /// Off while it fades out: a leaving view takes no clicks.
    var acceptsClicks = true { didSet { if acceptsClicks != oldValue { Pointer.refresh(buttonPlate) } } }
    private let app: AppState
    private let bulb = StillLayer()
    private let heading = wrappingLabel("Extensions in Dew", font: RoundedFonts.rounded(17, .bold), alignment: .center, lines: 1)
    private var rows: [(NSTextField, NSTextField)] = []
    private let button = Label(labelWithString: "Got it!")
    private let buttonPlate = NSView()
    /// The theme's background (read by `paletteObservation`, not in `layout()`).
    private var background: NSColor
    private var paletteObservation: StateObservation?

    init(app: AppState) {
      self.app = app
      background = app.palette.background
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
      bulb.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(bulb)
      addSubview(heading)
      for (emoji, title, text) in [
        ("🧩", "Download any extension",
         "You can download extensions directly from the Chrome Extension Store, except ad-blockers (because it's already built-in!)."),
        ("👌", "Workspace-specific",
         "Choose which workspaces to activate your extensions in. They're installed in every workspace; each profile keeps their sign-in separate."),
        ("📌", "Pinned", "Pin any extension to easily access it from your top bar."),
      ] {
        let head = wrappingLabel("")
        head.attributedStringValue = markdownLabel("\(emoji) **\(title)**", font: RoundedFonts.rounded(15, .regular), color: .labelColor)
        let body = wrappingLabel(text, font: RoundedFonts.rounded(13, .regular), color: .secondaryLabelColor)
        addSubview(head)
        addSubview(body)
        rows.append((head, body))
      }
      buttonPlate.wantsLayer = true
      buttonPlate.layer?.cornerRadius = 5
      buttonPlate.layer?.cornerCurve = .continuous
      button.font = RoundedFonts.rounded(13, .semibold)
      button.alignment = .center
      buttonPlate.addSubview(button)
      addSubview(buttonPlate)
      Pointer.button(buttonPlate) { [weak self] in self?.acceptsClicks ?? false }
      ViewAnchors.tag(buttonPlate, "extensions.info.gotIt")
      ViewAnchors.tag(self, "extensions.info")
      paletteObservation = StateObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
        guard let self else { return }
        self.background = self.app.palette.background
        self.needsLayout = true
      })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func measure(_ width: CGFloat) -> (bulb: CGSize, heading: CGFloat, rows: [(CGFloat, CGFloat)]) {
      let inner = width - 50
      let b = SymbolImages.image("lightbulb.fill", pointSize: 22, weight: .bold, color: .information, appearance: effectiveAppearance, scale: 2)?.size ?? .zero
      let rowHeights = rows.map { head, body -> (CGFloat, CGFloat) in
        head.preferredMaxLayoutWidth = inner
        body.preferredMaxLayoutWidth = inner
        return (ceil(head.intrinsicContentSize.height), ceil(body.intrinsicContentSize.height))
      }
      return (b, ceil(heading.intrinsicContentSize.height), rowHeights)
    }

    func height(width: CGFloat) -> CGFloat {
      let m = measure(width)
      let rowsHeight = m.rows.reduce(0) { $0 + $1.0 + 5 + $1.1 } + CGFloat(max(0, m.rows.count - 1)) * 20
      return 20 + m.bulb.height + 10 + m.heading + 15 + 25 + rowsHeight + 25 + 15 + 20
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      layer?.backgroundColor = NSColor.information.opacity(0.1).cgColor(in: appearance)
      let m = measure(bounds.width)
      var y: CGFloat = 20
      if let g = SymbolImages.image("lightbulb.fill", pointSize: 22, weight: .bold, color: .information, appearance: appearance,
                                   scale: window?.backingScaleFactor ?? 2) {
        g.apply(to: bulb)
        bulb.frame = CGRect(x: (bounds.width - g.size.width) / 2, y: y, width: g.size.width, height: g.size.height)
      }
      y += m.bulb.height + 10
      heading.frame = CGRect(x: 23, y: y, width: bounds.width - 46, height: m.heading)
      y += m.heading + 15 + 25
      for (index, (head, body)) in rows.enumerated() {
        let h = m.rows[index]
        head.frame = CGRect(x: 25 - 2, y: y, width: bounds.width - 50 + 4, height: h.0)
        y += h.0 + 5
        body.frame = CGRect(x: 25 - 2, y: y, width: bounds.width - 50 + 4, height: h.1)
        y += h.1 + (index == rows.count - 1 ? 0 : 20)
      }
      y += 25
      // `.frame(maxHeight: 15)` around the button: it overflows that row, centred on it; 10 pt past the right padding.
      let b = button.intrinsicContentSize
      let w = min(120, b.width - 4 + 14)
      let bh = ceil(b.height) + 14
      buttonPlate.layer?.backgroundColor = NSColor.information.cgColor(in: appearance)
      buttonPlate.frame = CGRect(x: bounds.width - 25 + 10 - w, y: y + (15 - bh) / 2, width: w, height: bh)
      button.textColor = background
      button.frame = CGRect(x: 0, y: (bh - ceil(b.height)) / 2, width: w, height: ceil(b.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? { acceptsClicks ? super.hitTest(point) : nil }

    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if buttonPlate.frame.contains(convert(event.locationInWindow, from: nil)) { gotIt?() }
    }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
  }
  // MARK: Empty

  /// Nothing installed (`emptyState`): the puzzle piece (30 pt semibold, secondary at 60 %), "No extensions left" (body,
  /// secondary, centred) and the Chrome Web Store (the information blue, bloated, 240 pt at most), 12 pt apart, 30 pt
  /// down and 10 pt in; "From folders on your Mac" 8 pt further under them once an import found any. Load unpacked…
  /// stays in "+".
  final class EmptyState: NSView {
    private let app: AppState
    private let piece = StillLayer()
    private let line = wrappingLabel("No extensions left", font: .systemFont(ofSize: 13), color: .secondaryLabelColor, alignment: .center)
    private let webStore: ExtensionNavButton
    private let unpacked: UnpackedRow?

    init(app: AppState, system: ExtensionsSystem) {
      self.app = app
      webStore = ExtensionNavButton(app: app, title: "Chrome Web Store", icon: "bag.fill", style: .plainFilled(.information), bloated: true)
      unpacked = system.unpackedRecord.entries.isEmpty ? nil : UnpackedRow(app: app, system: system)
      super.init(frame: .zero)
      wantsLayer = true
      piece.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(piece)
      webStore.action = { [weak system] in system?.openWebStore() }
      ViewAnchors.tag(webStore, "extensions.empty.webStore")
      let views: [NSView?] = [line, webStore, unpacked]
      for view in views.compactMap({ $0 }) { addSubview(view) }
      ViewAnchors.tag(self, "extensions.empty")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func pieceImage(scale: CGFloat) -> SymbolImages.Rendered? {
      SymbolImages.image("puzzlepiece.extension.fill", pointSize: 30, weight: .semibold, color: NSColor.secondaryLabelColor.opacity(0.6),
                        appearance: effectiveAppearance, scale: scale)
    }

    private func lineHeight(_ width: CGFloat) -> CGFloat {
      line.preferredMaxLayoutWidth = max(0, width - 20)
      return ceil(line.intrinsicContentSize.height)
    }

    func height(width: CGFloat) -> CGFloat {
      let p = pieceImage(scale: 2)?.size.height ?? 0
      var h = 30 + p + 12 + lineHeight(width) + 12 + webStore.fittingSize.height
      if unpacked != nil { h += 12 + 8 + UnpackedRow.height }
      return h
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let inner = max(0, bounds.width - 20)
      var y: CGFloat = 30
      if let g = pieceImage(scale: window?.backingScaleFactor ?? 2) {
        piece.contents = g.image
        piece.contentsScale = g.scale
        piece.frame = CGRect(x: ((bounds.width - g.size.width) / 2).rounded(), y: y, width: g.size.width, height: g.size.height)
        y += g.size.height + 12
      }
      let lh = lineHeight(bounds.width)
      line.frame = CGRect(x: 10 - 2, y: y, width: inner + 4, height: lh)
      y += lh + 12
      let bw = min(240, inner)
      let bh = webStore.fittingSize.height
      webStore.frame = CGRect(x: ((bounds.width - bw) / 2).rounded(), y: y, width: bw, height: bh)
      y += bh + 12 + 8
      unpacked?.frame = CGRect(x: 10, y: y, width: inner, height: UnpackedRow.height)
    }
  }

  // MARK: Sections

  /// The sections (`sections`): Passwords and the ad blocker on the grids' first two columns (`DefaultsRow`), "Active
  /// everywhere", "Active in <workspace>" (and, for a workspace with its own profile, a line on it), "Disabled" (or, empty,
  /// a 60 pt drop area). The tiles' columns come from the sections' width (`tileColumns`). Drag a tile to another zone to
  /// move it; ⌘-hovering a section shows its shortcut.
  final class Sections: NSView {
    private let app: AppState
    private let system: ExtensionsSystem
    var sizeChanged: (() -> Void)?
    private var parts: [NSView] = []
    private var observation: StateObservation?
    private var dragOver: DropTarget?
    private var dragging = false
    private var hoveredSection: DropTarget?
    private var hoveredDefault: String?

    init(app: AppState, system: ExtensionsSystem) {
      self.app = app
      self.system = system
      super.init(frame: .zero)
      // Rebuilt only when what it shows is different (a write of the same record, as Add on the folders page saves, isn't).
      observation = StateObservation(value: { [weak self] in self?.snapshot() }, changed: { [weak self] _ in self?.rebuild() })
      rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private struct Snapshot: Equatable {
      var passwords: String?
      var blocker: String?
      var global: [String]
      var inWorkspace: [String]
      var disabled: [String]
      var workspaceID: UUID?
      var workspaceTitle: String?
      var workspaceIcon: String?
      var ownProfile: Bool
      var pinned: [String]
      var names: [String]
      var unpacked: [String]
      var unpackedToAdd: Int
      /// What the extensions that can control pages are doing (`ExtensionDebuggers.status(of:)`), for their tiles.
      var controlling: [String]
      /// The workspace zone's tint, taken when it's made.
      var accent: NSColor
    }

    /// The default password manager's and ad blocker's tiles (the ad blocker only when it isn't also the password manager),
    /// and the rest active everywhere.
    private func defaults() -> (passwords: ExtensionInfo?, blocker: ExtensionInfo?, global: [ExtensionInfo]) {
      let model = system.model
      let pmID = ExtensionDefaults.normalizedPasswordManager(model.settings.defaultPasswordManager)
      let blockerID = model.settings.defaultAdBlocker
      let active = model.globallyActive()
      return (active.first { $0.id == pmID }, active.first { $0.id == blockerID && $0.id != pmID },
              active.filter { $0.id != pmID && $0.id != blockerID })
    }

    private func snapshot() -> Snapshot {
      let model = system.model
      let workspaceID = system.currentWorkspaceID
      let workspace = system.workspace(workspaceID)
      let d = defaults()
      return Snapshot(passwords: d.passwords?.id, blocker: d.blocker?.id, global: d.global.map(\.id),
                      inWorkspace: workspaceID.map { model.workspaceOnlyActive(in: $0).map(\.id) } ?? [],
                      disabled: model.disabled(in: workspaceID).map(\.id), workspaceID: workspaceID, workspaceTitle: workspace?.title,
                      workspaceIcon: workspace?.icon, ownProfile: workspace?.hasOwnProfile == true,
                      pinned: model.pinnedExtensions(in: workspaceID).map(\.id),
                      names: model.installed.map {
                        "\($0.id)|\($0.name)|\($0.needsPermissionApproval)|\($0.version)|\($0.optionsURL?.absoluteString ?? "")"
                      },
                      unpacked: system.unpackedRecord.entries.map(\.id), unpackedToAdd: system.unpackedToAdd,
                      controlling: model.installed.filter(ExtensionDebuggers.canDebug).compactMap { info in
                        ExtensionDebuggers.shared.status(of: info.id).map { "\(info.id)|\($0)" }
                      },
                      accent: app.palette.accent)
    }

    private var keycaps: (CommandID) -> [String] { { [weak self] in self?.system.env.shortcuts.keycaps(for: $0) ?? [] } }

    func rebuild() {
      parts.forEach { $0.removeFromSuperview() }
      parts = []
      let model = system.model
      let workspaceID = system.currentWorkspaceID
      let (passwords, blocker, global) = defaults()
      let inWorkspace = workspaceID.map { model.workspaceOnlyActive(in: $0) } ?? []
      let disabled = model.disabled(in: workspaceID)
      let workspaceLabel = system.workspaceLabel(workspaceID) ?? "this workspace"

      if passwords != nil || blocker != nil {
        add(DefaultsRow(passwords: passwords.map { defaultSection($0, isPasswords: true, workspaceID: workspaceID) },
                        blocker: blocker.map { defaultSection($0, isPasswords: false, workspaceID: workspaceID) }))
      }

      let globalTitle = SectionTitle(app: app, title: "Active everywhere", icon: "star.fill", scale: 0.9)
      let globalZone = DropZone(app: app, target: .global, color: .star, isEmpty: global.isEmpty, idleText: "Extensions here are active in all workspaces!",
                                dropText: "Activate for all workspaces!", content: grid(global, scope: .global, workspaceID: workspaceID))
      let globalGroup = SectionGroup([globalTitle, globalZone], spacing: 7)
      globalGroup.hover = { [weak self, weak globalTitle] on in
        self?.hoveredSection = on ? .global : nil
        globalTitle?.keys = on ? self?.keycaps(.favoriteExtensionsLauncher) ?? [] : []
      }
      add(globalGroup)

      if let workspaceID {
        let workspace = system.workspace(workspaceID)
        let title = SectionTitle(app: app, title: "Active in \(workspace?.title ?? "this workspace")",
                                 icon: (workspace?.icon).flatMap { $0.isEmpty ? nil : $0 } ?? "paperclip", scale: 1)
        let zone = DropZone(app: app, target: .workspace, color: app.palette.accent, isEmpty: inWorkspace.isEmpty,
                            idleText: "Extensions here are only active in \(workspaceLabel)", dropText: "Activate for \(workspaceLabel) only!",
                            content: grid(inWorkspace, scope: .workspace(workspaceID), workspaceID: workspaceID))
        var views: [NSView] = [title, zone]
        if workspace?.hasOwnProfile == true {
          let note = wrappingLabel(WorkspaceProfileTexts.extensionsInSeparateProfile, font: .systemFont(ofSize: 10), color: .secondaryLabelColor)
          views.append(InsetView(note, horizontal: 10))
        }
        let group = SectionGroup(views, spacing: 7)
        group.hover = { [weak self, weak title] on in
          self?.hoveredSection = on ? .workspace : nil
          title?.keys = on ? self?.keycaps(.favoriteExtensionsLauncher) ?? [] : []
        }
        add(group)
      }

      // Empty: a clear 60 pt drop area, which becomes the "Disabled" title and zone while a tile is over it (the same views,
      // so a drag over it never rebuilds the manager under the dragged tile).
      let title = SectionTitle(app: app, title: "Disabled", icon: "circle.slash", scale: 1)
      let content = grid(disabled, scope: .disabled, workspaceID: workspaceID)
      content.desaturated = true
      let zone = DropZone(app: app, target: .disabled, color: .secondaryLabelColor, isEmpty: disabled.isEmpty, idleText: "",
                          dropText: "Drop here to disable!", tintWhenIdle: false, content: content)
      zone.bareWhenIdle = disabled.isEmpty
      disabledTitle = disabled.isEmpty ? title : nil
      title.isHidden = disabled.isEmpty && dragOver != .disabled
      let group = SectionGroup([title, zone], spacing: 7)
      group.hover = { [weak self, weak title] on in
        self?.hoveredSection = on ? .disabled : nil
        title?.keys = on ? self?.keycaps(.toggleExtensionsManager) ?? [] : []
      }
      add(group)
      // "From folders on your Mac · n", once an import found any (`unpackedRow`).
      if !system.unpackedRecord.entries.isEmpty { add(SectionGroup([UnpackedRow(app: app, system: system)], spacing: 0)) }
      for case let group as SectionGroup in parts {
        for case let zone as DropZone in group.items {
          zone.over = dragOver == zone.target
          zone.dragging = dragging
          zone.entered = { [weak self] target in self?.setOver(target) }
          zone.exited = { [weak self] target in if self?.dragOver == target { self?.setOver(nil) } }
          zone.dropped = { [weak self] target, id in self?.drop(id, on: target) }
        }
      }
      needsLayout = true
      sizeChanged?()
    }

    private func add(_ view: NSView) {
      addSubview(view)
      parts.append(view)
    }

    /// Passwords or the ad blocker: its title and its tile (`defaultSection`).
    private func defaultSection(_ info: ExtensionInfo, isPasswords: Bool, workspaceID: UUID?) -> DefaultSection {
      let title = SectionTitle(app: app, title: isPasswords ? "Passwords" : "Ad blocker", icon: isPasswords ? "key.fill" : "shield.checkerboard",
                               scale: 0.9)
      let tile = ExtensionManagerTile(app: app, system: system, info: info, scope: .global, workspaceID: workspaceID, draggable: false)
      let view = DefaultSection(title: title, tile: tile)
      view.hover = { [weak self, weak title] on in
        guard let self else { return }
        self.hoveredDefault = on ? info.id : nil
        // ⌘P's keycaps widen Passwords' title by about 48 pt, past the ad blocker's at two columns: they're shown all
        // the same.
        title?.keys = isPasswords && on ? self.keycaps(.openPasswordManager) : []
      }
      return view
    }

    private func grid(_ items: [ExtensionInfo], scope: ExtensionScope, workspaceID: UUID?) -> TileGrid {
      let grid = TileGrid(items.map { info in
        ExtensionManagerTile(app: app, system: system, info: info, scope: scope, workspaceID: workspaceID, draggable: true)
      })
      for tile in grid.tiles { tile.dragBegan = { [weak self] in self?.dragging = true; self?.refreshZones() } }
      return grid
    }

    /// The empty Disabled area's title, shown while a tile is over it.
    private weak var disabledTitle: SectionTitle?

    private func setOver(_ target: DropTarget?) {
      dragOver = target
      refreshZones()
    }

    private func refreshZones() {
      disabledTitle?.isHidden = dragOver != .disabled
      for case let group as SectionGroup in parts {
        for case let zone as DropZone in group.items {
          zone.over = dragOver == zone.target
          zone.dragging = dragging
        }
      }
      needsLayout = true
      sizeChanged?()
    }

    /// `dropDelegate(_:)`'s move.
    private func drop(_ id: String, on target: DropTarget) {
      dragOver = nil
      dragging = false
      let model = system.model
      guard let workspace = system.currentWorkspaceID else {
        if target == .global { model.move(id, to: .global, from: nil) }
        rebuild()
        return
      }
      switch target {
      case .global: model.move(id, to: .global, from: workspace)
      case .workspace: model.move(id, to: .workspace(workspace), from: workspace)
      case .disabled:
        system.disable(id)
        rebuild()
        return
      }
      Task { await model.syncChromeEnabledState(for: workspace) }
      rebuild()
    }

    private static func height(of part: NSView, width: CGFloat) -> CGFloat {
      if let group = part as? SectionGroup { return group.height(width: width) }
      if let row = part as? DefaultsRow { return row.height(width: width) }
      return 0
    }

    func height(width: CGFloat) -> CGFloat {
      parts.reduce(0) { $0 + Self.height(of: $1, width: width) } + CGFloat(max(0, parts.count - 1)) * 10
    }

    override func layout() {
      super.layout()
      var y: CGFloat = 0
      for part in parts {
        let h = Self.height(of: part, width: bounds.width)
        part.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
        y += h + 10
      }
    }
  }

  /// Passwords and the ad blocker (`defaultsRow`) side by side on the grids' first columns, 8 pt apart and 1 pt in as the
  /// grids are, each tile a grid tile's size: Passwords on column 1 and the ad blocker on column 2, or whichever is set
  /// alone on column 1 (a lone ad blocker on column 2 looks broken). One above the other, 10 pt apart, only when the
  /// grid has one column.
  final class DefaultsRow: NSView {
    /// Passwords then the ad blocker, each only when set: their columns, left to right.
    private let sections: [DefaultSection]

    init(passwords: DefaultSection?, blocker: DefaultSection?) {
      sections = [passwords, blocker].compactMap { $0 }
      super.init(frame: .zero)
      for view in sections { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// A grid's width: the sections' less its 1 pt padding.
    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) { ExtensionsManager.tileColumns(width: width - 2) }

    func height(width: CGFloat) -> CGFloat {
      let c = columns(width)
      let heights = sections.map { $0.height(tileWidth: c.width) }
      if c.count >= 2 { return heights.max() ?? 0 }
      return heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * 10
    }

    override func layout() {
      super.layout()
      let c = columns(bounds.width)
      var y: CGFloat = 0
      for (column, section) in sections.enumerated() {
        let h = section.height(tileWidth: c.width)
        // Column 2's title runs over to the left so it never meets column 1's, which runs right into the gap.
        section.titleRunsLeft = c.count >= 2 && column > 0
        if c.count >= 2 {
          // `HStack(alignment: .firstTextBaseline)`: both titles are the same row, so their tops line up.
          section.frame = CGRect(x: 1 + CGFloat(column) * (c.width + ExtensionsManager.tileSpacing), y: 0, width: c.width, height: h)
        } else {
          section.frame = CGRect(x: 1, y: y, width: c.width, height: h)
          y += h + 10
        }
      }
    }
  }

  /// Passwords or the ad blocker (`defaultSection`): its title, whole over its tile's width (when wider, it runs over to
  /// the right, or to the left on the row's second column: `titleRunsLeft`), and 7 pt under it its tile, the grids'
  /// tiles' size; ⌘-hovering it shows ⌘P's keycaps on Passwords.
  final class DefaultSection: NSView {
    let title: SectionTitle
    let tile: ExtensionManagerTile
    /// Set by `DefaultsRow` from the section's column.
    var titleRunsLeft = false { didSet { if titleRunsLeft != oldValue { needsLayout = true } } }
    var hover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    init(title: SectionTitle, tile: ExtensionManagerTile) {
      self.title = title
      self.tile = tile
      super.init(frame: .zero)
      addSubview(title)
      addSubview(tile)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func height(tileWidth: CGFloat) -> CGFloat { title.height + 7 + tile.height(width: tileWidth) }

    override func layout() {
      super.layout()
      let w = bounds.width
      let natural = title.naturalWidth
      let tw = max(w, natural)
      title.frame = CGRect(x: titleRunsLeft && natural > w ? w - natural : 0, y: 0, width: tw, height: title.height)
      tile.frame = CGRect(x: 0, y: title.height + 7, width: w, height: tile.height(width: w))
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
    override func mouseEntered(with event: NSEvent) { hover?(true) }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hover?(false) }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { hover?(false) }
    }
  }

  /// "From folders on your Mac · 2" (`unpackedRow`): a `.dewPlain` button (no pressed look, the pointing hand), 34 pt tall, on the
  /// background highlighted (low) with 8 pt smooth corners, 12 pt in: the folder (body, secondary), 8 pt, the words
  /// (medium, taking the rest, on two lines in a narrow panel), how many aren't in Dew yet (semibold, secondary, while
  /// any), 8 pt, the chevron (caption bold, secondary). It opens the page.
  final class UnpackedRow: NSView {
    /// The first click into a window that isn't key (or with Dew behind) presses it.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    static let height: CGFloat = 34
    private let app: AppState
    private let system: ExtensionsSystem
    private let folder = StillLayer()
    private let chevron = StillLayer()
    private let title = wrappingLabel("From folders on your Mac", font: .systemFont(ofSize: 13, weight: .medium), lines: 2)
    private let count = wrappingLabel("", font: .systemFont(ofSize: 13, weight: .semibold), color: .secondaryLabelColor, lines: 1)
    private let toAdd: Int
    private var observation: StateObservation?
    /// The theme's background, read by `observation` (not in `layout()`).
    private var background: NSColor

    init(app: AppState, system: ExtensionsSystem) {
      self.app = app
      self.system = system
      toAdd = system.unpackedToAdd
      background = app.palette.background
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 8
      layer?.cornerCurve = .continuous
      for sub in [folder, chevron] { layer?.addSublayer(sub) }
      count.stringValue = "\(toAdd)"
      count.isHidden = toAdd == 0
      // The row's 34 pt fit two lines; a third is cut.
      title.lineBreakMode = .byWordWrapping
      title.cell?.truncatesLastVisibleLine = true
      // Its fill follows the theme (a palette change doesn't lay the row out again by itself).
      observation = StateObservation(value: { [weak self] in self?.app.palette.background }, changed: { [weak self] _ in
        guard let self else { return }
        self.background = self.app.palette.background
        self.needsLayout = true
      })
      for view in [title, count] { addSubview(view) }
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(toAdd > 0 ? "From folders on your Mac, \(toAdd) to add" : "From folders on your Mac")
      ViewAnchors.tag(self, "extensions.unpacked")
      Pointer.button(self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityPerformPress() -> Bool { system.openUnpackedExtensionsPage(); return true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { system.openUnpackedExtensionsPage() }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      layer?.backgroundColor = background.highlighted(.low).cgColor(in: appearance)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      var x: CGFloat = 12
      if let g = SymbolImages.image("folder.fill", pointSize: 13, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        g.apply(to: folder)
        folder.frame = CGRect(x: x, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
        x += g.size.width + 8
      }
      var right = bounds.width - 12
      if let g = SymbolImages.image("chevron.right", pointSize: 10, weight: .bold, color: .secondaryLabelColor, appearance: appearance, scale: scale) {
        g.apply(to: chevron)
        chevron.frame = CGRect(x: right - g.size.width, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height)
        right -= g.size.width + 8
      }
      CATransaction.commit()
      // The labels' cells draw 2 pt in from each side: their frames reach 2 pt past the text's edges.
      if !count.isHidden {
        let size = count.intrinsicContentSize
        count.frame = CGRect(x: right - size.width + 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
        right -= size.width - 4 + 8
      }
      let width = max(0, right - x)
      title.preferredMaxLayoutWidth = width
      let h = min(bounds.height, ceil(title.intrinsicContentSize.height))
      title.frame = CGRect(x: x - 2, y: (bounds.height - h) / 2, width: width + 4, height: h)
    }
  }

  /// A section's views stacked `spacing` apart, its ⌘-hover reported (`.cmdHover`).
  final class SectionGroup: NSView {
    let items: [NSView]
    let spacing: CGFloat
    var hover: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    init(_ items: [NSView], spacing: CGFloat) {
      self.items = items
      self.spacing = spacing
      super.init(frame: .zero)
      for item in items { addSubview(item) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    static func height(of item: NSView, width: CGFloat) -> CGFloat {
      if let zone = item as? DropZone { return zone.height(width: width) }
      if let title = item as? SectionTitle { return title.height }
      if let tile = item as? ExtensionManagerTile { return tile.height(width: width) }
      if let inset = item as? InsetView { return inset.height(width: width) }
      if item is UnpackedRow { return UnpackedRow.height }
      return item.fittingSize.height
    }

    private var shown: [NSView] { items.filter { !$0.isHidden } }

    func height(width: CGFloat) -> CGFloat {
      shown.reduce(0) { $0 + Self.height(of: $1, width: width) } + CGFloat(max(0, shown.count - 1)) * spacing
    }

    override func layout() {
      super.layout()
      var y: CGFloat = 0
      for item in shown {
        let h = Self.height(of: item, width: bounds.width)
        item.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
        y += h + spacing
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
    override func mouseEntered(with event: NSEvent) { hover?(true) }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hover?(false) }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { hover?(false) }
    }
  }

  /// A section's heading (`ExtensionSectionTitle`): its icon (title 2, secondary, scaled, in a 22 pt tall row so titles
  /// side by side line up), 8 pt, its title (medium, secondary, one line), and 16 pt key caps while ⌘-hovered; 20 pt above,
  /// 10 pt in.
  final class SectionTitle: NSView {
    private let app: AppState
    private let icon: String?
    private let scale: CGFloat
    private let glyph = StillLayer()
    private let label: NSTextField
    var keys: [String] = [] { didSet { if keys != oldValue { needsLayout = true } } }
    private var caps: [CALayer] = []
    /// The theme's colours for the key caps (read by `paletteObservation`, not in `layout()`).
    private var colors: PaletteColors
    private var paletteObservation: StateObservation?

    init(app: AppState, title: String, icon: String? = nil, scale: CGFloat = 1) {
      self.app = app
      colors = PaletteColors(app.palette)
      self.icon = icon
      self.scale = scale
      label = wrappingLabel(title, font: .systemFont(ofSize: 13, weight: .medium), color: .secondaryLabelColor, lines: 1)
      super.init(frame: .zero)
      wantsLayer = true
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "transform": NSNull()]
      layer?.addSublayer(glyph)
      addSubview(label)
      ViewAnchors.tag(label, "extension.sectionTitle.\(title)")
      paletteObservation = PaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
        guard let self else { return }
        self.colors = colors
        if !self.keys.isEmpty { self.needsLayout = true }
      }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var height: CGFloat { 20 + max(ceil(label.intrinsicContentSize.height), 22, keys.isEmpty ? 0 : 16) }

    /// The row's whole width without key caps (`.fixedSize()`): 10 pt in, the icon, 8 pt, the title.
    var naturalWidth: CGFloat {
      var w: CGFloat = 10
      if let icon, let drawn = IconGlyph.draw(.symbol(icon), .init(color: .secondaryLabelColor, fontSize: 17, size: 22, height: 22), cache: nil,
                                                  offline: true, appearance: effectiveAppearance, scale: 2) {
        w += drawn.frame.width + 8
      }
      return ceil(w + label.intrinsicContentSize.width - 4)
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      let rowTop: CGFloat = 20
      let rowHeight = bounds.height - rowTop
      var x: CGFloat = 10
      if let icon, let drawn = IconGlyph.draw(.symbol(icon), .init(color: .secondaryLabelColor, fontSize: 17, size: 22, height: 22), cache: nil,
                                                  offline: true, appearance: appearance, scale: scale) {
        drawn.apply(to: glyph)
        glyph.contentsScale = scale
        glyph.setAffineTransform(.identity)
        glyph.frame = drawn.frame.offsetBy(dx: x, dy: rowTop + (rowHeight - 22) / 2)
        // `.scaleEffect(scale)`: about its centre, not changing its room.
        glyph.setAffineTransform(CGAffineTransform(scaleX: self.scale, y: self.scale))
        x += drawn.frame.width + 8
      } else {
        glyph.contents = nil
      }
      let l = label.intrinsicContentSize
      // The cell keeps 2 pt each side of its words (`naturalWidth` ends at the words): the label starts 2 pt early and,
      // when the words fit the row, ends 2 pt past it, or a title just its row's width is cut ("Ad bloc…"). Words that
      // don't fit are cut 4 pt inside the row, as before.
      let fits = x + l.width - 4 <= bounds.width
      label.frame = CGRect(x: x - 2, y: rowTop + (rowHeight - l.height) / 2, width: fits ? l.width : min(l.width, bounds.width - x),
                           height: l.height)
      x += l.width - 4 + 8
      for cap in caps { cap.removeFromSuperlayer() }
      caps = []
      if !keys.isEmpty, let host = layer {
        // The tips' glass keys (`HintGlassKey`, design rule K16: never the accent), 16 pt faces 4 pt apart, in macOS's order (⌥⌘←),
        // their face centred on the row less the side's room under it.
        let more = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let drawn = ShortcutModifiers.menuOrdered(keys).compactMap { HintGlassKey.drawn($0, height: 16, more: more, appearance: appearance, scale: scale) }
        _ = Keycap.place(drawn, in: &caps, parent: host, x: x, midY: rowTop + (rowHeight - HintGlassKey.travel) / 2, scale: scale, spacing: 4)
      }
    }
  }

  /// A drop zone (`dropZone`): its tiles, and under them (or alone, when empty and tinted) the zone's line (body, medium,
  /// centred; in the zone's colour a step up, or secondary); at least 60 pt; the colour at 10 % while a tile is over it or it's
  /// empty, a 4 pt edge in it while a dragged tile is over it, r5.
  final class DropZone: NSView {
    let target: DropTarget
    private let app: AppState
    private let color: NSColor
    private let isEmpty: Bool
    private let idleText: String
    private let dropText: String
    private let tintWhenIdle: Bool
    private let content: TileGrid?
    private let line = wrappingLabel("", font: .systemFont(ofSize: 13, weight: .medium), alignment: .center)
    private let edge = StillShapeLayer()
    /// The disabled zone while empty: a clear 60 pt drop area only, until a tile is over it.
    var bareWhenIdle = false { didSet { needsLayout = true } }
    private var bare: Bool { bareWhenIdle && !over }
    var over = false { didSet { if over != oldValue { needsLayout = true } } }
    var dragging = false { didSet { if dragging != oldValue { needsLayout = true } } }
    var entered: ((DropTarget) -> Void)?
    var exited: ((DropTarget) -> Void)?
    var dropped: ((DropTarget, String) -> Void)?

    init(app: AppState, target: DropTarget, color: NSColor, isEmpty: Bool, idleText: String, dropText: String, tintWhenIdle: Bool = true,
         content: TileGrid?) {
      self.app = app
      self.target = target
      self.color = color
      self.isEmpty = isEmpty
      self.idleText = idleText
      self.dropText = dropText
      self.tintWhenIdle = tintWhenIdle
      self.content = content
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 5
      layer?.cornerCurve = .continuous
      layer?.masksToBounds = true
      edge.fillColor = nil
      edge.actions = ["path": NSNull(), "lineWidth": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(edge)
      if let content, !isEmpty { addSubview(content) }
      addSubview(line)
      // Pointer action: extension-drag
      registerForDraggedTypes([.string])
      ViewAnchors.tag(self, "extension.section.\(target)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var showsLine: Bool { !bare && (over || (isEmpty && tintWhenIdle)) }

    private func lineHeight(_ width: CGFloat) -> CGFloat {
      line.stringValue = dragging && over ? dropText : idleText
      line.preferredMaxLayoutWidth = max(0, width - 30)
      return ceil(line.intrinsicContentSize.height)
    }

    func height(width: CGFloat) -> CGFloat {
      guard !bare else { return 60 }
      var h: CGFloat = 0
      if !isEmpty, let content { h += content.height(width: width) }
      if showsLine { h += lineHeight(width) + (isEmpty ? 0 : 10) }
      return max(60, h)
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let tinted = !bare && (over || (isEmpty && tintWhenIdle))
      layer?.backgroundColor = tinted ? color.opacity(0.1).cgColor(in: appearance) : nil
      edge.frame = bounds
      edge.path = Shapes.continuous(bounds, radius: 5)
      edge.lineWidth = dragging && over ? 4 : 0
      edge.strokeColor = color.cgColor(in: appearance)
      var stack: CGFloat = 0
      let ch = !isEmpty ? content?.height(width: bounds.width) ?? 0 : 0
      let lh = showsLine ? lineHeight(bounds.width) + (isEmpty ? 0 : 10) : 0
      stack = ch + lh
      var y = ((bounds.height - stack) / 2).rounded()
      if !isEmpty, let content {
        content.frame = CGRect(x: 0, y: y, width: bounds.width, height: ch)
        y += ch
      }
      line.isHidden = !showsLine
      if showsLine {
        line.textColor = color == .secondaryLabelColor ? .secondaryLabelColor : color.highlighted(.mild)
        line.frame = CGRect(x: 15 - 2, y: y, width: bounds.width - 30 + 4, height: lineHeight(bounds.width))
      }
    }

    // `.onDrop(of: [.plainText, .utf8PlainText])`.
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      entered?(target)
      return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .move }

    override func draggingExited(_ sender: NSDraggingInfo?) { exited?(target) }

    // Pointer action: extension-drag
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard let id = sender.draggingPasteboard.string(forType: .string) else { return false }
      let target = target
      let dropped = dropped
      DispatchQueue.main.async { dropped?(target, id) }
      return true
    }
  }

  /// `LazyVGrid(columns: count × .fixed(width), spacing: 8, alignment: .leading)` with 1 pt around it: `tileColumns` of
  /// the room inside the padding, 8 pt apart both ways, each row as tall as its tallest tile. Desaturated (20 %) for the
  /// disabled zone: `.grayscale(0.8)` baked into each tile's colours (no Core Image filter on a layer at rest).
  final class TileGrid: NSView {
    let tiles: [ExtensionManagerTile]
    var desaturated = false {
      didSet { for tile in tiles { tile.grayscale = desaturated ? 0.8 : 0 } }
    }

    init(_ tiles: [ExtensionManagerTile]) {
      self.tiles = tiles
      super.init(frame: .zero)
      for tile in tiles { addSubview(tile) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private func columns(_ width: CGFloat) -> (count: Int, width: CGFloat) { ExtensionsManager.tileColumns(width: width - 2) }

    private func rowHeights(_ width: CGFloat) -> [CGFloat] {
      let c = columns(width)
      return stride(from: 0, to: tiles.count, by: c.count).map { start in
        tiles[start..<min(start + c.count, tiles.count)].map { $0.height(width: c.width) }.max() ?? 0
      }
    }

    func height(width: CGFloat) -> CGFloat {
      let rows = rowHeights(width)
      return rows.reduce(0, +) + CGFloat(max(0, rows.count - 1)) * ExtensionsManager.tileSpacing + 2
    }

    override func layout() {
      super.layout()
      let c = columns(bounds.width)
      let rows = rowHeights(bounds.width)
      let gap = ExtensionsManager.tileSpacing
      var y: CGFloat = 1
      for (row, h) in rows.enumerated() {
        for column in 0..<c.count {
          let index = row * c.count + column
          guard index < tiles.count else { break }
          tiles[index].frame = CGRect(x: 1 + CGFloat(column) * (c.width + gap), y: y, width: c.width, height: h)
        }
        y += h + gap
      }
    }
  }
}

/// A view `horizontal` points in from each side (a wrapping label).
@MainActor
final class InsetView: NSView {
  private let inner: NSView
  private let horizontal: CGFloat

  init(_ inner: NSView, horizontal: CGFloat) {
    self.inner = inner
    self.horizontal = horizontal
    super.init(frame: .zero)
    addSubview(inner)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat {
    if let label = inner as? NSTextField {
      label.preferredMaxLayoutWidth = max(0, width - horizontal * 2)
      return ceil(label.intrinsicContentSize.height)
    }
    return inner.fittingSize.height
  }

  override func layout() {
    super.layout()
    inner.frame = CGRect(x: horizontal - 2, y: 0, width: max(0, bounds.width - horizontal * 2 + 4), height: bounds.height)
  }
}

/// SF Pro Rounded (`.system(_, design: .rounded)`).
enum RoundedFonts {
  static func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
    let base = NSFont.systemFont(ofSize: size, weight: weight)
    guard let descriptor = base.fontDescriptor.withDesign(.rounded) else { return base }
    return NSFont(descriptor: descriptor, size: size) ?? base
  }
}

/// A manager tile (`ExtensionManagerTile`): the icon (30 pt, 14 pt down), the name (callout,
/// medium, centred, two lines' room in every tile so all tiles are one height) and, for one Chrome turned off until its
/// new permissions are accepted, "Needs your OK" (caption, medium, orange), or for one that can control pages
/// (`ExtensionDebuggers.canDebug`) while it controls one or is stopped, "Controls a page" / "Controls 2 pages" / "Stopped"
/// (caption, medium, secondary), 6 pt apart, 8 pt in and 10 pt above and below;
/// the panel colour a step up at 40 %, 80 % while hovered (r8). A click opens its popup (a disabled tile is turned on in
/// this workspace; one needing approval opens Dew's prompt); the pin in the tile's top right corner (12 pt semibold in a 22
/// pt square, 3 pt in; an unpinned one faint, more so while the tile is hovered) pins it to the title row; a right click:
/// its menu. Drag it to another zone.
@MainActor
final class ExtensionManagerTile: NSView, NSDraggingSource {
  /// The first click into a window that isn't key (or with Dew behind) presses it.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let app: AppState
  private let system: ExtensionsSystem
  private let info: ExtensionInfo
  private let scope: ExtensionScope
  private let workspaceID: UUID?
  private let draggable: Bool
  var dragBegan: (() -> Void)?
  private let icon: ExtensionIcon
  private let name: NSTextField
  private let needs = wrappingLabel("Needs your OK", font: .systemFont(ofSize: 10, weight: .medium), color: .systemOrange, alignment: .center, lines: 1)
  /// What it's doing to pages, for one that can control them (`ExtensionDebuggers.status(of:)`), read as the tile is made:
  /// the panel is made again when it changes. It takes "Needs your OK"'s place, which an extension Chrome turned off
  /// never shows at the same time.
  private let controlling = wrappingLabel("", font: .systemFont(ofSize: 10, weight: .medium), color: .secondaryLabelColor, alignment: .center, lines: 1)
  private let pin = ModalGlyphButton(symbol: "pin.fill", pointSize: 12, weight: .semibold)
  private var hovered = false
  private var pinHovered = false
  private var tracking: NSTrackingArea?
  private var mouseDownAt: NSPoint?
  private var observation: StateObservation?
  /// Whether it's pinned and the theme's colours, read by `observation` (not in `layout()`).
  private var look = Look()
  /// The Disabled zone's `.grayscale(0.8)`: its icon, its hover fill and "Needs your OK" drawn greyed.
  var grayscale: CGFloat = 0 {
    didSet {
      guard grayscale != oldValue else { return }
      icon.grayscale = grayscale
      needsLayout = true
    }
  }

  /// The tile's look, which Downloads' rows share: r8, the panel colour a step up at 40 %, 80 % while hovered.
  static let cornerRadius: CGFloat = 8
  static func fill(on background: NSColor, hovered: Bool) -> NSColor { background.highlighted(.low).opacity(hovered ? 0.8 : 0.4) }

  private struct Look: Equatable {
    var pinned = false
    var background: NSColor = .staticBackground
    var accent: NSColor = .accentMain
  }

  init(app: AppState, system: ExtensionsSystem, info: ExtensionInfo, scope: ExtensionScope, workspaceID: UUID?, draggable: Bool) {
    self.app = app
    self.system = system
    self.info = info
    self.scope = scope
    self.workspaceID = workspaceID
    self.draggable = draggable
    icon = ExtensionIcon(system: system, id: info.id, size: 30)
    name = wrappingLabel(info.name, font: Self.nameFont, alignment: .center, lines: 2)
    super.init(frame: .zero)
    wantsLayer = true
    name.cell?.truncatesLastVisibleLine = true
    layer?.cornerRadius = Self.cornerRadius
    layer?.cornerCurve = .continuous
    for view in [icon, name, needs] as [NSView] { addSubview(view) }
    needs.isHidden = !info.needsPermissionApproval
    if info.needsPermissionApproval { ViewAnchors.tag(needs, "extension.tile.needsPermissions.\(info.id)") }
    if !info.needsPermissionApproval, let text = Self.controllingText(info) {
      controlling.stringValue = text
      addSubview(controlling)
      ViewAnchors.tag(controlling, "extension.tile.controlling.\(info.id)")
    }
    if scope != .disabled {
      pin.action = { [weak self] in
        guard let self else { return }
        self.system.model.setPinned(info.id, in: workspaceID, pinned: !self.isPinned)
      }
      pin.style = .plain
      addSubview(pin)
      ViewAnchors.tag(pin, "extension.tile.pin.\(info.id)")
    }
    ViewAnchors.tag(self, "extension.tile.\(info.id)")
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(info.name)
    observation = StateObservation(value: { [weak self] in self?.readLook() }, changed: { [weak self] _ in
      guard let self else { return }
      self.look = self.readLook()
      self.needsLayout = true
    })
    look = readLook()
  }

  private func readLook() -> Look {
    Look(pinned: system.model.isPinned(info.id, in: workspaceID), background: app.palette.background, accent: app.palette.accent)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var isPinned: Bool { system.model.isPinned(info.id, in: workspaceID) }

  /// The status line of an extension that can control pages: nil for one that can't, or that neither controls a page
  /// nor is stopped.
  static func controllingText(_ info: ExtensionInfo) -> String? {
    guard ExtensionDebuggers.canDebug(info), let status = ExtensionDebuggers.shared.status(of: info.id) else { return nil }
    switch status {
    case .stopped: return "Stopped"
    case .controls(let pages): return pages == 1 ? "Controls a page" : "Controls \(pages) pages"
    }
  }

  /// The status line under the name: "Needs your OK" or what it's doing to pages.
  private var statusLine: NSTextField? { !needs.isHidden ? needs : controlling.superview != nil ? controlling : nil }

  /// `.font(.callout).fontWeight(.medium)`.
  private static let nameFont = NSFont.systemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: .medium)

  /// `.lineLimit(2, reservesSpace: true)`: two lines' room, whatever the name.
  private static let nameRoom: CGFloat = {
    let probe = wrappingLabel("X\nX", font: nameFont, alignment: .center, lines: 2)
    return ceil(probe.intrinsicContentSize.height)
  }()

  /// Whether the name fits on one line in the tile less 16 pt (8 pt each side), by its bare width (a line may run half
  /// a point past). AppKit's wrapping field decides it with its own insets, and they differ between measuring and
  /// drawing: measured at the tile less 16, "Grammar Helper" (about 95.5 pt) broke onto two lines in a 115 pt tile, and
  /// in a field 4 pt wider it measured one line but drew "Grammar Help…", where it fits whole on one line.
  private func fitsOneLine(_ width: CGFloat) -> Bool { nameWidth <= width - 16 + 0.5 }

  /// The name's width on one line, rounded up to the pixel (2x).
  private lazy var nameWidth: CGFloat = ceil(NSAttributedString(string: info.name, attributes: [.font: Self.nameFont]).size().width * 2) / 2

  /// One line: the field held to one line and given the tile less 2 pt a side (centred, so the words sit in the middle,
  /// with the wrapping field's own insets well clear). Two: the field wraps at the tile less 16 (with the cell's 2 pt
  /// either side), where "uBlock Origin Lite" breaks onto its second line.
  private func nameHeight(_ width: CGFloat) -> CGFloat {
    let one = fitsOneLine(width)
    name.maximumNumberOfLines = one ? 1 : 2
    name.preferredMaxLayoutWidth = one ? max(0, width - 4) : max(0, width - 16)
    return max(Self.nameRoom, ceil(name.intrinsicContentSize.height))
  }

  /// 6 pt between each of the icon, the name, "Needs your OK" and the closing `Spacer(minLength: 0)` (the VStack's spacing
  /// counts before the Spacer too), 10 pt above and below.
  func height(width: CGFloat) -> CGFloat {
    10 + 4 + 30 + 6 + nameHeight(width) + (statusLine.map { 6 + ceil($0.intrinsicContentSize.height) } ?? 0) + 6 + 10
  }

  private var pinTip: ToolTip?

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let fill = Self.fill(on: look.background, hovered: hovered)
    layer?.backgroundColor = Grayscale.color(fill, amount: grayscale, appearance: appearance).cgColor(in: appearance)
    needs.textColor = Grayscale.color(.systemOrange, amount: grayscale, appearance: appearance)
    controlling.textColor = Grayscale.color(.secondaryLabelColor, amount: grayscale, appearance: appearance)
    // Top down, the room left under them (`Spacer(minLength: 0)` last).
    var y: CGFloat = 10 + 4
    icon.frame = CGRect(x: (bounds.width - 30) / 2, y: y, width: 30, height: 30)
    y += 30 + 6
    let room = nameHeight(bounds.width)
    let n = min(room, ceil(name.intrinsicContentSize.height))
    name.frame = fitsOneLine(bounds.width) ? CGRect(x: 2, y: y, width: max(0, bounds.width - 4), height: n)
      : CGRect(x: 8 - 2, y: y, width: bounds.width - 16 + 4, height: n)
    y += room
    if let line = statusLine {
      line.frame = CGRect(x: 8 - 2, y: y + 6, width: bounds.width - 16 + 4, height: ceil(line.intrinsicContentSize.height))
    }
    if pin.superview != nil {
      let pinned = look.pinned
      pin.show(symbol: "pin.fill", color: pinned ? look.accent.opacity(pinHovered ? 0.7 : 1)
               : NSColor.secondaryLabelColor.opacity(pinHovered ? 0.6 : hovered ? 0.3 : 0.12))
      if pinTip == nil { pinTip = ToolTip(on: pin, app: app, text: { [weak self] in self?.isPinned == true ? "Unpin" : "Pin to top bar" }) }
      pin.setAccessibilityLabel(pinned ? "Unpin \(info.name)" : "Pin \(info.name)")
      pin.frame = CGRect(x: bounds.width - 3 - 22, y: 3, width: 22, height: 22)
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovered = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovered = false; pinHovered = false; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseMoved(with event: NSEvent) {
    let over = pin.superview != nil && pin.frame.contains(convert(event.locationInWindow, from: nil))
    if over != pinHovered { pinHovered = over; needsLayout = true }
  }

  // Pointer action: extension-drag
  override func mouseDown(with event: NSEvent) { mouseDownAt = event.locationInWindow }

  // Pointer action: extension-drag
  override func mouseDragged(with event: NSEvent) {
    guard draggable, let start = mouseDownAt else { return }
    let p = event.locationInWindow
    guard hypot(p.x - start.x, p.y - start.y) > 3 else { return }
    mouseDownAt = nil
    // `.onDrag { NSItemProvider(object: info.id as NSString) }`.
    let item = NSDraggingItem(pasteboardWriter: info.id as NSString)
    let image = NSImage(size: bounds.size)
    // The dragged picture is the tile in its colours, without the zone's grey.
    let grey = grayscale
    grayscale = 0
    layoutSubtreeIfNeeded()
    if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
      cacheDisplay(in: bounds, to: rep)
      image.addRepresentation(rep)
    }
    grayscale = grey
    item.setDraggingFrame(bounds, contents: image)
    dragBegan?()
    // Pointer action: extension-drag
    beginDraggingSession(with: [item], event: event, source: self)
  }

  // Pointer action: extension-drag
  override func mouseUp(with event: NSEvent) {
    defer { mouseDownAt = nil }
    guard mouseDownAt != nil, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    click()
  }

  override func accessibilityPerformPress() -> Bool { click(); return true }

  private func click() {
    let model = system.model
    if info.needsPermissionApproval {
      system.reviewNewPermissions(info.id, activate: scope == .disabled)
    } else if scope == .disabled, let workspaceID {
      model.enableInWorkspace(info.id, workspace: workspaceID)
      Task { await model.syncChromeEnabledState(for: workspaceID) }
    } else {
      system.togglePopup(info.id)
    }
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .move }

  /// `ExtensionTileMenu`.
  // Pointer action: extension-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    let model = system.model
    let system = system
    let info = info
    let workspaceID = workspaceID
    let enabled = scope != .disabled
    let global = scope == .global
    var items: [DewMenuItem] = []
    if info.needsPermissionApproval {
      items.append(.button("Allow new permissions") { [scope] in system.reviewNewPermissions(info.id, activate: scope == .disabled) })
      items.append(.divider)
    }
    if enabled {
      items.append(.button("Options", enabled: info.optionsURL != nil) { system.openOptions(info.id) })
      items.append(.divider)
      let pinned = model.isPinned(info.id, in: workspaceID)
      items.append(.button("Pin to top bar", checked: pinned) { model.setPinned(info.id, in: workspaceID, pinned: !pinned) })
    }
    if !global || !enabled {
      items.append(.button("Activate in all workspaces") {
        model.move(info.id, to: .global, from: workspaceID)
        Task { await model.syncChromeEnabledState(for: workspaceID) }
      })
    }
    if global || !enabled, let workspaceID {
      items.append(.button(system.workspaceLabel(workspaceID).map { "Activate only in \($0)" } ?? "Activate only in this workspace") {
        model.move(info.id, to: .workspace(workspaceID), from: workspaceID)
        Task { await model.syncChromeEnabledState(for: workspaceID) }
      })
    }
    // An extension the person loaded from a folder, not a password manager: agents may debug it while this is on
    // (`AgentDebugExtensions`). The person's alone: a click from `dew` is refused.
    if model.canLetAgentsDebug(info.id) {
      let on = model.letsAgentsDebug(info.id)
      items.append(.divider)
      items.append(.button("Let agents debug", checked: on) {
        if AgentInput.refuse(AgentDebugExtensions.personOnly) { return }
        model.setLetsAgentsDebug(info.id, !on)
      })
    }
    // One that can control pages, while it controls one or is stopped (`ExtensionDebuggers`): every other extension's
    // menu stays as it is.
    if ExtensionDebuggers.canDebug(info), let status = ExtensionDebuggers.shared.status(of: info.id) {
      let debuggers = ExtensionDebuggers.shared
      items.append(.divider)
      switch status {
      case .stopped: items.append(.button("Resume controlling pages") { debuggers.resume(info.id) })
      case .controls: items.append(.button("Stop controlling pages") { debuggers.stop(info.id) })
      }
    }
    items.append(.divider)
    if enabled { items.append(.button("Disable") { system.disable(info.id) }) }
    items.append(.button("Uninstall") { system.uninstall(info.id) })
    items.append(.divider)
    items.append(.button("Check for updates") {
      Task {
        await model.controller.refresh()
        system.context.showToast(ToastRequest(title: "Already up to date!", subtitle: "\(info.name) \(info.version)", icon: "checkmark.circle.fill",
                                              importance: .critical, sentiment: .positive))
      }
    })
    // `Text("Version: …")` in a menu: shown, not chosen.
    items.append(.button("Version: \(info.version)", enabled: false) {})
    return Menus.menu(items)
  }
}
