import AppKit
import DewCore

// The cards at a window's top right (Content/Feedback/NeedsYouCornerLayer.swift's `NeedsYouCornerLayer`, `NeedsYouLayerRoot`
// and `NeedsYouCornerView`, in AppKit and Core Animation): the
// window's own page questions moved there (a site's permission, camera, opening an app, a device, files, an agent's box)
// and the needs-you cards, one look, in a layer of the root above the page questions' and under the command
// modals and the not-key dim, as the twin's toast layer is (`ToastHostingView`): a card's change lays out only this layer.
// It takes clicks and hover only inside the cards' frames, so a page under it gets every click beside them and none
// through them.

/// A window's corner layer (`NeedsYouCornerLayer.install`'s hosting view): the column for this window's host, placed in
/// the shell's geometry as today's root works it out (`NeedsYouLayerRoot`), and given way when something centred is up
///. Made on demand (`MainWindowController.ensureOverlayLayer(.corner)`), in the root.
@MainActor
final class TwinNeedsYouLayer: NSView {
  private let app: AppState
  let column: TwinNeedsYouColumn
  private var observation: TwinObservation?
  private var size: CGSize = .zero

  /// What the layer places the column from, compared as a whole.
  private struct Inputs: Equatable {
    var area: CGRect
    var avoiding: [CGRect]
    var yields: Bool
    var namesPages: Bool
  }

  init(app: AppState) {
    self.app = app
    let needsYou = app.services.needsYou
    column = TwinNeedsYouColumn(app: app, host: needsYou.host(of: app), presenter: app.modals, width: NeedsYouPlacement.width)
    super.init(frame: .zero)
    wantsLayer = true
    column.slides = true
    addSubview(column)
    needsYou.cornerLayers.add(self)
    observation = TwinObservation(value: { [weak self] in self?.inputs() }, changed: { [weak self] _ in self?.apply() })
    apply()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The root's size: a resize moves the column at once.
  func place(size: CGSize) {
    let frame = CGRect(origin: .zero, size: size)
    if self.frame != frame { self.frame = frame }
    guard size != self.size else { return }
    self.size = size
    apply()
  }

  /// The shell's geometry worked out as the root does, and the corner where the cards go: below the top bar, 12
  /// from the pages' trailing edge (the side page's too when it is one), clamped above any composer it would cover.
  private func inputs() -> Inputs {
    let size = self.size.width > 0 ? self.size : bounds.size
    let geometry = ShellGeometry(ShellGeometry.Input(app: app, size: size))
    // The right card is a page (split view: the cards sit at the window's corner), not Dew Agent's chat or another panel.
    let sidePage = !app.rightPanel.showing || app.rightPanel.sideViewType == .sideWebView || app.rightPanel.sideViewType == .home
    let pages = sidePage ? geometry.mainCard.union(geometry.sideCard ?? geometry.mainCard) : geometry.mainCard
    let needsYou = app.services.needsYou
    return Inputs(area: NeedsYouPlacement.column(window: size, topBar: geometry.topBar, pages: pages),
                  avoiding: ToastPlacement.areas(Array(app.toastAvoids.values)),
                  // A centred card, the command bar's modals, the sign-in card or setup: the corner gives way.
                  yields: needsYou.yields(needsYou.host(of: app)), namesPages: app.displayedSecondaryTab != nil)
  }

  private func apply() {
    let now = inputs()
    column.frame = CGRect(origin: .zero, size: size.width > 0 ? size : bounds.size)
    column.place(area: now.area, width: NeedsYouPlacement.width, avoiding: now.avoiding)
    column.set(yields: now.yields, namesPages: now.namesPages)
    TwinNeedsYouColumn.log("layer inputs: area \(now.area) yields \(now.yields) size \(size)")
  }

  override func layout() {
    super.layout()
    column.frame = bounds
  }

  /// Only the cards and "+N more", where they're drawn; never the layer itself.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard column.takesPoint(convert(local, to: column)) else { return nil }
    let hit = super.hitTest(point)
    return hit === self || hit === column ? nil : hit
  }

