import AppKit
import CoreImage
import DewCore
import ImageIO
import Metal
import Observation
import QuartzCore
import UniformTypeIdentifiers
import os

// The sign-in card's first-launch intro (Onboarding/Intro/SignInIntro.swift and the card's side of it in
// Account/SignInCard.swift, in AppKit). The glass intro itself (`GlassIntro`, `SignInIntroShader`, `FirstLaunchIntro`,
// `IntroTiming`, `IntroStage`) is shared and runs as today; this is what drives the card from its clock: the model the
// card's views read (`TwinSignInIntroModel`, today's environment `signInReveal`), the reveal they take
// (`TwinSignInReveal`: only layer opacity, transforms, shadows, masks and filters, so a 60/120 Hz frame never lays out),
// the card's glass in the intro, Get started, the shadow window, and the intro's controller.

// MARK: - The card's moment

/// How far the card has come in (SignInCard.swift's `SignInCardReveal`): the intro's moment, one clock for every part. At
/// rest (no intro, or once it's over) everything is in place.
struct TwinSignInCardReveal: Equatable {
  var frame = IntroFrame.settled

  static let shown = TwinSignInCardReveal()

  var isComplete: Bool { frame.isFinished }

  /// `part` at this moment.
  func state(_ part: IntroPart) -> IntroRevealState {
    isComplete ? .shown : IntroTiming.current.state(part, at: frame.signTime)
  }
}

/// The name or the line written large on the ripple's glass (SignInCard.swift's `SignInIntroWord`).
enum TwinSignInIntroWord { case name, title }

/// The sign-in card's moment in the intro, for its views (SignInIntro.swift's `SignInIntroModel`; `AppState.signInIntro`).
@MainActor
@Observable
final class TwinSignInIntroModel {
  var reveal = TwinSignInCardReveal(frame: .hidden)
  /// Get started, pressed: the welcome plays on to the sign-in.
  @ObservationIgnored var resume: (() -> Void)?
  /// The ring wiping the glass's dew, in the card's points: when it starts (the story's seconds), how fast it grows (a
  /// second) and its soft edge; nil: none.
  @ObservationIgnored var ring: (start: Double, speed: Double, soft: Double)?
}

extension AppState {
  /// `signInIntro` as the twin's model. NotBuiltYet.swift's `SignInIntroModel` is an empty stand-in until it becomes
  /// a typealias of `TwinSignInIntroModel`; until then this reads nil and a set clears it (the intro plays without the
  /// card following it), and after it the casts are the identity.
  var twinSignInIntro: TwinSignInIntroModel? {
    get { signInIntro.flatMap { ($0 as AnyObject) as? TwinSignInIntroModel } }
    set { signInIntro = newValue.flatMap { ($0 as AnyObject) as? SignInIntroModel } }
  }
}

/// The card's views under the intro's clock (SignInIntro.swift's `SignInIntroScope`, which put the moment in the
/// environment): calls `changed` now and on each change of the intro playing (`app.signInIntro`) or its moment, with
/// `.shown` when none plays. Only the views that keep one redraw on each frame. `cancel` when the view goes.
@MainActor
final class TwinSignInIntroScope {
  private var observation: TwinObservation?

  init(app: AppState, _ changed: @escaping @MainActor (TwinSignInCardReveal, TwinSignInIntroModel?) -> Void) {
    observation = TwinObservation(read: { [weak app] in
      _ = app?.twinSignInIntro?.reveal
    }, changed: { [weak app] _ in
      changed(app?.twinSignInIntro?.reveal ?? .shown, app?.twinSignInIntro)
    })
    changed(app.twinSignInIntro?.reveal ?? .shown, app.twinSignInIntro)
  }

  func cancel() {
    observation?.cancel()
    observation = nil
  }
}

// MARK: - The reveal on the card's views

/// The card's reveal modifiers (SignInCard.swift's `signInReveal`, `signInIntroGlide` and `signInIntroInkShadow`), for
/// AppKit views and layers. Each sets only what moves on a frame (opacity, the layer's transform, its shadow, its mask, a
/// blur), never a frame, so the intro doesn't lay out; apply them from a `TwinSignInIntroScope`'s callback, and only when
/// the value changed. At rest each puts its view back as it is (identity, opacity 1, no shadow, no mask, no blur).
@MainActor
enum TwinSignInReveal {
  // MARK: `signInReveal(_:)`

  /// `part` of the sign-in card as far in as the intro has brought it: faded, scaled about its middle, moved and blurred
  /// until it's in.
  static func apply(_ part: IntroPart, reveal: TwinSignInCardReveal, to view: NSView) {
    apply(reveal.state(part), to: view)
  }

  static func apply(_ part: IntroPart, reveal: TwinSignInCardReveal, to layer: CALayer) {
    apply(reveal.state(part), to: layer)
  }

  /// A view: its alpha, its layer's transform (about its middle; `dy` down in a flipped superview), its content filters
  /// (the blur; `layerUsesCoreImageFilters` is switched on the first time).
  static func apply(_ state: IntroRevealState, to view: NSView) {
    view.alphaValue = CGFloat(state.opacity)
    guard let layer = view.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = transform(scale: CGFloat(state.scale), dx: CGFloat(state.dx), dy: CGFloat(state.dy), of: layer,
                                pixel: view.window?.backingScaleFactor)
    CATransaction.commit()
    if state.blur > 0.01 {
      if !view.layerUsesCoreImageFilters { view.layerUsesCoreImageFilters = true }
      view.contentFilters = TwinPreviewInk.blur(CGFloat(state.blur)).map { [$0] } ?? []
    } else if !view.contentFilters.isEmpty {
      view.contentFilters = []
    }
  }

