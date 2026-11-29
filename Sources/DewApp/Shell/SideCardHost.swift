import AppKit
import DewCore
import SwiftUI

/// ⌘→: the right panel's side card slides in from past the window's right edge
/// and back out beside the main card, its left edge on the main card's right edge plus the handle's gutter, instead of
/// appearing at its place over the sliding main card and fading out there. The card (its band, edges, page, the page's
/// overlays, a side view, the kept cheat sheet) lives in a hosting view of its own over the window (`SideCardHostView`),
/// laid out where it rests when open and never moved by SwiftUI for a ⌘→: the slide is a translation of that host's
/// layer, set from the main card's right edge each time SwiftUI moves it (its fill view reports it: `PeekCardEdgesView`,
/// `SideCardMotion.mainCardEdge`), in the same Core Animation transaction, so the two edges keep the handle's gutter
/// between them on every frame, a main-thread stall included (both wait for it). A spring of its own on the render server
/// ran ahead: SwiftUI's starts with the first frame it draws, up to ~60 ms after the change (measured on a test Mac).
/// No SwiftUI layout of the side card per frame (one layer property set), and its page isn't moved or resized (the
/// engine doesn't hear of it). Opening, what it shows is in place before it moves (the side page at the
/// open's width step, `AppState.showSidePageAtOpenStep`, in the same pass as the slide starts).
///
/// Its levitation shadow is in the host too, under it, on Core Animation layers (`SideCardShadowView`: following the
/// card's place is two frames and a path, nothing drawn): hidden while it slides, faded in as it lands, gone as it
/// starts leaving. What's drawn round
/// it in the root (agents' glows and labels, the override dim, the button-editing shield) waits until it has landed
/// (`SideCardMotion.landed`, read only while one shows, so a landing re-renders nothing in the root otherwise) and goes
/// as it starts leaving. The drag-to-split drop target isn't in here: it stays on the root's path (its own rect and
/// fade, no slide).
@MainActor @Observable final class SideCardMotion: MainCardEdgeListener {
  enum Phase: Equatable { case hidden, entering, shown, leaving }
  /// Where the side card is: past the window's edge (hidden, or parked: the kept cheat sheet), sliding in, at rest on
  /// screen, sliding out. Not observed itself: `present` and `landed` are, so each reader re-renders only when its own
  /// one changes (not at every step of a slide).
  @ObservationIgnored fileprivate(set) var phase: Phase = .hidden {
    didSet {
      let present = phase != .hidden, landed = phase == .shown, leaving = phase == .leaving
      if present != self.present { self.present = present }
      if landed != self.landed { self.landed = landed }
      if leaving != self.leaving { self.leaving = leaving }
    }
  }
  /// On screen or sliding: the host shows the card (`SideCardHostContent`).
  private(set) var present = false
  /// At rest on screen: what's drawn round it in the root shows.
  private(set) var landed = false
  /// Sliding out: the card keeps drawing what it showed as the close began (`SidePaneCard.drawn`); opened again
  /// mid-slide, it draws what's there now.
  private(set) var leaving = false
  /// What the card last drew while the panel was open (`SidePaneCard.drawn`): drawn again while it closes, whatever the
  /// panel's state says now (a docked popup's close makes it Extensions for next time; it slides out as the popup, its
  /// page in it). Written as the card is drawn, so it's not observed.
  @ObservationIgnored var drawn: SideCardDrawn?
  /// The host's view: the slide follows the main card's edge through it (`mainCardEdge`); tests read its translation as
  /// Core Animation shows it.
  @ObservationIgnored weak var hostView: SideCardHostView?
  /// Told whenever the host's slide translation or visibility phase changes so `ShellCardShadows` moves or clears the
  /// main card's side cutout in the same Core Animation transaction.
  @ObservationIgnored var onSlideChange: (() -> Void)?

