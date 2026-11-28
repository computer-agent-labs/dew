import AppKit
import DewCore

/// Today's `DewMenuList.hiddenWindow` (DewCore's SwiftUI list): the identifier a list window hidden from agents carries,
/// which `dew ui state` (DewCommands+UIState, shared) leaves out. The twin's own lists set the same identifier.
enum DewMenuList {
  static let hiddenWindow = NSUserInterfaceItemIdentifier("dew.menuList.hidden")
  /// The create menu's.
  static let rowHeight: CGFloat = 32
  static let minWidth: CGFloat = 140
  static let maxWidth: CGFloat = 280
  /// About eleven rows; more scroll.
  static let maxHeight: CGFloat = 360
  /// The sidebar's pill corners, less the 6 pt the rows sit in from the list's edge.
  static let rowRadius: CGFloat = Metrics.tabRowCornerRadius - 2
  /// A whole-rows list's widest: a corner card's width.
  static let wholeRowsMaxWidth: CGFloat = 350
  /// Room kept from the screen's visible edges.
  static let screenMargin: CGFloat = 12

  /// A whole-rows list's widest on the screen now: `wholeRowsMaxWidth`, less where the screen's visible frame is narrower.
  @MainActor static func wholeRowsWidth(on screen: NSScreen? = NSScreen.main) -> CGFloat {
    min(wholeRowsMaxWidth, (screen?.visibleFrame.width ?? wholeRowsMaxWidth + 2 * screenMargin) - 2 * screenMargin)
  }
}

/// The rows Dew's list draws from its items, and how the keys move through them (DewCore's `DewMenuListRows`, which
/// lives in today's SwiftUI file).
enum DewMenuListRows {
  enum Row {
    /// An item with an action; `enabled` is false when it or the submenu it's in is off.
    case action(DewMenuItem, enabled: Bool)
    /// A section's or submenu's title, over its items.
    case header(String)
    case divider

    /// It runs when picked.
    var runs: Bool {
      guard case .action(_, let enabled) = self else { return false }
      return enabled
    }
  }

  /// `items` as rows: a section's and a submenu's items follow its title, inline; a submenu that's off turns its items off.
  static func rows(_ items: [DewMenuItem], enabled: Bool = true) -> [Row] {
    items.flatMap { item -> [Row] in
      switch item.kind {
      case .action: [.action(item, enabled: enabled && item.enabled)]
      case .divider: [.divider]
      case .section(let children): (item.title.isEmpty ? [] : [.header(item.title)]) + rows(children, enabled: enabled)
      case .submenu(let children): [.header(item.title)] + rows(children, enabled: enabled && item.enabled)
      }
    }
  }

  /// The rows that run, by index.
  static func runnable(_ rows: [Row]) -> [Int] { rows.indices.filter { rows[$0].runs } }

  /// ↑ (`step` -1) or ↓ (1): the next row that runs from `selected`, staying at the ends; from none, the first (↓) or
  /// the last (↑). Nil when no row runs.
  static func move(_ selected: Int?, by step: Int, in rows: [Row]) -> Int? {
    let runnable = runnable(rows)
    guard !runnable.isEmpty else { return nil }
    guard let selected, let current = runnable.firstIndex(of: selected) else {
      return step > 0 ? runnable.first : runnable.last
    }
    return runnable[min(max(0, current + step), runnable.count - 1)]
  }

  /// The row Return or Space runs: the picked one, when it runs; nothing when none is picked.
  static func pick(_ selected: Int?, in rows: [Row]) -> Int? {
    guard let selected, rows.indices.contains(selected), rows[selected].runs else { return nil }
    return selected
  }
}

