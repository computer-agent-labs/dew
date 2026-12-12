import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import DewCore

/// Touch ID inside Dew's own view, with no macOS sheet: the lock of Settings › Passwords & AutoFill's lists shows the
/// sensor's glyph (`view`) and waits for a touch (`evaluate`). macOS asks through the glyph because the evaluation runs on
/// the context the glyph's `LAAuthenticationView` holds (LocalAuthenticationEmbeddedUI). Each wait is one session: a
/// context can't be evaluated again after a touch, so the lock asks for a new one (`PasswordsAuthenticating
/// .embeddedTouchID(controlSize:)`) each time it arms.
@MainActor
protocol EmbeddedTouchID: AnyObject, Sendable {
  /// What the lock shows while it waits: the system's glyph, live (it shakes on a finger it doesn't know).
  var view: NSView { get }
  /// Waits for a touch until it's recognised, fails or is stopped.
  func evaluate(reason: String) async -> EmbeddedTouchIDResult
  /// Ends the wait (the lock was hidden or left its window): `evaluate` returns `.stopped`.
  func stop()
}

/// The system's: `LAPolicy.deviceOwnerAuthenticationWithBiometrics` on the context of an `LAAuthenticationView`.
@MainActor
final class SystemEmbeddedTouchID: EmbeddedTouchID {
  /// Only where Touch ID can answer now: a sensor (not a closed lid with no Touch ID keyboard), a finger enrolled, and not
  /// locked out. Elsewhere the lock asks with the system's sheet (`.deviceOwnerAuthentication`). `controlSize`: the
  /// glyph's (`.regular` 64 pt, `.small` 32 pt).
  static func make(controlSize: NSControl.ControlSize) -> SystemEmbeddedTouchID? {
    let context = LAContext()
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
    return SystemEmbeddedTouchID(context: context, controlSize: controlSize)
  }

  static var isAvailable: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

  private let context: LAContext
  let view: NSView

  private init(context: LAContext, controlSize: NSControl.ControlSize) {
    self.context = context
    view = TouchIDGlyph(content: LAAuthenticationView(context: context, controlSize: controlSize),
                        size: TouchIDGlyph.size(for: controlSize))
  }

  func evaluate(reason: String) async -> EmbeddedTouchIDResult {
    let result: (Bool, LAError.Code?) = await withCheckedContinuation { continuation in
      context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) { ok, error in
        continuation.resume(returning: (ok, (error as? LAError)?.code))
      }
    }
    if result.0 { return .unlocked }
    return EmbeddedTouchIDResult.outcome(of: result.1)
  }

  func stop() { context.invalidate() }
}

/// The Touch ID glyph, as macOS draws it in an `LAAuthenticationView` (its own colour; Dew doesn't tint it): 64 pt on
/// the lock, 32 pt in the sign-in cards' Touch ID strip. `content` is the system's live glyph, or between waits and in
/// E2E the `touchid` symbol drawn as the system's glyph looks.
@MainActor
final class TouchIDGlyph: NSView {
  let size: CGFloat
  private let content: NSView

  static func size(for controlSize: NSControl.ControlSize) -> CGFloat { controlSize == .small ? 32 : 64 }

  init(content: NSView, size: CGFloat) {
    self.content = content
    self.size = size
    super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
    wantsLayer = true
    // Design exception R4: the system's Touch ID glyph is round, and so is its clip, on the lock and in the sign-in
    // cards (design rule X17).
    layer?.cornerRadius = size / 2
    layer?.masksToBounds = true
    addSubview(content)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel("Touch ID")
  }