  /// The main card's right edge has moved (window coordinates, its fill's edge: `PeekCardEdgesView`): the side card
  /// follows it while it slides.
  func mainCardEdge(_ maxX: CGFloat) { hostView?.follow(mainEdge: maxX) }

  /// How long the shadow takes to come in as the card lands (0.1–0.15 s), in designed seconds.
  static let shadowFadeIn: Double = 0.12
}

/// What the side card draws: the side page's card, or a side view of a kind (`SidePaneCard.drawn`).
struct SideCardDrawn: Equatable {
  var showsPage: Bool
  var type: SideViewType
}

/// The side card's host in the root (`RootView`): the whole window, transparent to clicks and hover except over the side
/// card while it's on screen.
struct SideCardHost: NSViewRepresentable {
  /// The panel is open with the card on screen (not the drag's drop target).
  let shown: Bool
  /// Where the card rests when open (window coordinates, top-left), nil when it has no place (the panel can't open).
  let place: SideCardPlace?
  /// Its levitation shadow where it rests.
  let shadow: SideCardShadow?
  /// From the main card's fill's right edge to the side card's left edge: the handle's gutter and the card's outline inset.
  let edgeGap: CGFloat
  let windowSize: CGSize
  /// Where the cards end on the right (`ShellGeometry.cardsMaxX`): the window's width, or a docked right sidebar's
  /// edge, past which the card slides out of sight under the sidebar instead of across it.
  var cardsMaxX: CGFloat?
  let app: AppState
  let motion: SideCardMotion
  let keptSide: KeptSidePanel

  func makeNSView(context: Context) -> SideCardHostView {
    let given = Given(place: place, inputs: HostedInputs(environment: context.environment))
    let view = SideCardHostView(motion: motion, given: given, root: root(given))
    view.app = app
    motion.hostView = view
    view.clip(toWidth: slideWidth)
    view.update(shown: shown, transaction: context.transaction, windowWidth: slideWidth, restCard: place?.card, edgeGap: edgeGap,
                initial: true)
    return view
  }

  func updateNSView(_ view: SideCardHostView, context: Context) {
    let wasAway = view.phase == .hidden
    view.clip(toWidth: slideWidth)
    let shifted = view.update(shown: shown, transaction: context.transaction, windowWidth: slideWidth, restCard: place?.card,
                              edgeGap: edgeGap)
    // The hosted card watches the app's state itself: its root is given again, once per update, only for where it rests
    // (`SideCardPlace`, which follows the window's size: a live resize's step gives it again) and the environment values
    // it draws with. Handed over through an observable written in the root's transaction instead, the hosted card was
    // laid out about 3.5 times per place change (~2 ms per divider-drag step on a test Mac).
    // While it's away and nothing of it is drawn, a new place or look waits for its next opening, given in the pass its
    // slide starts in (above). The kept cheat sheet, parked past the edge, is drawn: it takes them as they come.
    let given = Given(place: place, inputs: HostedInputs(environment: context.environment))
    var moved = false
    if given != view.given, view.phase != .hidden || keptSide.kept {
      // A card on screen moves to a new place with the root's animation (a focus-mode toggle's curve moves it too;
      // `SideCardHostContent` applies it); one coming from away is at its place at once. One shifted sideways beside
      // the main card (`SideCardHostView.shift`) is at its new place at once too, laid out now, in this pass: its
      // translation, set in this pass, shows it where it was. Either way it moves on screen: its shadow waits (below).
      let moves = given.place != view.given.place && !wasAway && !context.transaction.disablesAnimations && !shifted
      moved = (moves || shifted) && context.transaction.animation != nil
      view.given = given
      view.hosting.rootView = root(given, animation: moves ? context.transaction.animation : nil)
      if shifted {
        view.hosting.needsLayout = true
        view.hosting.layoutSubtreeIfNeeded()
      }
    }
    // The shadow's layers follow the card's place while it's on screen (two frames and a mask path; not while it leaves
    // or is away, unseen then).
    if view.phase == .entering || view.phase == .shown {
      view.shadowView.show(shadow, dark: given.inputs.colorScheme == .dark)
      // Moving on screen (the panel growing for a page's card, focus mode): the shadow is set where the card will rest, so
      // it waits out the move and fades in as the card lands, as after a slide; shown at once, it lay over the main card
      // still on its way there.
      if moved, view.phase == .shown {
        view.holdShadow(for: (context.transaction.isFocusModeToggle ? Animation.slowSmoothResponse : Animation.fastSnapResponse) * 1.7)
      }
    }
  }

