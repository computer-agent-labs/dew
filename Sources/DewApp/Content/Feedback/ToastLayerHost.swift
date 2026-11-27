import AppKit
import DewCore
import QuartzCore
import SwiftUI

/// The main window's toast stack in its own `NSHostingView`, drawn over the window's root view.
///
/// Inside the root hosting view every toast change (posted, dismissed, a download's progress, the hover fan-out) ran the
/// root's layout, hover hit-testing and display-list passes over the whole shell;
/// here that work stays proportional to the stack. The look and motion are the same: full window, the stack at the bottom
/// centre, fading with the window's key state on the root's curve (easeInOut 0.2 s), and sliding in/out on Core Animation
/// (`ToastHostingView`) so a toast's spring runs on the GPU with zero per-frame SwiftUI layouts or hit-area churn.
/// The view takes clicks and hover only on a card or the "Clear all" capsule (`ToastHitArea`); beside them they reach
/// what's under it, as before. `DEW_TOASTS_IN_ROOT=1` keeps the stack in the root (`AppState.toastsInRoot`).
///
/// The layer sits beside the root hosting view, in the window's frame view right above it, and is made by the window's
/// controller, outside any SwiftUI update. A hosting view made during the root's update (a representable's
/// `makeNSView`, whatever it was put in, even moved out to the frame view) still laid the root out on every toast change,
/// one root layout per progress write (the toast layer test on a test Mac, 16 Nov); made here, none (0 for 120).
@MainActor
enum ToastLayer {
  /// Puts a toast layer above `anchor` (or `content`, the window's root hosting view) in its frame view, on `content`'s frame.
  static func install(above content: NSView, relativeTo anchor: NSView? = nil, app: AppState) -> ToastHostingView? {
    guard !AppState.toastsInRoot, let frameView = content.superview else { return nil }
    let hitArea = ToastHitBox()
    let slide = ToastSlideDriver()
    slide.onUnmounted = { [weak app] in app?.toasts.resetHoverIfEmpty() }
    let host = ToastHostingView(rootView: ToastLayerRoot(app: app, hitArea: hitArea, slide: slide))
    host.onHoverChange = { [weak app] hovered in
      guard let app else { return }
      app.toasts.isHovered = hovered && !app.toasts.toasts.isEmpty
    }
    slide.onResumeFromExit = { [weak host] in
      host?.refreshHoverFromWindow()
    }
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.hitArea = hitArea
    host.isShown = { [weak app] in app?.isKeyWindow == true }
    host.frame = content.frame
    host.autoresizingMask = [.width, .height]
    host.identifier = .dewLayerOverContent   // the engine asks it what a page's mouse event is over
    slide.host = host
    frameView.addSubview(host, positioned: .above, relativeTo: anchor ?? content)
    return host
  }
}

/// Coordinates Core Animation slide-in/out on `ToastHostingView` while keeping dismissed toasts visually mounted until
/// their slide-out spring completes.
@MainActor
@Observable
final class ToastSlideDriver {
  var exitingToasts: [Toast] = []
  @ObservationIgnored weak var host: ToastHostingView?
  @ObservationIgnored var onUnmounted: (@MainActor () -> Void)?
  @ObservationIgnored var onResumeFromExit: (@MainActor () -> Void)?
  @ObservationIgnored private var lastNonEmpty: [Toast] = []
  @ObservationIgnored private var isShowing = false
  @ObservationIgnored private var generation = 0

  /// Keeps `lastNonEmpty` mounted for the single render between `live` emptying and `.onChange` starting the slide-out,
  /// avoiding a 1-frame teardown/recreation of `ToastStack`.
  func displayedToasts(for live: [Toast]) -> [Toast] {
    if !live.isEmpty { return live }
    if !exitingToasts.isEmpty { return exitingToasts }
    return (isShowing && AnimationPolicy.app.enabled) ? lastNonEmpty : []
  }

  func sync(live: [Toast]) {
    if !live.isEmpty {
      let wasShowing = isShowing
      let wasExiting = !exitingToasts.isEmpty
      lastNonEmpty = live
      isShowing = true
      generation += 1
      if wasExiting { exitingToasts = [] }
      host?.isExiting = false
      if wasExiting { onResumeFromExit?() }
      if !wasShowing {
        host?.requestSlideIn()
      }
      return
    }
    guard isShowing else { return }
    isShowing = false
    generation += 1
    let gen = generation
    guard AnimationPolicy.app.enabled, !lastNonEmpty.isEmpty, let host else {
      exitingToasts = []
      host?.isExiting = false
      host?.resetSlide()
      onUnmounted?()
      return
    }
    exitingToasts = lastNonEmpty
    host.isExiting = true
    let duration = host.animateSlideOut()
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(duration))
      guard let self, self.generation == gen else { return }
      self.exitingToasts = []
      self.host?.isExiting = false
      self.host?.resetSlide()
      self.onUnmounted?()
    }
  }
}