  /// The corner layer in `view`'s tree, if it has one (tests).
  static func find(in view: NSView) -> TwinNeedsYouLayer? {
    if let layer = view as? TwinNeedsYouLayer { return layer }
    for subview in view.subviews {
      if let layer = find(in: subview) { return layer }
    }
    return nil
  }
}

/// The cards for one host (a window's layer, or a mini-window's page, `TwinMiniWindowRoot`): its own page questions first,
/// then the needs-you cards, newest on top within each; at most 3, 8 apart, fewer when they don't fit the room, the rest
/// behind "+N more", which opens them inside the room there is, scrolling. Takes the pointer only on the cards and
/// "+N more" it shows (G). A card that came up or moved waits its guard again (C).
@MainActor
final class TwinNeedsYouColumn: NSView {
  private let app: AppState
  let host: NeedsYou.Host
  private weak var presenter: ModalPresenter?
  private var width: CGFloat
  /// The window's layer slides the cards in from past its trailing edge when the first comes up.
  var slides = false

  private var area: CGRect = .zero
  private var avoiding: [CGRect] = []
  private var yields = false
  private var namesPages = false

  private let scroll = NSScrollView()
  private let document = TwinCornerWell.Flipped()
  private var cards: [String: TwinCornerCard] = [:]
  /// What each card was made for (`signature`): a card made again when it changes.
  private var made: [String: String] = [:]
  private var order: [String] = []
  private var expanded = false
  private let more: TwinNeedsYouMoreRow
  private var observation: TwinObservation?
  private var shownIDs: [String] = []
  /// Each shown card's top-left corner in the column as last laid out: one that moved waits its guard again.
  private var origins: [String: CGPoint] = [:]
  /// The frames that take clicks, in the column's coordinates (top-left origin).
  private(set) var rects: [CGRect] = []

  static let gap = NeedsYouPlacement.gap
  static let shownAtOnce = 3
  /// "+N more" with the gap above it.
  static let moreRowHeight: CGFloat = 36
  /// The emboss shadow's reach past a card's trailing and bottom edges (design rule S7).
  static let shadowReach = EmbossMetrics.shadowReach
  private static let slideKey = "dew.needsYou.slide"

