#if DEW_MAX_GLASS
import AppKit
import QuartzCore
import SwiftUI

/// Our glass behind a view, in `shape` (the twin's `liquidGlass(in:)`, MaxGlass.swift): a `MaxGlassView` the size of the
/// view, cut to the shape.
struct MaxGlassBackground<S: Shape>: View {
  let shape: S
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  /// Read so a window turning opaque or see-through (`MaxGlassWallpaperView`) re-checks the backdrop's sampling.
  @Environment(\.maxGlassWallpaperWindow) private var wallpaperWindow
  @Environment(\.maxGlassParked) private var parked

  var body: some View {
    MaxGlassRepresentable(outline: MaxGlassOutline(shape), dark: colorScheme == .dark, wallpaperWindow: wallpaperWindow,
                          parked: parked)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

/// Apple's thin edge line on a small glass (`MaxGlassRim`: the tooltips, a page's hover card, a folder peek), over the
/// glass's fill so the fill can't wash it out (under the 65 % / 85 % fill a line on the glass's own layer showed at a
/// third of its strength in light and next to none in dark). The inner half of a stroke
/// two device pixels wide, so one device pixel on the shape's edge at any scale; static, drawn once. None over Apple's glass (⌃⌥⌘G), which draws its
/// own, nor in the other arms.
public struct MaxGlassRimOverlay<S: Shape>: View {
  let shape: S
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale

  public init(_ shape: S) { self.shape = shape }

  public var body: some View {
    if MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop) {
      let (white, alpha) = MaxGlassRim.colour(dark: colorScheme == .dark)
      shape.stroke(Color(white: white, opacity: alpha), lineWidth: MaxGlassRim.lineWidth(displayScale: displayScale))
        .clipShape(shape)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

/// Apple's lift round a glass on the frame: its soft drop shadow (`MaxGlassRim.liftAlpha`) and its dark contact line
/// (`MaxGlassRim.contactAlpha`: the outer half of a stroke two device pixels wide, so one device pixel just outside the
/// shape at any scale), both masked to the outside, so nothing of either lies on the glass (a shadow under a translucent
/// fill shows through it). None over Apple's glass, which draws its own, nor in the other arms.
public struct MaxGlassContactRimOverlay<S: Shape>: View {
  let shape: S
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale

  public init(_ shape: S) { self.shape = shape }

  public var body: some View {
    if MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop) {
      let dark = colorScheme == .dark
      ZStack {
        shape.fill(Color.black.opacity(MaxGlassRim.liftAlpha(dark: dark)))
          .blur(radius: MaxGlassRim.liftBlur)
          .offset(y: MaxGlassRim.liftOffset)
        shape.stroke(Color.black.opacity(MaxGlassRim.contactAlpha(dark: dark)), lineWidth: MaxGlassRim.lineWidth(displayScale: displayScale))
      }
        .maskedOutside(reach: MaxGlassRim.liftReach) { shape.fill(Color.black) }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}

/// How a glass is cut: a corner radius on the layer for the shapes Dew's glass uses (no extra pass), a mask for any other.
public enum MaxGlassOutline {
  case rect(radius: CGFloat, continuous: Bool)
  case capsule
  case circle
  case path(AnyShape)

  public init<S: Shape>(_ shape: S) {
    switch shape {
    case is Rectangle: self = .rect(radius: 0, continuous: false)
    case let r as RoundedRectangle: self = .rect(radius: r.cornerSize.width, continuous: r.style == .continuous)
    case is Capsule: self = .capsule
    case is Circle: self = .circle
    default: self = .path(AnyShape(shape))
    }
  }

  /// Whether `other` cuts the same way (a free path never counts as the same: it's rare and can't be compared).
  func sameCut(as other: MaxGlassOutline) -> Bool {
    switch (self, other) {
    case let (.rect(a, c), .rect(b, d)): a == b && c == d
    case (.capsule, .capsule), (.circle, .circle): true
    default: false
    }
  }

  /// The corner radius and curve for a box of `size` (none for a free path: that one takes a mask).
  func corner(in size: CGSize) -> (CGFloat, CALayerCornerCurve) {
    switch self {
    case let .rect(radius, continuous): (radius, continuous ? .continuous : .circular)
    case .capsule: (min(size.width, size.height) / 2, .continuous)
    case .circle: (min(size.width, size.height) / 2, .circular)
    case .path: (0, .circular)
    }
  }

  /// A free path's cut for the hosted layer `layer` of a flipped view (`MaxGlassView`, `MaxGlassMaterialView`): `shape`
  /// laid out top-left based, as SwiftUI gives it, then turned the way `layer`'s sublayers really lie. Whether they lie
  /// top-down isn't the layer's own `isGeometryFlipped` but the count of flips from it up to the window (`liesTopDown`):
  /// AppKit flips the layers of the views above it as it pleases. Both views cut the same way here (one flipped
  /// the path and the other didn't, so a shape that differs top to bottom came out upside down in one of them). Laid out
  /// again when the view moves to another superview.
  @MainActor static func mask(_ shape: AnyShape, in bounds: CGRect, for layer: CALayer) -> CGPath {
    let path = shape.path(in: bounds).cgPath
    guard !liesTopDown(layer) else { return path }
    var flip = CGAffineTransform(translationX: 0, y: bounds.minY + bounds.maxY).scaledBy(x: 1, y: -1)
    return path.copy(using: &flip) ?? path
  }

  /// Whether `layer`'s sublayers (and its mask) lie top-down on screen: an odd number of flipped layers from it up to
  /// the top of its tree, which the window draws bottom-up (Core Animation's own way on the Mac).
  static func liesTopDown(_ layer: CALayer) -> Bool {
    var flipped = false
    var next: CALayer? = layer
    while let current = next {
      if current.isGeometryFlipped { flipped.toggle() }
      next = current.superlayer
    }
    return flipped
  }
}

private struct MaxGlassRepresentable: NSViewRepresentable {
  let outline: MaxGlassOutline
  let dark: Bool
  let wallpaperWindow: Bool
  let parked: Bool

  func makeNSView(context: Context) -> MaxGlassView {
    let view = MaxGlassView()
    view.outline = outline
    view.dark = dark
    view.parked = parked
    return view
  }

  func updateNSView(_ view: MaxGlassView, context: Context) {
    view.outline = outline
    view.dark = dark
    view.parked = parked
    view.matchWindowOpacity()
  }
}

/// Our own glass: a WindowServer-aware backdrop layer (it sees the wallpaper, other apps' windows and our own layers
/// under it, with no permission) running our filter chain (`MaxGlassRecipe`), cut to a shape. Apple's Liquid Glass is
/// the same kind of layer with its `glassBackground` filter at half the window's resolution (probe, a
/// development Mac on macOS 27.0.1); ours is there to ask WindowServer for less.
///
/// With Reduce Transparency on it draws no backdrop: the fills over it go opaque-looking on their own, as with the
/// system's glass (`MaxGlassRecipe.reducedFill`).
///
/// Like Apple's, it changes colour when its window stops being key (`MaxGlassKeyLook`; a child panel's glass follows its
/// owner window): the filter chain is set again then, and only then (no per-frame cost). Apple's thin edge line on the
/// small glass is drawn over the fill, by the surface (`MaxGlassRimOverlay`), not here.
final class MaxGlassView: NSView {
  /// SwiftUI hands the outline over on every update (each frame of a sidebar slide, for every tile): lay out again only
  /// when the cut really changed, so a glass that just moves costs no layer work.
  var outline: MaxGlassOutline = .rect(radius: 0, continuous: false) {
    didSet { if !outline.sameCut(as: oldValue) { cutChanged = true; needsLayout = true } }
  }
  private var cutChanged = true
  private var laidOutSize: CGSize?
  var dark = false { didSet { if dark != oldValue { applyRecipe() } } }
  /// The window's key look (`MaxGlassKeyLook`).
  private(set) var keyLook = true { didSet { if keyLook != oldValue { applyRecipe() } } }
  /// A child panel's top-level window, watched for its key and main changes (nil in a main window: its own are watched).
  private(set) weak var watchedOwner: NSWindow?
  /// The owner's observers, by token: removed when the owner changes, the view leaves its window, or the view goes.
  let ownerObservers = MaxGlassObservers()
  /// Parked off the window (`maxGlassParked`): the backdrop goes off half a second later, once any slide out has surely
  /// ended, and back on at once when it's unparked (the same update that starts the slide in).
  var parked = false {
    didSet {
      guard parked != oldValue else { return }
      parkWork?.cancel()
      parkWork = nil
      if parked {
        let work = DispatchWorkItem { [weak self] in
          MainActor.assumeIsolated {
            guard let self, self.parked else { return }
            self.backdropOff = true
            self.updateEnabled()
          }
        }
        parkWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
      } else {
        backdropOff = false
        updateEnabled()
      }
    }
  }
  private var parkWork: DispatchWorkItem?
  private var backdropOff = false

  private let root = CALayer()
  private let backdrop: CALayer = MaxGlassRecipe.makeBackdrop()
  /// The spatial trial's wide blur (`--dew-glass-test=spatial`, `MaxGlassSpatial.live`): a second backdrop in
  /// `backdrop`'s group (one capture, shared), above it at the tail's weight; nil without the switch (the default).
  /// Shown only with the key look while colour set `c3` shows.
  private let tail: CALayer? = MaxGlassSpatial.liveTrial ? MaxGlassRecipe.makeBackdrop() : nil
  /// The light glass's milky veil over the blur (Apple's face fill colour), clear in dark glass; with Reduce
  /// Transparency, the solid stand-in for the whole glass.
  private let tone = CALayer()
  private var shapeMask: CAShapeLayer?
  private var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

  override init(frame: NSRect) {
    super.init(frame: frame)
    // A layer-hosting view: its layer is set before wantsLayer, and AppKit never draws into it.
    layer = root
    wantsLayer = true
    root.isGeometryFlipped = true   // the view is flipped; a hosted layer isn't by itself (a free path's cut: `MaxGlassOutline.mask`)
    root.addSublayer(backdrop)
    if let tail {
      tail.setValue(backdrop.value(forKey: "groupName"), forKey: "groupName")
      root.addSublayer(tail)
    }
    root.addSublayer(tone)
    applyRecipe()
    // A selector observer: the notification centre drops it when the view goes.
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
                                                      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    for name in MaxGlassKeyLook.appNotifications {
      NotificationCenter.default.addObserver(self, selector: #selector(keyStateChanged), name: name, object: nil)
    }
    // ⌃⌥⌘C (`MaxGlassColourSet`): the chain again in the new colour set, once.
    NotificationCenter.default.addObserver(self, selector: #selector(colourSetChanged), name: MaxGlassColourSet.didChange,
                                           object: nil)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  @objc private func keyStateChanged() {
    watchOwner()
    keyLook = MaxGlassKeyLook.of(window)
  }

  /// Watches a child panel's owner for key and main changes; a no-op while it's the same one.
  private func watchOwner() {
    let top: NSWindow? = window.map { MaxGlassKeyLook.owner(of: $0) }
    let owner: NSWindow? = top === window ? nil : top
    guard owner !== watchedOwner else { return }
    watchedOwner = owner
    // By token, so the window's own observers (the same names, `object:` the window) are never touched.
    ownerObservers.replace(with: owner.map { owner in
      MaxGlassKeyLook.windowNotifications.map { name in
        NotificationCenter.default.addObserver(forName: name, object: owner, queue: nil) { [weak self] _ in
          MainActor.assumeIsolated { self?.keyStateChanged() }
        }
      }
    } ?? [])
  }

  @objc private func colourSetChanged() { applyRecipe() }

  @objc private func displayOptionsChanged() {
    reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    applyRecipe()
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// In an opaque window (wallpaper glass) there's nothing behind the window to see: the backdrop samples only the
  /// window's own layers, without WindowServer's behind-window capture. In a see-through window it sees what's behind.
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if let window {
      for name in MaxGlassKeyLook.windowNotifications + MaxGlassKeyLook.orderNotifications {
        NotificationCenter.default.removeObserver(self, name: name, object: window)
      }
    }
  }

  /// Under another superview or in another window the layers above may flip otherwise (a host laid out before it went
  /// in its window counted a shorter chain): a free path's cut is laid out again (`MaxGlassOutline.mask`).
  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    if case .path = outline { cutChanged = true; needsLayout = true }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if case .path = outline { cutChanged = true; needsLayout = true }
    matchWindowOpacity()
    if let window {
      for name in MaxGlassKeyLook.windowNotifications + MaxGlassKeyLook.orderNotifications {
        NotificationCenter.default.addObserver(self, selector: #selector(keyStateChanged), name: name, object: window)
      }
    }
    keyStateChanged()
  }

  /// Also when the window turns opaque or see-through while this glass shows (its screen's picture became readable or
  /// not): SwiftUI updates the view then, after the window's opacity has changed.
  func matchWindowOpacity() {
    guard let window, MaxGlassRecipe.isSupported else { return }
    let aware = !window.isOpaque
    for layer in [backdrop] + [tail].compactMap({ $0 })
    where (layer.value(forKey: "windowServerAware") as? Bool) != aware {
      layer.setValue(aware, forKey: "windowServerAware")
    }
  }

  override func layout() {
    super.layout()
    // A move alone (the same size and cut) leaves the layers as they are.
    guard cutChanged || laidOutSize != bounds.size else { return }
    cutChanged = false
    laidOutSize = bounds.size
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let bounds = self.bounds
    backdrop.frame = bounds
    tail?.frame = bounds
    tone.frame = bounds
    switch outline {
    case let .rect(radius, continuous): cut(radius: radius, curve: continuous ? .continuous : .circular)
    case .capsule: cut(radius: min(bounds.width, bounds.height) / 2, curve: .continuous)
    case .circle: cut(radius: min(bounds.width, bounds.height) / 2, curve: .circular)
    case let .path(shape):
      root.cornerRadius = 0
      root.masksToBounds = false
      let mask = shapeMask ?? CAShapeLayer()
      mask.frame = bounds
      mask.path = MaxGlassOutline.mask(shape, in: bounds, for: root)
      if shapeMask == nil { shapeMask = mask; root.mask = mask }
    }
    updateEnabled(transaction: false)
  }

  /// The backdrop on unless Reduce Transparency is on, the glass has no size or it's parked off the window.
  private func updateEnabled(transaction: Bool = true) {
    if transaction { CATransaction.begin(); CATransaction.setDisableActions(true) }
    let on = !reduceTransparency && !backdropOff && bounds.width >= 1 && bounds.height >= 1
    MaxGlassRecipe.setEnabled(backdrop, on)
    if let tail { MaxGlassRecipe.setEnabled(tail, on && !tail.isHidden) }
    if transaction { CATransaction.commit() }
  }

  private func cut(radius: CGFloat, curve: CALayerCornerCurve) {
    if shapeMask != nil { root.mask = nil; shapeMask = nil }
    root.cornerRadius = radius
    root.cornerCurve = curve
    root.masksToBounds = true
  }

  private func applyRecipe() {
    MaxGlassRecipe.apply(to: backdrop, tail: tail, tone: tone, dark: dark, key: keyLook, reduceTransparency: reduceTransparency)
    cutChanged = true   // the backdrop's on/off follows Reduce Transparency, set in layout
    needsLayout = true
  }
}

/// Block observers held by token: removed when replaced, or when the holder (and so this) goes.
final class MaxGlassObservers {
  private(set) var tokens: [NSObjectProtocol] = []

  func replace(with new: [NSObjectProtocol]) {
    for token in tokens { NotificationCenter.default.removeObserver(token) }
    tokens = new
  }

  deinit { for token in tokens { NotificationCenter.default.removeObserver(token) } }
}
#endif