/// Equatable view-level snapshot of a `Toast` so in-place updates (progress, text, title, actions) refresh
/// `ToastSlideDriver.lastNonEmpty` before dismiss without re-triggering the slide-in animation.
private struct ToastSnapshotKey: Equatable {
  let id: String
  let title: String
  let text: String
  let struckText: String?
  let icon: String
  let iconColorRole: Toast.IconColorRole
  let progress: Double?
  let actionTitle: String?
  let secondaryTitle: String?
  let keys: [String]
  let keysLabel: String?

  init(_ toast: Toast) {
    id = toast.id
    title = toast.title
    text = toast.text
    struckText = toast.struckText
    icon = toast.icon
    iconColorRole = toast.iconColorRole
    progress = toast.progress
    actionTitle = toast.action?.title
    secondaryTitle = toast.secondaryAction?.title
    keys = toast.keys
    keysLabel = toast.keysLabel
  }
}

/// The toast layer's root view: what the root drew for the stack, with the environment the root gives it (the app, its
/// palette and library, the colour scheme the root prefers, the animation policy).
struct ToastLayerRoot: View {
  let app: AppState
  let hitArea: ToastHitBox
  let slide: ToastSlideDriver

  var body: some View {
    let live = app.toasts.visibleToasts
    let displayed = slide.displayedToasts(for: live)
    let isExiting = live.isEmpty && !displayed.isEmpty
    ToastStackView(keepsClearOfComposers: true, displayedToasts: displayed, slidesInCoreAnimation: true)
      .environment(\.e2eFramesHidden, isExiting)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
      .opacity(app.isKeyWindow ? 1 : 0)
      // The root animates its key-window dimming on this curve; its transaction doesn't reach another hosting view.
      .animationWrapper(.easeInOut(duration: 0.2), value: app.isKeyWindow)
      .coordinateSpace(.named(ToastHitArea.coordinateSpace))
      .onPreferenceChange(ToastHitArea.Key.self) { [hitArea, slide] rects in
        MainActor.assumeIsolated {
          hitArea.rects = rects
          slide.host?.hitAreaUpdated(rects)
        }
      }
      .onChange(of: live.map(ToastSnapshotKey.init), initial: true) { _, _ in
        slide.sync(live: app.toasts.visibleToasts)
      }
      .environment(\.colorScheme, app.showsWelcomeCard ? app.palette.signInColorScheme : app.palette.resolvedColorScheme)
      .sidebarAnimationPolicy(app)
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .maxGlassHostState(app.maxGlassHost)   // the window's wallpaper state, which the root's environment gives its glass
      .ignoresSafeArea()
  }
}

/// The toast layer's hit area: the frames `ToastHitArea.Key` reports (top-left origin, the layer's coordinate space).
/// Written from the layer's SwiftUI graph, read by its hosting view's hit test; not observed, so it draws nothing.
@MainActor
final class ToastHitBox {
  var rects: [CGRect] = []
}

/// Takes clicks and hover only inside the stack's cards and "Clear all" capsule (`hitArea`, in its own coordinates,
/// top-left origin); elsewhere it's transparent, so the page, the sidebar and the shell's controls under it get them.
final class ToastHostingView: NSHostingView<ToastLayerRoot> {
  var hitArea = ToastHitBox()
  /// True while the last dismissed toast slides off-screen: clicks pass through immediately to the page underneath.
  var isExiting = false
  /// The stack is drawn (the window is key): hidden at opacity 0 in a window behind, it takes no click there, as in the
  /// root, where SwiftUI hit-tests no fully transparent view.
  var isShown: () -> Bool = { true }
  /// Driven directly from `hitArea.rects` so toast hover stays exact across Core Animation slides and never desyncs with
  /// SwiftUI's wider padded `.onHover` region.
  var onHoverChange: (@MainActor (Bool) -> Void)?
  /// Layout passes of the toast layer (perf harness: what the root's `SidebarCellCounters.rootLayouts` no longer counts).
  static var layouts = 0
  private var hoverTrackingArea: NSTrackingArea?
  private var pendingSlideIn = false
  private var slideRequestGeneration = 0
  private static let slideKey = "dew.toast.slide"
  /// Designed response matching `TwinToasts` (0.5 s, dampingFraction 0.55), scaled by `Motion.response`.
  private static let slideResponse: Double = 0.5
  private static let slideDampingFraction: Double = 0.55

