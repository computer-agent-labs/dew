import AppKit
import DewCore

// `dew://acknowledgements` in AppKit (Acknowledgements/AcknowledgementsPage.swift's `AcknowledgementsPageView`, 6f2a06244):
// the licences of what ships with Dew (`Acknowledgements.bundled()`, read at every build) and the sources of the
// currency rates Dew has. Drawn by Dew, never loaded in the engine. The page card draws it over New Page's backdrop
// (`TwinPageCard.showDewPage`, today's `DewPageView`).

/// The page: in a scroll view, a column up to 680 pt wide, 32 pt in at the sides, 64 pt down and 40 pt over the bottom,
/// centred. The header (26 pt bold; 10 pt; one line on why, 14 pt grey; 16 pt; the filter box), then the list: Dew's
/// section, the currency rates, the other sections. Each section is a title (17 pt semibold, its count, "Source code") and
/// a card of rows (the text background at 78 %, r14) that start closed; an open row has its details and its licence in
/// pieces (`Acknowledgements.chunks`) under it.
///
/// As today's `LazyVStack`, only the lines in sight are made: a licence's pieces are lines like the rows (ScreenAI's
/// 721,000 characters in one text froze the page). A line's height is worked out from its text's font
/// until it's first made, then measured, and the lines under it move by the difference.
@MainActor
final class TwinAcknowledgementsPage: NSView, NSTextFieldDelegate {
  private let app: AppState
  private let scroll = NSScrollView()
  private let document = TwinUnpackedFlipped()
  private let title = TwinUnpackedText.wrapping("Acknowledgements", font: .systemFont(ofSize: 26, weight: .bold))
  private let intro = TwinUnpackedText.wrapping(
    "Dew is built on open-source software and public data. Their licences ask that these notices go with it.",
    font: .systemFont(ofSize: 14), color: .secondaryLabelColor)
  private let filterBox = TwinAckBox(radius: 9, edge: 0.08)
  private let filterIcon = TwinStillLayer()
  private let filter = NSTextField()
  /// "This build of Dew has no list of its licences." or "Nothing here matches …" under the list.
  private let note = TwinUnpackedText.wrapping("", font: .systemFont(ofSize: 13.5), color: .secondaryLabelColor)

  // What the page shows (port rule 1: `layout()` reads only these, set outside it).
  private var data: Acknowledgements?
  private var loaded = false
  private var query = ""
  private var open: Set<String> = []
  /// Each open entry's licence in pieces, cut once when it first opens.
  private var pieces: [String: [Acknowledgements.Chunk]] = [:]
  private var allRates = CurrencyAcknowledgements(sources: [], pegs: [])
  private var accent: NSColor = .accentMain

