import AppKit
import DewCore
import QuartzCore
import SwiftUI

// The page cards' AppKit and Core Animation views (the cards themselves are SwiftUI, PaneCards.swift): the engine page's
// clip container, Peek's edges and cut-back mask, the toolbar band's fill, the page-top probe and the presentation
// cover. Apart from PaneCards.swift so the AppKit twin shares them.

/// A layer cut back behind a Peek: a rounded mask `inset` in on every side of its area (the layer's bounds, or the pane
/// the layer is the top of), closing in and opening out on the Peek's spring in Core Animation, so the render server
/// moves it and the main thread does nothing per frame. Its area isn't moved or resized: the content keeps its place
/// and size. With no inset left the mask goes once the spring has settled, so the layer's own corners clip again, unless
/// it `keepsMask` (a layer whose own corners aren't its area's: the band, the top of its pane).
@MainActor final class PeekCutBackMask {
  private(set) var inset: CGFloat = 0
  var keepsMask = false
  private var area: (CGRect) -> CGRect = { $0 }
  /// The area the mask was last placed on (a resize while it moves: it goes to the new one at once).
  private var placedArea: CGRect?
  /// Bumped on every change: a settle from an earlier close doesn't take off the mask of a later Peek.
  private var generation = 0

  func set(_ inset: CGFloat, cornerRadius: CGFloat, on layer: CALayer, area: @escaping (CGRect) -> CGRect = { $0 }) {
    self.area = area
    let animates = AnimationPolicy.app.enabled
    guard inset != self.inset else {
      if keepsMask, layer.mask == nil { layer.mask = Self.makeMask() }
      if let mask = layer.mask {
        if mask.cornerRadius != cornerRadius { Self.withoutActions { mask.cornerRadius = cornerRadius } }
        // Animations turned off while it moves: where it ends, at once.
        if !animates, mask.animation(forKey: Self.key) != nil {
          mask.removeAnimation(forKey: Self.key)
          if inset == 0, !keepsMask { layer.mask = nil }
        }
      }
      place(on: layer)
      return
    }
    let full = area(layer.bounds)
    let from = layer.mask?.presentation()?.bounds.size ?? layer.mask?.bounds.size
      ?? CGSize(width: full.width - 2 * self.inset, height: full.height - 2 * self.inset)
    self.inset = inset
    generation &+= 1
    let mask = layer.mask ?? Self.makeMask()
    Self.withoutActions {
      mask.cornerRadius = cornerRadius
      mask.frame = full.insetBy(dx: inset, dy: inset)
    }
    placedArea = full
    layer.mask = mask
    mask.removeAnimation(forKey: Self.key)
    guard animates else {
      if inset == 0, !keepsMask { layer.mask = nil }
      return
    }
    // Additive: the spring carries only the difference from where it was, so the area can change under it (the card
    // resizing while a Peek opens) without ending it (`place`).
    let to = mask.bounds.size
    let spring = PeekSpring.animation("bounds.size", from: NSValue(size: CGSize(width: from.width - to.width, height: from.height - to.height)),
                                      to: NSValue(size: .zero))
    spring.isAdditive = true
    mask.add(spring, forKey: Self.key)
    guard inset == 0, !keepsMask else { return }
    let generation = self.generation
    Task { @MainActor [weak self, weak layer, weak mask] in
      try? await Task.sleep(for: .seconds(spring.duration))
      guard let self, self.generation == generation, let layer, layer.mask === mask else { return }
      layer.mask = nil
    }
  }

  /// After the layer's bounds (or its area) change: the mask on the new area at once; a Peek spring under way goes on
  /// from there (it is additive), so a band following its card on every frame doesn't end it.
  func place(on layer: CALayer) {
    guard let mask = layer.mask else { return }
    let full = area(layer.bounds)
    guard full != placedArea else { return }
    placedArea = full
    Self.withoutActions { mask.frame = full.insetBy(dx: inset, dy: inset) }
  }

  private static let key = "dew.peek.cutBack"

