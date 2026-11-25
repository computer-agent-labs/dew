import AppKit
import DewCore
import SwiftUI

/// The main content card: the displayed page (browser view, error page, new-page gradient or mini-window
/// placeholder) clipped to the rounded card (concentric with the window's corners, 1 pt inset), 1 pt primary@5 %
/// outline, the typing halo under it (`TypingLook`; the held typing ring with `DEW_TYPING_LOOK=ring`); `RootView` draws
/// the cards' levitation shadow under it (`shadowCard`). While the top bar shows,
/// the card's top is the toolbar band the URL row sits on.
struct PaneCard: View {
  enum Pane { case main, side }
  let pane: Pane
  /// Where the side card is in its host (`SideCardHost`): the main card reports its edge to it.
  @Environment(SideCardMotion.self) private var sideMotion: SideCardMotion?
  /// `ShellGeometry.mainCard` / `sideCard`.
  let card: CGRect
  /// `ShellGeometry.toolbarBand`.
  let band: CGFloat
  let content: CGRect
  let cornerRadius: CGFloat
  /// The other card in split screen (the same space as `card`): the typing halo is cut out over it, so it never falls on
  /// the other page (as `RootView`'s levitation shadow is).
  var neighbour: CGRect? = nil
  /// A Peek is up, as the side card's host is told it (`SideCardPlace`); nil reads it here (the main card, in the root).
  var peekShown: Bool? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let tab = pane == .main ? app.displayedPrimaryTab : app.displayedSecondaryTab
    // Behind a Peek the card is cut back by a gutter on every side as it opens (2026-10-28), on the Peek's spring.
    // Only its edges go: the page stays where it is, at its size (a scale moved its content around).
    let peekInset = peekShown ?? ModalLayer.peekShown(app) ? ShellGeometry.margin : 0
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    let (clip, contentInClip) = ShellGeometry.cardClip(card: card, content: content, inset: inset)
    // The page sits 1 pt inside the card's outline: concentric with it (radius − inset), same curve as the window.
    let contentRadius = max(0, cornerRadius - inset)
    // The held typing ring only with `DEW_TYPING_LOOK=ring` (`TypingLook`): by default the card's body doesn't read the
    // focus at all (a focus change runs only `PaneTypingHalo`), and its outline stays at rest.
    let typing = TypingLook.current == .ring && Self.showsTyping(tab, app)
    // Behind a Peek its edges close in on the Peek's spring, each part run by Core Animation (the same
    // look and motion, "AppKit for the animation, so it is more optimized"): SwiftUI animating one clip over the whole
    // card, the page's view in it, cost about 300 ms of dropped frames per Peek on a real profile. The page's own
    // view (`BrowserContainerView.cutBack`), the band (`ToolbarBandFillView.cutBack`) and the faint fill and outline
    // (`PeekCardEdges`) each have a mask or layer on the same spring; only the SwiftUI drawn over the page (find bar,
    // overlays) or instead of it (new page, error page) is still clipped by SwiftUI, in `PaneContent`.
    ZStack(alignment: .topLeading) {
      // The typing halo: one soft glow out from under the card as typing starts, below everything in it (`TypingLook`).
      if TypingLook.current == .halo {
        PaneTypingHalo(tab: tab, cornerRadius: cornerRadius, inset: peekInset,
                       avoid: neighbour.map { $0.offsetBy(dx: -clip.minX, dy: -clip.minY) })
          .frame(width: max(0, clip.width), height: max(0, clip.height))
      }
      // No shadow of its own: the cards' levitation shadow replaces the ported resting shadow (white 0.1 at 3 %, r3, y1),
      // which, cast by this 3 % fill, came out at about 0.1 %.
      // The main card's fill reports its right edge as SwiftUI moves it: the side card slides beside it (`SideCardHost`).
      PeekCardEdges(role: .fill, color: Color(white: 0.1).opacity(0.03), cornerRadius: cornerRadius, inset: peekInset,
                    edgeReport: pane == .main ? sideMotion : nil)
        .frame(width: max(0, clip.width), height: max(0, clip.height))
      PaneContent(tab: tab, contentFrame: contentInClip, cornerRadius: contentRadius, containerSize: clip.size, topInset: band,
                  peekInset: peekInset,
                  // Only with an agent's mark or Dew Agent's notice on the page: `room` reads the title's gap, which moves
                  // on every frame the title does (a sidebar slide), and the card would run its body again each frame
                  // for nothing.
                  agentLabelOnEdge: tab.flatMap {
                    AgentPresence.shared.marks[$0.id] == nil && AgentPresence.shared.questions[$0.id]?.isNotice != true
                      ? nil : AgentEdgeLabel.room(for: $0.id, card: card, band: band)
                  } != nil)
      // The band: the page's top colour, so the bar and the page are one piece, with a faint divider along its bottom.
      // Drawn over the page: a revealed floating top bar covers the page's top rather than moving it. Clicks and window
      // drags go to the top bar laid over it.
      // Always part of the card, `band` tall (0 without a bar): entering or leaving focus mode it closes or opens with the
      // page's top edge, which moves with it (`PageTopProbe`), its divider riding that edge, as wide as the card on every
      // frame. It used to be put in or taken out with a fade: gone at once entering (the page jumped up into a hole),
      // and leaving laid out at its end width while the card still moved, its divider and corner dragging after it
      // (2026-11-10; shell-perf).
      let tint = PaneToolbarTint(tab: tab, palette: palette)
      // A gradient runs from the page's left edge to its right, 1 pt inside the band's.
      let width = max(1, clip.width)
      ToolbarBandFill(tint: tint, start: contentInClip.minX / width, end: contentInClip.maxX / width,
                      divider: !tint.overBackdrop, cutBack: peekInset, cornerRadius: contentRadius, paneSize: clip.size,
                      pageID: tab?.id)
        .modifier(PixelHeight(height: band, width: max(0, clip.width)))
        .allowsHitTesting(false)
      PeekCardEdges(role: .outline, color: typing ? palette.accent : Color.primary.opacity(0.05), lineWidth: typing ? 2 : 1,
                    glow: typing ? palette.accent.opacity(0.12) : .clear, cornerRadius: cornerRadius, inset: peekInset)
        .frame(width: max(0, clip.width), height: max(0, clip.height))
    }
    .frame(width: max(0, clip.width), height: max(0, clip.height), alignment: .topLeading)
    .offset(x: clip.minX, y: clip.minY)
  }

  /// The card as it casts the levitation shadow: its outline 1 pt inside `card`, covered up to the page's corner, which
  /// is concentric with the outline and so a touch sharper (the page is clipped to it on the outline's frame).
  static func shadowCard(card: CGRect, cornerRadius: CGFloat) -> CardLevitationShadow.Card {
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    return CardLevitationShadow.Card(rect: card.insetWithin(dx: inset, dy: inset), cornerRadius: cornerRadius,
                                     coverRadius: max(0, cornerRadius - inset))
  }

  /// A field in `tab` is being typed in and its pane is the focused one; not in Traditional with single keys off
  /// (`CommandSettings.showsTypingIndicator`). Read in this order, the look's own setting and pane first.
  @MainActor static func showsTyping(_ tab: BrowserTab?, _ app: AppState) -> Bool {
    app.showsTypingIndicator && isFocusedPane(tab) && tab?.liveState.isEditableFocused == true
  }

  @MainActor static func isFocusedPane(_ tab: BrowserTab?) -> Bool {
    guard let tab, let ws = tab.workspace else { return false }
    return (ws.liveState.focusedOn == .secondary) == tab.displayInSideView
  }
}

/// The default typing look (`TypingLook.halo`): its own small view, so a focus change runs only this body, not the card's.
struct PaneTypingHalo: View {
  let tab: BrowserTab?
  let cornerRadius: CGFloat
  let inset: CGFloat
  /// The other card, in this card's space (`PaneCard.neighbour`).
  let avoid: CGRect?
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    TypingHaloLayer(tabID: tab?.id, shows: app.showsTypingIndicator && PaneCard.isFocusedPane(tab),
                    fieldFocused: tab?.liveState.isEditableFocused == true, color: palette.accent,
                    look: TypingHaloLook.look(for: palette.resolvedColorScheme),
                    cornerRadius: cornerRadius, inset: inset, avoid: avoid)
  }
}

struct TypingHaloLayer: NSViewRepresentable {
  let tabID: UUID?
  let shows: Bool
  let fieldFocused: Bool
  let color: Color
  let look: TypingHaloLook
  let cornerRadius: CGFloat
  let inset: CGFloat
  let avoid: CGRect?

  func makeNSView(context: Context) -> TypingHaloView { TypingHaloView() }

