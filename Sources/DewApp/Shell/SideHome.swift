import AppKit
import DewCore
import UniformTypeIdentifiers

/// A button in `StandardButtonStyle`'s look: its colour (a step lighter hovered, a mild step pressed; an interactive
/// spring between when it animates its hover), r5, its content 10 × 8 pt in by default; held, it (or its content)
/// shrinks to 97 % and springs back (0.2 s, damping 0.3).
@MainActor
class StandardButton: NSView {
  /// The first click into a window that isn't key presses it: with Dew behind another app, a click on a button runs it
  /// (the first-click and background E2E specs, where the window is never key). Without it AppKit kept the click to
  /// make the window key and the button never saw it.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  var action: (() -> Void)? { didSet { if (action == nil) != (oldValue == nil) { Pointer.refresh(self) } } }
  /// `.disabled(_:)`: no hover look, no press, no click and no VoiceOver press; the arrow, not the pointing hand. (Its half
  /// opacity, `StandardButtonStyle.disabledOpacity`, stays with the caller: several fade it on their own spring or
  /// combine it with their own dimming.) Without an action it shows the arrow too.
  var isEnabled = true {
    didSet {
      guard isEnabled != oldValue else { return }
      Pointer.refresh(self)
      setAccessibilityEnabled(isEnabled)
      if !isEnabled, pressed { pressed = false; scale(false) }
      hoverUpdated()
    }
  }

  /// Out of the accessibility tree while it isn't drawn, as a view at opacity 0 is left out.
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && AccessibilityFixes.isDrawn(self) }
  /// A button reads the words in its label as its name: its texts are no elements of their own ("Set as default" was a
  /// text inside the button), and with no name set they are its name.
  override func accessibilityChildren() -> [Any]? { AccessibilityFixes.withoutTexts(super.accessibilityChildren() ?? []) }
  override func accessibilityLabel() -> String? {
    if let label = super.accessibilityLabel(), !label.isEmpty { return label }
    let words = AccessibilityFixes.texts(in: content)
    return words.isEmpty ? nil : words.joined(separator: ", ")
  }
  var color: NSColor = .clear { didSet { if color != oldValue { needsLayout = true } } }

  /// `color` changed under an animation around the button (an outer one: the workspace settings' icon button on the
  /// icon picker's 0.15 s ease): its fill moves there on `animation` (gated by Allow Animations), not at once at the
  /// next layout. Unchanged, a fill under way goes on.
  func setColor(_ new: NSColor, animation: Animation?) {
    guard new != color else { return }
    color = new
    refill(animation)
  }

  /// A colour equal across appearances (a dynamic one) resolves again in the new one: its setter compares first.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
  /// The hover fill instead of `color` a step lighter (`StandardButtonStyle.hoveredColor`); pressed, it a step lighter.
  var hoveredColor: NSColor? { didSet { if hoveredColor != oldValue { needsLayout = true } } }
  /// The pressed fill instead (`StandardButtonStyle.pressedColor`); nil: `hoveredColor` a step lighter, or `color` a
  /// mild step lighter, as before.
  var pressedColor: NSColor? { didSet { if pressedColor != oldValue { needsLayout = true } } }
  var radius: CGFloat = 5 { didSet { layer?.cornerRadius = radius } }
  var scaleAmount: CGFloat? = 0.97
  /// The press shrinks the content only (`.content`), else the whole button.
  var scalesContent = false
  var animatesHover = true
  /// What's drawn in it (its own layout). It answers the first click as the button does (AppKit asks the view under the
  /// click, and the content covers the button).
  let content: NSView = FirstMouseFromSuperview()
  /// The hover look shows: the pointer's on it and it's enabled.
  private(set) var hovering = false
  /// The pointer's on it, kept while it's disabled, so the hover shows again once it's enabled.
  private var pointerInside = false
  private var pressed = false
  private var tracking: NSTrackingArea?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = radius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    content.wantsLayer = true
    addSubview(content)
    setAccessibilityRole(.button)
    setAccessibilityElement(true)
    // Enabled to VoiceOver from the start (a view answers no until it's told; `isEnabled` only tells it on a change).
    setAccessibilityEnabled(isEnabled)
    Pointer.button(self) { [weak self] in self.map { $0.isEnabled && $0.action != nil } ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var fill: NSColor {
    if pressed { return pressedColor ?? hoveredColor?.highlighted(.low) ?? color.highlighted(.mild) }
    if hovering { return hoveredColor ?? color.highlighted(.low) }
    return color
  }

  override func layout() {
    super.layout()
    content.frame = bounds
    layer?.backgroundColor = fill.cgColor(in: effectiveAppearance)
  }

  private func scale(_ on: Bool) {
    guard let amount = scaleAmount, let target = scalesContent ? content.layer : layer else { return }
    let view = scalesContent ? content : self
    let s = on ? amount : 1
    let c = CGPoint(x: view.bounds.width * (0.5 - target.anchorPoint.x), y: view.bounds.height * (0.5 - target.anchorPoint.y))
    var t = CATransform3DMakeTranslation(c.x, c.y, 0)
    t = CATransform3DScale(t, s, s, 1)
    t = CATransform3DTranslate(t, -c.x, -c.y, 0)
    LayerMotion.replace(target, "transform", to: NSValue(caTransform3D: t),
                            animation: AnimationPolicy.app(on ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3)))
  }

  private func refill(animated: Bool) {
    refill(animated ? AnimationPolicy.app(.interactiveSpring()) : nil)
  }

  private func refill(_ animation: Animation?) {
    LayerMotion.replace(layer!, "backgroundColor", to: fill.cgColor(in: effectiveAppearance), animation: animation)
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
  override func mouseEntered(with event: NSEvent) { pointerInside = true; hoverUpdated() }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { pointerInside = false; hoverUpdated() }
  private func hoverUpdated() {
    let shown = pointerInside && isEnabled
    guard shown != hovering else { return }
    hovering = shown
    refill(animated: animatesHover)
    hoverChanged()
  }
  /// A subclass's hover look.
  func hoverChanged() {}
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    guard isEnabled else { return }
    pressed = true; refill(animated: true); scale(true)
  }
  // Pointer action: none — a button
  override func mouseDragged(with event: NSEvent) {
    guard isEnabled else { return }
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    guard inside != pressed else { return }
    pressed = inside
    refill(animated: true)
    scale(inside)
  }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard isEnabled else { return }
    let inside = bounds.contains(convert(event.locationInWindow, from: nil))
    pressed = false
    refill(animated: true)
    scale(false)
    if inside { action?() }
  }

  /// VoiceOver's press runs it as a click does (AXPress); refused while disabled.
  override func accessibilityPerformPress() -> Bool {
    guard isEnabled, let action else { return false }
    action()
    return true
  }
}