  private static func makeMask() -> CALayer {
    let mask = CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    mask.cornerCurve = WindowCorners.layerCurve
    return mask
  }

  private static func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }
}

final class PeekCardEdgesView: NSView {
  struct Look: Equatable {
    var filled: Bool
    var color: CGColor
    var lineWidth: CGFloat
    var glow: CGColor
    var cornerRadius: CGFloat
  }

  private let shape = CALayer()
  private var look: Look?
  private var inset: CGFloat = 0
  /// Bumped on every change of glow: a fade's end only takes the shadow away if no later change came.
  private var glowGeneration = 0
  private static let keys = ["dew.peek.cutBack", "dew.peek.borderColor", "dew.peek.borderWidth", "dew.peek.shadowColor"]

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    shape.cornerCurve = WindowCorners.layerCurve
    shape.shadowOffset = .zero
    shape.shadowRadius = 4
    shape.shadowOpacity = 0
    layer?.addSublayer(shape)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let frame = bounds.insetBy(dx: inset, dy: inset)
    guard shape.frame != frame else { return }
    // A resize while it moves: the new size at once.
    shape.removeAnimation(forKey: "dew.peek.cutBack")
    Self.withoutActions { self.shape.frame = frame }
  }

  func show(_ new: Look, inset newInset: CGFloat) {
    let animates = AnimationPolicy.app.enabled
    // Animations turned off while something moves: where it ends, at once.
    if !animates, shape.animationKeys()?.isEmpty == false {
      for key in Self.keys { shape.removeAnimation(forKey: key) }
      glowGeneration &+= 1
      if let look, !look.filled, look.glow.alpha == 0 { Self.withoutActions { self.shape.shadowOpacity = 0 } }
    }
    if new != look {
      let old = look
      look = new
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      shape.cornerRadius = new.cornerRadius
      if new.filled {
        shape.backgroundColor = new.color
        shape.shadowOpacity = 0
      } else {
        // Each change from what shows now, on the spring.
        var glowFades = false
        if animates, let old, !old.filled {
          let shown = shape.presentation() ?? shape
          if old.color != new.color { ease("borderColor", from: shown.borderColor, to: new.color) }
          if old.lineWidth != new.lineWidth { ease("borderWidth", from: shown.borderWidth, to: new.lineWidth) }
          if old.glow != new.glow {
            ease("shadowColor", from: shown.shadowColor, to: new.glow)
            glowFades = old.glow.alpha > 0
          }
        }
        if old?.glow != new.glow { glowGeneration &+= 1 }
        shape.borderColor = new.color
        shape.borderWidth = new.lineWidth
        shape.shadowColor = new.glow
        // No glow: no shadow pass at all, once a fading one is out.
        if new.glow.alpha > 0 || glowFades {
          shape.shadowOpacity = 1
        } else {
          shape.shadowOpacity = 0
        }
        if glowFades, new.glow.alpha == 0 {
          let duration = PeekSpring.animation("shadowColor", from: nil, to: new.glow).duration
          let generation = glowGeneration
          Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, self.glowGeneration == generation else { return }
            Self.withoutActions { self.shape.shadowOpacity = 0 }
          }
        }
      }
      CATransaction.commit()
    }
    guard newInset != inset else { return }
    let from = (shape.presentation() ?? shape).bounds
    inset = newInset
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shape.frame = bounds.insetBy(dx: inset, dy: inset)
    CATransaction.commit()
    shape.removeAnimation(forKey: "dew.peek.cutBack")
    // Never laid out yet (it just appeared): where it is, with nothing to close in from.
    guard animates, bounds.width > 0, from.width > 0 else { return }
    shape.add(PeekSpring.animation("bounds", from: NSValue(rect: from), to: NSValue(rect: shape.bounds)), forKey: "dew.peek.cutBack")
  }

  private func ease(_ keyPath: String, from: Any?, to: Any) {
    shape.add(PeekSpring.animation(keyPath, from: from, to: to), forKey: "dew.peek.\(keyPath)")
  }

  private static func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }
}

