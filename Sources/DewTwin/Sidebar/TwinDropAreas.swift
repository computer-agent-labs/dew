import AppKit
import DewCore

/// A dashed drop outline (`PageDropOutline`): 2 pt, round, 4 on 6 off, inside its rect, its colour at 50 % (lit: 100 %,
/// on its colour at 12 %).
@MainActor
final class TwinDropOutline {
  let layer = TwinStillShapeLayer()

  init() {
    layer.lineWidth = 2
    layer.lineCap = .round
    layer.lineDashPattern = [4, 6]
    layer.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
  }

  func update(_ rect: CGRect, in bounds: CGRect, color: NSColor, lit: Bool, cornerRadius: CGFloat = Metrics.tabRowCornerRadius,
              appearance: NSAppearance) {
    layer.frame = bounds
    layer.path = TwinShapes.continuous(rect.insetBy(dx: 1, dy: 1), radius: max(0, cornerRadius - 1))
    layer.fillColor = color.opacity(lit ? 0.12 : 0).cgColor(in: appearance)
    layer.strokeColor = color.opacity(lit ? 1 : 0.5).cgColor(in: appearance)
  }
}

/// "Drop a page here …" (Rows/TabListRowsViews.swift's `EmptyTabsDropAreaView`): 13 pt medium, centred, in the
/// section's colour a mild step lighter, 18 pt in, in a dashed outline lit while a page is over it, 5 pt above and below
/// it in its row. Side's grows to show the split screen's icon (22 pt) 10 pt above the text once it fits. A tick of
/// haptic feedback when a page comes over it.
@MainActor
final class TwinEmptyDropArea: NSView {
  private let app: AppState
  private(set) var section: TabListSection
  private let outline = TwinDropOutline()
  private let text = TwinWrapLabel(wrappingLabelWithString: "")
  private let glyph = TwinStillLayer()
  /// The outline's rect: the tour's sidebar step rings it, one part at a time (`.hintAnchor(.sidebarSide / .sidebarPages)`).
  private let hintArea = HintAnchorSpot()
  private var observation: TwinObservation?
  private var wasTargeted = false