  func updateNSView(_ view: TypingHaloView, context: Context) {
    view.update(tabID: tabID, shows: shows, fieldFocused: fieldFocused, color: color.resolve(in: context.environment).cgColor,
                look: look, cornerRadius: cornerRadius, inset: inset, avoid: avoid)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: TypingHaloView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// A soft accent glow cast by the card's rounded shape, under the page: as typing starts (the person's own key, click or
/// scroll, `TypingHalo.pulses`) its opacity rises and fades in about a quarter second (`designedDuration`), in Core Animation; nothing is
/// drawn over the page and nothing stays: at rest its opacity is 0, so no shadow pass runs (the held ring's glow was drawn
/// on every frame while lit, and WindowServer redid the glass behind it).
final class TypingHaloView: NSView {
  private let glow = CALayer()
  /// The tab shown and whether its field had the focus, at the last update: a pulse needs the focus to rise in the same
  /// tab (a switch of tab, or of split pane, only resets this).
  private var tabID: UUID?
  private var wasFocused = false
  private var focusLostAt: TimeInterval = -.infinity
  private var pulseEndsAt: TimeInterval = 0
  private var cornerRadius: CGFloat = 0
  private var inset: CGFloat = 0
  private var avoid: CGRect?
  /// Designed length; it plays at the app's (`Motion`, × 0.75 today: about 225 ms).
  static let designedDuration: Double = 0.3
  /// The glow's strength by the theme's tone (`TypingHaloLook`): a change only sets it, nothing animates.
  private var look = TypingHaloLook.soft
  /// Pulses started so far (E2E: one for the person's click into a field, none for a field focused by the page).
  static var pulsesStarted = 0

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    glow.shadowOffset = .zero
    glow.shadowRadius = look.blur
    glow.shadowOpacity = 0
    layer?.addSublayer(glow)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    place()
  }

  func update(tabID: UUID?, shows: Bool, fieldFocused: Bool, color: CGColor, look: TypingHaloLook, cornerRadius: CGFloat,
              inset: CGFloat, avoid: CGRect?) {
    if cornerRadius != self.cornerRadius || inset != self.inset || avoid != self.avoid || look != self.look {
      self.cornerRadius = cornerRadius
      self.inset = inset
      self.avoid = avoid
      self.look = look
      place()
    }
    let now = ProcessInfo.processInfo.systemUptime
    let sameTab = tabID == self.tabID
    if sameTab, wasFocused, !fieldFocused { focusLostAt = now }
    let pulses = TypingHalo.pulses(focusRose: sameTab && fieldFocused && !wasFocused, shows: shows,
                                   personJustActed: PeekCardEdgesView.personJustActed,
                                   animationsAllowed: AnimationPolicy.app.enabled, reduceMotion: Motion.reduceMotion,
                                   sinceFocusLost: now - focusLostAt, pulseRunning: now < pulseEndsAt)
    self.tabID = tabID
    wasFocused = fieldFocused
    guard pulses else { return }
    Self.pulsesStarted += 1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glow.shadowColor = color
    CATransaction.commit()
    let pulse = Self.pulse(peak: look.peakOpacity)
    pulseEndsAt = now + pulse.duration
    glow.add(pulse, forKey: Self.key)
  }

  private static let key = "dew.typing.halo"

  private static func pulse(peak peakOpacity: Float) -> CAKeyframeAnimation {
    let pulse = CAKeyframeAnimation(keyPath: "shadowOpacity")
    pulse.values = [0, peakOpacity, 0]
    pulse.keyTimes = [0, 0.3, 1]
    pulse.timingFunctions = [CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .easeIn)]
    pulse.duration = Motion.duration(designedDuration)
    return pulse
  }


  private func place() {
    let frame = bounds.insetBy(dx: inset, dy: inset)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    glow.frame = frame
    glow.shadowRadius = look.blur
    // The glow's shape: the card's, `look.spread` wider on every side (the strong look, on a light theme).
    let radius = min(cornerRadius, frame.width / 2, frame.height / 2) + look.spread
    glow.shadowPath = frame.width > 0 && frame.height > 0
      ? CGPath(roundedRect: CGRect(origin: .zero, size: frame.size).insetBy(dx: -look.spread, dy: -look.spread),
               cornerWidth: max(0, radius), cornerHeight: max(0, radius), transform: nil)
      : nil
    // Split screen: the glow cut out over the other card (even-odd: everything around, less that card), so it never falls
    // on the other page. Only then: a single page has no mask, and no offscreen pass for it.
    if let avoid, frame.width > 0 {
      let mask = (glow.mask as? CAShapeLayer) ?? CAShapeLayer()
      let path = CGMutablePath()
      let reach = 4 * look.blur
      path.addRect(CGRect(origin: .zero, size: frame.size).insetBy(dx: -reach, dy: -reach))
      let other = avoid.offsetBy(dx: -frame.minX, dy: -frame.minY)
      let otherRadius = min(cornerRadius, other.width / 2, other.height / 2)
      path.addPath(CGPath(roundedRect: other, cornerWidth: max(0, otherRadius), cornerHeight: max(0, otherRadius), transform: nil))
      mask.fillRule = .evenOdd
      mask.frame = CGRect(origin: .zero, size: frame.size)
      mask.path = path
      glow.mask = mask
    } else {
      glow.mask = nil
    }
    CATransaction.commit()
  }
}

/// A card cut back by `inset` on every side, its corners kept (behind a Peek); animatable, so it closes in on the spring.
struct PeekCutBack: Shape {
  var inset: CGFloat
  let cornerRadius: CGFloat
  var animatableData: CGFloat {
    get { inset }
    set { inset = newValue }
  }
  func path(in rect: CGRect) -> Path {
    RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style).path(in: rect.insetBy(dx: inset, dy: inset))
  }
}

/// A layer cut back behind a Peek: a rounded mask `inset` in on every side of its area (the layer's bounds, or the pane
/// the layer is the top of), closing in and opening out on the Peek's spring in Core Animation, so the render server
/// moves it and the main thread does nothing per frame. Its area isn't moved or resized: the content keeps its place
/// and size. With no inset left the mask goes once the spring has settled, so the layer's own corners clip again, unless
/// it `keepsMask` (a layer whose own corners aren't its area's: the band, the top of its pane).
@MainActor final class PeekCutBackMask {
  private(set) var inset: CGFloat = 0
  var keepsMask = false
  private var area: (CGRect) -> CGRect = { $0 }
  /// The area the mask was last placed on (a resize while it moves: it goes to the new one at once).
  private var placedArea: CGRect?
  /// Bumped on every change: a settle from an earlier close doesn't take off the mask of a later Peek.
  private var generation = 0

  func set(_ inset: CGFloat, cornerRadius: CGFloat, on layer: CALayer, area: @escaping (CGRect) -> CGRect = { $0 }) {
    self.area = area
    let animates = AnimationPolicy.app.enabled
    guard inset != self.inset else {
      if keepsMask, layer.mask == nil { layer.mask = Self.makeMask() }
      if let mask = layer.mask {
        if mask.cornerRadius != cornerRadius { Self.withoutActions { mask.cornerRadius = cornerRadius } }
        // Animations turned off while it moves: where it ends, at once.
        if !animates, mask.animation(forKey: Self.key) != nil {
          mask.removeAnimation(forKey: Self.key)
          if inset == 0, !keepsMask { layer.mask = nil }
        }
      }
      place(on: layer)
      return
    }
    let full = area(layer.bounds)
    let from = layer.mask?.presentation()?.bounds.size ?? layer.mask?.bounds.size
      ?? CGSize(width: full.width - 2 * self.inset, height: full.height - 2 * self.inset)
    self.inset = inset
    generation &+= 1
    let mask = layer.mask ?? Self.makeMask()
    Self.withoutActions {
      mask.cornerRadius = cornerRadius
      mask.frame = full.insetBy(dx: inset, dy: inset)
    }
    placedArea = full
    layer.mask = mask
    mask.removeAnimation(forKey: Self.key)
    guard animates else {
      if inset == 0, !keepsMask { layer.mask = nil }
      return
    }
    // Additive: the spring carries only the difference from where it was, so the area can change under it (the card
    // resizing while a Peek opens) without ending it (`place`).
    let to = mask.bounds.size
    let spring = PeekSpring.animation("bounds.size", from: NSValue(size: CGSize(width: from.width - to.width, height: from.height - to.height)),
                                      to: NSValue(size: .zero))
    spring.isAdditive = true
    mask.add(spring, forKey: Self.key)
    guard inset == 0, !keepsMask else { return }
    let generation = self.generation
    Task { @MainActor [weak self, weak layer, weak mask] in
      try? await Task.sleep(for: .seconds(spring.duration))
      guard let self, self.generation == generation, let layer, layer.mask === mask else { return }
      layer.mask = nil
    }
  }

  /// After the layer's bounds (or its area) change: the mask on the new area at once; a Peek spring under way goes on
  /// from there (it is additive), so a band following its card on every frame doesn't end it.
  func place(on layer: CALayer) {
    guard let mask = layer.mask else { return }
    let full = area(layer.bounds)
    guard full != placedArea else { return }
    placedArea = full
    Self.withoutActions { mask.frame = full.insetBy(dx: inset, dy: inset) }
  }

  private static let key = "dew.peek.cutBack"

  private static func makeMask() -> CALayer {
    let mask = CALayer()
    mask.backgroundColor = NSColor.black.cgColor
    mask.cornerCurve = WindowCorners.layerCurve
    return mask
  }

  private static func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }
}

/// A page card's faint fill (`.fill`, under the page) or its outline and typing glow (`.outline`, over it), drawn by
/// Core Animation so that behind a Peek it closes in with the card on the Peek's spring (`PeekCutBackMask`) without
/// SwiftUI re-rendering per frame. The outline is `RoundedRectangle(cornerRadius:).inset(by: lineWidth / 2)
/// .stroke(lineWidth:)` on the card `inset` in: a border that wide; its glow is cast by the border alone. A change of
/// colour, width or glow (typing starts or stops) eases over on the same spring, as SwiftUI's did.
struct PeekCardEdges: NSViewRepresentable {
  enum Role { case fill, outline }
  let role: Role
  let color: Color
  var lineWidth: CGFloat = 0
  var glow: Color = .clear
  let cornerRadius: CGFloat
  let inset: CGFloat
  /// The main card's fill: its right edge, each time it moves, for the side card's slide (`SideCardMotion.mainCardEdge`).
  var edgeReport: SideCardMotion? = nil

  func makeNSView(context: Context) -> PeekCardEdgesView { PeekCardEdgesView() }