  /// The list's lines, their frames in the document, and the views of those in sight.
  private var items: [TwinAckItem] = []
  private var frames: [CGRect] = []
  /// Lines measured once made (their id → the column width and their height there).
  private var measured: [String: (width: CGFloat, height: CGFloat)] = [:]
  private var shown: [String: NSView] = [:]
  private var columnX: CGFloat = 0
  private var columnWidth: CGFloat = 0
  private var listTop: CGFloat = 0
  private var observation: TwinObservation?
  private var loadTask: Task<Void, Never>?
  /// Under the page card's band (`.padding(.top, topInset)` on today's page).
  private(set) var topInset: CGFloat = 0
  private let cutMask = TwinStillShapeLayer()

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    scroll.documentView = document
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                           object: scroll.contentView)
    addSubview(scroll)
    filter.placeholderString = "Filter by name or licence"
    filter.isBordered = false
    filter.drawsBackground = false
    filter.focusRingType = .none
    filter.font = .systemFont(ofSize: 13.5)
    filter.delegate = self
    filterBox.layer?.addSublayer(filterIcon)
    filterBox.addSubview(filter)
    for view in [title, intro, filterBox, note] as [NSView] { document.addSubview(view) }
    E2EViewFramesTwin.tag(scroll, "acknowledgements.page")
    E2EViewFramesTwin.tag(filter, "acknowledgements.filter")
    observation = TwinObservation(value: { [weak self] in
      TwinAckReads(rates: CurrencyAcknowledgements(self?.app.backend?.currencyRates.rates), accent: self?.app.palette.accent ?? .accentMain)
    }, first: { [weak self] reads in
      self?.allRates = reads.rates
      self?.accent = reads.accent
    }, changed: { [weak self] _ in self?.takeReads() })
    // `.task`: the list read off the main thread, once.
    loadTask = Task { [weak self] in
      let data = await Task.detached(priority: .userInitiated) { Acknowledgements.bundled() }.value
      guard let self else { return }
      self.data = data
      self.loaded = true
      self.rebuild()
    }
    rebuild()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func removeFromSuperview() {
    observation?.cancel()
    loadTask?.cancel()
    NotificationCenter.default.removeObserver(self)
    super.removeFromSuperview()
  }

  /// The band's height: the page moves down or up with it on the card's `animation`.
  func setTopInset(_ inset: CGFloat, animation: Animation?) {
    guard inset != topInset else { return }
    topInset = inset
    let frame = CGRect(x: 0, y: inset, width: bounds.width, height: max(0, bounds.height - inset))
    if animation == nil || scroll.frame == .zero { scroll.frame = frame } else { TwinLayerMotion.set(scroll, frame: frame, animation: animation) }
    needsLayout = true
  }

  /// `peekCutBack`: cut back by `inset` with `radius` corners, moved on `animation` (the Peek's spring).
  func cut(inset: CGFloat, radius: CGFloat, animation: Animation?) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    cutMask.frame = bounds
    cutMask.fillColor = NSColor.black.cgColor
    if layer?.mask !== cutMask { layer?.mask = cutMask }
    CATransaction.commit()
    let rect = bounds.insetBy(dx: inset, dy: inset)
    TwinLayerMotion.set(cutMask, path: TwinShapes.roundedRect(rect, radius: min(radius, rect.width / 2, rect.height / 2)),
                        animation: animation)
  }

  private func takeReads() {
    let reads = TwinAckReads(rates: CurrencyAcknowledgements(app.backend?.currencyRates.rates), accent: app.palette.accent)
    allRates = reads.rates
    accent = reads.accent
    rebuild()
  }

  func controlTextDidChange(_ obj: Notification) {
    guard filter.stringValue != query else { return }
    query = filter.stringValue
    rebuild()
  }

  /// A row's click: open or close it (no animation, as today's plain `Button` state change).
  private func toggle(_ id: String, entry: Acknowledgements.Entry?) {
    if open.contains(id) {
      open.remove(id)
    } else {
      if let entry, pieces[entry.id] == nil, let data { pieces[entry.id] = data.chunks(of: entry) }
      open.insert(id)
    }
    rebuild()
  }

  /// Links open as a new page, web addresses only (today's `openURL` action).
  private func openLink(_ url: URL) {
    guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return }
    app.commandSystem?.env.context.createTab(url: url, options: TabOpenOptions())
  }

  // MARK: The list

  /// The lines again, from what the page shows now; the lines in sight are made again.
  private func rebuild() {
    let sections = data?.filtered(query) ?? []
    let rates = allRates.filtered(query)
    let showsRates = Acknowledgements.words(query).isEmpty || !rates.isEmpty
    items = Self.items(sections, rates: showsRates ? rates : nil, open: open, pieces: pieces)
    if loaded && data == nil {
      note.stringValue = "This build of Dew has no list of its licences."
      note.isHidden = false
    } else if !query.isEmpty && sections.isEmpty && rates.isEmpty {
      note.stringValue = "Nothing here matches “\(query)”."
      note.isHidden = false
    } else {
      note.isHidden = true
    }
    for view in shown.values { view.removeFromSuperview() }
    shown = [:]
    needsLayout = true
  }

  /// Today's `items`: Dew's components, the currency rates, then the other sections; an open entry's details and licence
  /// pieces right under its row.
  private static func items(_ sections: [Acknowledgements.Section], rates: CurrencyAcknowledgements?, open: Set<String>,
                            pieces: [String: [Acknowledgements.Chunk]]) -> [TwinAckItem] {
    var out: [TwinAckItem] = []
    func add(_ section: Acknowledgements.Section) {
      out.append(.title(section))
      for (index, entry) in section.entries.enumerated() {
        let first = index == 0, lastEntry = index == section.entries.count - 1
        guard open.contains(entry.id) else {
          out.append(.row(entry, TwinAckCard(top: first, bottom: lastEntry, divider: !lastEntry)))
          continue
        }
        let chunks = pieces[entry.id] ?? []
        out.append(.row(entry, TwinAckCard(top: first)))
        out.append(.detail(entry, TwinAckCard(bottom: lastEntry && chunks.isEmpty, divider: !lastEntry && chunks.isEmpty)))
        for (i, chunk) in chunks.enumerated() {
          let last = i == chunks.count - 1
          out.append(.piece(entry, i, chunk, TwinAckCard(bottom: last && lastEntry, divider: last && !lastEntry), last: last))
        }
      }
    }
    if let dew = sections.first(where: { $0.id == "dew" }) { add(dew) }
    if let rates { out.append(.currency(rates)) }
    for section in sections where section.id != "dew" { add(section) }
    return out
  }

  override func layout() {
    super.layout()
    let frame = CGRect(x: 0, y: topInset, width: bounds.width, height: max(0, bounds.height - topInset))
    if scroll.layer?.animationKeys()?.isEmpty ?? true, scroll.frame != frame { scroll.frame = frame }
    placeHeader()
    placeList()
  }

  /// A scroll, or the clip narrowing as a legacy scroller comes (the column is centred in the clip): the header and
  /// the column again when the width changed.
  @objc private func scrolled() {
    if Self.contentWidth(scroll) != columnX * 2 + columnWidth { placeHeader() }
    placeList()
  }

  static func contentWidth(_ scroll: NSScrollView) -> CGFloat {
    NSScroller.preferredScrollerStyle == .legacy
      ? scroll.bounds.width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : scroll.bounds.width
  }

  /// The header, top down, and where the list starts.
  private func placeHeader() {
    // What SwiftUI's ScrollView leaves its content: with legacy scrollers (a Mac with a mouse) it keeps the scroller's
    // width beside the column whether the clip does or not, and centres the column in the rest (the column sat 9 px right
    // of today's).
    let full = Self.contentWidth(scroll)
    columnWidth = max(0, min(680, full - 64))
    columnX = (full - columnWidth) / 2
    var y: CGFloat = 64
    let th = TwinUnpackedText.height(title, width: columnWidth)
    TwinUnpackedText.place(title, x: columnX, y: y, width: columnWidth, height: th)
    y += th + 10
    let ih = TwinUnpackedText.height(intro, width: columnWidth)
    TwinUnpackedText.place(intro, x: columnX, y: y, width: columnWidth, height: ih)
    y += ih + 10 + 6
    // The box: 10 pt in, 7 pt down; the glass, 8 pt, the field.
    let fieldHeight = ceil(filter.intrinsicContentSize.height)
    let box = CGRect(x: columnX, y: y, width: columnWidth, height: fieldHeight + 14)
    if filterBox.frame != box { filterBox.frame = box }
    let scale = window?.backingScaleFactor ?? 2
    var textX: CGFloat = 10
    // The `Image` has no font of its own: the environment's body (13 pt), not the field's 13.5. At
    // 13.5 it was wider and put the field's words 0.6 px right of today's.
    if let glyph = TwinSymbols.image("magnifyingglass", pointSize: NSFont.systemFontSize, color: .secondaryLabelColor,
                                     appearance: effectiveAppearance, scale: scale) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      glyph.apply(to: filterIcon)
      filterIcon.frame = CGRect(x: 10, y: (box.height - glyph.size.height) / 2, width: glyph.size.width, height: glyph.size.height)
      CATransaction.commit()
      // The field after it on a whole pixel, a half going right, as SwiftUI places it.
      textX = TwinPixel.round(10 + glyph.size.width + 8, scale: scale)
    }
    filter.frame = CGRect(x: textX - 2, y: 7, width: max(0, box.width - textX - 8), height: fieldHeight)
    listTop = box.maxY
  }

  /// The lines' frames from their heights, then the views of those in sight; a line measured as it's made moves the ones
  /// under it, so a second pass places them.
  private func placeList() {
    guard columnWidth > 0 else { return }
    for _ in 0..<3 {
      frameItems()
      if !realizeVisible() { break }
    }
    var bottom = frames.last?.maxY ?? listTop
    if !note.isHidden {
      let nh = TwinUnpackedText.height(note, width: columnWidth)
      TwinUnpackedText.place(note, x: columnX, y: bottom + 22, width: columnWidth, height: nh)
      bottom += 22 + nh
    }
    let docFrame = CGRect(x: 0, y: 0, width: Self.contentWidth(scroll), height: max(bottom + 40, scroll.contentView.frame.height))
    if document.frame != docFrame { document.frame = docFrame }
    for (id, view) in shown {
      guard let k = items.firstIndex(where: { $0.id == id }) else { continue }
      if view.frame != frames[k] { view.frame = frames[k] }
    }
  }

  private func frameItems() {
    var y = listTop
    frames = items.map { item in
      let h = measured[item.id].flatMap { $0.width == columnWidth ? $0.height : nil } ?? estimate(item)
      defer { y += h }
      return CGRect(x: columnX, y: y, width: columnWidth, height: h)
    }
  }

  /// Makes the views of the lines in sight (and a screen around), lets the others go. True when a new line's measured
  /// height differs from its estimate (the frames need working out again).
  private func realizeVisible() -> Bool {
    let visible = scroll.contentView.bounds.insetBy(dx: 0, dy: -max(200, scroll.contentView.bounds.height / 2))
    var wanted: Set<String> = []
    var moved = false
    for (k, item) in items.enumerated() where frames[k].intersects(visible) {
      wanted.insert(item.id)
      guard shown[item.id] == nil else { continue }
      let view = makeView(item)
      document.addSubview(view)
      shown[item.id] = view
      let height = (view as? TwinAckLine)?.height(width: columnWidth) ?? frames[k].height
      measured[item.id] = (columnWidth, height)
      if abs(height - frames[k].height) > 0.5 { moved = true }
    }
    for (id, view) in shown where !wanted.contains(id) {
      view.removeFromSuperview()
      shown[id] = nil
    }
    return moved
  }

  private func makeView(_ item: TwinAckItem) -> NSView {
    switch item {
    case .title(let section):
      return TwinAckSectionTitle(section: section, accent: accent, open: { [weak self] in self?.openLink($0) })
    case .currency(let rates):
      return TwinAckCurrency(rates: rates, open: open, accent: accent, toggle: { [weak self] in self?.toggle($0, entry: nil) },
                             link: { [weak self] in self?.openLink($0) })
    case .row(let entry, let card):
      let row = TwinAckDisclosure(id: entry.id, name: entry.name, subtitle: entry.subtitle, isOpen: open.contains(entry.id)) { [weak self] in
        self?.toggle(entry.id, entry: entry)
      }
      row.card = card
      return row
    case .detail(let entry, let card):
      let view = TwinAckDetail(entry: entry, accent: accent, open: { [weak self] in self?.openLink($0) })
      view.card = card
      return view
    case .piece(let entry, let index, let chunk, let card, let last):
      let view = TwinAckPiece(entryID: entry.id, index: index, chunk: chunk, last: last)
      view.card = card
      return view
    }
  }

  /// A line's height before it's made: fixed for the rows and titles, from the text's lines in the monospaced font for a
  /// piece of licence (each line's characters across the box's width), from the font's line height for a detail.
  private func estimate(_ item: TwinAckItem) -> CGFloat {
    switch item {
    case .title: return 22 + 21 + 8
    case .currency(let rates): return TwinAckCurrency.estimate(rates, open: open, width: columnWidth)
    case .row: return TwinAckDisclosure.height
    case .detail(let entry, _): return TwinAckDetail.estimate(entry)
    case .piece(_, let index, let chunk, _, let last):
      return TwinAckPiece.estimate(chunk, first: index == 0, last: last, width: columnWidth)
    }
  }
}