  /// Taken out of the window (the welcome card back after a sign-out): a slide out under way ends here, so its page is
  /// let go.
  static func dismantleNSView(_ view: SideCardHostView, coordinator: ()) {
    view.dismantle()
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: SideCardHostView, context: Context) -> CGSize? { windowSize }

  /// How far right the card can be seen: it slides from (and to) just past there.
  private var slideWidth: CGFloat { min(cardsMaxX ?? windowSize.width, windowSize.width) }

  /// What the hosted root was last given (`updateNSView`): where the card rests and the environment values it draws with.
  struct Given: Equatable {
    var place: SideCardPlace?
    var inputs: HostedInputs
  }

  /// What the root sets in the environment that the card reads (the rest, the display's scale and accessibility settings,
  /// are the window's own).
  struct HostedInputs: Equatable {
    var colorScheme: ColorScheme
    var maxGlassWallpaperWindow: Bool

    init(environment: EnvironmentValues) {
      colorScheme = environment.colorScheme
      maxGlassWallpaperWindow = environment.maxGlassWallpaperWindow
    }
  }

  private func root(_ given: Given, animation: Animation? = nil) -> SideCardHostRoot {
    SideCardHostRoot(app: app, motion: motion, place: given.place, placeAnimation: animation, keptSide: keptSide,
                     colorScheme: given.inputs.colorScheme, maxGlassWallpaperWindow: given.inputs.maxGlassWallpaperWindow)
  }
}

/// Where the side card rests open and what it's laid out with, from the root (`RootView.openGeometry`): the hosted card
/// is given these as plain values and watches no shell layout itself. The root and a hosting view of its own both
/// watching what a toggle changes (the panel's width, the sidebar, focus mode, a Peek) made SwiftUI flush the root's
/// update inside the change, from the second hosting view's invalidation, before the new value was stored: the root
/// missed the toggle (⌘→ or ⌘← pressed over and over left the window as it was, about 4 times in 10).
struct SideCardPlace: Equatable {
  var card: CGRect
  var content: CGRect
  var band: CGFloat
  var cornerRadius: CGFloat
  /// The main card beside it: the side page's typing halo is cut out over it.
  var mainCard: CGRect
  /// A Peek is up: the card is cut back by a gutter (`PaneCard`).
  var peekShown: Bool
}

/// The side card's levitation shadow where it rests (`CardLevitationShadow`), cut out by the main card there too (it
/// never falls on it); behind a Peek, of the cards shrunk under it (as `ShellCardShadows`).
struct SideCardShadow: Equatable {
  var side: CardLevitationShadow.Card
  var main: CardLevitationShadow.Card
  var peek: Bool

  @MainActor init?(_ app: AppState, open: ShellGeometry) {
    guard let card = open.sideCard else { return nil }
    let peek = ModalLayer.peekShown(app)
    let sideCard = peek && PaneToolbarTint.sideShowsPage(app) ? ShellGeometry.peekShrunk(card) : card
    guard let side = SidePaneCard.shadowCard(app, card: sideCard, cornerRadius: open.cornerRadius) else { return nil }
    self.side = side
    main = PaneCard.shadowCard(card: peek ? ShellGeometry.peekShrunk(open.mainCard) : open.mainCard, cornerRadius: open.cornerRadius)
    self.peek = peek
  }
}

