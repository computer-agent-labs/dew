import AppKit
import DewCore

/// Where a dragged main page opens the split screen (Shell/ShellChrome.swift's `SplitScreenDropTargets` in its
/// `FadingDropTargetView`, in AppKit): over the side card's place in hover mode, the panel's glass (the window's
/// material before macOS 26), accentAlt at 10 % over it (30 % while the page is over it) and the split screen's arrow at
/// 30 pt medium (fig while targeted, secondary at 40 % otherwise), easing over 0.1 s. Each showing is a new content view
/// (`PassiveHostingView`, today's hosting view's name: the E2E finds it by it) that fades in over 0.2 s when it comes and
/// out over 0.2 s when hover mode ends, then leaves the window (`FadingDropTargetView.fade`). It takes no clicks (the drag
/// engine hit-tests its frame, `dropFrames.splitScreen`).
///
/// With the split screen open it is also a pane's card as a drop target (`PaneDropTarget`, main 0a224a558): over the main
/// card while a side page is dragged (by its title in the top bar or its row) it sends it to Main, with the arrow to the
/// left and the main accent; over the side card a main page goes to the split screen. Those two watch the drag
/// themselves (`DragController.otherPaneTakes`), at the card the root last gave them (`place`), so a drag's start and
/// end lay out only them, as today's own view.
@MainActor
final class TwinSplitDropTarget: NSView {
  /// Which drop it is, and the drag engine's frame it registers.
  enum Slot {
    /// Hover mode's drop area over a closed split screen (`dropFrames.splitScreen`).
    case splitScreen
    /// The main card, a side page dragged (`dropFrames.mainCard`, `.splitScreen(toSide: false)`).
    case mainCard
    /// The side card, a main page dragged (`dropFrames.sideCard`, `.splitScreen(toSide: true)`).
    case sideCard

    var toSide: Bool { self != .mainCard }
  }

  private let app: AppState
  let slot: Slot
  /// A pane's target: the other pane's page is dragged and its card takes it (read under `wantObservation`).
  private var wantObservation: TwinObservation?
  private var paneWanted = false
  /// The card the root last placed a pane's target at (nil: no card there).
  private var paneCard: (rect: CGRect, radius: CGFloat)?
  /// What shows now; nil while hidden (one fading out is no longer it).
  private var content: PassiveHostingView?
  /// Shown since the last `show(nil)`: the content comes just after the root's layout pass that asks for it.
  private var wanted = false
  private var observation: TwinObservation?
  /// The page is over it, and the tint's colour: read outside layout (port rule 1).
  private var shown = Shown(hovered: false, accentAlt: .clear)

  struct Shown: Equatable {
    var hovered: Bool
    var accentAlt: NSColor
  }

  init(app: AppState, slot: Slot = .splitScreen) {
    self.app = app
    self.slot = slot
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.readShown()
      self.content?.needsLayout = true
    })
    shown = readShown()
    if slot != .splitScreen {
      wantObservation = TwinObservation(value: { [weak self] in self?.readWanted() ?? false }, changed: { [weak self] _ in
        guard let self else { return }
        self.paneWanted = self.readWanted()
        self.showPane()
      })
      paneWanted = readWanted()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func readShown() -> Shown {
    Shown(hovered: app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: slot.toSide), accentAlt: app.palette.accentAlt)
  }

  /// `PaneDropTarget`'s `if`: a page of the other pane dragged (no applet), and that pane's card takes it.
  private func readWanted() -> Bool {
    guard let tab = app.sidebar.tabDrag?.draggingTab, app.sidebar.appletDrag == nil, tab.displayInSideView != slot.toSide else { return false }
    return DragController.otherPaneTakes(tab, app: app)
  }

  /// A pane's target over `card` (nil: that card isn't there), from the root's layout pass; shown while it's wanted.
  func place(_ card: CGRect?, cornerRadius: CGFloat) {
    paneCard = card.map { ($0, cornerRadius) }
    showPane()
  }

  private func showPane() {
    if paneWanted, let paneCard { show(paneCard.rect, cornerRadius: paneCard.radius) } else { show(nil, cornerRadius: 0) }
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Shows it over `card` (or fades it out), registering its frame for the drag engine. In the root's layout pass.
  func show(_ card: CGRect?, cornerRadius: CGFloat) {
    if let card {
      frame = card
      content?.radius = cornerRadius
      if let window, let host = window.contentView {
        let r = convert(bounds, to: nil)
        let dropFrame = CGRect(x: r.minX, y: host.bounds.height - r.maxY, width: r.width, height: r.height)
        if !wanted || content == nil || dropFrame != registered { appear(dropFrame: dropFrame, cornerRadius: cornerRadius) }
      }
      wanted = true
    } else if wanted {
      wanted = false
      registered = nil
      registerDropFrame(nil)
      // Today's `dismantleNSView`: the content fades out and goes.
      if let old = content {
        content = nil
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { old.removeFromSuperview() } }
        FadingDropTargetView.fade(old.layer, from: 1, to: 0)
        CATransaction.commit()
      }
    }
  }

  /// The drop frame last registered.
  private var registered: CGRect?

  /// The drag engine's frame for the split's drop, and the content's arrival, just after the root's layout pass that
  /// calls `show` (a write there reads the drop frames too, and the root's layout would then follow every drop frame a
  /// drag registers); together, so the drop target is on screen once its frame is known, as today's `onAppear`.
  private func appear(dropFrame: CGRect, cornerRadius: CGFloat) {
    registered = dropFrame
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.wanted, self.registered == dropFrame else { return }
        self.registerDropFrame(dropFrame)
        guard self.content == nil else { return }
        let view = PassiveHostingView(app: self.app)
        view.radius = cornerRadius
        view.frame = self.bounds
        view.autoresizingMask = [.width, .height]
        view.toSide = self.slot.toSide
        view.shown = { [weak self] in self?.shown ?? Shown(hovered: false, accentAlt: .clear) }
        self.addSubview(view)
        self.content = view
        // Today's `viewDidMoveToWindow`: in, once.
        FadingDropTargetView.fade(view.layer, from: 0, to: 1)
      }
    }
  }

  private func registerDropFrame(_ frame: CGRect?) {
    let app = self.app, key: WritableKeyPath<SidebarDropFrames, CGRect?> = switch slot {
      case .splitScreen: \.splitScreen
      case .mainCard: \.mainCard
      case .sideCard: \.sideCard
    }
    if frame == nil {
      DispatchQueue.main.async { [weak app] in
        MainActor.assumeIsolated { if let app, app.sidebar.dropFrames[keyPath: key] != nil { app.sidebar.dropFrames[keyPath: key] = nil } }
      }
    } else if app.sidebar.dropFrames[keyPath: key] != frame {
      // Already just after the layout pass (`appear`).
      app.sidebar.dropFrames[keyPath: key] = frame
    }
  }

  override func layout() {
    super.layout()
    content?.frame = bounds
  }
}