/// What the page observes (value-compared): the rates' sources and the theme's accent.
private struct TwinAckReads: Equatable {
  var rates: CurrencyAcknowledgements
  var accent: NSColor
}

/// Where a line sits in its section's card: its top and bottom corners, and a divider under it.
struct TwinAckCard: Equatable { var top = false, bottom = false, divider = false }

/// One line of the page's list (today's `Item`).
enum TwinAckItem {
  case title(Acknowledgements.Section)
  case currency(CurrencyAcknowledgements)
  case row(Acknowledgements.Entry, TwinAckCard)
  case detail(Acknowledgements.Entry, TwinAckCard)
  case piece(Acknowledgements.Entry, Int, Acknowledgements.Chunk, TwinAckCard, last: Bool)

  var id: String {
    switch self {
    case .title(let section): "title.\(section.id)"
    case .currency: "currency"
    case .row(let entry, _): "row.\(entry.id)"
    case .detail(let entry, _): "detail.\(entry.id)"
    case .piece(let entry, let index, _, _, _): "piece.\(entry.id).\(index)"
    }
  }
}

/// A line of the list: its height at a column width, and its part of its section's card (`slice`): the text background
/// at 78 %, the card's r14 corners on its first and last lines, a divider (primary 6 %, 14 pt in) under an entry's last
/// line.
@MainActor
class TwinAckLine: NSView {
  private let slice = TwinStillShapeLayer()
  private let divider = TwinStillLayer()
  var card: TwinAckCard? { didSet { needsLayout = true } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.addSublayer(slice)
    layer?.addSublayer(divider)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat { bounds.height }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    slice.isHidden = card == nil
    divider.isHidden = card?.divider != true
    if let card {
      // Rounded only where the card has its corners: the shape reaches past the edges it doesn't round, clipped there.
      let reach: CGFloat = 40
      let rect = CGRect(x: 0, y: card.top ? 0 : -reach, width: bounds.width,
                        height: bounds.height + (card.top ? 0 : reach) + (card.bottom ? 0 : reach))
      slice.frame = bounds
      slice.masksToBounds = true
      slice.path = TwinShapes.continuous(rect, radius: card.top || card.bottom ? 14 : 0)
      slice.fillColor = NSColor.textBackgroundColor.opacity(0.78).cgColor(in: appearance)
      // A 0.5 pt `Rectangle`: SwiftUI rounds its edges to pixels, so at 1x it isn't drawn at all; the
      // twin's 1 px line showed under every row where today's shows none.
      // Today's rows lie on whole points, so at 1x it never shows; the twin's row can sit on a fraction in the window (its
      // words snap, its frame doesn't: the dark look's dividers still showed), so 1x is decided by the scale alone.
      let scale = window?.backingScaleFactor ?? 2
      let line = CGRect(x: 14, y: bounds.height - 0.5, width: max(0, bounds.width - 14), height: 0.5)
      if scale >= 2, let edges = TwinPixel.edges(line, in: layer, scale: scale) {
        divider.frame = edges
      } else {
        divider.isHidden = true
      }
      divider.backgroundColor = NSColor.labelColor.opacity(0.06).cgColor(in: appearance)
    }
    CATransaction.commit()
  }
}