/// Dew's own list for a control's menu (DewCore's `DewMenuList` / `.dewMenuList`, in AppKit): in Dew's popover under the
/// control (`DewPopover`, `.transient`), on the theme's background, rows 32 pt (6 pt in, 2 apart) like the sidebar's
/// create menu: a title (13 pt medium, one line, cut with …), an icon or check in a 16 pt column when any row has one, a
/// section's title (11 pt semibold, grey), a divider as a hairline at 60 %. The pointer or ↑ ↓ pick a row (primary at
/// 8 %, easing over 0.1 s; 14 % pressed), a click or Return / Space run it, Esc or a click outside closes it. Its window
/// takes the keyboard as it shows. 140 to 280 pt wide, at most 360 tall (more rows are cut: no list this long is shown
/// in the twin yet).
@MainActor
final class TwinDewMenuList: NSView, NSPopoverDelegate {
  private unowned let app: AppState
  private let rows: [DewMenuListRows.Row]
  private let id: String
  private let hiddenFromAgents: Bool
  /// Every row whole (`DewMenuList.wholeRows`): as wide as its longest row up to `DewMenuList.wholeRowsWidth`,
  /// past that a row wraps with no line cap and no …, at least 32 pt, its check on its first line's middle (design rule S6); more
  /// rows than `maxHeight` scroll.
  // Design exception K12: wider than a menu's 140 to 280 and taller than its 32 pt rows: truncation hides what the
  // person grants.
  private let wholeRows: Bool
  /// Where the rows sit: the list itself, or (`wholeRows`) a scroll view's document.
  private let scroll: NSScrollView?
  private let document = Flipped()
  private var views: [NSView] = []
  private var selected: Int? { didSet { if selected != oldValue { for view in views { (view as? RowView)?.needsLayout = true } } } }
  private weak var popover: DewPopover?
  private var onClose: (() -> Void)?