final class ToolbarBandFillView: NSView {
  struct Look: Equatable {
    var tint: PaneToolbarTint
    var start: CGFloat
    var end: CGFloat
  }

  static let fadeDuration: CFTimeInterval = 0.2
  private var look: Look?
  /// `ToolbarBandFill.pageID` as of the last update.
  var pageID: UUID?
  /// The visible look's layer (on top of the fills); layers under it are earlier looks still fading out from under it.
  private var top: CAGradientLayer?
  /// Over the fills, along the bottom: never stretched to the band or removed with an old look.
  private let divider = CALayer()
  private var dividerHeight: CGFloat = 1
  private let cutBackMask = {
    // Its own corners are the band's, not its pane's: the pane's rounded top clips it at rest too.
    let mask = PeekCutBackMask()
    mask.keepsMask = true
    return mask
  }()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    divider.isHidden = true
    layer?.addSublayer(divider)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for sublayer in layer?.sublayers ?? [] where sublayer !== divider { sublayer.frame = bounds }
    placeDivider()
    CATransaction.commit()
    if let layer { cutBackMask.place(on: layer) }
  }

  /// The divider in `color` (nil: none), one pixel at `scale`.
  func showDivider(_ color: CGColor?, scale: CGFloat) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    divider.isHidden = color == nil
    divider.backgroundColor = color
    dividerHeight = 1 / max(1, scale)
    placeDivider()
    CATransaction.commit()
  }

  private func placeDivider() {
    divider.frame = CGRect(x: 0, y: bounds.height - dividerHeight, width: bounds.width, height: dividerHeight)
  }

  /// Cuts the band back with its card behind a Peek, on the Peek's spring: a mask the pane's size, `inset` in on every
  /// side, so its top corners and sides are the card's (`PeekCutBack`) and its bottom is past the band's.
  func cutBack(by inset: CGFloat, cornerRadius: CGFloat, pane: CGSize) {
    guard let layer else { return }
    // As wide as the band is now (it follows its card on every frame), as tall as the pane: the corners are the card's.
    cutBackMask.set(inset, cornerRadius: cornerRadius, on: layer,
                    area: { bounds in CGRect(x: 0, y: 0, width: bounds.width, height: pane.height) })
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // Frame and title-bar colours resolve per appearance.
    if let look, let top { configure(top, look) }
  }

  func show(_ new: Look, fade: Bool) {
    if new == look, !fade, let top {
      // Another page with the same look as a fade still running: its look at once, not the last page's fade.
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      top.removeAnimation(forKey: "fadeIn")
      CATransaction.commit()
      removeLayers(under: top)
      return
    }
    guard new != look, let host = layer else { return }
    let previous = look
    look = new
    let fill = CAGradientLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.frame = bounds
    configure(fill, new)
    host.insertSublayer(fill, below: divider)
    CATransaction.commit()
    top = fill
    // A new page in the pane, or only the gradient's span moved (a resize): at once. Also when the band turns from light to
    // dark or back, or its ink changes (`ToolbarInk.strong`): the controls on it change at once, and over the old fill
    // they'd be light on light (or dark on dark, or faint) for the whole fade.
    guard fade, let previous, previous.tint != new.tint, resolvedScheme(previous.tint) == resolvedScheme(new.tint),
          previous.tint.ink?.strong == new.tint.ink?.strong else {
      removeLayers(under: fill)
      return
    }
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self, weak fill] in
      guard let self, let fill, fill.superlayer != nil else { return }
      self.removeLayers(under: fill)
    }
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 0
    animation.toValue = 1
    animation.duration = Self.fadeDuration
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    fill.add(animation, forKey: "fadeIn")
    CATransaction.commit()
  }

  /// The appearance the band's controls take (the window's when the tint sets none).
  private func resolvedScheme(_ tint: PaneToolbarTint) -> ColorScheme {
    tint.colorScheme ?? (ColorMath.isDark(effectiveAppearance) ? .dark : .light)
  }

  private func removeLayers(under fill: CALayer) {
    guard let sublayers = layer?.sublayers, let index = sublayers.firstIndex(of: fill) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for below in sublayers[..<index] where below !== divider { below.removeFromSuperlayer() }
    CATransaction.commit()
  }

  private func configure(_ fill: CAGradientLayer, _ look: Look) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.startPoint = CGPoint(x: look.start, y: 0.5)
    fill.endPoint = CGPoint(x: look.end, y: 0.5)
    if let appearance = look.tint.appearance, case .gradient = appearance {
      // Sampled densely from the encoded-sRGB interpolation (the page's CSS one), whatever space Core Animation mixes in.
      let count = 33
      fill.colors = (0..<count).map { appearance.color(at: Double($0) / Double(count - 1)).cgColor }
      fill.locations = (0..<count).map { NSNumber(value: Double($0) / Double(count - 1)) }
    } else {
      var cg = CGColor(gray: 1, alpha: 1)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        cg = (NSColor(look.tint.color).usingColorSpace(.sRGB) ?? NSColor(look.tint.color)).cgColor
      }
      fill.colors = [cg, cg]
      fill.locations = nil
    }
    CATransaction.commit()
  }
}