/// The drop target's fades (`FadingDropTargetView`'s, today's name: its E2E reads `fadeCount` and `lastFade`): opacity
/// over 0.2 s at the app's length (`Motion.duration`, as today's), ease in and out, not gated (today's CABasicAnimation isn't: it fades with Allow Animations off).
@MainActor
enum FadingDropTargetView {
  private static let duration: CFTimeInterval = 0.2
  /// Fades started so far and the last one (tests check them load-independently).
  private(set) static var fadeCount = 0
  private(set) static var lastFade: (from: Float, to: Float, duration: CFTimeInterval)?

  static func fade(_ layer: CALayer?, from: Float, to: Float) {
    guard let layer else { return }
    fadeCount += 1
    let duration = Motion.duration(duration)  // today's FadingDropTargetView: at the app's length
    lastFade = (from, to, duration)
    let fade = CABasicAnimation(keyPath: "opacity")
    fade.fromValue = from
    fade.toValue = to
    fade.duration = duration  // motion: Motion.duration above
    fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.opacity = to
    layer.add(fade, forKey: "dew.fade")
  }
}

/// The drop target's content (today's `PassiveHostingView`, the hosting view of `SplitScreenDropTargets`; the E2E finds it
/// by its class name): the glass, the tint and the arrow, clipped to the card's corners. Never takes clicks or hover.
@MainActor
final class PassiveHostingView: NSView {
  private let glass: TwinPanelGlass
  private let tint = TwinStillLayer()
  private let arrow = TwinStillLayer()
  private var shownTarget: Bool?
  /// Its drop target's stored state (`TwinSplitDropTarget.Shown`).
  var shown: () -> TwinSplitDropTarget.Shown = { .init(hovered: false, accentAlt: .clear) }
  /// The arrow toward the split screen (and the side accent), or toward Main (the main accent): `SplitScreenDropTargets.toSide`.
  var toSide = true
  var radius: CGFloat = 0 {
    didSet {
      guard radius != oldValue else { return }
      layer?.cornerRadius = radius
      glass.cornerRadius = radius
    }
  }

  init(app: AppState) {
    glass = TwinPanelGlass(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = WindowCorners.layerCurve
    addSubview(glass)
    tint.actions = ["bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(tint)
    tint.zPosition = 10
    arrow.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
    layer?.addSublayer(arrow)
    arrow.zPosition = 10
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let shown = shown()
    let hovered = shown.hovered
    glass.frame = bounds
    tint.frame = bounds
    let ease = shownTarget == nil || shownTarget == hovered ? nil : AnimationPolicy.app(.easeInOut(duration: 0.1))
    shownTarget = hovered
    TwinLayerMotion.replace(tint, "backgroundColor", to: shown.accentAlt.opacity(hovered ? 0.3 : 0.1).cgColor(in: appearance), animation: ease)
    let ink: NSColor = hovered ? (toSide ? .accentSide : .accentMain) : NSColor.secondaryLabelColor.opacity(0.4)
    let symbol = toSide ? "rectangle.righthalf.inset.fill.arrow.right" : "rectangle.lefthalf.inset.fill.arrow.left"
    if let image = TwinSymbols.image(symbol, pointSize: 30, weight: .medium, color: ink,
                                     appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
      // `foregroundStyle` eases with the tint (`animationWrapper(.easeInOut(duration: 0.1), value: hovered)`): a crossfade.
      TwinLayerMotion.replace(arrow, "contents", to: image.image, animation: ease)
      arrow.contentsScale = image.scale
      arrow.bounds = CGRect(origin: .zero, size: image.size)
      arrow.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }
  }
}
