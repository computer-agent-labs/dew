import AppKit
import DewCore
import QuartzCore

/// Two pages traded by hand: the page grabbed by its address shrinks a little and stays under the pointer, the other one
/// slides across as the grabbed one passes the divider, and an empty place shows where it would land. Let go, it settles
/// there; let go before the divider, or on Esc, it goes back.
///
/// What moves are live copies of the two cards (`CAPortalLayer`: the window server draws the card's own layers a second
/// time, the page's video and all, and leaves the originals out). The cards themselves and the split stay where they are
/// until the drop. A page given a new size holds the app's next frames until it has drawn, so the pages take theirs only
/// when no hand would feel it (`onFit`): at the let-go, with the settling already under way in the window server, or
/// before it, once the other card has arrived and the pointer rests. The root then gives the pages their new cards, at the
/// size they have.
///
/// A copy only shows what is drawn before it: this view lies over the cards and the top bar, and the copies' shadows go
/// right under it, not in it.
@MainActor
final class PageSlide: NSView {
  enum Place { case main, side
    var other: Place { self == .main ? .side : .main }
  }

  /// A page's card as the root laid it out: the card, its view, its row in the top bar and the row's place, in the
  /// shell's coordinates, and the page's own background.
  struct Card {
    var rect: CGRect
    var view: NSView
    var row: NSView
    var rowRect: CGRect
    var ground: CGColor?
  }

  /// How a slide is drawn: `staying`, what of the top bar stays put, the cards' corners, and what fills the place the held
  /// page would land in.
  struct Look {
    var staying: [NSView]
    var cornerRadius: CGFloat
    var empty: NSColor
  }

  /// The springs, as designed (`AnimationPolicy.app` plays them at the app's speed).
  private enum Spring {
    static let cards = Animation.spring(response: 0.45, dampingFraction: 0.84)
    static let lift = Animation.spring(response: 0.3, dampingFraction: 0.86)
    static let place = Animation.spring(response: 0.37, dampingFraction: 0.9)
    static let fade = Animation.easeOut(duration: 0.24)
    /// `cards` within half a point of its end, across the widest window: what's left of it doesn't show.
    static let cardsShown = Animation.linear(duration: 0.64)
  }
  /// How long the pointer rests before the page under the other card is given its size.
  private static let restingHand: CFTimeInterval = 0.12
  /// A hand at rest still shakes: this little counts as resting, points.
  private static let handShake: CGFloat = 3

  /// How big the held card is, and how far past the divider its middle goes before the cards trade (no flicker with the
  /// pointer resting on the line).
  static let heldScale: CGFloat = 0.92
  static let slack: CGFloat = 8

  /// A card's live copy: its shadow, the page's own color where the card is wider than the page yet, the card and its row.
  @MainActor private final class Copy {
    let group = StillLayer()
    let shadow = CardShadow()
    let ground = StillLayer()
    let shadowCopy: CALayer, card: CALayer, row: CALayer
    /// The place whose size it has.
    var laid: Place?

    init?(_ source: Card, cornerRadius: CGFloat) {
      guard let cardLayer = source.view.layer, let rowLayer = source.row.layer, let shadowLayer = shadow.layer,
            let card = Self.portal(cardLayer), let row = Self.portal(rowLayer), let shadowCopy = Self.portal(shadowLayer) else { return nil }
      (self.card, self.row, self.shadowCopy) = (card, row, shadowCopy)
      group.bounds = CGRect(origin: .zero, size: source.rect.size)
      ground.backgroundColor = source.ground
      ground.cornerRadius = cornerRadius
      ground.cornerCurve = .continuous
      for layer in [shadowCopy, ground, card, row] { group.addSublayer(layer) }
    }

    /// A live copy of `source`, which stops showing where it is.
    static func portal(_ source: CALayer) -> CALayer? {
      guard let made = (NSClassFromString("CAPortalLayer") as? CALayer.Type)?.init() else { return nil }
      made.setValue(source, forKey: "sourceLayer")
      made.setValue(true, forKey: "hidesSourceLayer")
      made.actions = ["position": NSNull(), "bounds": NSNull(), "opacity": NSNull()]
      return made
    }
  }