  /// The glyph when no system view is waiting: the `touchid` symbol in the system glyph's colour and size.
  static func resting(size: CGFloat) -> TouchIDGlyph {
    let resting = NSImageView()
    resting.image = NSImage(systemSymbolName: "touchid", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: size * 0.8, weight: .regular).applying(.init(paletteColors: [.systemRed])))
    resting.imageScaling = .scaleProportionallyUpOrDown
    return TouchIDGlyph(content: resting, size: size)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    // The system's view keeps its own size (its constraints undo another frame): centred, the slot's round clip keeps
    // its middle. The stand-in fills the slot.
    let natural = content is LAAuthenticationView ? content.fittingSize : .zero
    let fit = natural.width > 0 && natural.height > 0 ? natural : bounds.size
    content.frame = CGRect(x: (bounds.width - fit.width) / 2, y: (bounds.height - fit.height) / 2, width: fit.width,
                           height: fit.height)
  }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One Touch ID wait in a Dew view, the glyph's whole life there: Settings' lock and the sign-in cards share it. It
/// waits only while its view shows in a visible window and, where macOS answers only the app in front, Dew is active
/// and that window isn't covered; it ends when the view hides, leaves its window or Dew goes to the background, and
/// starts again when they come back. A stop macOS answers after Dew is back in front starts one new wait, never a loop.
/// Each wait is a new session (`PasswordsAuthenticating.embeddedTouchID(controlSize:)`): a context can't be evaluated
/// twice.
@MainActor
final class TouchIDWait {
  /// What an arm found (`onArmed`): Touch ID can't answer on this Mac now, the glyph rests until a wait can run, or
  /// a wait started.
  enum Armed { case unavailable, resting, waiting }

  /// The view the glyph shows in.
  private weak var host: NSView?
  /// Who answers Touch ID; nil: the password way only.
  var authenticator: () -> (any PasswordsAuthenticating)? = { nil }
  /// The words Touch ID is asked with (macOS keeps them; the glyph shows none).
  var reason: () -> String = { "" }
  /// A finger the Mac knows.
  var onRecognised: (() -> Void)?
  /// Touch ID gave up while it showed (too many unknown fingers, locked out, the sensor went away).
  var onGaveUp: (() -> Void)?
  /// The glyph or `usesTouchID` changed: lay out again.
  var onChange: (() -> Void)?
  /// Every arm while the view shows, with what it found.
  var onArmed: ((Armed) -> Void)?
  /// No wait while the system's sheet shows (Use password): the owner sets it around the sheet.
  var paused = false {
    didSet {
      guard paused != oldValue else { return }
      if paused { stop() } else { arm() }
    }
  }

  /// Touch ID is offered (the glyph and Use password); false: the password way alone.
  private(set) var usesTouchID = false
  /// Touch ID gave up while the view showed: the password until it shows anew.
  private(set) var passwordOnly = false
  private var session: (any EmbeddedTouchID)?
  private let restingGlyph: TouchIDGlyph
  private var restartsLeft = 1
  private let observers = Observers()
  /// The glyph's size: `.regular` (64 pt) on the lock, `.small` (32 pt) in a card's strip.
  let controlSize: NSControl.ControlSize

  init(host: NSView, controlSize: NSControl.ControlSize = .regular) {
    self.host = host
    self.controlSize = controlSize
    restingGlyph = TouchIDGlyph.resting(size: TouchIDGlyph.size(for: controlSize))
  }

  /// The glyph to show: live while a wait is going, at rest between waits; nil when Touch ID isn't offered.
  var glyph: TouchIDGlyph? { usesTouchID ? ((session?.view as? TouchIDGlyph) ?? restingGlyph) : nil }
  var isWaiting: Bool { session != nil }

  // MARK: The host's life (call from the view's overrides)

  func hostWillMove(toWindow newWindow: NSWindow?) {
    observers.clear()
    if newWindow == nil { stop(); passwordOnly = false }
  }