  init(app: AppState, host: NeedsYou.Host, presenter: ModalPresenter?, width: CGFloat) {
    self.app = app
    self.host = host
    self.presenter = presenter
    self.width = width
    more = TwinNeedsYouMoreRow(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.verticalScrollElasticity = .none
    scroll.horizontalScrollElasticity = .none
    scroll.documentView = document
    scroll.contentView.postsBoundsChangedNotifications = true
    scroll.isHidden = true
    addSubview(scroll)
    document.addSubview(more)
    more.toggle = { [weak self] in
      guard let self, !AgentInput.refuse(NeedsYou.onlyYouAnswer) else { return }
      self.expanded.toggle()
      self.relayout()
    }
    // The column scrolled: its cards moved (their guards, the click areas). Unregistered with the column itself.
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    observation = TwinObservation(value: { [weak self] in self?.signature() ?? [] }, changed: { [weak self] _ in self?.relayout() })
    relayout()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  @objc private func scrolled() { reportFrames() }

  override var isFlipped: Bool { true }

  /// Where the column's top-right corner sits and how low it may reach (top-left origin, the column's coordinates), how
  /// wide its cards are, and what it keeps clear of: laid out again, nothing made (a layout pass may call it).
  func place(area: CGRect, width: CGFloat, avoiding: [CGRect]) {
    guard area != self.area || width != self.width || avoiding != self.avoiding else { return }
    self.area = area
    self.width = width
    self.avoiding = avoiding
    needsLayout = true
  }

  /// Whether something centred is up (nothing shows), and whether two pages show side by side (each page card names
  /// its page): the cards worked out again (never from a layout pass).
  func set(yields: Bool, namesPages: Bool) {
    guard yields != self.yields || namesPages != self.namesPages else { return }
    let reworded = namesPages != self.namesPages
    self.yields = yields
    self.namesPages = namesPages
    if reworded { made = made.filter { !$0.key.hasPrefix("page.") } }
    relayout()
  }

  /// One card in the column: a page's question, or a needs-you card.
  private struct Item {
    let id: String
    var page: ModalPresenter.Modal?
    var entry: NeedsYou.Entry?
  }

  private var needsYou: NeedsYou { app.services.needsYou }

  private func items() -> [Item] {
    // Read whether or not it yields: the column's observation tracks what this reads, and a pass that read nothing
    // (given way to a centred card) would leave it watching nothing once the centred card went.
    let pages = (presenter?.corner ?? []).reversed().map { Item(id: TwinCornerCards.pageGuardID($0), page: $0) }
    let all = pages + needsYou.cards(for: host).map { Item(id: $0.id, entry: $0) }
    return yields ? [] : all
  }

  /// What a card is made for: its question or ask, and what its answers are drawn from (the live ask behind it).
  private func signature(_ item: Item) -> String {
    if let modal = item.page { return "page|\(modal.id)" }
    guard let entry = item.entry else { return "" }
    var parts = ["\(entry)"]
    if let modal = needsYou.heldModal(entry) { parts.append("held \(modal.id)") }
    if let ask = needsYou.agentAsk(entry) { parts.append("ask \(ask.id)") }
    parts += needsYou.pageAskSignature(entry)
    parts += AppExtras.needsYouAgents?.cardSignature(entry, needsYou: needsYou) ?? []
    return parts.joined(separator: "|")
  }

  /// What the column shows, compared as a whole (an observation fires on every write of what it read).
  private func signature() -> [String] {
    items().map { "\($0.id)#\(signature($0))" } + ["\(yields)"]
  }

  /// The cards worked out again: made for what changed, measured, placed, and their click areas reported.
  func relayout() {
    let all = items()
    let ids = all.map(\.id)
    // Made for what changed; gone for what went.
    for item in all {
      let sig = signature(item)
      if cards[item.id] == nil || made[item.id] != sig {
        cards[item.id]?.removeFromSuperview()
        let card: TwinCornerCard?
        if let modal = item.page, let presenter {
          card = TwinCornerCards.page(app: app, modal: modal, presenter: presenter, host: host, namesPage: namesPages)
        } else if let entry = item.entry {
          card = TwinCornerCards.needsYou(app: app, entry: entry, host: host)
        } else {
          card = nil
        }
        if let card {
          document.addSubview(card)
          cards[item.id] = card
          made[item.id] = sig
        }
      }
    }
    for (id, card) in cards where !ids.contains(id) {
      card.removeFromSuperview()
      cards[id] = nil
      made[id] = nil
    }
    if ids.count <= Self.shownAtOnce { expanded = false }
    order = ids
    // A card that came up or moved (another on top, the list reordered, another window) waits its guard again (C): at
    // once, as the list changes, not at the next layout pass (a window the display cycle skips still guards).
    notePlaced(shownNow().shown)
    Self.log("relayout \(host) (needsYou's \(String(describing: needsYou.host))): \(ids) yields \(yields) area \(area) width \(width); corner \(presenter?.corner.count ?? -1), entries \(needsYou.entries.map(\.id))")
    needsLayout = true
  }

  /// `DEW_CORNER_LOG=1`: what the column does, to stderr (diagnosing the AppKit port; off by default).
  private static let logs = ProcessInfo.processInfo.environment["DEW_CORNER_LOG"] == "1"
  static func log(_ line: @autoclosure () -> String) {
    guard logs else { return }
    FileHandle.standardError.write(Data("[corner] \(line())\n".utf8))
  }

  /// Which cards show now, at their measured heights: at most 3, fewer when they don't fit the room.
  private func shownNow() -> (shown: [String], heights: [CGFloat], fitting: Int) {
    let heights = order.map { cards[$0]?.height(width: width) ?? 0 }
    let fitting = NeedsYouPlacement.shownCount(heights: Array(heights.prefix(Self.shownAtOnce)).map { Optional($0) }, total: order.count,
                                               room: limit - Self.shadowReach, most: Self.shownAtOnce, moreRow: Self.moreRowHeight)
    return (expanded ? order : Array(order.prefix(fitting)), heights, fitting)
  }

  private func notePlaced(_ shown: [String]) {
    guard shown != shownIDs else { return }
    needsYou.placed(shown, after: shownIDs)
    shownIDs = shown
  }

  /// A card's part changed its height: laid out again.
  func cardResized() { needsLayout = true }

  private var limit: CGFloat {
    NeedsYouPlacement.height(in: CGRect(x: area.maxX - width, y: area.minY, width: width, height: area.height), avoiding: avoiding)
  }

  override func layout() {
    super.layout()
    let limit = self.limit
    // Each card with its own answers (design rule A1): at most 3, fewer when they don't fit the room, the rest behind "+N more".
    let (shown, heights, fitting) = shownNow()
    let hidden = order.count - shown.count
    let showsMore = hidden > 0 || (expanded && order.count > fitting)
    var y: CGFloat = 0
    var frames: [String: CGRect] = [:]
    for (index, id) in order.enumerated() {
      guard let card = cards[id] else { continue }
      if shown.contains(id) {
        if !frames.isEmpty { y += Self.gap }
        let frame = CGRect(x: 0, y: y, width: width, height: heights[index])
        card.isHidden = false
        card.frame = frame
        frames[id] = frame
        y += heights[index]
      } else {
        card.isHidden = true
      }
    }
    more.isHidden = !showsMore
    if showsMore {
      more.show(more: hidden, expanded: expanded)
      let s = more.fittingSize
      y += Self.gap
      more.frame = CGRect(x: width - s.width, y: y, width: s.width, height: s.height)
      y += s.height
    }
    let contentHeight = frames.isEmpty ? 0 : y + Self.shadowReach
    scroll.isHidden = order.isEmpty || frames.isEmpty
    let viewHeight = min(contentHeight, limit)
    let origin = CGPoint(x: max(0, area.maxX - width), y: area.minY)
    scroll.frame = CGRect(x: origin.x, y: origin.y, width: width + Self.shadowReach, height: max(0, viewHeight))
    document.frame = CGRect(x: 0, y: 0, width: width + Self.shadowReach, height: max(contentHeight, viewHeight))
    notePlaced(shown)
    reportFrames()
    Self.log("layout \(host): shown \(shown) rects \(rects) in window \(window != nil)")
  }

  /// What of the column can show: a card scrolled below it takes no clicks (G). The column's room, not the scroll view's
  /// frame.
  private var viewport: CGRect {
    CGRect(x: max(0, area.maxX - width), y: area.minY, width: width + Self.shadowReach, height: limit)
  }

  /// The cards' frames in the column's coordinates, cut to what shows: the click areas, the window's for `dew ui`'s
  /// refusals (`NeedsYou.cardFrames`), and a moved card's guard.
  private func reportFrames() {
    var visible: [CGRect] = []
    var now: [String: CGPoint] = [:]
    if !scroll.isHidden {
      for id in shownIDs {
        guard let card = cards[id], !card.isHidden else { continue }
        let frame = document.convert(card.frame, to: self)
        visible.append(frame)
        now[id] = frame.origin
        // A card moved in place, on either axis (a resize slides the column sideways, a card above it grew or went, the
        // column scrolled): it waits its guard again, as one that came up or changed places does.
        if let old = origins[id], NeedsYouPlacement.shifted(from: old, to: frame.origin) { needsYou.shifted(id) }
      }
      if !more.isHidden { visible.append(document.convert(more.frame, to: self)) }
    }
    origins = now
    let cut = NeedsYouPlacement.visible(visible, in: viewport)
    // The first card up: the column slides in from past the window's edge.
    if slides, rects.isEmpty, let first = cut.first { slideIn(travel: max(0, bounds.width - first.minX)) }
    rects = cut
    needsYou.cardFrames[host] = rects.map { convert($0, to: nil).flippedIfNeeded(in: window) }
  }

  /// The point (the column's coordinates) is on a card or "+N more" it shows.
  func takesPoint(_ point: CGPoint) -> Bool { rects.contains { $0.contains(point) } }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    guard takesPoint(local) else { return nil }
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  /// The cards come in from the window's trailing edge, on the toasts' spring (`slideResponse` 0.5,
  /// `slideDampingFraction` 0.55, at the app's length: `Motion.response`) in Core Animation (design rules M1, M13): the model is at rest
  /// at once, so hit testing sees the end. None with Allow Animations off or Reduce Motion (design rule M7).
  private func slideIn(travel: CGFloat) {
    guard let layer = scroll.layer ?? { scroll.wantsLayer = true; return scroll.layer }() else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: Self.slideKey)
    if AnimationPolicy.app.enabled, !Motion.reduceMotion, travel > 0 {
      let response = Motion.response(0.5)
      let animation = CASpringAnimation(keyPath: "transform.translation.x")
      animation.mass = 1
      animation.stiffness = pow(2 * .pi / response, 2)
      animation.damping = 4 * .pi * 0.55 / response
      animation.fromValue = travel
      animation.toValue = 0
      animation.duration = animation.settlingDuration
      animation.isRemovedOnCompletion = true
      layer.add(animation, forKey: Self.slideKey)
    }
    CATransaction.commit()
  }
}

private extension CGRect {
  /// A rect in a window's (bottom-left) coordinates in its top-left ones (`NeedsYou.cardFrames`' space).
  @MainActor func flippedIfNeeded(in window: NSWindow?) -> CGRect {
    guard let content = window?.contentView else { return self }
    return CGRect(x: minX, y: content.bounds.height - maxY, width: width, height: height)
  }
}

/// "+N more", or "Show fewer" when they're open (`NeedsYouMoreRow`): 12 pt semibold rounded in the card's deeper accent,
/// 6 x 12 pt in, on the cards' own surface, so the column reads as one family; trailing. Only the person opens them.
@MainActor
final class TwinNeedsYouMoreRow: NSView {
  private let surface: TwinCornerSurface
  private let label = TwinLabel(labelWithString: "")
  private var colors: TwinPaletteColors
  private var observation: TwinObservation?
  private var words = ""
  var toggle: (() -> Void)?