  private(set) var active = false
  /// Settling after the let-go: the pointer has it no more.
  private(set) var settling = false
  /// Where the held page is from, and where a let-go now puts it.
  private(set) var from = Place.main
  private(set) var over = Place.main
  /// Lays the card at the first place out at the size of the second: the card and its row, not the page in it.
  var onResize: ((_ card: Place, _ size: Place, _ motion: Animation?) -> Void)?
  /// Gives the page in that card the size its card has now.
  var onFit: ((_ card: Place) -> Void)?
  /// All at rest: the pages trade places for real (`traded`), or nothing does. The copies go when it returns.
  var onRest: ((_ traded: Bool) -> Void)?
  /// After that, the copies gone: nothing slides any more (`active`).
  var onEnd: (() -> Void)?

  private var cards: [Place: Card] = [:]
  private var copies: [Place: Copy] = [:]
  /// Copies of the top bar's buttons that are the window's, not a page's: they stay where they are, over the cards.
  private var stays: [CALayer] = []
  private let slot = StillLayer()
  private var cornerRadius: CGFloat = 0
  private var grab = CGPoint.zero
  private var generation = 0
  private var watch: Timer?
  /// The card whose page still has the size from before its slide, when the pointer last moved more than a hand's
  /// shake, and where to. The slide itself goes on while the page is laid out: only the held card would wait.
  private var unfit: Place?
  private var movedAt: CFTimeInterval = 0
  private var rested = CGPoint.zero
  /// The button was down as the slide began (a posted event's isn't): seen up for `lostLooks` looks in a row, the let-go
  /// went elsewhere. Not at the first: the button reads up before its let-go is handled, and later still in a busy app.
  private var watchesButton = false
  private var looksUp = 0
  private static let lostLooks = 6

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    isHidden = true
    setAccessibilityElement(false)
    slot.borderWidth = 1.5
    slot.cornerCurve = .continuous
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// While the copies settle the cards under them aren't where they look: a press ends it at once and goes on to what is
  /// really there.
  override func hitTest(_ point: NSPoint) -> NSView? { active ? self : nil }
  // Pointer action: none — ends the settling, and the press goes on to what's under it
  override func mouseDown(with event: NSEvent) {
    guard settling else { return }
    rest()
    NSApp.postEvent(event, atStart: true)
  }

  private func policy(_ animation: Animation) -> Animation? { Motion.reduceMotion ? nil : AnimationPolicy.app(animation) }

  /// The page at `place` was let go on the other card, which has stepped back for it (`CardStepBack`): the two slide across.
  /// False as `begin`.
  func trade(_ place: Place, main: Card, side: Card, look: Look) -> Bool {
    let card = (place == .main ? main : side).rect, other = (place == .main ? side : main).rect
    let middle = CGPoint(x: card.midX, y: card.midY)
    guard begin(place, main: main, side: side, look: look, press: middle, pointer: middle, held: false), let copy = copies[place.other] else { return false }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    if !Motion.reduceMotion {
      copy.group.anchorPoint = CGPoint(x: 0.5, y: 0.5)
      copy.group.position = CGPoint(x: other.midX, y: other.midY)
      LayerMotion.replace(copy.group, "transform.scale", to: CardStepBack.scale, animation: nil)
      LayerMotion.replace(copy.group, "transform.scale", to: CGFloat(1), animation: policy(Spring.cards))
      LayerMotion.set(copy.group, "opacity", to: CardStepBack.opacity, animation: nil)
      LayerMotion.set(copy.group, "opacity", to: 1, animation: policy(Spring.fade))
    }
    goOver(place.other)
    settle()
    return true
  }