/// The side card's levitation shadow on Core Animation (`CardLevitationShadow`'s slice, `CardLevitationShadow.slice`): a
/// layer showing the slice stretched to the card between its corners (`contentsCenter`, as `resizable(capInsets:)` does),
/// under a mask that cuts out the side card's and the main card's shapes where they rest (so it never falls on either).
/// Following the card's place is two layer frames and a path; behind a Peek both move on Peek's spring (`PeekSpring`).
/// Takes no clicks or hover and isn't in the accessibility tree.
final class SideCardShadowView: NSView {
  private let holder = CALayer()
  private let cast = CALayer()
  private let cutouts = CAShapeLayer()
  private var shown: SideCardShadow?
  private var look: (dark: Bool, scale: CGFloat)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layerContentsRedrawPolicy = .never
    cutouts.fillRule = .evenOdd
    holder.mask = cutouts
    holder.addSublayer(cast)
    layer?.addSublayer(holder)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
  override func accessibilityChildren() -> [Any]? { [] }

  override func layout() {
    super.layout()
    place(shown, animated: false)
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    if let look { draw(dark: look.dark, force: true) }
  }

  /// The shadow for the card where it rests (nil: none), in this look.
  func show(_ shadow: SideCardShadow?, dark: Bool) {
    draw(dark: dark, force: false)
    guard shadow != shown else { return }
    let peekChanged = shadow != nil && shown != nil && shadow?.peek != shown?.peek
    shown = shadow
    place(shadow, animated: peekChanged && AnimationPolicy.app.enabled)
  }

  /// The slice for this look (appearance, the screen's scale, the card's radius).
  private func draw(dark: Bool, force: Bool) {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    guard force || look?.dark != dark || look?.scale != scale else { return }
    look = (dark, scale)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    cast.contents = shown.flatMap { slice(for: $0.side, dark: dark, scale: scale) }
    cast.contentsScale = scale
    cutouts.contentsScale = scale
    CATransaction.commit()
  }

  private func slice(for card: CardLevitationShadow.Card, dark: Bool, scale: CGFloat) -> CGImage? {
    CardLevitationShadow.slice(cornerRadius: card.cornerRadius, style: WindowCorners.style, dark: dark, scale: scale)
  }

  private func place(_ shadow: SideCardShadow?, animated: Bool) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    holder.frame = bounds
    cutouts.frame = bounds
    let reach = CardLevitationShadow.reach
    guard let shadow, let look, shadow.side.cornerRadius > 0,
          shadow.side.rect.width >= 2 * CardLevitationShadow.cornerExtent(cornerRadius: shadow.side.cornerRadius),
          shadow.side.rect.height >= 2 * CardLevitationShadow.cornerExtent(cornerRadius: shadow.side.cornerRadius),
          let image = slice(for: shadow.side, dark: look.dark, scale: look.scale) else {
      cast.isHidden = true
      return
    }
    cast.isHidden = false
    cast.contents = image
    // The slice's caps (its corners and reach) stay; the 2 pt between them stretches along each edge.
    let side = CGFloat(image.width) / look.scale
    let cap = reach + CardLevitationShadow.cornerExtent(cornerRadius: shadow.side.cornerRadius)
    cast.contentsCenter = CGRect(x: cap / side, y: cap / side, width: max(0, side - 2 * cap) / side, height: max(0, side - 2 * cap) / side)
    let frame = shadow.side.rect.insetBy(dx: -reach, dy: -reach)
    let path = CGMutablePath()
    path.addRect(bounds.insetBy(dx: -reach, dy: -reach))
    for card in [shadow.side, shadow.main] where card.cornerRadius > 0 {
      path.addPath(RoundedRectangle(cornerRadius: card.coverRadius, style: WindowCorners.style).path(in: card.rect).cgPath)
    }
    if animated {
      let fromFrame = cast.presentation()?.frame ?? cast.frame, fromPath = cutouts.presentation()?.path ?? cutouts.path
      cast.add(PeekSpring.animation("position", from: NSValue(point: CGPoint(x: fromFrame.midX, y: fromFrame.midY)),
                                    to: NSValue(point: CGPoint(x: frame.midX, y: frame.midY))), forKey: "position")
      cast.add(PeekSpring.animation("bounds.size", from: NSValue(size: fromFrame.size), to: NSValue(size: frame.size)), forKey: "size")
      if let fromPath { cutouts.add(PeekSpring.animation("path", from: fromPath, to: path), forKey: "path") }
    }
    cast.frame = frame
    cutouts.path = path
  }
}