  /// A layer of a layer tree (its view has `layerUsesCoreImageFilters`): opacity, transform, filters.
  static func apply(_ state: IntroRevealState, to layer: CALayer) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.opacity = Float(state.opacity)
    layer.transform = transform(scale: CGFloat(state.scale), dx: CGFloat(state.dx), dy: CGFloat(state.dy), of: layer)
    layer.filters = state.blur > 0.01 ? TwinPreviewInk.blur(CGFloat(state.blur)).map { [$0] } : nil
    CATransaction.commit()
  }

  /// SwiftUI's `.scaleEffect(scale).offset(x: dx, y: dy)`: scaled about the layer's middle, then moved. The move on whole
  /// pixels at `pixel` (the window's backing scale; the layer's `contentsScale` if not given), as SwiftUI draws an
  /// `.offset` (the intro's words and Get started sat a fraction of a pixel off).
  static func transform(scale: CGFloat, dx: CGFloat, dy: CGFloat, of layer: CALayer, pixel: CGFloat? = nil) -> CATransform3D {
    let p = max(1, pixel ?? layer.contentsScale)
    let dx = TwinPixel.round(dx, scale: p), dy = TwinPixel.round(dy, scale: p)
    guard scale != 1 || dx != 0 || dy != 0 else { return CATransform3DIdentity }
    let size = layer.bounds.size
    let pivot = CGPoint(x: (0.5 - layer.anchorPoint.x) * size.width, y: (0.5 - layer.anchorPoint.y) * size.height)
    var m = CATransform3DMakeTranslation(pivot.x + dx, pivot.y + dy, 0)
    m = CATransform3DScale(m, scale, scale, 1)
    return CATransform3DTranslate(m, -pivot.x, -pivot.y, 0)
  }

  // MARK: `signInIntroInkShadow()`

  /// The white type's soft shadow while it's on the ripple's glass (black at `inkShadowOpacity` × `inkShadow(at:)`, r3,
  /// 1 down), for its brighter parts; gone as the ink turns, and at rest.
  static func applyInkShadow(reveal: TwinSignInCardReveal, to view: NSView) {
    guard let layer = view.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if reveal.isComplete {
      layer.shadowOpacity = 0
    } else {
      let timing = IntroTiming.current
      layer.shadowColor = NSColor.black.cgColor
      layer.shadowOpacity = Float(timing.inkShadowOpacity * timing.inkShadow(at: reveal.frame.rippleTime))
      layer.shadowRadius = 3
      layer.shadowOffset = CGSize(width: 0, height: TwinPreviewShadow.down)
    }
    CATransaction.commit()
  }

  // MARK: `signInIntroGlide(_:)`

  /// Where the name or the line is at this moment (SignInCard.swift's `SignInIntroGlide`): it starts larger at its spot on
  /// the ripple's glass (`IntroTiming.nameY`/`titleY`, card points) and glides to where the column puts it. `frame`: its
  /// place in the card, unmoved (`frameInCard`); `titleFrame`: the line's ("welcome home", unmoved; `.zero` until laid
  /// out). Gives its scale, how far it's moved, and its middle now (card points).
  static func glide(_ word: TwinSignInIntroWord, reveal: TwinSignInCardReveal, frame: CGRect, titleFrame: CGRect)
    -> (scale: CGFloat, offset: CGVector, center: CGPoint) {
    let timing = IntroTiming.current
    let m = CGFloat(reveal.isComplete ? 1 : timing.glide(at: reveal.frame.signTime))
    let middle = Metrics.signInWindowSize.width / 2
    let nameScale = CGFloat(timing.nameScale), titleScale = CGFloat(timing.titleScale)
    // The name's left edge on the line's (the mark over "welcome", the line on one row on the glass), whatever the
    // wordmark's length; `nameX` until the line has a place.
    let lineWidth = titleFrame.width + oneRowExtra()
    let nameX: CGFloat = titleFrame == .zero ? CGFloat(timing.nameX)
      : middle - lineWidth * titleScale / 2 + frame.width * nameScale / 2
    let scale = word == .name ? nameScale : titleScale
    // `nameY` was tuned for a 22 pt logo: a taller one rises by its extra height, so its bottom keeps its gap to the line.
    let nameY = CGFloat(timing.nameY) - max(0, frame.height - 22) * scale / 2
    let to: CGPoint = word == .title ? CGPoint(x: middle, y: CGFloat(timing.titleY))
      : timing.dewType >= 0 ? dewPlace(timing, reveal: reveal, frame: frame, middle: middle, nameY: nameY, scale: scale)
      : CGPoint(x: nameX, y: nameY)
    let k = scale + (1 - scale) * m
    let offset = CGVector(dx: (to.x - frame.midX) * (1 - m), dy: (to.y - frame.midY) * (1 - m))
    return (k, offset, CGPoint(x: frame.midX + offset.dx, y: frame.midY + offset.dy))
  }

  /// The mark and "Dew" on the glass (`IntroTiming.dewType`): the mark alone at the glass's middle, the pair kept centred
  /// as "Dew" types in beside it, then rising to its place above the line, centred too.
  private static func dewPlace(_ timing: IntroTiming, reveal: TwinSignInCardReveal, frame: CGRect, middle: CGFloat, nameY: CGFloat,
                               scale: CGFloat) -> CGPoint {
    let t = reveal.frame.writeTime
    // What isn't typed yet, right of the mark: the pair shifts right by half of it, so what shows is centred.
    let untyped = max(0, frame.width - 42) * CGFloat(1 - timing.dewTyped(at: t))
    let glassMiddle = Metrics.signInWindowSize.height / 2
    return CGPoint(x: middle + untyped / 2 * scale, y: glassMiddle + (nameY - glassMiddle) * CGFloat(timing.dewLift(at: t)))
  }

  /// The glide on `view` (`frame` its unmoved place in the card, `titleFrame` the line's): its layer's transform, and for
  /// the name the ring's mask (`ringMask`).
  static func applyGlide(_ word: TwinSignInIntroWord, reveal: TwinSignInCardReveal, model: TwinSignInIntroModel?, frame: CGRect,
                         titleFrame: CGRect, to view: NSView) {
    guard let layer = view.layer else { return }
    let g = glide(word, reveal: reveal, frame: frame, titleFrame: titleFrame)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = transform(scale: g.scale, dx: g.offset.dx, dy: g.offset.dy, of: layer, pixel: view.window?.backingScaleFactor)
    if word == .name { ringMask(on: layer, reveal: reveal, model: model, frame: frame, center: g.center, scale: g.scale) }
    CATransaction.commit()
  }

  /// Reaching past the name's frame, so its shadows aren't cut.
  private static let maskRoom: CGFloat = 16

  /// The name in where the ring wiping the glass's dew has passed (`IntroTiming.nameByRing`): a disc from the card's
  /// middle as wide as the ring, soft-edged as its wipe, in the name's own space (drawn at `center`, `scale` times its
  /// size). None at rest (the line is never masked: a mask would cut it where its one row reaches past its frame).
  private static func ringMask(on layer: CALayer, reveal: TwinSignInCardReveal, model: TwinSignInIntroModel?, frame: CGRect, center: CGPoint,
                               scale: CGFloat) {
    let room = maskRoom
    guard !reveal.isComplete, IntroTiming.current.nameByRing > 0, frame.width > 0, let ring = model?.ring else {
      layer.mask = nil
      return
    }
    let card = Metrics.signInWindowSize
    let r = CGFloat(ring.speed * (reveal.frame.rippleTime - ring.start)) / scale, soft = CGFloat(ring.soft) / scale
    // The card's middle in the name's space.
    let c = CGPoint(x: frame.width / 2 + (card.width / 2 - center.x) / scale, y: frame.height / 2 + (card.height / 2 - center.y) / scale)
    let far = [CGPoint(x: 0, y: 0), CGPoint(x: frame.width, y: 0), CGPoint(x: 0, y: frame.height), CGPoint(x: frame.width, y: frame.height)]
      .map { hypot($0.x - c.x, $0.y - c.y) }.max() ?? 0
    if r - soft >= far + room {
      layer.mask = nil
      return
    }
    let mask = (layer.mask as? CAGradientLayer) ?? {
      let gradient = TwinStillGradientLayer()
      gradient.type = .radial
      gradient.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
      layer.mask = gradient
      return gradient
    }()
    let size = CGSize(width: frame.width + 2 * room, height: frame.height + 2 * room)
    mask.frame = CGRect(x: -room, y: -room, width: size.width, height: size.height)
    guard r > 0 else {
      // Not reached yet: nothing shows.
      mask.locations = [0, 0, 0]
      mask.colors = [NSColor.clear.cgColor, NSColor.clear.cgColor, NSColor.clear.cgColor]
      return
    }
    mask.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
    mask.locations = [0, NSNumber(value: Double(max(0, (r - soft) / r))), 1]
    let start = CGPoint(x: (c.x + room) / size.width, y: (c.y + room) / size.height)
    mask.startPoint = start
    mask.endPoint = CGPoint(x: start.x + r / size.width, y: start.y + r / size.height)
  }

  /// `view`'s place in the card, unmoved by the glide (frames, not the layers' transforms).
  static func frameInCard(_ view: NSView, card: NSView) -> CGRect {
    card.convert(view.bounds, from: view)
  }

  // MARK: The name's and the line's own intro

  /// How much wider the line is on one row than on two: a space and "home" (SignInCard.swift's
  /// `SignInWelcomeTitle.oneRowExtra`).
  static func oneRowExtra(_ size: CGFloat = 50) -> CGFloat {
    let font = TwinSignInFonts.display(size, bold: true)
    return (" " as NSString).size(withAttributes: [.font: font]).width + ("home" as NSString).size(withAttributes: [.font: font]).width
  }

  /// How far "home" still has to go at `row` (1 on one row, 0 in place), down and across (each 1 → 0): one arc, falling
  /// away from "welcome" first and swinging under it as it lands (`SignInWelcomeTitle.homeSlide`).
  static func homeSlide(_ row: Double) -> (down: Double, across: Double) {
    let p = IntroEase.clamp01(1 - row)
    return (pow(1 - p, 3), 1 - p * p)
  }

  /// Glyph `i`'s ink at `frame` (SignInCard.swift's `SignInIntroInk.glyph`: 0 the mark, 1–7 "Dew", 8–18 "welcome home"):
  /// white on the ripple's glass, turning to the card's text colour as its glass comes in (light: white → black at the
  /// label's 85 %, glyph by glyph); dark keeps it white. Nil at rest: the text colour.
  static func ink(glyph i: Int, frame: IntroFrame, dark: Bool) -> NSColor? {
    guard frame.ink != nil else { return nil }
    let k = dark ? 0 : IntroTiming.current.inkGlyph(i, at: frame.rippleTime)
    return dark ? NSColor.white.withAlphaComponent(0.92) : NSColor(srgbRed: 1 - k, green: 1 - k, blue: 1 - k, alpha: 1 - 0.15 * k)
  }
}

// MARK: - The card's parts in the intro

