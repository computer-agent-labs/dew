import AppKit
import DewCore

/// Where a dragged main page opens the split screen (Shell/ShellChrome.swift's `SplitScreenDropTargets` in its
/// `FadingDropTargetView`, in AppKit): over the side card's place in hover mode, the panel's glass (the window's
/// material before macOS 26), accentAlt at 10 % over it (30 % while the page is over it) and the split screen's arrow at
/// 30 pt medium (fig while targeted, secondary at 40 % otherwise), easing over 0.1 s; fading in and out over 0.2 s. It
/// takes no clicks (the drag engine hit-tests its frame, `dropFrames.splitScreen`).
@MainActor
final class TwinSplitDropTarget: NSView {
  private let app: AppState
  private let glass: TwinPanelGlass
  private let tint = TwinStillLayer()
  private let arrow = TwinStillLayer()
  private var observation: TwinObservation?
  private var shownTarget: Bool?
  /// The page is over it, and the tint's colour: read outside layout (port rule 1).
  private var shown = Shown(hovered: false, accentAlt: .clear)

  struct Shown: Equatable {
    var hovered: Bool
    var accentAlt: NSColor
  }

  init(app: AppState) {
    self.app = app
    glass = TwinPanelGlass(app: app)
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = WindowCorners.layerCurve
    layer?.opacity = 0
    addSubview(glass)
    tint.actions = ["bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(tint)
    tint.zPosition = 10
    arrow.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
    layer?.addSublayer(arrow)
    arrow.zPosition = 10
    observation = TwinObservation(value: { [weak self] in self?.readShown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.shown = self.readShown()
      self.needsLayout = true
    })
    shown = readShown()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  private func readShown() -> Shown {
    Shown(hovered: app.sidebar.tabDrag?.hoveredTarget == .splitScreen(toSide: true), accentAlt: app.palette.accentAlt)
  }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Shows it over `card` (or fades it out), registering its frame for the drag engine.
  func show(_ card: CGRect?, cornerRadius: CGFloat) {
    // Not gated, as today's CABasicAnimation isn't (it fades with Allow Animations off: a fix for today, not here).
    let fade: Animation? = .easeInOut(duration: 0.2)
    if let card {
      frame = card
      layer?.cornerRadius = cornerRadius
      glass.cornerRadius = cornerRadius
      if isHidden || layer?.opacity == 0 { isHidden = false; TwinLayerMotion.set(layer!, "opacity", to: 1, animation: fade, gated: false) }
      if let window, let content = window.contentView {
        let r = convert(bounds, to: nil)
        registerDropFrame(CGRect(x: r.minX, y: content.bounds.height - r.maxY, width: r.width, height: r.height))
      }
      needsLayout = true
    } else if !isHidden {
      registerDropFrame(nil)
      TwinLayerMotion.set(layer!, "opacity", to: 0, animation: fade, gated: false)
      DispatchQueue.main.asyncAfter(deadline: .now() + (fade?.duration ?? 0)) { [weak self] in
        guard let self, self.layer?.opacity == 0 else { return }
        self.isHidden = true
      }
    }
  }

  /// The drag engine's frame for the split's drop, set just after the root's layout pass that calls `show` (a write
  /// there reads the drop frames too, and the root's layout would then follow every drop frame a drag registers).
  private func registerDropFrame(_ frame: CGRect?) {
    let app = self.app
    DispatchQueue.main.async { [weak app] in
      MainActor.assumeIsolated {
        guard let app, app.sidebar.dropFrames.splitScreen != frame else { return }
        app.sidebar.dropFrames.splitScreen = frame
      }
    }
  }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let hovered = shown.hovered
    glass.frame = bounds
    tint.frame = bounds
    let ease = shownTarget == nil || shownTarget == hovered ? nil : AnimationPolicy.app(.easeInOut(duration: 0.1))
    shownTarget = hovered
    TwinLayerMotion.replace(tint, "backgroundColor", to: shown.accentAlt.opacity(hovered ? 0.3 : 0.1).cgColor(in: appearance), animation: ease)
    let ink: NSColor = hovered ? .accentSide : NSColor.secondaryLabelColor.opacity(0.4)
    if let image = TwinSymbols.image("rectangle.righthalf.inset.fill.arrow.right", pointSize: 30, weight: .medium, color: ink,
                                     appearance: appearance, scale: window?.backingScaleFactor ?? 2) {
      // `foregroundStyle` eases with the tint (`animationWrapper(.easeInOut(duration: 0.1), value: hovered)`): a crossfade.
      TwinLayerMotion.replace(arrow, "contents", to: image.image, animation: ease)
      arrow.contentsScale = image.scale
      arrow.bounds = CGRect(origin: .zero, size: image.size)
      arrow.position = CGPoint(x: bounds.midX, y: bounds.midY)
    }
  }
}
