import AppKit
import CoreImage
import DewCore
import QuartzCore

// The app picture on the sign-in and setup card (Account/SignInAppPreview.swift, in AppKit): the app's window rebuilt from
// its parts at their real sizes, drawn at full size (`SetupPreviewSpec.windowSize`, 880 × 860) and scaled to fit, on glass.
//
// How it's drawn: the window is a tree of Core Animation layers in the window's own points, scaled as a whole (SwiftUI's
// `scaleEffect`), so the intro's 60/120 Hz reveal only sets layer opacity, transforms and filters. Apple's glass can't sit
// inside a scaled layer tree, so each glass shape (Lazy Search, the toast, macOS's prompt) is a view of its own in the stack at its scaled place, with what it shows drawn above its fill. A spec change is diffed by
// identity (SwiftUI's: each part by its place), so what changes moves, recolours, fades in or out on the change's animation
// (`TwinMotion.current`), as today's does.

// MARK: - The card's app picture

/// The app on the sign-in and setup card (Account/SignInAppPreview.swift's `SetupAppPreview`, in AppKit): the window
/// (`TwinPreviewWindow`) at `SetupPreviewSpec.windowSize`, scaled to fit, centred in what it's given, on the sign-in's
/// glass (`SignInGlass(cornerRadius: 16 × scale, shadow: true)`: the panel glass filled with the static background, its rim,
/// the floating panel's faint shadow) with Magic's tint over it. The whole comes in with the intro's `.preview` reveal.
/// Hidden from VoiceOver and from clicks, as today's.
///
/// `spec` set under an animation (`withAppAnimation`, `TwinMotion.current`) moves the parts that change on it.
@MainActor
class TwinSetupAppPreview: NSView {
  let app: AppState
  var spec: SetupPreviewSpec {
    didSet {
      guard spec != oldValue else { return }
      let animation = TwinMotion.current
      windowView.spec = spec
      updateTint(animation)
      if spec.focus != oldValue.focus {
        // The zoom moves with the page's change, as the window's other parts do (today's `scaleEffect` and `offset`).
        zoomMotion = (animation, true)
        needsLayout = true
      }
    }
  }

  /// A change of `spec.focus` still to be laid out, and its animation (nil: at once).
  private var zoomMotion: (animation: Animation?, pending: Bool) = (nil, false)
  /// Bumped by each zoom, so an older zoom's end doesn't take the cut off a later one.
  private var zoomCount = 0

  /// Where the sign-in card's intro has brought the picture (`.shown` on the setup; the sign-in's picture follows the
  /// intro, `TwinSignInAppPreview`).
  var reveal = TwinSignInCardReveal.shown {
    didSet {
      guard reveal != oldValue else { return }
      windowView.reveal = reveal
      applyReveal()
    }
  }

  /// The intro's clock moves the picture (the sign-in card's).
  fileprivate var followsIntro = false
  private var scope: TwinSignInIntroScope?

  /// Glass and window together: what the `.preview` reveal fades, moves, scales and blurs.
  private let holder = TwinPreviewFlipped()
  /// The floating panel's shadow round the window (today's `SignInGlass(shadow: true)`, `GlassPanelShadow`): the
  /// setup's chained as today's (`glassPanel`); the sign-in card's, which the first-launch intro reveals, side by side
  /// as before (`glassPanelIntro`).
  private let shadowView: TwinCardShadow
  private let glass: TwinPanelGlass
  /// Magic's tint over the glass, and before macOS 26 the solid glass's 8 % edge.
  private let overGlass = TwinPreviewFlipped()
  private let tint = TwinStillShapeLayer()
  /// Personal: the Custom theme's own frame (its gradient), as the window draws it (today's `CustomThemeSwatch`).
  private let customFrame = TwinStillGradientLayer()
  private let edge = TwinStillShapeLayer()
  private let windowView: TwinPreviewWindow
  /// The window's frame, cut to its rounded corners: the window drawn larger inside it when the spec has a `focus`.
  private let zoomClip = TwinPreviewFlipped()
  private var applied: IntroRevealState?

  init(app: AppState, spec: SetupPreviewSpec, shadowStyle: TwinCardShadow.Style = .glassPanel) {
    self.app = app
    self.spec = spec
    shadowView = TwinCardShadow(style: shadowStyle)
    glass = TwinPanelGlass(app: app)
    windowView = TwinPreviewWindow(app: app, spec: spec)
    super.init(frame: .zero)
    wantsLayer = true
    holder.wantsLayer = true
    holder.layerUsesCoreImageFilters = true
    addSubview(holder)
    holder.addSubview(shadowView)
    glass.fillColor = .staticBackground
    holder.addSubview(glass)
    overGlass.wantsLayer = true
    for layer in [tint, edge] {
      layer.fillColor = nil
      overGlass.layer?.addSublayer(layer)
    }
    tint.opacity = spec.frameTint == nil ? 0 : 1
    customFrame.opacity = spec.customTheme == nil ? 0 : 1
    customFrame.masksToBounds = true
    customFrame.cornerCurve = .continuous
    overGlass.layer?.insertSublayer(customFrame, below: tint)
    edge.lineWidth = 1
    holder.addSubview(overGlass)
    zoomClip.wantsLayer = true
    zoomClip.layer?.cornerCurve = .continuous
    holder.addSubview(zoomClip)
    zoomClip.addSubview(windowView)
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func accessibilityChildren() -> [Any]? { [] }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    scope?.cancel()
    scope = nil
    guard window != nil, followsIntro else { return }
    scope = TwinSignInIntroScope(app: app) { [weak self] reveal, _ in self?.reveal = reveal }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateTint(nil)
  }

  override func layout() {
    super.layout()
    let size = SetupPreviewSpec.windowSize
    let scale = max(0.0001, min(bounds.width / size.width, bounds.height / size.height))
    let w = size.width * scale, h = size.height * scale
    // `.frame(width:height:)` round the scaled window: centred in what it's given.
    holder.frame = CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    let local = holder.bounds
    let radius = 16 * scale
    shadowView.frame = local
    shadowView.show([TwinCardShadow.Card(rect: local, cornerRadius: radius, coverRadius: radius)], animation: nil)
    glass.frame = local
    glass.cornerRadius = radius
    overGlass.frame = local
    // Zoomed on `spec.focus` (Pick your apps, today's `SetupAppPreview`): the window drawn larger, moved so the focus fills
    // the same frame, cut to its corners.
    let focus = spec.focus ?? CGRect(origin: .zero, size: size)
    let zoom = min(size.width / focus.width, size.height / focus.height)
    zoomClip.frame = local
    let shownFrame = windowView.layer?.frame
    windowView.frame = CGRect(x: -focus.minX * scale * zoom, y: -focus.minY * scale * zoom, width: w * zoom, height: h * zoom)
    windowView.scale = scale * zoom
    // Cut only while zoomed (and while a zoom moves): the sign-in intro's page rises from a little past the window's foot
    // (main's 274a270d5).
    let zoomAnimation = zoomMotion.pending ? zoomMotion.animation : nil
    let zooming = animateZoom(from: shownFrame, animation: zoomAnimation)
    zoomMotion = (nil, false)
    zoomClip.layer?.masksToBounds = spec.focus != nil || zooming
    zoomClip.layer?.cornerRadius = spec.focus == nil && !zooming ? 0 : radius
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let path = TwinShapes.continuous(local, radius: radius)
    tint.frame = local
    tint.path = path
    customFrame.frame = local
    customFrame.cornerRadius = radius
    edge.frame = local
    edge.path = TwinShapes.continuous(local.insetBy(dx: 0.5, dy: 0.5), radius: max(0, radius - 0.5))
    CATransaction.commit()
    updateTint(nil)
    applied = nil
    applyReveal()
  }

  /// The zoom's change on `animation` (`scaleEffect(scale × zoom, anchor: .topLeading)` with its `offset`): the window,
  /// drawn at its new size, starts transformed to where it showed (`from`, its layer's frame then) and moves to its place.
  /// True while it moves; the cut comes off (unzoomed) when it ends.
  private func animateZoom(from shown: CGRect?, animation: Animation?) -> Bool {
    guard let layer = windowView.layer else { return false }
    let identity = NSValue(caTransform3D: CATransform3DIdentity)
    let to = layer.frame
    guard let animation, AnimationPolicy.app.enabled, let shown, shown.width > 0, to.width > 0, shown != to else {
      TwinLayerMotion.replace(layer, "transform", to: identity, animation: nil)
      return false
    }
    // Where it shows now (a zoom under way: its presentation), as a frame in the clip's layer.
    let current = layer.presentation().map { $0.frame } ?? shown
    let from = current.width > 0 ? current : shown
    let k = from.width / to.width
    // Each point x of the new frame shows at from.min + k (x - to.min); as a transform about the layer's anchor point.
    let anchor = CGPoint(x: layer.anchorPoint.x * to.width, y: layer.anchorPoint.y * to.height)
    let position = CGPoint(x: to.minX + anchor.x, y: to.minY + anchor.y)
    let tx = from.minX + k * anchor.x - position.x, ty = from.minY + k * anchor.y - position.y
    let start = CATransform3DConcat(CATransform3DMakeScale(k, k, 1), CATransform3DMakeTranslation(tx, ty, 0))
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: "twin.transform")
    layer.transform = start
    CATransaction.commit()
    TwinLayerMotion.replace(layer, "transform", to: identity, animation: animation)
    zoomCount &+= 1
    let count = zoomCount
    // motion: the cut stays on until the zoom has settled (its own curve's length)
    DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.zoomCount == count, self.spec.focus == nil else { return }
        self.zoomClip.layer?.masksToBounds = false
        self.zoomClip.layer?.cornerRadius = 0
      }
    }
    return true
  }

  /// Magic: the window's glass takes the page's colour (faded in and out, recoloured, on the spec's animation).
  private func updateTint(_ animation: Animation?) {
    let appearance = effectiveAppearance
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // Only what changed (an update that changes nothing never cuts a motion short).
    if let color = spec.frameTint {
      let fill = color.nsColor.cgColor(in: appearance)
      if tint.fillColor.map({ !CFEqual($0, fill) }) ?? true {
        TwinLayerMotion.replace(tint, "fillColor", to: fill, animation: tint.opacity > 0 ? animation : nil)
      }
    }
    let shown: Float = spec.frameTint == nil ? 0 : 1
    if tint.opacity != shown { TwinLayerMotion.set(tint, "opacity", to: CGFloat(shown), animation: animation) }
    if let theme = spec.customTheme {
      let dark = ColorMath.isDark(appearance)
      let themeDark = theme.appearance == .auto ? dark : theme.appearance == .dark
      let colors = (theme.frameGradient(dark: themeDark) ?? [theme.frameColor(dark: themeDark)]).map { NSColor.theme($0).cgColor }
      customFrame.colors = colors.count > 1 ? colors : colors + colors
    }
    let custom: Float = spec.customTheme == nil ? 0 : 1
    if customFrame.opacity != custom { TwinLayerMotion.set(customFrame, "opacity", to: CGFloat(custom), animation: animation) }
    // `SignInGlass` before macOS 26: the solid background with a primary-at-8 % edge (from 26 the glass's rim).
    if #available(macOS 26, *) {
      edge.isHidden = true
    } else {
      edge.isHidden = false
      edge.strokeColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
    }
    CATransaction.commit()
  }

  private func applyReveal() {
    let state = reveal.state(.preview)
    guard state != applied else { return }
    applied = state
    TwinSignInReveal.apply(state, to: holder)
  }
}

/// The app on the sign-in card (Account/SignInAppPreview.swift's `SignInAppPreview`): the
/// example profile's window (`SetupPreviewSpec.example`), following the first-launch intro (`app.signInIntro`, today's
/// `SignInIntroScope`). The sidebar a new account gets: the workspace row and the Locked section with Classic sidebar off
/// (the default for new accounts), the column with it on (2026-11-20).
@MainActor
final class TwinSignInAppPreview: TwinSetupAppPreview {
  init(app: AppState) {
    var spec = SetupPreviewSpec.example
    spec.workspaceRow = LockedSection.isEnabled
    super.init(app: app, spec: spec, shadowStyle: .glassPanelIntro)
    followsIntro = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

// MARK: - The preview's colours

/// The preview's colours, by appearance (SignInAppPreview.swift's `PreviewTheme`).
@MainActor
struct TwinPreviewTheme {
  let dark: Bool
  var text: NSColor { dark ? .white.withAlphaComponent(0.88) : .black.withAlphaComponent(0.85) }
  var muted: NSColor { dark ? .white.withAlphaComponent(0.45) : .black.withAlphaComponent(0.42) }
  var icon: NSColor { dark ? .white.withAlphaComponent(0.6) : .black.withAlphaComponent(0.55) }
  /// The selected page's embossed pill and the lit workspace (the accent from the page: Airbnb's rose).
  var selected: NSColor { dark ? NSColor(srgbRed: 0.36, green: 0.19, blue: 0.23, alpha: 1) : NSColor(srgbRed: 0.98, green: 0.84, blue: 0.86, alpha: 1) }
  var tile: NSColor { dark ? NSColor(srgbRed: 37 / 255, green: 38 / 255, blue: 44 / 255, alpha: 1) : .white.withAlphaComponent(0.72) }
  var folderCard: NSColor { dark ? .white.withAlphaComponent(0.05) : .black.withAlphaComponent(0.045) }
  var page: NSColor { dark ? NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1) : .white }
  var pageBar: NSColor { dark ? NSColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1) : NSColor(srgbRed: 0.965, green: 0.96, blue: 0.955, alpha: 1) }

