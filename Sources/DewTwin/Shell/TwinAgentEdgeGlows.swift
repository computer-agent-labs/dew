import AppKit
import DewCore

/// The glow round each page card an agent is acting on, main and side, top bar included
/// (Content/Feedback/AgentPageOverlay.swift's `AgentEdgeGlows`, in AppKit): over the top bar, taking no clicks; not while
/// a question is open on the page or the person has it (paused), not behind a Peek, not for a page in a mini-window or
/// its full-screen window. A glow: a soft light inside the card's edge in the agent's colour (an 18 pt band blurred
/// 14.5 pt, clipped to the card), breathing 54 % ↔ 36 % on a 2.4 s ease-in-out (still with animations off or Reduce
/// Motion). It comes and goes at once, as today's `.transition(.opacity)` with no animation of its own: faded only under
/// the change's animation (a shell motion, an animated write), and it reports `agent.glow.<page>` only while it shows.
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
    observation = TwinObservation(value: { [weak self] in self?.readGlows() ?? Glows() }, changed: { [weak self] motion in
      guard let self else { return }
      self.glows = self.readGlows()
      self.refresh(motion: motion)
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

  /// Where the cards are (the shell's geometry), in this view's coordinates, under the shell's motion.
  func place(main mainCard: CGRect, side sideCard: CGRect?, cornerRadius: CGFloat, motion: Animation? = nil) {
    cards = (mainCard, sideCard, cornerRadius)
    refresh(motion: motion)
  }

  private func colour(for tab: BrowserTab?) -> NSColor? {
    let presence = AgentPresence.shared
    guard !ModalLayerTwin.peekShown(app), let tab, let mark = presence.marks[tab.id], presence.questions[tab.id] == nil,
          presence.pauses[tab.id] == nil, presence.markersHidden == 0, tab.liveState.miniWindowID == nil, !tab.liveState.inFullscreenWindow
    else { return nil }
    if DewCaller.isDewAgent(mark.key) { return .dewAgent }
    return mark.colour.map(\.color) ?? app.palette.accent
  }

  private func refresh(motion: Animation?) {
    main.show(colour: glows.main, card: cards.main, cornerRadius: cards.radius, animation: motion)
    main.report(glows.main == nil ? nil : glows.mainTab)
    let sideColour = cards.side == nil ? nil : glows.side
    side.show(colour: sideColour, card: cards.side ?? .zero, cornerRadius: cards.radius, animation: motion)
    side.report(sideColour == nil ? nil : glows.sideTab)
  }
}

/// One card's glow (`AgentEdgeGlow`).
@MainActor
final class TwinAgentEdgeGlow: NSView {
  private let band = TwinStillShapeLayer()
  private let clip = TwinStillShapeLayer()
  private var shownColour: NSColor?
  /// The page whose `agent.glow.<page>` it reports: only while it shows (today's glow has its frame only then).
  private var reported: UUID?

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

  /// A fade-out under an animation is running: the glow keeps its E2E frame until it ends (today's view, leaving on
  /// `.transition(.opacity)`, has its frame until it's gone).
  private var fadingOut = false

  /// Reports `agent.glow.<tab>` (nil: none), tagging again only when the page changes (it runs in every root layout).
  /// None while the glow fades out: untagged when the fade ends (`show`'s completion).
  func report(_ tab: UUID?) {
    guard tab != reported else { return }
    if tab == nil, fadingOut { return }
    reported = tab
    E2EViewFramesTwin.untag(self)
    if let tab { E2EViewFramesTwin.tag(self, "agent.glow.\(tab.uuidString)") }
  }

  /// Shows the glow in `colour` round `card` (nil: none), fading only under `animation` (the change's, or the shell's).
  func show(colour: NSColor?, card: CGRect, cornerRadius: CGFloat, animation: Animation?) {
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
    guard let colour else {
      let fading = shownColour != nil
      // Cleared before the fade's completion can run (with no animation it runs as the transaction commits).
      shownColour = nil
      CATransaction.begin()
      // Only when this call starts the fade-out: a later call (each root layout) adds no animation, so its completion
      // would run at once, mid-fade.
      if fading {
        fadingOut = animation != nil && AnimationPolicy.app.enabled
        CATransaction.setCompletionBlock { [weak self] in
          MainActor.assumeIsolated {
            if let self, self.shownColour == nil {
              self.setBlur(false)
              self.band.removeAnimation(forKey: "breathe")
              if self.fadingOut {
                self.fadingOut = false
                self.report(nil)
              }
            }
          }
        }
      }
      TwinLayerMotion.set(layer, "opacity", to: 0, animation: animation)
      CATransaction.commit()
      return
    }
    fadingOut = false
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: animation)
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