  func hostDidMoveToWindow() {
    guard let window = host?.window else { return }
    // Back in front (Touch ID stops while Dew is in the background), or its window shown again: wait again. Dew in the
    // background, or its window covered or put away: the wait ends.
    let center = NotificationCenter.default
    let watched: [(NSNotification.Name, AnyObject?)] = [(NSApplication.didBecomeActiveNotification, nil),
                                                         (NSApplication.didResignActiveNotification, nil),
                                                         (NSWindow.didBecomeKeyNotification, window),
                                                         (NSWindow.didChangeOcclusionStateNotification, window)]
    for (name, object) in watched {
      let cameToFront = name == NSApplication.didBecomeActiveNotification || name == NSWindow.didBecomeKeyNotification
      observers.list.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          if cameToFront { self.restartsLeft = 1 }
          if self.canWait { self.arm() } else { self.stop() }
        }
      })
    }
    arm()
  }

  func hostDidHide() {
    stop()
    passwordOnly = false
  }

  func hostDidUnhide() { arm() }

  /// The view shows anew (a card's Touch ID step begins): Touch ID is offered again even after it gave up.
  func reset() {
    stop()
    passwordOnly = false
    restartsLeft = 1
  }

  // MARK: Waiting

  /// A wait can run: the view shows in a visible window and, where macOS answers only the app in front, Dew is active
  /// and its window isn't covered.
  private var canWait: Bool {
    guard let host, let window = host.window, window.isVisible, !host.isHiddenOrHasHiddenAncestor else { return false }
    guard authenticator()?.embeddedTouchIDNeedsFront ?? true else { return true }
    return NSApp.isActive && window.occlusionState.contains(.visible)
  }

  /// Starts a wait while the view shows, unless one is going, the sheet is up, or Touch ID gave up. In the background
  /// the glyph rests until Dew comes to the front.
  func arm() {
    guard session == nil, !paused, let host, let window = host.window, window.isVisible,
          !host.isHiddenOrHasHiddenAncestor else { return }
    guard !passwordOnly, let authenticator = authenticator(), authenticator.canUseEmbeddedTouchID else {
      setUses(false)
      onArmed?(.unavailable)
      return
    }
    setUses(true)
    guard canWait else {
      onArmed?(.resting)
      return
    }
    guard let session = authenticator.embeddedTouchID(controlSize: controlSize) else {
      // Gone between the check and the wait (a Touch ID keyboard unplugged): the password.
      setUses(false)
      onArmed?(.unavailable)
      return
    }
    self.session = session
    onChange?()
    onArmed?(.waiting)
    Task { @MainActor [weak self] in
      let result = await session.evaluate(reason: self?.reason() ?? "")
      guard let self, self.session === session else { return }
      self.session = nil
      switch result {
      case .unlocked:
        self.onChange?()
        self.onRecognised?()
      case .usePassword:
        self.passwordOnly = true
        self.setUses(false)
        self.onGaveUp?()
      case .stopped:
        self.onChange?()
        // Waits again when Dew comes back to the front or the view shows again. A stop that answers after Dew is back
        // in front (a quick switch away and back) starts one new wait now.
        if self.restartsLeft > 0, self.canWait {
          self.restartsLeft -= 1
          self.arm()
        }
      }
    }
  }

  /// Ends the wait in progress, if any.
  func stop() {
    guard let session else { return }
    self.session = nil
    session.stop()
    onChange?()
  }

  private func setUses(_ uses: Bool) {
    usesTouchID = uses
    onChange?()
  }

  /// The notification tokens, removed when replaced or when the wait goes.
  private final class Observers {
    var list: [NSObjectProtocol] = []
    func clear() {
      for o in list { NotificationCenter.default.removeObserver(o) }
      list = []
    }
    deinit { for o in list { NotificationCenter.default.removeObserver(o) } }
  }
}

