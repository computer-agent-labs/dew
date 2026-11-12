import AppKit
import DewCore

/// A page's row in the sidebar's list (Sidebar/Rows/TabRowView.swift, in AppKit and Core Animation): a 36 pt pill in a
/// 40 pt row, its fill by `TabRowPill` (the tint: the accent, at 25 % unless opaque; hovered: two thirds of that; grey: the
/// frame's highlight), embossed while selected or hovered (`TwinEmboss`), the favicon in a 25 pt slot, then the title.
/// A sub-page sits 30 pt in. The list works out the hover from the pointer (`TabListController.reconcileHover`, shared);
/// the row reads it. A click goes where today's does (`AppState.clickTabRow`).
///
/// Built so far: the row at rest and hovered, the click, rename, the context menu. Not yet: the press travel, the loading progress fill, the ✓ and
/// the lock, the caret and collapse count, the sub-page indicator's line, Dew Agent's rename suggestion, the folder items in the context menu, the middle click, the
/// drag source, the done preview, the rename nudge (`TwinStub`).
@MainActor
final class TwinTabRow: NSView {
  /// The pointing hand (`TwinPointer`).
  private var pointer: TwinPointer?
  private let app: AppState
  private(set) var tab: BrowserTab
  private var section: TabListSection
  private var isSubTab: Bool
  private let fill = CAShapeLayer()
  private let emboss = TwinEmboss()
  private let favicon: TwinFavicon
  private let title = TwinLabel(labelWithString: "")
  private var observation: TwinObservation?
  /// Rename (TabRowView's `SidebarTextField`): the field over the title, and what's typed.
  private var renameField: SidebarNSTextField?
  /// The dragged page's place in the list (TabRowCell): a dashed outline, lit where it lands.
  private let dropOutline = CAShapeLayer()
  private var mouseDownPoint: CGPoint?
  private var renameText = ""