  /// The setup's paper and ink (SetupPieces.swift's `SetupColors.paper` / `.ink`: the card's static backgrounds).
  static let paper = NSColor(srgbRed: 1, green: 252 / 255, blue: 250 / 255, alpha: 1)
  static let ink = NSColor(srgbRed: 21 / 255, green: 23 / 255, blue: 30 / 255, alpha: 1)
  /// The brand's grape (`SetupColors.grape`, `SignInCardColors.grape`).
  static let grape = NSColor(srgbRed: 0.56, green: 0.42, blue: 1, alpha: 1)
}

/// A shadow's "down" in the preview's layers (SwiftUI's `y:`): the sign of `shadowOffset.height` that falls below a layer
/// in the twin's flipped layer trees. One place, so it can be turned if a capture shows it the wrong way.
enum TwinPreviewShadow {
  static let down: CGFloat = 1
}

// MARK: - The window

/// The app window at its real size, as `spec` says (SignInAppPreview.swift's `PreviewWindow`, in AppKit): the title bar's
/// row (the app's own stoplights, the sidebar toggle, clean-up, Lazy Search), the workspaces (38 pt tiles 44 apart, the
/// current one lit, then "+"), the applets (two rows of three, `AppletGrid`; an empty place a carved well, or a "+"
/// waiting for a pick), the workspace's title and pages (folders among them, on their carved cards), the page card (its
/// top bar and the site's picture, or Dew's new page, nothing on it), then what a step marks on it: Lazy
/// Search over the window, a glass toast ("Imported from Arc"), the rings and their badges, macOS's default-browser prompt;
/// while the real prompt is up, the window blurred under the note to answer it.
///
/// Drawn from its top left at `scale` (SwiftUI's `scaleEffect(scale, anchor: .topLeading)`); its frame is the owner's
/// (the setup's look tiles clip it). Light or dark as its appearance (`effectiveAppearance`: set `appearance` to draw it
/// in one). Each part comes in with the intro's reveal (`reveal`, `IntroPart`).
///
/// Not built yet: the intro's `.page` reveal doesn't move the new page's veil (the sign-in's page is always
/// the picture, so the intro never shows them).
@MainActor
final class TwinPreviewWindow: NSView {
  private let app: AppState
  var spec: SetupPreviewSpec {
    didSet {
      guard spec != oldValue else { return }
      followAdDemo(from: oldValue)
      observe()
      if window != nil, bounds.width > 0 { build(TwinMotion.current) } else { needsBuild = true; needsLayout = true }
    }
  }

  /// The window's points to the view's (the picture's scale).
  var scale: CGFloat = 1 {
    didSet {
      guard scale != oldValue else { return }
      needsBuild = true
      needsLayout = true
    }
  }

  var reveal = TwinSignInCardReveal.shown {
    didSet {
      guard reveal != oldValue else { return }
      applyReveal()
    }
  }

  /// The sidebar's page column: the window's default sidebar less the workspace column and its margins.
  static let columnWidth: CGFloat = 247
  /// The workspace row (`SetupPreviewSpec.workspaceRow`): no column, so the sidebar's parts start 52 pt further left and
  /// are as much wider, and 2 pt lower (`TabColumnView`: the applets no longer centre on the first tile).
  private var row: Bool { spec.workspaceRow }
  private var dx: CGFloat { row ? -SetupPreviewSpec.workspaceColumnRoom : 0 }
  private var dy: CGFloat { row ? 2 : 0 }
  private var columnWidth: CGFloat { Self.columnWidth - dx }
  /// All workspaces' box in the sidebar's foot with the workspace row (`ClutterBoxGlyph`, closed).
  private let footBox = TwinClutterBoxGlyph()
  private static let stoplights: [NSColor] = [NSColor(srgbRed: 1, green: 77 / 255, blue: 112 / 255, alpha: 1),
                                              NSColor(srgbRed: 1, green: 150 / 255, blue: 56 / 255, alpha: 1),
                                              NSColor(srgbRed: 146 / 255, green: 114 / 255, blue: 1, alpha: 1)]
  /// The page card in the window.
  static let pageFrame = CGRect(x: 316, y: 9, width: 556, height: 843)

  // The stack, bottom to top, in `stage` (what blurs while macOS asks); the asking note over it.
  private let stage = TwinPreviewFlipped()
  private let base = TwinPreviewCanvas()
  private let veil = TwinPreviewCanvas()
  private var lazySearch: TwinPreviewLazySearch?
  private var toast: TwinPreviewGlassPane?
  private let marks = TwinPreviewCanvas()
  private var alert: TwinDefaultBrowserAlert?
  /// Pick your icon's Dock along the window's foot (`Overlay.dock`).
  private var dock: TwinPreviewDock?
  private var asking: TwinMacOSAskingOverlay?
  /// The stage is the blurred copy (`PreviewBlur` on), and the old copy fading out over it in a swap.
  private var blurred = false
  private var blurScale: CGFloat = 0
  private var ghosts: [TwinPreviewGhost] = []

  private let layers = TwinPreviewLayers()
  private var targets: [(part: IntroPart, layer: CALayer)] = []
  private var applied: [ObjectIdentifier: IntroRevealState] = [:]
  private var observation: TwinObservation?
  /// What the icons show (the favicon cache's, Dew's logo pick), read in `observation` and kept: `build` draws from it.
  private var icons = TwinPreviewIcons()
  private var needsBuild = true
  private var builtInk: CGFloat = 0

  init(app: AppState, spec: SetupPreviewSpec) {
    self.app = app
    self.spec = spec
    super.init(frame: .zero)
    wantsLayer = true
    stage.wantsLayer = true
    stage.layerUsesCoreImageFilters = true
    addSubview(stage)
    for canvas in [base, veil, marks] { stage.addSubview(canvas) }
    addSubview(adProbe)
    addSubview(notePort)
    adProbe.isHidden = true
    notePort.isHidden = true
    E2EViewFramesTwin.tag(adProbe, "setup.adDemo.ad")
    E2EViewFramesTwin.tag(notePort, "setup.adDemo.note")
    if spec.page == .adDemo { enterAdDemo() }
  }

  /// A probe over `rect` (in the page card's area, window points), shown or not.
  private func placeProbe(_ probe: NSView, _ rect: CGRect?, area: CGRect) {
    guard let rect else { probe.isHidden = true; return }
    let page = Self.pageFrame
    let r = rect.offsetBy(dx: page.minX + area.minX, dy: page.minY + area.minY)
    probe.frame = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale)
    probe.isHidden = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  // MARK: Browse in peace's ad (SetupAdDemoPage.swift's `PreviewAdPage`)

  /// What shows of the ad (`SetupAdDemo`: on the page, resting before the blocker that's on pops it, bursting, gone).
  private var adDemo = SetupAdDemo()
  /// "Ad blocked", for a moment where the ad was.
  private var adNoteShown = false
  /// The ad's layer as last drawn, for the burst's motion.
  private weak var adBanner: CALayer?
  /// Where the ad and the note are, for E2E (`setup.adDemo.ad`, `setup.adDemo.note`): views over their places, never hit.
  private let adProbe = TwinPreviewFlipped()
  private let notePort = TwinPreviewFlipped()

  /// The burst plays: animations on and Reduce Motion off (else the ad fades).
  private var adBursts: Bool { Motion.animationsAllowed && !Motion.reduceMotion }

  private func enterAdDemo() {
    adDemo = SetupAdDemo(played: PreviewAdPage.popped)
    adDemo.enter(blocked: spec.adBlocked)
    adNoteShown = false
    if adDemo.phase == .resting { adRest() }
  }

  /// The step shows its article, goes, or its switch moved.
  private func followAdDemo(from old: SetupPreviewSpec) {
    let was = old.page == .adDemo, now = spec.page == .adDemo
    if now, !was {
      enterAdDemo()
    } else if was, !now {
      adDemo.leave()
      adNoteShown = false
    } else if now, spec.adBlocked != old.adBlocked {
      adDemo.switched(on: spec.adBlocked)
      adNoteShown = false
      if adDemo.phase == .bursting { adBurst() }
    }
  }

  private func rebuildForAd(_ animation: Animation?) {
    if window != nil, bounds.width > 0 { build(animation) } else { needsBuild = true; needsLayout = true }
  }

  /// The first visit's rest, then the pop.
  private func adRest() {
    let generation = adDemo.generation
    Task { @MainActor [weak self] in
      // motion: a rest, not a move (the ad on the page for a moment before it pops)
      try? await Task.sleep(for: PreviewAdPage.restBeforePop)
      guard let self, self.adDemo.generation == generation else { return }
      self.adDemo.restEnded(generation)
      if self.adDemo.phase == .bursting { self.adBurst() }
    }
  }

  /// The pop: it blows up and bursts (its bits fly), then it's gone, the text closing up on a spring, and the note for a
  /// moment. With Reduce Motion or animations off it fades, no burst.
  private func adBurst() {
    PreviewAdPage.popped = true
    let generation = adDemo.generation
    let bursts = adBursts
    if bursts, let banner = adBanner { TwinPreviewAdBurst.play(on: banner) }
    Task { @MainActor [weak self] in
      if bursts { try? await Task.sleep(for: .seconds(Motion.duration(PreviewAdPage.inflate + PreviewAdPage.pop))) }
      guard let self else { return }
      self.adDemo.burstEnded(generation)
      guard self.adDemo.phase == .blocked, self.adDemo.generation == generation else { return }
      self.rebuildForAd(bursts ? .spring(response: 0.35, dampingFraction: 0.7) : .easeOut(duration: 0.2))
      try? await Task.sleep(for: .seconds(Motion.duration(PreviewAdPage.settle)))
      guard self.adDemo.generation == generation else { return }
      self.adNoteShown = true
      self.rebuildForAd(.easeOut(duration: 0.2))
      // motion: a rest, not a move (how long the note stays)
      try? await Task.sleep(for: PreviewAdPage.noteStays)
      guard self.adDemo.generation == generation else { return }
      self.adNoteShown = false
      self.rebuildForAd(.easeOut(duration: 0.2))
    }
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func accessibilityChildren() -> [Any]? { [] }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      observe()
      needsBuild = true
      needsLayout = true
    } else {
      observation?.cancel()
      observation = nil
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsBuild = true
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsBuild = true
    needsLayout = true
  }

  /// What the picture reads besides the spec: a site's favicon as the cache loads it, and Dew's logo pick (`DewLogoImage`),
  /// read here into `icons` (`layout` and `build` read only what's kept). Compared by value: the picture is
  /// built again only when an icon it shows changed, not on every write to the cache.
  private func observe() {
    observation?.cancel()
    observation = nil
    guard window != nil else { return }
    icons = TwinPreviewIcons.read(spec.allIcons)
    observation = TwinObservation(value: { [weak self] in self.map { TwinPreviewIcons.read($0.spec.allIcons) } ?? TwinPreviewIcons() },
                                  changed: { [weak self] animation in
      guard let self else { return }
      self.icons = TwinPreviewIcons.read(self.spec.allIcons)
      self.build(animation)
    })
  }

  /// Pixels per window point: the screen's scale times the picture's, a little over (so it's never soft).
  private var inkScale: CGFloat {
    max(1, ((window?.backingScaleFactor ?? 2) * scale * 4).rounded(.up) / 4)
  }

  override func layout() {
    super.layout()
    stage.frame = bounds
    for copy in ghosts { copy.frame = bounds }
    asking?.frame = bounds
    for canvas in [base, veil, marks] {
      canvas.frame = bounds
      canvas.scale = scale
    }
    if needsBuild || builtInk != inkScale {
      build(nil)
    } else {
      placePanes(nil)
      placeAsking(nil)
    }
  }

  // MARK: Building

  private func build(_ animation: Animation?) {
    needsBuild = false
    builtInk = inkScale
    // While macOS asks the window is blurred (`PreviewBlur`): `if on { content.blur(radius: 6) } else { content }`, two
    // branches, so turning it on or off swaps the whole window for a new copy (SwiftUI's `_ConditionalContent`): under
    // the change's animation the old copy, as it was, fades out while the new one, drawn whole in the new spec, fades in
    // (`.opacity` both ways, the same curve). The swap's animation is the transaction's: none when macOS's prompt comes
    // up or is answered on the page (it snaps), the page's `.easeInOut(duration: 0.3)` when Not now or the answer moves
    // the setup on.
    let blurs = spec.overlay == .macOSAsking
    let swaps = blurs != blurred
    let fades = swaps && AnimationPolicy.app(animation) != nil && window != nil && stage.bounds.width > 0
    let oldCopy = fades ? stageCopy() : nil
    let inner = fades ? nil : animation
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let t = TwinPreviewTheme(dark: dark)
    let d = TwinPreviewDraw(layers: layers, appearance: appearance, dark: dark, ink: inkScale)
    // The icons it draws are the kept ones, for the parts drawn here and the panes that draw themselves (Lazy Search's).
    let outerIcons = TwinPreviewFavicon.building
    TwinPreviewFavicon.building = icons
    defer { TwinPreviewFavicon.building = outerIcons }
    layers.begin(inner)
    targets = []
    titleBar(d, t)
    if row { sidebarFoot(d, t) } else { workspaces(d, t) }
    applets(d, t)
    title(d, t)
    pages(d, t)
    page(d, t)
    pageVeil(d, t)
    highlights(d, t)
    layers.end()
    placePanes(inner)
    placeAsking(animation)
    if swaps {
      swapBlur(blurs, oldCopy: oldCopy, animation: fades ? animation : nil)
    } else if blurred, blurScale != scale {
      // The picture drawn at another scale: the blur's radius with it.
      blurScale = scale
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      stage.layer?.filters = TwinPreviewInk.blur(6 * scale).map { [$0] }
      CATransaction.commit()
    }
    applied = [:]
    applyReveal()
  }

