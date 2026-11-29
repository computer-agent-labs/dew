import AppKit
import DewCore

/// A button in `StandardButtonStyle`'s look: its colour (a step lighter hovered, a mild step pressed; an interactive
/// spring between when it animates its hover), r5, its content 10 × 8 pt in by default; held, it (or its content)
/// shrinks to 97 % and springs back (0.2 s, damping 0.3).
@MainActor
class TwinStandardButton: NSView {
  /// The first click into a window that isn't key presses it. Every twin view standing for a SwiftUI `Button` does this:
  /// today's sit in hosting views that take that click (with Dew behind another app, a click on one runs it; today's
  /// passes the first-click and background E2E specs, where the window is never key). Without it AppKit kept the click
  /// to make the window key and the button never saw it.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  var action: (() -> Void)? { didSet { if (action == nil) != (oldValue == nil) { TwinPointer.refresh(self) } } }
  /// `.disabled(_:)`: no hover look, no press, no click and no VoiceOver press; the arrow, not the pointing hand. (Its half
  /// opacity, `StandardButtonStyle.disabledOpacity`, stays with the caller: several fade it on their own spring or
  /// combine it with their own dimming.) Without an action it shows the arrow too.
  var isEnabled = true {
    didSet {
      guard isEnabled != oldValue else { return }
      TwinPointer.refresh(self)
      setAccessibilityEnabled(isEnabled)
      if !isEnabled, pressed { pressed = false; scale(false) }
      hoverUpdated()
    }
  }