/// A row that opens and closes what's under it, the same for a licence and a currency source (`disclosure`): 14 pt in,
/// 9 pt down; the chevron (10 pt semibold, tertiary; turned down when open), 10 pt, the name (13.5 pt medium, one line),
/// and a quiet subtitle on the right (12 pt grey, one line). A plain button, Expanded or Collapsed to VoiceOver.
@MainActor
final class TwinAckDisclosure: TwinAckLine {
  /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  /// 9 + the name's line (13.5 pt medium: 16.1 pt, laid out by SwiftUI at 16 on the pixel grid; 17 made every row 1 pt
  /// taller than today's, 34 pt apart there, measured 19 Nov) + 9.
  static let height: CGFloat = 9 + 16 + 9
  private let chevron = TwinStillLayer()
  private let name: NSTextField
  private let subtitle: NSTextField
  private let isOpen: Bool
  private let action: () -> Void

  init(id: String, name: String, subtitle: String, isOpen: Bool, action: @escaping () -> Void) {
    self.name = TwinUnpackedText.line(name, font: .systemFont(ofSize: 13.5, weight: .medium))
    self.subtitle = TwinUnpackedText.line(subtitle, font: .systemFont(ofSize: 12), color: .secondaryLabelColor)
    self.isOpen = isOpen
    self.action = action
    super.init(frame: .zero)
    layer?.addSublayer(chevron)
    addSubview(self.name)
    addSubview(self.subtitle)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(subtitle.isEmpty ? name : "\(name), \(subtitle)")
    setAccessibilityValue(isOpen ? "Expanded" : "Collapsed")
    TwinPointer.button(self)
    E2EViewFramesTwin.tag(self, "acknowledgements.row.\(id)")
  }