/// The card at rest (the intro over, or none), for E2E (SignInIntro.swift's `SignInWelcomeReady`): `signin.welcomeReady`
/// over the card once its reveal is complete. Lay it over the card (its frame the card's bounds).
@MainActor
final class TwinSignInWelcomeReady: NSView {
  private let app: AppState
  private let mark = TwinPreviewFlipped()
  private var scope: TwinSignInIntroScope?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    E2EViewFramesTwin.tag(mark, "signin.welcomeReady")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    scope?.cancel()
    scope = nil
    guard window != nil else { return }
    scope = TwinSignInIntroScope(app: app) { [weak self] reveal, _ in self?.show(reveal.isComplete) }
  }

  private func show(_ ready: Bool) {
    if ready, mark.superview == nil {
      mark.frame = bounds
      addSubview(mark)
    } else if !ready, mark.superview != nil {
      mark.removeFromSuperview()
    }
  }

  override func layout() {
    super.layout()
    mark.frame = bounds
  }
}

/// The welcome's Get started (SignInCard.swift's `SignInWelcomeButton`, 2026-11-03): under "welcome home" on the
/// intro's glass, while the light waits on the wall; pressed (or Return), the intro plays on to the sign-in
/// (`resume`). Paper on the gold glass: 200 × 40, r9, white at 90 % (100 % under the pointer) with a warm shadow (brown at
/// 25 %, r10, 4 down), "Get started" (14 pt semibold, dark brown) and its arrow (12 pt semibold, leaning 2 pt on under the
/// pointer), 7 pt apart; pressed 85 % and 98.5 %. It rises 8 pt and fades in with the welcome, sharpening from a 3 pt blur
/// while it waits; it takes a click only then. Place it at `frame(in:)`.
@MainActor
final class TwinSignInWelcomeButton: NSView {
  /// Its middle, in card points: under the line on the glass.
  static let centerY: CGFloat = 378
  static let size = CGSize(width: 200, height: 40)

  /// Its frame in the card (centred across the card's 940 pt).
  static func frame(in card: CGRect) -> CGRect {
    CGRect(x: Metrics.signInWindowSize.width / 2 - size.width / 2, y: centerY - size.height / 2, width: size.width, height: size.height)
  }

  private static let ink = NSColor(srgbRed: 0.24, green: 0.15, blue: 0.08, alpha: 1)
  private let app: AppState
  private let face = TwinPreviewFlipped()
  private let fill = TwinStillShapeLayer()
  private let label = TwinStillLayer()
  private let arrow = TwinStillLayer()
  private let probe = TwinPreviewFlipped()
  private var scope: TwinSignInIntroScope?
  private var reveal = TwinSignInCardReveal.shown
  private weak var model: TwinSignInIntroModel?
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?

  init(app: AppState) {
    self.app = app
    super.init(frame: CGRect(origin: .zero, size: Self.size))
    wantsLayer = true
    face.wantsLayer = true
    addSubview(face)
    fill.shadowColor = NSColor(srgbRed: 0.3, green: 0.15, blue: 0.02, alpha: 1).cgColor
    fill.shadowOpacity = 0.25
    fill.shadowRadius = 10
    fill.shadowOffset = CGSize(width: 0, height: 4 * TwinPreviewShadow.down)
    face.layer?.addSublayer(fill)
    for layer in [label, arrow] {
      layer.contentsGravity = .center
      face.layer?.addSublayer(layer)
    }
    E2EViewFramesTwin.tag(probe, "signin.getStarted")
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("Get started")
    isHidden = true
    TwinPointer.button(self) { [weak self] in self?.takesClicks ?? false }
  }

  /// It takes clicks (as `hitTest`): the pointing hand then.
  private var takesClicks: Bool { !isHidden && !reveal.isComplete && reveal.frame.holding }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    scope?.cancel()
    scope = nil
    guard window != nil else { return }
    scope = TwinSignInIntroScope(app: app) { [weak self] reveal, model in
      self?.model = model
      self?.update(reveal)
    }
  }

  /// The welcome's moment: in or out of sight, and how far in.
  private func update(_ reveal: TwinSignInCardReveal) {
    let took = takesClicks
    self.reveal = reveal
    let shown = reveal.isComplete ? 0 : reveal.frame.welcome
    let visible = shown > 0.001
    if visible != !isHidden {
      isHidden = !visible
      if visible { probe.frame = bounds; addSubview(probe) } else { probe.removeFromSuperview() }
    }
    if takesClicks != took { TwinPointer.refresh(self) }
    guard visible, let layer else { return }
    alphaValue = CGFloat(shown)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = CATransform3DMakeTranslation(0, TwinPixel.round(CGFloat(8 * (1 - shown)), scale: window?.backingScaleFactor ?? 2), 0)
    CATransaction.commit()
    let blur = reveal.frame.holding ? 3 * (1 - shown) : 0
    if blur > 0.01 {
      if !layerUsesCoreImageFilters { layerUsesCoreImageFilters = true }
      contentFilters = TwinPreviewInk.blur(CGFloat(blur)).map { [$0] } ?? []
    } else if !contentFilters.isEmpty {
      contentFilters = []
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    face.frame = bounds
    probe.frame = bounds
    let shape = TwinShapes.continuous(bounds, radius: 9)
    fill.frame = bounds
    fill.path = shape
    fill.shadowPath = shape
    fill.fillColor = NSColor.white.withAlphaComponent(hovering ? 1 : 0.9).cgColor
    let text = TwinPreviewInk.text("Get started", font: .systemFont(ofSize: 14, weight: .semibold), color: Self.ink, appearance: appearance, scale: scale)
    let glyph = TwinPreviewInk.symbol("arrow.right", pointSize: 12, weight: .semibold, color: Self.ink, appearance: appearance, scale: scale)
    let total = (text?.size.width ?? 0) + 7 + (glyph?.size.width ?? 0)
    // On whole pixels as SwiftUI lays the HStack out: the row's origin rounded,
    // a half going right and down, then each piece's (the title's width already a whole point, the arrow's not).
    var x = TwinPixel.round((bounds.width - total) / 2, scale: scale)
    if let text {
      label.contents = text.image
      label.contentsScale = text.scale
      label.frame = TwinPixel.origin(CGRect(x: x, y: (bounds.height - text.size.height) / 2, width: text.size.width, height: text.size.height),
                                     scale: scale)
      x += text.size.width + 7
    }
    if let glyph {
      arrow.contents = glyph.image
      arrow.contentsScale = glyph.scale
      arrow.frame = TwinPixel.origin(CGRect(x: x + (hovering ? 2 : 0), y: (bounds.height - glyph.size.height) / 2,
                                            width: glyph.size.width, height: glyph.size.height), scale: scale)
    }
    CATransaction.commit()
  }

  // MARK: The pointer

  /// Only while the welcome waits.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, !reveal.isComplete, reveal.frame.holding, frame.contains(point) else { return nil }
    return self
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hover(true) }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hover(false) }

  /// `.animation(.easeOut(duration: 0.15), value: hovering)`: the paper whitens, the arrow leans on. A raw `.animation`
  /// never reads Enable animations, so it isn't gated (`gated: false`), as today's.
  private func hover(_ on: Bool) {
    guard on != hovering else { return }
    hovering = on
    let motion: Animation = .easeOut(duration: 0.15)
    TwinLayerMotion.replace(fill, "fillColor", to: NSColor.white.withAlphaComponent(on ? 1 : 0.9).cgColor, animation: motion, gated: false)
    TwinLayerMotion.set(arrow, "position.x", to: arrow.position.x + (on ? 2 : -2), animation: motion, gated: false)
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {
    pressed = true
    press()
  }

  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    guard pressed else { return }
    pressed = false
    press()
    if bounds.contains(convert(event.locationInWindow, from: nil)) { model?.resume?() }
  }

  /// Pressed: 85 % and 98.5 %, at once (the button style's).
  private func press() {
    face.alphaValue = pressed ? 0.85 : 1
    guard let layer = face.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.transform = TwinSignInReveal.transform(scale: pressed ? 0.985 : 1, dx: 0, dy: 0, of: layer)
    CATransaction.commit()
  }
}