  /// Out of the accessibility tree while it isn't drawn, as SwiftUI leaves a view at opacity 0 out.
  override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }
  /// A SwiftUI `Button` reads the words in its label as its name: its texts are no elements of their own ("Set as
  /// default" was a text inside the button), and with no name set they are its name.
  override func accessibilityChildren() -> [Any]? { TwinAccessibility.withoutTexts(super.accessibilityChildren() ?? []) }
  override func accessibilityLabel() -> String? {
    if let label = super.accessibilityLabel(), !label.isEmpty { return label }
    let words = TwinAccessibility.texts(in: content)
    return words.isEmpty ? nil : words.joined(separator: ", ")
  }
  var color: NSColor = .clear { didSet { if color != oldValue { needsLayout = true } } }

  /// `color` changed under an animation around today's button (an outer `animationWrapper`: the workspace settings' icon
  /// button on the icon picker's 0.15 s ease): its fill moves there on `animation` (gated by Allow Animations), not at
  /// once at the next layout. Unchanged, a fill under way goes on.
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
  let content: NSView = TwinFirstMouseFromSuperview()
  /// The hover look shows: the pointer's on it and it's enabled (today's `pointerInside && isEnabled`).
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
    // Enabled to VoiceOver from the start, as today's `Button` (a view answers no until it's told; `isEnabled` only told
    // it on a change).
    setAccessibilityEnabled(isEnabled)
    TwinPointer.button(self) { [weak self] in self.map { $0.isEnabled && $0.action != nil } ?? false }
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
    TwinLayerMotion.replace(target, "transform", to: NSValue(caTransform3D: t),
                            animation: AnimationPolicy.app(on ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3)))
  }

  private func refill(animated: Bool) {
    refill(animated ? AnimationPolicy.app(.interactiveSpring()) : nil)
  }

  private func refill(_ animation: Animation?) {
    TwinLayerMotion.replace(layer!, "backgroundColor", to: fill.cgColor(in: effectiveAppearance), animation: animation)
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

  /// VoiceOver's press runs it as a click does (a SwiftUI `Button`'s AXPress); refused while disabled.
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
final class TwinSplitHome: NSView {
  private let app: AppState
  private let newSide = TwinStandardButton()
  private let newTitle = TwinLabel(labelWithString: "")
  private var newCaps: [CALayer] = []
  private var rows: [Row] = []
  /// The palette's colours, stored by its observation (the port rule: `layout()` reads no @Observable state).
  private var colors = TwinPaletteColors()
  private var observation: TwinObservation?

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
      Row(app: app, icon: "ellipses.bubble.fill", title: "Ask Dew", keys: { app.keycaps(.toggleAssistant) }, id: "sideView.home.askDew", action: show(.assistant)),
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
    observation = TwinObservation(value: { [weak self] in self?.reads() ?? TwinReads() }, changed: { [weak self] _ in
      self?.take()
      self?.needsLayout = true
    })
  }

  /// What it shows: the palette's colours and each row's keys (a shortcut changed in Settings).
  private func reads() -> TwinReads {
    var reads = TwinReads()
    reads.add(TwinPaletteColors(app.palette))
    for row in rows { reads.add(row.currentKeys()) }
    return reads
  }

  private func take() {
    colors = TwinPaletteColors(app.palette)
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
    let titleFont = NSFont.systemFont(ofSize: 22, weight: .semibold)
    let text = NSMutableAttributedString()
    if let plus = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 22, weight: .semibold)) {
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
    let caps = ["shift", "space"].compactMap { TwinKeycap.image($0, style: .secondary, colors: colors, appearance: appearance, scale: scale) }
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
        TwinKeycap.place([drawn], in: &placed, parent: host, x: x, midY: 30 + ts.height + 10 + capsHeight / 2, scale: scale)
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
  final class Row: TwinStandardButton {
    private let app: AppState
    private let icon: String
    private let title = TwinLabel(labelWithString: "")
    private let glyph = TwinStillLayer()
    private let keys: () -> [String]?
    private var caps: [CALayer] = []
    /// Its keys and the palette's colours as its home's observation last stored them.
    private var shownKeys: [String]?
    private var colors = TwinPaletteColors()

    func currentKeys() -> [String]? { keys() }

    func take(colors: TwinPaletteColors) {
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
      self.title.font = .systemFont(ofSize: 15, weight: .medium)
      self.title.textColor = .labelColor
      content.addSubview(self.title)
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      content.layer?.addSublayer(glyph)
      setAccessibilityLabel(title)
      setAccessibilityIdentifier(id)
      E2EViewFramesTwin.tag(self, id)
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let scale = window?.backingScaleFactor ?? 2
      var x: CGFloat = 10
      if let image = TwinSymbols.image(icon, pointSize: 17, weight: .semibold, color: .labelColor, appearance: appearance, scale: scale) {
        image.apply(to: glyph)
        glyph.bounds = CGRect(origin: .zero, size: image.size)
        glyph.position = CGPoint(x: x + image.size.width / 2, y: bounds.midY)
        x += image.size.width + 5 + 5
      }
      for cap in caps { cap.removeFromSuperlayer() }
      caps = []
      var end = bounds.width - 10
      // VoiceOver: the title, then its keys as `KeycapText` says them ("New Side Page, shift space").
      // (nil: no keys at all; [] an unbound command, today's empty `KeycapText` that still takes the 5 pt.)
      let shownKeys = self.shownKeys
      let spoken = shownKeys.map(TwinKeycap.spokenKeys) ?? ""
      setAccessibilityLabel(spoken.isEmpty ? title.stringValue : "\(title.stringValue), \(spoken)")
      if let shownKeys, let host = content.layer {
        // `ContentKeyCapRow(style: .text)`: one tight line of text, "⌘Z" (`KeycapText`).
        let drawn = TwinKeycap.row(shownKeys, size: 18, style: .text, colors: colors, appearance: appearance, scale: scale)
        let w = drawn.reduce(0) { $0 + $1.layout.width }
        end -= w
        TwinKeycap.place(drawn, in: &caps, parent: host, x: end, midY: bounds.midY, scale: scale)
        for cap in caps { cap.opacity = 0.5 }
        // The HStack's 5 pt between the title and the keys.
        end -= 5
      }
      let ts = title.intrinsicContentSize
      title.frame = CGRect(x: x - 2, y: (bounds.height - ts.height) / 2, width: max(0, min(ts.width, end - x + 4)), height: ts.height)
    }
  }
}

