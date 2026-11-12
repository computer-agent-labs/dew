import AppKit
import DewCore

/// The shell's own modal layer (Shell/ShellChrome.swift's `ModalLayer`, in AppKit): over the shell while
/// `app.modals.current` is set, taking clicks only then. A Peek: a clear backdrop (a click there closes it) and the page
/// cards blurred and dimmed behind it (`peekBlurred`), then the Peek's card. Anything else: grey at 30 % in luminosity
/// (with a hole for a shown sidebar when a page asks a question), a click there answers no / closes / asks to close a
/// pop-up (`backdropTapped`), then the modal's card.
///
/// Built so far: Peek, and the page questions on today's card (`TwinPrompts`). Not built yet: the pop-ups' cards (a
/// placeholder says so), Peek's find bar (`TwinStub`).
@MainActor
final class TwinShellModalLayer: NSView {
  private let app: AppState
  private let backdrop = Backdrop()
  private var blurs: [TwinPeekBlur] = []
  private var peek: TwinPeek?
  private var stub: NSView?
  private var shownModalID: String?
  private var observation: TwinObservation?
  private var geometry: ShellGeometry?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(backdrop)
    backdrop.tap = { [weak self] in
      guard let self, let modal = self.app.modals.current else { return }
      Self.backdropTapped(modal, in: self.app.modals, app: self.app)
    }
    observation = TwinObservation(read: { [weak self] in
      _ = self?.app.modals.current
      _ = self?.app.modals.stack.count
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? { app.modals.current != nil ? super.hitTest(point) : nil }

  func place(_ geometry: ShellGeometry) {
    self.geometry = geometry
    frame = CGRect(origin: .zero, size: geometry.input.windowSize)
    needsLayout = true
  }

  private static func isPeek(_ modal: ModalPresenter.Modal, app: AppState) -> Bool {
    if case .popup(let handle, _) = modal { return app.runtime.isPeek(handle) }
    return false
  }

  /// `ModalLayer.backdropTapped`.
  static func backdropTapped(_ modal: ModalPresenter.Modal, in presenter: ModalPresenter, app: AppState) {
    if case .popup(let handle, _) = modal, app.runtime.isPeek(handle) {
      presenter.dismissPopup(browserID: handle.id)
      app.runtime.closePeek(handle)
      app.updateMouseShield()
    } else if case .popup(let handle, _) = modal {
      presenter.present(.confirmation(ConfirmationRequest(
        title: "Close pop-up?", message: "Are you sure you want to close this pop-up?", icon: "macwindow",
        buttons: [
          .init(title: "Yes, close pop-up", style: .main) { [weak app, weak presenter] in
            guard let app, let presenter else { return }
            presenter.remove(id: "confirm.Close pop-up?")
            app.runtime.closePopup(handle)
            presenter.dismissPopup(browserID: handle.id)
          },
          .init(title: "Cancel", style: .cancel) { [weak presenter] in presenter?.remove(id: "confirm.Close pop-up?") },
        ])))
    } else {
      presenter.dismiss()
    }
  }

  override func layout() {
    super.layout()
    guard let geometry, let modal = app.modals.current else {
      isHidden = true
      peek?.removeFromSuperview(); peek = nil
      stub?.removeFromSuperview(); stub = nil
      blurs.forEach { $0.removeFromSuperview() }; blurs = []
      shownModalID = nil
      return
    }
    isHidden = false
    backdrop.frame = bounds
    let isPeek = Self.isPeek(modal, app: app)
    let modalID = String(describing: modal)
    if case .popup(let handle, let sourceID) = modal, isPeek {
      backdrop.showTone(nil, hole: .zero)
      // The page cards, blurred and dimmed, shrinking onto the cut-back cards.
      let rects = geometry.peekBlurred
      while blurs.count < rects.count { let b = TwinPeekBlur(cornerRadius: geometry.cornerRadius); addSubview(b, positioned: .above, relativeTo: backdrop); blurs.append(b) }
      while blurs.count > rects.count { blurs.removeLast().removeFromSuperview() }
      for (blur, rect) in zip(blurs, rects) { blur.place(rect) }
      stub?.removeFromSuperview(); stub = nil
      let fromSide = app.library.tab(withID: sourceID)?.displayInSideView == true
      let frames = geometry.peek(over: fromSide ? geometry.sideCard ?? geometry.mainCard : geometry.mainCard)
      if peek?.handle.id != handle.id {
        peek?.removeFromSuperview()
        let view = TwinPeek(app: app, handle: handle, sourceTabID: sourceID, presenter: app.modals)
        addSubview(view)
        peek = view
      }
      peek?.frame = bounds
      peek?.place(frames, cornerRadius: ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius))
    } else {
      blurs.forEach { $0.removeFromSuperview() }; blurs = []
      peek?.removeFromSuperview(); peek = nil
      let sidebar = geometry.sidebarPanelShown ? geometry.sidebarPanel ?? geometry.sidebar : geometry.sidebar
      let hole = app.modals.isPageQuestion(modal) && geometry.input.sidebarVisible ? sidebar : .zero
      backdrop.showTone(effectiveAppearance, hole: hole)
      if shownModalID != modalID || stub == nil {
        stub?.removeFromSuperview()
        let view: NSView
        if case .popup = modal {
          TwinStub.notBuilt("shell modal pop-up")
          view = TwinModalStub(app: app, title: "Pop-up") { [weak self] in
            guard let self, let modal = self.app.modals.current else { return }
            Self.backdropTapped(modal, in: self.app.modals, app: self.app)
          }
        } else {
          view = TwinPrompts.view(for: modal, presenter: app.modals, app: app)
        }
        addSubview(view)
        stub = view
      }
      let size = stub?.fittingSize ?? .zero
      stub?.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(),
                           y: ((bounds.height - size.height) / 2 + (modal.isPopup ? Metrics.topBarHeight / 2 : 0)).rounded(),
                           width: size.width, height: size.height)
    }
    shownModalID = modalID
  }