/// The card's glass in the intro (SignInCard.swift's `SignInIntroGlass`; at rest `SignInGlass`, the panel glass filled
/// with the static background): it comes in over the ripple's sheet (dark: its frost ahead of its tint, the tint
/// passing through a smoky violet to the ink, so the desktop is frosted out before it darkens; or, with `glassRadial`,
/// condensing from the words outward in a soft-edged disc), a band of light crosses it (20°, added), and the sunrise's
/// glow lingers low in it as the sheet leaves; all under the type. Use it as the card's glass (`cornerRadius` the
/// window's); each frame sets only opacities, gradients and a mask. At rest the setup card's neutral frost lies over it
/// (`SetupNeutralFrost`, the pick): the intro is left as it is, and after it the frost fades in (ease-in-out 0.6 s, a
/// raw `withAnimation`, so not gated) rather than switching under the intro's last frame; a card that never played the
/// intro has it at once.
///
/// Not built yet: the radial condensing (`glassRadial`, off in the chosen timing) masks the glass view with a gradient,
/// which Apple's glass may not honour (`TwinStub` when it's used).
@MainActor
final class TwinSignInIntroGlass: NSView {
  /// Zero's dark value, which the dark tint ends on (main 30e89c16f), read once.
  private static let darkInk = BrandColor.zero.rgba(dark: true)
  private let app: AppState
  /// The neutral frost over the glass at rest, and whether the intro played in this card (the frost then fades in once).
  private let neutral = TwinSetupNeutralFrost()
  private var introPlayed = false
  private var frostIn = false
  /// `SignInGlass`: the glass at rest, and in the intro's plain fade.
  private let rest: TwinPanelGlass
  /// Dark's frost (`shape.fill(.clear).liquidGlass(in: shape)`), from macOS 26.
  private var frost: NSView?
  private let over = TwinPreviewFlipped()
  private let tint = TwinStillShapeLayer()
  private let darkRim = TwinStillShapeLayer()
  private let lightRim = TwinStillGradientLayer()
  private let lightRimMask = TwinStillShapeLayer()
  /// Before macOS 26, `SignInGlass`'s primary-at-8 % edge.
  private let edge = TwinStillShapeLayer()
  private let clip = TwinStillLayer()
  private let clipMask = TwinStillShapeLayer()
  private let band = TwinStillGradientLayer()
  private let glow = TwinStillGradientLayer()
  private let radialMask = TwinStillGradientLayer()
  private var scope: TwinSignInIntroScope?
  private var reveal = TwinSignInCardReveal.shown

  var cornerRadius: CGFloat = 16 { didSet { needsLayout = true } }

  init(app: AppState) {
    self.app = app
    rest = TwinPanelGlass(app: app)
    super.init(frame: .zero)
    rest.maxGlassOverDesktop = true   // the card is the window, right on the desktop (SignInCard)
    wantsLayer = true
    rest.fillColor = .staticBackground
    addSubview(rest)
    neutral.isHidden = true
    addSubview(neutral)
    if #available(macOS 26, *) {
      let glass = TwinGlassView()
      glass.overDesktop = true   // the card is the window, right on the desktop (SignInCard)
      let content = TwinGlassFillView()
      content.wantsLayer = true
      glass.contentView = content
      glass.isHidden = true
      addSubview(glass)
      frost = glass
    }
    over.wantsLayer = true
    over.layerUsesCoreImageFilters = true
    addSubview(over)
    guard let root = over.layer else { return }
    edge.fillColor = nil
    edge.lineWidth = 1
    darkRim.fillColor = nil
    darkRim.lineWidth = 0.75
    darkRim.strokeColor = NSColor.black.withAlphaComponent(0.3).cgColor
    lightRimMask.fillColor = nil
    lightRimMask.lineWidth = 1
    lightRimMask.strokeColor = NSColor.black.cgColor
    lightRim.mask = lightRimMask
    lightRim.startPoint = CGPoint(x: 0.5, y: 0)
    lightRim.endPoint = CGPoint(x: 0.5, y: 1)
    lightRim.locations = [0, 0.25, 0.7, 1]
    // `GlassRim` in dark (the only appearance the frost's path runs in).
    lightRim.colors = [0.32, 0.32 * 0.45, 0.32 * 0.2, 0.32 * 0.35].map { NSColor.white.withAlphaComponent($0).cgColor }
    clipMask.fillColor = NSColor.black.cgColor
    clip.mask = clipMask
    band.startPoint = CGPoint(x: 0, y: 0.5)
    band.endPoint = CGPoint(x: 1, y: 0.5)
    band.locations = [0, 0.5, 1]
    band.compositingFilter = CIFilter(name: "CIAdditionCompositing")
    glow.type = .radial
    glow.locations = [0, 0.5, 1]
    clip.addSublayer(band)
    clip.addSublayer(glow)
    radialMask.type = .radial
    for layer in [edge, tint, darkRim, lightRim, clip] as [CALayer] { root.addSublayer(layer) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    scope?.cancel()
    scope = nil
    guard window != nil else { return }
    scope = TwinSignInIntroScope(app: app) { [weak self] reveal, _ in
      self?.reveal = reveal
      self?.update()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    update()
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    rest.frame = bounds
    rest.cornerRadius = cornerRadius
    neutral.frame = bounds
    neutral.cornerRadius = cornerRadius
    if #available(macOS 26, *), let glass = frost as? TwinGlassView {
      glass.frame = bounds
      glass.cornerRadius = cornerRadius
      glass.contentView?.frame = glass.bounds
    }
    over.frame = bounds
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let shape = TwinShapes.continuous(bounds, radius: cornerRadius)
    for layer in [edge, tint, darkRim, lightRim, lightRimMask, clip, clipMask] as [CALayer] { layer.frame = bounds }
    tint.path = shape
    clipMask.path = shape
    edge.path = TwinShapes.continuous(bounds.insetBy(dx: 0.5, dy: 0.5), radius: max(0, cornerRadius - 0.5))
    edge.strokeColor = NSColor.labelColor.opacity(0.08).cgColor(in: appearance)
    darkRim.path = TwinShapes.continuous(bounds.insetBy(dx: 0.375, dy: 0.375), radius: max(0, cornerRadius - 0.375))
    lightRimMask.path = TwinShapes.continuous(bounds.insetBy(dx: 1.25, dy: 1.25), radius: max(0, cornerRadius - 1.25))
    glow.frame = bounds
    radialMask.frame = bounds
    CATransaction.commit()
    update()
  }

  /// At rest: the neutral frost over the glass, fading in once after the intro played here (`.opacity(introPlayed &&
  /// !frostIn ? 0 : 1)` with its `onAppear` `withAnimation(.easeInOut(duration: 0.6))`), else at once.
  private func showNeutralFrost() {
    guard SetupGlassLook.neutral, let layer = neutral.layer else { return }
    neutral.isHidden = false
    if introPlayed, !frostIn {
      frostIn = true
      layer.opacity = 0
      TwinLayerMotion.set(layer, "opacity", to: 1, animation: .easeInOut(duration: 0.6), gated: false)
    } else if !introPlayed {
      layer.opacity = 1   // after the fade the model is already 1, and its motion runs on
    }
  }

