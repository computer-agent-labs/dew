import AppKit
import DewCore

/// A page's title pill (TopBarView.swift's `TitleBarPill` with `BackForwardButtons`, in AppKit): back / forward at its
/// left, the focus indicator, then the favicon and title centred in the row while there's room, and the page's buttons
/// at its right (reload while the pointer is on the pill, copy link). A click on the title edits the address.
///
/// The title: 13 pt medium, primary at 80 % (100 % hovered), the whole title at 80 % again on the band unless its ink is
/// strong (`ToolbarInk.textOpacity`). Icons: 24 pt slots, 13 pt bold, the band's icon ink, the accent at 80 % hovered.
///
/// Not built yet: the workspace breadcrumb, the summary button, the incognito tag, picture in picture, passwords and
/// translator buttons, the URL title, the right-click menu, the site settings popover, tooltips (`TwinStub`).
@MainActor
final class TwinTitlePill: NSView {
  private let app: AppState
  let side: Bool
  var tab: BrowserTab? { didSet { if tab !== oldValue { favicon.tab = tab; observe() } } }
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }

  private let back = TwinNavButton(forward: false)
  private let forward = TwinNavButton(forward: true)
  private let focusIndicator = CALayer()
  private let favicon: TwinFavicon
  private let title = NSTextField(labelWithString: "")
  private let titleGroup = NSView()
  private let reload: TwinPillIconButton
  private let copyLink: TwinPillIconButton
  private var hoveringPill = false
  private var hoveringTitle = false
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  private var toolTips: [TwinToolTip] = []

  static let iconWidth: CGFloat = 24

  init(app: AppState, side: Bool) {
    self.app = app
    self.side = side
    favicon = TwinFavicon(app: app)
    reload = TwinPillIconButton(symbol: "arrow.clockwise")
    copyLink = TwinPillIconButton(symbol: "link")
    super.init(frame: .zero)
    wantsLayer = true
    titleGroup.wantsLayer = true
    title.font = NSFont.systemFont(ofSize: 13, weight: .medium)
    title.lineBreakMode = .byTruncatingTail
    title.maximumNumberOfLines = 1
    title.cell?.truncatesLastVisibleLine = true
    titleGroup.addSubview(favicon)
    titleGroup.addSubview(title)
    for view in [titleGroup, back, forward, reload, copyLink] as [NSView] { addSubview(view) }
    focusIndicator.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(focusIndicator)
    back.action = { [weak self] in if let self, let tab = self.tab { self.app.runtime.goBack(tab) } }
    forward.action = { [weak self] in if let self, let tab = self.tab { self.app.runtime.goForward(tab) } }
    reload.action = { [weak self] in
      guard let self, let tab = self.tab else { return }
      tab.liveState.displaysLoading ? self.app.runtime.stop(tab) : self.app.runtime.reload(tab)
    }
    copyLink.action = { [weak self] in self?.copyLinkNow() }
    let prefix = side ? "topbar.side" : "topbar"
    E2EViewFramesTwin.tag(back, "\(prefix).back")
    E2EViewFramesTwin.tag(forward, "\(prefix).forward")
    E2EViewFramesTwin.tag(copyLink, "\(prefix).button.link")
    E2EViewFramesTwin.tag(self, side ? "topbar.side.titleBar" : "topbar.titleBar")
    setAccessibilityIdentifier("topbar.titleBar")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private func observe() {
    observation?.cancel()
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.needsLayout = true })
    let side = self.side
    toolTips = [
      TwinToolTip(on: back, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Go back in side" : "Go back", shortcut: side ? app.keycaps(.goBackInSideView) : app.keycaps(.goBack))]
      },
      TwinToolTip(on: forward, app: app) { [weak app] in
        guard let app else { return [] }
        return [DewToolTip(side ? "Go forward in side" : "Go forward", shortcut: side ? app.keycaps(.goForwardInSideView) : app.keycaps(.goForward))]
      },
    ]
    needsLayout = true
  }

  private func readState() {
    guard let tab else { return }
    _ = tab.userFacingTitle
    _ = tab.url
    _ = tab.liveState.canGoForward
    _ = app.runtime.canGoBack(tab)
    _ = tab.liveState.displaysLoading
    _ = tab.liveState.isEditableFocused
    _ = tab.workspace?.liveState.focusedOn
    _ = app.splitScreenShowsSideTab
    _ = app.preferences.showURLInTitleBar
    _ = side ? app.palette.accentAlt : app.palette.accent
  }

  // MARK: Layout

  /// The focused page's pill only (split screen has one per pane): its pane, or "Currently typing".
  private var focusSymbol: String? {
    guard let tab, let ws = tab.workspace, ws.liveState.focusedOn != .app, (ws.liveState.focusedOn == .secondary) == side else { return nil }
    let typing = tab.liveState.isEditableFocused && app.showsTypingIndicator
    guard app.splitScreenShowsSideTab || typing else { return nil }
    return typing ? "text.cursor" : (side ? "rectangle.righthalf.inset.fill" : "rectangle.lefthalf.inset.fill")
  }

  /// The curve the next layout's moves run on (the top bar's, while it moves the pill with a shell change).
  var layoutMotion: Animation?

  private func put(_ view: NSView, _ frame: CGRect) {
    TwinLayerMotion.set(view, frame: frame, animation: layoutMotion)
  }

  override func layout() {
    super.layout()
    guard let tab else { return }
    let height = bounds.height
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    var left: CGFloat = 0
    // Back / forward, each 28 pt (its glyph's frame, at least 28).
    let canBack = app.runtime.canGoBack(tab), canForward = tab.liveState.canGoForward
    for (button, shown) in [(back, canBack), (forward, canForward)] {
      button.isHidden = !shown
      button.ink = ink
      if shown {
        put(button, CGRect(x: left, y: (height - Metrics.topBarButtonHeight) / 2, width: 28, height: Metrics.topBarButtonHeight))
        left += 28
      }
    }
    left += 5
    // The focus indicator: 15 pt semibold, the accent (the band's ink where the accent doesn't read).
    if let symbol = focusSymbol {
      let accent = side ? app.palette.accentAlt : app.palette.accent
      let color = TwinInk.accent(accent, on: ink, appearance: appearance)
      if let image = TwinSymbols.image(symbol, pointSize: 15, weight: .semibold, color: color, appearance: appearance, scale: scale) {
        focusIndicator.contents = image.image
        focusIndicator.contentsScale = scale
        focusIndicator.frame = CGRect(x: left + (Self.iconWidth - image.size.width) / 2, y: (height - image.size.height) / 2,
                                      width: image.size.width, height: image.size.height)
      }
      focusIndicator.isHidden = false
      left += Self.iconWidth
    } else {
      focusIndicator.isHidden = true
    }
    // Right: reload while the pointer is on the pill, then copy link; 5 pt at the end.
    var right = bounds.width - 5
    for (button, shown) in [(copyLink, true), (reload, hoveringPill)] {
      button.isHidden = !shown
      button.ink = ink
      button.accent = side ? app.palette.accentAlt : app.palette.accent
      guard shown else { continue }
      right -= Self.iconWidth
      put(button, CGRect(x: right, y: 0, width: Self.iconWidth, height: height))
    }
    reload.symbol = tab.liveState.displaysLoading ? "xmark" : "arrow.clockwise"
    // The title: favicon (15 pt) 4 pt before the text, centred between the left and right controls while there's room.
    let opacity = ink?.textOpacity(0.8) ?? 0.8
    let textOpacity = ink?.textOpacity(hoveringTitle ? 1 : 0.8) ?? (hoveringTitle ? 1 : 0.8)
    title.stringValue = app.preferences.showURLInTitleBar ? (tab.url?.absoluteString ?? "") : (tab.userFacingTitle ?? "")
    if app.preferences.showURLInTitleBar { TwinStub.notBuilt("URL title") }
    title.textColor = NSColor.labelColor.opacity(textOpacity)
    titleGroup.alphaValue = opacity
    let textWidth = ceil(title.intrinsicContentSize.width)
    let natural = 15 + 4 + textWidth
    let leftMin = left + 5, rightMin = bounds.width - right + 5 - 5
    let room = max(0, bounds.width - leftMin - rightMin - 10)
    let groupWidth = min(natural, room)
    // Centred in the pill when both sides' minimums allow, else pushed off the larger one.
    var x = (bounds.width - groupWidth) / 2
    x = max(x, leftMin + 5)
    x = min(x, bounds.width - rightMin - 5 - groupWidth)
    put(titleGroup, CGRect(x: x, y: 0, width: groupWidth, height: height))
    put(favicon, CGRect(x: 0, y: (height - 15) / 2, width: 15, height: 15))
    let textHeight = ceil(title.intrinsicContentSize.height)
    put(title, CGRect(x: 19, y: (height - textHeight) / 2, width: max(0, groupWidth - 19), height: textHeight))
  }

  // MARK: Hover and click

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { setHover(event) }
  override func mouseMoved(with event: NSEvent) { setHover(event) }
  override func mouseExited(with event: NSEvent) {
    hoveringPill = false
    hoveringTitle = false
    needsLayout = true
  }

  private func setHover(_ event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let overTitle = bounds.contains(point) && !back.frame.contains(point) && !forward.frame.contains(point)
      && !copyLink.frame.contains(point) && !(reload.isHidden ? false : reload.frame.contains(point))
    guard !hoveringPill || overTitle != hoveringTitle else { return }
    hoveringPill = true
    hoveringTitle = overTitle
    needsLayout = true
  }

  override func mouseDown(with event: NSEvent) {}

  override func mouseUp(with event: NSEvent) {
    guard let tab, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    app.openCommandBar?(CommandBarRequest(mode: .editURL(tabID: tab.id)))
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }

  private func copyLinkNow() {
    guard let tab, let url = tab.url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    app.toasts.post(Toast(title: "Copied link", text: url.host() ?? url.absoluteString, icon: "link", iconColorRole: side ? .accentAlt : .accent))
  }
}

