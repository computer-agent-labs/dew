import AppKit
import DewCore

// The twin's glass seam. Every Liquid Glass view the twin makes is a
// `TwinGlassView`, and every blur material on a macOS 26+ path a `TwinMaterialView`. In today's twin build they are
// Apple's own `NSGlassEffectView` and `NSVisualEffectView`, so nothing changes. Built with `make twin GLASS=max` (the
// `DEW_MAX_GLASS` condition), they are our own glass instead: `MaxGlassView` (our backdrop layer and filter
// chain), `MaxGlassMaterialView` and, under the main window, `MaxGlassWallpaperView` (TwinRootView). The arms are
// read the same way (`MaxGlass`): `--dew-glass=own|system|off|offall`, `--dew-glass-backdrop=apple|wallpaper|live|
// plain` (⌃⌥⌘G cycles), `--dew-glass-strict`, `--dew-glass-proof=`, `--dew-glass-census=`, `--dew-glass-test=`.

#if DEW_MAX_GLASS
@available(macOS 26, *) typealias TwinGlassView = TwinMaxGlassView
typealias TwinMaterialView = TwinMaxMaterialView
#else
@available(macOS 26, *) typealias TwinGlassView = NSGlassEffectView
typealias TwinMaterialView = NSVisualEffectView
#endif

#if DEW_MAX_GLASS
/// Where the twin's max glass reads which windows lie over the desktop picture.
@MainActor
enum TwinMaxGlass {
  /// Posted (object: the window) when a main window turns opaque over the desktop picture or see-through with live
  /// glass (`MaxGlassWallpaperView.onBacked`): its glass views arrange again (today's `maxGlassWallpaperWindow`).
  static let backingDidChange = Notification.Name("TwinMaxGlassBackingDidChange")

  /// Posted (object: the sidebar) when a sidebar is parked past the window's edge or comes back (`TwinSidebar.isParked`):
  /// every glass in it turns its backdrop off or on (today's `maxGlassParked`).
  static let parkingDidChange = Notification.Name("TwinMaxGlassParkingDidChange")

  /// `window` lies over the desktop picture (or the plain frame, or Reduce Transparency's solid): what the window's
  /// wallpaper view last showed (`MaxGlassWallpaperView.shown`). Mini-windows and panels have none: live glass.
  static func isBacked(_ window: NSWindow?) -> Bool {
    guard let window, let shown = MaxGlassWallpaperView.shown[window.windowNumber] else { return false }
    return shown.shows != "live" && shown.shows != "apple"
  }
}

/// The twin's `liquidGlass(in:)` under max glass, with `NSGlassEffectView`'s face (`contentView`, `cornerRadius`): which
/// glass draws follows `MaxGlassModifier` (MaxGlassWallpaper.swift) and `liquidGlass(in:)` (Surfaces.swift):
/// - `--dew-glass=system`, or the `apple` backdrop (⌃⌥⌘G): Apple's Liquid Glass, an `NSGlassEffectView` inside;
/// - `--dew-glass=off|offall`: no glass, the content alone;
/// - our glass (`own`): clear when it sits right on the desktop or on the frame's glass (`overDesktop`) in a window over
///   the desktop picture (unless `--dew-glass-test=liveframe`), else our live backdrop (`MaxGlassView`) under the content.
/// It arranges again when the backdrop switches or its window's backing changes, as SwiftUI's update does. As Apple's,
/// the content is cut to the glass's shape (`clip`: its corners, continuous); callers rely on it.
@available(macOS 26, *)
@MainActor
final class TwinMaxGlassView: NSView {
  enum Kind: Equatable { case apple, own, clear }

  /// The content inside the glass (`NSGlassEffectView.contentView`): sized to the glass, over it, cut to its corners.
  var contentView: NSView? {
    didSet {
      guard contentView !== oldValue else { return }
      if let apple { apple.contentView = contentView } else {
        if oldValue?.superview === clip { oldValue?.removeFromSuperview() }
        if let contentView { clip.addSubview(contentView) }
      }
      needsLayout = true
    }
  }

  var cornerRadius: CGFloat = 0 { didSet { if cornerRadius != oldValue { needsLayout = true } } }

  /// The glass sits right on the desktop (the frame, the sign-in and setup cards, the incognito new page) or on the
  /// frame's glass (the sidebar's cards, workspace row, update card): today's `maxGlassOverDesktop`.
  var overDesktop = false { didSet { if overDesktop != oldValue { arrange() } } }