  override func height(width: CGFloat) -> CGFloat { Self.height }
  override func accessibilityChildren() -> [Any]? { [] }
  override func accessibilityPerformPress() -> Bool { action(); return true }
  override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button: opens or closes the row's licence or source
  override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { action() } }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    // The `Image`'s frame is the symbol's own size: the name follows it 10 pt on (a fixed 7 pt put every name 2 px left of
    // today's at 1x), and it's centred in the row on a whole pixel, a half going down (on the half it drew 0.5 px high).
    var chevronWidth: CGFloat = 7
    if let g = TwinSymbols.image("chevron.right", pointSize: 10, weight: .semibold, color: .tertiaryLabelColor,
                                 appearance: effectiveAppearance, scale: scale) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      g.apply(to: chevron)
      let frame = TwinPixel.centred(g.size, on: CGPoint(x: 14 + g.size.width / 2, y: bounds.midY), scale: scale)
      chevron.setAffineTransform(.identity)
      chevron.bounds = CGRect(origin: .zero, size: g.size)
      chevron.position = CGPoint(x: frame.midX, y: frame.midY)
      chevron.setAffineTransform(isOpen ? CGAffineTransform(rotationAngle: .pi / 2) : .identity)
      CATransaction.commit()
      chevronWidth = g.size.width
    }
    let x = 14 + chevronWidth + 10
    let sub = TwinUnpackedText.size(subtitle)
    let available = max(0, bounds.width - x - 14)
    let subWidth = min(sub.width, max(0, available - 8 - min(TwinUnpackedText.size(name).width, available / 2)))
    let nameWidth = max(0, available - (sub.width > 0 ? subWidth + 8 : 0))
    let nh = TwinUnpackedText.size(name).height
    TwinUnpackedText.place(name, x: x, y: (bounds.height - nh) / 2, width: min(TwinUnpackedText.size(name).width, nameWidth))
    TwinUnpackedText.place(subtitle, x: bounds.width - 14 - subWidth, y: (bounds.height - sub.height) / 2, width: subWidth)
  }
}

/// A section's title (`title`): 22 pt down, its name (17 pt semibold), 8 pt, its count (13 pt tertiary), and "Source
/// code" on the right (12.5 pt, the accent) when the section has one; 8 pt under it. Its frame is the section's E2E
/// anchor.
@MainActor
final class TwinAckSectionTitle: TwinAckLine {
  private let name: NSTextField
  private let count: NSTextField
  private var source: TwinAckLink?

  init(section: Acknowledgements.Section, accent: NSColor, open: @escaping (URL) -> Void) {
    name = TwinUnpackedText.line(section.title, font: .systemFont(ofSize: 17, weight: .semibold))
    count = TwinUnpackedText.line("\(section.entries.count)", font: .systemFont(ofSize: 13), color: .tertiaryLabelColor)
    super.init(frame: .zero)
    addSubview(name)
    addSubview(count)
    if let url = section.source.flatMap(URL.init(string:)) {
      let link = TwinAckLink(title: "Source code", font: .systemFont(ofSize: 12.5), color: accent) { open(url) }
      addSubview(link)
      source = link
    }
    E2EViewFramesTwin.tag(self, "acknowledgements.section.\(section.id)")
  }

  override func height(width: CGFloat) -> CGFloat { 22 + TwinUnpackedText.size(name).height + 8 }

  override func layout() {
    super.layout()
    let ns = TwinUnpackedText.size(name), cs = TwinUnpackedText.size(count)
    TwinUnpackedText.place(name, x: 0, y: 22, width: ns.width)
    // First baselines lined up.
    let baseline = 22 + (name.font?.ascender ?? 0)
    TwinUnpackedText.place(count, x: ns.width + 8, y: baseline - (count.font?.ascender ?? 0), width: cs.width)
    if let source {
      let s = source.size
      source.frame = CGRect(x: bounds.width - s.width, y: baseline - source.ascender, width: s.width, height: s.height)
    }
  }
}

/// An open entry's details (`detail`): its note (12.5 pt grey) and its homepage (12.5 pt, the accent, one line cut in the
/// middle), 6 pt apart, 34 pt in, 8 pt over the bottom. Its frame is `acknowledgements.open.<id>`.
@MainActor
final class TwinAckDetail: TwinAckLine {
  private var note: NSTextField?
  private var link: TwinAckLink?

  init(entry: Acknowledgements.Entry, accent: NSColor, open: @escaping (URL) -> Void) {
    super.init(frame: .zero)
    if let text = entry.note {
      let label = TwinUnpackedText.wrapping(text, font: .systemFont(ofSize: 12.5), color: .secondaryLabelColor)
      addSubview(label)
      note = label
    }
    if let homepage = entry.homepage.flatMap(URL.init(string:)), ["https", "http"].contains(homepage.scheme?.lowercased() ?? "") {
      let link = TwinAckLink(title: homepage.absoluteString, font: .systemFont(ofSize: 12.5), color: accent, middle: true) { open(homepage) }
      addSubview(link)
      self.link = link
    }
    E2EViewFramesTwin.tag(self, "acknowledgements.open.\(entry.id)")
  }

  static func estimate(_ entry: Acknowledgements.Entry) -> CGFloat {
    let parts = (entry.note == nil ? 0 : 1) + (entry.homepage == nil ? 0 : 1)
    return CGFloat(parts) * 16 + CGFloat(max(0, parts - 1)) * 6 + 8
  }

  override func height(width: CGFloat) -> CGFloat {
    let w = max(0, width - 34 - 14)
    var parts: [CGFloat] = []
    if let note { parts.append(TwinUnpackedText.height(note, width: w)) }
    if let link { parts.append(link.size.height) }
    return parts.reduce(0, +) + CGFloat(max(0, parts.count - 1)) * 6 + 8
  }