  /// The glass at this moment of the intro (every frame: opacities, gradients, a mask; no layout).
  private func update() {
    let dark = ColorMath.isDark(effectiveAppearance)
    let liquid: Bool
    if #available(macOS 26, *) { liquid = true } else { liquid = false }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    edge.isHidden = liquid
    guard !reveal.isComplete else {
      rest.alphaValue = 1
      if rest.layer?.mask != nil { rest.layer?.mask = nil }
      frost?.isHidden = true
      for layer in [tint, darkRim, lightRim, clip] as [CALayer] { layer.isHidden = true }
      showNeutralFrost()
      return
    }
    introPlayed = true
    neutral.isHidden = true
    neutral.layer?.opacity = 0
    let timing = IntroTiming.current
    let frame = reveal.frame
    let size = bounds.size
    tint.isHidden = true
    darkRim.isHidden = true
    lightRim.isHidden = true
    frost?.isHidden = true
    if timing.glassRadial > 0, frame.glass < 1 {
      // Condensing from the words outward: a soft-edged disc that grows past the card's corners.
      TwinStub.notBuilt("sign-in intro's radial glass on Apple's glass")
      rest.alphaValue = CGFloat(min(1, frame.glass * 2.5))
      disc(diameter: 40 + 2600 * CGFloat(frame.glass), blur: 70, center: CGPoint(x: Metrics.signInWindowSize.width / 2, y: 250), in: size)
      if rest.layer?.mask !== radialMask { rest.layer?.mask = radialMask }
    } else if dark, timing.glassBlurLeadDark > 0, frame.glass < 1, liquid {
      // Both fading in together left the desktop showing through a grey card. The tint on its own ramp, passing through a
      // smoky violet (a neutral grey at half strength went olive over a violet desktop) to the ink.
      if rest.layer?.mask != nil { rest.layer?.mask = nil }
      rest.alphaValue = 0
      frost?.isHidden = false
      frost?.alphaValue = CGFloat(frame.frost)
      let amount = timing.darkTint(at: frame.rippleTime, glass: frame.glass), w = amount * amount
      let violet = (r: 0.26, g: 0.2, b: 0.45), ink = Self.darkInk
      tint.isHidden = false
      tint.fillColor = NSColor(srgbRed: CGFloat(violet.r + (ink.r - violet.r) * w), green: CGFloat(violet.g + (ink.g - violet.g) * w),
                               blue: CGFloat(violet.b + (ink.b - violet.b) * w), alpha: CGFloat(Palette.glassFillOpacity(dark: true))).cgColor
      tint.opacity = Float(amount)
      darkRim.isHidden = false
      lightRim.isHidden = false
      darkRim.opacity = Float(frame.glass)
      lightRim.opacity = Float(frame.glass)
    } else {
      if rest.layer?.mask != nil { rest.layer?.mask = nil }
      rest.alphaValue = CGFloat(frame.glass)
    }
    // The band of light crossing it: a 20° stripe, added to what's under it.
    if let crossing = timing.band(at: frame.rippleTime, dark: dark), size.width > 0 {
      clip.isHidden = false
      band.isHidden = false
      band.colors = [NSColor.clear.cgColor, NSColor.white.withAlphaComponent(CGFloat(crossing.strength)).cgColor, NSColor.clear.cgColor]
      let width = CGFloat(crossing.width)
      band.bounds = CGRect(x: 0, y: 0, width: width, height: size.height * 2)
      band.position = CGPoint(x: width / 2 - 300 + (size.width + 600) * CGFloat(crossing.position), y: size.height / 2)
      band.transform = CATransform3DMakeRotation(20 * .pi / 180, 0, 0, 1)
    } else {
      band.isHidden = true
    }
    // The sunrise's glow low in it (dark's added).
    let sun = timing.sunGlow(at: frame.rippleTime, dark: dark, glass: frame.glass)
    if sun.strength > 0.001, size.width > 0 {
      clip.isHidden = false
      glow.isHidden = false
      let colors: [NSColor] = sun.dark
        ? [NSColor(srgbRed: 1, green: 0.56, blue: 0.37, alpha: 1), NSColor(srgbRed: 1, green: 0.56, blue: 0.37, alpha: 0.3), .clear]
        : [NSColor(srgbRed: 1, green: 0.62, blue: 0.3, alpha: 1), NSColor(srgbRed: 1, green: 0.45, blue: 0.4, alpha: 0.5), .clear]
      glow.colors = colors.map(\.cgColor)
      let start = CGPoint(x: CGFloat(timing.sunGlowX), y: CGFloat(timing.sunGlowY))
      glow.startPoint = start
      glow.endPoint = CGPoint(x: start.x + 520 / size.width, y: start.y + 520 / size.height)
      glow.opacity = Float(sun.strength)
      glow.compositingFilter = sun.dark ? CIFilter(name: "CIAdditionCompositing") : nil
    } else {
      glow.isHidden = true
    }
    if band.isHidden, glow.isHidden { clip.isHidden = true }
  }

  /// A disc `diameter` wide blurred by `blur` (SwiftUI's `.blur(radius:)`, a Gaussian of that deviation) at `center`, as a
  /// radial gradient: the blurred edge's profile, sampled.
  private func disc(diameter: CGFloat, blur: CGFloat, center: CGPoint, in size: CGSize) {
    guard size.width > 0, size.height > 0 else { return }
    let radius = diameter / 2
    let end = radius + 3 * blur
    let count = 12
    var colors: [CGColor] = []
    var locations: [NSNumber] = []
    for i in 0...count {
      let r = end * CGFloat(i) / CGFloat(count)
      let alpha = 0.5 * (1 + erf(Double((radius - r) / blur) / 2.0.squareRoot()))
      colors.append(NSColor.black.withAlphaComponent(alpha).cgColor)
      locations.append(NSNumber(value: Double(r / end)))
    }
    radialMask.colors = colors
    radialMask.locations = locations
    let start = CGPoint(x: center.x / size.width, y: center.y / size.height)
    radialMask.startPoint = start
    radialMask.endPoint = CGPoint(x: start.x + end / size.width, y: start.y + end / size.height)
  }
}

/// The card's shadow in the intro (SignInIntro.swift's `SignInIntroShadow`: `GlassPanelShadow`, as the mock's
/// `GlassShadow`), coming in with its glass (`reveal.frame.glass`), in a window just under the card with room around it.
@MainActor
final class TwinSignInIntroShadow: NSView {
  private let model: TwinSignInIntroModel
  private let cardShadow = TwinCardShadow(style: .glassPanelIntro)
  private let size: CGSize
  private let cornerRadius: CGFloat
  private var observation: TwinObservation?

  init(model: TwinSignInIntroModel, size: CGSize, cornerRadius: CGFloat) {
    self.model = model
    self.size = size
    self.cornerRadius = cornerRadius
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(cardShadow)
    observation = TwinObservation(read: { [weak self] in _ = self?.model.reveal }, changed: { [weak self] _ in self?.update() })
    update()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func removeFromSuperview() {
    observation?.cancel()
    super.removeFromSuperview()
  }

  private func update() {
    cardShadow.alphaValue = CGFloat(model.reveal.frame.glass)
  }

  override func layout() {
    super.layout()
    cardShadow.frame = bounds
    let card = CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    cardShadow.show([TwinCardShadow.Card(rect: card, cornerRadius: cornerRadius, coverRadius: cornerRadius)], animation: nil)
  }
}

// MARK: - The intro

/// The first-launch intro on the main window's sign-in card (Onboarding/Intro/SignInIntro.swift's `SignInIntro`,
/// `FirstLaunchIntro`, `IntroTiming`), the same controller: the glass intro (`GlassIntro`, the sign-in
/// look `SignInIntroShader`) plays over the desktop just under the card, at 6 s the name and "welcome home" write
/// themselves on its sheet, the card's glass takes over as they glide into place (the sheet at 1 − the card's glass), then
/// the sign-in builds. One clock: the glass's frames drive the card (`app.signInIntro`'s reveal, which the card's views
/// follow through `TwinSignInIntroScope`), and once the glass is gone the card's display link runs on from the same start.
///
/// Once per profile, signed out, never under automation, in a dev copy or in a background launch
/// (`FirstLaunchIntro.isHeldBack`, `--intro` to play it there); as the glass intro, not with animations off; Reduce Motion
/// fades the card in instead (`--intro-reduce-motion` forces that, to check it). It counts as played only once it has
/// played to the end and the sign-in card is at rest: quit before then, it plays again at the next launch. Clicks and keys
/// go nowhere while it plays, and it stays above everything: another app's pop-up (a macOS permission ask, say) waits
/// under it while Dew keeps the focus, then comes in front of the card with the focus once it's done. Only pop-ups move:
/// with none, Dew stays in front. Leaving the Space ends it (not counted as played). The card takes clicks and keys again
/// once it's at rest.
///
/// A macOS prompt already up when it would start (the first open of a downloaded app asks whether to open it) is answered
/// first, the card out of sight meanwhile. As the screen starts to darken the other windows slide aside, so the light
/// comes back on an empty desktop, and once the card is at rest they slide back (`IntroStage`).
@MainActor
final class TwinSignInIntro: NSObject {
  static let log = Logger(subsystem: "com.dewbrowser.macos", category: "intro")
  /// The card over its shadow over the glass (whose window is at `.screenSaver`), for the intro only.
  private static let shadowLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
  private static let cardLevel = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
  /// The room around the card for its shadow.
  private static let shadowRoom: CGFloat = 48

