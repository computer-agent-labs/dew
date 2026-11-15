#if DEW_MAX_GLASS
// The AppKit twin's port of DewCore's MaxGlass/MaxGlassView.swift:
// that file imports SwiftUI, so the twin leaves it out (scripts/twin-sources.py). Word for word but its SwiftUI side
// (`MaxGlassBackground`, its representable, `MaxGlassOutline.init(_:)`): a free path is a closure giving a CGPath, and
// the view and the outline are public, for the twin's app target.
// A change there is ported here by hand.
import AppKit
import QuartzCore

/// How a glass is cut: a corner radius on the layer for the shapes Dew's glass uses (no extra pass), a mask for any other.
public enum MaxGlassOutline {
  case rect(radius: CGFloat, continuous: Bool)
  case capsule
  case circle
  /// The twin: a free path for the glass's bounds (SwiftUI's `AnyShape` there).
  case path(@MainActor (CGRect) -> CGPath)

  /// Whether `other` cuts the same way (a free path never counts as the same: it's rare and can't be compared).
  public func sameCut(as other: MaxGlassOutline) -> Bool {
    switch (self, other) {
    case let (.rect(a, c), .rect(b, d)): a == b && c == d
    case (.capsule, .capsule), (.circle, .circle): true
    default: false
    }
  }

  /// The corner radius and curve for a box of `size` (none for a free path: that one takes a mask).
  public func corner(in size: CGSize) -> (CGFloat, CALayerCornerCurve) {
    switch self {
    case let .rect(radius, continuous): (radius, continuous ? .continuous : .circular)
    case .capsule: (min(size.width, size.height) / 2, .continuous)
    case .circle: (min(size.width, size.height) / 2, .circular)
    case .path: (0, .circular)
    }
  }
}

/// Our own glass: a WindowServer-aware backdrop layer (it sees the wallpaper, other apps' windows and our own layers
/// under it, with no permission) running our filter chain (`MaxGlassRecipe`), cut to a shape. Apple's Liquid Glass is
/// the same kind of layer with its `glassBackground` filter at half the window's resolution (probe, a development Mac
/// macOS 27.0.1); ours is there to ask WindowServer for less.
///
/// With Reduce Transparency on it draws no backdrop: the fills over it go opaque-looking on their own, as with the
/// system's glass (`MaxGlassRecipe.reducedFill`).
///
/// Like Apple's, it changes colour when its window stops being key (`MaxGlassKeyLook`): the filter chain is set again
/// then, and only then (no per-frame cost).
public final class MaxGlassView: NSView {
  /// SwiftUI hands the outline over on every update (each frame of a sidebar slide, for every tile): lay out again only
  /// when the cut really changed, so a glass that just moves costs no layer work.
  public var outline: MaxGlassOutline = .rect(radius: 0, continuous: false) {
    didSet { if !outline.sameCut(as: oldValue) { cutChanged = true; needsLayout = true } }
  }
  private var cutChanged = true
  private var laidOutSize: CGSize?
  public var dark = false { didSet { if dark != oldValue { applyRecipe() } } }
  /// The window's key look (`MaxGlassKeyLook`).
  private var keyLook = true { didSet { if keyLook != oldValue { applyRecipe() } } }
  /// Parked off the window (`maxGlassParked`): the backdrop goes off half a second later, once any slide out has surely
  /// ended, and back on at once when it's unparked (the same update that starts the slide in).
  public var parked = false {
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
  /// The light glass's milky veil over the blur (Apple's face fill colour), clear in dark glass; with Reduce
  /// Transparency, the solid stand-in for the whole glass.
  private let tone = CALayer()
  private var shapeMask: CAShapeLayer?
  private var reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency

  public override init(frame: NSRect) {
    super.init(frame: frame)
    // A layer-hosting view: its layer is set before wantsLayer, and AppKit never draws into it.
    layer = root
    wantsLayer = true
    root.isGeometryFlipped = true   // the view is flipped; a hosted layer isn't by itself (the mask's path is top-left)
    root.addSublayer(backdrop)
    root.addSublayer(tone)
    applyRecipe()
    // A selector observer: the notification centre drops it when the view goes.
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(displayOptionsChanged),
                                                      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    for name in MaxGlassKeyLook.appNotifications {
      NotificationCenter.default.addObserver(self, selector: #selector(keyStateChanged), name: name, object: nil)
    }
  }

  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError() }

  @objc private func keyStateChanged() { keyLook = MaxGlassKeyLook.of(window) }

  @objc private func displayOptionsChanged() {
    reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    applyRecipe()
  }

  public override var isFlipped: Bool { true }
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// In an opaque window (wallpaper glass) there's nothing behind the window to see: the backdrop samples only the
  /// window's own layers, without WindowServer's behind-window capture. In a see-through window it sees what's behind.
  public override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if let window {
      for name in MaxGlassKeyLook.windowNotifications { NotificationCenter.default.removeObserver(self, name: name, object: window) }
    }
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    matchWindowOpacity()
    if let window {
      for name in MaxGlassKeyLook.windowNotifications {
        NotificationCenter.default.addObserver(self, selector: #selector(keyStateChanged), name: name, object: window)
      }
    }
    keyStateChanged()
  }

  /// Also when the window turns opaque or see-through while this glass shows (its screen's picture became readable or
  /// not): SwiftUI updates the view then, after the window's opacity has changed.
  public func matchWindowOpacity() {
    guard let window, MaxGlassRecipe.isSupported else { return }
    let aware = !window.isOpaque
    if (backdrop.value(forKey: "windowServerAware") as? Bool) != aware { backdrop.setValue(aware, forKey: "windowServerAware") }
  }

  public override func layout() {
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
      mask.path = shape(bounds)
      if shapeMask == nil { shapeMask = mask; root.mask = mask }
    }
    updateEnabled(transaction: false)
  }

  /// The backdrop on unless Reduce Transparency is on, the glass has no size or it's parked off the window.
  private func updateEnabled(transaction: Bool = true) {
    if transaction { CATransaction.begin(); CATransaction.setDisableActions(true) }
    MaxGlassRecipe.setEnabled(backdrop, !reduceTransparency && !backdropOff && bounds.width >= 1 && bounds.height >= 1)
    if transaction { CATransaction.commit() }
  }

  private func cut(radius: CGFloat, curve: CALayerCornerCurve) {
    if shapeMask != nil { root.mask = nil; shapeMask = nil }
    root.cornerRadius = radius
    root.cornerCurve = curve
    root.masksToBounds = true
  }

  private func applyRecipe() {
    MaxGlassRecipe.apply(to: backdrop, tone: tone, dark: dark, key: keyLook, reduceTransparency: reduceTransparency)
    cutChanged = true   // the backdrop's on/off follows Reduce Transparency, set in layout
    needsLayout = true
  }
}
#endif