  override func layout() {
    super.layout()
    let w = max(0, bounds.width - 34 - 14)
    var y: CGFloat = 0
    if let note {
      let h = TwinUnpackedText.height(note, width: w)
      TwinUnpackedText.place(note, x: 34, y: y, width: w, height: h)
      y += h + 6
    }
    if let link { link.frame = CGRect(x: 34, y: y, width: min(link.size.width, w), height: link.size.height) }
  }
}

/// One piece of a licence (`piece`), in the grey box the pieces make together (primary 4 %, r8 at its top and bottom):
/// 34 pt in, 14 pt from the right, the text 10 pt inside (11 pt monospaced, grey, selectable); a paragraph's 13 pt above
/// where the text had one, and between the entry's texts a rule (primary 10 %) with 10 pt either side. Its frame is
/// `acknowledgements.piece.<id>.<index>`.
@MainActor
final class TwinAckPiece: TwinAckLine {
  static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
  private static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: font))
  private static let charWidth = ("M" as NSString).size(withAttributes: [.font: font]).width

  private let box = TwinStillShapeLayer()
  private let rule = TwinStillLayer()
  private let text: TwinWrapLabel
  private let chunk: Acknowledgements.Chunk
  private let first: Bool
  private let last: Bool

  init(entryID: String, index: Int, chunk: Acknowledgements.Chunk, last: Bool) {
    self.chunk = chunk
    first = index == 0
    self.last = last
    // `.textSelection(.enabled)`: the licence's text can be selected and copied.
    text = TwinWrapLabel(wrappingLabelWithString: chunk.text)
    text.font = Self.font
    text.textColor = .secondaryLabelColor
    text.selectsText = true
    super.init(frame: .zero)
    layer?.addSublayer(box)
    layer?.addSublayer(rule)
    addSubview(text)
    E2EViewFramesTwin.tag(self, "acknowledgements.piece.\(entryID).\(index)")
  }

  private static func topPad(_ chunk: Acknowledgements.Chunk, first: Bool) -> CGFloat {
    first ? 10 : (chunk.separator == "\n\n" && !chunk.startsText ? 13 : 0)
  }

  private static func ruleSpace(_ chunk: Acknowledgements.Chunk, first: Bool) -> CGFloat {
    chunk.startsText && !first ? 20.5 : 0
  }

  private static func textWidth(_ width: CGFloat) -> CGFloat { max(1, width - 34 - 14 - 20) }

  /// The text's lines at the box's width, character by character in the monospaced font.
  static func estimate(_ chunk: Acknowledgements.Chunk, first: Bool, last: Bool, width: CGFloat) -> CGFloat {
    let perLine = max(1, Int(textWidth(width) / charWidth))
    var lines = 0
    chunk.text.enumerateLines { line, _ in lines += max(1, (line.count + perLine - 1) / perLine) }
    return topPad(chunk, first: first) + ruleSpace(chunk, first: first) + CGFloat(max(1, lines)) * lineHeight + (last ? 20 : 0)
  }

  override func height(width: CGFloat) -> CGFloat {
    Self.topPad(chunk, first: first) + Self.ruleSpace(chunk, first: first)
      + TwinUnpackedText.height(text, width: Self.textWidth(width)) + (last ? 20 : 0)
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let w = Self.textWidth(bounds.width)
    let boxHeight = bounds.height - (last ? 10 : 0)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let reach: CGFloat = 20
    let rect = CGRect(x: 0, y: first ? 0 : -reach, width: max(0, bounds.width - 48),
                      height: boxHeight + (first ? 0 : reach) + (last ? 0 : reach))
    box.frame = CGRect(x: 34, y: 0, width: max(0, bounds.width - 48), height: boxHeight)
    box.masksToBounds = true
    box.path = TwinShapes.continuous(rect, radius: first || last ? 8 : 0)
    box.fillColor = NSColor.labelColor.opacity(0.04).cgColor(in: appearance)
    let top = Self.topPad(chunk, first: first)
    rule.isHidden = Self.ruleSpace(chunk, first: first) == 0
    rule.frame = CGRect(x: 44, y: top + 10, width: w, height: 0.5)
    rule.backgroundColor = NSColor.labelColor.opacity(0.1).cgColor(in: appearance)
    CATransaction.commit()
    let y = top + Self.ruleSpace(chunk, first: first)
    TwinUnpackedText.place(text, x: 44, y: y, width: w, height: TwinUnpackedText.height(text, width: w))
  }
}

/// "Currency rates" (`currency`): 22 pt down, the title (17 pt semibold), 8 pt, what they're for (12.5 pt grey), 8 pt,
/// then a card of each source's row (closed at first; open: its currencies, what its terms ask, and its links) and the
/// official pegs, or, with none yet, a line saying so. Its frame is `acknowledgements.section.currency`.
@MainActor
final class TwinAckCurrency: TwinAckLine {
  private let heading = TwinUnpackedText.line("Currency rates", font: .systemFont(ofSize: 17, weight: .semibold))
  private let about = TwinUnpackedText.wrapping(
    "Lazy Search converts currencies on your Mac with these rates. Conversions are for information only, not for transactions.",
    font: .systemFont(ofSize: 12.5), color: .secondaryLabelColor)
  private let box = TwinAckBox(radius: 14, edge: 0.06)
  private let none = TwinUnpackedText.wrapping("Dew hasn't fetched currency rates yet, so it converts with none.",
                                               font: .systemFont(ofSize: 13), color: .secondaryLabelColor)
  /// The card's parts top down: a row, then its open details, with a divider under each source but the last.
  private var parts: [(view: NSView, divider: Bool)] = []
  private let isEmpty: Bool

