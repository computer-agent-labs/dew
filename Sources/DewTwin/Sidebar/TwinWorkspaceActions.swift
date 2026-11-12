import AppKit
import DewCore

/// The workspace's actions row under its title (Rows/WorkspaceActionsRow.swift, in AppKit): 22 pt, a hairline (0.5 pt,
/// primary at 14 %) from 7 pt in to 8 pt before the buttons, then Tidy's broom (a 15 pt glyph in a 26 pt box, primary at
/// 65 %, 90 % hovered over a primary 8 % chip) and Clear (12 pt medium, primary at 65 %, raspberry hovered over a
/// raspberry 12 % chip), 4 pt apart, 7 pt corners; disabled at 45 %. Hovers ease over 0.15 s. Hovering Clear previews
/// what it closes (`hoveringCleanUp`).
///
/// While Tidy works the hairline is an oscilloscope's trace and the broom sweeps (`TwinTidyWave`, `TwinTidyBroom`).
@MainActor
final class TwinWorkspaceActions: NSView {
  private let app: AppState
  private let hairline = CALayer()
  /// Tidy at work: the hairline's trace and the broom's sweep.
  private let wave = TwinTidyWave()
  private var waveWorkspaceID: UUID?
  private let broom = ChipButton(kind: .broom)
  private let clear = ChipButton(kind: .clear)
  private var observation: TwinObservation?
  private var toolTips: [TwinToolTip] = []

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    hairline.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(hairline)
    layer?.addSublayer(wave.layer)
    addSubview(broom)
    addSubview(clear)
    broom.action = { [weak app] in
      guard let app, let ws = app.currentWorkspace else { return }
      app.tidyWorkspace(ws.id)
    }
    clear.action = { [weak app] in
      guard let app, let ws = app.currentWorkspace else { return }
      app.actions.confirmClearWorkspace(ws)
    }
    clear.onHover = { [weak app] on in
      guard let app, app.sidebar.hoveringCleanUp != on else { return }
      app.sidebar.hoveringCleanUp = on
    }
    E2EViewFramesTwin.tag(clear, "sidebar.cleanUp")
    clear.setAccessibilityIdentifier("sidebar.cleanUp")
    E2EViewFramesTwin.tag(self, "sidebar.workspaceActions")
    toolTips = [
      TwinToolTip(on: broom, app: app, side: .trailing) { [weak app] in
        guard let app, !app.workspaceRow.coversActionsRow else { return [] }
        let busy = app.currentWorkspace.map { AppExtras.sidebar?.isTidying($0, app: app) == true } ?? false
        return [DewToolTip(busy ? "Tidying…" : "Tidy: put related pages together")]
      },
      TwinToolTip(on: clear, app: app, side: .trailing) { [weak app] in
        guard let app, !app.workspaceRow.coversActionsRow else { return [] }
        return [DewToolTip("Close the unlocked pages in this workspace")]
      },
    ]
    observation = TwinObservation(read: { [weak self] in
      guard let self, let ws = self.app.currentWorkspace else { return }
      _ = ws.tabs.map(\.locked)
      _ = AppExtras.sidebar?.isTidying(ws, app: self.app)
    }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    guard let ws = app.currentWorkspace else { return }
    let height = bounds.height
    let leading = Metrics.tabContentInset - 7
    let trailing = bounds.width - (Metrics.tabContentInset - 10)
    clear.isEnabled = ws.tabs.contains { !$0.locked }
    let clearWidth = clear.intrinsicContentSize.width
    clear.frame = CGRect(x: trailing - clearWidth, y: 0, width: clearWidth, height: height)
    var buttonsStart = clear.frame.minX
    let tidy = AppExtras.sidebar?.tidy(ws, app: app)
    let showsBroom = tidy != nil
    broom.isHidden = !showsBroom
    if let tidy {
      let busy = tidy.tidying
      broom.sweeping = busy && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && AnimationPolicy.app.enabled
      broom.isEnabled = busy || tidy.canTidy
      broom.frame = CGRect(x: clear.frame.minX - 4 - 26, y: 0, width: 26, height: height)
      buttonsStart = broom.frame.minX
    }
    let lineStart = leading + 7
    let lineEnd = buttonsStart - 8
    let lineFrame = CGRect(x: lineStart, y: 0, width: max(0, lineEnd - lineStart), height: height)
    let tooNarrow = lineEnd - lineStart < 24
    // The hairline, or Tidy's trace in its place.
    let busy = AppExtras.sidebar?.isTidying(ws, app: app) == true
    hairline.isHidden = true
    wave.layer.isHidden = tooNarrow
    wave.place(frame: lineFrame, accent: app.palette.accent, appearance: effectiveAppearance)
    if waveWorkspaceID != ws.id {
      waveWorkspaceID = ws.id
      wave.stop()
      if busy { wave.start() }
    } else if busy, !wave.isRunning {
      wave.start()
    } else if !busy, wave.isRunning {
      wave.settle()
    }
  }