/// Back or forward (`BackForwardButtons` + `TopBarGlyph`): `chevron.left` (turned for forward) at 16 pt in the band's icon
/// ink; hovered it grows to 1.2× (`interactiveSpring`), held it shrinks to 0.9 and springs back (0.2 s, damping 0.3).
@MainActor
final class TwinNavButton: NSView {
  var action: (() -> Void)?
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }
  private let forward: Bool
  private let glyph = CALayer()
  private var tracking: NSTrackingArea?
  private var hovering = false
  private var pressing = false

  init(forward: Bool) {
    self.forward = forward
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let color: NSColor = ink?.strong == true ? .labelColor : .secondaryLabelColor
    guard let image = TwinSymbols.image("chevron.left", pointSize: Metrics.topBarSymbolSize, color: color, appearance: effectiveAppearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    glyph.contents = image.image
    glyph.contentsScale = image.scale
    glyph.bounds = CGRect(origin: .zero, size: image.size)
    glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
    if forward { glyph.setAffineTransform(CGAffineTransform(rotationAngle: .pi)) }
  }

  private func applyScale() {
    let scale: CGFloat = pressing ? 0.9 : hovering ? 1.2 : 1
    let animation: Animation = pressing || !hovering ? .interactiveSpring() : .spring(response: 0.2, dampingFraction: 0.3)
    TwinLayerMotion.set(glyph, "transform.scale", to: scale, animation: AnimationPolicy.app(animation))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true; applyScale() }
  override func mouseExited(with event: NSEvent) { hovering = false; applyScale() }
  override func mouseDown(with event: NSEvent) { pressing = true; applyScale() }
  override func mouseUp(with event: NSEvent) {
    pressing = false
    applyScale()
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// A title pill's icon button (`TitleBarIconButton`): 13 pt bold, the band's icon ink, the accent at 80 % while hovered.
@MainActor
final class TwinPillIconButton: NSView {
  var action: (() -> Void)?
  var symbol: String { didSet { if symbol != oldValue { needsLayout = true } } }
  var ink: ToolbarInk? { didSet { if ink != oldValue { needsLayout = true } } }
  var accent: NSColor = .accentMain { didSet { needsLayout = true } }
  private let glyph = CALayer()
  private var tracking: NSTrackingArea?
  private var hovering = false

  init(symbol: String) {
    self.symbol = symbol
    super.init(frame: .zero)
    wantsLayer = true
    glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(glyph)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let color = hovering ? TwinInk.accent(accent, on: ink, appearance: appearance, opacity: 0.8)
      : (ink?.strong == true ? NSColor.labelColor : .secondaryLabelColor)
    guard let image = TwinSymbols.image(symbol, pointSize: 13, weight: .bold, color: color, appearance: appearance,
                                        scale: window?.backingScaleFactor ?? 2) else { return }
    glyph.contents = image.image
    glyph.contentsScale = image.scale
    glyph.bounds = CGRect(origin: .zero, size: image.size)
    glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    addCursorRect(bounds, cursor: .pointingHand)
  }
}

/// ToolbarInk's colour choices on NSColor (ToolbarInk+SwiftUI.swift's `accent`).
@MainActor
enum TwinInk {
  /// `accent` at `opacity` on the band where it reaches 3:1 over every point of it, else the band's primary ink.
  static func accent(_ accent: NSColor, on ink: ToolbarInk?, appearance: NSAppearance, opacity: Double = 1) -> NSColor {
    guard let ink, let bandAppearance = NSAppearance(named: ink.isDark ? .darkAqua : .aqua) else { return accent.opacity(opacity) }
    let reads = accent.srgbRGBA(for: bandAppearance).minimumContrast(over: ink.backgrounds, opacity: opacity) >= Contrast.icon
    return reads ? accent.opacity(opacity) : NSColor.labelColor.opacity(opacity)
  }
}
