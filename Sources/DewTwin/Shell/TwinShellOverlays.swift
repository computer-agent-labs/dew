import AppKit
import DewCore

/// The override key's dim over one web area (Keyboard/OverrideDimView.swift, in AppKit and Core Animation; old
/// `FocusOverlay`): black at 40 % over the area's hole, its corners the cards' (RootView clips it to the card radius),
/// while `OverrideDim` says the area dims. It comes at once (`insertion: .identity`) and goes on a fade on `.fastSnap`
/// (the transition's own animation: not gated by "Enable animations", as today's isn't). It takes the clicks while the
/// key is held (RootView's `.allowsHitTesting(env.keyboard.overrideMode)`), never while it fades out.
///
/// RootView shows it only in the active window, with the command system there: the root hides it otherwise (`active`).
@MainActor
final class TwinOverrideDim: NSView {
  private let app: AppState
  private let area: OverrideDim.Area
  /// The root's say: the active window and the command system are there (RootView's `if app.isActiveWindow, let env`).
  var active = false { didSet { if active != oldValue { refresh(motion: nil) } } }
  private var dimmed = false
  /// The override key dims this area (read outside layout: the root sets `active` in its layout pass, port rule 1).
  private var wantsDim = false
  private var observation: TwinObservation?

  init(app: AppState, area: OverrideDim.Area) {
    self.app = app
    self.area = area
    super.init(frame: .zero)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.withAlphaComponent(0.4).cgColor
    layer?.cornerCurve = WindowCorners.layerCurve
    layer?.opacity = 0
    setAccessibilityElement(false)
    observation = TwinObservation(value: { [weak self] () -> Bool in self?.readDim() ?? false }, changed: { [weak self] motion in
      guard let self else { return }
      self.wantsDim = self.readDim()
      self.refresh(motion: motion)
    })
    wantsDim = readDim()
  }

  private func readDim() -> Bool {
    guard let env = app.commandSystem?.env else { return false }
    return OverrideDim.dimmed(area, env: env)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Where it goes and how round (`.clipShape(RoundedRectangle(cornerRadius: geo.cornerRadius)).placed(in: hole)`), on the
  /// shell's motion.
  func place(_ hole: CGRect, cornerRadius: CGFloat, motion: Animation?) {
    layer?.cornerRadius = cornerRadius
    TwinLayerMotion.set(self, frame: hole, animation: motion)
  }

  private func refresh(motion: Animation?) {
    let now = active && wantsDim
    guard now != dimmed, let layer else { return }
    dimmed = now
    if now {
      TwinLayerMotion.set(layer, "opacity", to: 1, animation: nil)
    } else {
      TwinLayerMotion.set(layer, "opacity", to: 0, animation: .fastSnap, gated: false)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard dimmed, app.commandSystem?.env.keyboard.overrideMode == true else { return nil }
    return super.hitTest(point)
  }

  // Held: the click stops here, as on today's dim (a SwiftUI fill that takes hits).
  override func mouseDown(with event: NSEvent) {}
  override func rightMouseDown(with event: NSEvent) {}
  override func otherMouseDown(with event: NSEvent) {}
}

/// Incognito's thin fig line round the whole window (LiquidGlass.swift's `IncognitoWindowOutline`, `InkGlass.outline`):
/// on the frame, under the cards, 2 pt inside the window's rounded edge (`strokeBorder`: a layer's border is drawn
/// inside its bounds the same way). Never hit.
@MainActor
final class TwinIncognitoWindowOutline: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.borderWidth = InkGlass.outlineWidth
    layer?.cornerCurve = WindowCorners.layerCurve
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("shell.incognitoOutline")
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  var cornerRadius: CGFloat = 0 { didSet { layer?.cornerRadius = cornerRadius } }

  override func updateLayer() {
    layer?.borderColor = InkGlass.outline.cgColor(in: effectiveAppearance)
  }

  override var wantsUpdateLayer: Bool { true }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A page's cover until its first load starts (PaneCards.swift's `pageOverlays`: `if !tab.liveState.startedFirstLoad {
/// palette.titleBar }`): the theme's title-bar colour over the whole card, under the band, so a page that hasn't painted
/// yet isn't a white flash. It comes and goes at once. Never hit. The card sets its colour (`color`).
@MainActor
final class TwinPrePaintCover: NSView {
  var color: NSColor? { didSet { if color != oldValue { needsDisplay = true } } }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerCurve = WindowCorners.layerCurve
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }

  override func updateLayer() {
    layer?.backgroundColor = color?.cgColor(in: effectiveAppearance)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