  init(app: AppState, items: [DewMenuItem], id: String, label: String, hiddenFromAgents: Bool = false, wholeRows: Bool = false) {
    self.app = app
    rows = DewMenuListRows.rows(items)
    self.id = id
    self.hiddenFromAgents = hiddenFromAgents
    self.wholeRows = wholeRows
    if wholeRows {
      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.scrollerStyle = .overlay
      scroll.verticalScrollElasticity = .allowed
      scroll.documentView = document
      self.scroll = scroll
    } else {
      scroll = nil
    }
    super.init(frame: .zero)
    wantsLayer = true
    if let scroll { addSubview(scroll) }
    let container: NSView = scroll == nil ? self : document
    let leading = rows.contains { row in
      guard case .action(let item, _) = row else { return false }
      return item.checked || item.image != nil || item.systemImage != nil
    }
    for (index, row) in rows.enumerated() {
      let view: NSView
      switch row {
      case .action(let item, let enabled):
        let rowView = RowView(item: item, enabled: enabled, leading: leading, index: index, list: self, wraps: wholeRows)
        rowView.setAccessibilityIdentifier("\(id).\(index)")
        E2EViewFramesTwin.tag(rowView, "\(id).\(index)")
        view = rowView
      case .header(let title):
        let label = TwinLabel(labelWithString: title)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityRole(NSAccessibility.Role(rawValue: "AXHeading"))
        E2EViewFramesTwin.tag(label, "\(id).\(index)")
        view = label
      case .divider:
        let line = NSView()
        line.wantsLayer = true
        view = line
      }
      container.addSubview(view)
      views.append(view)
    }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel(label)
    setAccessibilityIdentifier(id)
    E2EViewFramesTwin.tag(self, id)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  private func rowHeight(_ index: Int, width: CGFloat = 0) -> CGFloat {
    switch rows[index] {
    case .action(let item, _):
      guard wholeRows, let row = views[index] as? RowView else {
        return item.subtitle == nil ? DewMenuList.rowHeight : DewMenuList.rowHeight + 10
      }
      return row.height(width: width)
    case .header: return (index == 0 ? 2 : 6) + ceil(NSFont.systemFont(ofSize: 11, weight: .semibold).boundingRectForFont.height) + 2
    case .divider: return 9
    }
  }

  /// `DewMenuListFrame`: as wide as its widest row, from `minWidth` to `maxWidth`, and as tall as its rows up to `maxHeight`.
  var listSize: CGSize {
    var widest: CGFloat = 0
    for (index, row) in rows.enumerated() {
      switch row {
      case .action: widest = max(widest, (views[index] as? RowView)?.idealWidth ?? 0)
      case .header: widest = max(widest, ((views[index] as? NSTextField)?.intrinsicContentSize.width ?? 0) - 4 + 16)
      case .divider: break
      }
    }
    let width = min(max(widest + 12, DewMenuList.minWidth), wholeRows ? DewMenuList.wholeRowsWidth(on: window?.screen ?? NSScreen.main) : DewMenuList.maxWidth)
    return CGSize(width: width, height: min(contentHeight(width: width), DewMenuList.maxHeight))
  }

  /// Every row's height at `width` (the list's), the gaps and the 6 pt in from its edges.
  private func contentHeight(width: CGFloat) -> CGFloat {
    12 + rows.indices.reduce(0) { $0 + rowHeight($1, width: width - 12) } + CGFloat(max(0, rows.count - 1)) * 2
  }

  /// In the popover now: its fill goes to the bubble's clip, its superview (`TwinPopoverFill`), over the tip too.
  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    // Filled solid with the theme's background (the list was see-through over a card's words; main
    // d232ae139), 60 pt past its edges as today's (`.background(… .padding(-60))`): the tip too, which showed bare glass.
    TwinPopoverFill.apply(app.palette.background.withAlphaComponent(1).cgColor(in: appearance), to: self)
    if let scroll {
      scroll.frame = bounds
      document.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(bounds.height, contentHeight(width: bounds.width)))
    }
    var y: CGFloat = 6
    let w = bounds.width - 12
    for (index, view) in views.enumerated() {
      if index > 0 { y += 2 }
      let h = rowHeight(index, width: w)
      switch rows[index] {
      case .action:
        view.frame = CGRect(x: 6, y: y, width: w, height: h)
      case .header:
        let label = view as? NSTextField
        let lh = ceil(label?.intrinsicContentSize.height ?? 13)
        view.frame = CGRect(x: 6 + 8 - 2, y: y + (index == 0 ? 2 : 6), width: w - 16 + 4, height: lh)
      case .divider:
        view.frame = CGRect(x: 6 + 8, y: y + 4, width: w - 16, height: 1)
        view.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(NSColor.separatorColor.alphaComponent * 0.6).cgColor(in: appearance)
      }
      y += h
    }
  }

  // MARK: Showing

  /// Shows it under `anchor` (`dewPopover(isPresented:arrowEdge: .bottom)`), in the window's light or dark; `closed` runs
  /// once it has closed. Hidden from agents: `dew ui state` doesn't list its window.
  @discardableResult
  func present(from anchor: NSView, closed: @escaping () -> Void) -> DewPopover {
    let controller = NSViewController()
    controller.view = self
    let popover = DewPopover()
    popover.behavior = .transient
    popover.contentViewController = controller
    popover.delegate = self
    self.popover = popover
    onClose = closed
    // The theme's light or dark (Increase Contrast's where asked), kept as the theme changes while it's open, with the
    // list's own look and fill (today's list re-reads both).
    popover.followTheme(app, highContrast: true) { [weak self, weak popover] in
      guard let self, let popover else { return }
      if self.appearance?.name != popover.appearance?.name { self.appearance = popover.appearance }
      self.needsLayout = true
    }
    appearance = popover.appearance
    frame.size = listSize
    popover.contentSize = frame.size
    popover.show(relativeTo: anchor.bounds, of: anchor, side: .bottom)
    if hiddenFromAgents { popover.window?.identifier = DewMenuList.hiddenWindow }
    // The keyboard: its window takes it as it shows.
    window?.makeFirstResponder(self)
    return popover
  }

  func close() { popover?.close() }

  var isShown: Bool { popover?.isShown == true }

  nonisolated func popoverDidClose(_ notification: Notification) {
    MainActor.assumeIsolated {
      onClose?()
      onClose = nil
    }
  }

  // MARK: Keys

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 125: move(1)  // ↓
    case 126: move(-1)  // ↑
    case 36, 76, 49: runSelected()  // Return, Enter, Space
    case 53: close()  // Esc
    default: super.keyDown(with: event)
    }
  }

  override func cancelOperation(_ sender: Any?) { close() }

  private func move(_ step: Int) { selected = DewMenuListRows.move(selected, by: step, in: rows) }

  private func runSelected() {
    guard let row = DewMenuListRows.pick(selected, in: rows) else { return }
    run(row)
  }

  /// Closes the list and runs the row (its action decides whether whoever pressed it may).
  fileprivate func run(_ index: Int) {
    guard let index = DewMenuListRows.pick(index, in: rows), case .action(let item, _) = rows[index],
          case .action(let action) = item.kind else { return }
    close()
    action()
  }

  fileprivate func hover(_ index: Int, inside: Bool) {
    if inside, rows[index].runs { selected = index } else if selected == index { selected = nil }
  }

  fileprivate func isSelected(_ index: Int) -> Bool { selected == index }

  /// One row that runs (`actionRow` with `DewMenuRowStyle`).
  private final class RowView: NSView {
    private let item: DewMenuItem
    private let enabled: Bool
    private let leading: Bool
    private let index: Int
    private unowned let list: TwinDewMenuList
    private let fill = TwinStillLayer()
    private let glyph = TwinStillLayer()
    private let label = TwinLabel(labelWithString: "")
    /// Its second line (`DewMenuItem.subtitle`): 11 pt, secondary, whole.
    private let detail = TwinLabel(labelWithString: "")
    private var pressed = false
    private var tracking: NSTrackingArea?
    private var hover = TwinHoverAfterMove()
    /// `wholeRows`: the title wraps as it needs, its check on the first line's middle.
    private let wraps: Bool
    /// One line of the 13 pt medium title (`DewMenuList.wholeRowLine`).
    static let line: CGFloat = 16

    init(item: DewMenuItem, enabled: Bool, leading: Bool, index: Int, list: TwinDewMenuList, wraps: Bool = false) {
      self.item = item
      self.enabled = enabled
      self.leading = leading
      self.index = index
      self.list = list
      self.wraps = wraps
      super.init(frame: .zero)
      wantsLayer = true
      layer?.addSublayer(fill)
      layer?.addSublayer(glyph)
      label.font = .systemFont(ofSize: 13, weight: .medium)
      if wraps {
        label.lineBreakMode = .byWordWrapping
        label.maximumNumberOfLines = 0
        label.cell?.wraps = true
        label.cell?.truncatesLastVisibleLine = false
      } else {
        label.lineBreakMode = .byTruncatingTail
      }
      label.stringValue = item.title
      addSubview(label)
      if let subtitle = item.subtitle {
        detail.font = .systemFont(ofSize: 11)
        detail.lineBreakMode = .byTruncatingMiddle
        detail.stringValue = subtitle
        addSubview(detail)
      }
      // An off row fades whole; one with a second line keeps that line readable (it says why), its title and icon in the
      // disabled ink instead (as today's `ComposerMenuRowView`).
      alphaValue = enabled || item.subtitle != nil ? 1 : 0.4
      setAccessibilityElement(true)
      setAccessibilityRole(.button)
      setAccessibilityLabel(item.title)
      setAccessibilityEnabled(enabled)
      TwinPointer.button(self) { enabled }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    var idealWidth: CGFloat {
      8 + (leading ? 16 + 8 : 0) + max(label.intrinsicContentSize.width, item.subtitle == nil ? 0 : detail.intrinsicContentSize.width) - 4 + 8
    }

    /// The words' room in a row `width` wide.
    private func labelWidth(_ width: CGFloat) -> CGFloat { max(0, width - 8 - (leading ? 16 + 8 : 0) - 8) }

    private func labelHeight(_ width: CGFloat) -> CGFloat {
      ceil(label.sizeThatFits(NSSize(width: labelWidth(width) + 4, height: .greatestFiniteMagnitude)).height)
    }

    /// A wrapped row's height: its lines and 8 pt over and under the first, at least `rowHeight`.
    func height(width: CGFloat) -> CGFloat {
      max(DewMenuList.rowHeight, labelHeight(width) + (DewMenuList.rowHeight - Self.line))
    }

    override func accessibilityPerformPress() -> Bool {
      list.run(index)
      return true
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let selected = enabled && list.isSelected(index)
      TwinShapes.fill(fill, bounds, radius: DewMenuList.rowRadius)
      let color = NSColor.labelColor.opacity(pressed ? 0.14 : selected ? 0.08 : 0).cgColor(in: appearance)
      TwinLayerMotion.replace(fill, "backgroundColor", to: color, animation: AnimationPolicy.app(.easeOut(duration: 0.1)))
      let ink: NSColor = !enabled && item.subtitle != nil ? .disabledControlTextColor : item.role == .destructive ? .systemRed : .labelColor
      var x: CGFloat = 8
      // The check's line: the row's middle, or a wrapped row's first line's.
      let mid = wraps ? (DewMenuList.rowHeight - Self.line) / 2 + Self.line / 2 : bounds.height / 2
      if leading {
        let scale = window?.backingScaleFactor ?? 2
        TwinSymbols.clear(glyph); glyph.contents = nil
        if item.checked, let g = TwinSymbols.image("checkmark", pointSize: 12, weight: .semibold, color: ink, appearance: appearance, scale: scale) {
          g.apply(to: glyph)
          glyph.frame = CGRect(x: x + (16 - g.size.width) / 2, y: mid - g.size.height / 2, width: g.size.width, height: g.size.height)
        } else if let image = item.image {
          TwinSymbols.clear(glyph); glyph.contents = image
          glyph.contentsGravity = .resizeAspect
          glyph.frame = CGRect(x: x, y: mid - 8, width: 16, height: 16)
        } else if let symbol = item.systemImage,
                  let g = TwinSymbols.image(symbol, pointSize: 13, color: ink, appearance: appearance, scale: scale) {
          g.apply(to: glyph)
          glyph.frame = CGRect(x: x + (16 - g.size.width) / 2, y: mid - g.size.height / 2, width: g.size.width, height: g.size.height)
        }
        x += 16 + 8
      }
      label.textColor = ink
      if wraps {
        let h = labelHeight(bounds.width)
        label.frame = CGRect(x: x - 2, y: (DewMenuList.rowHeight - Self.line) / 2, width: labelWidth(bounds.width) + 4, height: h)
        return
      }
      let s = label.intrinsicContentSize
      guard item.subtitle != nil else {
        label.frame = CGRect(x: x - 2, y: (bounds.height - s.height) / 2, width: min(s.width, bounds.width - x - 8 + 4), height: s.height)
        return
      }
      // Two lines: the title, then its second line 1 pt under it, the pair centred.
      let d = detail.intrinsicContentSize
      let top = (bounds.height - s.height - d.height - 1) / 2
      label.frame = CGRect(x: x - 2, y: top, width: min(s.width, bounds.width - x - 8 + 4), height: s.height)
      detail.textColor = .secondaryLabelColor
      detail.frame = CGRect(x: x - 2, y: top + s.height + 1, width: min(d.width, bounds.width - x - 8 + 4), height: d.height)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      hover.placed()
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — highlights the row
      let area = NSTrackingArea(rect: .zero, options: TwinHoverAfterMove.trackingOptions, owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — highlights the row
    override func mouseEntered(with event: NSEvent) { if hover.entered() { list.hover(index, inside: true) } }
    // Pointer action: none — highlights the row
    override func mouseMoved(with event: NSEvent) { if hover.moved() { list.hover(index, inside: true) } }
    // Pointer action: none — highlights the row
    override func mouseExited(with event: NSEvent) { if hover.exited() { list.hover(index, inside: false) } }

    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {
      guard enabled else { return }
      pressed = true
      needsLayout = true
    }

    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      guard pressed else { return }
      pressed = false
      needsLayout = true
      if bounds.contains(convert(event.locationInWindow, from: nil)) { list.run(index) }
    }
  }

  /// The rows' document in a whole-rows list's scroll view.
  final class Flipped: NSView {
    override var isFlipped: Bool { true }
  }
}
