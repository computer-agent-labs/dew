import AppKit
import DewCore

/// The shell's own modal layer (Shell/ShellChrome.swift's `ModalLayer`, in AppKit): over the shell while
/// `app.modals.current` is set, taking clicks only then. A Peek: a clear backdrop (a click there closes it) and the page
/// cards blurred and dimmed behind it (`peekBlurred`: the main card; the side card's blur is its host's, so it slides with it), then the Peek's card. Anything else: grey at 30 % in luminosity
/// (a page's question is its page's own now, `PageCards`), a click there answers no / closes / asks to close a
/// pop-up (`backdropTapped`), then the modal's card.
///
/// Built so far: Peek (and its find bar, `TwinFindBar`), pop-ups (`TwinPopupStack`), the page questions on today's card
/// (`TwinPrompts`). Not built yet: the rest of the page questions (a placeholder says so; `TwinStub`).
///
/// A change in a modal lays out only this layer, never the root (as today's `ModalLayerHost`): the root makes a
/// `ModalLayerHostingView` (below). With `AppState.peekInRoot` (`DEW_PEEK_IN_ROOT=1` and the ladder) it makes this class
/// itself, whose changes also lay out the whole root (`asksForLayout`), as today's layer drawn in the root.
@MainActor
class TwinShellModalLayer: NSView {
  private let app: AppState
  private let backdrop = Backdrop()
  private var blurs: [TwinPeekBlur] = []
  private var peek: TwinPeek?
  private var stub: NSView?
  private var shownModalID: String?
  private var observation: TwinObservation?
  private var geometry: ShellGeometry?
  /// What `layout()` shows, as the observation last read it (the layer is laid out inside the root's
  /// layout, so it reads no app state there).
  private struct Shown {
    var modal: ModalPresenter.Modal?
    var isPeek = false
    var peekFromSide = false
    var cardRadius: CGFloat = 0
  }
  private var shown = Shown()
  /// A modal going under the change's animation (`.transition(.opacity)`): what was shown, kept (drawn, no clicks: the
  /// presenter has none) while the layer fades out.
  private var leaving: Shown?
  private var leaveGeneration = 0
  /// The root's layout, asked for on each change of what the layer shows: set only with `AppState.peekInRoot` (the
  /// layer drawn with the shell, as before).
  var asksForLayout: (() -> Void)?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    TwinLayerTabLinks.install()
    wantsLayer = true
    addSubview(backdrop)
    backdrop.tap = { [weak self] in
      guard let self, let modal = self.app.modals.current else { return }
      Self.backdropTapped(modal, in: self.app.modals, app: self.app)
    }
    // Value-compared: the modal (by its view key and, for a pop-up, its page's id), the stack, and what the layout needs of
    // the app for it.
    observation = TwinObservation(value: { [weak self] () -> TwinReads in
      var r = TwinReads()
      guard let self else { return r }
      let modal = self.app.modals.current
      r.add(modal.map { TwinPrompts.viewKey(for: $0) })
      r.add(self.app.modals.stack.count)
      if case .popup(let handle, let sourceID) = modal {
        r.add(handle.id)
        r.add(sourceID)
        r.add(self.app.runtime.isPeek(handle))
        r.add(self.app.library.tab(withID: sourceID)?.displayInSideView == true)
      }
      r.add(self.app.layout.windowCornerRadius)
      return r
    }, changed: { [weak self] motion in self?.takeShown(motion: motion) })
    takeShown()
  }

  /// Reads what the layer shows now (outside layout). Coming or going (`if let modal` with `.transition(.opacity)`), the
  /// layer fades on the change's animation (`motion`: the transaction's, none, as most changes come, at once); a modal
  /// replacing another doesn't fade.
  private func takeShown(motion: Animation? = nil) {
    let was = shown.modal != nil
    var next = Shown()
    next.modal = app.modals.current
    if let modal = next.modal {
      next.isPeek = Self.isPeek(modal, app: app)
      if case .popup(_, let sourceID) = modal { next.peekFromSide = app.library.tab(withID: sourceID)?.displayInSideView == true }
    }
    next.cardRadius = ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
    let fade = motion.flatMap { AnimationPolicy.app.enabled ? $0 : nil }
    if let layer {
      if was, next.modal == nil, let fade {
        // Going: the old content stays while the layer fades out, then goes.
        leaving = shown
        leaveGeneration += 1
        let generation = leaveGeneration
        TwinLayerMotion.set(layer, "opacity", to: 0, animation: fade)
        DispatchQueue.main.asyncAfter(deadline: .now() + fade.duration) { [weak self] in
          guard let self, self.leaveGeneration == generation else { return }
          self.leaving = nil
          self.syncViews()
          self.askLayout()
        }
        shown = next
        askLayout()
        return
      }
      if next.modal != nil, !was {
        // Coming: from nothing up to full on the change's animation, or, back while the last one was still going, from
        // the opacity it shows now.
        let wasLeaving = leaving != nil
        leaving = nil
        leaveGeneration += 1
        if fade != nil, !wasLeaving { layer.opacity = 0 }
        TwinLayerMotion.set(layer, "opacity", to: 1, animation: fade)
      } else if was, next.modal == nil {
        // Gone at once.
        TwinLayerMotion.set(layer, "opacity", to: 1, animation: nil)
      }
    }
    shown = next
    syncViews()
    askLayout()
  }

  /// This layer's layout, and with `AppState.peekInRoot` the root's (`asksForLayout`).
  func askLayout() {
    needsLayout = true
    asksForLayout?()
  }

  /// What `layout()` and the views show: a going modal's until its fade ends.
  private var drawn: Shown { shown.modal == nil ? leaving ?? shown : shown }

  /// The Peek or the modal's card for what `shown` holds: made here as it changes (a new one per view key, a Peek per
  /// page), not in `layout()`, which only places them.
  private func syncViews() {
    let shown = drawn
    guard let modal = shown.modal else {
      peek?.removeFromSuperview(); peek = nil
      stub?.removeFromSuperview(); stub = nil
      shownModalID = nil
      return
    }
    let modalID = TwinPrompts.viewKey(for: modal)
    if case .popup(let handle, let sourceID) = modal, shown.isPeek {
      stub?.removeFromSuperview(); stub = nil
      // The handle, not its id (1e4ee8bb5): a Peek made after its card shows changes id once Chromium makes its browser,
      // which made the card again and slid its buttons in a second time.
      if peek?.handle !== handle {
        peek?.removeFromSuperview()
        let view = TwinPeek(app: app, handle: handle, sourceTabID: sourceID, presenter: app.modals)
        addSubview(view)
        peek = view
      }
    } else {
      peek?.removeFromSuperview(); peek = nil
      let keepsPopups: Bool = { if case .popup = modal { return stub is TwinPopupStack } else { return false } }()
      if !keepsPopups, shownModalID != modalID || stub == nil {
        stub?.removeFromSuperview()
        let view: NSView
        if case .popup = modal {
          view = TwinPopupStack(app: app, presenter: app.modals)
        } else {
          view = TwinPrompts.view(for: modal, presenter: app.modals, app: app)
        }
        addSubview(view)
        stub = view
      }
    }
    shownModalID = modalID
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Clicks only while a modal shows, and then never on the layer itself: where nothing in it takes a click (the
  /// backdrop's hole over the shown sidebar under a page's question, beside that question's card) it reaches what's
  /// under it, as today's `ModalLayer.clickThrough` with `ModalCardArea` and the root's backdrop with its hole.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard app.modals.current != nil else { return nil }
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  /// The shell's geometry, on the shell's motion: under an open Peek its blur and card move with the page cards (the
  /// split opening or closing), as today's, laid out on the shell's transaction, do.
  func place(_ geometry: ShellGeometry, motion: Animation? = nil) {
    self.geometry = geometry
    nextMotion = motion
    frame = CGRect(origin: .zero, size: geometry.input.windowSize)
    needsLayout = true
  }
  /// The motion of the geometry just placed, for the layout that lays it out (then none).
  private var nextMotion: Animation?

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
    } else if case .passkey = modal {
      // A click beside a passkey card doesn't cancel the sign-in (a phone or a key may be mid-way): Cancel or Esc does.
      return
    } else {
      presenter.dismiss()
    }
  }

  override func layout() {
    super.layout()
    let shown = drawn
    guard let geometry, let modal = shown.modal else {
      isHidden = true
      blurs.forEach { $0.removeFromSuperview() }; blurs = []
      return
    }
    isHidden = false
    backdrop.frame = bounds
    let motion = nextMotion
    nextMotion = nil
    if case .popup = modal, shown.isPeek {
      backdrop.showTone(nil, hole: .zero)
      // The page cards, blurred and dimmed, shrinking onto the cut-back cards.
      let rects = geometry.peekBlurred
      while blurs.count < rects.count { let b = TwinPeekBlur(cornerRadius: geometry.cornerRadius); addSubview(b, positioned: .above, relativeTo: backdrop); blurs.append(b) }
      while blurs.count > rects.count { blurs.removeLast().removeFromSuperview() }
      for (i, (blur, rect)) in zip(blurs, rects).enumerated() {
        // The main card's blur moves with the card; the hover-mode drop target's (over it) as before.
        if i == 0 { blur.move(to: rect, motion: motion) } else { blur.place(rect) }
      }
      let fromSide = shown.peekFromSide
      let frames = geometry.peek(over: fromSide ? geometry.sideCard ?? geometry.mainCard : geometry.mainCard)
      peek?.frame = bounds
      peek?.place(frames, cornerRadius: shown.cardRadius, motion: motion)
    } else {
      blurs.forEach { $0.removeFromSuperview() }; blurs = []
      // No hole: a page's question is the page's own now (`PageCards`), never in this window list.
      backdrop.showTone(effectiveAppearance, hole: .zero)
      if let popups = stub as? TwinPopupStack, case .popup(let handle, let sourceID) = modal {
        popups.frame = bounds
        popups.show(front: handle, sourceTabID: sourceID)
        return
      }
      let size = stub?.fittingSize ?? .zero
      stub?.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(),
                           y: ((bounds.height - size.height) / 2 + (modal.isPopup ? Metrics.topBarHeight / 2 : 0)).rounded(),
                           width: size.width, height: size.height)
    }
  }

  /// The backdrop: clear for a Peek, else grey at 30 % in luminosity with its hole; a click on it (outside the hole) taps.
  final class Backdrop: NSView {
    /// Today's tap area takes no click into a window that isn't key or with Dew behind (its SwiftUI gesture ignores the
    /// window-activating click); a background test run's posted press is no such click (`TwinActivatingPress`).
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { !TwinActivatingPress.isActivating(in: window) }
    var tap: (() -> Void)?
    private let tone = TwinStillShapeLayer()
    private var hole = CGRect.zero

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      tone.fillRule = .evenOdd
      // Core Image's own luminosity: over the whole window it reproduces today's `.blendMode(.luminosity)` exactly (the
      // camera prompt's dim, 208 on a white page in both); the swapped name gave 236.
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

    /// A press and its release both on the backdrop itself: a click on the card over it that nothing in the card takes
    /// can come up the responder chain to here, and isn't a click beside the card.
    private var clickOut = TwinClickOut()
    // Pointer action: backdrop-click
    override func mouseDown(with event: NSEvent) { clickOut.down(event, on: self) }
    // Pointer action: backdrop-click
    override func mouseUp(with event: NSEvent) { if clickOut.up(event, on: self) { tap?() } }
  }
}