  /// Picks the page at `place` up, pressed at `press` with the pointer now at `pointer`. False when the copies can't be
  /// made (nothing has changed then). Not `held`: no hand has it (`trade`).
  func begin(_ place: Place, main: Card, side: Card, look: Look, press: CGPoint, pointer: CGPoint, held byHand: Bool = true) -> Bool {
    guard !active, let window, let superview else { return false }
    let cards: [Place: Card] = [.main: main, .side: side]
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    guard let mainCopy = Copy(main, cornerRadius: look.cornerRadius), let sideCopy = Copy(side, cornerRadius: look.cornerRadius) else { return false }
    self.cards = cards
    cornerRadius = look.cornerRadius
    copies = [.main: mainCopy, .side: sideCopy]
    (from, over, active, settling) = (place, place, true, false)
    generation &+= 1
    isHidden = false
    let held = cards[place]!, heldCopy = copies[place]!, other = place.other
    layer?.addSublayer(slot)
    for at in [other, place] {
      let copy = copies[at]!, card = cards[at]!
      copy.shadow.frame = frame
      superview.addSubview(copy.shadow, positioned: .below, relativeTo: self)
      layer?.addSublayer(copy.group)
      copy.group.anchorPoint = .zero
      copy.group.position = card.rect.origin
      lay(at, sized: at, motion: nil)
    }
    stays = look.staying.compactMap { view in
      guard let source = view.layer, let copy = Copy.portal(source) else { return nil }
      copy.frame = convert(view.bounds, from: view)
      layer?.addSublayer(copy)
      return copy
    }
    // The grabbed point is what the held card shrinks around, and what the pointer keeps.
    grab = CGPoint(x: press.x - held.rect.minX, y: press.y - held.rect.minY)
    heldCopy.group.anchorPoint = CGPoint(x: grab.x / held.rect.width, y: grab.y / held.rect.height)
    heldCopy.group.position = press
    slot.backgroundColor = look.empty.cgColor(in: effectiveAppearance)
    slot.borderColor = NSColor.line.cgColor(in: effectiveAppearance)
    slot.cornerRadius = cornerRadius
    slot.frame = held.rect
    slot.opacity = 0
    guard byHand else { return true }
    let lift = AnimationPolicy.app(Spring.lift)
    LayerMotion.set(heldCopy.group, frame: CGRect(origin: CGPoint(x: pointer.x - grab.x, y: pointer.y - grab.y), size: held.rect.size),
                    animation: lift)
    if !Motion.reduceMotion { LayerMotion.replace(heldCopy.group, "transform.scale", to: Self.heldScale, animation: lift) }
    LayerMotion.set(slot, "opacity", to: 1, animation: AnimationPolicy.app(Spring.fade))
    (watchesButton, looksUp) = (NSEvent.pressedMouseButtons & 1 == 1, 0)
    // Esc can't come as an event while the button is held (AppKit takes only the mouse's then), so it's looked at.
    let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    RunLoop.main.add(timer, forMode: .common)
    watch = timer
    (window as? MainWindow)?.setCursorRectsHold(.drag, true)
    NSCursor.closedHand.push()
    return true
  }

  private func look() {
    guard active, !settling else { return }
    looksUp = watchesButton && NSEvent.pressedMouseButtons & 1 == 0 ? looksUp + 1 : 0
    if looksUp >= Self.lostLooks || CGEventSource.keyState(.combinedSessionState, key: 53) { return cancel() }
    let now = CACurrentMediaTime()
    if let card = unfit, now - movedAt > Self.restingHand {
      unfit = nil
      onFit?(card)
    }
  }

  /// The held card goes with the pointer; its middle past the divider, the cards trade places.
  func move(to pointer: CGPoint) {
    if hypot(pointer.x - rested.x, pointer.y - rested.y) > Self.handShake { (rested, movedAt) = (pointer, CACurrentMediaTime()) }
    guard active, !settling, let held = cards[from], let copy = copies[from], let main = cards[.main], let side = cards[.side] else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    // Straight there: its lift, if it still runs, goes on around it.
    copy.group.position = pointer
    CATransaction.commit()
    let scale = Motion.reduceMotion ? 1 : Self.heldScale
    let middle = pointer.x + (held.rect.width / 2 - grab.x) * scale
    let divider = (main.rect.maxX + side.rect.minX) / 2
    if middle > divider + Self.slack { goOver(.side) } else if middle < divider - Self.slack { goOver(.main) }
  }