  init(app: AppState, section: TabListSection) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("emptyDrop.init", launchTally) }
    self.app = app
    self.section = section
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(outline.layer)
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    layer?.addSublayer(glyph)
    text.alignment = .center
    text.isSelectable = false
    // Lines break where they're full, as today's `Text` does (no strategy evening them out).
    text.lineBreakStrategy = []
    addSubview(text)
    addSubview(hintArea)
    HintAnchors.tag(hintArea, section == .side ? .sidebarSide : .sidebarPages)
    shown = Shown(self)
    observation = TwinObservation(value: { [weak self] in self.map { Shown($0) } ?? Shown() }, changed: { [weak self] _ in
      self?.update()
    })
  }

  /// Whether a page is over it and its section's colour, kept from their observation: `layout()` reads only these.
  private struct Shown: Equatable {
    var targeted = false
    var color = NSColor.clear
    /// Empty Quick's own line (`ShortcutSentences.quickEmpty`), not during a drag (`EmptyAreaCell`).
    var quick = false
    /// Go to Quick's keys as hints show them (`AppState.glyphs(.goToQuick)`); nil when it has none.
    var quickKeys: String?
    init() {}
    @MainActor init(_ view: TwinEmptyDropArea) {
      targeted = view.app.sidebar.tabDrag?.hoveredTarget == .emptyArea(view.section)
      color = view.section == .side ? view.app.palette.accentAlt : view.app.palette.accent
      let ws = view.app.currentWorkspace
      quick = view.app.sidebar.tabDrag == nil && ws?.isQuick == true && ws?.tabs.isEmpty == true
      quickKeys = view.app.glyphs(.goToQuick)
    }
  }
  private var shown = Shown()
  /// The words and ink last set (set again only when either changed).
  private var shownText: (section: TabListSection, quick: Bool, quickKeys: String?, ink: NSColor)?

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func show(_ section: TabListSection) {
    guard section != self.section else { return }
    self.section = section
    HintAnchors.tag(hintArea, section == .side ? .sidebarSide : .sidebarPages)
    // What it watches is read for the new section now, and that's what it compares with next.
    shown = Shown(self)
    wasTargeted = shown.targeted
    observation?.resync()
    needsLayout = true
  }

  private func update() {
    shown = Shown(self)
    let targeted = shown.targeted
    if targeted && !wasTargeted { Haptics.perform(.alignment) }
    wasTargeted = targeted
    needsLayout = true
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("emptyDrop.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    let color = shown.color
    let inset = TabListRowMetrics.emptyDropAreaVerticalInset
    let area = CGRect(x: 0, y: inset, width: bounds.width, height: max(0, bounds.height - 2 * inset))
    outline.update(area, in: bounds, color: color, lit: shown.targeted, appearance: appearance)
    hintArea.frame = area
    let ink = color.highlighted(.mild)
    if shownText?.section != section || shownText?.quick != shown.quick || shownText?.quickKeys != shown.quickKeys || shownText?.ink != ink {
      shownText = (section, shown.quick, shown.quickKeys, ink)
      text.attributedStringValue = NSAttributedString(string: EmptyAreaCopy.text(for: section, quick: shown.quick, quickKeys: shown.quickKeys), attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: ink,
        // No line-break strategy evening the lines out: today's `Text` breaks where a line is full.
        .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; p.lineBreakStrategy = []; return p }(),
      ])
    }
    let inner = area.insetBy(dx: 18, dy: 18)
    // A wrapping field keeps 4 pt either side of its text (its cell's inset and the line fragment's padding, measured:
    // a 210.33 pt line fits from 218.5 pt), and today's `Text` keeps a line a fraction of a point past its width on one
    // line (Quick's first sentence, 210.33 pt in a 210 pt Text): its wrapping width is the inner width + 8.5 (pixel
    // sweep: Quick's "yet." went to the second line).
    let wrapWidth = max(0, inner.width + 8.5)
    text.preferredMaxLayoutWidth = wrapWidth
    let ts = text.sizeThatFits(NSSize(width: wrapWidth, height: .greatestFiniteMagnitude))
    let scale = window?.backingScaleFactor ?? 2
    // Side's icon: once the area is as tall as it'd need (a point short still fits).
    let showsIcon = section == .side
      && area.height + 2 * inset >= TabListRowMetrics.emptyDropAreaHeight(for: section, width: area.width, icon: true) - 1
    var iconHeight: CGFloat = 0
    glyph.isHidden = !showsIcon
    if showsIcon, let image = TwinSymbols.image("rectangle.righthalf.inset.fill.arrow.right", pointSize: 22, color: ink,
                                                appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
      image.apply(to: glyph)
      glyph.bounds = CGRect(origin: .zero, size: image.size)
      iconHeight = image.size.height + 10
    }
    let stackTop = area.midY - (iconHeight + ts.height) / 2
    // On whole pixels as SwiftUI places them; the text's own origin (2 pt inside the label's frame) is the rounded one.
    if showsIcon, let size = glyph.bounds.size as CGSize? {
      glyph.frame = TwinPixel.centred(size, on: CGPoint(x: area.midX, y: stackTop + (iconHeight - 10) / 2), scale: scale)
    }
    // The whole wrapping width (its lines centred in it): framed at the measured width, the cell wrapped its first line
    // again a hair narrower than today's (Quick's "yet." went to the second line).
    text.frame = CGRect(x: inner.minX - 4 - 0.25, y: TwinPixel.round(stackTop + iconHeight, scale: scale), width: wrapWidth,
                        height: ts.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}

