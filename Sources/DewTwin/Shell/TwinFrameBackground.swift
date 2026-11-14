import AppKit
import DewCore

/// The window's frame behind the cards (LiquidGlass.swift's `FrameBackground`, in AppKit): Apple's Liquid Glass in the
/// window's corners with the theme's frame colour inside it at `frameGlassFillOpacity` (macOS 26+, not in full screen),
/// else the solid frame colour. The same glass as SwiftUI's `.glassEffect(.regular)`: the twin's glass spike measured
/// them pixel-identical.
///
/// In Magic + focus mode with the chrome hidden (`focusGlass`), it fades (slowSmooth) to the accent at 35 % in Liquid
/// Glass: on the glass frame the frame colour fades out under it; on a solid frame the glass comes in behind the colour as
/// it fades. A Custom theme's gradient and grain are in the frame colour, in the glass or solid (`ThemeFrameFill`).
///
/// Not built yet: focus glass before macOS 26 (`TwinStub`).
///
/// `DEW_TWIN_BARE=1` in the environment: no glass, the frame's colour solid (scored bare and with
/// glass; the gap between the two is AppKit glass's cost). A measuring switch only.
@MainActor
final class TwinFrameBackground: NSView {
  private let app: AppState
  private let fill = NSView()
  private var glass: NSView?
  /// The accent at 35 % over the frame colour, inside the glass frame (focus glass).
  private let accent = TwinStillLayer()
  /// The glass frame's content: the frame colour and the accent over it.
  private let glassContent = NSView()
  /// A solid frame's focus glass, behind the colour.
  private var focusGlassView: NSView?
  private let focusAccent = NSView()
  private var focusGlass = false
  private var motion: Animation?
  /// The change's own animation (RootView's transaction): a solid frame's focus glass has no `animationWrapper` of its
  /// own, so it comes and goes on that (fastSnap when the sidebar or top bar brings it, none for a theme pick).
  private var glassMotion: Animation?
  /// `focusGlass` changed since the last layout: only then is a faded-out glass's removal timed (a later layout pass, with
  /// no motion, removed it at once, mid-fade).
  private var glassChanged = false
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    accent.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull()]
    accent.opacity = 0
    focusAccent.wantsLayer = true
    glassContent.wantsLayer = true
    glassContent.layer?.addSublayer(accent)
    observation = TwinObservation(read: { [weak self] in self?.readInputs() }, changed: { [weak self] _ in
      self?.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var cornerRadius: CGFloat = 16
  private static let bare = ProcessInfo.processInfo.environment["DEW_TWIN_BARE"] == "1"

  func update(windowCornerRadius: CGFloat, focusGlass: Bool, motion: Animation?) {
    // Laid out again only for a change: the root calls this on each of its layouts.
    let changed = cornerRadius != windowCornerRadius || focusGlass != self.focusGlass || bounds.size != laidSize
    cornerRadius = windowCornerRadius
    if focusGlass != self.focusGlass {
      self.focusGlass = focusGlass
      // `animationWrapper(.slowSmooth, value: focusGlass)`.
      self.motion = AnimationPolicy.app(.slowSmooth)
      glassMotion = motion
      glassChanged = true
    }
    if changed { needsLayout = true }
  }

  private func readInputs() {
    let palette = app.palette
    _ = palette.glassFrame
    _ = palette.background
    _ = palette.incognito
    _ = palette.frameGradient
    _ = palette.frameGrain
    _ = palette.frameGlassBoost
    _ = palette.accent
  }

  /// The size it was last laid out at (a window resized lays it out again).
  private var laidSize = CGSize.zero

  override func layout() {
    super.layout()
    laidSize = bounds.size
    let palette = app.palette
    let dark = ColorMath.isDark(effectiveAppearance)
    if palette.glassFrame, !Self.bare, #available(macOS 26, *) {
      let glassView: NSGlassEffectView
      if let existing = glass as? NSGlassEffectView {
        glassView = existing
      } else {
        glass?.removeFromSuperview()
        fill.removeFromSuperview()
        glassView = NSGlassEffectView()
        glassContent.addSubview(fill)
        glassView.contentView = glassContent
        addSubview(glassView, positioned: .above, relativeTo: focusGlassView)
        glass = glassView
      }
      glassView.frame = bounds
      glassView.cornerRadius = cornerRadius
      glassContent.frame = glassView.bounds
      fill.frame = glassContent.bounds
      fill.layer?.cornerRadius = cornerRadius
      fill.layer?.cornerCurve = WindowCorners.layerCurve
      fill.layer?.backgroundColor = palette.background.cgColor(in: effectiveAppearance)
      accent.zPosition = 1
      accent.frame = glassContent.bounds
      accent.cornerRadius = cornerRadius
      accent.cornerCurve = WindowCorners.layerCurve
      accent.backgroundColor = palette.accent.opacity(0.35).cgColor(in: effectiveAppearance)
      TwinLayerMotion.set(fill.layer!, "opacity", to: focusGlass ? 0 : palette.frameGlassFillOpacity(dark: dark), animation: motion)
      TwinLayerMotion.set(accent, "opacity", to: focusGlass ? 1 : 0, animation: motion)
      removeFocusGlassView()
    } else {
      if glass != nil {
        glass?.removeFromSuperview()
        glass = nil
      }
      if fill.superview !== self { addSubview(fill) }
      fill.frame = bounds
      fill.layer?.cornerRadius = 0
      fill.layer?.backgroundColor = palette.background.cgColor(in: effectiveAppearance)
      layOutSolidFocusGlass(palette)
      TwinLayerMotion.set(fill.layer!, "opacity", to: focusGlass ? 0 : 1, animation: motion)
    }
    // Once `fill` is in its place and frame: the gradient and grain lay out in its bounds.
    TwinThemeFrameFill.apply(palette, to: fill.layer, appearance: effectiveAppearance)
    motion = nil
    glassMotion = nil
    glassChanged = false
  }

  /// A solid frame's focus glass: the accent at 35 % in Liquid Glass behind the frame colour, faded in with it, gone once
  /// faded out.
  private func layOutSolidFocusGlass(_ palette: Palette) {
    guard focusGlass || focusGlassView != nil else { return }
    guard !Self.bare, #available(macOS 26, *) else {
      if focusGlass { TwinStub.notBuilt("focus glass before macOS 26") }
      return
    }
    let view: NSGlassEffectView
    if let existing = focusGlassView as? NSGlassEffectView {
      view = existing
    } else {
      view = NSGlassEffectView()
      view.contentView = focusAccent
      view.alphaValue = 0
      addSubview(view, positioned: .below, relativeTo: fill)
      focusGlassView = view
    }
    view.frame = bounds
    view.cornerRadius = cornerRadius
    focusAccent.frame = view.bounds
    focusAccent.layer?.backgroundColor = palette.accent.opacity(0.35).cgColor(in: effectiveAppearance)
    TwinLayerMotion.set(view.layer!, "opacity", to: focusGlass ? 1 : 0, animation: glassMotion)
    if !focusGlass, glassChanged {
      let duration = glassMotion?.duration ?? 0
      DispatchQueue.main.asyncAfter(deadline: .now() + duration) { [weak self] in
        guard let self, !self.focusGlass else { return }
        self.removeFocusGlassView()
      }
    }
  }

  private func removeFocusGlassView() {
    focusGlassView?.removeFromSuperview()
    focusGlassView = nil
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }
}