  private let app: AppState
  private let window: NSWindow
  private let store: FirstLaunchIntroStore
  private let model = TwinSignInIntroModel()
  private var clock = FirstLaunchIntroClock()
  /// Held until it's gone (its fade can outlast the card's intro).
  private var glass: GlassIntro?
  /// The card's shadow while it plays (`TwinSignInIntroShadow`).
  private var shadow: NSWindow?
  /// Host time of the glass's first frame on screen: the card's clock once the glass is gone runs on from it.
  private var origin: CFTimeInterval?
  /// The story's time at the last frame (`IntroFrame.rippleTime`: held while the welcome waits).
  private var lastRippleTime = -Double.infinity
  /// The glass's clock at the last frame (seconds since its first frame on screen, on through the wait).
  private var lastClock = -Double.infinity
  private var link: CADisplayLink?
  private var observers: [NSObjectProtocol] = []
  /// Other apps' windows on screen when it began: one there at the end that isn't among them is a pop-up that came while
  /// it played.
  private var windowsAtStart: Set<Int> = []
  private var focusTakeBacks = 0
  /// While the focus goes to a pop-up's app at the end: that app's activation can bring its other windows over the card.
  private var popupActivationObserver: NSObjectProtocol?
  private var frames = 0
  private var intervals: [Double] = []
  private var lastFrameAt: CFTimeInterval = 0
  /// Frame-stepped stills or a frame sequence (`--intro-frames=<dir>`), instead of playing in real time.
  private let capture: TwinSignInIntroCapture?
  private var captureStarted = false
  private(set) var isFinished = false
  private var desktopReturned = false
  /// Called once the card is at rest and the glass gone.
  var onFinished: () -> Void = {}

  /// Plays the intro if this launch is one for it, before the window first shows: the glass with the card building on
  /// it (returned, to keep while it plays), Reduce Motion's fade, or nothing.
  static func start(app: AppState, window: NSWindow?, userDataDirectory: URL, heldBack: Bool,
                    arguments: [String] = ProcessInfo.processInfo.arguments) -> TwinSignInIntro? {
    guard let window else { return nil }
    let store = FirstLaunchIntroStore(defaults: app.machineDefaults)
    let capture = TwinSignInIntroCapture(arguments: arguments)
    let setupCompleted = OnboardingStateStore(userDataDirectory: userDataDirectory).load().completed
    let mode = FirstLaunchIntro.mode(
      signedOut: app.requiresSignIn,
      firstLaunch: capture != nil || store.isFirstLaunch(setupCompleted: setupCompleted),
      automated: heldBack || FirstLaunchIntro.isAutomated(arguments: arguments) || AppDelegate.isAutomatedRun
        || AppUpdater.runsTestSuite(arguments: arguments),
      animationsAllowed: AnimationPolicy.app.enabled,
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || arguments.contains("--intro-reduce-motion"),
      canDrawRipple: MTLCreateSystemDefaultDevice() != nil)
    log.notice("first-launch intro: \(String(describing: mode), privacy: .public)")
    switch mode {
    case .none:
      return nil
    case .fade:
      fadeIn(window) { store.markPlayed() }
      return nil
    case .ripple:
      let intro = TwinSignInIntro(app: app, window: window, store: store, capture: capture)
      if capture == nil, IntroStage.promptShowing {
        intro.beginAfterPrompts()
        return intro
      }
      guard intro.begin() else {
        fadeIn(window) { store.markPlayed() }
        return nil
      }
      return intro
    }
  }

  /// Reduce Motion: the card fades in once shown; `done` once it's in.
  ///
  /// In Core Animation (the twin has no `.animator()`): the window goes to full alpha at once and everything it draws,
  /// its frame view (the traffic lights too) and so the content, fades in on that view's layer. WindowServer draws the
  /// shadow from the window, not the layer, so it's off while the card fades and comes back once it's in (it would
  /// otherwise sit round a card still clear).
  private static func fadeIn(_ window: NSWindow, done: @escaping @MainActor () -> Void) {
    guard let view = window.contentView?.superview ?? window.contentView else {
      window.alphaValue = 1
      DispatchQueue.main.async { done() }
      return
    }
    if view.layer == nil { view.wantsLayer = true }
    let shadow = window.hasShadow
    window.hasShadow = false
    view.alphaValue = 0
    window.alphaValue = 1
    DispatchQueue.main.async {
      guard let layer = view.layer else {
        view.alphaValue = 1
        window.hasShadow = shadow
        done()
        return
      }
      CATransaction.begin()
      CATransaction.setCompletionBlock {
        MainActor.assumeIsolated {
          window.hasShadow = shadow
          window.invalidateShadow()
          done()
        }
      }
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.toValue = 1
      fade.duration = FirstLaunchIntro.fadeDuration  // motion: as designed — the first-launch intro
      // `NSAnimationContext`'s default timing.
      fade.timingFunction = CAMediaTimingFunction(name: .default)
      layer.add(fade, forKey: "twin.signInIntro.fadeIn")
      view.alphaValue = 1
      CATransaction.commit()
    }
  }

  private init(app: AppState, window: NSWindow, store: FirstLaunchIntroStore, capture: TwinSignInIntroCapture?) {
    self.app = app
    self.window = window
    self.store = store
    self.capture = capture
    super.init()
  }

  /// A macOS prompt is up: the card stays out of sight (and lets clicks through) until it's answered, then plays. If the
  /// prompt stays up, or there's no glass, the card fades in instead, under the prompt; the intro then plays at the next
  /// launch (without Metal, never: counted as played, as `start` does).
  private func beginAfterPrompts() {
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    model.reveal = TwinSignInCardReveal(frame: .hidden)
    app.twinSignInIntro = model
    seeThrough()
    IntroStage.afterSystemPrompts { [weak self] answered in
      guard let self, !isFinished else { return }
      window.ignoresMouseEvents = false
      if answered, app.requiresSignIn {
        window.alphaValue = 1
        if begin() { return }
      }
      isFinished = true
      app.twinSignInIntro = nil
      let noMetal = answered && app.requiresSignIn
      Self.fadeIn(window) { [store] in if noMetal { store.markPlayed() } }
      onFinished()
    }
  }

  /// The window see-through while the intro plays (today's `SignInIntro.seeThrough`, main's c4961f13d): the desktop picture
  /// under the frame (`TwinRootView`) is left out until the intro ends, but laid before the intro began it made the window
  /// opaque, which would hide the glass's light behind the card. At the end the picture comes back and makes it opaque.
  private func seeThrough() {
    window.isOpaque = false
    window.backgroundColor = .clear
  }