/// The shell's modal layer in a layer of its own (Shell/ModalLayerHost.swift's `ModalLayerHostingView`, in
/// AppKit): Peek, the pages' questions and pop-ups, laid out by themselves, so a change in one doesn't lay out the shell
/// The root only gives it the shell's geometry. It takes clicks as
/// `TwinShellModalLayer` does. Not made with `AppState.peekInRoot` (`DEW_PEEK_IN_ROOT=1` and the ladder): the root holds
/// a plain `TwinShellModalLayer` then, which lays the root out with it.
@MainActor
final class ModalLayerHostingView: TwinShellModalLayer {
  /// Layout passes of the modal layer (perf harness: what the root's `SidebarCellCounters.rootLayouts` no longer counts).
  static var layouts = 0

  override func layout() {
    super.layout()
    Self.layouts += 1
  }

  /// The modal layer in `view`'s tree (the window's content view), if it has one (tests).
  static func find(in view: NSView) -> ModalLayerHostingView? {
    if let host = view as? ModalLayerHostingView { return host }
    for subview in view.subviews {
      if let host = find(in: subview) { return host }
    }
    return nil
  }
}

/// The blur and dim over a page card behind a Peek (ShellChrome.swift's `PeekBlurView`): the material at 45 % over the
/// page (full over our flat colour, `PeekBlurView.blurStrength(flat:)`), black 10 % over it, on the shrunk card, shrinking
/// onto it from a gutter bigger on the Peek's spring.
@MainActor
final class TwinPeekBlur: NSView {
  private let blur = TwinMaterialView()
  private let dim = NSView()
  private var shrunk = false
  private let cornerRadius: CGFloat
  /// While it moves (`move`): the shape it shows, over a frame wide enough for where it was and where it goes.
  private var moveMask: CALayer?
  private var moveGeneration = 0