  override func layout() {
    super.layout()
    Self.layouts += 1
    if pendingSlideIn, !hitArea.rects.isEmpty {
      performSlideIn(rects: hitArea.rects)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isExiting else { return nil }
    let rects = hitArea.rects
    guard !rects.isEmpty, isShown() else { return nil }
    var local = convert(point, from: superview)
    if !isFlipped { local.y = bounds.height - local.y }
    guard rects.contains(where: { $0.contains(local) }) else { return nil }
    return super.hitTest(point)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let area = hoverTrackingArea { removeTrackingArea(area) }
    // Pointer action: toast-hover
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(area)
    hoverTrackingArea = area
  }

  // Pointer action: toast-hover
  override func mouseEntered(with event: NSEvent) {
    super.mouseEntered(with: event)
    handleWindowMouseMoved(event)
  }

  // Pointer action: toast-hover
  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    handleWindowMouseMoved(event)
  }

  // Pointer action: toast-hover
  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    if event.trackingArea === hoverTrackingArea {
      onHoverChange?(false)
    }
  }

  func handleWindowMouseMoved(_ event: NSEvent) {
    guard !hitArea.rects.isEmpty else { return }
    onHoverChange?(isPointInHoverArea(event.locationInWindow))
  }

  func refreshHoverFromWindow() {
    guard let window else { onHoverChange?(false); return }
    onHoverChange?(isPointInHoverArea(window.mouseLocationOutsideOfEventStream))
  }

  private func isPointInHoverArea(_ windowPoint: NSPoint) -> Bool {
    guard !isExiting, isShown(), !hitArea.rects.isEmpty else { return false }
    var local = convert(windowPoint, from: nil)
    if !isFlipped { local.y = bounds.height - local.y }
    let union = hitArea.rects.reduce(CGRect.null) { $0.union($1) }
    return union.contains(local)
  }

  func requestSlideIn() {
    wantsLayer = true
    guard AnimationPolicy.app.enabled else {
      pendingSlideIn = false
      resetSlide()
      return
    }
    if !hitArea.rects.isEmpty {
      performSlideIn(rects: hitArea.rects)
    } else {
      pendingSlideIn = true
      slideRequestGeneration += 1
      let reqGen = slideRequestGeneration
      if let layer {
        let initial = offscreenTranslationY(for: [])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: Self.slideKey)
        layer.setValue(initial, forKeyPath: "transform.translation.y")
        CATransaction.commit()
      }
      // Safety net: if `ToastHitArea.Key` hasn't reported rects by the next runloop turn, start the slide with fallback travel.
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.pendingSlideIn, self.slideRequestGeneration == reqGen else { return }
          self.performSlideIn(rects: self.hitArea.rects)
        }
      }
    }
  }

  func hitAreaUpdated(_ rects: [CGRect]) {
    guard pendingSlideIn, !rects.isEmpty else { return }
    performSlideIn(rects: rects)
  }

  private func performSlideIn(rects: [CGRect]) {
    pendingSlideIn = false
    slideRequestGeneration += 1
    guard AnimationPolicy.app.enabled, let layer else {
      resetSlide()
      return
    }
    let offscreen = offscreenTranslationY(for: rects)
    let current = (layer.presentation() ?? layer).transform.m42
    // Continue from current on-screen offset if reversing a slide-out, otherwise start just below the window edge.
    let fromY = abs(current) > 1 ? current : offscreen
    let spring = Self.makeSpring(from: fromY, to: 0)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: Self.slideKey)
    layer.setValue(CGFloat(0), forKeyPath: "transform.translation.y")
    layer.add(spring, forKey: Self.slideKey)
    CATransaction.commit()
#if DEW_E2E
    ToastLayerSlideProbe.follow(self, from: fromY, to: 0, for: spring.duration + 0.2)