/// Clip container for browser views (layer-clipped so Chromium's compositor layers are rounded too). Holds exactly the
/// browser being shown: other pages are removed from the container (never hidden via `isHidden` — the engine owns
/// visibility through `setVisible`, and a view outside any window lets Chromium throttle it).
final class BrowserContainerView: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = WindowCorners.layerCurve
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The page's edges relative to this container's edges (negative = past them: under a floating top bar).
  /// Kept relative so the page follows the container while its frame animates: `show` comes once, and a page framed
  /// for the final layout sat at its end size inside a still-moving container (leaving focus mode flickered
  /// the right side, shrank the page, then resized it).
  private var pageInsets = NSEdgeInsets()
  /// The container's size in the layout `show` was given (where an animation of its frame ends).
  private var targetSize: CGSize?
  /// The page's size while the container moves: resizing a Chromium page holds the window's frames until the page has
  /// drawn at the new size, so a page resized on every animation frame froze sidebar / focus mode / split animations
  /// (~0.28 s on real pages) and halved live resize's frame rate. While the container animates the page keeps
  /// the larger of its size and its end size and only the clip moves: no
  /// blank strip, one resize at each end. Through a live resize it grows ahead of the window and follows it at most
  /// every `liveResizeInterval`.
  private var heldSize: CGSize?
  private var lastResize: TimeInterval = 0
  private var attachedFresh = false
  /// The last `show` came with an animation: a direct change (a divider step) needs no hold.
  private var holdsThroughAnimation = false
  private var settleTimer: Timer?
  static let liveResizeInterval: TimeInterval = 0.1
  /// How far ahead of the window the page grows during a live resize (points).
  static let liveResizeSlack: CGFloat = 120

  /// - Parameters:
  ///   - frame: the page's frame for the container's final size.
  ///   - containerSize: that final size (defaults to the frame filling the container).
  ///   - animated: the container animates to that size (the page is held meanwhile); else the page just fits.
  func show(_ browserView: NSView?, frame: CGRect, containerSize: CGSize? = nil, animated: Bool = false) {
    for sub in subviews where sub !== browserView { sub.removeFromSuperview() }
    guard let browserView else {
      liveTop = nil
      attachedMidMotion = false
      return
    }
    let wasHere = browserView.superview === self
    if browserView.superview !== self {
      browserView.removeFromSuperview()
      addSubview(browserView)
      if ShellPerfCounters.enabled { ShellPerfCounters.browserAttaches += 1; ShellPerfCounters.touch() }
      // Its frame is from where it was before (another pane, a mini-window): not a size to keep.
      heldSize = nil
      attachedFresh = true
    }
    browserView.autoresizingMask = []
    let container = containerSize ?? CGSize(width: frame.maxX, height: frame.maxY)
    // An animated new top: the page stays where it is until the probe's first frame moves it (it was framed at the end
    // top here, a turn before the probe's frames began: a 40 pt jump on the first frames of focus mode and split screen).
    // A page attached now starts where the probe stands, not at a frame it brought from another host.
    if let link = topLink, liveTop == nil {
      if wasHere, animated, abs(frame.minY - browserView.frame.minY) > 0.5 {
        liveTop = browserView.frame.minY
      } else if !wasHere, let top = link.top, abs(frame.minY - top) > 0.5 {
        liveTop = top
      }
    }
    // A direct change once the top has arrived (a window resize, a divider step), or one that sets another top itself
    // (the motion replaced by a layout without animation): the motion is over, the page fits now rather than at the
    // settle pass. A re-show without animation to the same moving top keeps it.
    if !animated, wasHere, let top = liveTop, top == frame.minY || abs(frame.minY - pageInsets.top) > 0.5 {
      liveTop = nil
      attachedMidMotion = false
      heldSize = nil
    }
    // A page attached while the top moves, seeded here or by the page before it, reaches down to the bottom (`reach`);
    // set afresh for each page.
    if !wasHere { attachedMidMotion = topLink != nil && liveTop != nil }
    pageInsets = NSEdgeInsets(top: frame.minY, left: frame.minX, bottom: container.height - frame.maxY, right: container.width - frame.maxX)
    // A re-show with the same target mid-animation (the browser created a turn later, an observation re-run) isn't the
    // end of the animation: it keeps the hold.
    if animated || targetSize != container { holdsThroughAnimation = animated }
    targetSize = container
    placePage()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placePage()
    if let layer { cutBackMask.place(on: layer) }
  }

  /// How far the page is cut back behind a Peek, on every side (a mask): it stays where it is, at its size.
  private let cutBackMask = PeekCutBackMask()

  /// Cuts the page back by `inset` on every side on the Peek's spring (`PeekSpring`), or brings its edges back (0).
  func cutBack(by inset: CGFloat, cornerRadius: CGFloat) {
    guard let layer else { return }
    cutBackMask.set(inset, cornerRadius: cornerRadius, on: layer)
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    placePage()
  }

  private func pageSize(in container: CGSize) -> CGSize {
    CGSize(width: max(0, container.width - pageInsets.left - pageInsets.right),
           height: max(0, container.height - pageInsets.top - pageInsets.bottom))
  }

  /// Frames the page from the container's current bounds (flipped: y from the top).
  private func placePage(settled: Bool = false) {
    // Settled: the probe stood still for the timer's while (or never moved), so the top is where the layout says;
    // cleared first, so this pass ends the hold (else it armed one more timer), with no page here too.
    if settled {
      liveTop = nil
      attachedMidMotion = false
    }
    guard let page = subviews.first else { return }
    // A spring's last frames wobble within half a point of its end: the page fits the end (each sub-point refit was a
    // page resize, several per sidebar toggle).
    let atTarget = targetSize.map { abs($0.width - bounds.width) < 0.5 && abs($0.height - bounds.height) < 0.5 } ?? true
    let wobble = !settled && holdsThroughAnimation && !inLiveResize && targetSize != nil && atTarget
    let exact = pageSize(in: bounds.size)
    let fit = wobble ? pageSize(in: targetSize ?? bounds.size) : exact
    let current = attachedFresh ? fit : page.frame.size
    attachedFresh = false
    var size = fit
    if !settled, inLiveResize {
      let held = heldSize ?? current
      let ahead = CGSize(width: fit.width + Self.liveResizeSlack, height: fit.height + Self.liveResizeSlack)
      let recent = ProcessInfo.processInfo.systemUptime - lastResize < Self.liveResizeInterval
      if fit.width > held.width || fit.height > held.height {
        // The window outgrew it (the card would show a strip it doesn't cover): at once, ahead of the window both ways.
        size = CGSize(width: max(held.width, ahead.width), height: max(held.height, ahead.height))
      } else if recent || held.width - fit.width <= 2 * Self.liveResizeSlack && held.height - fit.height <= 2 * Self.liveResizeSlack {
        size = held
      } else {
        // Well past the shrinking window: it follows, still ahead of it (a step back needs no resize).
        size = ahead
      }
    } else if !settled, (!atTarget && holdsThroughAnimation) || topMoving {
      let end = targetSize.map { pageSize(in: $0) } ?? fit
      let held = heldSize ?? current
      // From where its top is now down to the container's bottom: a page attached while the top moves (another tab, a
      // browser made a turn later) is no shorter than that. Only that page: one that was here keeps its held size
      // (following the top, it was resized near the end of a motion).
      let reach = attachedMidMotion ? max(0, bounds.height - (liveTop ?? pageInsets.top) - pageInsets.bottom) : 0
      // Both held, the width too, whatever the last update's animation: a later update without one (a second pass of the
      // same change) fitted the width to the card's on its way, three resizes in a sidebar slide. A direct
      // resize while the top still moves fits once the top has arrived (`slidePageTop`).
      let width = max(held.width, end.width, fit.width)
      let height = max(held.height, end.height, fit.height, reach)
      // A page attached mid-motion, held in whole points: at a fractional size (`reach`, its first width) it was left a
      // point too tall once fitted, a point more with each such attach. Only that page: rounding one that was
      // here would resize it as the motion starts.
      size = attachedMidMotion ? CGSize(width: width.rounded(.up), height: height.rounded(.up)) : CGSize(width: width, height: height)
    }
    // Sized to the end while the card is a fraction of a point off it: fitted exactly once the card stands still.
    if size == exact, liveTop == nil {
      heldSize = nil
      settleTimer?.invalidate()
      settleTimer = nil
    } else {
      heldSize = size
      // An animation's last frame can stop short of the layout's size (rounding) and a live resize can pause: the page
      // fits once its container has stood still (0.4 s, a live resize 0.6 s: a busy Mac's frames and steps come slower).
      settleTimer?.invalidate()
      let timer = Timer(timeInterval: inLiveResize ? 0.6 : 0.4, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated { self?.placePage(settled: true) }
      }
      RunLoop.main.add(timer, forMode: .common)   // live resize runs the event-tracking mode
      settleTimer = timer
    }
    let frame = CGRect(origin: CGPoint(x: pageInsets.left, y: liveTop ?? pageInsets.top), size: size)
    if page.frame != frame {
      if page.frame.size != size { lastResize = ProcessInfo.processInfo.systemUptime }
      if ShellPerfCounters.enabled {
        ShellPerfCounters.pageFrameWrites += 1
        if page.frame.size != size { ShellPerfCounters.pageResizes += 1 }
        ShellPerfCounters.touch()
      }
      page.frame = frame
    }
  }

  func hideAll() {
    for sub in subviews { sub.removeFromSuperview() }
    // No page to move: a page attached later starts from the probe, not from this one's motion.
    liveTop = nil
    attachedMidMotion = false
  }

  /// The page's top inset as it moves (`topLink`, `slidePageTop`): entering or leaving focus mode the page's top moves
  /// with the band's edge, on the same frames, instead of jumping to its end at the first one. The page is moved, not
  /// resized, meanwhile (it keeps the larger of its sizes, as through the container's own animation) and fits once at
  /// the end.
  private var liveTop: CGFloat?
  /// The probe that drives `liveTop` (the main pane; other hosts' pages take their top at once).
  weak var topLink: PageTopLink?
  /// Until the settle pass clears the live top, not while it differs from the inset: a top laid out rounded, then
  /// exact, on each frame met the inset early on its rounded pass, which fitted the page ~170 ms before the end and the
  /// exact pass held it again. A direct change once the top has arrived ends it at once (`show`).
  private var topMoving: Bool { liveTop != nil }
  /// The page came while the top moved (`reach`).
  private var attachedMidMotion = false

  /// Exactly the probe's height, not rounded to pixels: rounded, it cost a third of focus mode's frames.
  func slidePageTop(to top: CGFloat) {
    // No page yet (made a turn later): nothing to move, and a live top left here would mark the page that comes as
    // attached mid-motion. It starts from the probe (`PageTopLink.top`) if the top still moves then.
    guard liveTop != top, !subviews.isEmpty else { return }
    liveTop = top
    placePage()
    // At the inset: the motion has arrived if it's still there a turn later (a rounded pass that meets the inset early
    // is moved off it before then). The page fits then, not at the settle pass 0.4 s on, which left it 40 pt taller
    // (and wider with a docked sidebar) than its card after every motion.
    guard top == pageInsets.top else { return }
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let now = self.liveTop, now == top, now == self.pageInsets.top else { return }
        self.placePage(settled: true)
      }
    }
  }
}