  func updateNSView(_ view: PeekCardEdgesView, context: Context) {
    view.edgeReport = edgeReport
    let environment = context.environment
    view.show(PeekCardEdgesView.Look(filled: role == .fill, color: color.resolve(in: environment).cgColor, lineWidth: lineWidth,
                                     glow: glow.resolve(in: environment).cgColor, cornerRadius: cornerRadius),
              inset: inset)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PeekCardEdgesView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

final class PeekCardEdgesView: NSView {
  struct Look: Equatable {
    var filled: Bool
    var color: CGColor
    var lineWidth: CGFloat
    var glow: CGColor
    var cornerRadius: CGFloat
  }

  private let shape = CALayer()
  private var look: Look?
  private var inset: CGFloat = 0
  /// Bumped on every change of glow: a fade's end only takes the shadow away if no later change came.
  private var glowGeneration = 0
  private static let keys = ["dew.peek.cutBack", "dew.peek.borderColor", "dew.peek.borderWidth", "dew.peek.shadowColor"]
  /// The typing look's own springs (not the Peek's cut-back).
  private static let lookKeys = ["dew.peek.borderColor", "dew.peek.borderWidth", "dew.peek.shadowColor"]

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    shape.cornerCurve = WindowCorners.layerCurve
    shape.shadowOffset = .zero
    shape.shadowRadius = 4
    shape.shadowOpacity = 0
    layer?.addSublayer(shape)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Who hears where its right edge is (the main card's fill, for the side card's slide).
  weak var edgeReport: SideCardMotion?

  override func layout() {
    super.layout()
    edgeReport?.mainCardEdge(convert(bounds, to: nil).maxX)
    let frame = bounds.insetBy(dx: inset, dy: inset)
    guard shape.frame != frame else { return }
    // A resize while it moves: the new size at once.
    shape.removeAnimation(forKey: "dew.peek.cutBack")
    Self.withoutActions { self.shape.frame = frame }
  }

  /// The typing look (the outline's width and glow) eases in and out on the spring only when the person pressed a key,
  /// clicked or scrolled in the last second (`PageComebacks.lastInputAt`, which also counts a second as the person's): a
  /// field focused by their own hand, or left when their Enter navigates. A page moving the focus by script (autofocus,
  /// an editor, a test suite: Speedometer does it constantly) gets the look at once. A spring redraws the window on every
  /// frame while it runs, beside the page's own frames: about 1.3 Speedometer points on the M4. Other changes of the
  /// outline (the appearance's colour) ease as before.
  /// `DEW_SHELL_TYPING_SPRING_ALWAYS=1` brings back the spring on every change, for measuring.
  static let lookSpringAfterInput: TimeInterval = 1.0
  private static let springAlways = ProcessInfo.processInfo.environment["DEW_SHELL_TYPING_SPRING_ALWAYS"] != nil
  static var personJustActed: Bool {
    springAlways || ProcessInfo.processInfo.systemUptime - PageComebacks.lastInputAt < lookSpringAfterInput
  }

  func show(_ new: Look, inset newInset: CGFloat) {
    let animates = AnimationPolicy.app.enabled
    // Animations turned off while something moves: where it ends, at once.
    if !animates, shape.animationKeys()?.isEmpty == false {
      for key in Self.keys { shape.removeAnimation(forKey: key) }
      glowGeneration &+= 1
      if let look, !look.filled, look.glow.alpha == 0 { Self.withoutActions { self.shape.shadowOpacity = 0 } }
    }
    if new != look {
      let old = look
      look = new
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      shape.cornerRadius = new.cornerRadius
      if new.filled {
        shape.backgroundColor = new.color
        shape.shadowOpacity = 0
      } else {
        // Each change from what shows now, on the spring, when the person caused it; at once otherwise, any spring still
        // running from an earlier change ending where the new look is.
        var glowFades = false
        // The typing look itself: the width, or the glow coming or going (its colour follows the appearance, which eases).
        let typingLookChanges = old.map { $0.lineWidth != new.lineWidth || ($0.glow.alpha > 0) != (new.glow.alpha > 0) } ?? false
        let eases = animates && (!typingLookChanges || Self.personJustActed)
        if !eases, shape.animationKeys()?.isEmpty == false {
          for key in Self.lookKeys { shape.removeAnimation(forKey: key) }
        }
        if eases, let old, !old.filled {
          let shown = shape.presentation() ?? shape
          if old.color != new.color { ease("borderColor", from: shown.borderColor, to: new.color) }
          if old.lineWidth != new.lineWidth { ease("borderWidth", from: shown.borderWidth, to: new.lineWidth) }
          if old.glow != new.glow {
            ease("shadowColor", from: shown.shadowColor, to: new.glow)
            glowFades = old.glow.alpha > 0
          }
        }
        if old?.glow != new.glow { glowGeneration &+= 1 }
        shape.borderColor = new.color
        shape.borderWidth = new.lineWidth
        Self.lastOutlineWidth = new.lineWidth
        shape.shadowColor = new.glow
        // No glow: no shadow pass at all, once a fading one is out.
        if new.glow.alpha > 0 || glowFades {
          shape.shadowOpacity = 1
        } else {
          shape.shadowOpacity = 0
        }
        if glowFades, new.glow.alpha == 0 {
          let duration = PeekSpring.animation("shadowColor", from: nil, to: new.glow).duration
          let generation = glowGeneration
          Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard let self, self.glowGeneration == generation else { return }
            Self.withoutActions { self.shape.shadowOpacity = 0 }
          }
        }
      }
      CATransaction.commit()
    }
    guard newInset != inset else { return }
    let from = (shape.presentation() ?? shape).bounds
    inset = newInset
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    shape.frame = bounds.insetBy(dx: inset, dy: inset)
    CATransaction.commit()
    shape.removeAnimation(forKey: "dew.peek.cutBack")
    // Never laid out yet (it just appeared): where it is, with nothing to close in from.
    guard animates, bounds.width > 0, from.width > 0 else { return }
    shape.add(PeekSpring.animation("bounds", from: NSValue(rect: from), to: NSValue(rect: shape.bounds)), forKey: "dew.peek.cutBack")
  }

  private func ease(_ keyPath: String, from: Any?, to: Any) {
    shape.add(PeekSpring.animation(keyPath, from: from, to: to), forKey: "dew.peek.\(keyPath)")
    if keyPath == "borderWidth" { Self.lookSpringsStarted += 1 }
  }

  /// The typing look's springs started so far, and the outline width last set (E2E: a field focused by the page's script
  /// starts none and gets its look at once).
  static var lookSpringsStarted = 0
  static var lastOutlineWidth: CGFloat = 0

  private static func withoutActions(_ body: () -> Void) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    body()
    CATransaction.commit()
  }
}

/// Split-screen / side-view card: a side page, or one of the side views (home, downloads, extensions…).
struct SidePaneCard: View {
  let card: CGRect
  let band: CGFloat
  let content: CGRect
  let cornerRadius: CGFloat
  let isOverlay: Bool
  /// The main card: the side page's typing halo is cut out over it (`PaneCard.neighbour`).
  var neighbour: CGRect? = nil
  /// The closed cheat sheet kept in the window (`SideCardHost`), at the place it opens at: not drawn, no clicks; its
  /// kept sheet out of the accessibility tree from the close's first frame and its hosting view hidden after a moment
  /// (`KeptCheatSheetSlotView.hideDelay`).
  /// Opening it shows the same views again, which no longer leave and join the window at every close and open: with an
  /// assistive app running (an AX client: VoiceOver, window managers, launchers, password managers), SwiftUI updates its
  /// accessibility focus for each hosting view joining the window.
  var parked = false
  /// A Peek is up (`PaneCard.peekShown`): given by the side card's host.
  var peekShown: Bool? = nil
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  /// `DEW_PANEL_VIEWS_REATTACH=1`: a closed cheat sheet's card leaves the window, as before (its kept sheet's hosting view
  /// taken out of the window, put back at the next opening).
  static let reattaches = ProcessInfo.processInfo.environment["DEW_PANEL_VIEWS_REATTACH"] == "1"

  /// The side view stays in the window while closed: the kept cheat sheet (`KeptCheatSheet`; not with
  /// `DEW_RIGHT_PANEL_OPEN_OLD=1`, which makes a new one each time). Not the other side views (a page, downloads, Dew Agent,
  /// extensions: they read live state or start work as they appear).
  @MainActor static func keepsClosed(_ app: AppState) -> Bool {
    !reattaches && !RightPanelOpen.old && app.rightPanel.sideViewType == .cheatSheet && app.commandSystem != nil
  }

  var body: some View {
    Group {
      if isOverlay {
        // Hover mode (a main page dragged while the panel was closed): the side content is hidden
        // and only the drop target shows, blurring the main card under it (0.2 s fade — run
        // by Core Animation in `SplitScreenDropTargetOverlay`).
        SplitScreenDropTargetOverlay(cornerRadius: cornerRadius)
          .frame(width: max(0, card.width), height: max(0, card.height))
          .offset(x: card.minX, y: card.minY)
      } else {
        sideContent
      }
    }
    // Kept, closing or opening: everything in it at its place at once; opening, only its opacity moves, as the fade a new
    // card came in with (`.opacity` insertion).
    .animation(nil, value: parked)
    .opacity(parked ? 0 : 1)
    // Closing, at once (a removed card went in one frame, no fade: measured frame by frame);
    // a fade here made the close show up to ~10-30 ms later.
    .transaction(value: parked) { if parked { $0.animation = nil } }
    .allowsHitTesting(!parked)
    // Not `.accessibilityHidden(parked)`: flipping it made SwiftUI redo the card's accessibility in the close's turn (an
    // assistive app running); the slot hides its sheet from VoiceOver itself, and the rest of the card has no element.
  }

  /// The side card as it casts the levitation shadow: a page card's (`PaneCard.shadowCard`), a side view's own frame, none
  /// for the drop target.
  @MainActor static func shadowCard(_ app: AppState, card: CGRect, cornerRadius: CGFloat) -> CardLevitationShadow.Card? {
    if app.rightPanel.showHover { return nil }
    if PaneToolbarTint.sideShowsPage(app) { return PaneCard.shadowCard(card: card, cornerRadius: cornerRadius) }
    return CardLevitationShadow.Card(rect: card, cornerRadius: cornerRadius)
  }

  @ViewBuilder
  private var sideContent: some View {
    if PaneToolbarTint.sideShowsPage(app) {
      PaneCard(pane: .side, card: card, band: band, content: content, cornerRadius: cornerRadius, neighbour: neighbour,
               peekShown: peekShown)
    } else {
      ZStack {
        switch app.rightPanel.sideViewType {
        case .downloadManager: DownloadsSideView()
        case .extensions: ExtensionsSideSlot(showsPopup: false)
        case .modal(.extensionPopup): ExtensionsSideSlot(showsPopup: true)
        case .modal(.extensionSidePanel(let id)):
          if let extensions = app.extensions { extensions.sidePanelView(id) } else { SplitScreenHomeView() }
        case .cheatSheet:
          // Kept built after its first showing (`KeptCheatSheet`); `DEW_RIGHT_PANEL_OPEN_OLD=1`: a new one each time.
          if let commands = app.commandSystem {
            if RightPanelOpen.old { commands.cheatSheetView() } else { KeptCheatSheetSlot(app: app, commands: commands, parked: parked) }
          } else {
            SplitScreenHomeView()
          }
        default: SplitScreenHomeView()
        }
      }
      // The band above it is the view's own background.
      .padding(.top, band)
      .frame(width: max(0, card.width), height: max(0, card.height))
      // The Lazy Search glass from macOS 26 (2026-10-29); the views on it draw no background of their own there.
      .background { if LiquidGlass.isAvailable { PanelGlass(cornerRadius: cornerRadius) } else { palette.background } }
      .overlay(alignment: .top) {
        // In line with a page card's divider: its band starts inside the card's outline. Always there, at the band's
        // edge as it opens or closes (no fade), cut off with it.
        ToolbarBandDivider(colorScheme: nil)
          .frame(maxHeight: .infinity, alignment: .bottom)
          .modifier(PixelHeight(height: band > 0.5 ? band + (cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0) : 0, width: nil))
          .clipped()
      }
      .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style))
      .offset(x: card.minX, y: card.minY)
    }
  }
}