  init(rates: CurrencyAcknowledgements, open: Set<String>, accent: NSColor, toggle: @escaping (String) -> Void,
       link: @escaping (URL) -> Void) {
    isEmpty = rates.isEmpty
    super.init(frame: .zero)
    addSubview(heading)
    addSubview(about)
    addSubview(box)
    if isEmpty {
      box.addSubview(none)
    } else {
      for (index, source) in rates.sources.enumerated() {
        let id = "rates.\(source.id)"
        let last = index == rates.sources.count - 1 && rates.pegs.isEmpty
        let row = TwinAckDisclosure(id: id, name: source.name,
                                    subtitle: source.currencies.count == 1 ? source.currencies[0] : "\(source.currencies.count) currencies",
                                    isOpen: open.contains(id)) { toggle(id) }
        parts.append((row, false))
        if open.contains(id) {
          var texts: [(String, CGFloat, NSColor)] = [(source.currencies.joined(separator: ", "), 12, .secondaryLabelColor)]
          texts += source.lines.map { ($0, 12.5, .labelColor) }
          if let notice = source.notice { texts.append((notice, 12.5, .labelColor)) }
          var links: [TwinAckLink] = []
          if let page = source.page { links.append(TwinAckLink(title: "Their page", font: .systemFont(ofSize: 12.5), color: accent) { link(page) }) }
          if let terms = source.terms { links.append(TwinAckLink(title: "Terms of use", font: .systemFont(ofSize: 12.5), color: accent) { link(terms) }) }
          if let licence = source.licence {
            links.append(TwinAckLink(title: source.licenceName, font: .systemFont(ofSize: 12.5), color: accent) { link(licence) })
          }
          let details = TwinAckStack(texts: texts, links: [links])
          E2EViewFramesTwin.tag(details, "acknowledgements.rates.\(source.id)")
          parts.append((details, false))
        }
        parts[parts.count - 1].divider = !last
      }
      if !rates.pegs.isEmpty {
        let id = "rates.pegs"
        let row = TwinAckDisclosure(id: id, name: "Official pegs",
                                    subtitle: rates.pegs.count == 1 ? "1 currency" : "\(rates.pegs.count) currencies",
                                    isOpen: open.contains(id)) { toggle(id) }
        parts.append((row, false))
        if open.contains(id) {
          let texts: [(String, CGFloat, NSColor)] = [("Fixed rates, set by law or treaty, each cited to the bank that holds it.", 12, .secondaryLabelColor)]
          // Each peg: a link to its bank's page, or its name.
          let rows: [[TwinAckLink]] = rates.pegs.map { peg in
            [TwinAckLink(title: peg.name, font: .systemFont(ofSize: 12.5), color: peg.page == nil ? .labelColor : accent,
                         enabled: peg.page != nil) { if let page = peg.page { link(page) } }]
          }
          let details = TwinAckStack(texts: texts, links: rows)
          E2EViewFramesTwin.tag(details, "acknowledgements.rates.pegs")
          parts.append((details, false))
        }
      }
      for part in parts { box.addSubview(part.view) }
    }
    E2EViewFramesTwin.tag(self, "acknowledgements.section.currency")
  }

  static func estimate(_ rates: CurrencyAcknowledgements, open: Set<String>, width: CGFloat) -> CGFloat {
    let rows = rates.sources.count + (rates.pegs.isEmpty ? 0 : 1)
    let opened = rates.sources.filter { open.contains("rates.\($0.id)") }.count + (open.contains("rates.pegs") && !rates.pegs.isEmpty ? 1 : 0)
    return 22 + 21 + 8 + 32 + 8 + (rates.isEmpty ? 44 : CGFloat(rows) * TwinAckDisclosure.height + CGFloat(opened) * 80)
  }

  private func cardHeight(width: CGFloat) -> CGFloat {
    if isEmpty { return 14 + TwinUnpackedText.height(none, width: max(0, width - 28)) + 14 }
    return parts.reduce(0) { $0 + (($1.view as? TwinAckLine)?.height(width: width) ?? ($1.view as? TwinAckStack)?.height(width: width) ?? 0) }
  }

  override func height(width: CGFloat) -> CGFloat {
    22 + TwinUnpackedText.size(heading).height + 8 + TwinUnpackedText.height(about, width: width) + 8 + cardHeight(width: width)
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    var y: CGFloat = 22
    let hh = TwinUnpackedText.size(heading).height
    TwinUnpackedText.place(heading, x: 0, y: y, width: width)
    y += hh + 8
    let ah = TwinUnpackedText.height(about, width: width)
    TwinUnpackedText.place(about, x: 0, y: y, width: width, height: ah)
    y += ah + 8
    box.frame = CGRect(x: 0, y: y, width: width, height: cardHeight(width: width))
    if isEmpty {
      TwinUnpackedText.place(none, x: 14, y: 14, width: max(0, width - 28), height: TwinUnpackedText.height(none, width: max(0, width - 28)))
      return
    }
    var cy: CGFloat = 0
    box.dividers = []
    for part in parts {
      let h = (part.view as? TwinAckLine)?.height(width: width) ?? (part.view as? TwinAckStack)?.height(width: width) ?? 0
      part.view.frame = CGRect(x: 0, y: cy, width: width, height: h)
      cy += h
      if part.divider { box.dividers.append(cy) }
    }
  }
}