/// Touch ID inside one of Dew's sign-in cards (Dew's passkey card, Dew Agent's sign-in card), as the card's yes: a strip
/// carved into the card (`AgentInsetCardWell`, design rule G5), the system's glyph (32 pt) at its leading edge, then
/// what the touch does ("Save with Touch ID") and the password way: a quiet "Use Password" at the strip's trailing end,
/// or under the words in a narrow card ("Or use password"), and in a card whose strip is too narrow for the words and
/// "Use Password" side by side, so the words are never cut short. `ask` answers true for a recognised finger; the password
/// way, or Touch ID giving up or unavailable, asks with the system's sheet at once (Touch ID, Apple Watch or the Mac's
/// password) and answers with it; `cancel` answers false; `release` answers nil (the question goes on, asked
/// elsewhere). Waits only as `TouchIDWait` lets it (Dew in front, the card's window uncovered).
@MainActor
final class TouchIDCardPart: NSView, CornerPart {
  /// The password way at the strip's trailing end, or under the words (a narrow card).
  enum PasswordPlacement { case trailing, below }
  /// The card's choice: `.trailing` goes under the words at a width where both don't fit (`placement(width:)`).
  private let preferred: PasswordPlacement
  /// The placement shown now (its link is the one in the strip).
  private var placement: PasswordPlacement
  /// The part came into a window (true) or left it (false).
  var onShown: ((Bool) -> Void)?
  private let well: AgentInsetCardWell
  private let label = Label(labelWithString: "")
  /// The password way: `trailingLink` at the strip's end, `belowLink` under the words; only the placement's own shows.
  private let trailingLink: ModalTextButton
  private let belowLink: ModalTextButton
  /// `belowLink`'s words and font, for lining its ink up under the title's.
  private let belowWords: String
  private let belowFont: NSFont
  private var link: ModalTextButton { placement == .below ? belowLink : trailingLink }
  private let id: String
  /// What the touch does ("Save with Touch ID").
  var title: String {
    get { label.stringValue }
    set {
      label.stringValue = newValue
      showPlacement(placement(width: bounds.width))
      needsLayout = true
    }
  }
  private lazy var wait: TouchIDWait = {
    let wait = TouchIDWait(host: self, controlSize: .small)
    wait.authenticator = { [weak self] in self?.continuation == nil ? nil : self?.authenticator }
    wait.reason = { [weak self] in self?.reason ?? "" }
    wait.onRecognised = { [weak self] in self?.finish(true) }
    wait.onGaveUp = { [weak self] in self?.askWithSheet() }
    wait.onChange = { [weak self] in self?.showGlyph() }
    // Touch ID can't answer now (a Touch ID keyboard unplugged, locked out): the sheet at once.
    wait.onArmed = { [weak self] armed in
      if armed == .unavailable, self?.continuation != nil { self?.askWithSheet() }
    }
    return wait
  }()
  private let resting = TouchIDGlyph.resting(size: TouchIDGlyph.size(for: .small))
  private var shown: NSView?
  private var authenticator: (any PasswordsAuthenticating)?
  /// The password way for this ask: the system's sheet, as the card's owner asks it (`ask`'s `sheet`).
  private var sheet: (@MainActor (String) async -> Bool)?
  /// The sheet while it shows: the card's no (or its request going away) takes it down where the asker can.
  private var sheetTask: Task<Bool, Never>?
  private var reason = ""
  private var continuation: CheckedContinuation<Bool?, Never>?
  /// Asks so far: the sheet's answer goes only to the ask it was opened in.
  private var asks = 0
  /// The system's sheet is up (the password way, or after Touch ID gave up).
  private(set) var sheetShows = false {
    didSet { if sheetShows != oldValue { onSheet?(sheetShows) } }
  }
  /// The system's sheet went up (true) or came down (false): what else the card offers waits meanwhile.
  var onSheet: ((Bool) -> Void)?