  /// The backdrop: clear for a Peek, else grey at 30 % in luminosity with its hole; a click on it (outside the hole) taps.
  final class Backdrop: NSView {
    var tap: (() -> Void)?
    private let tone = CAShapeLayer()
    private var hole = CGRect.zero

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      tone.fillRule = .evenOdd
      tone.compositingFilter = "luminosityBlendMode"
      tone.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(tone)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func showTone(_ appearance: NSAppearance?, hole: CGRect) {
      self.hole = hole
      tone.isHidden = appearance == nil
      guard let appearance else { return }
      tone.frame = bounds
      let path = CGMutablePath()
      path.addRect(bounds)
      if !hole.isEmpty { path.addRect(hole) }
      tone.path = path
      tone.fillColor = NSColor(white: 0.6, alpha: 0.3).cgColor(in: appearance)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = convert(point, from: superview)
      return hole.contains(local) ? nil : super.hitTest(point)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) { tap?() }
  }
}

/// The blur and dim over a page card behind a Peek (ShellChrome.swift's `PeekBlurView`): the material at 45 % over the
/// page, black 10 % over it, on the shrunk card, shrinking onto it from a gutter bigger on the Peek's spring.
@MainActor
final class TwinPeekBlur: NSView {
  private let blur = NSVisualEffectView()
  private let dim = NSView()
  private var shrunk = false

  init(cornerRadius: CGFloat) {
    super.init(frame: .zero)
    wantsLayer = true
    blur.material = .fullScreenUI
    blur.blendingMode = .withinWindow
    blur.state = .followsWindowActiveState
    blur.maskImage = Self.roundedMask(cornerRadius)
    blur.alphaValue = 0.45
    blur.autoresizingMask = [.width, .height]
    dim.wantsLayer = true
    dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.1).cgColor
    dim.layer?.cornerRadius = cornerRadius
    dim.layer?.cornerCurve = .continuous
    dim.autoresizingMask = [.width, .height]
    addSubview(blur)
    addSubview(dim)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// `VisualEffectBackground.roundedMask`: a stretchable rounded rect.
  static func roundedMask(_ radius: CGFloat) -> NSImage {
    let side = 2 * radius + 1
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      NSColor.black.setFill()
      NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
      return true
    }
    image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
    image.resizingMode = .stretch
    return image
  }

  func place(_ rect: CGRect) {
    frame = rect
    for sub in subviews { sub.frame = bounds }
    guard !shrunk, AnimationPolicy.app.enabled, let layer, rect.width > 0 else { return }
    shrunk = true
    let gutter = 2 * ShellGeometry.margin
    let size = rect.size
    let from = PeekSpring.transform(scale: CGSize(width: (size.width + gutter) / size.width, height: (size.height + gutter) / size.height),
                                    of: layer, size: size)
    layer.add(PeekSpring.animation("transform", from: NSValue(caTransform3D: from), to: NSValue(caTransform3D: CATransform3DIdentity)),
              forKey: "dew.peek.scale")
  }
}