  /// The window as it is now, sharp, for the old copy of a swap: the stage's layers drawn into a bitmap at the screen's
  /// scale (`render(in:)` draws contents, sublayers, transforms and shadows, and leaves filters out, so the blur isn't in
  /// it). The panes' glass draws as its fill.
  private func stageCopy() -> CGImage? {
    guard let layer = stage.layer else { return nil }
    let size = stage.bounds.size
    let pixels = window?.backingScaleFactor ?? 2
    let width = Int((size.width * pixels).rounded()), height = Int((size.height * pixels).rounded())
    guard width > 0, height > 0,
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
    context.scaleBy(x: pixels, y: pixels)
    // The stage is flipped: it draws top-down.
    context.translateBy(x: 0, y: size.height)
    context.scaleBy(x: 1, y: -1)
    layer.render(in: context)
    return context.makeImage()
  }

  /// The stage takes the blur (6 pt in the window's points: the blur is inside the `scaleEffect`) or loses it at once:
  /// it's the new copy, shown whole at once without an animation. With one it fades in from 0 while `oldCopy`, over it,
  /// fades out (blurred too if the old copy was) from where it shows, then goes. A swap during another's fade leaves that
  /// fade's old copy fading out to its end (SwiftUI drops neither early).
  private func swapBlur(_ on: Bool, oldCopy: CGImage?, animation: Animation?) {
    blurred = on
    blurScale = scale
    guard let layer = stage.layer else { return }
    let shownOpacity = layer.presentation()?.opacity ?? layer.opacity
    TwinLayerMotion.stop(layer, "opacity")
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.filters = on ? TwinPreviewInk.blur(6 * scale).map { [$0] } : nil
    layer.opacity = 1
    CATransaction.commit()
    guard let animation, let oldCopy else { return }
    let copy = TwinPreviewGhost(image: oldCopy)
    copy.frame = stage.frame
    copy.layer?.filters = on ? nil : TwinPreviewInk.blur(6 * scale).map { [$0] }
    // Over the stage and any older copy still fading.
    addSubview(copy, positioned: .above, relativeTo: ghosts.last ?? stage)
    ghosts.append(copy)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = 0
    copy.layer?.opacity = shownOpacity
    CATransaction.commit()
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: animation)
    if let copyLayer = copy.layer { TwinLayerMotion.set(copyLayer, "opacity", to: 0, animation: animation) }
    DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak self, weak copy] in
      guard let copy else { return }
      copy.removeFromSuperview()
      self?.ghosts.removeAll { $0 === copy }
    }
  }

  private func accent(_ t: TwinPreviewTheme) -> NSColor {
    ((t.dark ? spec.accentDark : nil) ?? spec.accent)?.nsColor ?? t.selected
  }

  /// The app's own stoplights, the sidebar toggle, clean-up and Lazy Search (with the workspace row, no clean-up: it's the
  /// line's Clear, `WorkspaceActionsRow`).
  private func titleBar(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let root = base.content
    let size = Metrics.stoplightSize, gap = Metrics.stoplightSpacing
    let lights = d.group("lights", in: root, frame: CGRect(x: 15, y: 22, width: 3 * size + 2 * gap, height: size))
    targets.append((part: .previewStoplights, layer: lights))
    for (i, color) in Self.stoplights.enumerated() {
      let rect = CGRect(x: CGFloat(i) * (size + gap), y: 0, width: size, height: size)
      d.shape("lights.\(i)", in: lights, frame: rect, path: CGPath(ellipseIn: CGRect(origin: .zero, size: rect.size), transform: nil), fill: color)
    }
    var tools: [(name: String, size: CGFloat, x: CGFloat)] = [("sidebar.left", 16, 82), ("tornado", 15, 237), ("magnifyingglass", 16, 275)]
    if row { tools.remove(at: 1) }
    for (k, tool) in tools.enumerated() {
      // `.signInReveal` on the Group: each icon comes in on its own.
      let box = d.group("tool.\(k)", in: root, frame: CGRect(x: tool.x, y: 13, width: 30, height: 30))
      targets.append((part: .previewToolbar, layer: box))
      d.ink("tool.\(k).glyph", d.symbol(tool.name, size: tool.size, color: t.icon), in: box, center: CGPoint(x: 15, y: 15))
    }
  }

  /// The workspaces' column: 38 pt tiles, 44 apart, the current one lit, then "+".
  private func workspaces(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let root = base.content
    let tile = Metrics.workspaceTileSize, pitch = Metrics.workspaceTilePitch
    let middle = CGPoint(x: tile / 2, y: tile / 2)
    for (i, icon) in spec.workspaces.enumerated() {
      let g = d.group("ws.\(i)", in: root, frame: CGRect(x: 11, y: 49 + CGFloat(i) * pitch, width: tile, height: tile))
      targets.append((part: .workspace(i), layer: g))
      if i == 0 {
        let lit = accent(t)
        d.shape("ws.0.lit", in: g, frame: CGRect(x: 0, y: 0, width: tile, height: tile),
                path: TwinShapes.continuous(CGRect(x: 0, y: 0, width: tile, height: tile), radius: 10),
                fill: lit.withAlphaComponent(lit.alphaComponent * 0.9))
      }
      d.ink("ws.\(i).icon", TwinPreviewWorkspaceIcon.drawn(icon, size: 21, color: t.icon, d: d), in: g, center: middle)
    }
    // The rail's "+" makes room for the workspaces' badge when they're marked.
    let plus = d.group("ws.plus", in: root, frame: CGRect(x: 11, y: 49 + CGFloat(spec.workspaces.count) * pitch, width: tile, height: tile))
    targets.append((part: .workspacePlus, layer: plus))
    d.ink("ws.plus.glyph", d.symbol("plus", size: 15, weight: .medium, color: t.muted), in: plus, center: middle,
          opacity: spec.badges && spec.highlights.contains(where: \.isWorkspaces) ? 0 : 1)
  }

  /// The workspace row's foot of the sidebar (`sidebarFoot`, as `SidebarView`'s): All workspaces' box (closed, 25 pt, the
  /// muted ink at 50 %) in the bottom-left corner, "+" (15 pt medium, muted) in the bottom-right one, each centred in its
  /// corner cell (`SidebarCornerButton.cell`), 8 pt above the window's foot, across the page column.
  private func sidebarFoot(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let cell = SidebarCornerButton.cell
    let frame = CGRect(x: 60 + dx, y: SetupPreviewSpec.windowSize.height - 8 - cell, width: columnWidth, height: cell)
    let g = d.group("foot", in: base.content, frame: frame)
    let box = d.group("foot.box", in: g, frame: CGRect(x: 0, y: 0, width: cell, height: cell), opacity: 0.5)
    if footBox.layer.superlayer !== box { box.addSublayer(footBox.layer) }
    let size = 20 * SidebarCornerButton.scale
    footBox.place(CGRect(x: (cell - size) / 2, y: (cell - size) / 2, width: size, height: size), color: t.muted, appearance: d.appearance)
    d.ink("foot.plus", d.symbol("plus", size: 15, weight: .medium, color: t.muted), in: g, center: CGPoint(x: frame.width - cell / 2, y: cell / 2))
  }

  /// The applets: two rows of three tiles (`AppletGrid`); an empty place is a carved well, or a "+" waiting for a pick.
  private func applets(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let root = base.content
    let width = AppletGrid.tileWidth(columns: 3, width: columnWidth)
    let spacing = AppletGrid.columnSpacing(columns: 3)
    let height = AppletGrid.tileHeight
    let radius = Metrics.tabRowCornerRadius
    for index in 0..<6 {
      let row = index / 3, column = index % 3
      let frame = CGRect(x: 60 + dx + CGFloat(column) * (width + spacing), y: 47.5 + dy + CGFloat(row) * (height + AppletGrid.rowSpacing),
                         width: width, height: height)
      let key = "applet.\(index)"
      let g = d.group(key, in: root, frame: frame)
      targets.append((part: .applet(index), layer: g))
      let local = CGRect(origin: .zero, size: frame.size)
      let icon = spec.applets.indices.contains(index) ? spec.applets[index] : nil
      if let icon {
        // The app's own tile (`AppletTileSurface`, main's b457d072f): the light chip over the sidebar's glass (white 6 %
        // dark, 42 % light), in the applets' emboss (today's `.embossed()`, `TwinEmboss`'s pictures).
        TwinPreviewAppletEmboss.draw("\(key).tile", in: g, frame: local, fill: NSColor.white.withAlphaComponent(t.dark ? 0.06 : 0.42), d: d)
        TwinPreviewFavicon.draw("\(key).icon", icon, size: 18, in: g, origin: CGPoint(x: (width - 18) / 2, y: (height - 18) / 2), d: d)
      } else {
        TwinPreviewCarvedCard.draw("\(key).well", in: g, frame: local, fill: t.folderCard, cornerRadius: radius, d: d)
        if spec.dashedEmpty {
          // A free spot: its well with a "+".
          d.ink("\(key).plus", d.symbol("plus", size: 15, weight: .medium, color: t.muted), in: g, center: CGPoint(x: local.midX, y: local.midY))
        }
      }
    }
  }

  /// The workspace's title and its icon, 6 pt apart, in a 229 × 35 box; with the workspace row, the row's title
  /// (`WorkspaceRowTitleView`): the workspace's icon (18 pt) in a page's favicon column, 8 pt, then its name (15 pt
  /// semibold), 5 pt in, in a pill's height across the column.
  private func title(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    if row {
      let frame = CGRect(x: 60 + dx, y: 153 + dy, width: columnWidth, height: Metrics.tabPillHeight)
      let g = d.group("title", in: base.content, frame: frame)
      targets.append((part: .previewTitle, layer: g))
      var x = Metrics.tabPadding
      if let icon = spec.titleIcon.flatMap({ TwinPreviewWorkspaceIcon.drawn($0, size: 18, color: .labelColor, d: d) }) {
        d.ink("title.icon", icon, in: g, origin: CGPoint(x: x + (Metrics.leftIconWidth - icon.size.width) / 2, y: (frame.height - icon.size.height) / 2))
        x += Metrics.leftIconWidth + 8
      }
      if let text = d.text(spec.title, size: 15, weight: .semibold, color: t.text, maxWidth: max(0, frame.width - x)) {
        d.ink("title.text", text, in: g, origin: CGPoint(x: x, y: (frame.height - text.size.height) / 2))
      }
      return
    }
    let frame = CGRect(x: 69, y: 153.5, width: Self.columnWidth - 18, height: Metrics.workspaceTitleHeight)
    let g = d.group("title", in: base.content, frame: frame)
    targets.append((part: .previewTitle, layer: g))
    let icon = spec.titleIcon.flatMap { TwinPreviewWorkspaceIcon.drawn($0, size: 15, color: .labelColor, d: d) }
    let room = frame.width - (icon.map { $0.size.width + 6 } ?? 0)
    let text = d.text(spec.title, size: 15, weight: .medium, color: t.text, maxWidth: room)
    var x: CGFloat = 0
    if let text {
      d.ink("title.text", text, in: g, origin: CGPoint(x: 0, y: (frame.height - text.size.height) / 2))
      x = text.size.width + 6
    }
    if let icon { d.ink("title.icon", icon, in: g, origin: CGPoint(x: x, y: (frame.height - icon.size.height) / 2)) }
  }

  /// The pages, 40 pt rows from 200.5 down: pages, folders (their row, then their pages on a carved card, in line with
  /// its icon) and New Page; with the workspace row, the Locked section's line right before New Page (`lockLine`), and no
  /// lock on the rows above it (the place says they're locked: `TabRowView.showsLock`).
  private func pages(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let root = base.content
    let width = columnWidth
    let pitch = Metrics.tabRowPitch
    let fill = accent(t)
    let x0 = 60 + dx
    var y: CGFloat = 200.5 + dy
    for (index, item) in spec.items.enumerated() {
      let key = "row.\(index)"
      let showsLock = spec.lockLineIndex.map { index > $0 } ?? true
      switch item {
      case let .page(icon, title, locked, selected, child):
        let g = d.group(key, in: root, frame: CGRect(x: x0, y: y, width: width, height: pitch))
        targets.append((part: .row(index, folder: false), layer: g))
        TwinPreviewPageRow.draw("\(key).page", in: g, frame: CGRect(x: 0, y: 0, width: width, height: pitch), theme: t, favicon: icon,
                                title: title, locked: locked && showsLock, selected: selected, child: child, selectedFill: fill, d: d)
        y += pitch
      case let .folder(icon, name, pages):
        let card = pages.isEmpty ? 0 : CGFloat(pages.count) * pitch + 4
        let g = d.group(key, in: root, frame: CGRect(x: x0, y: y, width: width, height: pitch + card))
        targets.append((part: .row(index, folder: true), layer: g))
        let k = "\(key).folder"
        let middle = pitch / 2
        if let arrow = d.symbol("arrowtriangle.down.fill", size: 9, color: t.muted) {
          d.ink("\(k).arrow", arrow, in: g, origin: CGPoint(x: 13, y: middle - arrow.size.height / 2))
        }
        let glyph = icon.map { TwinPreviewWorkspaceIcon.drawn($0, size: 15, color: t.icon, d: d) } ?? d.symbol("folder", size: 13, color: t.icon)
        if let glyph { d.ink("\(k).icon", glyph, in: g, origin: CGPoint(x: 38, y: middle - glyph.size.height / 2)) }
        if let label = d.text(name, size: 15, weight: .semibold, color: t.text, maxWidth: width) {
          d.ink("\(k).name", label, in: g, origin: CGPoint(x: 65, y: middle - label.size.height / 2))
        }
        if !pages.isEmpty {
          // The same 4 pt around each pill on every side (the rows' own 2 pt above and below, plus 2), so the card's edges
          // sit as far from the pills as the pills sit from each other; corners concentric with the pills'.
          let cardFrame = CGRect(x: 27.5 - 4, y: pitch, width: width - (27.5 - 4), height: card)
          TwinPreviewCarvedCard.draw("\(k).card", in: g, frame: cardFrame, fill: t.folderCard, cornerRadius: Metrics.tabRowCornerRadius + 4, d: d)
          for (j, page) in pages.enumerated() {
            guard case let .page(icon, title, locked, selected, child) = page else { continue }
            TwinPreviewPageRow.draw("\(k).page.\(j)", in: g,
                                    frame: CGRect(x: cardFrame.minX + 4, y: pitch + 2 + CGFloat(j) * pitch, width: cardFrame.width - 8, height: pitch),
                                    theme: t, favicon: icon, title: title, locked: locked && showsLock, selected: selected, iconX: 20,
                                    child: child, selectedFill: fill, d: d)
          }
        }
        y += pitch + card
      case .newPage:
        if spec.lockLineIndex == index {
          let line = d.group("\(key).lockLine", in: root, frame: CGRect(x: x0, y: y, width: width, height: spec.lockLineRoom))
          targets.append((part: .row(index, folder: false), layer: line))
          lockLine(line, width: width, d, t)
          y += spec.lockLineRoom
        }
        let g = d.group(key, in: root, frame: CGRect(x: x0, y: y, width: width, height: pitch))
        targets.append((part: .row(index, folder: false), layer: g))
        d.ink("\(key).new.plus", d.symbol("plus", size: 15, color: t.muted), in: g, center: CGPoint(x: 10 + 7.5, y: pitch / 2))
        if let label = d.text("New Page", size: 15, color: t.muted, maxWidth: width - 35) {
          d.ink("\(key).new.text", label, in: g, origin: CGPoint(x: 35, y: (pitch - label.size.height) / 2))
        }
        y += pitch
      }
    }
  }

  /// The Locked section's line (`lockLine`, as `WorkspaceActionsRow`): the lock it starts with while pages are above it
  /// (11 pt medium, the text at 65 %, in a favicon's width 7 pt in), the hairline (the text at 14 %, 0.5 pt), Tidy's broom
  /// (15 pt in a 26 pt box) and Clear (12 pt medium, 7 pt either side) at its end, 4 apart, in a 22 pt row with 6 pt above
  /// and below; with nothing locked yet, "Drop here to lock" over it (`LockDropAreaView`: the lock, 11 pt semibold, and the
  /// words, 13 pt medium, 6 apart, in the accent, centred in a dashed 1.5 pt outline at 75 % (5 on, 4 off), 5 pt above and
  /// below, in its 50 pt).
  private func lockLine(_ g: CALayer, width: CGFloat, _ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let room = SetupPreviewSpec.lockLineRoomAround
    var y: CGFloat = 0
    if !spec.locksAboveLine {
      let h = SetupPreviewSpec.lockDropHeight
      let zone = CGRect(x: 0, y: 5, width: width, height: h - 10)
      let outline = d.shape("drop.outline", in: g, frame: zone,
                            path: TwinShapes.continuous(CGRect(origin: .zero, size: zone.size).insetBy(dx: 0.75, dy: 0.75),
                                                        radius: Metrics.tabRowCornerRadius - 0.75),
                            fill: nil, stroke: TwinSetupColors.accent.withAlphaComponent(0.75), lineWidth: 1.5)
      outline.lineDashPattern = [5, 4]
      let lock = d.symbol("lock.fill", size: 11, weight: .semibold, color: TwinSetupColors.accent)
      let words = d.text("Drop here to lock", size: 13, weight: .medium, color: TwinSetupColors.accent, maxWidth: max(0, width - 30))
      let total = (lock?.size.width ?? 0) + 6 + (words?.size.width ?? 0)
      var x = (width - total) / 2
      if let lock { d.ink("drop.lock", lock, in: g, origin: CGPoint(x: x, y: zone.midY - lock.size.height / 2)); x += lock.size.width + 6 }
      if let words { d.ink("drop.words", words, in: g, origin: CGPoint(x: x, y: zone.midY - words.size.height / 2)) }
      y = h
    }
    let lineH = SetupPreviewSpec.lockLineHeight
    let mid = y + room + lineH / 2
    let ink = t.text.withAlphaComponent(t.text.alphaComponent * 0.65)
    var x = Metrics.tabContentInset - 7
    if spec.locksAboveLine {
      x += 7
      if let lock = d.symbol("lock.fill", size: 11, weight: .medium, color: ink) {
        d.ink("line.lock", lock, in: g, center: CGPoint(x: x + Metrics.faviconSize / 2, y: mid))
      }
      x += Metrics.faviconSize
    }
    let lineStart = x + (spec.locksAboveLine ? 6 : 7)
    // The end: Clear (7 pt either side of its words), 4 pt after the broom's 26 pt box, `tabContentInset - 10` from the edge.
    let right = width - (Metrics.tabContentInset - 10)
    var end = right
    if let clear = d.text("Clear", size: 12, weight: .medium, color: ink) {
      end -= clear.size.width + 14
      d.ink("line.clear", clear, in: g, origin: CGPoint(x: end + 7, y: mid - clear.size.height / 2))
    }
    end -= 4 + 26
    if let image = DewImage.nsImage(named: DewSymbol.tidyBroom.rawValue),
       let broom = TwinWorkspaceRowTile.tint(image, ink, pointSize: 15, appearance: d.appearance, scale: d.ink) {
      let layer = d.group("line.broom", in: g, frame: CGRect(x: end + 13 - broom.size.width / 2, y: mid - 7.5, width: broom.size.width, height: 15))
      d.layers.contents(layer, broom.image)
      layer.contentsScale = d.ink
    }
    let lineEnd = end - 8
    if lineEnd > lineStart {
      let hair = d.group("line.hair", in: g, frame: CGRect(x: lineStart, y: mid - 0.25, width: lineEnd - lineStart, height: 0.5))
      d.layers.color(hair, "backgroundColor", d.cg(t.text.withAlphaComponent(t.text.alphaComponent * 0.14)))
    }
  }

  /// The page: its card (r10, a faint shadow), its 40 pt top bar (the page's icon and title in the middle, the reader
  /// and the link and Dew Agent at its ends, Magic's tint over it), and the site's picture or Dew's new page.
  private func page(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let frame = Self.pageFrame
    let width = frame.width, height = frame.height, barHeight: CGFloat = 40
    let g = d.group("page", in: base.content, frame: frame)
    targets.append((part: .page, layer: g))
    let local = CGRect(origin: .zero, size: frame.size)
    let shadow = d.group("page.shadow", in: g, frame: local)
    shadow.shadowPath = TwinShapes.continuous(local, radius: 10)
    shadow.shadowColor = NSColor.black.cgColor
    shadow.shadowOpacity = 0.12
    shadow.shadowRadius = 2
    shadow.shadowOffset = CGSize(width: 0, height: TwinPreviewShadow.down)
    let card = d.group("page.card", in: g, frame: local)
    card.masksToBounds = true
    card.cornerRadius = 10
    card.cornerCurve = .continuous
    d.layers.color(card, "backgroundColor", d.cg(t.page))

    let bar = d.group("page.bar", in: card, frame: CGRect(x: 0, y: 0, width: width, height: barHeight))
    d.layers.color(bar, "backgroundColor", d.cg(t.pageBar))
    let (icon, title): (SetupPreviewSpec.Icon, String) = switch spec.page {
    case let .image(_, pageIcon, pageTitle): (pageIcon, pageTitle)
    case .newPage: (.dew, "New Page")
    case .adDemo: (.asset("crumb"), PreviewAdPage.pageTitle)
    }
    let label = d.text(title, size: 13, color: t.icon, maxWidth: width - 100 - 14 - 6)
    let middleWidth = 14 + 6 + (label?.size.width ?? 0)
    let middleX = (width - middleWidth) / 2
    TwinPreviewFavicon.draw("page.bar.icon", icon, size: 14, in: bar, origin: CGPoint(x: middleX, y: (barHeight - 14) / 2), d: d)
    if let label { d.ink("page.bar.title", label, in: bar, origin: CGPoint(x: middleX + 20, y: (barHeight - label.size.height) / 2)) }
    if let reader = d.symbol("doc.plaintext", size: 15, color: t.icon) {
      d.ink("page.bar.reader", reader, in: bar, origin: CGPoint(x: 16, y: (barHeight - reader.size.height) / 2))
    }
    if let sparkles = d.symbol("sparkles", size: 15, color: t.icon) {
      let x = width - 16 - sparkles.size.width
      d.ink("page.bar.dewAgent", sparkles, in: bar, origin: CGPoint(x: x, y: (barHeight - sparkles.size.height) / 2))
      // The HStack's own spacing (8) and the sparkles' 12 pt leading padding.
      if let link = d.symbol("link", size: 14, color: t.icon) {
        d.ink("page.bar.link", link, in: bar, origin: CGPoint(x: x - 12 - 8 - link.size.width, y: (barHeight - link.size.height) / 2))
      }
    }
    if let tint = spec.frameTint {
      let tintLayer = d.group("page.bar.tint", in: bar, frame: CGRect(x: 0, y: 0, width: width, height: barHeight))
      d.layers.color(tintLayer, "backgroundColor", d.cg(tint.nsColor))
    }

    let area = CGRect(x: 0, y: barHeight, width: width, height: height - barHeight)
    switch spec.page {
    case .image(let asset, _, _):
      let clip = d.group("page.image", in: card, frame: area)
      clip.masksToBounds = true
      if let image = NSImage(named: asset), image.size.width > 0, image.size.height > 0 {
        // `.aspectRatio(contentMode: .fill)` in the area, from its top.
        let k = max(area.width / image.size.width, area.height / image.size.height)
        let w = image.size.width * k, h = image.size.height * k
        let picture = d.layers.layer("page.image.picture", in: clip, frame: CGRect(x: (area.width - w) / 2, y: 0, width: w, height: h)) { TwinStillLayer() }
        d.layers.contents(picture, TwinPreviewInk.asset(asset, image: image, points: CGSize(width: w, height: h), appearance: d.appearance, scale: d.ink))
        picture.contentsGravity = .resize
        picture.minificationFilter = .trilinear
      }
    case .newPage:
      // Personal: the Custom theme's backdrop in place of the day's.
      let look = spec.customTheme?.newPageLook(dark: t.dark) ?? NewPageBackdrop.pick(on: Date()).look(dark: t.dark)
      // A look with a picture (the day's dithered art, `BackdropArt`): today's `NewPageBackdropView` draws it instead of
      // the gradient, `.resizable().interpolation(.none).aspectRatio(contentMode: .fill)` in the page's frame, clipped,
      // as `TwinNewPage` does (the preview showed only the flat gradient).
      // The image lands as SwiftUI places it: aspect fill, centred, its edges on the screen's pixels in the window's own
      // points (the preview is scaled after its layout), the picture stretched to that frame (`TwinNewPage.filledFrame`;
      // Core Animation's aspect fill put the dots' columns on other pixels every few dots).
      if let art = look.picture {
        let clip = d.group("page.new.clip", in: card, frame: area)
        clip.masksToBounds = true
        let frame = TwinNewPage.filledFrame(width: art.image.width, height: art.image.height, in: CGRect(origin: .zero, size: area.size),
                                            scale: window?.backingScaleFactor ?? 2)
        let picture = d.layers.layer("page.new.picture", in: clip, frame: frame) { TwinStillLayer() }
        picture.contentsGravity = .resize
        picture.magnificationFilter = .nearest
        picture.minificationFilter = .nearest
        d.layers.contents(picture, art.image)
        break
      }
      // Today's `NewPageBackdropView` in the page's frame, clipped (no safe-area reach): its Canvas bytes, drawn as the New
      // Page draws them on the chosen route (`DEW_TWIN_RENDER`), in the preview's own frame and at the preview's pixel
      // scale. `public` (the default): the twin's Metal shader (`TwinGradientMetal`), never opaque, pinned top-left,
      // as `TwinNewPage` (the default no longer reaches RenderBox, and this fell back to Core Animation's
      // gradient, about 64k px a setup capture). `renderbox`: RenderBox itself. `cg`: Core Animation's gradient.
      let fill = TwinNewPage.fill(look, in: area.size)
      if TwinGradientPath.chosen == .public {
        let backdrop = d.layers.layer("page.new", in: card, frame: area) { TwinPreviewPublicGradient.make() }
        backdrop.show(fill, size: area.size, scale: d.ink)
        break
      }
      let backdrop = d.layers.layer("page.new", in: card, frame: area) { TwinSwiftUIGradient.layer() ?? TwinStillGradientLayer() }
      if let gradient = backdrop as? CAGradientLayer {
        TwinPreviewNewPage.paint(gradient, look: look, size: area.size)
      } else {
        backdrop.masksToBounds = true
        if backdrop.contentsScale != d.ink { backdrop.contentsScale = d.ink; backdrop.setNeedsDisplay() }
        TwinSwiftUIGradient.set(fill, on: backdrop)
      }
    case .adDemo:
      drawAdDemo(area: area, in: card, t: t, d: d)
    }
    if spec.page != .adDemo {
      adProbe.isHidden = true
      notePort.isHidden = true
    }
  }

  /// Browse in peace's made-up recipe blog (SetupAdDemoPage.swift's `PreviewAdPage`): the site's bar, the post's title and
  /// byline, the loud spam ad between them and the text while the blocker is off (gone with it on), the tarts' picture and
  /// the first paragraphs. Drawn, nothing loaded.
  private func drawAdDemo(area: CGRect, in card: CALayer, t: TwinPreviewTheme, d: TwinPreviewDraw) {
    let page = d.group("page.ad", in: card, frame: area)
    page.masksToBounds = true
    let margin: CGFloat = 28
    let width = area.width - 2 * margin
    d.shape("page.ad.dot", in: page, frame: CGRect(x: margin, y: (52 - 14) / 2, width: 14, height: 14),
            path: CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 14, height: 14), transform: nil),
            fill: NSColor(srgbRed: 0.93, green: 0.66, blue: 0.24, alpha: 1))
    let serif = { (size: CGFloat, weight: NSFont.Weight) -> NSFont in
      let font = NSFont.systemFont(ofSize: size, weight: weight)
      return font.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }
    let site = TwinPreviewInk.text("Crumb & Custard", font: serif(15, .bold), color: t.text, appearance: d.appearance, scale: d.ink)
    d.ink("page.ad.site", site, in: page, origin: CGPoint(x: margin + 14 + 8, y: (52 - (site?.size.height ?? 0)) / 2))
    var x = area.width - margin
    for (k, link) in ["About", "Travel", "Recipes"].enumerated() {
      guard let drawn = d.text(link, size: 12, weight: .medium, color: t.muted) else { continue }
      x -= drawn.size.width
      d.ink("page.ad.link\(k)", drawn, in: page, origin: CGPoint(x: x, y: (52 - drawn.size.height) / 2))
      x -= 8
    }
    d.group("page.ad.rule", in: page, frame: CGRect(x: margin, y: 52, width: width, height: 1)).backgroundColor = d.cg(t.text.withAlphaComponent(0.08))
    var y: CGFloat = 53 + 26
    let title = TwinPreviewInk.text(PreviewAdPage.pageTitle, font: serif(31, .bold), color: t.text, maxWidth: width, appearance: d.appearance, scale: d.ink)
    d.ink("page.ad.title", title, in: page, origin: CGPoint(x: margin, y: y))
    y += (title?.size.height ?? 0) + 8
    let byline = d.text("By Inês Duarte · 6 min read", size: 12.5, color: t.muted)
    d.ink("page.ad.byline", byline, in: page, origin: CGPoint(x: margin, y: y))
    y += (byline?.size.height ?? 0) + 20
    let adTop = y
    if adDemo.showsAd {
      let size = TwinPreviewAdBurst.size
      let ad = d.layers.layer("page.ad.banner", in: page, frame: CGRect(x: margin, y: y, width: size.width, height: size.height)) { TwinStillLayer() }
      d.layers.contents(ad, TwinPreviewAdBurst.banner(scale: d.ink))
      ad.contentsScale = d.ink
      ad.contentsGravity = .resize
      adBanner = ad
      placeProbe(adProbe, ad.frame, area: area)
      y += size.height + 22
    } else {
      placeProbe(adProbe, nil, area: area)
    }
    let hero = d.layers.layer("page.ad.hero", in: page, frame: CGRect(x: margin, y: y, width: width, height: 176)) { TwinStillGradientLayer() }
    hero.cornerRadius = 14
    hero.cornerCurve = .continuous
    hero.colors = [d.cg(NSColor(srgbRed: 0.96, green: 0.86, blue: 0.7, alpha: 1)), d.cg(NSColor(srgbRed: 0.87, green: 0.66, blue: 0.45, alpha: 1))]
    hero.startPoint = CGPoint(x: 0, y: 0)
    hero.endPoint = CGPoint(x: 1, y: 1)
    // Three tarts on the board (`PreviewTart`), 26 apart, centred.
    let tart = TwinPreviewAdBurst.tart(scale: d.ink)
    for k in 0..<3 {
      let x = margin + (width - (3 * 92 + 2 * 26)) / 2 + CGFloat(k) * (92 + 26)
      let layer = d.layers.layer("page.ad.tart\(k)", in: page, frame: CGRect(x: x, y: y + (176 - 92) / 2, width: 92, height: 92)) { TwinStillLayer() }
      d.layers.contents(layer, tart)
      layer.contentsScale = d.ink
      layer.contentsGravity = .resize
    }
    y += 176 + 20
    for (k, text) in PreviewAdPage.copy.enumerated() {
      let drawn = TwinPreviewInk.text(text, font: serif(15, .regular), color: t.text.withAlphaComponent(0.78), maxWidth: width,
                                      multiline: true, appearance: d.appearance, scale: d.ink)
      d.ink("page.ad.copy\(k)", drawn, in: page, origin: CGPoint(x: margin, y: y))
      y += (drawn?.size.height ?? 0) + 12
    }
    // "Ad blocked" on the byline's line at the page's right edge, for a moment after the pop.
    if adNoteShown {
      let check = TwinPreviewInk.symbol("checkmark.shield.fill", pointSize: 13, weight: .semibold, color: .systemGreen, appearance: d.appearance, scale: d.ink)
      let label = TwinPreviewInk.text("Ad blocked", font: .systemFont(ofSize: 13, weight: .semibold), color: t.text, appearance: d.appearance, scale: d.ink)
      let w = 12 + (check?.size.width ?? 0) + 6 + (label?.size.width ?? 0) + 12
      let note = d.group("page.ad.note", in: page, frame: CGRect(x: margin + width - w, y: adTop - 58 - 15, width: w, height: 30))
      note.cornerRadius = 15
      note.backgroundColor = d.cg(t.dark ? NSColor(white: 0.22, alpha: 1) : .white)
      note.shadowColor = NSColor.black.cgColor
      note.shadowOpacity = 0.16
      note.shadowRadius = 8
      note.shadowOffset = CGSize(width: 0, height: 3 * TwinPreviewShadow.down)
      d.ink("page.ad.note.check", check, in: note, origin: CGPoint(x: 12, y: 15 - (check?.size.height ?? 0) / 2))
      d.ink("page.ad.note.label", label, in: note, origin: CGPoint(x: 12 + (check?.size.width ?? 0) + 6, y: 15 - (label?.size.height ?? 0) / 2))
      placeProbe(notePort, note.frame, area: area)
    } else {
      placeProbe(notePort, nil, area: area)
    }
  }

  /// Light only: the new page quieter, so the step's ring reads first.
  private func pageVeil(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    guard case .newPage = spec.page, spec.pageVeil > 0, !t.dark else { return }
    let clip = d.group("veil", in: veil.content, frame: Self.pageFrame)
    clip.masksToBounds = true
    clip.cornerRadius = 10
    clip.cornerCurve = .continuous
    let white = d.group("veil.white", in: clip, frame: CGRect(x: 0, y: 40, width: Self.pageFrame.width, height: Self.pageFrame.height - 40))
    d.layers.color(white, "backgroundColor", d.cg(NSColor.white.withAlphaComponent(spec.pageVeil)))
  }

  /// The rings around what the step sets up, each with its badge touching it (`Highlight.badgeCenter`): green once it
  /// landed, keeping its symbol (SignInAppPreview.swift's `highlights` and `PreviewHighlightRing`).
  private func highlights(_ d: TwinPreviewDraw, _ t: TwinPreviewTheme) {
    let root = marks.content
    for (i, highlight) in spec.highlights.enumerated() {
      let lineRoom = spec.lineRoom(for: highlight)
      let rect = highlight.rect(row: row, lineRoom: lineRoom)
      TwinPreviewHighlightRing.draw("ring.\(i)", in: root, frame: rect, cornerRadius: highlight.isWorkspaces ? 12 : 14,
                                    done: spec.checkBadges, d: d)
      guard spec.badges else { continue }
      let center = highlight.badgeCenter(row: row, lineRoom: lineRoom)
      let size = SetupPreviewSpec.Highlight.badgeSize
      let local = CGRect(x: 0, y: 0, width: size, height: size)
      let circle = CGPath(ellipseIn: local, transform: nil)
      let badge = d.shape("badge.\(i)", in: root, frame: CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size),
                          path: circle, fill: spec.checkBadges ? NSColor.systemGreen : TwinSetupColors.accent)
      badge.shadowPath = circle
      badge.shadowColor = NSColor.black.cgColor
      badge.shadowOpacity = 0.2
      badge.shadowRadius = 3
      badge.shadowOffset = CGSize(width: 0, height: TwinPreviewShadow.down)
      d.shape("badge.\(i).edge", in: badge, frame: local, path: CGPath(ellipseIn: local.insetBy(dx: 1, dy: 1), transform: nil), fill: nil,
              stroke: NSColor.white.withAlphaComponent(0.9), lineWidth: 2)
      d.ink("badge.\(i).glyph", d.symbol(highlight.badge, size: 13.5, weight: .heavy, color: spec.checkBadges ? NSColor.white : NSColor.staticBackground),
            in: badge, center: CGPoint(x: size / 2, y: size / 2))
    }
  }

  // MARK: The glass parts

  /// Lazy Search, the toast, macOS's prompt and the note while it asks: each a view at its scaled place, made, moved,
  /// or faded out and dropped as the spec says.
  private func placePanes(_ animation: Animation?) {
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let t = TwinPreviewTheme(dark: dark)
    let motion = AnimationPolicy.app(animation)

    // Dew's new page has nothing on it, as in the app (a search box drawn in its middle doesn't exist
    // there, and confused): no search bar.
    // Lazy Search over the whole window, sidebar and the step's marks too, where the app opens it
    // (`SetupPreviewSpec.lazySearchFrame`); the page's colour on its selected row.
    if case .lazySearch(let search) = spec.overlay {
      let view = lazySearch ?? insert(TwinPreviewLazySearch(app: app), above: marks, animation: motion)
      lazySearch = view
      view.frame = bounds
      view.update(search: search, theme: t, selection: accent(t), scale: scale, ink: inkScale, animation: motion)
    } else if let view = lazySearch {
      remove(view, animation: motion)
      lazySearch = nil
    }

    // A glass note over the top of the page ("Imported from Arc"): a capsule 48 pt high, centred on the page, 66 pt down.
    if let text = spec.toast {
      let pane = toast ?? insert(TwinPreviewGlassPane(), below: marks, animation: motion)
      toast = pane
      let check = TwinPreviewInk.symbol("checkmark.circle.fill", pointSize: 22, color: .systemGreen, appearance: appearance, scale: inkScale)
      let label = TwinPreviewInk.text(text, font: .systemFont(ofSize: 21, weight: .semibold), color: t.text, appearance: appearance, scale: inkScale)
      let width = 18 + (check?.size.width ?? 0) + 8 + (label?.size.width ?? 0) + 18
      pane.style(cornerRadius: 24, fill: (dark ? NSColor(white: 0.24, alpha: 1) : TwinPreviewTheme.paper).withAlphaComponent(dark ? 0.92 : 0.9),
                 shadow: TwinPreviewGlassPane.Shadow(opacity: 0.22, radius: 14, y: 5))
      pane.place(CGRect(x: Self.pageFrame.minX + (Self.pageFrame.width - width) / 2, y: 66, width: width, height: 48), scale: scale, animation: motion)
      pane.draw(ink: inkScale, appearance: appearance) { content, _ in
        var x: CGFloat = 18
        if let check {
          content.addSublayer(check.layer(origin: CGPoint(x: x, y: 24 - check.size.height / 2)))
          x += check.size.width + 8
        }
        if let label { content.addSublayer(label.layer(origin: CGPoint(x: x, y: 24 - label.size.height / 2))) }
      }
    } else if let pane = toast {
      remove(pane, animation: motion)
      toast = nil
    }

    // The Mac's Dock along the window's foot, Dew's icon in it as picked (Pick your icon).
    if case .dock(let icon) = spec.overlay {
      let view = dock ?? insert(TwinPreviewDock(), above: marks, animation: motion)
      dock = view
      view.frame = bounds
      view.update(icon: icon, scale: scale, ink: inkScale, animation: motion)
    } else if let view = dock {
      remove(view, animation: motion)
      dock = nil
    }

    // macOS's prompt over the whole window, in its corners.
    if case .defaultBrowserAlert(let current) = spec.overlay {
      let view = alert ?? insert(TwinDefaultBrowserAlert(app: app, current: current), above: marks, animation: motion)
      alert = view
      view.frame = bounds
      view.update(current: current, scale: scale, ink: inkScale, animation: motion)
    } else if let view = alert {
      remove(view, animation: motion)
      alert = nil
    }

  }

  /// While macOS's own prompt is up, "Answer macOS's prompt" over the window, dimmed (its own `.overlay { if … }`: faded
  /// in and out on the change's animation, whatever the window under it does).
  private func placeAsking(_ animation: Animation?) {
    let motion = AnimationPolicy.app(animation)
    if spec.overlay == .macOSAsking {
      let view = asking ?? insert(TwinMacOSAskingOverlay(), animation: motion)
      asking = view
      view.frame = bounds
      view.update(scale: scale, ink: inkScale)
    } else if let view = asking {
      remove(view, animation: motion)
      asking = nil
    }
  }

  /// `view` into the stack (SwiftUI's insertion: faded in on the change's animation).
  private func insert<V: NSView>(_ view: V, above: NSView? = nil, below: NSView? = nil, animation: Animation?) -> V {
    if let above { stage.addSubview(view, positioned: .above, relativeTo: above) } else if let below {
      stage.addSubview(view, positioned: .below, relativeTo: below)
    } else {
      addSubview(view)
    }
    if let animation, let layer = view.layer {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.opacity = 0
      CATransaction.commit()
      TwinLayerMotion.set(layer, "opacity", to: 1, animation: animation)
    }
    return view
  }

  /// SwiftUI's removal: faded out on the change's animation, then dropped.
  private func remove(_ view: NSView, animation: Animation?) {
    guard let animation, let layer = view.layer else { return view.removeFromSuperview() }
    TwinLayerMotion.set(layer, "opacity", to: 0, animation: animation)
    view.alphaValue = 0
    DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak view] in view?.removeFromSuperview() }
  }

  // MARK: The intro

  /// Each part as far in as the intro has brought it (`signInReveal`): only layer opacity, transform and blur change.
  private func applyReveal() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for target in targets {
      let state = reveal.state(target.part)
      let id = ObjectIdentifier(target.layer)
      guard applied[id] != state else { continue }
      applied[id] = state
      TwinSignInReveal.apply(state, to: target.layer)
    }
    CATransaction.commit()
  }
}

