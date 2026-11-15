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
  /// Each card's glow colour (nil: none) and its page, read outside layout (`place` runs in the root's layout pass and
  /// reads only this: port rule 1).
  private var glows = Glows()

  struct Glows: Equatable {
    var main: NSColor?
    var mainTab: UUID?
    var side: NSColor?
    var sideTab: UUID?
  }

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(main)
    addSubview(side)
    observation = TwinObservation(value: { [weak self] in self?.readGlows() ?? Glows() }, changed: { [weak self] _ in
      guard let self else { return }
      self.glows = self.readGlows()
      self.refresh()
    })
    glows = readGlows()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// What the glows show (it reads the agents' marks and questions, the pages' places, a Peek, the accent).
  private func readGlows() -> Glows {
    let main = app.displayedPrimaryTab, side = app.displayedSecondaryTab
    return Glows(main: colour(for: main), mainTab: main?.id, side: colour(for: side), sideTab: side?.id)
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
    if DewCaller.isDewAgent(mark.key) { return .dewAgent }
    return mark.colour.map(\.color) ?? app.palette.accent
  }

  private func refresh() {
    main.show(colour: glows.main, card: cards.main, cornerRadius: cards.radius)
    if let tab = glows.mainTab { E2EViewFramesTwin.tag(main, "agent.glow.\(tab.uuidString)") }
    side.show(colour: cards.side == nil ? nil : glows.side, card: cards.side ?? .zero, cornerRadius: cards.radius)
    if let tab = glows.sideTab { E2EViewFramesTwin.tag(side, "agent.glow.\(tab.uuidString)") }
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
    band.actions = ["path": NSNull(), "bounds": NSNull(), "position": NSNull(), "filters": NSNull()]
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
    // The band's blur only while a glow shows (port rule 3): on before it fades in, off once it has faded out.
    if colour != nil { setBlur(true) }
    CATransaction.begin()
    // Only when this call starts the fade-out: a later call (each root layout) adds no animation, so its completion
    // would run at once, mid-fade.
    if colour == nil, shownColour != nil, band.filters != nil {
      CATransaction.setCompletionBlock { [weak self] in
        MainActor.assumeIsolated { if let self, self.shownColour == nil { self.setBlur(false) } }
      }
    }
    TwinLayerMotion.set(layer, "opacity", to: colour == nil ? 0 : 1, animation: AnimationPolicy.app(.easeInOut(duration: 0.35)))
    CATransaction.commit()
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

  /// `strokeBorder(…).blur(radius: 14.5)`: a Core Image blur on the band (off with `DEW_TWIN_CI=0`).
  private func setBlur(_ on: Bool) {
    guard TwinMeasure.coreImage, on != (band.filters?.isEmpty == false) else { return }
    let blur = on ? CIFilter(name: "CIGaussianBlur") : nil
    blur?.setValue(14.5, forKey: kCIInputRadiusKey)
    band.filters = blur.map { [$0] }
  }
}