  /// `id`: the card's anchor; the part is `<id>.touchID`, its password way `<id>.usePassword`. `password`: the
  /// trailing way's words ("Use Password"); under the words it reads "Or use password" (`below`), as in a narrow card.
  init(app: AppState, id: String, title: String, password: String = "Use Password", below: String = "Or use password",
       placement: PasswordPlacement = .trailing) {
    self.id = id
    preferred = placement
    self.placement = placement
    well = AgentInsetCardWell(app: app)
    trailingLink = ModalTextButton(title: password, symbol: nil, spacing: 0, font: DewType.font(13))
    let font = DewType.font(12)
    belowWords = below
    belowFont = font
    belowLink = ModalTextButton(title: below, symbol: nil, spacing: 0, font: font)
    super.init(frame: .zero)
    addSubview(well)
    DewType.track(label, 13, weight: .semibold)
    label.textColor = .labelColor
    label.lineBreakMode = .byTruncatingTail
    label.stringValue = title
    addSubview(label)
    for way in [trailingLink, belowLink] {
      way.action = { [weak self] in self?.askWithSheet() }
      way.setAccessibilityIdentifier("\(id).usePassword")
      addSubview(way)
    }
    trailingLink.isHidden = placement == .below
    belowLink.isHidden = placement != .below
    ViewAnchors.tag(link, "\(id).usePassword")
    ViewAnchors.tag(self, "\(id).touchID")
    showLink()
    showGlyph()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// 10 pt above and below the glyph, or the words beside it when they're taller.
  var height: CGFloat { height(placement) }
  func height(width: CGFloat) -> CGFloat { height(placement(width: width)) }
  private func height(_ placement: PasswordPlacement) -> CGFloat {
    let words = ceil(label.intrinsicContentSize.height) + (placement == .below ? 2 + belowLink.fittingSize.height : 0)
    return 20 + max(TouchIDGlyph.size(for: .small), words)
  }

  /// Where the password way goes at `width`: the card's choice, or under the words when the words and the trailing way
  /// don't both fit beside the glyph.
  func placement(width: CGFloat) -> PasswordPlacement {
    guard preferred == .trailing, width > 0 else { return preferred }
    let needed = 12 + TouchIDGlyph.size(for: .small) + 10 + ceil(label.intrinsicContentSize.width) + 8
      + trailingLink.fittingSize.width + 12
    return width >= needed ? .trailing : .below
  }

  /// Shows `placement`'s password way (its link takes the anchor).
  private func showPlacement(_ new: PasswordPlacement) {
    guard new != placement else { return }
    ViewAnchors.untag(link, id: "\(id).usePassword")
    placement = new
    trailingLink.isHidden = new == .below
    belowLink.isHidden = new != .below
    ViewAnchors.tag(link, "\(id).usePassword")
    showLink()
  }
  override var fittingSize: NSSize { NSSize(width: 240, height: height) }

  /// How far in from where `text`'s words start its first letter's ink begins in `font` (the glyph's left side
  /// bearing): 0 without one.
  private static func inkInset(_ text: String, _ font: NSFont?) -> CGFloat {
    guard let font, let first = text.first else { return 0 }
    var units = Array(String(first).utf16)
    var glyphs = [CGGlyph](repeating: 0, count: units.count)
    guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) else { return 0 }
    return CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, nil, 1).minX
  }
  /// A touch is being waited for or the sheet asks: the card's question is open.
  var isAsking: Bool { continuation != nil }
  var isWaiting: Bool { wait.isWaiting }

  /// Waits for a touch (or the sheet's answer) with `reason`, macOS's words for it: Touch ID through `authenticator`'s
  /// embedded wait, the password way through `sheet` (the passkey card's: the store's own sheet verifier, which goes
  /// when the request is canceled and never says yes on a Mac that can't verify; Dew Agent's: the password manager's).
  /// nil: released unanswered.
  func ask(reason: String, authenticator: any PasswordsAuthenticating,
           sheet: @escaping @MainActor (String) async -> Bool) async -> Bool? {
    if let continuation {
      self.continuation = nil
      continuation.resume(returning: nil)
    }
    self.authenticator = authenticator
    self.sheet = sheet
    self.reason = reason
    asks += 1
    return await withCheckedContinuation { continuation in
      self.continuation = continuation
      showLink()
      wait.reset()
      wait.paused = false
      wait.arm()
    }
  }

  /// The card's no (Cancel, Don't allow) or its request went away: false, the wait ends.
  func cancel() { finish(false) }

  /// Stops asking without an answer (another view of the same question asks now, or the card left its window). Not
  /// while the sheet shows: its answer is this ask's. False when it didn't.
  @discardableResult
  func release() -> Bool {
    guard !sheetShows else { return false }
    finish(nil)
    return true
  }

  private func askWithSheet() {
    guard continuation != nil, !sheetShows, let sheet else { return }
    sheetShows = true
    wait.paused = true
    showLink()
    let reason = reason
    let asking = asks
    let task = Task { @MainActor in await sheet(reason) }
    sheetTask = task
    Task { @MainActor [weak self] in
      let ok = await task.value
      guard let self, self.asks == asking else { return }
      // The sheet's answer is for the question it was opened for.
      self.sheetTask = nil
      self.sheetShows = false
      self.finish(ok)
    }
  }

  private func finish(_ ok: Bool?) {
    guard let continuation else { return }
    self.continuation = nil
    wait.paused = true
    sheetTask?.cancel()
    sheetTask = nil
    sheetShows = false
    sheet = nil
    continuation.resume(returning: ok)
    showGlyph()
    showLink()
  }

  /// The password way: full ink while the card asks, dimmed outside an ask or while the sheet shows.
  private func showLink() {
    for way in [trailingLink, belowLink] { way.alphaValue = continuation != nil && !sheetShows ? 1 : 0.5 }
  }

  private func showGlyph() {
    let glyph: NSView = wait.glyph ?? resting
    needsLayout = true
    guard glyph !== shown else { return }
    shown?.removeFromSuperview()
    addSubview(glyph)
    shown = glyph
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    wait.hostWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    wait.hostDidMoveToWindow()
    onShown?(window != nil)
  }

  override func viewDidHide() {
    super.viewDidHide()
    wait.hostDidHide()
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    wait.hostDidUnhide()
  }

  override func layout() {
    super.layout()
    showPlacement(placement(width: bounds.width))
    well.frame = bounds
    let g = TouchIDGlyph.size(for: .small)
    shown?.frame = CGRect(x: 12, y: ((bounds.height - g) / 2).rounded(), width: g, height: g)
    let x = 12 + g + 10
    let l = link.fittingSize
    let t = ceil(label.intrinsicContentSize.height)
    switch placement {
    case .trailing:
      link.frame = CGRect(x: bounds.width - 12 - l.width, y: ((bounds.height - l.height) / 2).rounded(), width: l.width, height: l.height)
      label.frame = CGRect(x: x, y: ((bounds.height - t) / 2).rounded(), width: max(0, link.frame.minX - 8 - x), height: t)
    case .below:
      let stack = t + 2 + l.height
      let top = ((bounds.height - stack) / 2).rounded()
      label.frame = CGRect(x: x, y: top, width: max(0, bounds.width - 12 - x), height: t)
      // One leading edge for the two lines, on their ink (design rule S5): the title's words start 2 pt inside its
      // label (its cell's inset) and the link's at its own edge (`ModalTextButton` takes its label's inset back); each
      // first letter's ink then starts its side bearing further in, as its font draws it ("S" and "A" at 13 pt
      // semibold, "O" at 12 pt), so the link moves by the difference, to the nearest pixel.
      let scale = window?.backingScaleFactor ?? 2
      let lx = ((x + 2 + Self.inkInset(label.stringValue, label.font) - Self.inkInset(belowWords, belowFont)) * scale).rounded() / scale
      link.frame = CGRect(x: lx, y: top + t + 2, width: min(l.width, max(0, bounds.width - 12 - lx)), height: l.height)
    }
  }
}