/// An open folder without pages (Rows/FolderRowViews.swift's `FolderDropAreaRowView`): "Drop pages here", 12 pt medium
/// in the accent a mild step lighter, centred in a dashed outline lit while a page is over the folder, on the folder's
/// card (indented as its pages, 2 pt above and below in a 40 pt row); right-click is the folder's menu.
@MainActor
final class TwinFolderDropArea: NSView {
  private let app: AppState
  private(set) var folder: PageFolder
  private var card: SidebarRow.CardEdges
  private let slice = TwinCardSlice()
  private let outline = TwinDropOutline()
  private let text = TwinLabel(labelWithString: "Drop pages here")
  private var observation: TwinObservation?

  init(app: AppState, folder: PageFolder, card: SidebarRow.CardEdges) {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("folderDrop.init", launchTally) }
    self.app = app
    self.folder = folder
    self.card = card
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(slice)
    layer?.addSublayer(outline.layer)
    addSubview(text)
    observe()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Today's `the folder's drop area` sets `folderDropArea.<folder>` on a container that isn't an element: each element in it carries the id
  /// (`TwinAccessibility.identified`).
  override func accessibilityChildren() -> [Any]? {
    TwinAccessibility.identified(accessibilityIdentifier(), super.accessibilityChildren() ?? [])
  }

  override var isFlipped: Bool { true }

  func show(_ folder: PageFolder, card: SidebarRow.CardEdges) {
    self.card = card
    if folder !== self.folder {
      self.folder = folder
      observe()
    }
    needsLayout = true
  }

  private func observe() {
    setAccessibilityIdentifier("folderDropArea.\(folder.id.uuidString)")
    E2EViewFramesTwin.tag(self, "folderDropArea.\(folder.id.uuidString)")
    observation?.cancel()
    observation = nil
    shown = Shown(self)
    // The observation on the next turn: a reused cell gets its folder inside the table's layout (`TwinObserveLater`).
    observeLater.start { [weak self] in
      guard let self else { return }
      self.observation = TwinObservation(value: { [weak self] in self.map { Shown($0) } ?? Shown() }, changed: { [weak self] _ in
        guard let self else { return }
        self.shown = Shown(self)
        self.needsLayout = true
      })
      let now = Shown(self)
      if now != self.shown {
        self.shown = now
        self.needsLayout = true
      }
    }
  }

  private let observeLater = TwinObserveLater()

  /// Whether a page is over the folder, the accent and the card's colours, kept from their observation: `layout()` reads
  /// only these.
  private struct Shown: Equatable {
    var lit = false
    var accent = NSColor.clear
    var card = TwinCardSlice.CardColors()
    init() {}
    @MainActor init(_ view: TwinFolderDropArea) {
      lit = view.app.sidebar.tabDrag?.hoveredTarget == .folder(view.folder.id)
      accent = view.app.palette.accent
      card = TwinCardSlice.CardColors(view.app.palette)
    }
  }
  private var shown = Shown()
  private var shownInk: NSColor?

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("folderDrop.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    slice.frame = bounds
    slice.show(card, colors: shown.card)
    let lit = shown.lit
    let top = card.paddingTop
    let row = CGRect(x: FolderMetrics.indent, y: top, width: max(0, bounds.width - FolderMetrics.indent - FolderMetrics.cardInset),
                     height: max(0, bounds.height - top - card.paddingBottom))
    let area = row.insetBy(dx: 0, dy: 2)
    outline.update(area, in: bounds, color: shown.accent, lit: lit, appearance: appearance)
    let ink = shown.accent.highlighted(.mild)
    if ink != shownInk {
      shownInk = ink
      text.attributedStringValue = NSAttributedString(string: "Drop pages here", attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: ink,
      ])
    }
    let ts = text.intrinsicContentSize
    text.frame = CGRect(x: area.midX - ts.width / 2, y: area.midY - ts.height / 2, width: min(ts.width, area.width), height: ts.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // Pointer action: folder-menu
  override func menu(for event: NSEvent) -> NSMenu? {
    TwinMenus.menu(TwinFolderMenu.items(for: folder, app: app))
  }
}