  /// The broom or Clear: a chip that fills while hovered.
  final class ChipButton: NSView {
    enum Kind { case broom, clear }
    let kind: Kind
    var action: (() -> Void)?
    var onHover: ((Bool) -> Void)?
    var isEnabled = true { didSet { alphaValue = isEnabled ? 1 : 0.45; if !isEnabled { setHover(false) } } }
    private let chip = CALayer()
    private let glyph = CALayer()
    private let label = TwinLabel(labelWithString: "Clear")
    private var hovering = false
    private var tracking: NSTrackingArea?
    /// The broom at work: its sweep, not the still glyph, and no hover.
    var sweeping = false { didSet { if sweeping != oldValue { if sweeping { setHover(false) }; needsLayout = true } } }
    private let sweep = TwinTidyBroom()

    init(kind: Kind) {
      self.kind = kind
      super.init(frame: .zero)
      wantsLayer = true
      chip.cornerRadius = 7
      chip.cornerCurve = .continuous
      layer?.addSublayer(chip)
      if kind == .clear {
        label.font = .systemFont(ofSize: 12, weight: .medium)
        addSubview(label)
      } else {
        glyph.actions = ["contents": NSNull()]
        layer?.addSublayer(glyph)
        layer?.addSublayer(sweep.layer)
      }
      setAccessibilityRole(.button)
      setAccessibilityLabel(kind == .clear ? "Clear" : "Tidy")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    /// Pressed, it takes no more pointer events while Tidy runs.
    override func hitTest(_ point: NSPoint) -> NSView? { sweeping ? nil : super.hitTest(point) }
    override var intrinsicContentSize: NSSize {
      // The text 7 pt in either side (`.padding(.horizontal, 7)`); a label's natural width carries 2 pt either side.
      kind == .clear ? NSSize(width: ceil(label.intrinsicContentSize.width) - 4 + 14, height: 22) : NSSize(width: 26, height: 22)
    }

    override func layout() {
      super.layout()
      let appearance = effectiveAppearance
      chip.frame = bounds
      if kind == .clear {
        let size = label.intrinsicContentSize
        label.frame = CGRect(x: 7 - 2, y: (bounds.height - size.height) / 2, width: ceil(size.width), height: size.height)
        label.textColor = hovering ? .mildDanger : NSColor.labelColor.opacity(0.65)
        chip.backgroundColor = NSColor.mildDanger.opacity(hovering ? 0.12 : 0).cgColor(in: appearance)
      } else {
        chip.backgroundColor = NSColor.labelColor.opacity(hovering ? 0.08 : 0).cgColor(in: appearance)
        let box = CGRect(x: (bounds.width - 15) / 2, y: (bounds.height - 15) / 2, width: 15, height: 15)
        glyph.isHidden = sweeping
        if sweeping {
          sweep.show(frame: box) { [weak self] image in self?.tinted(image, NSColor.labelColor.opacity(0.9), size: 15) }
          sweep.start()
        } else {
          sweep.stop()
          if let image = DewImage.nsImage(named: DewSymbol.tidyBroom.rawValue) {
            glyph.contents = tinted(image, NSColor.labelColor.opacity(hovering ? 0.9 : 0.65), size: 15)
            glyph.frame = box
          }
        }
      }
    }

    private func tinted(_ image: NSImage, _ color: NSColor, size: CGFloat) -> CGImage? {
      let scale = window?.backingScaleFactor ?? 2
      guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size * scale), pixelsHigh: Int(size * scale),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
      rep.size = NSSize(width: size, height: size)
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        color.set()
        NSRect(x: 0, y: 0, width: size, height: size).fill(using: .sourceAtop)
      }
      NSGraphicsContext.restoreGraphicsState()
      return rep.cgImage
    }

    private func setHover(_ on: Bool) {
      guard on != hovering else { return }
      hovering = on
      onHover?(on)
      // The 0.15 s ease: the chip's and the ink's change fade over.
      let fade = CATransition()
      fade.duration = AnimationPolicy.app.enabled ? 0.15 : 0
      fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      layer?.add(fade, forKey: "twin.hover")
      needsLayout = true
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled, !sweeping { setHover(true) } }
    override func mouseExited(with event: NSEvent) { setHover(false) }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil { setHover(false) }
    }
    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
      guard isEnabled, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
      action?()
    }
  }
}