/// The downloads side view (Content/SideViews/SideViews.swift's `DownloadsSideView`, in AppKit), 15 pt in: "‹ Back",
/// "Downloads" (title 3 bold) and "Clear all" (callout, secondary 60 %); then a row per download, 5 pt apart, or "No
/// downloads yet". A row (10 pt in, the background a step lighter, r5): the file's icon (40 pt), its name (medium, struck
/// through when cancelled, two lines), then a warning, the name Dew Agent replaced (struck through) or when it started; Open
/// (a PDF) or Show and Undo for a finished file, Keep and ✕ (on hover) for one in progress; its 3 pt progress bar.
@MainActor
final class TwinDownloadsSide: NSView {
  private let app: AppState
  private let back = TwinPlainButton()
  private let title = TwinLabel(labelWithString: "Downloads")
  private let clear = TwinPlainButton()
  private let scroll = NSScrollView()
  private let list = FlippedList()
  private let empty = TwinLabel(labelWithString: "No downloads yet")
  private var rows: [Int: Row] = [:]
  private var observation: TwinObservation?
  /// What it shows, stored by its observation (the port rule): the downloads, each as its row shows it, and the
  /// palette's colours. `layout()` and the rows read only these.
  private var entries: [(entry: DownloadEntry, shown: EntryShown)] = []
  private var colors = TwinPaletteColors()

  /// A download as its row shows it.
  struct EntryShown: Equatable {
    var filename: String
    var destination: URL?
    var state: DownloadState
    var danger: DownloadDanger
    var tidied: DownloadRename?
    var progress: Double

    @MainActor init(_ entry: DownloadEntry) {
      filename = entry.filename
      destination = entry.destination
      state = entry.state
      danger = entry.danger
      tidied = entry.tidied
      progress = entry.progress
    }