  init(app: AppState) {
    surface = TwinCornerSurface(app: app)
    colors = TwinPaletteColors(app.palette)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(surface)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier("needsYou.more")
    E2EViewFramesTwin.tag(self, "needsYou.more")
    TwinPointer.button(self)
    observation = TwinPaletteColors.observe({ [weak app] in app?.palette }) { [weak self] colors in
      self?.colors = colors
      self?.restyle()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func accessibilityChildren() -> [Any]? { [] }
  override func accessibilityPerformPress() -> Bool { toggle?(); return true }

  func show(more: Int, expanded: Bool) {
    let now = expanded ? "Show fewer" : "+\(more) more"
    guard now != words else { return }
    words = now
    setAccessibilityLabel(now)
    restyle()
  }

  private func restyle() {
    let base = NSFont.systemFont(ofSize: 12, weight: .semibold)
    let rounded = NSFont(descriptor: base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor, size: 12) ?? base
    label.attributedStringValue = NSAttributedString(string: words, attributes: [.font: rounded,
                                                                                  .foregroundColor: NeedsYouCornerLook.accentInk(colors)])
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    restyle()
  }

  override var fittingSize: NSSize {
    let s = label.intrinsicContentSize
    return NSSize(width: ceil(s.width - 4 + 24), height: ceil(s.height + 12))
  }

  override func layout() {
    super.layout()
    surface.frame = bounds
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: 12 - 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { toggle?() }
  }
}