/// A source's or the pegs' open part: lines of text (5 pt apart), then rows of links (14 pt apart, 5 pt between rows),
/// 34 pt in, 14 pt from the right, 10 pt over the bottom.
@MainActor
final class TwinAckStack: NSView {
  private let labels: [NSTextField]
  private let links: [[TwinAckLink]]

  init(texts: [(String, CGFloat, NSColor)], links: [[TwinAckLink]]) {
    labels = texts.map { TwinUnpackedText.wrapping($0.0, font: .systemFont(ofSize: $0.1), color: $0.2) }
    self.links = links.filter { !$0.isEmpty }
    super.init(frame: .zero)
    for label in labels { addSubview(label) }
    for row in self.links { for link in row { addSubview(link) } }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var heights: [CGFloat] = []

  func height(width: CGFloat) -> CGFloat {
    let w = max(0, width - 48)
    let parts = labels.map { TwinUnpackedText.height($0, width: w) } + links.map { row in row.map(\.size.height).max() ?? 0 }
    return parts.reduce(0, +) + CGFloat(max(0, parts.count - 1)) * 5 + 10
  }

  override func layout() {
    super.layout()
    let w = max(0, bounds.width - 48)
    var y: CGFloat = 0
    for label in labels {
      let h = TwinUnpackedText.height(label, width: w)
      TwinUnpackedText.place(label, x: 34, y: y, width: w, height: h)
      y += h + 5
    }
    for row in links {
      var x: CGFloat = 34
      for link in row {
        let s = link.size
        link.frame = CGRect(x: x, y: y, width: min(s.width, max(0, 34 + w - x)), height: s.height)
        x += s.width + 14
      }
      y += (row.map(\.size.height).max() ?? 0) + 5
    }
  }
}

/// A box drawn by its own layer (the text background at 78 %, a 0.5 pt line of primary inside its edge): the filter's
/// (r9, 8 %) and the currency card (r14, 6 %), with the card's dividers (primary 6 %, 14 pt in) at the given heights.
@MainActor
final class TwinAckBox: NSView {
  private let radius: CGFloat
  private let edge: Double
  private var dividerLayers: [CALayer] = []
  var dividers: [CGFloat] = [] { didSet { if dividers != oldValue { needsLayout = true } } }

  init(radius: CGFloat, edge: Double) {
    self.radius = radius
    self.edge = edge
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = radius
    layer?.cornerCurve = .continuous
    layer?.borderWidth = 0.5
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer?.backgroundColor = NSColor.textBackgroundColor.opacity(0.78).cgColor(in: appearance)
    layer?.borderColor = NSColor.labelColor.opacity(edge).cgColor(in: appearance)
    while dividerLayers.count < dividers.count {
      let line = TwinStillLayer()
      layer?.addSublayer(line)
      dividerLayers.append(line)
    }
    for (k, line) in dividerLayers.enumerated() {
      line.isHidden = k >= dividers.count
      guard k < dividers.count else { continue }
      line.frame = CGRect(x: 14, y: dividers[k] - 0.5, width: max(0, bounds.width - 14), height: 0.5)
      line.backgroundColor = NSColor.labelColor.opacity(0.06).cgColor(in: appearance)
    }
    CATransaction.commit()
  }
}

/// A `Link` in the accent (`.foregroundStyle(theme.accent)`): no press look, the pointing hand; a link to VoiceOver.
/// `middle`: one line cut in the middle (a homepage's address).
@MainActor
final class TwinAckLink: NSView {
  /// Takes the first click into a window that isn't key, as today's SwiftUI button does (`TwinStandardButton`'s note).
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  private let label: NSTextField
  private let action: () -> Void
  private let enabled: Bool

  init(title: String, font: NSFont, color: NSColor, middle: Bool = false, enabled: Bool = true, action: @escaping () -> Void) {
    label = TwinUnpackedText.line(title, font: font, color: color)
    if middle { label.lineBreakMode = .byTruncatingMiddle }
    self.action = action
    self.enabled = enabled
    super.init(frame: .zero)
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(enabled ? .link : .staticText)
    setAccessibilityLabel(title)
    if enabled { TwinPointer.button(self) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  var size: CGSize { TwinUnpackedText.size(label) }
  var ascender: CGFloat { label.font?.ascender ?? 0 }
  override func accessibilityChildren() -> [Any]? { [] }
  override func accessibilityPerformPress() -> Bool {
    guard enabled else { return false }
    action()
    return true
  }
  override func hitTest(_ point: NSPoint) -> NSView? { enabled && frame.contains(point) ? self : nil }
  // Pointer action: none — a link
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a link: opens it as a new page
  override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { action() } }

  override func layout() {
    super.layout()
    TwinUnpackedText.place(label, x: 0, y: 0, width: bounds.width)
  }
}

/// One of Dew's own pages as the page card shows it (`DewPageView`): under the band, cut back behind a Peek.
@MainActor
protocol TwinDewPageView: NSView {
  func setTopInset(_ inset: CGFloat, animation: Animation?)
  func cut(inset: CGFloat, radius: CGFloat, animation: Animation?)
}

extension TwinUnpackedExtensionsPage: TwinDewPageView {}
extension TwinAcknowledgementsPage: TwinDewPageView {}