  /// The card hidden from its first frame and raised over the glass, which lines up with it (the window is the card by
  /// now: `MainWindowController` sized and placed it) and plays. False without the glass (no Metal).
  private func begin() -> Bool {
    guard let glass = GlassIntro(over: window, look: .signIn, reveal: {},
                                 done: { [weak self] in self?.glassDone() }) else { return false }
    self.glass = glass
    if capture == nil {
      glass.onAside = { [weak self] in
        guard let self, !isFinished else { return }
        IntroStage.slideAside(keeping: [window] + (shadow.map { [$0] } ?? []))
      }
    }
    model.reveal = TwinSignInCardReveal(frame: .hidden)
    model.resume = { [weak self] in self?.resume() }
    if let ring = GlassIntro.Look.signIn.ring, let height = (window.screen ?? NSScreen.main)?.frame.height {
      model.ring = (ring.start, ring.speed * height, ring.soft * height)
    }
    app.twinSignInIntro = model
    seeThrough()
    setStoplights(0)
    // The window's own shadow follows its pixels (on while the type is alone on the glass, it traced faint rings around
    // the letters) and switching it on made the card's edge tick: its shadow comes in with its glass, drawn in a window
    // with room around it.
    window.hasShadow = false
    shadow = makeShadowWindow()
    window.level = Self.cardLevel
    windowsAtStart = Set(Self.otherAppsWindows().map(\.number))
    (NSApp as? DewApplication)?.interceptsEvent = { [weak self] event in self?.intercept(event) ?? false }
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                                       object: nil, queue: .main) { [weak self] note in
      let other = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
      MainActor.assumeIsolated { self?.keepFocus(from: other) }
    })
    observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil,
                                                                       queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        IntroStage.spaceChanged()
        self?.skip()
      }
    })
    glass.play(limit: IntroTiming.current.rippleEnd + 4) { [weak self] t in
      self?.glassFrame(t) ?? GlassIntro.Follow(sheet: 0, storyTime: t)
    }
    return true
  }

  /// A frame of the glass at `t` (its clock): the card at the same moment; gives the glass's opacity and the story's time.
  private func glassFrame(_ t: CFTimeInterval) -> GlassIntro.Follow {
    if let capture, !captureStarted {
      captureStarted = true
      capture.run(self)
    }
    if capture == nil {
      let now = CACurrentMediaTime()
      if origin == nil { origin = now - t }
      noteFrame(at: now)
    }
    lastClock = t
    let frame = clock.frame(rippleTime: t)
    if !frame.isFinished { lastRippleTime = frame.rippleTime }
    show(frame)
    return GlassIntro.Follow(sheet: isFinished ? 0 : frame.sheet, storyTime: clock.storyTime(t), holding: frame.holding)
  }

  /// Get started (its button, or Return): the welcome plays on to the sign-in, from now on the glass's clock.
  func resume(at time: CFTimeInterval? = nil) {
    guard !isFinished, clock.resume(at: time ?? lastClock) else { return }
    Self.log.notice("get started at \(String(format: "%.2f", self.lastClock), privacy: .public) s")
  }

  /// The glass is gone: at its end, the card's clock runs on to its rest; before it (no frames came, or a click on it),
  /// straight to the end.
  private func glassDone() {
    glass = nil
    guard !isFinished else { return finished() }
    guard capture == nil else { return }
    guard lastRippleTime >= IntroTiming.current.rippleEnd - 0.1, origin != nil, let view = window.contentView else { return skip() }
    let link = view.displayLink(target: self, selector: #selector(tick(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 60, preferred: 60)
    link.add(to: .main, forMode: .common)
    self.link = link
  }

  @objc private func tick(_ link: CADisplayLink) {
    guard let origin else { return }
    let now = CACurrentMediaTime()
    noteFrame(at: now)
    show(clock.frame(rippleTime: now - origin))
  }

  private func noteFrame(at now: CFTimeInterval) {
    if lastFrameAt > 0 { intervals.append(now - lastFrameAt) }
    lastFrameAt = now
  }

  /// `frame` on the card.
  fileprivate func show(_ frame: IntroFrame) {
    guard !frame.isFinished else { return finish(playedThrough: true) }
    guard app.requiresSignIn else { return finish() }
    // Until the name starts and the glass comes, nothing on the card changes: no updates (each one redraws it).
    let ringNamesIt = IntroTiming.current.nameByRing > 0 && frame.rippleTime >= (model.ring?.start ?? .infinity)
    if frame.signTime >= 0 || frame.glass > 0 || ringNamesIt || capture != nil {
      model.reveal = TwinSignInCardReveal(frame: frame)
      setStoplights(IntroTiming.current.stoplights(at: frame.signTime))
    }
    frames += 1
  }

  fileprivate var clockForCapture: FirstLaunchIntroClock { clock }
  fileprivate var cardWindow: NSWindow { window }
  fileprivate var glassForCapture: GlassIntro? { glass }

  /// A click or a key while it plays goes nowhere: it can't be skipped, as the glass intro can't. ⌘ shortcuts
  /// still work (⌘Q quits). While the welcome waits, Get started is the one thing that takes a press.
  private func intercept(_ event: NSEvent) -> Bool {
    guard !isFinished, capture == nil, FirstLaunchIntro.isPress(event.type) else { return false }
    if event.type == .keyDown, event.modifierFlags.contains(.command) { return false }
    // Waiting at the welcome: Get started takes its click (nothing else on the card takes one yet: not its hidden
    // stoplights, nor a drag of its title bar off the glass), and Return, Enter or Space press it.
    if model.reveal.frame.holding {
      if event.type == .leftMouseDown, event.window === window, onGetStarted(event.locationInWindow) { return false }
      if event.type == .keyDown, [36, 76, 49].contains(event.keyCode), !event.isARepeat { resume() }
    }
    return true
  }

  /// `point` (in the window) is on Get started.
  private func onGetStarted(_ point: NSPoint) -> Bool {
    guard let view = window.contentView else { return false }
    let local = view.convert(point, from: nil)
    let fromTop = view.isFlipped ? local.y : view.bounds.height - local.y
    let size = TwinSignInWelcomeButton.size
    return abs(local.x - view.bounds.midX) <= size.width / 2 && abs(fromTop - TwinSignInWelcomeButton.centerY) <= size.height / 2
  }

  func skip() {
    guard !isFinished, capture == nil else { return }
    Self.log.notice("skipped at frame \(self.frames)")
    clock.skip()
    finish()
  }

  /// At rest: the card as it is, at its usual level, taking clicks and keys; the glass, if still there, fades off.
  /// `playedThrough`: the intro reached its end (not skipped, not cut short by a sign-in).
  fileprivate func finish(playedThrough: Bool = false) {
    guard !isFinished else { return }
    isFinished = true
    link?.invalidate()
    link = nil
    app.twinSignInIntro = nil
    setStoplights(1)
    window.hasShadow = true
    shadow?.orderOut(nil)
    shadow = nil
    (NSApp as? DewApplication)?.interceptsEvent = nil
    for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observers = []
    // Played to the end, the sign-in card now at rest: only then is it the profile's one intro.
    if playedThrough { store.markPlayed() }
    // Ordering a normal-level card while Show Desktop is still on can itself exit Show Desktop, racing its flip
    // back. Its exit also restores the previous app's focus/order. Lower and focus the card only after the return.
    IntroStage.slideBack { [self] in
      window.level = .normal
      if window.isVisible, window.isOnActiveSpace, !AppActivation.suppressed, IntroStage.mayActivate {
        AppActivation.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
      }
      bringPopupsForward()
      desktopReturned = true
      Self.log.notice("intro handoff: desktop=\(IntroStage.showDesktopOn) key=\(self.window.isKeyWindow) active=\(NSApp.isActive)")
      finished()
    }
    DispatchQueue.main.async { [window] in window.invalidateShadow() }
    logFrameTimes()
    glass?.skip()
    finished()
  }

  /// Another app took the focus while it plays (a pop-up, such as a macOS permission ask, now under the intro): its keys
  /// would answer the pop-up unseen, so Dew takes the focus back (keys go nowhere again) until the intro is done. A turn
  /// later and only on the card's Space, so a Space change that came with it ends the intro instead of being pulled back;
  /// not more than a few times, so an app that grabs it back each time doesn't fight it.
  private func keepFocus(from other: NSRunningApplication?) {
    guard !isFinished, capture == nil, !AppActivation.suppressedAtLaunch, let other,
          other.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
    let name = other.bundleIdentifier ?? "another app"
    DispatchQueue.main.async { [weak self] in
      guard let self, !isFinished, window.isOnActiveSpace, IntroStage.mayActivate, focusTakeBacks < 3 else { return }
      focusTakeBacks += 1
      Self.log.notice("\(name, privacy: .public) took the focus during the intro: taking it back")
      AppActivation.activate(ignoringOtherApps: true)
    }
  }

  /// Done: pop-ups other apps put up while it played (a macOS permission ask, say), under the card till now, come in front
  /// of it, and the front one's app gets the focus. Only they move: with no pop-up the card stays in front of every
  /// window, and an app that merely had the focus for a moment doesn't come over it with its windows.
  private func bringPopupsForward() {
    guard window.isOnActiveSpace, !NSApp.isHidden, IntroStage.mayActivate else { return }
    // Prompts only (`FirstLaunchIntro.isPopup`): an ordinary app's window that came meanwhile doesn't take the focus.
    let popups = Self.otherAppsWindows().filter { window in
      guard !windowsAtStart.contains(window.number) else { return false }
      let regular = NSRunningApplication(processIdentifier: window.pid)?.activationPolicy == .regular
      return FirstLaunchIntro.isPopup(ownerIsRegularApp: regular, ownerName: window.owner, promptOwners: IntroStage.promptOwners)
    }
    guard let front = popups.first, let lowest = popups.last else {
      // Back at its usual level, the card lands under windows it was over while it played (the app that was in front when
      // Dew opened, say): it stays in front of them.
      if !AppActivation.suppressedAtLaunch { window.orderFront(nil) }
      return
    }
    Self.log.notice("\(popups.count) pop-up(s) came during the intro (\(Set(popups.compactMap(\.owner)).sorted().joined(separator: ", "), privacy: .public)): in front of the card")
    window.order(.below, relativeTo: lowest.number)
    guard !AppActivation.suppressedAtLaunch, let owner = NSRunningApplication(processIdentifier: front.pid), !owner.isTerminated,
          owner.activationPolicy != .prohibited else { return }
    // Its activation brings its main window forward too, over the card: the card goes back under the pop-ups once it's in.
    // These hold the intro (its owner lets go of it once it's done) till the observer goes, 2 s at most.
    popupActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
      let activated = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
      MainActor.assumeIsolated {
        guard activated == front.pid else { return }
        self.endPopupActivation()
        self.window.order(.below, relativeTo: lowest.number)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.window.order(.below, relativeTo: lowest.number) }
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.endPopupActivation() }
    NSApp.yieldActivation(to: owner)
    owner.activate(from: .current, options: [])
  }

  private func endPopupActivation() {
    guard let popupActivationObserver else { return }
    NSWorkspace.shared.notificationCenter.removeObserver(popupActivationObserver)
    self.popupActivationObserver = nil
  }

  /// Other apps' windows on screen at the card's usual level (the windows a pop-up can be), front to back.
  private static func otherAppsWindows() -> [(number: Int, pid: pid_t, owner: String?)] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return [] }
    let me = ProcessInfo.processInfo.processIdentifier
    return list.compactMap { info in
      guard let number = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != me,
            info[kCGWindowLayer as String] as? Int == 0, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
            bounds.width > 10, bounds.height > 10 else { return nil }
      return (number, pid, info[kCGWindowOwnerName as String] as? String)
    }
  }

  /// Once the card is at rest and the glass gone.
  private func finished() {
    guard isFinished, desktopReturned, glass == nil else { return }
    onFinished()
  }

  /// The card's shadow in a window just under it, with room around it, in the card's appearance (`RootView`'s for the
  /// sign-in card: the theme's when Light or Dark, else the Mac's).
  private func makeShadowWindow() -> NSWindow {
    let room = Self.shadowRoom
    let shadow = NSWindow(contentRect: window.frame.insetBy(dx: -room, dy: -room), styleMask: .borderless, backing: .buffered,
                          defer: false)
    shadow.isOpaque = false
    shadow.backgroundColor = .clear
    shadow.hasShadow = false
    shadow.ignoresMouseEvents = true
    shadow.isReleasedWhenClosed = false
    shadow.animationBehavior = .none
    shadow.collectionBehavior = [.stationary, .ignoresCycle, .fullScreenAuxiliary]
    let palette = app.palette
    let dark = palette.setting == .dark || (palette.setting != .light && palette.systemIsDark)
    shadow.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let view = TwinSignInIntroShadow(model: model, size: window.frame.size, cornerRadius: app.layout.windowCornerRadius)
    view.frame = NSRect(origin: .zero, size: shadow.frame.size)
    view.autoresizingMask = [.width, .height]
    shadow.contentView = view
    shadow.level = Self.shadowLevel
    shadow.orderFrontRegardless()
    return shadow
  }

  private func setStoplights(_ alpha: Double) {
    for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      window.standardWindowButton(kind)?.alphaValue = alpha
    }
  }

  private func logFrameTimes() {
    guard !intervals.isEmpty else { return }
    func ms(_ q: Double) -> Double { intervals.sorted()[Int(Double(intervals.count - 1) * q)] * 1000 }
    let fps = Double(intervals.count) / max(intervals.reduce(0, +), 1e-6)
    let late = intervals.filter { $0 > 1.5 / 60 }.count
    let summary = String(format: "%d frames, %.1f fps, frame p50 %.1f / p95 %.1f ms, %d late", frames, fps, ms(0.5), ms(0.95), late)
    Self.log.notice("played \(summary, privacy: .public)")
  }
}