/// Peek's card (ShellChrome.swift's `PeekModalContainer`, in AppKit): the link's page in a card rounded like the page
/// cards, on the frame colour with the high elevation's shadow and the panel outline, opening like an eye from a slit
/// across the middle (94 % wide, 2 pt tall) on the Peek's spring; its buttons in a column on the right sliding in 0.08 s
/// after (close, keep as a page, split screen, mini-window), each naming its key in a tooltip.
@MainActor
final class TwinPeek: NSView {
  private let app: AppState
  let handle: any BrowserHandle
  private let sourceTabID: UUID
  private let presenter: ModalPresenter
  private let ground = CALayer()
  private let outline = CAShapeLayer()
  private let page = BrowserContainerView()
  private let buttons: TwinPeekButtons
  private var opened = false

  static let slitWidthShare: CGFloat = 0.94
  static let slitHeight: CGFloat = 2

  init(app: AppState, handle: any BrowserHandle, sourceTabID: UUID, presenter: ModalPresenter) {
    self.app = app
    self.handle = handle
    self.sourceTabID = sourceTabID
    self.presenter = presenter
    buttons = TwinPeekButtons(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    ground.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "shadowPath": NSNull()]
    ground.cornerCurve = .continuous
    // `withElevation(.high)` (Apple's big shadow, reversed): black 30 % r10 7 down; 9 % r80 4 down (the faint wide one
    // is left to the first's shadow here; `TwinStub`).
    ground.shadowColor = NSColor.black.cgColor
    ground.shadowOpacity = 0.3
    ground.shadowRadius = 10
    ground.shadowOffset = CGSize(width: 0, height: 7)
    layer?.addSublayer(ground)
    addSubview(page)
    outline.fillColor = nil
    outline.lineWidth = 1
    outline.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "strokeColor": NSNull()]
    outline.zPosition = 5
    layer?.addSublayer(outline)
    addSubview(buttons)
    buttons.close = { [weak self] in self?.close() }
    buttons.keep = { [weak self] in self?.keep() }
    buttons.sendToSide = { [weak self] in self?.sendToSide() }
    buttons.popOut = { [weak self] in self?.popOut() }
    TwinStub.notBuilt("Peek's wide faint shadow")
    if app.runtime.peekFind(for: handle) != nil { TwinStub.notBuilt("Peek's find bar") }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Clicks go to the card and the buttons; beside them, to the backdrop under this view.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  func place(_ frames: (card: CGRect, buttons: CGRect), cornerRadius: CGFloat) {
    let card = frames.card
    let appearance = effectiveAppearance
    ground.backgroundColor = app.palette.background.cgColor(in: appearance)
    ground.cornerRadius = cornerRadius
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    page.frame = card
    page.layer?.cornerRadius = cornerRadius
    if presenter.holds(handle) {
      handle.setVisible(true)
      page.show(handle.view, frame: CGRect(origin: .zero, size: card.size))
    }
    let slit = CGRect(x: card.midX - card.width * Self.slitWidthShare / 2, y: card.midY - Self.slitHeight / 2,
                      width: card.width * Self.slitWidthShare, height: Self.slitHeight)
    let open = AnimationPolicy.app(.spring(response: PeekSpring.response, dampingFraction: PeekSpring.dampingFraction))
    if !opened {
      opened = true
      ground.frame = slit
      outline.frame = bounds
      outline.path = TwinShapes.continuous(slit.insetBy(dx: 0.5, dy: 0.5), radius: min(cornerRadius, 1))
      if open != nil, card.width > 0, card.height > 0, let layer = page.layer { Self.openLikeAnEye(layer, size: card.size, cornerRadius: cornerRadius) }
      buttons.slideIn()
    }
    TwinLayerMotion.set(ground, frame: card, animation: open)
    ground.shadowPath = TwinShapes.continuous(CGRect(origin: .zero, size: card.size), radius: cornerRadius)
    TwinLayerMotion.set(outline, path: TwinShapes.continuous(card.insetBy(dx: 0.5, dy: 0.5), radius: cornerRadius - 0.5), animation: open)
    let overflow = TwinPeekButtons.overflow
    buttons.frame = frames.buttons.insetBy(dx: -overflow, dy: -overflow)
    buttons.show(handle: handle, inMiniWindow: false)
  }