private extension SetupPreviewSpec {
  /// Every icon it shows (to follow the favicons' cache).
  var allIcons: [Icon] {
    var icons = applets.compactMap { $0 }
    func add(_ item: Item) {
      switch item {
      case .page(let icon, _, _, _, _): icons.append(icon)
      case .folder(_, _, let pages): pages.forEach(add)
      case .newPage: break
      }
    }
    items.forEach(add)
    if case .image(_, let icon, _) = page { icons.append(icon) }
    if case .lazySearch(let search) = overlay { icons.append(search.searchIcon) }
    return icons
  }
}

// MARK: - The window's parts

/// A page's row (SignInAppPreview.swift's `PreviewPageRow`): its 36 pt pill in a 40 pt row (embossed when selected), its
/// favicon, its title (15 pt, one line) and a lock. `iconX`: the favicon's centre from the pill's left edge (a page's
/// `Metrics.tabContentInset` + half a favicon; 20 in a folder's card). A subpage: the parent's dots, then its favicon
/// `Metrics.subTabIndent` further in.
@MainActor
enum TwinPreviewPageRow {
  static func draw(_ key: String, in parent: CALayer, frame: CGRect, theme t: TwinPreviewTheme, favicon: SetupPreviewSpec.Icon, title: String,
                   locked: Bool = false, selected: Bool = false, iconX: CGFloat = Metrics.tabContentInset + Metrics.faviconSize / 2,
                   child: Bool = false, selectedFill: NSColor, d: TwinPreviewDraw) {
    let pillHeight = Metrics.tabPillHeight
    let pill = d.group(key, in: parent, frame: CGRect(x: frame.minX, y: frame.minY + (frame.height - pillHeight) / 2, width: frame.width,
                                                      height: pillHeight))
    let width = frame.width
    let middle = pillHeight / 2
    let indent = child ? Metrics.subTabIndent : 0
    if selected { TwinPreviewEmbossed.draw("\(key).pill", in: pill, frame: CGRect(x: 0, y: 0, width: width, height: pillHeight), fill: selectedFill, d: d) }
    if child, let dots = d.text("⁚", size: 13, weight: .bold, color: t.muted) {
      d.ink("\(key).dots", dots, in: pill, origin: CGPoint(x: iconX - 3, y: middle - dots.size.height / 2))
    }
    let size = Metrics.faviconSize
    TwinPreviewFavicon.draw("\(key).icon", favicon, in: pill, origin: CGPoint(x: iconX + indent - size / 2, y: middle - size / 2), d: d)
    let x = iconX + indent + 17.5
    if let label = d.text(title, size: 15, color: t.text, maxWidth: max(0, width - x - (locked ? 34 : 10))) {
      d.ink("\(key).title", label, in: pill, origin: CGPoint(x: x, y: middle - label.size.height / 2))
    }
    if locked, let lock = d.symbol("lock.fill", size: 11, weight: .medium, color: t.muted) {
      d.ink("\(key).lock", lock, in: pill, origin: CGPoint(x: width - 14 - lock.size.width, y: middle - lock.size.height / 2))
    }
  }
}

