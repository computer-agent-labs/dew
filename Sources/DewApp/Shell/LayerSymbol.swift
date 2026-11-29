import AppKit
import DewCore
import SwiftUI

/// An SF Symbol shown by Core Animation layers, for a symbol whose name or colour changes inside the shell's animated
/// transactions: the focus-mode button (its ink follows the band it's on, which changes as split screen opens; its
/// symbol, as focus mode turns on) and the sidebar's "Main" header (its icon, as split screen closes).
///
/// Why (shell-perf): drawn by SwiftUI, such a symbol was redrawn on every frame of the slide (its
/// colour, or a blend of two symbols), and every redraw of a layer that small waited ~9 ms on the main thread for the
/// render server to free a shared surface: 17 redraws a split-screen toggle, a quarter of its frame lag. Here SwiftUI
/// renders each symbol's shape once (`ImageRenderer`, the coverage SwiftUI draws), used as a layer's mask; the layer's
/// colour is the ink. A new ink animates the colour, a new symbol cross-fades two such layers, both in the render
/// server on the change's own SwiftUI animation (the curve AppKit derives from it, `NSAnimationContext.animate(_:)`).
/// A hidden SwiftUI `Image` of the same symbol lays it out, so its size and baseline are the image's.
struct LayerSymbol: View {
  let name: String
  let color: Color
  let font: Font

  var body: some View {
    Image(systemName: name).font(font)
      .hidden()
      .overlay { LayerSymbolView(name: name, color: color, font: font) }
      .accessibilityHidden(true)
  }
}

private struct LayerSymbolView: NSViewRepresentable {
  let name: String
  let color: Color
  let font: Font
  @Environment(\.hoverScale) private var hoverScale

  func makeNSView(context: Context) -> LayerSymbolNSView { LayerSymbolNSView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: LayerSymbolNSView, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions(by: .zero)
  }

  func updateNSView(_ view: LayerSymbolNSView, context: Context) {
    let transaction = context.transaction
    let animation = transaction.disablesAnimations || !AnimationPolicy.app.enabled ? nil : transaction.animation
    view.show(name: name, font: font, color: color.resolve(in: context.environment), animation: animation,
              detailScale: hoverScale)
  }
}

final class LayerSymbolNSView: NSView {
  /// One symbol's layer: its colour fills the symbol's shape (the mask).
  private final class Glyph {
    let layer = CALayer()
    let mask = CALayer()
    let name: String
    /// Fading out (a newer symbol replaced it): removed once its fade ends.
    var leaving = false
    /// Counts this glyph's fades: only the current one's completion may remove it (a replaced animation's completion
    /// runs too, as soon as it's replaced).
    var fade = 0

    init(name: String) {
      self.name = name
      layer.mask = mask
      mask.contentsGravity = .resizeAspect
    }
  }