    var isActive: Bool { state == .inProgress || state == .paused }
    var isPDF: Bool { destination?.pathExtension.lowercased() == "pdf" }
    var showsBar: Bool { state == .inProgress && danger == .none }
  }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    // `HStack(spacing: 3) { Image(systemName: "chevron.left"); Text("Back") }`, `.body`, `.dewPlain`.
    back.show(title: "Back", font: .systemFont(ofSize: 13), symbol: "chevron.left", spacing: 3, color: .labelColor)
    back.action = { [weak self] in self?.goBack() }
    back.setAccessibilityIdentifier("sideView.downloads.back")
    // `.title3.bold()` as today's draws it on this Mac: the bold system font drew "Downloads" a fifth heavier (ink 1.21).
    title.font = .systemFont(ofSize: 15, weight: .semibold)
    clear.show(title: "Clear all", font: .systemFont(ofSize: 12), color: NSColor.secondaryLabelColor.opacity(0.6))
    clear.action = { [weak self] in self?.clearAll() }
    clear.setAccessibilityIdentifier("sideView.downloads.clearAll")
    empty.textColor = .secondaryLabelColor
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = list
    for view in [back, title, clear, scroll] as [NSView] { addSubview(view) }
    // `.dewPlain`: the pointing hand.
    list.addSubview(empty)
    take()
    observation = TwinObservation(value: { [weak self] in self?.reads() ?? TwinReads() }, changed: { [weak self] _ in
      self?.take()
      self?.needsLayout = true
    })
  }

  /// Each download (by identity) as its row shows it, and the palette's colours: a progress tick that moves no bar
  /// pixel still changes `progress`, but a write of the same values lays nothing out.
  private func reads() -> TwinReads {
    var reads = TwinReads()
    for entry in app.downloads.entries {
      reads.same(entry)
      reads.add(EntryShown(entry))
    }
    reads.add(TwinPaletteColors(app.palette))
    return reads
  }

  private func take() {
    entries = app.downloads.entries.map { ($0, EntryShown($0)) }
    colors = TwinPaletteColors(app.palette)
    for (entry, shown) in entries { rows[entry.id]?.take(shown, colors: colors) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func goBack() { app.rightPanel.sideViewType = .home }
  private func clearAll() { app.downloads.clearInactive() }

  override func layout() {
    super.layout()
    let inner = bounds.insetBy(dx: 15, dy: 15)
    // `HStack(alignment: .firstTextBaseline)`: Back, the title 8 pt after it, Clear all at the end, on one baseline.
    let bs = back.intrinsicContentSize
    let ts = title.intrinsicContentSize
    let cs = clear.intrinsicContentSize
    clear.isHidden = entries.isEmpty
    let tb = title.firstBaselineOffsetFromTop
    let above = max(back.baselineFromTop, tb, clear.isHidden ? 0 : clear.baselineFromTop)
    let backY = inner.minY + above - back.baselineFromTop, titleY = inner.minY + above - tb
    let clearY = inner.minY + above - clear.baselineFromTop
    back.frame = CGRect(x: inner.minX, y: backY, width: bs.width, height: bs.height)
    title.frame = CGRect(x: back.frame.maxX + 8 - 2, y: titleY, width: ts.width, height: ts.height)
    clear.frame = CGRect(x: inner.maxX - cs.width, y: clearY, width: cs.width, height: cs.height)
    let header = max(back.frame.maxY, title.frame.maxY, clear.isHidden ? 0 : clear.frame.maxY) - inner.minY
    let top = inner.minY + header + 5
    scroll.frame = CGRect(x: inner.minX, y: top, width: inner.width, height: max(0, inner.maxY - top))
    var seen = Set<Int>()
    var y: CGFloat = 0
    for (entry, shown) in entries {
      let row = rows[entry.id] ?? {
        let row = Row(app: app, entry: entry)
        row.take(shown, colors: colors)
        list.addSubview(row)
        rows[entry.id] = row
        return row
      }()
      seen.insert(entry.id)
      let h = row.height(width: inner.width)
      row.frame = CGRect(x: 0, y: y, width: inner.width, height: h)
      row.needsLayout = true
      y += h + 5
    }
    for (id, row) in rows where !seen.contains(id) { row.removeFromSuperview(); rows[id] = nil }
    empty.isHidden = !entries.isEmpty
    if entries.isEmpty {
      let es = empty.intrinsicContentSize
      empty.frame = CGRect(x: (inner.width - es.width) / 2, y: 30, width: es.width, height: es.height)
      y = 30 + es.height
    }
    list.frame = CGRect(x: 0, y: 0, width: inner.width, height: max(y, scroll.bounds.height))
  }

  final class FlippedList: NSView { override var isFlipped: Bool { true } }

  final class Row: NSView {
    /// Today's tap area takes no click into a window that isn't key or with Dew behind (its SwiftUI gesture ignores the
    /// window-activating click); a background test run's posted press is no such click (`TwinActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !TwinActivatingPress.isActivating(in: window) }
    private let app: AppState
    let entry: DownloadEntry
    private let icon = NSImageView()
    private let name = TwinWrapLabel(wrappingLabelWithString: "")
    private let detail = TwinLabel(labelWithString: "")
    private let openButton = TwinPlainButton()
    private let undo = TwinPlainButton()
    private let keep = TwinPlainButton()
    private let cancel = TwinPlainButton()
    private let track = TwinStillLayer()
    private let bar = TwinStillLayer()
    private var hovering = false
    private var tracking: NSTrackingArea?
    private var undoTip: TwinToolTip?
    private var cancelTip: TwinToolTip?
    private var detailTip: TwinToolTip?
    /// The download as its side view's observation last stored it, and the palette's colours.
    private var shown: EntryShown
    private var colors = TwinPaletteColors()

    func take(_ shown: EntryShown, colors: TwinPaletteColors) {
      guard shown != self.shown || colors != self.colors else { return }
      self.shown = shown
      self.colors = colors
      needsLayout = true
    }

    init(app: AppState, entry: DownloadEntry) {
      self.app = app
      self.entry = entry
      shown = EntryShown(entry)
      super.init(frame: .zero)
      wantsLayer = true
      layer?.cornerRadius = 5
      layer?.cornerCurve = .continuous
      // `.lineLimit(2)`: a name longer than two lines ends its second in "…" ("Setup Assistant.c…"), not cut off.
      name.maximumNumberOfLines = 2
      name.cell?.truncatesLastVisibleLine = true
      detail.lineBreakMode = .byTruncatingMiddle
      for button in [openButton, undo, keep, cancel] { addSubview(button) }
      openButton.action = { [weak self] in self?.openOrShow() }
      undo.action = { [weak self] in self?.undoRename() }
      keep.action = { [weak self] in self?.keepIt() }
      cancel.action = { [weak self] in self?.cancelIt() }
      // `Image(systemName: "multiply.circle.fill")` at the body's size, secondary.
      cancel.show(title: nil, font: .systemFont(ofSize: 13), symbol: "multiply.circle.fill", spacing: 0, color: .secondaryLabelColor)
      undo.setAccessibilityIdentifier("sideView.downloads.undoRename")
      TwinAccessibility.setIdentifier("sideView.downloads.originalName", on: detail)
      for view in [icon, name, detail] as [NSView] { addSubview(view) }
      for l in [track, bar] {
        l.cornerRadius = 1.5
        l.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
        layer?.addSublayer(l)
      }
      setAccessibilityIdentifier("sideView.downloads.row")
      undoTip = TwinToolTip(on: undo, app: app, text: { "Give the file its first name back" })
      cancelTip = TwinToolTip(on: cancel, app: app, text: { [weak entry] in entry?.danger != DownloadDanger.none ? "Delete" : "Cancel download" })
      detailTip = TwinToolTip(on: detail, app: app, text: { [weak entry] in
        entry?.tidied.map { "Renamed by Dew Agent from \($0.original.lastPathComponent)" } ?? ""
      })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    private var isPDF: Bool { shown.isPDF }
    private var showsBar: Bool { shown.showsBar }

    func height(width: CGFloat) -> CGFloat {
      layoutRow(width: width, apply: false)
    }

    override func layout() {
      super.layout()
      _ = layoutRow(width: bounds.width, apply: true)
    }

    private func button(_ b: TwinPlainButton, _ text: String, color: NSColor) {
      b.show(title: text, font: .systemFont(ofSize: 12, weight: .medium), color: color)
    }

    @discardableResult
    private func layoutRow(width: CGFloat, apply: Bool) -> CGFloat {
      let appearance = effectiveAppearance
      let accent = colors.accent
      if apply { layer?.backgroundColor = colors.background.highlighted(.low).cgColor(in: appearance) }
      // The trailing buttons.
      var trailing: [TwinPlainButton] = []
      openButton.isHidden = true; undo.isHidden = true; keep.isHidden = true; cancel.isHidden = true
      if shown.state == .completed {
        if shown.tidied != nil { undo.isHidden = false; button(undo, "Undo", color: .secondaryLabelColor); trailing.append(undo) }
        openButton.isHidden = false
        button(openButton, isPDF ? "Open" : "Show", color: hovering ? accent : .secondaryLabelColor)
        trailing.append(openButton)
      } else if shown.isActive {
        if shown.danger != .none { keep.isHidden = false; button(keep, "Keep", color: hovering ? accent : .secondaryLabelColor); trailing.append(keep) }
        cancel.isHidden = false
        cancel.alphaValue = hovering || shown.danger != .none ? 1 : 0
        cancel.setAccessibilityLabel(shown.danger != .none ? "Delete" : "Cancel download")
        trailing.append(cancel)
      }
      let inner = CGRect(x: 10, y: 10, width: max(0, width - 20), height: 0)
      var end = inner.maxX
      var frames: [(TwinPlainButton, CGRect)] = []
      for b in trailing.reversed() {
        let s = b.intrinsicContentSize
        end -= s.width
        frames.append((b, CGRect(x: end, y: 0, width: s.width, height: s.height)))
        end -= 10
      }
      // The icon and the two lines.
      let textX = inner.minX + 40 + 10
      // `Spacer(minLength: 0)` after the text keeps the HStack's 10 pt on its other side too: the words end 10 pt before
      // the buttons' (or the row's) end, not at it ("Quarterly report.pdf" broke in today's and not in the twin's).
      let textWidth = max(0, end - 10 - textX)
      let nameText = NSMutableAttributedString(string: shown.filename, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium),
                                                                                 .foregroundColor: NSColor.labelColor])
      if shown.state == .cancelled {
        nameText.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: nameText.length))
      }
      name.setIfChanged(nameText)
      let ns = name.sizeThatFits(NSSize(width: textWidth + 4, height: .greatestFiniteMagnitude))
      var detailText: NSAttributedString
      var failed = false
      if shown.danger != .none, shown.isActive {
        detailText = NSAttributedString(string: shown.danger == .uncommon ? "Not commonly downloaded" : "May be harmful",
                                        attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.alert])
      } else if case .failed = shown.state {
        // Its toast goes after a while: the row still says it, else it read as a finished file without Show.
        failed = true
        detailText = NSAttributedString(string: "Couldn't download", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.alert])
      } else if let tidied = shown.tidied {
        detailText = NSAttributedString(string: tidied.original.lastPathComponent, attributes: [
          .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
          .strikethroughStyle: NSUnderlineStyle.single.rawValue,
        ])
      } else {
        detailText = NSAttributedString(string: RelativeTimeCopy.string(for: startedAt),
                                        attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor])
      }
      // `.lineLimit(1)`: the time and the danger cut at the end ("a few seconds…"); the renamed file's first name in the
      // middle (`.truncationMode(.middle)`). In the string's own paragraph style: an attributed string's default (word
      // wrapping) wins over the label's mode, and the time was clipped with no ellipsis.
      let cut = NSMutableParagraphStyle()
      cut.lineBreakMode = shown.tidied != nil && !(shown.danger != .none && shown.isActive) ? .byTruncatingMiddle : .byTruncatingTail
      let truncated = NSMutableAttributedString(attributedString: detailText)
      truncated.addAttribute(.paragraphStyle, value: cut, range: NSRange(location: 0, length: truncated.length))
      detailText = truncated
      detail.setIfChanged(detailText)
      TwinAccessibility.setIdentifier(failed ? "sideView.downloads.failed" : "sideView.downloads.originalName", on: detail)
      let ds = detail.intrinsicContentSize
      let textHeight = ns.height + ds.height
      let rowHeight = max(40, textHeight)
      var height = inner.minY + rowHeight
      if showsBar { height += 8 + 3 }
      height += 10
      guard apply else { return height }
      let rowMid = inner.minY + rowHeight / 2
      if let path = shown.destination?.path {
        icon.image = NSWorkspace.shared.icon(forFile: path)
        icon.contentTintColor = nil
      } else {
        icon.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: nil)
        icon.contentTintColor = .secondaryLabelColor
      }
      icon.imageScaling = .scaleAxesIndependently
      icon.frame = CGRect(x: inner.minX, y: rowMid - 20, width: 40, height: 40)
      let textTop = rowMid - textHeight / 2
      name.frame = CGRect(x: textX - 2, y: textTop, width: textWidth + 4, height: ns.height)
      detail.frame = CGRect(x: textX - 2, y: textTop + ns.height, width: min(ds.width, textWidth + 4), height: ds.height)
      for (b, f) in frames { b.frame = CGRect(x: f.minX, y: rowMid - f.height / 2, width: f.width, height: f.height) }
      track.isHidden = !showsBar
      bar.isHidden = !showsBar
      if showsBar {
        let y = inner.minY + rowHeight + 8
        track.frame = CGRect(x: inner.minX, y: y, width: inner.width, height: 3)
        track.backgroundColor = colors.background.cgColor(in: appearance)
        bar.frame = CGRect(x: inner.minX, y: y, width: inner.width * max(0, min(1, shown.progress)), height: 3)
        bar.backgroundColor = accent.cgColor(in: appearance)
      }
      return height
    }

    /// When it started (a `let`: nothing to observe).
    private var startedAt: Date { entry.startedAt }

    private func openOrShow() {
      guard entry.state == .completed else { return }
      app.effects.openOrShow(entry, isPDF: isPDF)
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
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) {}
    // Pointer action: none — a button
    override func mouseUp(with event: NSEvent) {
      if bounds.contains(convert(event.locationInWindow, from: nil)) { openOrShow() }
    }
  }
}