  private func goOver(_ place: Place) {
    guard over != place else { return }
    over = place
    let other = from.other
    slide(other, to: place == from ? other : from)
    unfit = other
    LayerMotion.set(slot, frame: cards[place]!.rect, animation: policy(Spring.place))
  }

  /// The card at `card` slides to `place`, taking that place's size on the way.
  private func slide(_ card: Place, to place: Place) {
    guard let copy = copies[card], let home = cards[card], let there = cards[place] else { return }
    let motion = policy(Spring.cards)
    LayerMotion.set(copy.group, frame: CGRect(origin: there.rect.origin, size: home.rect.size), animation: motion)
    lay(card, sized: place, motion: motion)
    // Reduce Motion: it's there at once, faded in (design rule M7).
    if Motion.reduceMotion, card != from || settling {
      LayerMotion.set(copy.group, "opacity", to: 0, animation: nil)
      LayerMotion.set(copy.group, "opacity", to: 1, animation: AnimationPolicy.app(Motion.reducedFade))
    }
  }

  /// The insides of the copy of `card`, for the size of `place`: the card's shadow, its ground, the card and its row.
  private func lay(_ card: Place, sized place: Place, motion: Animation?) {
    guard let copy = copies[card], let home = cards[card], let there = cards[place] else { return }
    if copy.laid != nil, copy.laid != place { onResize?(card, place, motion) }
    copy.laid = place
    let size = there.rect.size, inset = home.view.frame.minX - home.rect.minX
    let shadow = CGRect(origin: home.rect.origin, size: size)
    copy.shadow.show([RootView.shadowCard(card: shadow, cornerRadius: cornerRadius)], animation: motion)
    LayerMotion.set(copy.shadowCopy, frame: bounds.offsetBy(dx: -home.rect.minX, dy: -home.rect.minY), animation: nil)
    let inside = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
    LayerMotion.set(copy.ground, frame: inside, animation: motion)
    LayerMotion.set(copy.card, frame: inside, animation: motion)
    LayerMotion.set(copy.row, frame: there.rowRect.offsetBy(dx: -there.rect.minX, dy: -there.rect.minY), animation: motion)
  }

  /// Let go: the held page settles in the place it's over.
  func drop() { settle() }

  /// Esc, or let go outside the window: everything goes back.
  func cancel() {
    guard active, !settling else { return }
    goOver(from)
    settle()
  }

  private func settle() {
    guard active, !settling, let copy = copies[from] else { return }
    settling = true
    letGo()
    slide(from, to: over)
    if !Motion.reduceMotion { LayerMotion.replace(copy.group, "transform.scale", to: CGFloat(1), animation: policy(Spring.cards)) }
    LayerMotion.set(slot, "opacity", to: 0, animation: AnimationPolicy.app(Spring.fade))
    let now = generation
    unfit = nil
    // After the commit that starts the settling, which goes on in the window server while the pages draw.
    DispatchQueue.main.async { [weak self] in
      guard let self, self.generation == now, self.active else { return }
      for card in self.cards.keys { self.onFit?(card) }
    }
    LayerMotion.after(Motion.reduceMotion ? AnimationPolicy.app(Motion.reducedFade) : policy(Spring.cardsShown), on: copy.group) { [weak self] in
      guard let self, self.generation == now else { return }
      self.rest()
    }
  }

  private func letGo() {
    guard let watch else { return }
    watch.invalidate()
    self.watch = nil
    NSCursor.pop()
    (window as? MainWindow)?.setCursorRectsHold(.drag, false)
  }

  /// At rest (or cut short): the root shows the pages in their cards, and the copies go in the same commit.
  func rest() {
    guard active else { return }
    if !settling { letGo() }
    generation &+= 1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    onRest?(over != from)
    for copy in copies.values {
      copy.group.removeFromSuperlayer()
      copy.shadow.removeFromSuperview()
    }
    for copy in stays { copy.removeFromSuperlayer() }
    stays = []
    slot.removeAllAnimations()
    slot.removeFromSuperlayer()
    copies = [:]
    cards = [:]
    (active, settling, unfit) = (false, false, nil)
    isHidden = true
    CATransaction.commit()
    onEnd?()
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil, active {
      over = from
      rest()
    }
  }
}