/// A favicon in the preview, clipped as the sidebar clips them (SignInAppPreview.swift's `PreviewFavicon`): a bundled one
/// (`signin-fav-<name>`), a page's (the app's favicon cache, else Google's service for the site, as the sidebar's rows;
/// `app.fill` at 10 % while it's looked for, the Dew mark when it has none), or the Dew mark of the app icon pick
/// (`DewMarkImage`, in the preview's Light or Dark). Favicons that vanish on dark
/// glass (a dark mark on no plate) sit on a small white plate in dark, at 78 %.
@MainActor
enum TwinPreviewFavicon {
  private static let darkInk: Set<String> = ["verge", "perplexity", "x", "github", "notion"]

  static func needsPlate(_ icon: SetupPreviewSpec.Icon) -> Bool {
    switch icon {
    case .asset(let name): return darkInk.contains(name)
    case .site(let page, _): return SetupPreviewSpec.bundledFavicon(for: page).map(darkInk.contains) ?? false
    case .dew: return false
    }
  }

  /// The icons a `TwinPreviewWindow` build draws from (`TwinPreviewIcons`, read in its observation), set for the build's
  /// length: its parts and the panes it updates (Lazy Search's) never read the cache or the logo pick themselves.
  static var building: TwinPreviewIcons?

  /// What a site's icon shows now: its picture, still looked for, or none (the cache is observable: read in an observation,
  /// it follows the icon loading).
  static func siteIcon(page: URL?, favicon: URL?) -> FaviconLoader.RowIcon {
    FaviconLoader.shared.rowIcon(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: false)
  }