/// The split screen's home (Content/SideViews/SideViews.swift's `SplitScreenHomeView`, in AppKit), 20 pt in: "+ New Side
/// Page" (title semibold, with ⇧ Space under it 10 pt down, 30 pt above and below) on the theme's background; then the
/// side views' rows (50 pt, 10 pt apart): their icon (title 2 semibold) and name (title 3 medium) and the shortcut's
/// keys (18 pt text caps at 50 %): Ask Dew, Extensions, Downloads, Send page to side.
@MainActor
final class SplitHome: NSView {
  private let app: AppState
  private let newSide = StandardButton()
  private let newTitle = Label(labelWithString: "")
  private var newCaps: [CALayer] = []
  private var rows: [Row] = []
  /// The palette's colours, stored by its observation (`layout()` reads no @Observable state).
  private var colors = PaletteColors()
  private var observation: StateObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    newSide.scalesContent = true
    newSide.content.addSubview(newTitle)
    newSide.action = { [weak app] in app?.actions.newPage(inSide: true) }
    newSide.setAccessibilityIdentifier("sideView.home.newSidePage")
    newSide.setAccessibilityLabel("New Side Page")
    addSubview(newSide)
    let show: (SideViewType) -> () -> Void = { type in { [weak app] in
      app?.rightPanel.sideViewType = type
      app?.rightPanel.showing = true
    } }
    rows = [
      Row(app: app, icon: "ellipses.bubble.fill", title: "Ask Dew", keys: { app.keycaps(.toggleAssistant) }, id: "sideView.home.askDew") { [weak app] in
        guard let app else { return }
        // Dew Agent's chat opens itself (`ShellExtras.openAskDew`); without it, the panel with only its composer.
        if AppExtras.shell?.openAskDew(app) != true { show(.assistant)() }
      },
      Row(app: app, icon: "puzzlepiece.extension.fill", title: "Extensions", keys: { app.keycaps(.toggleExtensionsManager) },
          id: "sideView.home.extensions", action: show(.extensions)),
      Row(app: app, icon: "arrow.down.circle.fill", title: "Downloads", keys: { nil }, id: "sideView.home.downloads", action: show(.downloadManager)),
      Row(app: app, icon: "rectangle.righthalf.inset.fill.arrow.right", title: "Send page to side", keys: { app.keycaps(.sendToSideView) },
          id: "sideView.home.sendToSide") { [weak app] in
        guard let app, let tab = app.currentWorkspace?.primaryTab else { return }
        app.actions.sendPagesAcross([tab], toSide: true)
      },
    ]
    for row in rows { addSubview(row) }
    take()
    observation = StateObservation(value: { [weak self] in self?.reads() ?? Reads() }, changed: { [weak self] _ in
      self?.take()
      self?.needsLayout = true
    })
    // A Text size change: its words made again and laid out at the new size.
    DewType.observe(self) { [weak self] in
      self?.take()
      self?.needsLayout = true
    }
  }

  /// What it shows: the palette's colours and each row's keys (a shortcut changed in Settings).
  private func reads() -> Reads {
    var reads = Reads()
    reads.add(PaletteColors(app.palette))
    for row in rows { reads.add(row.currentKeys()) }
    return reads
  }

  private func take() {
    colors = PaletteColors(app.palette)
    for row in rows { row.take(colors: colors) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    let inner = bounds.insetBy(dx: 20, dy: 20)
    // "+ New Side Page": 22 pt semibold (`.title`), ⇧ Space under it.
    let titleFont = DewType.font(22, weight: .semibold)
    let text = NSMutableAttributedString()
    if let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: DewType.size(22), weight: .semibold)) {
      let attachment = NSTextAttachment()
      attachment.image = plus
      text.append(NSAttributedString(attachment: attachment))
    }
    text.append(NSAttributedString(string: " New Side Page"))
    text.addAttributes([.font: titleFont, .foregroundColor: NSColor.labelColor], range: NSRange(location: 0, length: text.length))
    newTitle.attributedStringValue = text
    newTitle.lineBreakMode = .byTruncatingTail
    let ts = newTitle.intrinsicContentSize
    for cap in newCaps { cap.removeFromSuperlayer() }
    newCaps = []
    let caps = ["shift", "space"].compactMap { Keycap.image($0, style: .secondary, colors: colors, appearance: appearance, scale: scale) }
    let capsWidth = caps.reduce(0) { $0 + $1.layout.width } + CGFloat(max(0, caps.count - 1)) * 5
    let capsHeight = caps.map(\.layout.height).max() ?? 24
    let buttonHeight = 30 + ts.height + 10 + capsHeight + 30
    newSide.color = colors.background
    newSide.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: buttonHeight)
    newTitle.frame = CGRect(x: max(0, (inner.width - ts.width) / 2), y: 30, width: min(ts.width, inner.width), height: ts.height)
    if let host = newSide.content.layer {
      var x = (inner.width - capsWidth) / 2
      for drawn in caps {
        var placed: [CALayer] = []
        Keycap.place([drawn], in: &placed, parent: host, x: x, midY: 30 + ts.height + 10 + capsHeight / 2, scale: scale)
        newCaps += placed
        x += drawn.layout.width + 5
      }
    }
    var y = newSide.frame.maxY + 10
    for row in rows {
      row.color = colors.background
      row.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: 50)
      row.needsLayout = true
      y += 50 + 10
    }
  }

  /// A side view's row: icon (title 2 semibold, 5 pt more after it), name (title 3 medium), the keys at 50 %; 10 pt in.
  final class Row: StandardButton {
    private let app: AppState
    private let icon: String
    private let title = Label(labelWithString: "")
    private let glyph = StillLayer()
    private let keys: () -> [String]?
    private var caps: [CALayer] = []
    /// Its keys and the palette's colours as its home's observation last stored them.
    private var shownKeys: [String]?
    private var colors = PaletteColors()

    func currentKeys() -> [String]? { keys() }

    func take(colors: PaletteColors) {
      self.colors = colors
      shownKeys = keys()
      needsLayout = true
    }

    init(app: AppState, icon: String, title: String, keys: @escaping () -> [String]?, id: String, action: @escaping () -> Void) {
      self.app = app
      self.icon = icon
      self.keys = keys
      super.init(frame: .zero)
      animatesHover = false
      self.action = action
      self.title.stringValue = title
      DewType.track(self.title, 15, weight: .medium)
      self.title.textColor = .labelColor
      content.addSubview(self.title)
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      content.layer?.addSublayer(glyph)
      setAccessibilityLabel(title)
      setAccessibilityIdentifier(id)
      ViewAnchors.tag(self, id)
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      var x: CGFloat = 10
      if let image = SymbolImages.image(icon, pointSize: 17, weight: .semibold, color: .labelColor, appearance: appearance, scale: scale) {
        image.apply(to: glyph)
        glyph.bounds = CGRect(origin: .zero, size: image.size)
        glyph.position = CGPoint(x: x + image.size.width / 2, y: bounds.midY)
        x += image.size.width + 5 + 5
      }
      for cap in caps { cap.removeFromSuperlayer() }
      caps = []
      var end = bounds.width - 10
      // VoiceOver: the title, then its keys as `KeycapText` says them ("New Side Page, shift space").
      // (nil: no keys at all; [] an unbound command, an empty keycap text that still takes the 5 pt.)
      let shownKeys = self.shownKeys
      let spoken = shownKeys.map(Keycap.spokenKeys) ?? ""
      setAccessibilityLabel(spoken.isEmpty ? title.stringValue : "\(title.stringValue), \(spoken)")
      if let shownKeys, let host = content.layer {
        // `ContentKeyCapRow(style: .text)`: one tight line of text, "⌘Z" (`KeycapText`).
        let drawn = Keycap.row(shownKeys, size: 18, style: .text, colors: colors, appearance: appearance, scale: scale)
        let w = drawn.reduce(0) { $0 + $1.layout.width }
        end -= w
        Keycap.place(drawn, in: &caps, parent: host, x: end, midY: bounds.midY, scale: scale)
        for cap in caps { cap.opacity = 0.5 }
        // The HStack's 5 pt between the title and the keys.
        end -= 5
      }
      let ts = title.intrinsicContentSize
      title.frame = CGRect(x: x - 2, y: (bounds.height - ts.height) / 2, width: max(0, min(ts.width, end - x + 4)), height: ts.height)
    }
  }
}