  init(cornerRadius: CGFloat) {
    self.cornerRadius = cornerRadius
    super.init(frame: .zero)
    wantsLayer = true
    blur.material = .fullScreenUI
    blur.blendingMode = .withinWindow
    blur.state = .followsWindowActiveState
    blur.maskImage = Self.roundedMask(cornerRadius)
    blur.alphaValue = Self.blurStrength(flat: MaxGlass.drawsFlat)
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

  /// `PeekBlurView.blurStrength(flat:)`: light, so the page still shows (0.45), but full over our flat colour (Reduce
  /// Transparency, unsupported glass), where a 45 % blur would leave the page sharp and legible under it.
  static func blurStrength(flat: Bool) -> CGFloat { flat ? 1 : 0.45 }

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

  /// To `rect` on `motion` (the page cards moving under an open Peek), as today's blur, which SwiftUI lays out at each
  /// frame of the motion. The material blurs at the view's frame and doesn't follow a layer's motion, so the frame takes
  /// in where it shows now and where it goes, and a mask with its rounded shape moves between them on the same curve as
  /// the card (the same transaction); at the end the frame is `rect` and the mask goes. With no motion, or not placed
  /// yet: `place`.
  func move(to rect: CGRect, motion: Animation?) {
    guard shrunk, let motion, AnimationPolicy.app.enabled, let layer, rect.width > 0 else {
      endMove()
      return place(rect)
    }
    let shown = shownFrame
    guard shown != rect else { return }
    let union = shown.union(rect)
    let mask = moveMask ?? TwinStillLayer()
    mask.backgroundColor = NSColor.black.cgColor
    mask.cornerRadius = cornerRadius
    mask.cornerCurve = .continuous
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    frame = union
    for sub in subviews where sub.frame != bounds { sub.frame = bounds }
    mask.removeAllAnimations()
    mask.frame = shown.offsetBy(dx: -union.minX, dy: -union.minY)
    layer.mask = mask
    CATransaction.commit()
    moveMask = mask
    TwinLayerMotion.set(mask, frame: rect.offsetBy(dx: -union.minX, dy: -union.minY), animation: motion)
    moveGeneration &+= 1
    let generation = moveGeneration
    DispatchQueue.main.asyncAfter(deadline: .now() + motion.duration) { [weak self] in
      guard let self, self.moveGeneration == generation else { return }
      self.endMove()
      self.place(rect)
    }
  }

  /// Where it shows now: its mask's shape mid-move (as drawn), else its frame.
  private var shownFrame: CGRect {
    guard let mask = moveMask else { return frame }
    let at = mask.presentation()?.frame ?? mask.frame
    return at.offsetBy(dx: frame.minX, dy: frame.minY)
  }

  private func endMove() {
    moveGeneration &+= 1
    guard moveMask != nil else { return }
    layer?.mask = nil
    moveMask = nil
  }

  func place(_ rect: CGRect) {
    frame = rect
    for sub in subviews { sub.frame = bounds }
    // Again at each placing, as today's `updateNSView`: a Reduce Transparency change made while a Peek is open takes at
    // its next one (a Peek is made anew each time it opens).
    blur.alphaValue = Self.blurStrength(flat: MaxGlass.drawsFlat)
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
  private let ground = TwinStillLayer()
  /// The frame colour as last read (`place`, run from the layer's layout, reads this copy).
  private var groundColor: NSColor = .staticBackground
  private var paletteObservation: TwinObservation?
  private let wideGround = TwinStillLayer()
  private let outline = TwinStillShapeLayer()
  private let page = BrowserContainerView()
  private let buttons: TwinPeekButtons
  private var opened = false
  /// ⌘F over the Peek's page: the find bar over its top, inside the card's rounded shape, sliding in and out from the
  /// top on easeInOut 0.2 (`FindBarView(peek:find:).transition(.move(edge: .top))`).
  private let findClip = FindClip()

  /// The find bar's clip: it takes no clicks of its own (the Peek's page is under it), only the bar's.
  final class FindClip: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
      let hit = super.hitTest(point)
      return hit === self ? nil : hit
    }
  }
  private var findBar: TwinFindBar?
  private var findObservation: TwinObservation?
  /// A certificate error: the warning over the Peek's page, as over a page in a pane.
  private var certificateWarning: TwinPopupCertificateWarning?
  /// The page's find state, whether it's finding, and whether the presenter still holds the Peek's page, as last read
  /// (`place`, run from the layer's layout, reads these copies).
  private let find: PeekFindState?
  private var finding = false
  private var held = false
  /// While the card shrinks on the cards' motion: the page's size from before it, which the page keeps until the end.
  private var pageHold: (size: CGSize, generation: Int)?
  private var pageHoldGeneration = 0
  private var heldObservation: TwinObservation?
  /// The page's temporary width fit, as last read (`PeekModalContainer`'s `fit`): a fifth button under the column while
  /// it's on, and the column a button taller.
  private var fit: Double?
  private var fitObservation: TwinObservation?
  /// Saved logins and addresses under the Peek's focused field (`PeekModalContainer`'s overlay): its page is a page of
  /// its own there (`PasswordsSystem+Popups`).
  private var suggestions: TwinPageSuggestions?

  static let slitWidthShare: CGFloat = 0.94
  static let slitHeight: CGFloat = 2