/// `PaneContent`'s link from the page's top-inset probe to its container.
@MainActor final class PageTopLink {
  weak var container: BrowserContainerView?
  /// The probe's height now (the page's top as it moves): where a page attached mid-motion starts.
  var top: CGFloat?
}

final class PageTopProbeView: NSView {
  var link: PageTopLink?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    link?.top = newSize.height
    link?.container?.slidePageTop(to: newSize.height)
  }
}

final class PresentationCoverView: NSView {
  private var shown = false
  /// Still taking clicks: shown, or fading (a click mid-fade must not reach a page half out of sight).
  private var blocking = false
  private var fadeGeneration = 0

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.opacity = 0
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Takes the clicks over the page only while it covers it.
  override func hitTest(_ point: NSPoint) -> NSView? { blocking ? super.hitTest(point) : nil }

  func update(color: NSColor?, fade: Bool) {
    guard let layer else { return }
    if let color {
      effectiveAppearance.performAsCurrentDrawingAppearance { layer.backgroundColor = color.cgColor }
      guard !shown else { return }
      shown = true
      blocking = true
      fadeGeneration += 1
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.removeAllAnimations()
      isHidden = false
      layer.opacity = 1
      CATransaction.commit()
    } else {
      guard shown else { return }
      shown = false
      fadeGeneration += 1
      let generation = fadeGeneration
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let from = layer.presentation()?.opacity ?? layer.opacity
      layer.opacity = 0
      if fade {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = 0
        animation.duration = 0.12
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.setCompletionBlock { [weak self] in
          guard let self, self.fadeGeneration == generation else { return }
          self.blocking = false
          self.isHidden = true
        }
        layer.add(animation, forKey: "reveal")
      } else {
        layer.removeAllAnimations()
        blocking = false
        isHidden = true
      }
      CATransaction.commit()
    }
  }
}