/// The host's root view: the side card where the shell lays it out when open, in window coordinates, animated as the
/// root animates the rest of the shell (focus mode, the top bar, Peek's shrink) by the same `ShellAnimations`. Given
/// what the root's environment gives the card, key by key, as the command layer's and the kept cheat sheet's hosts are:
/// handing it the root's whole environment (`\.self`) left the hosted card out of the accessibility tree (VoiceOver
/// found nothing in it).
struct SideCardHostRoot: View {
  let app: AppState
  let motion: SideCardMotion
  let place: SideCardPlace?
  let placeAnimation: Animation?
  let keptSide: KeptSidePanel
  let colorScheme: ColorScheme
  let maxGlassWallpaperWindow: Bool

  var body: some View {
    // Its own size (the window's), from its own bounds.
    GeometryReader { proxy in
      SideCardHostContent(motion: motion, place: place, placeAnimation: placeAnimation, keptSide: keptSide, windowSize: proxy.size)
    }
    .ignoresSafeArea()
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .environment(motion)
      .environment(\.colorScheme, colorScheme)
      .environment(\.maxGlassWallpaperWindow, maxGlassWallpaperWindow)
      .sidebarAnimationPolicy(app)
  }
}

private struct SideCardHostContent: View {
  let motion: SideCardMotion
  let place: SideCardPlace?
  let placeAnimation: Animation?
  let keptSide: KeptSidePanel
  let windowSize: CGSize
  @Environment(AppState.self) private var app

  var body: some View {
    ZStack(alignment: .topLeading) {
      if let place, shows {
        let parked = !motion.present
        // The side page's typing halo is cut out over the main card beside it (`PaneCard.neighbour`).
        SidePaneCard(card: place.card, band: place.band, content: place.content, cornerRadius: place.cornerRadius,
                     isOverlay: false, neighbour: parked || place.card.intersects(place.mainCard) ? nil : place.mainCard,
                     parked: parked, peekShown: place.peekShown)
          .dewToolTipUnderPanel()
          .e2eFrame("rightPanel.sideCard")
          // In and out by the host's slide, never a fade.
          .transition(.identity)
        // Behind a Peek, its blur and dim over the card here, so it slides with it (in the root's modal layer it stayed
        // where the card rests while it slid in and out). As the modal layer's, it comes and goes with the Peek and
        // shrinks onto the card as it opens (`PeekBlurView`). Only from what the window hands the card (`place`).
        if !parked, place.peekShown {
          let blurred = ShellGeometry.peekShrunk(place.card)
          PeekBlurView(cornerRadius: place.cornerRadius, size: blurred.size)
            .frame(width: blurred.width, height: blurred.height)
            .position(x: blurred.midX, y: blurred.midY)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
      }
    }
    .frame(width: windowSize.width, height: windowSize.height, alignment: .topLeading)
    .ignoresSafeArea()
    // A new place moves the card with the root's animation for it (a root given again takes no transaction of its own).
    .transaction(value: place) { t in
      if let placeAnimation, !t.disablesAnimations { t.animation = placeAnimation }
    }
  }

  /// On screen or sliding (a close keeps where it was open), or the kept cheat sheet, hidden (`SidePaneCard.parked`);
  /// nothing for another side view once it has slid out.
  private var shows: Bool { motion.present || keptSide.kept && SidePaneCard.keepsClosed(app) }
}

/// The side card's host view: a layer the render server slides (`sublayerTransform`'s x translation, on `clipView`)
/// while the card's own frames stay where it rests. `clipView` cuts it off at a docked right sidebar's edge, so it slides
/// out under the sidebar, not across it.
final class SideCardHostView: NSView {
  let hosting: NSHostingView<SideCardHostRoot>
  /// Holds the card and its shadow, as wide as the card can be seen (`clip(toWidth:)`); the slide translates its
  /// sublayers.
  private let clipView = NSView()
  private var clipWidth: CGFloat = .infinity
  /// Shown, moving to a new place beside the main card as it moves (`shift`): the translation follows its edge.
  private var shifting = false
  /// How far the clip reaches past `clipWidth` meanwhile: the translation, so the cut moves with the card.
  private var clipShift: CGFloat = 0
  /// What its root was last given (`SideCardHost.Given`): what `updateNSView` compares with.
  var given: SideCardHost.Given
  /// The card's levitation shadow, under it: shown only while it rests (faded in as it lands).
  let shadowView = SideCardShadowView()
  /// Told when the card starts sliding out and once it has gone (`AppState.sideCardSliding`).
  weak var app: AppState?
  private let motion: SideCardMotion
  /// The last slide started: a later one, or showing at once, makes its end a no-op.
  private var generation = 0
  private static let keyPath = "sublayerTransform.translation.x"