  /// PeekBrowserView's `openLikeAnEye`: a mask on the page's layer grows from the slit to the full card.
  private static func openLikeAnEye(_ layer: CALayer, size: CGSize, cornerRadius: CGFloat) {
    let full = CGRect(origin: .zero, size: size)
    let slit = CGRect(x: 0, y: 0, width: size.width * slitWidthShare, height: slitHeight)
    let mask = CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    mask.cornerRadius = cornerRadius
    mask.cornerCurve = .continuous
    mask.bounds = full
    mask.position = CGPoint(x: full.midX, y: full.midY)
    layer.mask = mask
    let open = PeekSpring.animation("bounds", from: NSValue(rect: slit), to: NSValue(rect: full))
    mask.add(open, forKey: "dew.peek.open")
    DispatchQueue.main.asyncAfter(deadline: .now() + open.duration) { [weak layer, weak mask] in
      if let layer, layer.mask === mask { layer.mask = nil }
    }
  }

  private func close() {
    presenter.dismissPopup(browserID: handle.id)
    app.runtime.closePeek(handle)
    app.updateMouseShield()
  }

  private func keep() {
    presenter.dismissPopup(browserID: handle.id)
    app.runtime.keepPeek(handle)
    app.refreshDisplayedTabs(immediately: true)
    app.updateMouseShield()
  }

  private func sendToSide() {
    presenter.dismissPopup(browserID: handle.id)
    app.runtime.adoptPopup(handle, inSide: true, asChildOf: nil)
    app.refreshDisplayedTabs(immediately: true)
    app.updateMouseShield()
  }

  private func popOut() {
    let source = app.library.tab(withID: sourceTabID)
    presenter.dismissPopup(browserID: handle.id)
    if let tab = app.runtime.adoptPopup(handle, inSide: false, asChildOf: source, select: true) {
      app.effects.openMiniWindows(for: [tab])
    }
    app.updateMouseShield()
  }
}

/// Peek's button column (ShellChrome.swift's `PeekButtonColumnView` and `PeekButtonStyle`): 36 pt pills 8 pt apart, the
/// selected page row's tint on the frame colour, embossed, a 14 pt semibold symbol; lighter under the pointer, 95 % and
/// sunk while pressed; sliding in from 12 pt left and from clear, 0.08 s after the card starts to open (spring 0.36,
/// 0.86). Clicks only on the buttons; the gaps are the backdrop's.
///
/// Not built yet: the pressed-in glass (`TwinStub`).
@MainActor
final class TwinPeekButtons: NSView {
  static let overflow: CGFloat = 8
  private let app: AppState
  private var buttons: [Button] = []
  private var toolTips: [TwinToolTip] = []
  var close: (() -> Void)?
  var keep: (() -> Void)?
  var sendToSide: (() -> Void)?
  var popOut: (() -> Void)?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.allowsGroupOpacity = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  private var store: ShortcutStore? { app.commandSystem?.env.shortcuts }

  private func keys(_ id: CommandID, preferring preferred: Shortcut? = nil) -> [String] {
    guard let store, let shortcuts = store.popupMapping[id]?.filter({ !store.isDisabled($0) }) else { return [] }
    return (shortcuts.first { $0 == preferred } ?? shortcuts.first).map(store.keycaps(for:)) ?? []
  }

  func show(handle: any BrowserHandle, inMiniWindow: Bool) {
    let traditional = store?.mappingMode == .traditional
    let specs: [(String, String, String, [String], () -> Void)] = [
      ("checkmark", "Close Peek", "peek.close", traditional ? keys(.closePeek) : keys(.closePopup), { [weak self] in self?.close?() }),
      ("arrow.up.left.and.arrow.down.right", "Keep as a page", "peek.keep",
       keys(.keepPopupAsPage, preferring: traditional ? Shortcut("o", .command) : nil), { [weak self] in self?.keep?() }),
      ("rectangle.righthalf.inset.fill.arrow.right", "Send to split screen", "peek.sendToSide", keys(.sendPopupToSideView),
       { [weak self] in self?.sendToSide?() }),
      ("pip.exit", "Pop out to mini-window", "peek.popOut", keys(.sendPopupToMiniWindow), { [weak self] in self?.popOut?() }),
    ]
    if buttons.count != specs.count {
      buttons.forEach { $0.removeFromSuperview() }
      buttons = specs.map { spec in
        let button = Button(app: app, symbol: spec.0, action: spec.4)
        button.setAccessibilityLabel(spec.1)
        button.setAccessibilityIdentifier(spec.2)
        E2EViewFramesTwin.tag(button, spec.2)
        addSubview(button)
        return button
      }
      toolTips = zip(buttons, specs).map { button, spec in
        TwinToolTip(on: button, app: app, side: .leading, layer: .modal) { [DewToolTip(spec.1, shortcut: spec.3)] }
      }
    }
    let size = ShellGeometry.peekButtonSize
    for (index, button) in buttons.enumerated() {
      button.frame = CGRect(x: Self.overflow, y: Self.overflow + CGFloat(index) * (size.height + ShellGeometry.peekButtonSpacing),
                            width: size.width, height: size.height)
      button.needsLayout = true
    }
  }