  private(set) var kind: Kind?
  private var apple: NSGlassEffectView?
  private var own: MaxGlassView?
  /// Our glass's content holder: the content cut to the glass's corners, as `NSGlassEffectView` cuts it.
  private let clip = NSView()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    clip.wantsLayer = true
    clip.layer?.masksToBounds = true
    clip.layer?.cornerCurve = .continuous
    // Follows the glass's size at once too (layout sets it again): a caller that sizes the glass, then its content, in
    // its own layout never sees the content cut to an old size for a frame.
    clip.autoresizingMask = [.width, .height]
    // Selector observers: the notification centre drops them when the view goes.
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(backdropChanged), name: MaxGlassBackdrop.didChange, object: nil)
    center.addObserver(self, selector: #selector(backingChanged(_:)), name: TwinMaxGlass.backingDidChange, object: nil)
    center.addObserver(self, selector: #selector(parkingChanged), name: TwinMaxGlass.parkingDidChange, object: nil)
    // No glass until it's in a window (`arrange`): the callers set `overDesktop` after init, and which glass it is
    // depends on the window.
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  @objc private func backdropChanged() { arrange() }

  @objc private func backingChanged(_ note: Notification) {
    guard let window, (note.object as? NSWindow) === window else { return }
    arrange()
    own?.matchWindowOpacity()
  }

  /// A sidebar parked or unparked (`TwinSidebar.setParked`): today's `maxGlassParked`, which reaches every glass in the
  /// sidebar's subtree (the panel, the now-playing and update cards, the workspace row). Unparked in the same turn the
  /// sidebar starts to come back, so its backdrop is on for the slide in (`MaxGlassView.parked`).
  @objc private func parkingChanged() { own?.parked = TwinSidebar.isParked(self) }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    arrange()
    own?.parked = TwinSidebar.isParked(self)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    own?.dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
  }

  /// Which glass draws now (`MaxGlassModifier`'s choice), read once the view is in a window (`arrange`).
  private var wanted: Kind {
    switch MaxGlass.mode {
    case .system: return .apple
    case .off, .offAll: return .clear
    case .own:
      if MaxGlassBackdrop.shared.backdrop == .apple { return .apple }
      if overDesktop, TwinMaxGlass.isBacked(window), !MaxGlass.tests.contains("liveframe") { return .clear }
      return .own
    }
  }

  /// Puts the glass `wanted` names under the content, if it changed (a view's glass changes only on a switch or a
  /// change of where it sits, never per frame). Only in a window: the first glass is made when it first gets one, and a
  /// view taken out of its window keeps the glass it has (a window round trip rebuilds nothing).
  private func arrange() {
    guard window != nil else { return }
    let next = wanted
    guard next != kind else { return }
    kind = next
    let content = contentView
    if let apple {
      apple.contentView = nil
      apple.removeFromSuperview()
      self.apple = nil
    }
    own?.removeFromSuperview()
    own = nil
    if content?.superview === clip { content?.removeFromSuperview() }
    clip.removeFromSuperview()
    switch next {
    case .apple:
      let glass = NSGlassEffectView(frame: bounds)
      glass.cornerRadius = cornerRadius
      glass.contentView = content
      addSubview(glass)
      apple = glass
    case .own:
      let glass = MaxGlassView(frame: bounds)
      glass.outline = .rect(radius: cornerRadius, continuous: true)
      glass.dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      glass.parked = TwinSidebar.isParked(self)
      addSubview(glass)
      own = glass
      addSubview(clip)
      if let content { clip.addSubview(content) }
    case .clear:
      addSubview(clip)
      if let content { clip.addSubview(content) }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    if let apple {
      apple.frame = bounds
      apple.cornerRadius = cornerRadius
    } else {
      if let own {
        own.frame = bounds
        own.outline = .rect(radius: cornerRadius, continuous: true)
      }
      clip.frame = bounds
      if clip.layer?.cornerRadius != cornerRadius { clip.layer?.cornerRadius = cornerRadius }
      contentView?.frame = clip.bounds
    }
  }
}

/// The twin's blur material under max glass, with `NSVisualEffectView`'s face (`material`, `blendingMode`, `state`,
/// `maskImage`): our `MaxGlassMaterialView` for the two materials Dew uses (full-screen UI and popover, as
/// ShellChrome.swift's `VisualEffectBackground`) or `ownMaterial`, when `MaxGlass.drawsOwnMaterials`; else Apple's, as
/// today. Which one is fixed when it's set up, as today's `makeNSView` (a material made after a switch to Apple's glass is
/// Apple's). A mask image's cap insets give the corner radius (`TwinPeekBlur.roundedMask`: a rounded rect, circular).
@MainActor
final class TwinMaxMaterialView: NSView {
  var material: NSVisualEffectView.Material = .fullScreenUI { didSet { if material != oldValue { arrange() } } }
  var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow { didSet { if blendingMode != oldValue { arrange() } } }
  var state: NSVisualEffectView.State = .followsWindowActiveState { didSet { system?.state = state } }
  var maskImage: NSImage? {
    didSet {
      system?.maskImage = maskImage
      own?.outline = Self.outline(maskImage)
    }
  }
  /// Ours in place of `material` (the agent pick bar and composer: SwiftUI's `.regularMaterial` today, `.regular` here).
  var ownMaterial: MaxGlassMaterial? { didSet { if ownMaterial != oldValue { arrange() } } }

  private var system: NSVisualEffectView?
  private var own: MaxGlassMaterialView?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    arrange()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var wanted: MaxGlassMaterial? {
    guard MaxGlass.drawsOwnMaterials else { return nil }
    if let ownMaterial { return ownMaterial }
    switch material {
    case .fullScreenUI: return .fullScreenUI
    case .popover: return .popover
    default: return nil
    }
  }

  private func arrange() {
    system?.removeFromSuperview()
    system = nil
    own?.removeFromSuperview()
    own = nil
    if let wanted {
      let view = MaxGlassMaterialView(material: wanted, behindWindow: blendingMode == .behindWindow)
      view.outline = Self.outline(maskImage)
      view.frame = bounds
      view.autoresizingMask = [.width, .height]
      addSubview(view)
      own = view
    } else {
      let view = NSVisualEffectView(frame: bounds)
      view.material = material
      view.blendingMode = blendingMode
      view.state = state
      view.maskImage = maskImage
      view.autoresizingMask = [.width, .height]
      addSubview(view)
      system = view
    }
  }

  private static func outline(_ mask: NSImage?) -> MaxGlassOutline {
    .rect(radius: mask?.capInsets.top ?? 0, continuous: false)
  }

  override func layout() {
    super.layout()
    system?.frame = bounds
    own?.frame = bounds
  }
}
#endif