/// Frame-stepped captures of the intro for checking it against the mock's renders (SignInIntro.swift's
/// `SignInIntroCapture`, `--intro-frames=<dir>`, a developer switch; never with automation's switches, which turn the
/// intro off): the clock set to each time of `--intro-frame-times` (ripple seconds, a list "6.5,8.3" for PNG stills, or
/// "from:to:fps" for a JPEG sequence), the card and what's under it captured as the mock did (the app's own windows: no
/// screen recording), then `--intro-frames-quit` quits. `--intro-frames-desktop=<image>`: a picture in a window under the
/// ripple standing in for the desktop, which the capture can't see (as the mock's backdrop). `--intro-resume-at=<t>`: Get
/// started pressed at ripple second `t` (else the welcome waits through every later frame).
@MainActor
final class TwinSignInIntroCapture {
  let directory: URL
  let times: [Double]
  let sequence: Bool
  let quits: Bool
  let desktop: NSImage?
  let resumeAt: Double?

  init?(arguments: [String]) {
    func value(_ name: String) -> String? {
      arguments.first { $0.hasPrefix("--\(name)=") }.map { String($0.dropFirst(name.count + 3)) }
    }
    guard let dir = value("intro-frames"), !dir.isEmpty else { return nil }
    directory = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
    let spec = value("intro-frame-times") ?? "6.5,8.3,8.6,9.0,9.6,10.2"
    let range = spec.split(separator: ":").compactMap { Double($0) }
    if range.count == 3, range[2] > 0 {
      sequence = true
      times = stride(from: range[0], to: range[1], by: 1 / range[2]).map { $0 }
    } else {
      sequence = false
      times = spec.split(separator: ",").compactMap { Double($0) }
    }
    quits = arguments.contains("--intro-frames-quit")
    desktop = value("intro-frames-desktop").flatMap { NSImage(contentsOfFile: ($0 as NSString).expandingTildeInPath) }
    resumeAt = value("intro-resume-at").flatMap(Double.init)
  }

  func run(_ intro: TwinSignInIntro) {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let standIn = desktop.flatMap { image in intro.cardWindow.screen.map { standInDesktop(image, on: $0) } }
    Task { @MainActor in
      // Laid out once with everything in place (the glide reads the words' places), then the frames.
      try? await Task.sleep(for: .seconds(2))
      if let resumeAt { intro.resume(at: resumeAt) }
      for (n, time) in times.enumerated() {
        intro.glassForCapture?.step(to: time)
        intro.show(intro.clockForCapture.frame(rippleTime: time))
        try? await Task.sleep(for: .milliseconds(sequence ? 60 : 250))
        let name = sequence ? String(format: "f%04d.jpg", n) : String(format: "t%05.2f.png", time)
        save(intro.cardWindow, to: directory.appendingPathComponent(name))
      }
      TwinSignInIntro.log.notice("captured \(self.times.count) frames into \(self.directory.path, privacy: .public)")
      standIn?.close()
      intro.finish()
      if quits { NSApp.terminate(nil) }
    }
  }

  /// `image` filling the screen, under the ripple's overlay.
  private func standInDesktop(_ image: NSImage, on screen: NSScreen) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: screen.frame.size), styleMask: .borderless, backing: .buffered,
                          defer: false, screen: screen)
    window.isReleasedWhenClosed = false
    window.hasShadow = false
    let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
    view.wantsLayer = true
    view.layer?.contents = image
    view.layer?.contentsGravity = .resizeAspectFill
    window.contentView = view
    window.setFrame(screen.frame, display: true)
    window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
    window.orderFrontRegardless()
    return window
  }

  private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  /// `CGWindowListCreateImage` (unavailable in the SDK since macOS 15, still there): this app's own windows need no
  /// screen recording.
  private static let createImage: CreateImage? = {
    guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(symbol, to: CreateImage.self)
  }()

  /// The card and the windows under it (the ripple's), 90 points around it.
  private func save(_ window: NSWindow, to url: URL) {
    guard let create = Self.createImage, let primary = NSScreen.screens.first else { return }
    let frame = window.frame.insetBy(dx: -90, dy: -90)
    let rect = CGRect(x: frame.minX, y: primary.frame.height - frame.maxY, width: frame.width, height: frame.height)
    let belowAndIncluding: UInt32 = (1 << 2) | (1 << 3), bestResolution: UInt32 = 1 << 3
    guard let image = create(rect, belowAndIncluding, UInt32(window.windowNumber), bestResolution)?.takeRetainedValue(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, (sequence ? UTType.jpeg : UTType.png).identifier as CFString, 1, nil)
    else { return }
    CGImageDestinationAddImage(destination, image, sequence ? [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary : nil)
    CGImageDestinationFinalize(destination)
  }
}