/// `RootView`'s box: the cheat sheet has been shown in this window (not observed: only the body sets it, as it shows).
@MainActor
final class KeptSidePanel {
  var kept = false
}

/// The toolbar band's look for a card (unified top bar): the page's own top colour, or the gradient along its top edge,
/// so the URL row and the page read as one piece, and the appearance the top bar's controls take on it. In incognito the
/// ink band (`InkGlass.band`): the band is Dew's chrome, which goes dark there, while the page keeps its colours.
struct PaneToolbarTint: Equatable {
  var color: Color
  /// Left to right across the band, instead of `color` (a page whose top is a smooth ramp, e.g. Slack's header).
  var gradient: Gradient?
  /// The page's look it was made from (nil: the frame or title-bar colour).
  var appearance: ToolbarAppearance?
  /// nil = the window's appearance.
  var colorScheme: ColorScheme?
  /// How the controls on the band are inked against its actual colours (`ToolbarInk`).
  var ink: ToolbarInk?
  /// New Page: the band is clear over the new-page gradient, which runs up under it, and has no divider.
  var overBackdrop = false

  /// A page card's band: the page's top (`TabLiveState.toolbarAppearance`). Before a new page's first colours: the
  /// pre-paint cover's colour (the title-bar colour); an error page or a mini-window placeholder: the frame colour
  /// they're drawn on; New Page (or no page): clear over its gradient, with controls for the gradient's lightness.
  @MainActor init(tab: BrowserTab?, palette: Palette) {
    if palette.incognito {
      self.init(color: palette.titleBar, colorScheme: .dark, palette: palette)
      return
    }
    if tab?.dewPage == .findTheRaccoon {
      // The game's page: the band is its night sky, so the bar and the game are one piece.
      self.init(color: RaccoonGame.night, colorScheme: .dark)
      ink = ToolbarInk(backgrounds: [RaccoonGame.nightRGBA], isDark: true)
      return
    }
    if let live = tab?.liveState, tab?.isNativePage == false {
      if live.miniWindowID != nil || live.loadState.error != nil {
        self = .frame(palette)
        return
      }
      if let appearance = live.toolbarAppearance {
        let scheme: ColorScheme = appearance.prefersLightScheme ? .light : .dark
        switch appearance {
        case .solid(let rgba):
          self.init(color: Color(rgba: rgba), colorScheme: scheme)
          ink = ToolbarInk(backgrounds: [rgba], isDark: scheme == .dark)
        case .gradient(let stops):
          // Static stops in sRGB, mixed like the page's CSS gradient; the card's band spans the page's width.
          self.init(color: Color(rgba: appearance.color(at: 0.5)),
                    gradient: Gradient(stops: stops.map { .init(color: Color(rgba: $0.color), location: $0.location) }),
                    colorScheme: scheme)
          // Points along the whole ramp, as drawn: an accent can match a colour inside it, not only an end.
          ink = ToolbarInk(backgrounds: (0...8).map { appearance.color(at: Double($0) / 8) }, isDark: scheme == .dark)
        }
        self.appearance = appearance
        return
      }
    }
    if tab?.isNativePage ?? true {
      let look = NewPageBackgroundView.look(palette)
      self.init(color: .clear, colorScheme: look.prefersLightScheme ? .light : .dark)
      // Inked against what is under the band: the gradient's top edge, or the picture's dots there (`topBand`).
      ink = ToolbarInk(backgrounds: look.topBand, isDark: !look.prefersLightScheme)
      overBackdrop = true
      return
    }
    self.init(color: palette.titleBar, colorScheme: palette.titleBarColorScheme ?? palette.preferredColorScheme, palette: palette)
  }

  init(color: Color, gradient: Gradient? = nil, colorScheme: ColorScheme?) {
    self.color = color
    self.gradient = gradient
    self.colorScheme = colorScheme
  }

  /// A band of a palette colour (the title bar, the frame), its ink worked out from that colour in the band's appearance.
  @MainActor init(color: Color, colorScheme: ColorScheme?, palette: Palette) {
    self.init(color: color, colorScheme: colorScheme)
    let scheme = colorScheme ?? palette.resolvedColorScheme
    if let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua) {
      ink = ToolbarInk(backgrounds: [color.srgbRGBA(for: appearance)], isDark: scheme == .dark)
    }
  }

  /// The band's fill; a gradient runs from `start` to `end` (fractions of the band's width) and carries its end colours on.
  @ViewBuilder func fill(from start: CGFloat = 0, to end: CGFloat = 1) -> some View {
    if let gradient {
      LinearGradient(gradient: gradient, startPoint: UnitPoint(x: start, y: 0.5), endPoint: UnitPoint(x: end, y: 0.5))
    } else {
      color
    }
  }

  /// A card drawn on the frame colour (side views, error page, mini-window placeholder).
  @MainActor static func frame(_ palette: Palette) -> PaneToolbarTint {
    PaneToolbarTint(color: palette.background, colorScheme: palette.preferredColorScheme, palette: palette)
  }

  @MainActor static func main(_ app: AppState, palette: Palette) -> PaneToolbarTint {
    PaneToolbarTint(tab: app.displayedPrimaryTab, palette: palette)
  }

  @MainActor static func side(_ app: AppState, palette: Palette) -> PaneToolbarTint {
    sideShowsPage(app) ? PaneToolbarTint(tab: app.displayedSecondaryTab, palette: palette) : .frame(palette)
  }

  /// The side card shows a page (else a side view: home, downloads, extensions…).
  @MainActor static func sideShowsPage(_ app: AppState) -> Bool {
    app.rightPanel.sideViewType == .sideWebView && app.displayedSecondaryTab != nil
  }
}

/// A card's band fill. A new look fades in over the previous one (0.2 s), which stays opaque underneath, so the page never
/// shows through midway; Reduce Motion switches at once. Only the fill fades, and only within one appearance: the
/// controls' appearance switches at once, so a band turning from light to dark (or back) switches at once too. A change
/// no one can see (`ToolbarBandFade`: within ΔE76 2, as a busy page's resampled top mostly is) takes the new colour at
/// once on the layer shown, or is left as drawn under one 8-bit step: no crossfade layer for it.
/// Core Animation layers: the fade runs in the render server (a SwiftUI animation re-rendered the window's SwiftUI tree
/// every frame on the main thread, about 5 points of main-thread CPU in the Magic perf churn phases).
struct ToolbarBandFill: NSViewRepresentable {
  let tint: PaneToolbarTint
  let start: CGFloat
  let end: CGFloat
  /// The faint divider along its bottom (`ToolbarBandDivider`'s look), drawn here so the Peek's cut-back mask clips it.
  var divider = false
  /// Behind a Peek: the card cut back by this on every side (`ToolbarBandFillView.cutBack`), its corners `cornerRadius`,
  /// on the pane `paneSize` big (the band is its top).
  var cutBack: CGFloat = 0
  var cornerRadius: CGFloat = 0
  var paneSize: CGSize = .zero
  /// The page it's the band of: another page's look comes at once (fades are within a page). Passed in, not an `.id`:
  /// a new view had no earlier frame, and with a page attached mid-motion it stood at its end while the card slid
  ///.
  var pageID: UUID?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func makeNSView(context: Context) -> ToolbarBandFillView { ToolbarBandFillView() }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: ToolbarBandFillView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }

  func updateNSView(_ view: ToolbarBandFillView, context: Context) {
    let samePage = view.pageID == pageID
    view.pageID = pageID
    view.show(ToolbarBandFillView.Look(tint: tint, start: start, end: end), fade: !reduceMotion && samePage)
    view.showDivider(divider ? ToolbarBandDivider.color(tint.colorScheme, in: context.environment) : nil,
                     scale: context.environment.displayScale)
    view.cutBack(by: cutBack, cornerRadius: cornerRadius, pane: paneSize)
  }
}

final class ToolbarBandFillView: NSView {
  struct Look: Equatable {
    var tint: PaneToolbarTint
    var start: CGFloat
    var end: CGFloat
  }