  /// Once per Peek: in place and opaque, the springs from the start.
  func slideIn() {
    guard let layer else { return }
    layer.opacity = 1
    guard AnimationPolicy.app.enabled else { return }
    let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + 0.08
    for (keyPath, from, to) in [("opacity", 0.0, 1.0), ("transform.translation.x", -12.0, 0)] {
      let spring = CASpringAnimation(keyPath: keyPath)
      spring.mass = 1
      spring.stiffness = pow(2 * .pi / 0.36, 2)
      spring.damping = 4 * .pi * 0.86 / 0.36
      spring.fromValue = from
      spring.toValue = to
      spring.duration = spring.settlingDuration
      spring.beginTime = begin
      spring.fillMode = .backwards
      layer.add(spring, forKey: "dew.peek.buttons.\(keyPath)")
    }
  }

  final class Button: NSView {
    private let app: AppState
    private let symbol: String
    private let action: () -> Void
    private let fill = CAShapeLayer()
    private let tint = CAShapeLayer()
    private let hover = CAShapeLayer()
    private let emboss = TwinEmboss()
    private let glyph = CALayer()
    private var hovering = false
    private var pressed = false
    private var tracking: NSTrackingArea?

    init(app: AppState, symbol: String, action: @escaping () -> Void) {
      self.app = app
      self.symbol = symbol
      self.action = action
      super.init(frame: .zero)
      wantsLayer = true
      for l in [fill, tint, hover] as [CALayer] { l.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()] }
      layer?.addSublayer(emboss.shadow)
      layer?.addSublayer(fill)
      layer?.addSublayer(tint)
      layer?.addSublayer(emboss.light)
      layer?.addSublayer(hover)
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(glyph)
      setAccessibilityRole(.button)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let radius = Metrics.tabRowCornerRadius
      let path = TwinShapes.continuous(bounds, radius: radius)
      for l in [fill, tint, hover] { l.frame = bounds; l.path = path }
      fill.fillColor = app.palette.background.cgColor(in: appearance)
      tint.fillColor = (app.palette.neutralSelection?.page ?? app.palette.accent.opacity(0.25)).cgColor(in: appearance)
      hover.fillColor = NSColor.labelColor.opacity(hovering && !pressed ? 0.06 : 0).cgColor(in: appearance)
      emboss.update(rect: bounds, cornerRadius: radius, dark: ColorMath.isDark(appearance), isOn: !pressed)
      if pressed { TwinStub.notBuilt("Peek button pressed-in glass") }
      if let image = TwinSymbols.image(symbol, pointSize: 14, weight: .semibold, color: .labelColor, appearance: appearance,
                                       scale: window?.backingScaleFactor ?? 2) {
        glyph.contents = image.image
        glyph.contentsScale = image.scale
        glyph.bounds = CGRect(origin: .zero, size: image.size)
        glyph.position = CGPoint(x: bounds.midX, y: bounds.midY)
      }
    }

    private func setPressed(_ on: Bool) {
      pressed = on
      let scale: CGFloat = on ? 0.95 : 1
      let transform = PeekSpring.transform(scale: CGSize(width: scale, height: scale), of: layer!, size: bounds.size)
      TwinLayerMotion.replace(layer!, "transform", to: NSValue(caTransform3D: transform), animation: AnimationPolicy.app(.interactiveSpring()))
      needsLayout = true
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
    override func mouseDown(with event: NSEvent) { setPressed(true) }
    override func mouseUp(with event: NSEvent) {
      setPressed(false)
      if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
    }

    override func resetCursorRects() {
      super.resetCursorRects()
      addCursorRect(bounds, cursor: .pointingHand)
    }
  }
}