/// The downloads side view, in the right panel's own look (Ask Dew's list, `SidePanelHeader`): its header (‹ Back to
/// the side home, "Downloads" centred in the panel's title font, Clear all on the right in Back's quiet style), then a
/// tile per download, newest first, 15 pt in and 6 pt apart as the Extensions panel's tiles, or the empty state.
///
/// A row is on the Extensions panel's tile (`ExtensionManagerTile.fill`, r8): the file's icon (32 pt), its name (13
/// medium, struck through when cancelled, two lines at most) and one line under it: when it started, how much has come
/// in while it runs, "Paused", "Cancelled", the name Dew Agent replaced (struck through), or a failure or Safe
/// Browsing's warning in the failure colour. A running one has its 3 pt bar under the words; a flagged one's tile is
/// tinted in the failure colour. A finished one takes the pointer: hovered, its tile brightens, and a click opens it (a
/// PDF in a Dew page, anything else in its Mac app); its magnifying glass (the row icon button, shown on hover) shows
/// it in Finder. Actions keep their place at rest, so nothing moves on hover (design rule S4): Undo (a renamed file),
/// Keep and ✕ Delete (a flagged one), and a running one's ✕ shown on hover.
@MainActor
final class DownloadsSide: NSView {
  private let app: AppState
  private let back = DewAgentBackButton()
  private let title = Label(labelWithString: "Downloads")
  private let clear = BasicButton(title: "Clear all", font: DewType.font(13))
  private let scroll = NSScrollView()
  private let list = FlippedList()
  private let empty = EmptyState()
  private var rows: [Int: Row] = [:]
  private var observation: StateObservation?
  /// What it shows, stored by its observation: the downloads, each as its row shows it, and the
  /// palette's colours. `layout()` and the rows read only these.
  private var entries: [(entry: DownloadEntry, shown: EntryShown)] = []
  private var colors = PaletteColors()