  static let fadeDuration: CFTimeInterval = 0.2
  /// `DEW_BAND_FADE_EVERY_SAMPLE=1` (read once at launch): every new colour fades, however small (the old way). Kill
  /// switch for `ToolbarBandFade`'s small-change step. Also on with `DEW_PANE_TOP_SEED_ALWAYS=1` (and so with
  /// `DEW_PANE_ATTACH_OLD=1`): the page-host lane's ladder, this change is only run on top of those.
  static let fadesEverySample = ProcessInfo.processInfo.environment["DEW_BAND_FADE_EVERY_SAMPLE"] == "1"
    || BrowserContainerView.seedsTopAlways
  private var look: Look?
  /// `ToolbarBandFill.pageID` as of the last update.
  var pageID: UUID?
  /// The visible look's layer (on top of the fills); layers under it are earlier looks still fading out from under it.
  private var top: CAGradientLayer?
  /// Over the fills, along the bottom: never stretched to the band or removed with an old look.
  private let divider = CALayer()
  private var dividerHeight: CGFloat = 1
  private let cutBackMask = {
    // Its own corners are the band's, not its pane's: the pane's rounded top clips it at rest too.
    let mask = PeekCutBackMask()
    mask.keepsMask = true
    return mask
  }()

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    divider.isHidden = true
    layer?.addSublayer(divider)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for sublayer in layer?.sublayers ?? [] where sublayer !== divider { sublayer.frame = bounds }
    placeDivider()
    CATransaction.commit()
    if let layer { cutBackMask.place(on: layer) }
  }

  /// The divider in `color` (nil: none), one pixel at `scale`.
  func showDivider(_ color: CGColor?, scale: CGFloat) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    divider.isHidden = color == nil
    divider.backgroundColor = color
    dividerHeight = 1 / max(1, scale)
    placeDivider()
    CATransaction.commit()
  }

  private func placeDivider() {
    divider.frame = CGRect(x: 0, y: bounds.height - dividerHeight, width: bounds.width, height: dividerHeight)
  }

  /// Cuts the band back with its card behind a Peek, on the Peek's spring: a mask the pane's size, `inset` in on every
  /// side, so its top corners and sides are the card's (`PeekCutBack`) and its bottom is past the band's.
  func cutBack(by inset: CGFloat, cornerRadius: CGFloat, pane: CGSize) {
    guard let layer else { return }
    // As wide as the band is now (it follows its card on every frame), as tall as the pane: the corners are the card's.
    cutBackMask.set(inset, cornerRadius: cornerRadius, on: layer,
                    area: { bounds in CGRect(x: 0, y: 0, width: bounds.width, height: pane.height) })
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    // Frame and title-bar colours resolve per appearance.
    if let look, let top { configure(top, look) }
  }

  func show(_ new: Look, fade: Bool) {
    if new == look, !fade, let top {
      // Another page with the same look as a fade still running: its look at once, not the last page's fade.
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      top.removeAnimation(forKey: "fadeIn")
      CATransaction.commit()
      removeLayers(under: top)
      return
    }
    guard new != look, let host = layer else { return }
    let previous = look
    // A colour change on the same page that no one can see, its controls unchanged: no crossfade (`ToolbarBandFade`).
    // Measured against the colour shown, so small changes in a row still fade once they add up to a visible one.
    if fade, let previous, let top, previous.tint != new.tint, keepsControls(previous.tint, new.tint) {
      let distance = bandLook(previous.tint).flatMap { a in bandLook(new.tint).map { ToolbarBandFade.distance(a, $0) } }
        ?? .infinity
      let step = ToolbarBandFade.step(distance: distance, everySample: Self.fadesEverySample)
      if step != .fade {
        ShellPerfCounters.band(step, page: pageID)
        // Left as drawn only while the band's span is the same (else the span moves at once, as before), and only between a
        // page's own colours: a palette colour (the title-bar cover, the frame) is redrawn per appearance, so a change to or
        // from one is taken.
        if step == .snap || previous.start != new.start || previous.end != new.end || previous.tint.appearance == nil
            || new.tint.appearance == nil {
          look = new
          configure(top, new)
        }
        return
      }
    }
    look = new
    let fill = CAGradientLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.frame = bounds
    configure(fill, new)
    host.insertSublayer(fill, below: divider)
    CATransaction.commit()
    top = fill
    // A new page in the pane, or only the gradient's span moved (a resize): at once. Also when the band turns from light to
    // dark or back, or its ink changes (`ToolbarInk.strong`): the controls on it change at once, and over the old fill
    // they'd be light on light (or dark on dark, or faint) for the whole fade.
    guard fade, let previous, previous.tint != new.tint, keepsControls(previous.tint, new.tint) else {
      removeLayers(under: fill)
      return
    }
    ShellPerfCounters.band(.fade, page: pageID)
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self, weak fill] in
      guard let self, let fill, fill.superlayer != nil else { return }
      self.removeLayers(under: fill)
    }
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 0
    animation.toValue = 1
    animation.duration = Motion.duration(Self.fadeDuration)
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    fill.add(animation, forKey: "fadeIn")
    CATransaction.commit()
  }

  /// The controls on the band look the same on both: the same appearance and ink (a fade keeps them over both fills).
  private func keepsControls(_ a: PaneToolbarTint, _ b: PaneToolbarTint) -> Bool {
    resolvedScheme(a) == resolvedScheme(b) && a.ink?.strong == b.ink?.strong
  }

  /// The band's colours as `configure` draws them: the page's look, or the one colour of a palette band (resolved in this
  /// view's appearance, as `configure` does); none when it's clear (New Page): such a change is never a small one.
  private func bandLook(_ tint: PaneToolbarTint) -> ToolbarAppearance? {
    if tint.overBackdrop { return nil }
    if let appearance = tint.appearance { return appearance }
    if tint.gradient != nil { return nil }
    return .solid(tint.color.srgbRGBA(for: effectiveAppearance))
  }

  /// The appearance the band's controls take (the window's when the tint sets none).
  private func resolvedScheme(_ tint: PaneToolbarTint) -> ColorScheme {
    tint.colorScheme ?? (ColorMath.isDark(effectiveAppearance) ? .dark : .light)
  }

  private func removeLayers(under fill: CALayer) {
    guard let sublayers = layer?.sublayers, let index = sublayers.firstIndex(of: fill) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for below in sublayers[..<index] where below !== divider { below.removeFromSuperlayer() }
    CATransaction.commit()
  }

  private func configure(_ fill: CAGradientLayer, _ look: Look) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    fill.startPoint = CGPoint(x: look.start, y: 0.5)
    fill.endPoint = CGPoint(x: look.end, y: 0.5)
    if let appearance = look.tint.appearance, case .gradient = appearance {
      // Sampled densely from the encoded-sRGB interpolation (the page's CSS one), whatever space Core Animation mixes in.
      // The points `ToolbarBandFade` compares two looks at.
      let count = ToolbarBandFade.samplePoints
      fill.colors = ToolbarBandFade.samples(appearance).map(\.cgColor)
      fill.locations = (0..<count).map { NSNumber(value: Double($0) / Double(count - 1)) }
    } else {
      var cg = CGColor(gray: 1, alpha: 1)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        cg = (NSColor(look.tint.color).usingColorSpace(.sRGB) ?? NSColor(look.tint.color)).cgColor
      }
      fill.colors = [cg, cg]
      fill.locations = nil
    }
    CATransaction.commit()
  }
}

private extension RGBA {
  var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
}

/// The faint line along the bottom of a card's toolbar band, in the band's appearance: one pixel of primary@5 %,
/// fainter than the `primary@8 %` hairline taken out on 09-29.
struct ToolbarBandDivider: View {
  /// The band's appearance (nil = the window's).
  let colorScheme: ColorScheme?

  /// Its colour in the band's appearance (`scheme`, nil = the inherited one), for the band's own layer.
  static func color(_ scheme: ColorScheme?, in environment: EnvironmentValues) -> CGColor {
    var environment = environment
    if let scheme { environment.colorScheme = scheme }
    return Color.primary.opacity(0.05).resolve(in: environment).cgColor
  }
  @Environment(\.displayScale) private var displayScale

  var body: some View {
    Rectangle()
      .fill(Color.primary.opacity(0.05))
      .frame(height: 1 / max(1, displayScale))
      .colorScheme(ifSet: colorScheme)
      .allowsHitTesting(false)
  }
}

extension View {
  /// Forces an appearance on the subtree; nil keeps the inherited one (the view's identity is kept either way).
  func colorScheme(ifSet scheme: ColorScheme?) -> some View {
    transformEnvironment(\.colorScheme) { if let scheme { $0 = scheme } }
  }

  /// Controls on a card's toolbar band: the band's appearance and ink (`ToolbarInk`). nil: off the band (on the frame),
  /// the window's appearance and no band ink.
  func toolbarBand(_ tint: PaneToolbarTint?) -> some View {
    colorScheme(ifSet: tint?.colorScheme).environment(\.toolbarInk, tint?.ink)
  }
}

/// What a pane shows for a tab.
struct PaneContent: View {
  let tab: BrowserTab?
  let contentFrame: CGRect
  let cornerRadius: CGFloat
  /// Final size of the pane's clip (`contentFrame` is relative to it); nil = the content fills it.
  var containerSize: CGSize?
  /// The card's toolbar band: the views drawn here (all but the page) start below it.
  var topInset: CGFloat = 0
  /// Behind a Peek, how far the card is cut back (`PaneCard`): what's drawn here is clipped to it on the Peek's spring,
  /// the page's own view by its mask (`BrowserContainerView.cutBack`).
  var peekInset: CGFloat = 0
  /// An agent's marker label is on the card's edge (`AgentEdgeLabels`), not over the page.
  var agentLabelOnEdge = false
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  /// The page's container, for `PageTopProbe` to move the page with the animated top inset.
  @State private var pageTop = PageTopLink()

  var body: some View {
    page
    .overlay {
      // A swipe chain under way: the page waits under the landed page's colour (`AppState.presentationHold`).
      PresentationCover(hold: app.presentationHold, fades: app.presentationRevealFades, fallback: palette.background)
        .padding(.top, topInset)
    }
  }