  @discardableResult
  static func draw(_ key: String, _ icon: SetupPreviewSpec.Icon, size: CGFloat = Metrics.faviconSize, in parent: CALayer, origin: CGPoint,
                   d: TwinPreviewDraw) -> CALayer {
    let plate = d.dark && needsPlate(icon)
    let box = d.group(key, in: parent, frame: CGRect(origin: origin, size: CGSize(width: size, height: size)))
    box.masksToBounds = true
    box.cornerRadius = Metrics.faviconCornerRadius * size / Metrics.faviconSize
    box.cornerCurve = .continuous
    d.layers.color(box, "backgroundColor", plate ? NSColor.white.cgColor : nil)
    let inner = plate ? size * 0.78 : size
    let points = CGSize(width: inner, height: inner)
    var opacity: CGFloat = 1
    let contents: CGImage?
    switch icon {
    case .asset(let name):
      let image = NSImage(named: "signin-fav-\(name)")
      contents = image.flatMap { TwinPreviewInk.asset("signin-fav-\(name)", image: $0, points: points, appearance: d.appearance, scale: d.ink) }
    case .dew:
      contents = dewMark(points: inner, d: d)
    case let .site(page, favicon):
      switch building.map({ $0.sites[icon] ?? .loading }) ?? siteIcon(page: page, favicon: favicon) {
      case .image(let image):
        contents = TwinPreviewInk.picture(image, points: points, appearance: d.appearance, scale: d.ink)
      case .loading:
        opacity = 0.1
        contents = TwinSymbols.image("app.fill", pointSize: inner, color: .labelColor, appearance: d.appearance, scale: d.ink)?.image
      case .none:
        contents = dewMark(points: inner, d: d)
      }
    }
    let picture = d.layers.layer("\(key).image", in: box, frame: CGRect(x: (size - inner) / 2, y: (size - inner) / 2, width: inner, height: inner),
                                 opacity: opacity) { TwinStillLayer() }
    d.layers.contents(picture, contents)
    picture.contentsGravity = .resize
    picture.minificationFilter = .trilinear
    return box
  }

  /// The Dew mark of the app icon pick (`DewMarkImage`), in the preview's own Light or Dark.
  static func dewMark(points: CGFloat, d: TwinPreviewDraw) -> CGImage? {
    let logo = building?.logo ?? TwinPreviewIcons.Logo.now
    return TwinDewMark.image(points: points, icon: logo.choice, appearance: d.appearance, scale: d.ink)
  }
}

/// What the preview's icons show, read in `TwinPreviewWindow`'s observation and kept: each site icon's
/// state from the favicon cache (its picture, still looked for: the `app.fill` stand-in, or none: the Dew mark) and the app
/// icon pick, whose Dew mark stands for Dew.
struct TwinPreviewIcons: Equatable {
  var sites: [SetupPreviewSpec.Icon: FaviconLoader.RowIcon] = [:]
  var logo = Logo()

  struct Logo: Equatable {
    var choice = "dew"
    var macDark = false

    @MainActor static var now: Logo {
      let icons = AppIconController.shared
      return Logo(choice: icons.choice.rawValue, macDark: icons.macDark)
    }
  }

  /// Reads them now (inside an observation, it follows the cache and the pick).
  @MainActor static func read(_ shown: [SetupPreviewSpec.Icon]) -> TwinPreviewIcons {
    var icons = TwinPreviewIcons(logo: .now)
    for icon in shown {
      guard case let .site(page, favicon) = icon else { continue }
      icons.sites[icon] = TwinPreviewFavicon.siteIcon(page: page, favicon: favicon)
    }
    return icons
  }
}

/// The selected page and the applet tiles (SignInAppPreview.swift's `PreviewEmbossed`): the fill, light just inside the
/// top edge (white 55 % fading out by the middle, 1 pt), a shadow past the bottom and right edges (black 14 %, r1.5,
/// 0.5 right and 1 down).
@MainActor
enum TwinPreviewEmbossed {
  static func draw(_ key: String, in parent: CALayer, frame: CGRect, fill: NSColor, cornerRadius: CGFloat = Metrics.tabRowCornerRadius,
                   d: TwinPreviewDraw) {
    let local = CGRect(origin: .zero, size: frame.size)
    let path = TwinShapes.continuous(local, radius: cornerRadius)
    let body = d.shape(key, in: parent, frame: frame, path: path, fill: fill)
    body.shadowPath = path
    body.shadowColor = NSColor.black.cgColor
    body.shadowOpacity = 0.14
    body.shadowRadius = 1.5
    body.shadowOffset = CGSize(width: 0.5, height: TwinPreviewShadow.down)
    let light = TwinPreviewStroke.gradient("\(key).light", in: body, frame: local, cornerRadius: cornerRadius, lineWidth: 1,
                                           colors: [NSColor.white.withAlphaComponent(0.55), NSColor.white.withAlphaComponent(0)], d: d)
    light.startPoint = CGPoint(x: 0.5, y: 0)
    light.endPoint = CGPoint(x: 0.5, y: 0.5)
  }
}

/// An applet tile's chip in the applets' emboss (SignInAppPreview.swift's `.fill(…).embossed()`, Embossed.swift's
/// `EmbossedEdges`): the shadow outside the shape only (black 11.5 % light / 45 % dark, blur 1.5, 0.75 right and 1.25
/// down), the fill, and the light inside the edge, the shadow and the light as `TwinEmboss`'s baked pictures at the
/// picture's ink scale. A layer shadow under the translucent chip (42 % white) showed through it, greyer on screen than
/// in the theme cards' stills (`render(in:)` blurs a shadow in device pixels, unscaled), so their live copy and still
/// parted (19–20 % of Light's, Magic's and Personal's pixels).
@MainActor
enum TwinPreviewAppletEmboss {
  static func draw(_ key: String, in parent: CALayer, frame: CGRect, fill: NSColor, cornerRadius: CGFloat = Metrics.tabRowCornerRadius,
                   d: TwinPreviewDraw) {
    let reach = TwinEmboss.reach
    if let image = TwinEmboss.shadowImage(size: frame.size, cornerRadius: cornerRadius, dark: d.dark, scale: d.ink) {
      picture("\(key).shadow", image, in: parent,
              origin: CGPoint(x: frame.minX - reach, y: frame.minY - reach), scale: d.ink, d: d)
    }
    d.shape("\(key).chip", in: parent, frame: frame, path: TwinShapes.continuous(CGRect(origin: .zero, size: frame.size), radius: cornerRadius),
            fill: fill)
    if let image = TwinEmboss.lightImage(size: frame.size, cornerRadius: cornerRadius, dark: d.dark, scale: d.ink) {
      picture("\(key).light", image, in: parent, origin: frame.origin, scale: d.ink, d: d)
    }
  }

  private static func picture(_ key: String, _ image: CGImage, in parent: CALayer, origin: CGPoint, scale: CGFloat, d: TwinPreviewDraw) {
    let size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
    let layer = d.layers.layer(key, in: parent, frame: CGRect(origin: origin, size: size)) { TwinStillLayer() }
    d.layers.contents(layer, image)
    layer.contentsScale = scale
    layer.contentsGravity = .resize
  }
}