  init(app: AppState, handle: any BrowserHandle, sourceTabID: UUID, presenter: ModalPresenter) {
    self.app = app
    self.handle = handle
    self.sourceTabID = sourceTabID
    self.presenter = presenter
    buttons = TwinPeekButtons(app: app)
    groundColor = app.palette.background
    find = app.runtime.peekFind(for: handle)
    finding = find?.isFinding == true
    held = presenter.holds(handle)
    fit = find?.pageWidthFitFactor
    super.init(frame: .zero)
    paletteObservation = TwinObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
      guard let self else { return }
      self.groundColor = self.app.palette.background
      self.askLayout()
    })
    wantsLayer = true
    ground.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "shadowPath": NSNull()]
    ground.cornerCurve = .continuous
    // `withElevation(.high)` (Apple's big shadow, reversed): black 30 % r10 7 down on the card's ground, and under it the
    // faint wide one, 9 % r80 4 down, on a ground of its own that opens with it.
    ground.shadowColor = NSColor.black.cgColor
    ground.shadowOpacity = 0.3
    ground.shadowRadius = 10
    wideGround.actions = ground.actions
    wideGround.shadowColor = NSColor.black.cgColor
    wideGround.shadowOpacity = 0.09
    wideGround.shadowRadius = 80
    layer?.addSublayer(wideGround)
    wideGround.shadowOffset = TwinShadow.offset(down: 4, for: wideGround)
    layer?.addSublayer(ground)
    ground.shadowOffset = TwinShadow.offset(down: 7, for: ground)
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
    buttons.widthFit = { [weak self] in _ = self?.handle.cancelPageWidthFit() }
    buttons.fit = fit
    if let find {
      fitObservation = TwinObservation(value: { [weak find] in find?.pageWidthFitFactor }, changed: { [weak self, weak find] _ in
        guard let self else { return }
        self.fit = find?.pageWidthFitFactor
        self.buttons.fit = self.fit
        self.askLayout()
      })
    }
    findClip.wantsLayer = true
    findClip.layer?.masksToBounds = true
    findClip.layer?.cornerCurve = .continuous
    addSubview(findClip, positioned: .above, relativeTo: page)
    // Over the page, under the find bar. Its page id comes as it's shown (`TabRuntime.presentPeek` →
    // `AppEffects.presentPopup`), before its card.
    if let id = app.passwords?.popupPageID(of: handle) {
      let overlay = TwinPageSuggestions(app: app, tabID: id)
      addSubview(overlay, positioned: .below, relativeTo: findClip)
      suggestions = overlay
    }
    certificateWarning = TwinPopupCertificateWarning(app: app, handle: handle, host: self, page: page)
    if let find {
      findObservation = TwinObservation(value: { [weak find] in find?.isFinding == true }, changed: { [weak self, weak find] _ in
        guard let self else { return }
        self.finding = find?.isFinding == true
        self.updateFind(animated: true)
      })
    }
    // Already finding as it opens: the bar's in place (its width follows the card in `place`).
    if finding { updateFind(animated: false) }
    heldObservation = TwinObservation(value: { [weak self] in self.map { $0.presenter.holds($0.handle) } ?? false },
                                      changed: { [weak self] _ in
      guard let self else { return }
      self.held = self.presenter.holds(self.handle)
      self.askLayout()
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Its holder's layout: the shell's modal layer (and with `AppState.peekInRoot` the root, `TwinShellModalLayer.askLayout`)
  /// or a mini-window's.
  private func askLayout() {
    if let layer = superview as? TwinShellModalLayer { layer.askLayout() } else { superview?.needsLayout = true }
  }

  override var isFlipped: Bool { true }

  /// Clicks go to the card and the buttons; beside them, to the backdrop under this view.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  private func updateFind(animated: Bool) {
    guard let find else { return }
    let motion = animated ? AnimationPolicy.app(FindBarView.slide) : nil
    // As tall as its row (`TwinFindBar.height`'s instance value).
    func frames(_ height: CGFloat) -> (shown: CGRect, above: CGRect) {
      let shown = CGRect(x: 0, y: 0, width: findClip.bounds.width, height: height)
      return (shown, shown.offsetBy(dx: 0, dy: -height))
    }
    if finding {
      let bar = findBar ?? {
        let bar = TwinFindBar(app: app, peek: handle, find: find)
        findClip.addSubview(bar)
        findBar = bar
        bar.frame = frames(bar.height).above
        return bar
      }()
      TwinLayerMotion.set(bar, frame: frames(bar.height).shown, animation: motion)
    } else if let bar = findBar {
      findBar = nil
      TwinLayerMotion.set(bar, frame: frames(bar.frame.height).above, animation: motion)
      DispatchQueue.main.asyncAfter(deadline: .now() + (motion?.duration ?? 0)) { bar.removeFromSuperview() }
    }
    // With `AppState.peekInRoot` the bar's slide also lays out the root, as today's find bar drawn in the root re-renders
    // it on ⌘F (the arm is the faithful "before"); in its own layer it lays out nothing (a Core Animation slide).
    if let layer = superview as? TwinShellModalLayer, layer.asksForLayout != nil { layer.askLayout() }
  }

  func place(_ frames: (card: CGRect, buttons: CGRect), cornerRadius: CGFloat, motion: Animation? = nil) {
    let card = frames.card
    // Open already: a move of the card under it (the split opening or closing) carries it on the shell's motion.
    let move = opened ? motion : nil
    TwinLayerMotion.set(findClip, frame: card, animation: move)
    findClip.layer?.cornerRadius = cornerRadius
    findBar?.frame.size.width = card.width
    let appearance = effectiveAppearance
    ground.backgroundColor = groundColor.cgColor(in: appearance)
    ground.cornerRadius = cornerRadius
    outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
    let pageBefore = pageHold?.size ?? page.frame.size
    TwinLayerMotion.set(page, frame: card, animation: move)
    page.layer?.cornerRadius = cornerRadius
    if let suggestions { TwinLayerMotion.set(suggestions, frame: card, animation: move) }
    // The card shrinking with the cards (⌘→ opening the split): the page keeps its larger size, clipped as the card closes
    // in, and fits once at the end, as the page cards' (`TwinPageCard`'s hold) and today's. Sized to the end at once, it
    // showed the card's ground in a strip along its trailing edge for the slide.
    let shrinks = pageBefore.width > card.width + 0.5 || pageBefore.height > card.height + 0.5
    if let hold = AnimationPolicy.app(move), shrinks, pageBefore.width > 0, pageBefore.height > 0 {
      pageHoldGeneration &+= 1
      let generation = pageHoldGeneration
      pageHold = (pageBefore, generation)
      DispatchQueue.main.asyncAfter(deadline: .now() + hold.duration) { [weak self] in
        guard let self, self.pageHold?.generation == generation else { return }
        self.pageHold = nil
        self.superview?.needsLayout = true
      }
    } else if move == nil || !shrinks {
      pageHold = nil
    }
    if held {
      handle.setVisible(true)
      if let hold = pageHold {
        page.show(handle.view, frame: CGRect(origin: .zero, size: hold.size), containerSize: hold.size, animated: true)
      } else {
        page.show(handle.view, frame: CGRect(origin: .zero, size: card.size))
      }
    }
    certificateWarning?.place(card, cornerRadius: cornerRadius)
    let slit = CGRect(x: card.midX - card.width * Self.slitWidthShare / 2, y: card.midY - Self.slitHeight / 2,
                      width: card.width * Self.slitWidthShare, height: Self.slitHeight)
    let open = AnimationPolicy.app(.spring(response: PeekSpring.response, dampingFraction: PeekSpring.dampingFraction))
    let opening = !opened
    if !opened {
      opened = true
      ground.frame = slit
      wideGround.frame = slit
      outline.frame = bounds
      outline.path = TwinShapes.continuous(slit.insetBy(dx: 0.5, dy: 0.5), radius: min(cornerRadius, 1))
      if open != nil, card.width > 0, card.height > 0, let layer = page.layer { Self.openLikeAnEye(layer, size: card.size, cornerRadius: cornerRadius) }
      buttons.slideIn()
    }
    // Its opening (from the slit) and a change with no motion keep the Peek's spring; a move with the cards takes theirs.
    let groundMotion = opening ? open : (move ?? open)
    TwinLayerMotion.set(ground, frame: card, animation: groundMotion)
    TwinLayerMotion.set(wideGround, frame: card, animation: groundMotion)
    ground.shadowPath = TwinShapes.continuous(CGRect(origin: .zero, size: card.size), radius: cornerRadius)
    wideGround.shadowPath = ground.shadowPath
    // `withElevation(.high)` is on the eye's own shape: its shadow opens from the slit with it, on the same spring.
    if opening, let open, let motion = open.caAnimation(keyPath: "shadowPath", in: ground) as? CABasicAnimation {
      motion.fromValue = TwinShapes.continuous(CGRect(origin: .zero, size: slit.size), radius: min(cornerRadius, 1))
      motion.toValue = ground.shadowPath
      TwinLayerMotion.startsShown(motion)
      ground.add(motion, forKey: "twin.shadowPath")
      wideGround.add(motion, forKey: "twin.shadowPath")
      ShellPerfCounters.motion(motion.duration / Double(motion.speed == 0 ? 1 : motion.speed))
    }
    TwinLayerMotion.set(outline, path: TwinShapes.continuous(card.insetBy(dx: 0.5, dy: 0.5), radius: cornerRadius - 0.5), animation: groundMotion)
    let overflow = TwinPeekButtons.overflow
    var column = frames.buttons
    if fit != nil { column.size.height += ShellGeometry.peekButtonSize.height + ShellGeometry.peekButtonSpacing }
    TwinLayerMotion.set(buttons, frame: column.insetBy(dx: -overflow, dy: -overflow), animation: move)
    buttons.place()
  }

  /// In a mini-window (`PeekModalContainer(inMiniWindow: true)`): its two buttons.
  var inMiniWindow = false { didSet { buttons.inMiniWindow = inMiniWindow } }

  /// PeekBrowserView's `openLikeAnEye`: a mask on the page's layer grows from the slit to the full card.
  private static func openLikeAnEye(_ layer: CALayer, size: CGSize, cornerRadius: CGFloat) {
    let full = CGRect(origin: .zero, size: size)
    let slit = CGRect(x: 0, y: 0, width: size.width * slitWidthShare, height: slitHeight)
    let mask = TwinStillLayer()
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
    // Pop out never changes what the main window shows (`TabRuntime.adoptPopup`): the page shows in its mini-window only.
    if let tab = app.runtime.adoptPopup(handle, inSide: false, asChildOf: source) {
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
  /// The width fit's button: Actual Size for the Peek's page (its temporary fit undone).
  var widthFit: (() -> Void)?
  /// The Peek's page's temporary width fit (nil: none, no fifth button).
  var fit: Double? { didSet { if fit != oldValue { takeSpecs() } } }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.allowsGroupOpacity = true
    takeSpecs()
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
    // Left out when off: single keys turned off, or a key the page keeps under "Always the website" (`hintShortcut`).
    guard let store, let shortcuts = store.popupMapping[id]?.filter({ !store.isDisabled($0) && !store.isOffOverPages($0, for: id) })
    else { return [] }
    return (shortcuts.first { $0 == preferred } ?? shortcuts.first).map(store.keycaps(for:)) ?? []
  }

  /// A button's symbol, label, E2E id and key caps (Equatable: its tooltip and label follow a remap).
  private struct Spec: Equatable {
    var symbol: String
    var label: String
    var id: String
    var keys: [String]
    /// Its accessibility hint (the width fit's: its words).
    var hint: String?
  }
  private var specs: [Spec] = []
  private var specObservation: TwinObservation?
  /// In a mini-window only Close and Pop out (to a new mini-window), as today's `buttons`.
  var inMiniWindow = false { didSet { if inMiniWindow != oldValue { takeSpecs() } } }

  /// The buttons and their keys, from the shortcut store (outside layout; `place()` only frames them).
  private func readSpecs() -> [Spec] {
    let classic = store?.mappingMode == .classic
    var specs = [Spec(symbol: "checkmark", label: "Close Peek", id: "peek.close", keys: classic ? keys(.closePeek) : keys(.closePopup))]
    if !inMiniWindow {
      specs.append(Spec(symbol: "arrow.up.left.and.arrow.down.right", label: "Keep as a page", id: "peek.keep",
                        keys: keys(.keepPopupAsPage, preferring: classic ? Shortcut("o", .command) : nil)))
      specs.append(Spec(symbol: "rectangle.righthalf.inset.fill.arrow.right", label: "Open as side page", id: "peek.sendToSide",
                        keys: keys(.sendPopupToSideView)))
    }
    specs.append(Spec(symbol: "pip.exit", label: inMiniWindow ? "Pop out to a new mini-window" : "Pop out to mini-window", id: "peek.popOut",
                      keys: keys(.sendPopupToMiniWindow)))
    // The page fitted to the Peek's width: Actual Size undoes it (its key is Actual Size's, not the pop-up mapping's).
    if let fit {
      let title = DewToolTip.pageWidthFitTitle(fit)
      specs.append(Spec(symbol: "arrow.left.and.right", label: title, id: "peek.widthFit", keys: app.keycaps(.zoomReset), hint: title))
    }
    return specs
  }

  private func takeSpecs() {
    let next = readSpecs()
    if specObservation == nil {
      specObservation = TwinObservation(value: { [weak self] in self?.readSpecs() ?? [] }, changed: { [weak self] _ in self?.takeSpecs() })
    }
    guard next != specs else { return }
    // The same buttons (only words or keys changed, as the fit's amount): updated in place, so a hover or a tooltip on
    // the column stays; the tooltips read `specs` when they show.
    let same = next.map(\.id) == specs.map(\.id)
    specs = next
    if same {
      for (button, spec) in zip(buttons, next) {
        button.setAccessibilityLabel(spec.label)
        button.setAccessibilityHelp(spec.hint)
      }
      return
    }
    buttons.forEach { $0.removeFromSuperview() }
    buttons = next.map { spec in
      let button = Button(app: app, symbol: spec.symbol, action: { [weak self] in self?.perform(spec.id) })
      button.setAccessibilityLabel(spec.label)
      button.setAccessibilityIdentifier(spec.id)
      if let hint = spec.hint { button.setAccessibilityHelp(hint) }
      E2EViewFramesTwin.tag(button, spec.id)
      addSubview(button)
      return button
    }
    toolTips = zip(buttons, next).map { button, spec in
      let id = spec.id
      return TwinToolTip(on: button, app: app, side: .leading, layer: .modal) { [weak self] in
        (self?.specs.first { $0.id == id }).map { [DewToolTip($0.label, shortcut: $0.keys)] } ?? []
      }
    }
    needsLayout = true
    place()
  }

  private func perform(_ id: String) {
    switch id {
    case "peek.close": close?()
    case "peek.keep": keep?()
    case "peek.sendToSide": sendToSide?()
    case "peek.widthFit": widthFit?()
    default: popOut?()
    }
  }

  /// The column, 8 pt in (the springs' overflow), one button per spec.
  func place() {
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
    // At the app's length (`Motion`), as today's `PeekButtonColumnView`: the delay × factor, the spring built at the
    // shorter response (same damping fraction, same bounce).
    let begin = layer.convertTime(CACurrentMediaTime(), from: nil) + Motion.duration(0.08)
    let response = Motion.response(0.36)
    for (keyPath, from, to) in [("opacity", 0.0, 1.0), ("transform.translation.x", -12.0, 0)] {
      let spring = CASpringAnimation(keyPath: keyPath)
      spring.mass = 1
      spring.stiffness = pow(2 * .pi / response, 2)
      spring.damping = 4 * .pi * 0.86 / response
      spring.fromValue = from
      spring.toValue = to
      spring.duration = spring.settlingDuration  // motion: the spring is built at the app's response
      spring.beginTime = begin  // motion: Motion.duration(0.08)
      spring.fillMode = .backwards
      layer.add(spring, forKey: "dew.peek.buttons.\(keyPath)")
    }
  }

  final class Button: NSView {
    /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private let app: AppState
    private let symbol: String
    private let action: () -> Void
    private let fill = TwinStillLayer()
    private let tint = TwinStillLayer()
    private let hover = TwinStillLayer()
    private let emboss = TwinEmboss()
    private let glyph = TwinStillLayer()
    /// Held: pressed into the glass (`PressedInGlass`), over the glyph as today's overlay.
    private let pressedIn = TwinPressedInGlass()
    private var hovering = false
    private var pressed = false
    private var tracking: NSTrackingArea?
    /// Its fill (the frame colour) and tint (the selected row's), as last read (layout reads these).
    private var fillColor: NSColor = .staticBackground
    private var tintColor: NSColor = .clear
    private var colorObservation: TwinObservation?

    init(app: AppState, symbol: String, action: @escaping () -> Void) {
      self.app = app
      self.symbol = symbol
      self.action = action
      super.init(frame: .zero)
      takeColors()
      colorObservation = TwinObservation(value: { [weak app] () -> TwinReads in
        var r = TwinReads()
        r.add(app?.palette.background)
        r.add(app?.palette.neutralSelection?.page)
        r.add(app?.palette.accent)
        return r
      }, changed: { [weak self] _ in self?.takeColors() })
      wantsLayer = true
      for l in [fill, tint, hover] as [CALayer] { l.actions = ["backgroundColor": NSNull(), "cornerRadius": NSNull(), "bounds": NSNull(), "position": NSNull()] }
      layer?.addSublayer(emboss.shadow)
      layer?.addSublayer(fill)
      layer?.addSublayer(tint)
      layer?.addSublayer(emboss.light)
      layer?.addSublayer(hover)
      glyph.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(glyph)
      layerUsesCoreImageFilters = true
      pressedIn.isHidden = true
      layer?.addSublayer(pressedIn)
      setAccessibilityRole(.button)
      setAccessibilityElement(true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Another display's scale: the pressed-in glass's picture and the glyph drawn again for its pixels; layout's `pressedIn.update` redraws only when the scale changed.
    override func viewDidChangeBackingProperties() {
      super.viewDidChangeBackingProperties()
      needsLayout = true
    }

    /// Out of the accessibility tree while not drawn (hidden, or faded to nothing), as today's buttons leave it.
    override func isAccessibilityElement() -> Bool { super.isAccessibilityElement() && TwinAccessibility.isDrawn(self) }

    /// VoiceOver's press does the click's action, as today's Buttons.
    override func accessibilityPerformPress() -> Bool {
      action()
      return true
    }

    private func takeColors() {
      fillColor = app.palette.background
      tintColor = app.palette.neutralSelection?.page ?? app.palette.accent.opacity(0.25)
      needsLayout = true
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      let radius = Metrics.tabRowCornerRadius
      for l in [fill, tint, hover] { TwinShapes.fill(l, bounds, radius: radius) }
      fill.backgroundColor = fillColor.cgColor(in: appearance)
      tint.backgroundColor = tintColor.cgColor(in: appearance)
      // The emboss stays laid out pressed too: the face fades it (`face`) instead of hiding it.
      emboss.update(rect: bounds, cornerRadius: radius, dark: ColorMath.isDark(appearance), isOn: true)
      face(animation: nil)
      if let image = TwinSymbols.image(symbol, pointSize: 14, weight: .semibold, color: .labelColor, appearance: appearance,
                                       scale: window?.backingScaleFactor ?? 2) {
        image.apply(to: glyph)
        glyph.bounds = CGRect(origin: .zero, size: image.size)
        // Centred with its top-left on a whole pixel, as SwiftUI places an image in its frame (centred exactly,
        // the glyph fell between pixels and came out soft, half a pixel off today's).
        let frame = TwinPixel.centred(image.size, on: CGPoint(x: bounds.midX, y: bounds.midY), scale: window?.backingScaleFactor ?? 2)
        glyph.position = CGPoint(x: frame.midX, y: frame.midY)
      }
    }

    /// The face for the press and the hover: the hover fill (only unpressed), the emboss (unpressed) and the pressed-in
    /// glass (pressed), each by its opacity or colour on `animation`. Layout passes nil: a value it sets again leaves a
    /// fade under way alone, and a changed one (a theme switch, a hover) changes at once. The pressed-in glass is drawn
    /// when first pressed and stays in its layer after, at opacity 0 while unpressed.
    private func face(animation: Animation?) {
      let appearance = effectiveAppearance
      if pressed {
        pressedIn.isHidden = false
        pressedIn.update(rect: bounds, cornerRadius: Metrics.tabRowCornerRadius, dark: ColorMath.isDark(appearance))
      }
      TwinLayerMotion.set(pressedIn, "opacity", to: pressed ? 1 : 0, animation: animation)
      for l in [emboss.shadow, emboss.light] { TwinLayerMotion.set(l, "opacity", to: pressed ? 0 : 1, animation: animation) }
      TwinLayerMotion.replace(hover, "backgroundColor", to: NSColor.labelColor.opacity(hovering && !pressed ? 0.06 : 0).cgColor(in: appearance),
                              animation: animation)
    }

    private func setPressed(_ on: Bool) {
      let changed = on != pressed
      pressed = on
      let motion = AnimationPolicy.app(.interactiveSpring())
      let scale: CGFloat = on ? 0.95 : 1
      let transform = PeekSpring.transform(scale: CGSize(width: scale, height: scale), of: layer!, size: bounds.size)
      TwinLayerMotion.replace(layer!, "transform", to: NSValue(caTransform3D: transform), animation: motion)
      // The face swaps on the press's own spring, as today's (`animationWrapper(.interactiveSpring(), value: isPressed)`
      // around the overlay's `if pressed … else if hovering` and the emboss): the hover fill and the emboss fade out as
      // the pressed-in glass fades in, and back, each on the spring itself (`face`), as the scale does. Only a change of
      // the press: a theme switch or a hover changes at once (layout's `face(animation: nil)`).
      if changed { face(animation: motion) }
      needsLayout = true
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
    override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
    // Pointer action: none — the hover look
    override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
    // Pointer action: none — a button
    override func mouseDown(with event: NSEvent) { setPressed(true) }
    // Pointer action: none — a button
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

/// A pop-up's card (ShellChrome.swift's `PresentedModalView` and `PopupModalContainer`, PromptModalViews.swift's
/// `PopupActionBar`, in AppKit): the page in a card rounded like the page cards, with the panel outline and the high
/// elevation, its size the one an extension's window asked for within the window (else 548 × 548), shown in place at
/// once, and above it at its right the action bar (done · pop out · send to split screen, each a top bar button 35 pt
/// wide, a faint divider between, on the panel glass, an 8 pt squircle: main c3964acb8), sliding up 40 pt and in over
/// 0.5 s. A pop-up waiting under another shows its top edge 24 pt above the front one, dimmed 22 %, with no bar.
@MainActor
final class TwinPopupStack: NSView {
  private let app: AppState
  private let presenter: ModalPresenter
  private var cards: [BrowserID: Card] = [:]
  private let bar: ActionBar
  static let margin: CGFloat = 16
  static let minimum = CGSize(width: 200, height: 120)
  static let behindOffset: CGFloat = 24
  /// Over a mini-window's page (`PresentedModalView(popupSize:popupLimit:)` there): the page card is the area, the
  /// standard card fits it with its action bar (548 at most, 16 pt in), and it's centred on it (no top bar).
  var inMiniWindow = false
  /// Over a pane's page (a page's own pop-up, `TwinPageCardsRoot`): the page is the area, no wider than the pane allows
  /// (`PageCards.paneCardWidth`, so in the narrowest side pane the card fits it, its action bar over its right edge), the
  /// standard card made smaller to fit, centred on the page.
  var inPane = false

  /// What `show` lays out, as the observation last read it (`show` runs from the layer's layout): the
  /// front pop-up and its page, the one waiting under it, each one's asked-for size and whether the presenter still
  /// holds it, and the cards' corner radius.
  private struct Shown {
    var frontID: BrowserID?
    var sourceTabID: UUID?
    var waiting: (any BrowserHandle)?
    var sizes: [BrowserID: CGSize] = [:]
    var held: Set<BrowserID> = []
    var radius: CGFloat = 0
  }
  private var shown = Shown()
  private var observation: TwinObservation?

  init(app: AppState, presenter: ModalPresenter) {
    self.app = app
    self.presenter = presenter
    bar = ActionBar(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(bar)
    // Value-compared: the stack's pop-ups (each one's page, whether it's a Peek, its asked-for size), and the window's
    // corner radius. An extension's window asking for another size moves its card (`popupContentSize` is observable).
    observation = TwinObservation(value: { [weak self] () -> TwinReads in
      var r = TwinReads()
      guard let self else { return r }
      for modal in self.presenter.stack {
        guard case .popup(let handle, let source) = modal else { r.add(modal.id); continue }
        r.same(handle)
        r.add(source)
        r.add(self.app.runtime.isPeek(handle))
        r.add(self.app.runtime.popupContentSize(of: handle))
      }
      r.add(self.app.layout.windowCornerRadius)
      return r
    }, changed: { [weak self] _ in self?.takeShown() })
    takeShown()
  }

  private func takeShown() {
    var next = Shown()
    next.radius = ShellGeometry.cardCornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
    if case .popup(let front, let sourceTabID)? = presenter.current {
      next.frontID = front.id
      next.sourceTabID = sourceTabID
      next.waiting = presenter.stack.dropLast().reversed().lazy.compactMap { modal -> (any BrowserHandle)? in
        guard case .popup(let handle, let source) = modal, source == sourceTabID, !self.app.runtime.isPeek(handle) else { return nil }
        return handle
      }.first
      for handle in [next.waiting, front].compactMap({ $0 }) {
        if let size = app.runtime.popupContentSize(of: handle) { next.sizes[handle.id] = size }
        if presenter.holds(handle) { next.held.insert(handle.id) }
      }
    }
    shown = next
    superview?.needsLayout = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  /// `popupLimit(in:)` and `popupCardSize(requested:standard:limit:)`.
  private func cardSize(for handle: any BrowserHandle, in window: CGSize) -> CGSize {
    let area = inMiniWindow || inPane ? window : CGSize(width: window.width, height: window.height - Metrics.topBarHeight)
    let limit = CGSize(width: inPane ? PageCards.paneCardWidth(in: area.width) : max(Self.minimum.width, area.width - 2 * Self.margin),
                       height: max(Self.minimum.height, area.height - 2 * Self.margin - ActionBar.height - 8))
    let standard = inMiniWindow
      ? CGSize(width: min(Metrics.popupModalSize.width, window.width - 32), height: min(Metrics.popupModalSize.height, window.height - 32 - 38))
      : inPane ? CGSize(width: min(Metrics.popupModalSize.width, limit.width), height: min(Metrics.popupModalSize.height, limit.height))
      : Metrics.popupModalSize
    guard let requested = shown.sizes[handle.id], requested.width > 0, requested.height > 0 else { return standard }
    return CGSize(width: min(max(requested.width, Self.minimum.width), limit.width).rounded(),
                  height: min(max(requested.height, Self.minimum.height), limit.height).rounded())
  }

  /// Lays the front pop-up (and the one waiting under it) out in `bounds`, centred, 15 pt lower (half the top bar).
  func show(front: any BrowserHandle, sourceTabID: UUID) {
    // The one waiting under it, as last read for this front pop-up.
    let current = shown.frontID == front.id && shown.sourceTabID == sourceTabID
    let waiting = current ? shown.waiting : nil
    let handles: [(any BrowserHandle, Bool)] = (waiting.map { [($0, true)] } ?? []) + [(front, false)]
    let ids = Set(handles.map(\.0.id))
    for (id, card) in cards where !ids.contains(id) { card.removeFromSuperview(); cards[id] = nil }
    let radius = shown.radius
    let frontSize = cardSize(for: front, in: bounds.size)
    // `ZStack(alignment: .top)`: as tall as the tallest card's container (the behind card's offset doesn't count).
    let tallest = handles.map { cardSize(for: $0.0, in: bounds.size).height }.max() ?? frontSize.height
    let blockHeight = ActionBar.height + 8 + tallest
    let top = (bounds.height - blockHeight) / 2 + (inMiniWindow || inPane ? 0 : Metrics.topBarHeight / 2)
    for (handle, behind) in handles {
      let card = cards[handle.id] ?? {
        let card = Card(app: app, presenter: presenter, handle: handle)
        addSubview(card, positioned: .below, relativeTo: bar)
        cards[handle.id] = card
        return card
      }()
      let size = cardSize(for: handle, in: bounds.size)
      // Centred, each on its own width (`ZStack(alignment: .top)` centres them across).
      let x = ((bounds.width - size.width) / 2).rounded()
      let frame = CGRect(x: x, y: (top + ActionBar.height + 8 - (behind ? Self.behindOffset : 0)).rounded(), width: size.width, height: size.height)
      // `.animationWrapper(.easeInOut(duration: 0.2), value: isBehind)`: a card moves on that curve only as it goes behind
      // another or comes back to the front. A new card shows where it ends, at once (it grew there from the window's top
      // left, its frame animated from zero), and a window resize moves it with the window. A change that comes while it's
      // still moving (an extension's window taking the size it asked for as the sign-in pop-up slides behind it) joins
      // the move on the same curve rather than stopping it: today's offset slides on while the size changes.
      let curve = AnimationPolicy.app(.easeInOut(duration: 0.2))
      let flipped = card.shownBehind.map { $0 != behind } == true
      let motion = flipped || card.isMoving ? curve : nil
      TwinLayerMotion.set(card, frame: frame, animation: motion)
      card.show(behind: behind, cornerRadius: radius, held: shown.held.contains(handle.id), motion: flipped ? curve : nil)
    }
    if let frontCard = cards[front.id] { addSubview(frontCard, positioned: .below, relativeTo: bar) }
    let barSize = bar.fittingSize
    let cardX = ((bounds.width - frontSize.width) / 2).rounded()
    bar.frame = CGRect(x: cardX + frontSize.width - barSize.width, y: top.rounded(), width: barSize.width, height: barSize.height)
    bar.show(
      done: { [weak self] in
        guard let self else { return }
        self.app.runtime.closePopup(front)
        self.presenter.dismissPopup(browserID: front.id)
      },
      popOut: { [weak self] in
        guard let self else { return }
        let source = self.app.library.tab(withID: sourceTabID)
        self.presenter.dismissPopup(browserID: front.id)
        if let tab = self.app.runtime.adoptPopup(front, inSide: false, asChildOf: source) { self.app.effects.openMiniWindows(for: [tab]) }
      },
      sendToSide: { [weak self] in
        guard let self else { return }
        self.presenter.dismissPopup(browserID: front.id)
        self.app.runtime.adoptPopup(front, inSide: true, asChildOf: nil)
      },
      entrance: front.id)
  }

  final class Card: NSView {
    private let app: AppState
    private let presenter: ModalPresenter
    private let handle: any BrowserHandle
    private let page = BrowserContainerView()
    private let ground = TwinStillLayer()
    private let outline = TwinStillShapeLayer()
    private let dim = TwinStillLayer()
    /// The frame colour as last read (`show`, run from the layer's layout, reads this copy).
    private var groundColor: NSColor
    private var paletteObservation: TwinObservation?
    /// Saved logins and addresses under the pop-up's focused field (`PopupModalContainer`'s overlay): its page is a page
    /// of its own there (`PasswordsSystem+Popups`). Not on a card waiting behind another.
    private var suggestions: TwinPageSuggestions?
    /// A certificate error: the warning over the pop-up's page, as over a page in a pane.
    private var certificateWarning: TwinPopupCertificateWarning?

    init(app: AppState, presenter: ModalPresenter, handle: any BrowserHandle) {
      self.app = app
      self.presenter = presenter
      self.handle = handle
      groundColor = app.palette.background
      super.init(frame: .zero)
      paletteObservation = TwinObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
        guard let self else { return }
        self.groundColor = self.app.palette.background
        self.ground.backgroundColor = self.groundColor.cgColor(in: self.effectiveAppearance)
      })
      wantsLayer = true
      ground.shadowColor = NSColor.black.cgColor
      ground.shadowOpacity = 0.3
      ground.shadowRadius = 10
      layer?.addSublayer(ground)
      ground.shadowOffset = TwinShadow.offset(down: 7, for: ground)
      addSubview(page)
      outline.fillColor = nil
      outline.lineWidth = 1
      outline.zPosition = 5
      layer?.addSublayer(outline)
      dim.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
      dim.zPosition = 6
      layer?.addSublayer(dim)
      // Its page id comes as it's shown (`AppEffects.presentPopup`), before its card.
      if let id = app.passwords?.popupPageID(of: handle) {
        let overlay = TwinPageSuggestions(app: app, tabID: id)
        addSubview(overlay, positioned: .above, relativeTo: page)
        suggestions = overlay
      }
      certificateWarning = TwinPopupCertificateWarning(app: app, handle: handle, host: self, page: page)
      setAccessibilityIdentifier("popup.card")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// Whether it was last shown behind another pop-up; nil: not shown yet.
    private(set) var shownBehind: Bool?

    /// Its frame is still moving on a curve (`TwinLayerMotion`'s additive `twin.position.…` / `twin.bounds.size.…`
    /// animations, gone once they end), on the layer's own clock.
    var isMoving: Bool {
      layer?.animationKeys()?.contains { $0.hasPrefix("twin.position.") || $0.hasPrefix("twin.bounds.size.") } == true
    }

    /// `held`: the presenter still holds its page (read outside layout by the stack). `motion`: the curve its dim moves
    /// on (going behind or coming to the front), else at once.
    func show(behind: Bool, cornerRadius: CGFloat, held: Bool, motion: Animation?) {
      shownBehind = behind
      let appearance = effectiveAppearance
      page.frame = bounds
      page.layer?.cornerRadius = cornerRadius
      page.layer?.cornerCurve = WindowCorners.layerCurve
      page.layer?.masksToBounds = true
      if held {
        handle.setVisible(true)
        page.show(handle.view, frame: CGRect(origin: .zero, size: bounds.size))
      }
      certificateWarning?.place(bounds, cornerRadius: cornerRadius)
      ground.frame = bounds
      ground.cornerRadius = cornerRadius
      ground.backgroundColor = groundColor.cgColor(in: appearance)
      ground.shadowPath = TwinShapes.continuous(bounds, radius: cornerRadius)
      outline.frame = bounds
      outline.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: cornerRadius - 0.5)
      outline.strokeColor = NSColor.labelColor.opacity(0.05).cgColor(in: appearance)
      dim.frame = bounds
      dim.cornerRadius = cornerRadius
      TwinLayerMotion.set(dim, "opacity", to: behind ? 1 : 0, animation: motion)
      // Back to the front, it's the pop-up's card again (`popup.waiting` stayed on it).
      setAccessibilityIdentifier(behind ? "popup.waiting" : "popup.card")
      E2EViewFramesTwin.tag(self, behind ? "popup.waiting.card" : "popup.card")
      suggestions?.frame = bounds
      suggestions?.isHidden = behind
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      // The card behind takes its clicks itself (nothing reaches its page).
      dim.opacity > 0.5 ? (frame.contains(point) ? self : nil) : super.hitTest(point)
    }

    // Pointer action: none — the card takes its clicks
    override func mouseDown(with event: NSEvent) {}
  }

  /// `PopupActionBar`.
  final class ActionBar: NSView {
    static let height: CGFloat = 30
    /// 8 pt continuous, like Lazy Search's highlighted rows and its 28 pt mode chips: off the 14 pt one-line-bar rule,
    /// which on a 30 pt bar reads as a capsule (`PopupActionBar.cornerRadius`, main c3964acb8). Its own literal, not
    /// `ShellGeometry.minimumCornerRadius`: the cards' floor may move without this bar.
    static let cornerRadius: CGFloat = 8
    private let glass: TwinPanelGlass
    private let done = TwinTopBarButton(symbol: "checkmark", identifier: "popup.done")
    private let popOut = TwinTopBarButton(symbol: "pip.exit", identifier: "popup.popOut")
    private let side = TwinTopBarButton(symbol: "rectangle.righthalf.inset.fill.arrow.right", identifier: "popup.sendToSide")
    private let dividers = [TwinStillLayer(), TwinStillLayer()]
    private var toolTips: [TwinToolTip] = []
    private var entrance: BrowserID?

    init(app: AppState) {
      glass = TwinPanelGlass(app: app)
      super.init(frame: .zero)
      wantsLayer = true
      // The panel glass's corners are continuous (a squircle).
      glass.cornerRadius = Self.cornerRadius
      addSubview(glass)
      for button in [done, popOut, side] { addSubview(button) }
      for d in dividers { layer?.addSublayer(d); d.zPosition = 10 }
      toolTips = [
        TwinToolTip(on: done, app: app, text: { "Mark pop-up as done" }, side: .above),
        TwinToolTip(on: popOut, app: app, text: { "Pop out to mini-window" }, side: .above),
        TwinToolTip(on: side, app: app, text: { "Open as side page" }, side: .above),
      ]
      for tip in toolTips { tip.layer = .modal }
      E2EViewFramesTwin.tag(self, "popup.actionBar")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// Each button is `TopBarButtonStyle`'s around a 25 × 30 pt label: 5 pt more on each side, at most 35 pt wide and
    /// 28 pt tall (`Metrics.topBarButton…`), centred in the 30 pt bar; a 1 pt divider between two (it was 25 pt a button:
    /// the glyphs crowded the dividers, the bar 30 pt narrower than today's).
    static let buttonWidth = Metrics.topBarButtonMaxWidth
    override var fittingSize: NSSize { NSSize(width: 3 * Self.buttonWidth + 2, height: Self.height) }

    /// `Divider().padding(.vertical, 5).opacity(0.5)`: the separator colour at half its own alpha, in the bar's appearance
    /// (`withAlphaComponent(0.5)` set it to 50 %, several times the separator's own: strong lines where today's are faint).
    private func paintDividers() {
      let color = NSColor.separatorColor.opacity(0.5).cgColor(in: effectiveAppearance)
      for d in dividers { d.backgroundColor = color }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      paintDividers()
    }

    func show(done: @escaping () -> Void, popOut: @escaping () -> Void, sendToSide: @escaping () -> Void, entrance: BrowserID) {
      self.done.action = done
      self.popOut.action = popOut
      side.action = sendToSide
      glass.frame = bounds
      var x: CGFloat = 0
      let buttonHeight = Metrics.topBarButtonHeight
      for (index, button) in [self.done, self.popOut, side].enumerated() {
        button.frame = CGRect(x: x, y: ((Self.height - buttonHeight) / 2).rounded(), width: Self.buttonWidth, height: buttonHeight)
        x += Self.buttonWidth
        if index < 2 {
          dividers[index].frame = CGRect(x: x, y: 5, width: 1, height: Self.height - 10)
          x += 1
        }
      }
      paintDividers()
      // `onAppear`: up 40 pt and in, 0.5 s ease in and out, once per pop-up.
      guard entrance != self.entrance, let layer else { return }
      self.entrance = entrance
      guard AnimationPolicy.app.enabled else { return }
      let ease = CAMediaTimingFunction(controlPoints: 0.42, 0, 0.58, 1)
      for (keyPath, from) in [("opacity", 0.0), ("transform.translation.y", 40.0)] {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = keyPath == "opacity" ? 1.0 : 0.0
        animation.duration = Motion.duration(0.5)  // today's through the policy: at the app's length
        animation.timingFunction = ease
        layer.add(animation, forKey: "dew.popup.bar.\(keyPath)")
      }
    }
  }
}