  @ViewBuilder
  private var page: some View {
    if let tab, tab.dewPage == .findTheRaccoon {
      // Find the Raccoon: the whole page area under the top bar, on the game's own night sky (the band is that colour too).
      RaccoonGamePage(tab: tab)
        // A game of its own for each page, and for a page turned private: never another's web view, names or best score.
        .id(RaccoonGamePage.Identity(tab: tab.id, isPrivate: app.runtime.isPrivate(tab)))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, topInset)
        .background(RaccoonGame.night)
        .peekCutBack(peekInset, cornerRadius: cornerRadius)
    } else if let tab, let dewPage = tab.dewPage {
      // Dew's own page, on New Page's gradient, drawn here (never loaded in the engine).
      ZStack {
        // A Dew Agent chat's tab: its words on frosted glass, not on the picture's dots (`NewPageFrost`).
        NewPageBackgroundView(frosted: dewPage == .agentThread)
        DewPageView(page: dewPage, tab: tab).padding(.top, topInset)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .peekCutBack(peekInset, cornerRadius: cornerRadius)
    } else if let tab, !tab.isNewPage {
      if tab.liveState.miniWindowID != nil || (tab.liveState.inFullscreenWindow && !tab.liveState.inEngineFullscreenWindow) {
        PoppedOutPlaceholderView(tab: tab)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, topInset)
          .background(palette.background)
          .peekCutBack(peekInset, cornerRadius: cornerRadius)
      } else if let error = tab.liveState.loadState.error {
        ErrorPageView(tab: tab, error: error)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .padding(.top, topInset)
          .background(palette.background)
          .peekCutBack(peekInset, cornerRadius: cornerRadius)
      } else {
        ZStack(alignment: .top) {
          BrowserHostView(tab: tab, runtime: app.runtime, contentFrame: contentFrame, cornerRadius: cornerRadius, containerSize: containerSize,
                          cutBack: peekInset, browserGeneration: tab.liveState.browserGeneration, pageTop: pageTop)
          // The page's top inset as SwiftUI animates it: the page moves with the band's edge on every frame.
          PageTopProbe(link: pageTop)
            .frame(width: 1, height: max(0, contentFrame.minY))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
          // What's drawn over the page: cut back behind a Peek with it (the page's own view is, by its mask).
          pageOverlays(tab).peekCutBack(peekInset, cornerRadius: cornerRadius)
          // In the engine's own fullscreen window: the card over the engine's placeholder, as for the shell's window.
          if tab.liveState.inEngineFullscreenWindow {
            PoppedOutPlaceholderView(tab: tab)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
              .padding(.top, topInset)
              .background(palette.background)
              .peekCutBack(peekInset, cornerRadius: cornerRadius)
          }
        }
      }
    } else if palette.incognito {
      IncognitoNewPageView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, topInset)
        .peekCutBack(peekInset, cornerRadius: cornerRadius)
    } else {
      // Up under the toolbar band, which is clear over it (`PaneToolbarTint.overBackdrop`).
      NewPageBackgroundView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .peekCutBack(peekInset, cornerRadius: cornerRadius)
    }
  }

  private func pageOverlays(_ tab: BrowserTab) -> some View {
    ZStack(alignment: .top) {
      if let passwords = app.passwords {
        // Suggestions under the focused login field (page coordinates → the page view's frame, top-left).
        passwords.suggestionsOverlay(tabID: tab.id)
          .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
          .offset(x: contentFrame.minX, y: contentFrame.minY)
        // Saved addresses under the focused address field.
        if let autofill = passwords.autofill {
          autofill.suggestionsOverlay(tabID: tab.id)
            .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
            .offset(x: contentFrame.minX, y: contentFrame.minY)
        }
      }
      if !tab.liveState.startedFirstLoad {
        palette.titleBar.allowsHitTesting(false)
      }
      // Freed to save memory and coming back: its last picture until the live page has painted. Under the cards
      // below: a slow page's or a stuck or crashed page's card always shows over it.
      PageComebackOverlay(tab: tab, contentFrame: contentFrame)
      // "Still waiting for <host>…" once a navigation has committed nothing for 20 s (SlowPageOverlay.swift). Not while
      // the page is stuck or crashed: that card says what's wrong (its toast goes with the view, back after).
      if tab.liveState.trouble == nil {
        SlowPageOverlay(tab: tab, topInset: topInset).id(tab.id)
      }
      // "This video can't play in Dew" (WebKit routing's bar): the page's glass toast while it shows here.
      ProtectedVideoBarOverlay(tab: tab).id(tab.id)
      // Stuck or crashed: only this page frosts over, with its card.
      PageTroubleOverlay(tab: tab, contentFrame: contentFrame, topInset: topInset)
      // ⌘F: the bar slides in from under the band, as in a mini-window and a Peek (2026-11-25): clipped to the
      // page below the band, so it never shows over the band while it moves. Opening and closing slide
      // (`FindBarView.setShown`), not the pane showing another page with or without its bar.
      ZStack(alignment: .top) {
        if tab.liveState.isFinding {
          FindBarView(tab: tab).transition(.move(edge: .top))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      .clipped()
      .padding(.top, topInset)
      // What an agent points out to the person (`dew point`), under its pointer, over the page view's frame.
      AgentPointOverlay(tab: tab, origin: contentFrame.origin)
        .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
        .offset(x: contentFrame.minX, y: contentFrame.minY)
      // The agent's pointer and the box round what it's about to act on, over the page view's frame (not in the page).
      AgentCursorOverlay(tab: tab)
        .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
        .offset(x: contentFrame.minX, y: contentFrame.minY)
      // An agent acting on the page, or asking the person something on it (`dew`):
      // its label where the card's edge has no room, and its question. (Its glow is over the top bar: `AgentEdgeGlows`.)
      AgentPageOverlay(tab: tab, topInset: topInset, labelOnEdge: agentLabelOnEdge, contentFrame: contentFrame)
      if app.preferences.showLinksOnHover, let link = tab.liveState.hoveredLinkURL {
        PageLinkPreview(link: link, page: tab.url, isPrivate: app.runtime.isPrivate(tab))
          .frame(width: max(0, contentFrame.width), height: max(0, contentFrame.height))
          .offset(x: contentFrame.minX, y: contentFrame.minY)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    // Where the agent's marker and a question's banner are, for what agents point out (`AgentPointOverlay`).
    .coordinateSpace(.named(AgentPointOverlay.cardSpace))
  }
}

private extension View {
  /// Cut back by `inset` on every side behind a Peek, its corners `cornerRadius`, closing in on the Peek's spring
  /// (`PeekCutBack`): what SwiftUI draws in a pane (the page's own view and the band are cut back by Core Animation).
  func peekCutBack(_ inset: CGFloat, cornerRadius: CGFloat) -> some View {
    animation(AnimationPolicy.app(PeekModalContainer.openSpring)) { content in
      content.clipShape(PeekCutBack(inset: inset, cornerRadius: cornerRadius))
    }
  }
}

/// Embeds the tab's `BrowserHandle.view`. The browser view is framed at the pane's CONTENT frame (which may
/// extend under a floating top bar) while this container is the clipped hole.
struct BrowserHostView: NSViewRepresentable {
  let tab: BrowserTab
  let runtime: TabRuntime
  let contentFrame: CGRect
  let cornerRadius: CGFloat
  /// The container's final size (`contentFrame` is relative to it); nil = `contentFrame` fills the container.
  var containerSize: CGSize?
  /// The mini-window's host: the only one that shows a popped-out page (the main pane never re-claims it).
  var isMiniWindow = false
  /// The HTML fullscreen window's host: the only one that shows its page while it is there.
  var isFullscreenWindow = false
  /// Behind a Peek: the page cut back by this on every side (`BrowserContainerView.cutBack`).
  var cutBack: CGFloat = 0
  /// `TabLiveState.browserGeneration`: a new browser for the tab (crash reload, workspace profile change) updates the
  /// host even when nothing else about the page changed.
  var browserGeneration = 0
  /// Where `PageTopProbe` finds this container (nil: the page's top is set, not animated).
  var pageTop: PageTopLink?

  final class Coordinator {
    var updateGeneration = 0
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> BrowserContainerView {
    BrowserContainerView()
  }

  func updateNSView(_ view: BrowserContainerView, context: Context) {
    pageTop?.container = view
    view.topLink = pageTop
    updateBrowser(in: view, coordinator: context.coordinator, animated: context.transaction.animation != nil)
  }

  /// - Parameter animated: SwiftUI animates this update (the container's frame changes over the next frames).
  func updateBrowser(in view: BrowserContainerView, coordinator: Coordinator, animated: Bool = false) {
    coordinator.updateGeneration &+= 1
    let generation = coordinator.updateGeneration
    view.layer?.cornerRadius = cornerRadius
    view.cutBack(by: cutBack, cornerRadius: cornerRadius)
    // Ownership: a page in its fullscreen window belongs to that window's host, a popped-out page to its mini-window's
    // host, otherwise to the main pane. The other hosts release it (never re-claim), whichever SwiftUI updates first.
    guard !tab.liveState.pendingDeletion, Self.owns(tab, isMiniWindow: isMiniWindow, isFullscreenWindow: isFullscreenWindow) else {
      view.show(nil, frame: contentFrame)
      return
    }
    if let browser = runtime.browser(for: tab) {
      // While the page switches engine, the page it leaves stays until the new one's first document (`switchEngine`).
      let shown = runtime.shownView(for: tab) ?? browser.view
      if shown.superview !== view { SwitchCost.count("pane.attach") }
      SwitchCost.measure("pane.show") { view.show(shown, frame: contentFrame, containerSize: containerSize, animated: animated) }
    } else {
      // Creating a browser mutates observable state; never do it inside a view update.
      view.show(nil, frame: contentFrame)
      let runtime = self.runtime, tab = self.tab, frame = contentFrame, containerSize = self.containerSize
      let isMiniWindow = self.isMiniWindow, isFullscreenWindow = self.isFullscreenWindow
      DispatchQueue.main.async { [weak view] in
        MainActor.assumeIsolated {
          // A later update (or dismantle) owns the container now. Check before creating or attaching any browser.
          guard let view, coordinator.updateGeneration == generation,
                !tab.liveState.pendingDeletion, Self.owns(tab, isMiniWindow: isMiniWindow, isFullscreenWindow: isFullscreenWindow),
                let b = SwitchCost.measure("browser.create", { runtime.ensureBrowser(for: tab) }) else { return }
          // The probe may not have moved yet (an animated update's page still starts at its top.
          SwitchCost.measure("pane.show") { view.show(b.view, frame: frame, containerSize: containerSize, inAnimatedUpdate: animated) }
        }
      }
    }
  }

  private static func owns(_ tab: BrowserTab, isMiniWindow: Bool, isFullscreenWindow: Bool) -> Bool {
    // In the engine's own fullscreen window (WebKit's), the page's view stays where it was: the engine put its
    // placeholder there and gives the page back to it.
    if tab.liveState.inFullscreenWindow, !tab.liveState.inEngineFullscreenWindow { return isFullscreenWindow }
    return !isFullscreenWindow && (tab.liveState.miniWindowID != nil) == isMiniWindow
  }

  static func dismantleNSView(_ view: BrowserContainerView, coordinator: Coordinator) {
    coordinator.updateGeneration &+= 1
    view.hideAll()
  }

  /// Fills the offer; never measure the browser subtree through Auto Layout.
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: BrowserContainerView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

/// Clip container for browser views (layer-clipped so Chromium's compositor layers are rounded too). Holds exactly the
/// browser being shown: other pages are removed from the container (never hidden via `isHidden` — the engine owns
/// visibility through `setVisible`, and a view outside any window lets Chromium throttle it).
final class BrowserContainerView: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = WindowCorners.layerCurve
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// The page's edges relative to this container's edges (negative = past them: under a floating top bar).
  /// Kept relative so the page follows the container through SwiftUI's animations: SwiftUI animates this view's frame
  /// every display frame but calls `show` once, and a page framed for the final layout sat at its end size inside a
  /// still-moving container (leaving focus mode flickered the right side, shrank the page, then resized it).
  private var pageInsets = NSEdgeInsets()
  /// The container's size in the layout `show` was given (where an animation of its frame ends).
  private var targetSize: CGSize?
  /// The page's size while the container moves: resizing a Chromium page holds the window's frames until the page has
  /// drawn at the new size, so a page resized on every animation frame froze sidebar / focus mode / split animations
  /// (~0.28 s on real pages) and halved live resize's frame rate. While the container animates the page keeps
  /// the larger of its size and its end size and only the clip moves: no
  /// blank strip, one resize at each end. Through a live resize it grows ahead of the window and follows it at most
  /// every `liveResizeInterval`.
  private var heldSize: CGSize?
  private var lastResize: TimeInterval = 0
  private var attachedFresh = false
  /// The last `show` came with an animation: a direct change (a divider step) needs no hold.
  private var holdsThroughAnimation = false
  private var settleTimer: Timer?
  static let liveResizeInterval: TimeInterval = 0.1
  /// How far ahead of the window the page grows during a live resize (points).
  static let liveResizeSlack: CGFloat = 120
  /// `DEW_PANE_ATTACH_OLD=1` (read once at launch): a page from elsewhere joins the container first and is framed after,
  /// as before (the engine then syncs its page at window entry with the frame it brought). Kill switch for `show`.
  static let attachesBeforeFraming = ProcessInfo.processInfo.environment["DEW_PANE_ATTACH_OLD"] == "1"
  /// `DEW_PANE_TOP_SEED_ALWAYS=1` (read once at launch): a page attached here starts at the probe's top whenever that
  /// differs from the layout's, as before, even on a plain switch (it was then shown taller and resized a turn later).
  /// Kill switch for `show`'s seed. Also on with `DEW_PANE_ATTACH_OLD=1`: this change is only run on top of the framing
  /// before attach, never without it (one switch off = every later one in the lane off).
  static let seedsTopAlways = ProcessInfo.processInfo.environment["DEW_PANE_TOP_SEED_ALWAYS"] == "1" || attachesBeforeFraming

  /// - Parameters:
  ///   - frame: the page's frame for the container's final size.
  ///   - containerSize: that final size (defaults to the frame filling the container).
  ///   - animated: SwiftUI animates the container to that size (the page is held meanwhile); else the page just fits.
  ///   - inAnimatedUpdate: shown a turn after an animated update (a browser made then): the top may move, so a page
  ///     attached now starts at the probe's top, but without `animated`'s hold.
  func show(_ browserView: NSView?, frame: CGRect, containerSize: CGSize? = nil, animated: Bool = false, inAnimatedUpdate: Bool = false) {
    for sub in subviews where sub !== browserView { sub.removeFromSuperview() }
    guard let browserView else {
      liveTop = nil
      attachedMidMotion = false
      return
    }
    let wasHere = browserView.superview === self
    // A page from elsewhere (another workspace's pane, a mini-window) is framed before it joins: the engine syncs the
    // page's surface as it enters the window, there and then, and the frame it brought (its last pane's) was one more
    // resize a turn later, which holds the window's frames until the page has drawn again. Added at the end of `show`.
    var framedBeforeAttach: NSView?
    if browserView.superview !== self {
      browserView.removeFromSuperview()
      if Self.attachesBeforeFraming { addSubview(browserView) } else { framedBeforeAttach = browserView }
      if ShellPerfCounters.enabled { ShellPerfCounters.browserAttaches += 1; ShellPerfCounters.touch() }
      // Its frame is from where it was before (another pane, a mini-window): not a size to keep.
      heldSize = nil
      attachedFresh = true
    }
    browserView.autoresizingMask = []
    let container = containerSize ?? CGSize(width: frame.maxX, height: frame.maxY)
    // An animated new top: the page stays where it is until the probe's first frame moves it (it was framed at the end
    // top here, a turn before the probe's frames began: a 40 pt jump on the first frames of focus mode and split screen).
    // A page attached now starts where the probe stands, not at a frame it brought from another host, but only
    // while that top moves (an animated update, or the probe moved within 0.1 s): on a plain switch to a layout with
    // another top, the probe's height is the old layout's until it is laid out, and starting there showed the page taller
    // than its card (`reach`, rounded up) and resized it a turn later (the settle pass), which held the window's frames
    // until the page had drawn again. A page shown on a switch is resized at most once, at attach.
    // Focus mode, split and Peek motions keep the hold: they are animated, or the probe is moving.
    let topMovesNow = animated || inAnimatedUpdate || topLink?.isMoving == true
    if !wasHere, ShellPerfCounters.enabled, let top = topLink?.top, abs(frame.minY - top) > 0.5 {
      ShellPerfCounters.attachesAtOtherTop += 1
      ShellPerfCounters.touch()
    }
    if !wasHere, !topMovesNow, !Self.seedsTopAlways, liveTop != nil {
      // Left from the page before (its motion's settle pass hadn't run): not a motion this page joins.
      liveTop = nil
    }
    if let link = topLink, liveTop == nil {
      if wasHere, animated, abs(frame.minY - browserView.frame.minY) > 0.5 {
        liveTop = browserView.frame.minY
      } else if !wasHere, let top = link.top, abs(frame.minY - top) > 0.5, topMovesNow || Self.seedsTopAlways {
        liveTop = top
      }
    }
    // A direct change once the top has arrived (a window resize, a divider step), or one that sets another top itself
    // (the motion replaced by a layout without animation): the motion is over, the page fits now rather than at the
    // settle pass. A re-show without animation to the same moving top keeps it.
    if !animated, wasHere, let top = liveTop, top == frame.minY || abs(frame.minY - pageInsets.top) > 0.5 {
      liveTop = nil
      attachedMidMotion = false
      heldSize = nil
    }
    // A page attached while the top moves, seeded here or by the page before it, reaches down to the bottom (`reach`);
    // set afresh for each page.
    if !wasHere { attachedMidMotion = topLink != nil && liveTop != nil }
    pageInsets = NSEdgeInsets(top: frame.minY, left: frame.minX, bottom: container.height - frame.maxY, right: container.width - frame.maxX)
    // A re-show with the same target mid-animation (the browser created a turn later, an observation re-run) isn't the
    // end of the animation: it keeps the hold.
    if animated || targetSize != container { holdsThroughAnimation = animated }
    targetSize = container
    placePage(page: framedBeforeAttach)
    // At the frame `placePage` gives it now: nothing left to write once it is here.
    if let framedBeforeAttach { addSubview(framedBeforeAttach) }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placePage()
    if let layer { cutBackMask.place(on: layer) }
  }

  /// How far the page is cut back behind a Peek, on every side (a mask): it stays where it is, at its size.
  private let cutBackMask = PeekCutBackMask()

  /// Cuts the page back by `inset` on every side on the Peek's spring (`PeekSpring`), or brings its edges back (0).
  func cutBack(by inset: CGFloat, cornerRadius: CGFloat) {
    guard let layer else { return }
    cutBackMask.set(inset, cornerRadius: cornerRadius, on: layer)
  }

  override func viewDidEndLiveResize() {
    super.viewDidEndLiveResize()
    placePage()
  }

  private func pageSize(in container: CGSize) -> CGSize {
    CGSize(width: max(0, container.width - pageInsets.left - pageInsets.right),
           height: max(0, container.height - pageInsets.top - pageInsets.bottom))
  }

  /// Frames the page from the container's current bounds (flipped: y from the top).
  /// - Parameter pending: a page `show` frames before adding it; else the page here.
  private func placePage(settled: Bool = false, page pending: NSView? = nil) {
    // Settled: the probe stood still for the timer's while (or never moved), so the top is where the layout says;
    // cleared first, so this pass ends the hold (it armed one more timer), with no page here too.
    if settled {
      liveTop = nil
      attachedMidMotion = false
    }
    guard let page = pending ?? subviews.first else { return }
    // A spring's last frames wobble within half a point of its end: the page fits the end (each sub-point refit was a
    // page resize, several per sidebar toggle).
    let atTarget = targetSize.map { abs($0.width - bounds.width) < 0.5 && abs($0.height - bounds.height) < 0.5 } ?? true
    let wobble = !settled && holdsThroughAnimation && !inLiveResize && targetSize != nil && atTarget
    let exact = pageSize(in: bounds.size)
    let fit = wobble ? pageSize(in: targetSize ?? bounds.size) : exact
    let current = attachedFresh ? fit : page.frame.size
    attachedFresh = false
    var size = fit
    if !settled, inLiveResize {
      let held = heldSize ?? current
      let ahead = CGSize(width: fit.width + Self.liveResizeSlack, height: fit.height + Self.liveResizeSlack)
      let recent = ProcessInfo.processInfo.systemUptime - lastResize < Self.liveResizeInterval
      if fit.width > held.width || fit.height > held.height {
        // The window outgrew it (the card would show a strip it doesn't cover): at once, ahead of the window both ways.
        size = CGSize(width: max(held.width, ahead.width), height: max(held.height, ahead.height))
      } else if recent || held.width - fit.width <= 2 * Self.liveResizeSlack && held.height - fit.height <= 2 * Self.liveResizeSlack {
        size = held
      } else {
        // Well past the shrinking window: it follows, still ahead of it (a step back needs no resize).
        size = ahead
      }
    } else if !settled, (!atTarget && holdsThroughAnimation) || topMoving {
      let end = targetSize.map { pageSize(in: $0) } ?? fit
      let held = heldSize ?? current
      // From where its top is now down to the container's bottom: a page attached while the top moves (another tab, a
      // browser made a turn later) is no shorter than that. Only that page: one that was here keeps its held
      // size (following the top, it was resized near the end of a motion).
      let reach = attachedMidMotion ? max(0, bounds.height - (liveTop ?? pageInsets.top) - pageInsets.bottom) : 0
      // Both held, the width too, whatever the last update's animation: a later update without one (a second pass of the
      // same change) fitted the width to the card's on its way, three resizes in a sidebar slide (r17 E2E). A direct
      // resize while the top still moves fits once the top has arrived (`slidePageTop`).
      let width = max(held.width, end.width, fit.width)
      let height = max(held.height, end.height, fit.height, reach)
      // A page attached mid-motion, held in whole points: at a fractional size (`reach`, its first width) it was left a
      // point too tall once fitted, a point more with each such attach. Only that page: rounding one that was
      // here would resize it as the motion starts.
      size = attachedMidMotion ? CGSize(width: width.rounded(.up), height: height.rounded(.up)) : CGSize(width: width, height: height)
    }
    // Sized to the end while the card is a fraction of a point off it: fitted exactly once the card stands still.
    if size == exact, liveTop == nil {
      heldSize = nil
      settleTimer?.invalidate()
      settleTimer = nil
    } else {
      heldSize = size
      // An animation's last frame can stop short of the layout's size (rounding) and a live resize can pause: the page
      // fits once its container has stood still (0.4 s, a live resize 0.6 s: a busy Mac's frames and steps come slower).
      settleTimer?.invalidate()
      let timer = Timer(timeInterval: inLiveResize ? 0.6 : 0.4, repeats: false) { [weak self] _ in
        MainActor.assumeIsolated { self?.placePage(settled: true) }
      }
      RunLoop.main.add(timer, forMode: .common)   // live resize runs the event-tracking mode
      settleTimer = timer
    }
    let frame = CGRect(origin: CGPoint(x: pageInsets.left, y: liveTop ?? pageInsets.top), size: size)
    if page.frame != frame {
      if page.frame.size != size { lastResize = ProcessInfo.processInfo.systemUptime }
      if ShellPerfCounters.enabled {
        ShellPerfCounters.pageFrameWrites += 1
        if page.window != nil { ShellPerfCounters.pageFrameWritesInWindow += 1 }
        if page.frame.size != size { ShellPerfCounters.pageResizes += 1 }
        ShellPerfCounters.touch()
      }
      page.frame = frame
    }
  }

  func hideAll() {
    for sub in subviews { sub.removeFromSuperview() }
    // No page to move: a page attached later starts from the probe, not from this one's motion.
    liveTop = nil
    attachedMidMotion = false
  }

  /// The page's top inset as SwiftUI animates it (`PageTopProbe`): entering or leaving focus mode the page's top moves
  /// with the band's edge, on the same frames, instead of jumping to its end at the first one. The page is moved, not
  /// resized, meanwhile (it keeps the larger of its sizes, as through the container's own animation) and fits once at
  /// the end.
  private var liveTop: CGFloat?
  /// The probe that drives `liveTop` (the main pane; other hosts' pages take their top at once).
  weak var topLink: PageTopLink?
  /// Until the settle pass clears the live top, not while it differs from the inset: SwiftUI lays the probe out rounded,
  /// then exact, on each frame, and the rounded pass met the inset early, which fitted the page ~170 ms before the end
  /// and the exact pass held it again. A direct change once the top has arrived ends it at once (`show`).
  private var topMoving: Bool { liveTop != nil }
  /// The page came while the top moved (`reach`).
  private var attachedMidMotion = false

  /// Exactly the probe's height, not rounded to pixels: rounded, it cost a third of focus mode's frames.
  func slidePageTop(to top: CGFloat) {
    // No page yet (made a turn later): nothing to move, and a live top left here would mark the page that comes as
    // attached mid-motion. It starts from the probe (`PageTopLink.top`) if the top still moves then.
    guard liveTop != top, !subviews.isEmpty else { return }
    liveTop = top
    placePage()
    // At the inset: the motion has arrived if it's still there a turn later (SwiftUI lays the probe out rounded, then
    // exact, in one layout, so a rounded pass that meets the inset early is moved off it before then). The page fits
    // then, not at the settle pass 0.4 s on, which left it 40 pt taller (and wider with a docked sidebar) than its card
    // after every motion.
    guard top == pageInsets.top else { return }
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let now = self.liveTop, now == top, now == self.pageInsets.top else { return }
        self.placePage(settled: true)
      }
    }
  }
}

/// `PaneContent`'s link from the page's top-inset probe to its container.
@MainActor final class PageTopLink {
  weak var container: BrowserContainerView?
  /// The probe's height now (the page's top as it moves): where a page attached mid-motion starts.
  var top: CGFloat?
  /// When the probe's height last changed (system uptime).
  var movedAt: TimeInterval = 0
  /// The top moves now: the probe changed within the last 0.1 s (a motion's frames come every 8-17 ms).
  var isMoving: Bool { ProcessInfo.processInfo.systemUptime - movedAt < 0.1 }
}

/// As tall as the page's top inset: SwiftUI animates its frame with the card's, and each new height moves the page
/// (`BrowserContainerView.slidePageTop`); no SwiftUI update per frame.
struct PageTopProbe: NSViewRepresentable {
  let link: PageTopLink

  func makeNSView(context: Context) -> PageTopProbeView { PageTopProbeView() }
  func updateNSView(_ view: PageTopProbeView, context: Context) { view.link = link }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: PageTopProbeView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}

final class PageTopProbeView: NSView {
  var link: PageTopLink?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if let link, link.top != newSize.height { link.movedAt = ProcessInfo.processInfo.systemUptime }
    link?.top = newSize.height
    link?.container?.slidePageTop(to: newSize.height)
  }
}

/// A height that SwiftUI animates, laid out in whole pixels: a band's divider between two pixel rows read darker
///. Rounded up, so the band reaches the page's top, which isn't rounded: rounded to the nearest pixel, in
/// full screen (the card's top moving by fractions there) a pixel row of the frame showed between them.
nonisolated struct PixelHeight: ViewModifier, Animatable {
  var height: CGFloat
  /// nil: as wide as offered.
  let width: CGFloat?
  @Environment(\.displayScale) private var scale

  var animatableData: CGFloat {
    get { height }
    set { height = newValue }
  }

  func body(content: Content) -> some View {
    // A hair under a whole pixel is that pixel: floating-point noise doesn't add one.
    content.frame(width: width, height: max(0, (height * scale - 0.01).rounded(.up) / scale))
  }
}

/// Preferences › Advanced "Preview URL": the hovered link's destination over the page's bottom-left corner, on the
/// right while the pointer is in that corner; the site's icon once loaded (not on a private page: Google's favicon
/// service would get the link's site); ⌘ / ⇧ name where it opens. The Lazy Search glass from macOS 26
/// (2026-10-29).
struct PageLinkPreview: View {
  let link: URL
  let page: URL?
  var isPrivate = false
  @Environment(AppState.self) private var app

  var body: some View {
    GeometryReader { geo in
      let frame = geo.frame(in: .global)
      LinkPreviewBubble(link: link, page: page, modifiers: app.commandSystem?.env.keyboard.currentModifiers ?? [],
                        icon: isPrivate ? nil : FaviconURL.forPage(link).flatMap { app.commandSystem?.imageCache.image(for: $0) },
                        movesRight: LinkPreview.movesRight(pointer: pointer(in: frame), in: frame.size),
                        surface: LiquidGlass.isAvailable ? AnyView(PanelGlass(cornerRadius: 6)) : nil)
        .glassPanelShadow(else: .base)  // before macOS 26 the bubble's own
    }
  }

  /// The pointer in the page's coordinates (the root hosting view fills the window, top-left origin).
  private func pointer(in frame: CGRect) -> CGPoint? {
    guard let window = app.mainWindow, let content = window.contentView else { return nil }
    let location = window.mouseLocationOutsideOfEventStream
    return CGPoint(x: location.x - frame.minX, y: content.bounds.height - location.y - frame.minY)
  }
}


/// The pane's cover while a swipe chain holds it: opaque, in the landed page's own colour, taking the clicks meant for
/// the page under it; it goes with a 0.12 s Core Animation fade when the chain settles (at once for a click or a key,
/// or with Reduce Motion). Never a picture of a page.
struct PresentationCover: NSViewRepresentable {
  let hold: AppState.PresentationHold?
  let fades: Bool
  let fallback: Color

  func makeNSView(context: Context) -> PresentationCoverView { PresentationCoverView() }

  func updateNSView(_ view: PresentationCoverView, context: Context) {
    let color = hold.map { $0.cover?.nsColor ?? NSColor(fallback) }
    view.update(color: color, fade: fades && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
  }
}

final class PresentationCoverView: NSView {
  private var shown = false
  /// Still taking clicks: shown, or fading (a click mid-fade must not reach a page half out of sight).
  private var blocking = false
  private var fadeGeneration = 0

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.opacity = 0
    isHidden = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  /// Takes the clicks over the page only while it covers it.
  override func hitTest(_ point: NSPoint) -> NSView? { blocking ? super.hitTest(point) : nil }

  func update(color: NSColor?, fade: Bool) {
    guard let layer else { return }
    if let color {
      effectiveAppearance.performAsCurrentDrawingAppearance { layer.backgroundColor = color.cgColor }
      guard !shown else { return }
      shown = true
      blocking = true
      fadeGeneration += 1
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.removeAllAnimations()
      isHidden = false
      layer.opacity = 1
      CATransaction.commit()
    } else {
      guard shown else { return }
      shown = false
      fadeGeneration += 1
      let generation = fadeGeneration
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      let from = layer.presentation()?.opacity ?? layer.opacity
      layer.opacity = 0
      if fade {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = 0
        animation.duration = Motion.duration(0.12)
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.setCompletionBlock { [weak self] in
          guard let self, self.fadeGeneration == generation else { return }
          self.blocking = false
          self.isHidden = true
        }
        layer.add(animation, forKey: "reveal")
      } else {
        layer.removeAllAnimations()
        blocking = false
        isHidden = true
      }
      CATransaction.commit()
    }
  }
}