/// A folder's card, very slightly carved in (SignInAppPreview.swift's `PreviewCarvedCard`, the emboss turned inside out):
/// a soft shadow just inside its top and left edges (a 3 pt black line on the edge, 55 % dark / 13 % light, blurred 1.6,
/// moved 0.6 right and 1.1 down, inside the shape only), and a thin light just inside its bottom edge (0.75 pt, white
/// from nothing at the middle to 9 % dark / 60 % light at the bottom).
@MainActor
enum TwinPreviewCarvedCard {
  static func draw(_ key: String, in parent: CALayer, frame: CGRect, fill: NSColor, cornerRadius: CGFloat, d: TwinPreviewDraw) {
    let local = CGRect(origin: .zero, size: frame.size)
    let path = TwinShapes.continuous(local, radius: cornerRadius)
    let body = d.shape(key, in: parent, frame: frame, path: path, fill: fill)
    let inner: CALayer = d.layers.layer("\(key).inner", in: body, frame: local) { () -> CALayer in
      let layer = TwinStillLayer()
      layer.mask = TwinStillShapeLayer()
      return layer
    }
    if let mask = inner.mask as? CAShapeLayer {
      mask.frame = local
      mask.path = path
      mask.fillColor = NSColor.black.cgColor
    }
    let line = d.shape("\(key).inner.line", in: inner, frame: local, path: TwinShapes.continuous(local.offsetBy(dx: 0.6, dy: 1.1), radius: cornerRadius),
                       fill: nil, stroke: NSColor.black.withAlphaComponent(d.dark ? 0.55 : 0.13), lineWidth: 3)
    if line.filters == nil { line.filters = TwinPreviewInk.blur(1.6).map { [$0] } }
    let rim = TwinPreviewStroke.gradient("\(key).rim", in: body, frame: local, cornerRadius: cornerRadius, lineWidth: 0.75,
                                         colors: [NSColor.white.withAlphaComponent(0), NSColor.white.withAlphaComponent(d.dark ? 0.09 : 0.6)], d: d)
    rim.startPoint = CGPoint(x: 0.5, y: 0.5)
    rim.endPoint = CGPoint(x: 0.5, y: 1)
  }
}

/// SwiftUI's `strokeBorder(LinearGradient(…), lineWidth:)`: a gradient seen through the line just inside a rounded rect.
@MainActor
enum TwinPreviewStroke {
  static func gradient(_ key: String, in parent: CALayer, frame: CGRect, cornerRadius: CGFloat, lineWidth: CGFloat, colors: [NSColor],
                       d: TwinPreviewDraw) -> CAGradientLayer {
    let layer: CAGradientLayer = d.layers.layer(key, in: parent, frame: frame) { () -> CAGradientLayer in
      let gradient = TwinStillGradientLayer()
      let mask = TwinStillShapeLayer()
      mask.fillColor = nil
      mask.strokeColor = NSColor.black.cgColor
      gradient.mask = mask
      return gradient
    }
    layer.colors = colors.map { d.cg($0) }
    if let mask = layer.mask as? CAShapeLayer {
      let local = CGRect(origin: .zero, size: frame.size)
      mask.frame = local
      mask.lineWidth = lineWidth
      mask.path = TwinShapes.continuous(local.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), radius: max(0, cornerRadius - lineWidth / 2))
    }
    return layer
  }
}

/// The ring around what a setup step sets up (SignInAppPreview.swift's `PreviewHighlightRing`): a soft glow (its colour
/// at 30 %, r6) and a 1.5 pt line inside the shape, the brand's mandarin (green once it landed). In dark, brighter and
/// solid: at 65 % the orange went amber-brown and the green olive on the dark sidebar.
@MainActor
enum TwinPreviewHighlightRing {
  static let doneColor = NSColor(srgbRed: 0.2, green: 0.78, blue: 0.35, alpha: 1)

  static func draw(_ key: String, in parent: CALayer, frame: CGRect, cornerRadius: CGFloat = 14, done: Bool = false, d: TwinPreviewDraw) {
    let color = done ? doneColor : TwinSetupColors.accent
    let local = CGRect(origin: .zero, size: frame.size)
    let ring = d.shape(key, in: parent, frame: frame, path: TwinShapes.continuous(local.insetBy(dx: 0.75, dy: 0.75), radius: max(0, cornerRadius - 0.75)),
                       fill: nil, stroke: color.opacity(d.dark ? 1 : 0.65), lineWidth: 1.5)
    d.layers.color(ring, "shadowColor", d.cg(color.opacity(0.3)))
    ring.shadowOpacity = 1
    ring.shadowRadius = 6
    ring.shadowOffset = .zero
  }
}

/// A workspace's icon (SignInAppPreview.swift's `PreviewWorkspaceIcon`): an SF Symbol's name at 80 % of the size, or an
/// emoji at the size.
@MainActor
enum TwinPreviewWorkspaceIcon {
  static func drawn(_ icon: String, size: CGFloat = 21, color: NSColor, d: TwinPreviewDraw) -> TwinPreviewInk.Drawn? {
    if icon.unicodeScalars.allSatisfy({ $0.isASCII }), NSImage(systemSymbolName: icon, accessibilityDescription: nil) != nil {
      return d.symbol(icon, size: size * 0.8, color: color)
    }
    return d.text(icon, size: size, color: color)
  }
}

/// Dew's new page in the preview (SignInAppPreview.swift's `PreviewNewPage`): today's gradient (the new page's own,
/// `NewPageBackdrop.pick(on:)` in the preview's appearance, drawn as `NewPageBackdropView`: 33 samples so it mixes in sRGB
/// like CSS), nothing over it. It never touches the palette (the real
/// new page, `TwinNewPage`, gives it its wallpaper's colours).
@MainActor
enum TwinPreviewNewPage {
  static func paint(_ gradient: CAGradientLayer, look: NewPageBackdrop.Look, size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    let count = 33
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    gradient.colors = (0..<count).map { index -> CGColor in
      let c = look.color(at: Double(index) / Double(count - 1))
      return CGColor(colorSpace: space, components: [CGFloat(c.r), CGFloat(c.g), CGFloat(c.b), CGFloat(c.a)]) ?? CGColor(gray: 0, alpha: 1)
    }
    gradient.locations = (0..<count).map { NSNumber(value: Double($0) / Double(count - 1)) }
    switch look.shape {
    case .linear(let degrees):
      let (ray, length) = NewPageBackdrop.Look.ray(degrees: degrees, in: size)
      let half = CGVector(dx: ray.dx * length / 2, dy: ray.dy * length / 2)
      gradient.type = .axial
      gradient.startPoint = CGPoint(x: (size.width / 2 - half.dx) / size.width, y: (size.height / 2 - half.dy) / size.height)
      gradient.endPoint = CGPoint(x: (size.width / 2 + half.dx) / size.width, y: (size.height / 2 + half.dy) / size.height)
    case let .radial(center, radii):
      gradient.type = .radial
      gradient.startPoint = center
      gradient.endPoint = CGPoint(x: center.x + radii.width, y: center.y + radii.height)
    }
  }
}

/// The preview's New Page backdrop on the public route: `TwinNewPage`'s public picture (the twin's Metal shader doing
/// RenderBox's arithmetic, `TwinGradientMetal`; the CPU only for a shape it doesn't port) for the page's frame at the
/// preview's pixel scale. Like SwiftUI's drawing layer it's never opaque and its picture is pinned top-left; it's drawn
/// again only when the fill, the size or the scale changes (each step of the setup builds the picture again).
@MainActor
final class TwinPreviewPublicGradient: TwinStillLayer {
  private var drawn: (fill: TwinSwiftUIGradient.Fill, pixels: Int, height: Int, scale: CGFloat)?

  static func make() -> TwinPreviewPublicGradient {
    TwinGradientMetal.warmUp()
    let layer = TwinPreviewPublicGradient()
    layer.isOpaque = false
    layer.contentsGravity = .topLeft
    layer.masksToBounds = true
    return layer
  }

  func show(_ fill: TwinSwiftUIGradient.Fill, size: CGSize, scale: CGFloat) {
    guard size.width > 0, size.height > 0 else { return }
    let pixels = (width: Int((size.width * scale).rounded(.up)), height: Int((size.height * scale).rounded(.up)))
    if let drawn, drawn.fill == fill, drawn.pixels == pixels.width, drawn.height == pixels.height, drawn.scale == scale { return }
    TwinGradientPath.draw(pixels) {
      if let out = TwinGradientMetal.render(fill, pixels: pixels, scale: scale) {
        contents = out.surface
        return "metal"
      }
      contents = TwinPublicGradient.image(fill, pixels: pixels, scale: scale)
      return "cpu"
    }
    contentsScale = scale
    drawn = (fill, pixels.width, pixels.height, scale)
  }
}

// MARK: - The kit the picture is drawn with

/// A flipped, layer-backed view (its sublayers top-down).
@MainActor
final class TwinPreviewFlipped: NSView {
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// An old copy of the window fading out in a blur swap (`TwinPreviewWindow.swapBlur`): its bitmap on a layer of its own
/// (AppKit owns the view's own layer's contents), the blur, if any, on the view's layer.
@MainActor
final class TwinPreviewGhost: NSView {
  private let picture = TwinStillLayer()

  init(image: CGImage) {
    super.init(frame: .zero)
    wantsLayer = true
    layerUsesCoreImageFilters = true
    picture.contents = image
    picture.contentsGravity = .resize
    layer?.addSublayer(picture)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    picture.frame = bounds
  }
}

/// A layer tree in the window's points, scaled to the view (SwiftUI's `scaleEffect(_, anchor: .topLeading)`): `content`
/// holds it, its top left at the view's.
@MainActor
final class TwinPreviewCanvas: NSView {
  let content = TwinStillLayer()
  var scale: CGFloat = 1 { didSet { if scale != oldValue { needsLayout = true } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerUsesCoreImageFilters = true
    content.anchorPoint = .zero
    layer?.addSublayer(content)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let s = max(0.0001, scale)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    content.bounds = CGRect(x: 0, y: 0, width: bounds.width / s, height: bounds.height / s)
    content.position = .zero
    content.transform = CATransform3DMakeScale(s, s, 1)
    CATransaction.commit()
  }
}

/// A glass shape inside the picture (`shape.fill(color).liquidGlass(in: shape).shadow(…)`): our glass, the fill over it,
/// and what it shows above the fill (`draw`, in its own window points); before macOS 26 the fill alone. Sizes are the
/// window's, scaled by `place`.
///
/// The shadow, as SwiftUI casts it: `.shadow` on a view that isn't a compositing group reaches each layer under it on
/// its own (a probe of today's Lazy Search panel on macOS 27). The glass's platform view casts the colour as given
/// (here `shadowLayer`, under the glass); the fill's layer casts it times the fill's alpha, from its own see-through
/// fill, so Core Animation takes that alpha off again, and it lies over the glass, under the fill. The fill is therefore
/// a layer of its own over the glass, not the glass's content. (The edge line's shadow, a hundredth as strong, is left
/// out.) With `glass: false` only the fill casts.
@MainActor
final class TwinPreviewGlassPane: NSView {
  /// `TwinPreviewFlipped`'s face (flipped, no hits) for the fill over the glass.
  private final class Fill: TwinGlassFillView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  struct Shadow: Equatable {
    var opacity: Float
    var radius: CGFloat
    var y: CGFloat
  }

  private let shadowView = TwinPreviewFlipped()
  private let shadowLayer = TwinStillLayer()
  private var glass: NSView?
  /// The fill over the glass, casting its own shadow: a `TwinGlassFillView`, so a theme switch changes it at once.
  private let fill = Fill()
  let canvas = TwinPreviewCanvas()
  private var cornerRadius: CGFloat = 0
  private var fillColor: NSColor = .clear
  private var paneShadow: Shadow?
  private var scale: CGFloat = 1

  /// `glass: false`: the fill alone, drawn (the Dock's name label).
  init(glass: Bool = true) {
    super.init(frame: .zero)
    wantsLayer = true
    shadowView.wantsLayer = true
    shadowView.layer?.addSublayer(shadowLayer)
    addSubview(shadowView)
    fill.wantsLayer = true
    if glass, #available(macOS 26, *) {
      let view = TwinGlassView()
      addSubview(view)
      self.glass = view
    }
    addSubview(fill)
    addSubview(canvas)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Its shape (`cornerRadius` in window points), the fill in the glass, and the shadow (window points too).
  func style(cornerRadius: CGFloat, fill color: NSColor, shadow: Shadow?) {
    self.cornerRadius = cornerRadius
    fillColor = color
    self.paneShadow = shadow
    needsLayout = true
  }

  /// At `rect` (window points) in the picture drawn at `scale`, moved on `animation`.
  func place(_ rect: CGRect, scale: CGFloat, animation: Animation?) {
    self.scale = scale
    canvas.scale = scale
    let target = CGRect(x: rect.minX * scale, y: rect.minY * scale, width: rect.width * scale, height: rect.height * scale)
    if frame == .zero { frame = target } else { TwinLayerMotion.set(self, frame: target, animation: animation) }
    needsLayout = true
  }