/// SwiftUI's `Button` with `.buttonStyle(.dewPlain)` and a text (and/or symbol) label: no padding, no bezel, the symbol
/// and the title `spacing` apart, the pointing hand while enabled. A borderless NSButton put its own margins round the
/// title (Downloads' "Back" sat 4 pt right, its title 7 pt; "Clear all" and "Show" 2 pt left and 1 up).
@MainActor
final class TwinPlainButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  var action: (() -> Void)?
  var isEnabled = true { didSet { if isEnabled != oldValue { TwinPointer.refresh(self) } } }
  private let label = TwinLabel(labelWithString: "")
  private let glyph = TwinStillLayer()
  private var symbol: String?
  private var spacing: CGFloat = 0
  private var color: NSColor = .labelColor
  private var drawnFor: (String, CGFloat, CGFloat, String)?

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
    addSubview(label)
    label.isHidden = true
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    TwinPointer.button(self) { [weak self] in self?.isEnabled ?? false }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Its look; set only what changed (a title set again lays the row out again).
  func show(title: String?, font: NSFont, symbol: String? = nil, spacing: CGFloat = 0, color: NSColor) {
    let titleChanged = label.stringValue != (title ?? "") || label.font != font || label.isHidden != (title == nil)
    if titleChanged {
      label.stringValue = title ?? ""
      label.font = font
      label.isHidden = title == nil
      invalidateIntrinsicContentSize()
    }
    if label.textColor != color { label.textColor = color }
    if self.symbol != symbol || self.spacing != spacing || self.color != color {
      self.symbol = symbol
      self.spacing = spacing
      self.color = color
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
    setAccessibilityLabel(title ?? accessibilityLabel())
  }

  private func symbolImage() -> TwinSymbols.Rendered? {
    symbol.flatMap { TwinSymbols.image($0, pointSize: label.font?.pointSize ?? 13, color: color, appearance: effectiveAppearance,
                                       scale: window?.backingScaleFactor ?? 2) }
  }

  override var intrinsicContentSize: NSSize {
    let g = symbolImage()?.size ?? .zero
    let l = label.isHidden ? .zero : label.intrinsicContentSize
    let text = label.isHidden ? 0 : l.width - 4
    let width = g.width + (g.width > 0 && !label.isHidden ? spacing : 0) + text
    return NSSize(width: ceil(width), height: ceil(max(g.height, l.height)))
  }

  /// Its title's first baseline from its top (an HStack's `.firstTextBaseline`); a symbol alone: its bottom.
  var baselineFromTop: CGFloat {
    let size = intrinsicContentSize
    guard !label.isHidden else { return size.height }
    return (size.height - label.intrinsicContentSize.height) / 2 + label.firstBaselineOffsetFromTop
  }

  override func layout() {
    super.layout()
    var x: CGFloat = 0
    if let g = symbolImage() {
      glyph.isHidden = false
      TwinSymbols.clear(glyph); glyph.contents = g.image
      glyph.contentsScale = g.scale
      glyph.frame = TwinPixel.origin(CGRect(x: 0, y: (bounds.height - g.size.height) / 2, width: g.size.width, height: g.size.height),
                                     scale: window?.backingScaleFactor ?? 2)
      x = g.size.width + (label.isHidden ? 0 : spacing)
    } else {
      glyph.isHidden = true
    }
    if !label.isHidden {
      let l = label.intrinsicContentSize
      label.frame = CGRect(x: x - 2, y: (bounds.height - l.height) / 2, width: l.width, height: l.height)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    action?()
  }

  override func accessibilityPerformPress() -> Bool {
    guard isEnabled else { return false }
    action?()
    return true
  }
}

/// A plain view inside a button that answers the first click as what it's in does (AppKit asks the view under the click).
final class TwinFirstMouseFromSuperview: NSView {
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { superview?.acceptsFirstMouse(for: event) ?? false }
}