  init(app: AppState, tab: BrowserTab, section: TabListSection, isSubTab: Bool) {
    self.app = app
    self.tab = tab
    self.section = section
    self.isSubTab = isSubTab
    favicon = TwinFavicon(app: app)
    super.init(frame: .zero)
    pointer = TwinPointer(on: self, wants: { [unowned self] in !self.tab.isActiveInTabList(appletOpen: self.appletOpen) })
    wantsLayer = true
    layerUsesCoreImageFilters = true
    fill.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(emboss.shadow)
    layer?.addSublayer(fill)
    layer?.addSublayer(emboss.light)
    dropOutline.lineWidth = 2
    dropOutline.lineCap = .round
    dropOutline.lineDashPattern = [4, 6]
    dropOutline.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "hidden": NSNull()]
    layer?.addSublayer(dropOutline)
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
    _ = app.sidebar.renamingTabID
    _ = tab.liveState.isDraggedInSidebar
    if tab.liveState.isDraggedInSidebar { _ = app.sidebar.tabDrag?.draggedPosition; _ = app.sidebar.tabDrag?.draggedIsSubTab }
  }

  // MARK: State (TabRowView's)

  private var appletOpen: Bool { app.activeApplet != nil && tab.workspace === app.currentWorkspace }
  private var isHighlighted: Bool { (tab.isPrimary && !appletOpen) || (tab.isSecondary && app.splitScreenShowsSideTab) }
  private var hovered: Bool { tab.liveState.sidebarHover != .none && !app.sidebar.isDragging }

  private var pill: TabRowPill {
    TabRowPill(tab: tab, currentWorkspace: app.currentWorkspace, appletOpen: app.activeApplet != nil,
               sideShown: app.splitScreenShowsSideTab, hovered: hovered, isDragPlaceholder: app.sidebar.tabDrag != nil && tab.liveState.isDraggedInSidebar)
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
    // Dragged: never shown as a page in the list, its place a dashed outline (`PageDropOutline`), lit in its slot.
    let dragged = tab.liveState.isDraggedInSidebar && app.sidebar.tabDrag != nil
    let lit = dragged && app.sidebar.tabDrag?.draggedPosition != nil
    for view in [favicon, title] as [NSView] { view.isHidden = dragged }
    fill.isHidden = dragged
    dropOutline.isHidden = !dragged
    if dragged {
      let color = section == .side ? app.palette.accentAlt : app.palette.accent
      dropOutline.frame = bounds
      dropOutline.path = TwinShapes.continuous(pillRect.insetBy(dx: 1, dy: 1), radius: Metrics.tabRowCornerRadius - 1)
      dropOutline.fillColor = color.opacity(lit ? 0.12 : 0).cgColor(in: appearance)
      dropOutline.strokeColor = color.opacity(lit ? 1 : 0.5).cgColor(in: appearance)
    }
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
    updateRename(frame: CGRect(x: textX, y: pillRect.midY - 8, width: title.frame.width, height: 16))
  }

  private var isRenaming: Bool { app.sidebar.renamingTabID == tab.id }

  /// TabRowView's rename: the field in the title's place (13 pt, the accent's caret), from the page's own custom title
  /// (empty: its title is the placeholder); Return or a click away renames, Esc cancels.
  private func updateRename(frame: CGRect) {
    guard isRenaming else {
      renameField?.removeFromSuperview()
      renameField = nil
      title.isHidden = false
      return
    }
    title.isHidden = true
    let field = renameField ?? {
      let field = SidebarNSTextField(fieldFont: .systemFont(ofSize: 13), autoFocus: true, accent: app.palette.accent)
      field.endsOnClickAway = true
      field.drawsBackground = false
      field.backgroundColor = .clear
      field.isBezeled = false
      field.isBordered = false
      field.focusRingType = .none
      field.usesSingleLineMode = true
      field.lineBreakMode = .byTruncatingTail
      field.cell?.isScrollable = true
      field.cell?.wraps = false
      field.placeholderString = tab.renamePlaceholder
      renameText = tab.overriddenTitle ?? ""
      field.stringValue = renameText
      field.delegate = self
      addSubview(field)
      renameField = field
      if tab.overriddenTitle == nil { TwinStub.notBuilt("Dew Agent's title suggestion in rename") }
      return field
    }()
    field.frame = frame
  }


  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // MARK: Click

  override func mouseDragged(with event: NSEvent) {
    // 10 pt from where it went down: the page is picked up (`tabDragSource`); the drag controller takes it from there.
    guard let start = mouseDownPoint, !app.sidebar.isDragging, renameField == nil else { return }
    let point = convert(event.locationInWindow, from: nil)
    if hypot(point.x - start.x, point.y - start.y) >= 10 {
      mouseDownPoint = nil
      app.dragController.beginTabDrag(tab)
    }
  }

  override func mouseDown(with event: NSEvent) {
    mouseDownPoint = convert(event.locationInWindow, from: nil)
    // A double click renames (TabRowView's `startRename`), not in select mode.
    if event.clickCount == 2, tab.workspace?.isSelectMode != true { app.sidebar.renamingTabID = tab.id }
  }

  /// The page's context menu (`TabRowMenuContent`).
  override func menu(for event: NSEvent) -> NSMenu? {
    TwinMenus.menu(TwinTabRowMenu.items(for: tab, app: app))
  }

  override func mouseUp(with event: NSEvent) {
    defer { mouseDownPoint = nil }
    guard mouseDownPoint != nil, bounds.contains(convert(event.locationInWindow, from: nil)), event.clickCount == 1 else { return }
    app.clickTabRow(tab, appletOpen: appletOpen)
  }

}

extension TwinTabRow: NSTextFieldDelegate {
  func controlTextDidBeginEditing(_ notification: Notification) {
    (notification.object as? SidebarNSTextField)?.configureEditor()
  }

  func controlTextDidChange(_ notification: Notification) {
    renameText = (notification.object as? NSTextField)?.stringValue ?? renameText
  }

  /// A click away keeps what was typed, as Return does.
  func controlTextDidEndEditing(_ notification: Notification) {
    guard isRenaming else { return }
    app.actions.renameTab(tab, as: renameText.trimmingCharacters(in: .whitespaces))
    app.sidebar.renamingTabID = nil
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    switch commandSelector {
    case #selector(NSResponder.insertNewline(_:)):
      textView.selectedRange = NSRange(location: 0, length: (textView.string as NSString).length)
      app.actions.renameTab(tab, as: renameText.trimmingCharacters(in: .whitespaces))
      let app = self.app
      DispatchQueue.main.async { app.sidebar.renamingTabID = nil }
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      renameText = tab.overriddenTitle ?? ""
      app.sidebar.renamingTabID = nil
      return true
    default:
      return false
    }
  }
}