  init(motion: SideCardMotion, given: SideCardHost.Given, root: SideCardHostRoot) {
    self.motion = motion
    self.given = given
    hosting = NSHostingView(rootView: root)
    super.init(frame: .zero)
    wantsLayer = true
    clipView.wantsLayer = true
    clipView.layer?.masksToBounds = true
    hosting.sizingOptions = []
    hosting.safeAreaRegions = []
    shadowView.alphaValue = 0
    addSubview(clipView)
    clipView.addSubview(shadowView)
    clipView.addSubview(hosting)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func layout() {
    super.layout()
    placeClip()
    // The whole window's size, whatever the clip: the card is laid out in window coordinates.
    hosting.frame = CGRect(origin: .zero, size: bounds.size)
    shadowView.frame = CGRect(origin: .zero, size: bounds.size)
  }

  /// Cuts the card off at `width` (a docked right sidebar's edge; the window's width: not at all).
  func clip(toWidth width: CGFloat) {
    guard width != clipWidth else { return }
    clipWidth = width
    needsLayout = true
  }

  private func placeClip() {
    let width = max(0, min(clipWidth + clipShift, bounds.width))
    guard clipView.frame != CGRect(x: 0, y: 0, width: width, height: bounds.height) else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    clipView.frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
    CATransaction.commit()
  }

  /// Out of the window: a slide under way ends where it was going (its timeout can't, holding this view weakly).
  func dismantle() {
    generation &+= 1
    shifting = false
    if motion.phase == .leaving || motion.phase == .entering {
      let shown = motion.phase == .entering
      slideTranslation = shown ? 0 : away
      motion.phase = shown ? .shown : .hidden
      motion.onSlideChange?()
    }
    if let app, app.sideCardSlidingOut { app.sideCardSliding(out: false) }
  }

  /// Where the card is (tests).
  var phase: SideCardMotion.Phase { motion.phase }

  /// Current horizontal slide translation written to `layer` (0 at rest; `away` hidden). Read by `ShellCardShadows`
  /// during the same Core Animation commit, before `layer.presentation()` updates.
  private(set) var slideTranslation: CGFloat = 0

  /// The card's translation now, as Core Animation shows it (0 at rest; the distance past the window's edge hidden).
  var shownTranslation: CGFloat {
    let layer = clipView.layer?.presentation() ?? clipView.layer
    return (layer?.value(forKeyPath: Self.keyPath) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
  }

  /// Where the card rests (host coordinates: the window's, top-left).
  private var restCard: CGRect?

  /// Clicks and hover reach the card only while it's on screen (not sliding out or past the edge), and only on it.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard motion.phase == .shown || motion.phase == .entering, let restCard,
          restCard.contains(convert(point, from: superview)) else { return nil }
    return super.hitTest(point)
  }

  private var edgeGap: CGFloat = 0
  private var windowWidth: CGFloat = 0
  /// How far the card goes: from where it rests to just past the window's right edge.
  private var away: CGFloat { max(0, windowWidth - (restCard?.minX ?? windowWidth)) }

  /// Shows the card (sliding in from past the window's right edge, following the main card's edge as SwiftUI moves it)
  /// or hides it (sliding out the same way) when SwiftUI animates this change; else at once. Shown, a new place beside
  /// the main card shifts it the same way (`shift`): true then, and the caller lays the card out at its new place now.
  @discardableResult
  func update(shown: Bool, transaction: Transaction, windowWidth: CGFloat, restCard: CGRect?, edgeGap: CGFloat,
              initial: Bool = false) -> Bool {
    let wasResting = self.restCard
    self.restCard = restCard
    self.edgeGap = edgeGap
    self.windowWidth = windowWidth
    guard let layer = clipView.layer else { return false }
    let showing = motion.phase == .entering || motion.phase == .shown
    guard initial || shown != showing else {
      // Past the edge (hidden, a window or panel resized): keep it just past it.
      if motion.phase == .hidden { setTranslation(layer, away) }
      return motion.phase == .shown && shift(from: wasResting, transaction: transaction)
    }
    generation &+= 1
    endShift(at: nil)
    if !initial, transaction.animation != nil, AnimationPolicy.app.enabled, restCard != nil {
      // From past the edge (where a hidden card is kept) or from where a slide out has got to: on from there.
      motion.phase = shown ? .entering : .leaving
      app?.sideCardSliding(out: !shown)
      showShadow(false)
      motion.onSlideChange?()
      // Should the main card's edge not move (nothing to follow), the slide ends where it was going.
      let generation = self.generation
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: .seconds(Motion.duration(Self.followTimeout)))
        guard let self, self.generation == generation, self.motion.phase == (shown ? .entering : .leaving) else { return }
        self.finish(shown: shown)
      }
    } else {
      finish(shown: shown)
    }
    return false
  }

