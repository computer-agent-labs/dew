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
    addSubview(text)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.isTargeted
      _ = self.app.palette.accent
      _ = self.app.palette.accentAlt
    }, changed: { [weak self] _ in self?.update() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func show(_ section: TabListSection) {
    guard section != self.section else { return }
    self.section = section
    needsLayout = true
  }

  private var isTargeted: Bool { app.sidebar.tabDrag?.hoveredTarget == .emptyArea(section) }

  private func update() {
    let targeted = isTargeted
    if targeted && !wasTargeted { E2EBackground.performHaptic(.alignment) }
    wasTargeted = targeted
    needsLayout = true
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("emptyDrop.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    let color: NSColor = section == .side ? app.palette.accentAlt : app.palette.accent
    let inset = TabListRowMetrics.emptyDropAreaVerticalInset
    let area = CGRect(x: 0, y: inset, width: bounds.width, height: max(0, bounds.height - 2 * inset))
    outline.update(area, in: bounds, color: color, lit: isTargeted, appearance: appearance)
    let ink = color.highlighted(.mild)
    text.attributedStringValue = NSAttributedString(string: EmptyAreaCopy.text(for: section), attributes: [
      .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: ink,
      .paragraphStyle: { let p = NSMutableParagraphStyle(); p.alignment = .center; return p }(),
    ])
    let inner = area.insetBy(dx: 18, dy: 18)
    text.preferredMaxLayoutWidth = max(0, inner.width)
    let ts = text.sizeThatFits(NSSize(width: max(0, inner.width), height: .greatestFiniteMagnitude))
    // Side's icon: once the area is as tall as it'd need (a point short still fits).
    let showsIcon = section == .side
      && area.height + 2 * inset >= TabListRowMetrics.emptyDropAreaHeight(for: section, width: area.width, icon: true) - 1
    var iconHeight: CGFloat = 0
    glyph.isHidden = !showsIcon
    if showsIcon, let image = TwinSymbols.image("rectangle.righthalf.inset.fill.arrow.right", pointSize: 22, color: ink,
                                                appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
      glyph.contents = image.image
      glyph.contentsScale = image.scale
      glyph.bounds = CGRect(origin: .zero, size: image.size)
      iconHeight = image.size.height + 10
    }
    let stackTop = area.midY - (iconHeight + ts.height) / 2
    if showsIcon { glyph.position = CGPoint(x: area.midX, y: stackTop + (iconHeight - 10) / 2) }
    text.frame = CGRect(x: area.midX - ts.width / 2, y: stackTop + iconHeight, width: ts.width, height: ts.height)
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
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.app.sidebar.tabDrag?.hoveredTarget
      _ = self.app.palette.accent
      _ = self.app.palette.frameHighlight
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  override func layout() {
    let launchTally = TwinLaunchTally.begin()
    defer { TwinLaunchTally.end("folderDrop.layout", launchTally) }
    super.layout()
    let appearance = effectiveAppearance
    slice.frame = bounds
    slice.show(card, palette: app.palette)
    let lit = app.sidebar.tabDrag?.hoveredTarget == .folder(folder.id)
    let top = card.paddingTop
    let row = CGRect(x: FolderMetrics.indent, y: top, width: max(0, bounds.width - FolderMetrics.indent - FolderMetrics.cardInset),
                     height: max(0, bounds.height - top - card.paddingBottom))
    let area = row.insetBy(dx: 0, dy: 2)
    outline.update(area, in: bounds, color: app.palette.accent, lit: lit, appearance: appearance)
    text.attributedStringValue = NSAttributedString(string: "Drop pages here", attributes: [
      .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: app.palette.accent.highlighted(.mild),
    ])
    let ts = text.intrinsicContentSize
    text.frame = CGRect(x: area.midX - ts.width / 2, y: area.midY - ts.height / 2, width: min(ts.width, area.width), height: ts.height)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    TwinMenus.menu(TwinFolderMenu.items(for: folder, app: app))
  }
}
