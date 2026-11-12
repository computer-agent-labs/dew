import AppKit
import DewCore

/// A page's row in the sidebar's list (Sidebar/Rows/TabRowView.swift, in AppKit and Core Animation): a 36 pt pill in a
/// 40 pt row, its fill by `TabRowPill` (the tint: the accent, at 25 % unless opaque; hovered: two thirds of that; grey: the
/// frame's highlight), embossed while selected or hovered (`TwinEmboss`), the favicon in a 25 pt slot, then the title.
/// A sub-page sits 30 pt in. The list works out the hover from the pointer (`TabListController.reconcileHover`, shared);
/// the row reads it. A click goes where today's does (`AppState.clickTabRow`).
///
/// Built so far: the row at rest and hovered, the click. Not yet: the press travel, the loading progress fill, the ✓ and
/// the lock, the caret and collapse count, the sub-page indicator's line, rename, the context menu, the middle click, the
/// drag source, the done preview, the rename nudge (`TwinStub`).
@MainActor
final class TwinTabRow: NSView {
  private let app: AppState
  private(set) var tab: BrowserTab
  private var section: TabListSection
  private var isSubTab: Bool
  private let fill = CAShapeLayer()
  private let emboss = TwinEmboss()
  private let favicon: TwinFavicon
  private let title = NSTextField(labelWithString: "")
  private var observation: TwinObservation?

  init(app: AppState, tab: BrowserTab, section: TabListSection, isSubTab: Bool) {
    self.app = app
    self.tab = tab
    self.section = section
    self.isSubTab = isSubTab
    favicon = TwinFavicon(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    layerUsesCoreImageFilters = true
    fill.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(emboss.shadow)
    layer?.addSublayer(fill)
    layer?.addSublayer(emboss.light)
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    addSubview(favicon)
    addSubview(title)
    favicon.tab = tab
    setAccessibilityIdentifier("tabRow.\(tab.id.uuidString)")
    observe()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// A recycled cell hands the row another page.
  func show(_ tab: BrowserTab, section: TabListSection, isSubTab: Bool) {
    guard tab !== self.tab || section != self.section || isSubTab != self.isSubTab else { return }
    self.tab = tab
    self.section = section
    self.isSubTab = isSubTab
    favicon.tab = tab
    setAccessibilityIdentifier("tabRow.\(tab.id.uuidString)")
    observe()
  }

  private func observe() {
    observation?.cancel()
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.needsLayout = true })
    needsLayout = true
  }

  private func readState() {
    _ = pill
    _ = tab.titleForTabRow
    _ = tab.liveState.pageReport?.title
    _ = tab.liveState.loadState
    _ = tab.locked
    _ = app.palette.accent
    _ = app.palette.accentAlt
    _ = app.palette.frameHighlight
    _ = app.palette.neutralSelection == nil
    _ = app.preferences.colorScheme
  }

  // MARK: State (TabRowView's)

  private var appletOpen: Bool { app.activeApplet != nil && tab.workspace === app.currentWorkspace }
  private var isHighlighted: Bool { (tab.isPrimary && !appletOpen) || (tab.isSecondary && app.splitScreenShowsSideTab) }
  private var hovered: Bool { tab.liveState.sidebarHover != .none && !app.sidebar.isDragging }

  private var pill: TabRowPill {
    TabRowPill(tab: tab, currentWorkspace: app.currentWorkspace, appletOpen: app.activeApplet != nil,
               sideShown: app.splitScreenShowsSideTab, hovered: hovered, isDragPlaceholder: false)
  }

  /// `tabColor(opaqueAccent: false)`.
  private var fillColor: NSColor {
    let palette = app.palette
    let base = app.preferences.colorScheme == .magic ? palette.accent : (section == .side ? palette.accentAlt : palette.accent)
    let colored = palette.neutralSelection?.page ?? base.opacity(0.25)
    let grey = palette.frameHighlight
    switch pill.fill {
    case .tint: return colored
    case .hover: return palette.neutralSelection == nil ? base.opacity(0.25 * 2 / 3) : grey
    case .grey: return grey
    case .none: return grey.opacity(0)
    }
  }

  // MARK: Layout

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let leading: CGFloat = isSubTab ? Metrics.leftIconWidth + Metrics.tabPadding : 0
    // The pill: 2 pt inside the 40 pt row, 36 pt tall.
    let pillRect = CGRect(x: leading, y: 2, width: max(0, bounds.width - leading), height: Metrics.tabPillHeight)
    fill.frame = bounds
    fill.path = TwinShapes.continuous(pillRect, radius: Metrics.tabRowCornerRadius)
    fill.fillColor = fillColor.cgColor(in: appearance)
    emboss.update(rect: pillRect, cornerRadius: Metrics.tabRowCornerRadius, dark: ColorMath.isDark(appearance), isOn: pill.isEmbossed)
    // Icon slot: 25 pt after 5 pt of padding; the favicon centred in it.
    let slot = CGRect(x: pillRect.minX + Metrics.tabPadding, y: pillRect.minY, width: Metrics.leftIconWidth, height: pillRect.height)
    favicon.frame = CGRect(x: slot.midX - 7.5, y: slot.midY - 7.5, width: 15, height: 15)
    // The title: 13 pt, 5 pt after the slot; dimmed to 70 % once loaded unless it's the shown page; italic for a page
    // that closes by itself or a new page.
    let loaded = tab.isNewPage || tab.liveState.loadState != .notLoaded
    let italic = !tab.locked && tab.isNewPage
    title.font = italic ? NSFontManager.shared.convert(.systemFont(ofSize: 13), toHaveTrait: .italicFontMask) : .systemFont(ofSize: 13)
    title.stringValue = tab.liveState.pageReport?.title ?? tab.titleForTabRow
    title.textColor = loaded ? .labelColor : .secondaryLabelColor
    title.alphaValue = loaded && !isHighlighted ? 0.7 : 1
    let textHeight = ceil(title.intrinsicContentSize.height)
    let textX = slot.maxX + Metrics.tabPadding
    title.frame = CGRect(x: textX, y: pillRect.midY - textHeight / 2, width: max(0, pillRect.maxX - Metrics.tabPadding - 7 - textX),
                         height: textHeight)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // MARK: Click

  override func mouseDown(with event: NSEvent) {
    if event.clickCount >= 2 { TwinStub.notBuilt("rename by double-click") }
  }

  override func mouseUp(with event: NSEvent) {
    guard bounds.contains(convert(event.locationInWindow, from: nil)), event.clickCount == 1 else { return }
    app.clickTabRow(tab, appletOpen: appletOpen)
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    if !tab.isActiveInTabList(appletOpen: appletOpen) { addCursorRect(bounds, cursor: .pointingHand) }
  }
}