  /// What it shows over its fill, drawn afresh (`content` in window points, `ink` pixels per point).
  func draw(ink: CGFloat, appearance: NSAppearance, _ body: (CALayer, CGFloat) -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    canvas.content.sublayers = nil
    body(canvas.content, ink)
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let radius = min(cornerRadius * scale, min(bounds.width, bounds.height) / 2)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shadowView.frame = bounds
    shadowLayer.frame = bounds
    if let shadow = paneShadow, glass != nil {
      shadowLayer.shadowPath = TwinShapes.continuous(bounds, radius: radius)
      shadowLayer.shadowColor = NSColor.black.cgColor
      shadowLayer.shadowOpacity = shadow.opacity
      shadowLayer.shadowRadius = shadow.radius * scale
      shadowLayer.shadowOffset = CGSize(width: 0, height: shadow.y * scale * TwinPreviewShadow.down)
    } else {
      shadowLayer.shadowOpacity = 0
    }
    if #available(macOS 26, *), let glass = glass as? TwinGlassView {
      glass.frame = bounds
      glass.cornerRadius = radius
    }
    fill.frame = bounds
    let fillCG = fillColor.cgColor(in: appearance)
    fill.layer?.backgroundColor = fillCG
    fill.layer?.cornerRadius = radius
    fill.layer?.cornerCurve = .continuous
    fill.layer?.masksToBounds = false
    if let shadow = paneShadow, let layer = fill.layer {
      // SwiftUI's colour for the fill's own shadow: the shadow's black at its opacity times the fill's alpha.
      layer.shadowColor = NSColor.black.withAlphaComponent(CGFloat(shadow.opacity) * fillCG.alpha).cgColor
      layer.shadowOpacity = 1
      layer.shadowRadius = shadow.radius * scale
      layer.shadowOffset = CGSize(width: 0, height: shadow.y * scale * TwinPreviewShadow.down)
      layer.shadowPath = nil
    } else {
      fill.layer?.shadowOpacity = 0
    }
    canvas.frame = bounds
    CATransaction.commit()
  }
}

/// The picture's layers by identity (SwiftUI's view identity, in Core Animation): each build names every layer it shows;
/// a layer seen before is moved and recoloured on the change's animation, a new one fades in on it, and one the build no
/// longer names fades out and goes (`end`). Paths and colours change on the animation too; text and images crossfade on
/// it (SwiftUI's default content transition, `.opacity`). The first build draws everything in place. Each layer's z order
/// is its build order.
@MainActor
final class TwinPreviewLayers {
  private var layers: [String: CALayer] = [:]
  private var touched: Set<String> = []
  private var fresh: Set<ObjectIdentifier> = []
  private var leaving: [ObjectIdentifier: CALayer] = [:]
  private var order: CGFloat = 0
  private var hasBuilt = false
  private(set) var animation: Animation?

  /// Starts a build under `animation` (none on the first).
  func begin(_ animation: Animation?) {
    self.animation = hasBuilt ? AnimationPolicy.app(animation) : nil
    touched = []
    fresh = []
    order = 0
    CATransaction.begin()
    CATransaction.setDisableActions(true)
  }

  /// Ends it: what it didn't name goes (a layer whose parent goes too goes with it).
  func end() {
    let gone = layers.filter { !touched.contains($0.key) }
    let goneIDs = Set(gone.values.map { ObjectIdentifier($0) })
    for (key, layer) in gone {
      layers[key] = nil
      if let parent = layer.superlayer, goneIDs.contains(ObjectIdentifier(parent)) { continue }
      drop(layer)
    }
    hasBuilt = true
    CATransaction.commit()
  }

  /// The layer named `key` in `parent` at `frame` (the parent's points) and `opacity`: made by `make` the first time.
  @discardableResult
  func layer<L: CALayer>(_ key: String, in parent: CALayer, frame: CGRect, opacity: CGFloat = 1, _ make: () -> L) -> L {
    touched.insert(key)
    order += 1
    if let existing = layers[key] as? L, existing.superlayer === parent {
      TwinLayerMotion.set(existing, frame: frame, animation: animation)
      existing.zPosition = order
      // Unchanged: a fade under way goes on (an update that changes nothing never cuts a motion short).
      if existing.opacity != Float(opacity) { TwinLayerMotion.set(existing, "opacity", to: opacity, animation: animation) }
      return existing
    }
    if let old = layers[key] { drop(old) }
    let made = make()
    made.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    made.bounds = CGRect(origin: .zero, size: frame.size)
    made.position = CGPoint(x: frame.midX, y: frame.midY)
    made.zPosition = order
    made.opacity = animation == nil ? Float(opacity) : 0
    parent.addSublayer(made)
    layers[key] = made
    fresh.insert(ObjectIdentifier(made))
    if animation != nil { TwinLayerMotion.set(made, "opacity", to: opacity, animation: animation) }
    return made
  }

  /// A colour property (`backgroundColor`, `fillColor`, `strokeColor`, `shadowColor`), on the animation once it's shown.
  func color(_ layer: CALayer, _ keyPath: String, _ color: CGColor?) {
    let value = color ?? CGColor.clear
    if let old = layer.value(forKeyPath: keyPath), CFEqual(old as AnyObject, value) { return }
    if animation == nil || fresh.contains(ObjectIdentifier(layer)) {
      layer.setValue(value, forKeyPath: keyPath)
      layer.removeAnimation(forKey: "twin.\(keyPath)")
      return
    }
    TwinLayerMotion.replace(layer, keyPath, to: value, animation: animation)
  }

  /// A layer's picture (text, a glyph, an image), crossfaded on the animation once it's shown (a `Text` or `Image` that
  /// changes under an animation fades from the old to the new, SwiftUI's default `.opacity` content transition).
  func contents(_ layer: CALayer, _ image: CGImage?) {
    let old = layer.contents
    if let old, let image, (old as AnyObject) === image { return }
    if old == nil, image == nil { return }
    guard let image, old != nil, animation != nil, !fresh.contains(ObjectIdentifier(layer)) else {
      layer.contents = image
      layer.removeAnimation(forKey: "twin.contents")
      return
    }
    TwinLayerMotion.replace(layer, "contents", to: image, animation: animation)
  }

  /// A shape's path, on the animation once it's shown.
  func path(_ shape: CAShapeLayer, _ path: CGPath) {
    if let old = shape.path, old == path { return }
    if animation == nil || fresh.contains(ObjectIdentifier(shape)) {
      shape.path = path
      shape.removeAnimation(forKey: "twin.path")
      return
    }
    TwinLayerMotion.set(shape, path: path, animation: animation)
  }

  /// Out: faded on the animation, then removed.
  private func drop(_ layer: CALayer) {
    guard let animation else { return layer.removeFromSuperlayer() }
    TwinLayerMotion.set(layer, "opacity", to: 0, animation: animation)
    let id = ObjectIdentifier(layer)
    leaving[id] = layer
    DispatchQueue.main.asyncAfter(deadline: .now() + animation.duration) { [weak self] in
      guard let self, let layer = self.leaving.removeValue(forKey: id) else { return }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.removeFromSuperlayer()
      CATransaction.commit()
    }
  }
}

/// How a build draws (the appearance, the raster scale), with the shapes it's made of, by name (`TwinPreviewLayers`).
@MainActor
struct TwinPreviewDraw {
  let layers: TwinPreviewLayers
  let appearance: NSAppearance
  let dark: Bool
  /// Pixels per window point.
  let ink: CGFloat

  func cg(_ color: NSColor) -> CGColor { color.cgColor(in: appearance) }

  @discardableResult
  func group(_ key: String, in parent: CALayer, frame: CGRect, opacity: CGFloat = 1) -> CALayer {
    layers.layer(key, in: parent, frame: frame, opacity: opacity) { TwinStillLayer() }
  }

  @discardableResult
  func shape(_ key: String, in parent: CALayer, frame: CGRect, path: CGPath, fill: NSColor?, stroke: NSColor? = nil, lineWidth: CGFloat = 0,
             opacity: CGFloat = 1) -> CAShapeLayer {
    let shape: CAShapeLayer = layers.layer(key, in: parent, frame: frame, opacity: opacity) { TwinStillShapeLayer() }
    layers.path(shape, path)
    layers.color(shape, "fillColor", fill.map { cg($0) })
    layers.color(shape, "strokeColor", stroke.map { cg($0) })
    shape.lineWidth = lineWidth
    return shape
  }

  /// Text or a glyph in a layer of its own, its top left at `origin`.
  @discardableResult
  func ink(_ key: String, _ drawn: TwinPreviewInk.Drawn?, in parent: CALayer, origin: CGPoint, opacity: CGFloat = 1) -> CALayer? {
    guard let drawn else { return nil }
    let layer = layers.layer(key, in: parent, frame: CGRect(origin: origin, size: drawn.size), opacity: opacity) { TwinStillLayer() }
    layers.contents(layer, drawn.image)
    layer.contentsScale = drawn.scale
    // Unscaled while a change moves its frame (the old text and the new crossfade in place, as SwiftUI's).
    layer.contentsGravity = .center
    return layer
  }

  /// The same, centred on `center`.
  @discardableResult
  func ink(_ key: String, _ drawn: TwinPreviewInk.Drawn?, in parent: CALayer, center: CGPoint, opacity: CGFloat = 1) -> CALayer? {
    guard let drawn else { return nil }
    return ink(key, drawn, in: parent, origin: CGPoint(x: center.x - drawn.size.width / 2, y: center.y - drawn.size.height / 2), opacity: opacity)
  }

  /// `Text` in the system font, one line, truncated at `maxWidth`.
  func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
            maxWidth: CGFloat = .greatestFiniteMagnitude) -> TwinPreviewInk.Drawn? {
    TwinPreviewInk.text(string, font: .systemFont(ofSize: size, weight: weight), color: color, maxWidth: maxWidth, appearance: appearance, scale: ink)
  }

  /// `Image(systemName:)` at `.font(.system(size:weight:))`.
  func symbol(_ name: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> TwinPreviewInk.Drawn? {
    TwinPreviewInk.symbol(name, pointSize: size, weight: weight, color: color, appearance: appearance, scale: ink)
  }
}

/// Text, SF Symbols and pictures as layer contents for the picture, rasterised at its scale (`ink` pixels per window
/// point, so text drawn small stays sharp as SwiftUI's does under `scaleEffect`), each cached.
@MainActor
enum TwinPreviewInk {
  struct Drawn {
    let image: CGImage
    /// In window points.
    let size: CGSize
    let scale: CGFloat

    /// A layer showing it, its top left at `origin`.
    func layer(origin: CGPoint) -> CALayer {
      let layer = TwinStillLayer()
      layer.frame = CGRect(origin: origin, size: size)
      layer.contents = image
      layer.contentsScale = scale
      layer.contentsGravity = .center
      return layer
    }
  }

  private static var texts: [String: Drawn] = [:]
  private static var assets: [String: CGImage] = [:]

  /// `string` in `font` and `color` as `appearance` draws it: one line truncated at `maxWidth` (`lineLimit(1)`), or
  /// wrapped to it (`multiline`).
  static func text(_ string: String, font: NSFont, color: NSColor, maxWidth: CGFloat = .greatestFiniteMagnitude, multiline: Bool = false,
                   alignment: NSTextAlignment = .left, appearance: NSAppearance, scale: CGFloat) -> Drawn? {
    guard !string.isEmpty, maxWidth > 0 else { return nil }
    var resolved = color
    appearance.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.extendedSRGB) ?? color }
    let key = "\(string)|\(font.fontName)|\(font.pointSize)|\(resolved.redComponent),\(resolved.greenComponent),\(resolved.blueComponent),"
      + "\(resolved.alphaComponent)|\(maxWidth)|\(multiline)|\(alignment.rawValue)|\(scale)|\(appearance.name.rawValue)"
    if let hit = texts[key] { return hit }
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    paragraph.lineBreakMode = multiline ? .byWordWrapping : .byTruncatingTail
    let attributed = NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: resolved, .paragraphStyle: paragraph])
    let size: CGSize
    if multiline {
      let rect = attributed.boundingRect(with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
      size = CGSize(width: min(maxWidth, ceil(rect.width)), height: ceil(rect.height))
    } else {
      let natural = attributed.size()
      size = CGSize(width: min(maxWidth, ceil(natural.width)), height: ceil(natural.height))
    }
    guard let image = TwinRaster.draw(size: size, scale: scale, appearance: appearance, {
      attributed.draw(in: CGRect(origin: .zero, size: size))
    }) else { return nil }
    if texts.count > 600 { texts.removeAll() }
    let drawn = Drawn(image: image, size: size, scale: scale)
    texts[key] = drawn
    return drawn
  }

  static func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, appearance: NSAppearance,
                     scale: CGFloat) -> Drawn? {
    guard let rendered = TwinSymbols.image(name, pointSize: pointSize, weight: weight, color: color, appearance: appearance, scale: scale) else {
      return nil
    }
    return Drawn(image: rendered.image, size: rendered.size, scale: rendered.scale)
  }

  /// A picture for `points` at `scale`, as `appearance` draws it (an asset's dark variant in dark): drawn at that many
  /// pixels with high-quality interpolation, as `Image(...).resizable().interpolation(.high)` draws it, so a small icon
  /// keeps its marks. (The image's own bitmap shrunk by the layer's trilinear filter averaged thin marks away in the look
  /// thumbnails, about 10 px: Spotify's bars, ChatGPT's knot came out as plain dots.)
  static func picture(_ image: NSImage, points: CGSize, appearance: NSAppearance, scale: CGFloat) -> CGImage? {
    TwinRaster.draw(size: points, scale: scale, appearance: appearance) {
      NSGraphicsContext.current?.imageInterpolation = .high
      image.draw(in: CGRect(origin: .zero, size: points), from: .zero, operation: .sourceOver, fraction: 1)
    }
  }

  /// The bundled picture `name` (cached by size, scale and appearance).
  static func asset(_ name: String, image: NSImage, points: CGSize, appearance: NSAppearance, scale: CGFloat) -> CGImage? {
    let key = "\(name)|\(points.width)x\(points.height)|\(scale)|\(appearance.name.rawValue)"
    if let hit = assets[key] { return hit }
    let cg = picture(image, points: points, appearance: appearance, scale: scale)
    if assets.count > 300 { assets.removeAll() }
    assets[key] = cg
    return cg
  }

  /// SwiftUI's `.blur(radius:)`: Core Image's Gaussian with the same radius.
  static func blur(_ radius: CGFloat) -> CIFilter? {
    CIFilter(name: "CIGaussianBlur", parameters: [kCIInputRadiusKey: radius])
  }
}
