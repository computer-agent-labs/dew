import AppKit
import DewCore

/// The glow round each page card an agent is acting on, main and side, top bar included
/// (Content/Feedback/AgentPageOverlay.swift's `AgentEdgeGlows`, in AppKit): over the top bar, taking no clicks; not while
/// a question is open on the page or the person has it (paused), not behind a Peek, not for a page in a mini-window or
/// its full-screen window. A glow: a soft light inside the card's edge in the agent's colour (an 18 pt band blurred
/// 14.5 pt, clipped to the card), breathing 54 % ↔ 36 % on a 2.4 s ease-in-out (still with animations off or Reduce
/// Motion), fading in and out.
@MainActor
final class TwinAgentEdgeGlows: NSView {
  private let app: AppState
  private let main = TwinAgentEdgeGlow()
  private let side = TwinAgentEdgeGlow()
  private var observation: TwinObservation?
  private var cards: (main: CGRect, side: CGRect?, radius: CGFloat) = (.zero, nil, 0)

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(main)
    addSubview(side)
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.refresh() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private func readState() {
    let presence = AgentPresence.shared
    for tab in [app.displayedPrimaryTab, app.displayedSecondaryTab].compactMap({ $0 }) {
      _ = presence.marks[tab.id]
      _ = presence.questions[tab.id] != nil
      _ = presence.pauses[tab.id]
      _ = tab.liveState.miniWindowID
      _ = tab.liveState.inFullscreenWindow
    }
    _ = presence.markersHidden
    _ = ModalLayerTwin.peekShown(app)
    _ = app.palette.accent
  }

  /// Where the cards are (the shell's geometry), in this view's coordinates.
  func place(main mainCard: CGRect, side sideCard: CGRect?, cornerRadius: CGFloat) {
    cards = (mainCard, sideCard, cornerRadius)
    refresh()
  }

  private func colour(for tab: BrowserTab?) -> NSColor? {
    let presence = AgentPresence.shared
    guard !ModalLayerTwin.peekShown(app), let tab, let mark = presence.marks[tab.id], presence.questions[tab.id] == nil,
          presence.pauses[tab.id] == nil, presence.markersHidden == 0, tab.liveState.miniWindowID == nil, !tab.liveState.inFullscreenWindow
    else { return nil }
    if mark.key == .agent(DewCaller.processKey(.dewAgent)) { return .dewAgent }
    return mark.colour.map(\.color) ?? app.palette.accent
  }

  private func refresh() {
    main.show(colour: colour(for: app.displayedPrimaryTab), card: cards.main, cornerRadius: cards.radius)
    if let tab = app.displayedPrimaryTab { E2EViewFramesTwin.tag(main, "agent.glow.\(tab.id.uuidString)") }
    side.show(colour: cards.side == nil ? nil : colour(for: app.displayedSecondaryTab), card: cards.side ?? .zero, cornerRadius: cards.radius)
    if let tab = app.displayedSecondaryTab { E2EViewFramesTwin.tag(side, "agent.glow.\(tab.id.uuidString)") }
  }
}

/// One card's glow (`AgentEdgeGlow`).
@MainActor
final class TwinAgentEdgeGlow: NSView {
  private let band = TwinStillShapeLayer()
  private let clip = TwinStillShapeLayer()
  private var shownColour: NSColor?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerUsesCoreImageFilters = true
    band.fillColor = nil
    band.lineWidth = 18
    band.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull()]
    if TwinMeasure.coreImage, let blur = CIFilter(name: "CIGaussianBlur") {
      blur.setValue(14.5, forKey: kCIInputRadiusKey)
      band.filters = [blur]
    }
    layer?.addSublayer(band)
    layer?.mask = clip
    layer?.opacity = 0
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var moves: Bool { AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func show(colour: NSColor?, card: CGRect, cornerRadius: CGFloat) {
    guard let layer else { return }
    frame = card
    let local = CGRect(origin: .zero, size: card.size)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    clip.frame = local
    clip.path = TwinShapes.continuous(local, radius: cornerRadius)
    band.frame = local
    // `strokeBorder`: the band inside the edge.
    band.path = TwinShapes.continuous(local.insetBy(dx: 9, dy: 9), radius: max(0, cornerRadius - 9))
    CATransaction.commit()
    TwinLayerMotion.set(layer, "opacity", to: colour == nil ? 0 : 1, animation: AnimationPolicy.app(.easeInOut(duration: 0.35)))
    guard let colour else {
      shownColour = nil
      band.removeAnimation(forKey: "breathe")
      return
    }
    if shownColour != colour {
      shownColour = colour
      band.strokeColor = colour.withAlphaComponent(0.54).cgColor
      band.removeAnimation(forKey: "breathe")
      if moves {
        let breathe = CABasicAnimation(keyPath: "strokeColor")
        breathe.fromValue = colour.withAlphaComponent(0.54).cgColor
        breathe.toValue = colour.withAlphaComponent(0.36).cgColor
        breathe.duration = 2.4
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        band.add(breathe, forKey: "breathe")
      }
    }
  }
}