/// Peek's spring in Core Animation (`PeekModalContainer.openSpring`), for what's animated on layers: the Peek's page
/// opening, the blur shrinking with the page.
enum PeekSpring {
  /// Peek's spring, on the curve of `spring(response:dampingFraction:)`.
  static let response: Double = 0.42
  static let dampingFraction: Double = 0.8

  /// SwiftUI's `spring(response:dampingFraction:)` as Core Animation's: stiffness (2π / response)², damping
  /// 4π · fraction / response, mass 1.
  static func animation(_ keyPath: String, from: Any?, to: Any) -> CASpringAnimation {
    let animation = CASpringAnimation(keyPath: keyPath)
    animation.mass = 1
    animation.stiffness = pow(2 * .pi / response, 2)
    animation.damping = 4 * .pi * dampingFraction / response
    animation.fromValue = from
    animation.toValue = to
    animation.duration = animation.settlingDuration
    return animation
  }

  /// `layer` (a view's, `size` big) scaled to `scale` about its centre: a view's layer turns about its anchor point (its
  /// corner for AppKit's), so move the centre there, scale, move back.
  static func transform(scale: CGSize, of layer: CALayer, size: CGSize) -> CATransform3D {
    guard scale != CGSize(width: 1, height: 1) else { return CATransform3DIdentity }
    let pivot = CGPoint(x: (0.5 - layer.anchorPoint.x) * size.width, y: (0.5 - layer.anchorPoint.y) * size.height)
    var target = CATransform3DMakeTranslation(pivot.x, pivot.y, 0)
    target = CATransform3DScale(target, scale.width, scale.height, 1)
    return CATransform3DTranslate(target, -pivot.x, -pivot.y, 0)
  }
}