  private var glyphs: [Glyph] = []
  private var font: Font?
  private var detailScale: CGFloat = 1
  /// A layer-backed view no one sees, whose alpha AppKit animates on a SwiftUI animation: the animation it makes is
  /// copied for the glyphs' own properties (colour, opacity), so they move on the same curve.
  private let probe = NSView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    probe.wantsLayer = true
    probe.frame = .zero
    addSubview(probe)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    for glyph in glyphs { renderMask(glyph) }
  }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for glyph in glyphs {
      glyph.layer.frame = bounds
      glyph.mask.frame = glyph.layer.bounds
    }
    CATransaction.commit()
  }

  /// Shows `name` in `color`: at once, or on `animation` (a new colour animates the colour; a new symbol fades in as the
  /// shown ones fade out from wherever they are). `detailScale`: the shape drawn that much finer (a hovered button
  /// grows 1.2×).
  func show(name: String, font: Font, color: Color.Resolved, animation: Animation?, detailScale: CGFloat) {
    let reshape = font != self.font || detailScale != self.detailScale
    self.font = font
    self.detailScale = detailScale
    let cgColor = color.cgColor

    if let top = glyphs.last, top.name == name, !top.leaving {
      if reshape { glyphs.forEach(renderMask) }
      // Same symbol: its colour moves to the new one (the other glyphs are leaving with their own colours).
      guard top.layer.backgroundColor != cgColor else { return }
      setColor(cgColor, of: top, template: animation.flatMap(caAnimation(for:)))
      return
    }
    let template = animation.flatMap(caAnimation(for:))

    let glyph = Glyph(name: name)
    glyph.layer.frame = bounds
    glyph.mask.frame = bounds
    renderMask(glyph)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glyph.layer.backgroundColor = cgColor
    layer?.addSublayer(glyph.layer)
    CATransaction.commit()
    let shown = glyphs
    glyphs.append(glyph)
    guard let template, window != nil, !shown.isEmpty else {
      for old in shown { old.layer.removeFromSuperlayer() }
      glyphs = [glyph]
      return
    }
    glyph.layer.opacity = 0
    fade(glyph, to: 1, template: template)
    for old in shown {
      old.leaving = true
      fade(old, to: 0, template: template) { [weak self, weak old] in
        guard let self, let old, old.leaving else { return }
        old.layer.removeFromSuperlayer()
        self.glyphs.removeAll { $0 === old }
      }
    }
  }

  /// The Core Animation curve of `animation`: the shell's springs exactly (stiffness and damping of `fastSnap` and
  /// `slowSmooth` at the app's length, mass 1, as `PeekSpring` makes Peek's), else the animation AppKit makes for it (an alpha change of
  /// `probe`), or nil (the change snaps). A hidden probe made none: the probe is a zero-size view, shown.
  private func caAnimation(for animation: Animation) -> CABasicAnimation? {
    // Through `AnimationPolicy` a token comes at the app's length (`Motion.scaled`); a raw one as designed.
    let tokens = [(Animation.fastSnap, Animation.fastSnapResponse), (Animation.slowSmooth, Animation.slowSmoothResponse)]
    let lengths = tokens.flatMap { token, designed in [(Motion.scaled(token), Motion.response(designed)), (token, designed)] }
    for (token, response) in lengths where animation == token {
      let spring = CASpringAnimation()
      spring.mass = 1
      spring.stiffness = pow(2 * .pi / response, 2)
      spring.damping = 4 * .pi / response
      spring.duration = spring.settlingDuration  // motion: the spring is built at the app's response
      return spring
    }
    guard window != nil, let probeLayer = probe.layer else { return nil }
    probe.alphaValue = 0
    NSAnimationContext.animate(animation) { probe.animator().alphaValue = 1 }
    // Only a basic or spring animation, whose endpoints can be given for another property; anything else snaps.
    let made = probeLayer.animationKeys()?.lazy.compactMap { probeLayer.animation(forKey: $0) as? CABasicAnimation }.first
    let template = made?.copy() as? CABasicAnimation
    // Developer mode's Slow motion stretched the SwiftUI curve for SwiftUI's clock (`Motion.developerClockFactor`); on a
    // layer the window's clock slows it already, so that part comes off.
    if let template, Motion.developerClockFactor != 1 { template.speed *= Float(Motion.developerClockFactor) }
    probeLayer.removeAllAnimations()
    probe.alphaValue = 1
    return template
  }

  /// Animates `key` of `layer` from where it shows now to `value` (set as its model value), on `template`'s curve.
  private func animate(_ layer: CALayer, key: String, to value: Any, from current: Any?, template: CABasicAnimation,
                       completion: (@MainActor () -> Void)? = nil) {
    let animation = template.copy() as! CABasicAnimation
    animation.keyPath = key
    animation.fromValue = current
    animation.toValue = value
    animation.isRemovedOnCompletion = true
    // Its start shows until it begins: removed, a first frame drawn before its begin time showed the model value, the
    // new symbol at full.
    animation.fillMode = .backwards
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if let completion { CATransaction.setCompletionBlock { MainActor.assumeIsolated { completion() } } }
    layer.setValue(value, forKey: key)
    layer.add(animation, forKey: key)
    CATransaction.commit()
  }

  private func setColor(_ color: CGColor, of glyph: Glyph, template: CABasicAnimation?) {
    guard let template else {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      glyph.layer.removeAnimation(forKey: "backgroundColor")
      glyph.layer.backgroundColor = color
      CATransaction.commit()
      return
    }
    let current = glyph.layer.presentation()?.backgroundColor ?? glyph.layer.backgroundColor
    animate(glyph.layer, key: "backgroundColor", to: color, from: current, template: template)
  }

  /// Fades `glyph` from the opacity it shows now; `completion` runs only if this is still its latest fade when it ends.
  private func fade(_ glyph: Glyph, to opacity: Float, template: CABasicAnimation,
                    completion: (@MainActor () -> Void)? = nil) {
    glyph.fade += 1
    let generation = glyph.fade
    let current = glyph.layer.presentation()?.opacity ?? glyph.layer.opacity
    animate(glyph.layer, key: "opacity", to: opacity, from: current, template: template) { [weak glyph] in
      guard let glyph, glyph.fade == generation else { return }
      completion?()
    }
  }

  /// The symbol's shape as SwiftUI draws it, at the window's scale (times `detailScale`), as the glyph's mask.
  private func renderMask(_ glyph: Glyph) {
    guard let font else { return }
    let scale = (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2) * max(1, detailScale)
    let renderer = ImageRenderer(content: Image(systemName: glyph.name).font(font).foregroundStyle(Color.black))
    renderer.scale = scale
    renderer.isOpaque = false
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glyph.mask.contents = renderer.cgImage
    glyph.mask.contentsScale = scale
    CATransaction.commit()
  }
}