  /// The tiles' room from the panel's edges and under the header (the Extensions panel's), and between tiles.
  static let listInset: CGFloat = 15
  static let listTop: CGFloat = 10
  static let rowGap: CGFloat = 6

  /// A download as its row shows it.
  struct EntryShown: Equatable {
    var filename: String
    var destination: URL?
    var state: DownloadState
    var danger: DownloadDanger
    var tidied: DownloadRename?
    var progress: Double
    var received: Int64
    var total: Int64

    @MainActor init(_ entry: DownloadEntry) {
      filename = entry.filename
      destination = entry.destination
      state = entry.state
      danger = entry.danger
      tidied = entry.tidied
      progress = entry.progress
      received = entry.received
      total = entry.total
    }

    var isActive: Bool { state == .inProgress || state == .paused }
    var isPDF: Bool { destination?.pathExtension.lowercased() == "pdf" }
    var isFailed: Bool { if case .failed = state { return true } else { return false } }
    /// Safe Browsing flagged it and it waits for Keep or Delete.
    var isFlagged: Bool { danger != .none && isActive }
    var showsBar: Bool { state == .inProgress && danger == .none }
    /// A click on the row opens it: a PDF in a Dew page, anything else in its default Mac app.
    var opens: Bool { state == .completed }
  }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    back.action = { [weak self] in self?.goBack() }
    back.setAccessibilityIdentifier("sideView.downloads.back")
    ViewAnchors.tag(back, "sideView.downloads.back")
    // Design exception T1: the right panel's title, 17 pt bold, shared with Ask Dew and Extensions; the three move to the
    // ladder together
    title.font = SidePanelHeader.titleFont
    title.textColor = .labelColor
    title.lineBreakMode = .byTruncatingTail
    clear.action = { [weak self] in self?.clearAll() }
    clear.setAccessibilityLabel("Clear all")
    clear.setAccessibilityIdentifier("sideView.downloads.clearAll")
    ViewAnchors.tag(clear, "sideView.downloads.clearAll")
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = list
    for view in [back, title, clear, scroll, empty] as [NSView] { addSubview(view) }
    take()
    observation = StateObservation(value: { [weak self] in self?.reads() ?? Reads() }, changed: { [weak self] _ in
      self?.take()
      self?.needsLayout = true
    })
    // A Text size change: its words made again and laid out at the new size.
    DewType.observe(self) { [weak self] in
      self?.take()
      self?.needsLayout = true
    }
  }

  /// Each download (by identity) as its row shows it, and the palette's colours: a progress tick that moves no bar
  /// pixel still changes `progress`, but a write of the same values lays nothing out.
  private func reads() -> Reads {
    var reads = Reads()
    for entry in app.downloads.entries {
      reads.same(entry)
      reads.add(EntryShown(entry))
    }
    reads.add(PaletteColors(app.palette))
    return reads
  }

  private func take() {
    entries = app.downloads.entries.map { ($0, EntryShown($0)) }
    colors = PaletteColors(app.palette)
    for (entry, shown) in entries { rows[entry.id]?.take(shown, colors: colors) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  private func goBack() { app.rightPanel.sideViewType = .home }
  private func clearAll() { app.downloads.clearInactive() }

  override func layout() {
    super.layout()
    let scale = window?.backingScaleFactor ?? 2
    // Ask Dew's list's header (`SidePanelHeader.headerRows`): 1 pt in, Back 15 pt in, the title 15 pt down; the tiles
    // 10 pt under the header. Its rows are as tall as with the list's icon buttons, so Back and the title don't move when
    // the panel goes from one to the other. Clear all mirrors Back on its line; the title is centred on the panel.
    let inner = bounds.insetBy(dx: 1, dy: 1)
    let bs = back.fittingSize
    let cs = clear.fittingSize
    let font = SidePanelHeader.titleFont
    let line = ceil((font.ascender - font.descender + font.leading) * scale) / scale
    let ts = title.intrinsicContentSize
    let titleLine = max(ceil(ts.height), line)
    let head = SidePanelHeader.headerRows(titleTop: 15, titleLine: titleLine, back: bs.height, icons: SidePanelHeader.listIconsHeight)
    let headerHeight = head.height
    let backY = (inner.minY + head.buttonsTop + 3).rounded()
    back.frame = CGRect(x: inner.minX + 15, y: backY, width: bs.width, height: bs.height)
    // Only while there's something to clear (a running download stays).
    clear.isHidden = !entries.contains { !$0.shown.isActive }
    clear.frame = CGRect(x: inner.maxX - 15 - cs.width, y: Pixel.round(backY + (bs.height - cs.height) / 2, scale: scale),
                         width: cs.width, height: cs.height)
    let available = max(0, inner.width - 2 * (15 + max(bs.width, cs.width) + 8))
    let textWidth = min(ceil(ts.width) - 4, available)
    let tx = (inner.minX + (inner.width - textWidth) / 2).rounded(.down)
    title.frame = CGRect(x: tx - 2, y: inner.minY + head.titleTop, width: textWidth + 4, height: titleLine)
    // The list runs edge to edge under the header (its scroll bar at the panel's edge); the tiles sit 15 pt in.
    let listTop = inner.minY + headerHeight
    let below = CGRect(x: bounds.minX, y: listTop, width: bounds.width, height: max(0, bounds.maxY - listTop))
    scroll.frame = below
    empty.frame = below
    empty.isHidden = !entries.isEmpty
    scroll.isHidden = entries.isEmpty
    let rowWidth = max(0, below.width - 2 * Self.listInset)
    var seen = Set<Int>()
    var y = Self.listTop
    for (entry, shown) in entries {
      let row = rows[entry.id] ?? {
        let row = Row(app: app, entry: entry)
        row.take(shown, colors: colors)
        list.addSubview(row)
        rows[entry.id] = row
        return row
      }()
      seen.insert(entry.id)
      let h = row.height(width: rowWidth)
      row.frame = CGRect(x: Self.listInset, y: y, width: rowWidth, height: h)
      row.needsLayout = true
      y += h + Self.rowGap
    }
    for (id, row) in rows where !seen.contains(id) { row.removeFromSuperview(); rows[id] = nil }
    let listHeight = entries.isEmpty ? 0 : y - Self.rowGap + Self.listInset
    list.frame = CGRect(x: 0, y: 0, width: below.width, height: max(listHeight, scroll.bounds.height))
  }

  final class FlippedList: NSView { override var isFlipped: Bool { true } }

  /// No downloads: the arrow (30 pt semibold, secondary at 60 %) and one line (13, secondary), 12 pt apart, a little
  /// above the middle of the room under the header: the Extensions panel's empty state's piece and line.
  final class EmptyState: NSView {
    private let glyph = StillLayer()
    private let line = Label(labelWithString: "No downloads yet")

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(glyph)
      DewType.track(line, 13)
      line.textColor = .secondaryLabelColor
      addSubview(line)
      setAccessibilityIdentifier("sideView.downloads.empty")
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
      let scale = window?.backingScaleFactor ?? 2
      let g = SymbolImages.image("arrow.down.circle", pointSize: 30, weight: .semibold, color: NSColor.secondaryLabelColor.opacity(0.6),
                                 appearance: effectiveAppearance, scale: scale)
      let ls = line.intrinsicContentSize
      let block = (g?.size.height ?? 0) + 12 + ls.height
      var y = Pixel.round(max(30, (bounds.height - block) / 2 - 20), scale: scale)
      if let g {
        glyph.contents = g.image
        glyph.contentsScale = g.scale
        glyph.frame = CGRect(x: Pixel.round((bounds.width - g.size.width) / 2, scale: scale), y: y, width: g.size.width, height: g.size.height)
        y += g.size.height + 12
      }
      let lw = min(ls.width, max(0, bounds.width - 20))
      line.frame = CGRect(x: ((bounds.width - lw) / 2).rounded(), y: y, width: lw, height: ls.height)
    }
  }

  final class Row: NSView {
    /// A tap area takes no click into a window that isn't key or with Dew behind (the window-activating click only
    /// brings the window forward); a background test run's posted press is no such click (`ActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !ActivatingPress.isActivating(in: window) }
    private let app: AppState
    let entry: DownloadEntry
    private let icon = NSImageView()
    private let name = WrapLabel(wrappingLabelWithString: "")
    private let detail = Label(labelWithString: "")
    /// Show in Finder (a finished file): the row icon button, shown on hover.
    private let reveal = TabActionButton(symbol: "magnifyingglass")
    /// Give a renamed file its first name back, and keep a flagged one: in Back's quiet words.
    private let undo = BasicButton(title: "Undo", font: DewType.font(13))
    private let keep = BasicButton(title: "Keep", font: DewType.font(13))
    /// Cancel a running download, or delete a flagged one.
    private let cancel = TabActionButton(symbol: "xmark")
    private let track = StillLayer()
    private let bar = StillLayer()
    /// A flagged one's tile, tinted in the failure colour over the tile's fill.
    private let tint = StillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var tips: [ToolTip] = []
    /// The download as its side view's observation last stored it, and the palette's colours.
    private var shown: EntryShown
    private var colors = PaletteColors()

    /// The row's padding on every side, its icon's size and the gap after it.
    static let padding: CGFloat = 10
    static let iconSize: CGFloat = 32
    static let iconGap: CGFloat = 10
    /// "120 MB", "0 KB" (not "Zero KB").
    static let bytes: ByteCountFormatter = {
      let formatter = ByteCountFormatter()
      formatter.countStyle = .file
      formatter.allowsNonnumericFormatting = false
      return formatter
    }()
    /// A row icon button's square (`.tabIcon`, 25 wide), and the room between actions and before them.
    static let actionSize: CGFloat = 25
    static let actionGap: CGFloat = 6
    static let wordsGap: CGFloat = 8

    func take(_ shown: EntryShown, colors: PaletteColors) {
      guard shown != self.shown || colors != self.colors else { return }
      let opensChanged = shown.opens != self.shown.opens
      self.shown = shown
      self.colors = colors
      if opensChanged { Pointer.refresh(self) }
      needsLayout = true
    }

    init(app: AppState, entry: DownloadEntry) {
      self.app = app
      self.entry = entry
      shown = EntryShown(entry)
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = ExtensionManagerTile.cornerRadius
      layer?.cornerCurve = .continuous
      tint.cornerRadius = ExtensionManagerTile.cornerRadius
      tint.cornerCurve = .continuous
      tint.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
      layer?.insertSublayer(tint, at: 0)
      // Two lines at most: a longer name ends its second in "…" ("Setup Assistant.c…"), not cut off.
      name.maximumNumberOfLines = 2
      name.cell?.truncatesLastVisibleLine = true
      detail.lineBreakMode = .byTruncatingMiddle
      icon.imageScaling = .scaleProportionallyUpOrDown
      for view in [icon, name, detail, reveal, undo, keep, cancel] as [NSView] { addSubview(view) }
      reveal.action = { [weak self] in self?.showInFinder() }
      undo.action = { [weak self] in self?.undoRename() }
      keep.action = { [weak self] in self?.keepIt() }
      cancel.action = { [weak self] in self?.cancelIt() }
      reveal.setAccessibilityLabel("Show in Finder")
      reveal.setAccessibilityIdentifier("sideView.downloads.showInFinder")
      undo.setAccessibilityLabel("Undo")
      undo.setAccessibilityIdentifier("sideView.downloads.undoRename")
      keep.setAccessibilityLabel("Keep")
      keep.setAccessibilityIdentifier("sideView.downloads.keep")
      cancel.setAccessibilityIdentifier("sideView.downloads.cancel")
      AccessibilityFixes.setIdentifier("sideView.downloads.originalName", on: detail)
      for l in [track, bar] {
        l.cornerRadius = 1.5
        l.cornerCurve = .continuous
        l.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(l)
      }
      setAccessibilityIdentifier("sideView.downloads.row")
      ViewAnchors.tag(self, "sideView.downloads.row.\(entry.id)")
      tips = [
        ToolTip(on: reveal, app: app, text: { "Show in Finder" }),
        ToolTip(on: undo, app: app, text: { "Give the file its first name back" }),
        ToolTip(on: cancel, app: app, text: { [weak entry] in entry?.danger != DownloadDanger.none ? "Delete" : "Cancel download" }),
        ToolTip(on: detail, app: app, text: { [weak entry] in
          entry?.tidied.map { "Renamed by Dew Agent from \($0.original.lastPathComponent)" } ?? ""
        }),
      ]
      // The pointing hand over a finished file's row: a click opens it.
      Pointer.button(self) { [weak self] in self?.shown.opens ?? false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsLayout = true
    }

    func height(width: CGFloat) -> CGFloat {
      layoutRow(width: width, apply: false)
    }

    override func layout() {
      super.layout()
      _ = layoutRow(width: bounds.width, apply: true)
    }

    /// The line under the name: what it says, in the failure colour or not, struck through or not.
    private func detailLine() -> (text: String, failure: Bool, struck: Bool) {
      if shown.isFlagged { return (shown.danger == .uncommon ? "Not commonly downloaded" : "May be harmful", true, false) }
      switch shown.state {
      case .failed:
        // Its toast goes after a while: the row still says it, else it read as a finished file.
        return ("Couldn't download", true, false)
      case .cancelled:
        return ("Cancelled", false, false)
      case .paused:
        return ("Paused", false, false)
      case .inProgress:
        guard shown.total > 0 else { return ("Downloading…", false, false) }
        return ("\(Self.bytes.string(fromByteCount: shown.received)) of \(Self.bytes.string(fromByteCount: shown.total))", false, false)
      case .completed:
        if let tidied = shown.tidied { return (tidied.original.lastPathComponent, false, true) }
        return (RelativeTimeCopy.string(for: entry.startedAt), false, false)
      }
    }

    @discardableResult
    private func layoutRow(width: CGFloat, apply: Bool) -> CGFloat {
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      let pad = Self.padding
      // The actions at the row's end. Each keeps its place at rest (a hover-only one at opacity 0), so the words never
      // move on hover.
      var trailing: [NSView] = []
      reveal.isHidden = true; undo.isHidden = true; keep.isHidden = true; cancel.isHidden = true
      if shown.state == .completed {
        if shown.tidied != nil { undo.isHidden = false; trailing.append(undo) }
        reveal.isHidden = false
        reveal.alphaValue = hovering ? 1 : 0
        trailing.append(reveal)
      } else if shown.isActive {
        if shown.isFlagged { keep.isHidden = false; trailing.append(keep) }
        cancel.isHidden = false
        cancel.alphaValue = hovering || shown.isFlagged ? 1 : 0
        cancel.setAccessibilityLabel(shown.isFlagged ? "Delete" : "Cancel download")
        trailing.append(cancel)
      }
      var end = width - pad
      var placed: [(view: NSView, x: CGFloat, size: CGSize)] = []
      for view in trailing.reversed() {
        let size = view is TabActionButton ? CGSize(width: Self.actionSize, height: Self.actionSize) : view.fittingSize
        end -= size.width
        placed.append((view, end, size))
        end -= Self.actionGap
      }
      let wordsEnd = placed.isEmpty ? width - pad : end + Self.actionGap - Self.wordsGap
      // The icon and the two lines.
      let textX = pad + Self.iconSize + Self.iconGap
      let textWidth = max(0, wordsEnd - textX)
      let nameText = NSMutableAttributedString(string: shown.filename, attributes: [.font: DewType.font(13, weight: .medium),
                                                                                 .foregroundColor: NSColor.labelColor])
      if shown.state == .cancelled {
        nameText.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: nameText.length))
      }
      name.setIfChanged(nameText)
      let ns = name.sizeThatFits(NSSize(width: textWidth + 4, height: .greatestFiniteMagnitude))
      let said = detailLine()
      // One line: the renamed file's first name cut in the middle, the rest at the end, in the string's own paragraph
      // style (an attributed string's default, word wrapping, wins over the label's mode and clips with no ellipsis).
      let cut = NSMutableParagraphStyle()
      cut.lineBreakMode = said.struck ? .byTruncatingMiddle : .byTruncatingTail
      var attributes: [NSAttributedString.Key: Any] = [
        .font: DewType.font(13), .paragraphStyle: cut,
        .foregroundColor: said.failure ? NSColor.alert : NSColor.secondaryLabelColor,
      ]
      if said.struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      detail.setIfChanged(NSAttributedString(string: said.text, attributes: attributes))
      AccessibilityFixes.setIdentifier(shown.isFailed ? "sideView.downloads.failed" : "sideView.downloads.originalName", on: detail)
      let ds = detail.intrinsicContentSize
      let words = ns.height + ds.height
      let block = words + (shown.showsBar ? 6 + 3 : 0)
      let content = max(Self.iconSize, block)
      let height = pad + content + pad
      guard apply else { return height }
      // The Extensions panel's tile, brighter while a finished one is hovered; a flagged one tinted over it.
      let fill = ExtensionManagerTile.fill(on: colors.background, hovered: shown.opens && hovering)
      layer?.backgroundColor = fill.cgColor(in: appearance)
      tint.isHidden = !shown.isFlagged
      if shown.isFlagged {
        tint.frame = CGRect(x: 0, y: 0, width: width, height: height)
        tint.backgroundColor = NSColor.alert.opacity(0.12).cgColor(in: appearance)
      }
      let mid = pad + content / 2
      let textTop = Pixel.round(mid - block / 2, scale: scale)
      // The icon and the actions on the words' middle (design rule S6), not on the words and a running one's bar.
      let wordsMid = textTop + words / 2
      let slot = CGRect(x: pad, y: wordsMid - Self.iconSize / 2, width: Self.iconSize, height: Self.iconSize)
      if let destination = shown.destination {
        icon.image = fileIcon(destination)
        icon.frame = slot
      } else if let arrow = SymbolImages.image("arrow.down.circle", imageHeight: Self.iconSize - 4, color: .secondaryLabelColor,
                                               appearance: appearance, scale: scale) {
        icon.image = NSImage(cgImage: arrow.image, size: arrow.size)
        icon.frame = Pixel.centred(arrow.size, on: CGPoint(x: slot.midX, y: slot.midY), scale: scale)
      }
      name.frame = CGRect(x: textX - 2, y: textTop, width: textWidth + 4, height: ns.height)
      detail.frame = CGRect(x: textX - 2, y: textTop + ns.height, width: min(ds.width, textWidth + 4), height: ds.height)
      for (view, x, size) in placed {
        view.frame = CGRect(x: x, y: Pixel.round(wordsMid - size.height / 2, scale: scale), width: size.width, height: size.height)
      }
      track.isHidden = !shown.showsBar
      bar.isHidden = !shown.showsBar
      if shown.showsBar {
        let y = textTop + words + 6
        let barWidth = max(0, width - pad - textX)
        track.frame = CGRect(x: textX, y: y, width: barWidth, height: 3)
        track.backgroundColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
        bar.frame = CGRect(x: textX, y: y, width: barWidth * max(0, min(1, shown.progress)), height: 3)
        bar.backgroundColor = colors.accent.cgColor(in: appearance)
      }
      return height
    }

    /// The file's own icon once it's on disk; before that (running, failed, cancelled) its kind's, from its extension.
    /// Looked up again only when the file or its state changes, not on every progress tick.
    private func fileIcon(_ url: URL) -> NSImage {
      let key = "\(url.path)|\(shown.state)"
      if let cachedIcon, cachedIcon.key == key { return cachedIcon.image }
      let image: NSImage
      if FileManager.default.fileExists(atPath: url.path) {
        image = NSWorkspace.shared.icon(forFile: url.path)
      } else {
        image = NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .data)
      }
      cachedIcon = (key, image)
      return image
    }
    private var cachedIcon: (key: String, image: NSImage)?

    private func openIt() {
      guard entry.state == .completed else { return }
      app.effects.open(entry, isPDF: shown.isPDF)
    }
    private func showInFinder() {
      guard entry.state == .completed else { return }
      app.effects.reveal(entry)
    }
    private func undoRename() { app.effects.undoTidy(entry) }
    private func keepIt() { app.effects.keepDownload(entry) }
    private func cancelIt() { entry.item?.cancel() }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      // Pointer action: none — the hover look
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    // Pointer action: none — the hover look
    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    // Pointer action: none — a button: the row takes the press, and opens on its release
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { openIt() }
    }

    // MARK: Accessibility

    /// To VoiceOver, one element named by the file and its line ("Fonts.dmg, Couldn't download"): a button that opens
    /// it once it has finished. Its icon and words aren't elements of their own; Undo, Keep and a flagged one's Delete
    /// are its children. Show in Finder and a running one's Cancel, drawn only on hover, are its actions.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { shown.opens ? .button : .group }
    override func accessibilityLabel() -> String? { [shown.filename, detailLine().text].filter { !$0.isEmpty }.joined(separator: ", ") }
    override func accessibilityChildren() -> [Any]? {
      (super.accessibilityChildren() ?? []).filter { child in ![icon, name, detail].contains { AccessibilityFixes.stands(child, for: $0) } }
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
      if shown.opens {
        return [NSAccessibilityCustomAction(name: "Show in Finder") { [weak self] in
          guard let self else { return false }
          self.showInFinder()
          return true
        }]
      }
      if shown.isActive, !shown.isFlagged {
        return [NSAccessibilityCustomAction(name: "Cancel download") { [weak self] in
          guard let self else { return false }
          self.cancelIt()
          return true
        }]
      }
      return nil
    }
    override func accessibilityPerformPress() -> Bool {
      guard shown.opens else { return false }
      openIt()
      return true
    }
  }
}

/// A plain view inside a button that answers the first click as what it's in does (AppKit asks the view under the click).
final class FirstMouseFromSuperview: NSView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { superview?.acceptsFirstMouse(for: event) ?? false }
}