#endif
  }

  func animateSlideOut() -> TimeInterval {
    pendingSlideIn = false
    slideRequestGeneration += 1
#if DEW_E2E
    ToastLayerSlideProbe.stopIfRunning()
#endif
    wantsLayer = true
    guard AnimationPolicy.app.enabled, let layer else {
      resetSlide()
      return 0
    }
    let offscreen = offscreenTranslationY(for: hitArea.rects)
    let fromY = (layer.presentation() ?? layer).transform.m42
    let spring = Self.makeSpring(from: fromY, to: offscreen)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: Self.slideKey)
    layer.setValue(offscreen, forKeyPath: "transform.translation.y")
    layer.add(spring, forKey: Self.slideKey)
    CATransaction.commit()
    return spring.duration
  }

  func resetSlide() {
    pendingSlideIn = false
    slideRequestGeneration += 1
#if DEW_E2E
    ToastLayerSlideProbe.stopIfRunning()
#endif
    guard let layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: Self.slideKey)
    layer.setValue(CGFloat(0), forKeyPath: "transform.translation.y")
    CATransaction.commit()
  }

  /// Signed `transform.translation.y` that moves the toast stack just below the window's bottom edge.
  /// `layer.transform` acts in the superlayer's coordinate space (`NSThemeFrame` is Y-up, so `-travel` is below the window).
  private func offscreenTranslationY(for rects: [CGRect]) -> CGFloat {
    let minY = rects.map(\.minY).min()
    let travel: CGFloat
    if let minY, bounds.height > 0 {
      travel = max(90, bounds.height - minY + ToastStack<Toast, EmptyView>.clipMargin)
    } else {
      travel = 140
    }
    let flipped = layer?.superlayer?.isGeometryFlipped ?? superview?.isFlipped ?? false
    return flipped ? travel : -travel
  }

  /// The toasts' slide (`slideResponse`, `slideDampingFraction`) along `keyPath`: the needs-you cards' layer slides in on it
  /// from the trailing edge (`transform.translation.x`).
  static func makeSpring(from: CGFloat, to: CGFloat, keyPath: String = "transform.translation.y") -> CASpringAnimation {
    let response = Motion.response(slideResponse)
    let animation = CASpringAnimation(keyPath: keyPath)
    animation.mass = 1
    animation.stiffness = pow(2 * .pi / response, 2)
    animation.damping = 4 * .pi * slideDampingFraction / response
    animation.fromValue = from
    animation.toValue = to
    animation.duration = animation.settlingDuration  // motion: the spring is built at the app's response
    return animation
  }

  /// The toast layer in `view`'s tree (the window's frame view), if it has one (tests).
  static func find(in view: NSView) -> ToastHostingView? {
    if let host = view as? ToastHostingView { return host }
    for subview in view.subviews {
      if let host = find(in: subview) { return host }
    }
    return nil
  }
}

#if DEW_E2E
/// Samples `ToastHostingView`'s Core Animation slide-in spring into `ToastSlideProbe.log` while armed (`motion-length/toast*`).
@MainActor
private final class ToastLayerSlideProbe: NSObject {
  private static var running: ToastLayerSlideProbe?
  private weak var view: NSView?
  private let from: CGFloat
  private let to: CGFloat
  private let until: CFTimeInterval
  private var link: CADisplayLink?

  private init(view: NSView, from: CGFloat, to: CGFloat, until: CFTimeInterval) {
    self.view = view
    self.from = from
    self.to = to
    self.until = until
    super.init()
  }

  static func follow(_ view: NSView, from: CGFloat, to: CGFloat, for duration: CFTimeInterval) {
    guard ToastSlideProbe.log.armed, abs(to - from) > 0.5 else { return }
    running?.stop()
    let probe = ToastLayerSlideProbe(view: view, from: from, to: to, until: CACurrentMediaTime() + duration)
    running = probe
    ToastSlideProbe.log.note(0)
    let link = view.displayLink(target: probe, selector: #selector(tick(_:)))
    link.add(to: .main, forMode: .common)
    probe.link = link
  }

  static func stopIfRunning() {
    running?.stop()
  }

  @objc private func tick(_ link: CADisplayLink) {
    guard ToastSlideProbe.log.armed, let view, view.window != nil, let layer = view.layer else {
      stop()
      return
    }
    guard CACurrentMediaTime() < until else {
      if layer.animation(forKey: "dew.toast.slide") == nil {
        ToastSlideProbe.log.note(1)
      }
      stop()
      return
    }
    let y = (layer.presentation() ?? layer).transform.m42
    ToastSlideProbe.log.note(Double((y - from) / (to - from)))
  }

  private func stop() {
    link?.invalidate()
    link = nil
    if Self.running === self { Self.running = nil }
  }
}
#endif