  /// A docked sidebar on the right shown or hidden with the card on screen moves the main card's right edge, and the
  /// card's place with it (sideways, same size). Moved by SwiftUI in this host, on the root's animation, the card ran
  /// on a clock of its own: it set off a frame or more after the main card (which moves in the root), overlapping it
  /// or leaving a hole beside it, over and over with the shortcut held. So, as for a slide: it's laid out at its new
  /// place at once and its translation, in this pass, puts it back where it was; then it follows the main card's edge
  /// in the same transaction (`follow`), to 0. Another kind of new place (a resize, focus mode) ends a shift at once.
  /// True when this new place is taken by a shift.
  private func shift(from was: CGRect?, transaction: Transaction) -> Bool {
    guard let was, let rest = restCard, let layer = clipView.layer, rest != was else { return false }
    guard rest.size == was.size, rest.minY == was.minY, transaction.animation != nil, !transaction.disablesAnimations,
          AnimationPolicy.app.enabled else {
      endShift(at: 0)
      return false
    }
    // Where it shows now (the translation set last: a shift under way, the shortcut held), from its new place.
    let now = (layer.value(forKeyPath: Self.keyPath) as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
    shifting = true
    move(was.minX + now - rest.minX)
    generation &+= 1
    // Should the main card's edge not move (nothing to follow), the card lands where it's going.
    let generation = self.generation
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(Motion.duration(Self.followTimeout)))
      guard let self, self.generation == generation, self.shifting else { return }
      self.endShift(at: 0)
    }
    return true
  }

  /// The shift's translation `x` now, the clip moving with the card.
  private func move(_ x: CGFloat) {
    guard let layer = clipView.layer else { return }
    setTranslation(layer, x)
    clipShift = x
    placeClip()
    // The main card's shadow cut-out moves with it (`ShellCardShadows`).
    motion.onSlideChange?()
  }

  /// No more shifting: the card at `x` (0: where it rests; nil: as the caller sets it).
  private func endShift(at x: CGFloat?) {
    guard shifting else { return }
    shifting = false
    clipShift = 0
    if let x, let layer = clipView.layer {
      setTranslation(layer, x)
      motion.onSlideChange?()
    }
    placeClip()
  }

  /// The main card's right edge moved: while sliding, the card's left edge goes to it plus the gutter; shifting, the
  /// same, to its new place (it keeps following to the end, a spring's overshoot included).
  func follow(mainEdge: CGFloat) {
    if shifting, motion.phase == .shown, let restCard {
      return move(mainEdge + edgeGap - restCard.minX)
    }
    let phase = motion.phase
    guard phase == .entering || phase == .leaving, let restCard, let layer = clipView.layer else { return }
    let x = min(max(mainEdge + edgeGap - restCard.minX, 0), away)
    if phase == .entering, x < 0.5 { return finish(shown: true) }
    if phase == .leaving, x > away - 0.5 { return finish(shown: false) }
    setTranslation(layer, x)
    motion.onSlideChange?()
  }

  private func finish(shown: Bool) {
    guard let layer = clipView.layer else { return }
    endShift(at: nil)
    let landing = shown && motion.phase == .entering
    setTranslation(layer, shown ? 0 : away)
    motion.phase = shown ? .shown : .hidden
    motion.onSlideChange?()
    showShadow(shown, fading: landing)
    // Gone past the edge: its page is let go now (not from a layout pass: `follow` runs in the main card's).
    if !shown, app?.sideCardSlidingOut == true {
      Task { @MainActor [weak app] in app?.sideCardSliding(out: false) }
    } else {
      app?.sideCardSliding(out: false)
    }
  }

  /// The shadow shows while the card rests, fading in as it lands (`SideCardMotion.shadowFadeIn`): a layer opacity on
  /// the render server, nothing drawn again.
  private func showShadow(_ shown: Bool, fading: Bool = false) {
    guard let layer = shadowView.layer else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.removeAnimation(forKey: "fade")
    shadowView.alphaValue = shown ? 1 : 0
    if shown, fading {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = 0
      fade.toValue = 1
      fade.duration = Motion.duration(SideCardMotion.shadowFadeIn)
      fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
      layer.add(fade, forKey: "fade")
    }
    CATransaction.commit()
  }

  /// Hidden for `seconds` (designed: a move's spring), then faded in as after a slide. The layer's own opacity stays 1.
  func holdShadow(for seconds: Double) {
    guard let layer = shadowView.layer, shadowView.alphaValue > 0 else { return }
    let hold = Motion.duration(seconds), fade = Motion.duration(SideCardMotion.shadowFadeIn)
    let wait = CAKeyframeAnimation(keyPath: "opacity")
    wait.values = [0, 0, 1]
    wait.keyTimes = [0, NSNumber(value: hold / (hold + fade)), 1]
    // motion: both parts are scaled above (`Motion.duration`)
    wait.duration = hold + fade
    layer.add(wait, forKey: "fade")
  }

  /// Longest a slide waits for the main card's edge, in designed seconds (the shell's spring is over by 0.2 s).
  static let followTimeout: Double = 0.6

  private func setTranslation(_ layer: CALayer, _ x: CGFloat) {
    slideTranslation = x
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    layer.setValue(x, forKeyPath: Self.keyPath)
    CATransaction.commit()
  }
}

/// What's drawn over the side card's place in the root (the button-editing shield): only once it has landed. Its own
/// view, so the landing re-renders only this, and only while it's there.
struct SideLanded<Content: View>: View {
  let motion: SideCardMotion
  @ViewBuilder let content: () -> Content

  var body: some View {
    if motion.landed { content() }
  }
}
