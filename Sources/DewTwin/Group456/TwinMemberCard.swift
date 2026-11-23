import AppKit
import DewCore

/// The twin's name for the member card's statics that shared code reads (DewCore/Onboarding/MemberCard.swift is SwiftUI;
/// the twin's card is `TwinMemberCardView`).
@MainActor
enum MemberCard {
  static let size = CGSize(width: 256, height: 404)
  /// The notches' radius.
  static let notch: CGFloat = 15
  /// The most the card turns, either way, about each axis.
  static let maxTilt = 13.0
  /// The tint's opacity over the window's glass (peach in light, carbon in dark).
  static let frostTint = (light: 0.86, dark: 0.66)

  /// The name on the card: the profile's name, else the part of its email before "@", else "friend".
  static func name(for profile: DewAccount.Profile?) -> String {
    let name = profile?.name.trimmingCharacters(in: .whitespaces) ?? ""
    if !name.isEmpty { return name }
    return profile?.email.split(separator: "@").first.map(String.init) ?? "friend"
  }

  /// "<Name>'s Dew member card.png", with no "/" or ":" (they can't be in a file name).
  static func fileName(for name: String) -> String {
    var safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
      .trimmingCharacters(in: .whitespaces)
    // Never a hidden file, and well within a file name's 255 bytes.
    while safe.hasPrefix(".") { safe = String(safe.dropFirst()).trimmingCharacters(in: .whitespaces) }
    while safe.utf8.count > 200 { safe.removeLast() }
    safe = safe.trimmingCharacters(in: .whitespaces)
    return safe.isEmpty ? "My Dew member card.png" : "\(safe)'s Dew member card.png"
  }

  /// `fileName` in `folder`, as "… (2).png", "… (3).png" when it's taken.
  static func freeURL(in folder: URL, fileName: String) -> URL {
    let base = (fileName as NSString).deletingPathExtension
    var url = folder.appendingPathComponent(fileName)
    var n = 2
    while FileManager.default.fileExists(atPath: url.path) {
      url = folder.appendingPathComponent("\(base) (\(n)).png")
      n += 1
    }
    return url
  }
}

// MARK: - The card

/// The member card (DewCore/Onboarding/MemberCard.swift's `MemberCard`, in AppKit and Core Animation; Welcome's right
/// side, and Settings › Account's left): a ticket with its four corners notched, tinted Dew's peach in light and carbon in
/// dark, the person's name big at the top left, their pixel mascot large under it (cut off by the card's right edge) with
/// its pet name in a retro dialogue box, a rubber stamp of when they joined, and the app icon they picked. The card is
/// drawn into one picture (`MemberCard.picture`): its look changes only with what it shows and the Mac's look. It tilts
/// toward the pointer anywhere over this view (the edge nearest the pointer coming forward, lifted 2.5 %) and settles
/// flat when the pointer leaves (not under Reduce Motion or with animations off), a spring of 0.35 s at 0.8; its soft
/// shadow falls downward only, moving away from the pointer and growing as it lifts.
@MainActor
final class TwinMemberCardView: NSView {
  struct Content: Equatable {
    var name: String
    var memberSince: Date?
    var mascot: String
  }

  private(set) var content: Content
  /// Snapshots only: held tilted toward this point (−1…1 from the area's centre, y down), lifted.
  var fixedTilt: CGPoint? { didSet { applyTilt(animated: false) } }
  /// Whether it tilts toward the pointer (snapshots hold it still).
  var followsPointer = true
  /// E2E ids' first word: `<idPrefix>.memberName`, `<idPrefix>.mascot.<key>`.
  let idPrefix: String
  private let tracksWholeArea: Bool
  private let container = CALayer()
  private let deep = CALayer()
  private let deepMask = CAShapeLayer()
  private let picture = CALayer()
  private let nameProbe = Probe()
  private let mascotProbe = Probe()
  private var pointer = CGPoint.zero
  private var lifted = false
  private var tracking: NSTrackingArea?
  /// The turn and lift shown, on today's spring (`.spring(response: 0.35, dampingFraction: 0.8)` on `tilt` and `lift`).
  private var spring = TwinMemberCardSpring()
  private var link: CADisplayLink?
  private var drawnKey: String?
  private var logoObservation: TwinObservation?

  final class Probe: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  /// `tracksWholeArea`: it tilts toward the pointer anywhere over this view (Welcome's right-hand side); else over the
  /// card only (Settings).
  init(content: Content, idPrefix: String, tracksWholeArea: Bool = true) {
    self.content = content
    self.idPrefix = idPrefix
    self.tracksWholeArea = tracksWholeArea
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = false
    for l in [container, deep, picture] { l.actions = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull()] }
    deep.shadowColor = NSColor.black.cgColor
    deep.shadowOffset = .zero
    deep.shadowRadius = 18
    deepMask.fillRule = .evenOdd
    deep.mask = deepMask
    picture.contentsGravity = .resize
    picture.minificationFilter = .trilinear
    container.addSublayer(deep)
    container.addSublayer(picture)
    layer?.addSublayer(container)
    addSubview(nameProbe)
    addSubview(mascotProbe)
    tagProbes()
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    updateAccessibility()
    logoObservation = TwinObservation(value: { TwinSetupLogo.shown }, changed: { [weak self] _ in
      self?.drawnKey = nil
      self?.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize { MemberCard.size }

  func update(_ new: Content) {
    guard new != content else { return }
    let mascotChanged = new.mascot != content.mascot
    content = new
    if mascotChanged { tagProbes() }
    updateAccessibility()
    drawnKey = nil
    needsLayout = true
  }

  private func tagProbes() {
    E2EViewFramesTwin.tag(nameProbe, "\(idPrefix).memberName")
    E2EViewFramesTwin.tag(mascotProbe, "\(idPrefix).mascot.\(content.mascot)")
  }

  private func updateAccessibility() {
    var parts = [content.name, MemberMascot.accessibilityLabel(content.mascot)]
    if let since = content.memberSince { parts.append("Member since \(MemberCard.sinceText(since))") }
    parts.append("Dew")
    setAccessibilityLabel(parts.joined(separator: ", "))
  }

  private var cardRect: CGRect {
    CGRect(x: (bounds.width - MemberCard.size.width) / 2, y: (bounds.height - MemberCard.size.height) / 2,
           width: MemberCard.size.width, height: MemberCard.size.height)
  }

  private var tilts: Bool { Motion.animationsAllowed && !Motion.reduceMotion && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  override func layout() {
    super.layout()
    let card = cardRect
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    container.bounds = CGRect(origin: .zero, size: MemberCard.size)
    container.position = CGPoint(x: card.midX, y: card.midY)
    let margin = MemberCard.pictureMargin
    picture.frame = CGRect(origin: .zero, size: MemberCard.size).insetBy(dx: -margin, dy: -margin)
    deep.frame = CGRect(origin: .zero, size: MemberCard.size)
    let outside = CGMutablePath()
    outside.addRect(deep.bounds.insetBy(dx: -70, dy: -70))
    outside.addPath(MemberCard.ticketPath(CGRect(origin: .zero, size: MemberCard.size)))
    deepMask.frame = deep.bounds
    deepMask.path = outside
    CATransaction.commit()
    let dark = isDark
    let scale = window?.backingScaleFactor ?? 2
    let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    let key = "\(content.name)|\(content.memberSince?.timeIntervalSince1970 ?? -1)|\(content.mascot)|\(dark)|\(scale)|\(reduceTransparency)|\(TwinSetupLogo.shown)"
    if key != drawnKey {
      drawnKey = key
      picture.contents = MemberCard.picture(content, dark: dark, still: false, reduceTransparency: reduceTransparency, scale: scale,
                                            logo: TwinSetupLogo.image())
      picture.contentsScale = scale
    }
    let parts = MemberCard.parts(content)
    nameProbe.frame = parts.name.offsetBy(dx: card.minX, dy: card.minY)
    mascotProbe.frame = parts.mascot.intersection(CGRect(origin: .zero, size: MemberCard.size)).offsetBy(dx: card.minX, dy: card.minY)
    // Where the spring is now (a layout pass mid-motion never cuts it short; the shadow's ink follows the look).
    showTilt()
  }

  private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  // MARK: Tilt

  /// The card's turn and lift go to where the pointer puts them: on today's spring when `animated` (and animations are
  /// on), else at once.
  private func applyTilt(animated: Bool) {
    let target = TwinMemberCardSpring.State(tilt: fixedTilt ?? (tilts && lifted ? pointer : .zero),
                                            lift: fixedTilt != nil || (tilts && lifted) ? 1 : 0)
    guard animated, AnimationPolicy.app.enabled else {
      spring.snap(to: target)
      stopLink()
      showTilt()
      return
    }
    // A change mid-motion carries on from where the card is now, at its speed (SwiftUI's spring merges so).
    spring.advance(to: CACurrentMediaTime())
    spring.target = target
    if spring.settled {
      stopLink()
      showTilt()
    } else if link == nil {
      let made = displayLink(target: TwinMemberCardLink(self), selector: #selector(TwinMemberCardLink.tick(_:)))
      made.add(to: .main, forMode: .common)
      link = made
    }
  }

  fileprivate func frameTick(_ link: CADisplayLink) {
    spring.advance(to: link.targetTimestamp)
    if spring.settled {
      stopLink()
    }
    showTilt()
  }

  private func stopLink() {
    link?.invalidate()
    link = nil
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      // Off screen it can't tick: it shows where it was going.
      spring.snap(to: spring.target)
      stopLink()
      showTilt()
    }
  }

  /// The card at the spring's turn and lift now, and its soft shadow, drawn as today's body draws them for that
  /// `tilt` and `lift` (the spring moves those two values; everything else follows from them each frame).
  private func showTilt() {
    let tilt = spring.now.tilt, lift = spring.now.lift
    let size = MemberCard.size
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    container.transform = MemberCard.tiltTransform(tilt: tilt, lift: lift)
    // From 30 pt below its top, 14 pt in from each side, so none shows above it; away from the pointer as it lifts.
    let w = (size.width - 28) * (1 + 0.04 * lift), h = (size.height - 24) * (1 + 0.04 * lift)
    let center = CGPoint(x: size.width / 2 - tilt.x * 10, y: size.height / 2 + 18 + 10 + 14 * lift - 4 * tilt.y)
    let rect = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    deep.shadowPath = TwinShapes.continuous(rect, radius: 20)
    deep.shadowOpacity = Float((isDark ? 0.55 : 0.16) * (0.55 + 0.3 * lift))
    CATransaction.commit()
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    tracking = nil
    guard followsPointer else { return }
    var options: NSTrackingArea.Options = [.mouseEnteredAndExited, .mouseMoved, .activeAlways]
    if tracksWholeArea { options.insert(.inVisibleRect) }
    // Pointer action: none — a look: the member card tilts toward the pointer.
    let area = NSTrackingArea(rect: tracksWholeArea ? .zero : cardRect, options: options, owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — a look: the member card tilts toward the pointer.
  override func mouseMoved(with event: NSEvent) { follow(event) }
  // Pointer action: none — a look: the member card tilts toward the pointer.
  override func mouseEntered(with event: NSEvent) { follow(event) }
  // Pointer action: none — a look: the member card settles flat.
  override func mouseExited(with event: NSEvent) {
    guard tilts, followsPointer, fixedTilt == nil, lifted else { return }
    pointer = .zero
    lifted = false
    applyTilt(animated: true)
  }

  private func follow(_ event: NSEvent) {
    guard tilts, followsPointer, fixedTilt == nil else { return }
    let at = convert(event.locationInWindow, from: nil)
    let area = tracksWholeArea ? bounds : cardRect
    let w = max(area.width / 2, 1), h = max(area.height / 2, 1)
    pointer = CGPoint(x: min(1, max(-1, (at.x - area.midX) / w)), y: min(1, max(-1, (at.y - area.midY) / h)))
    lifted = true
    applyTilt(animated: true)
  }
}

/// The display link's target (a link holds its target strongly; this one holds the card weakly).
@MainActor
private final class TwinMemberCardLink: NSObject {
  weak var view: TwinMemberCardView?
  init(_ view: TwinMemberCardView) { self.view = view }
  @objc func tick(_ link: CADisplayLink) { view?.frameTick(link) }
}

/// The card's turn (`tilt`, −1…1 each way) and lift (0…1) on today's spring: SwiftUI's `.spring(response: 0.35,
/// dampingFraction: 0.8)` under `Motion.scaled`, a damped spring of mass 1 (stiffness (2π / 0.35)², damping 4π · 0.8 /
/// 0.35) run at `1 / Motion.effectiveFactor` speed. A new target mid-motion keeps the values and their speed, as SwiftUI's
/// springs merge; each value moves on its own, stepped exactly (the spring's closed form) to each frame's time.
@MainActor
struct TwinMemberCardSpring {
  struct State: Equatable {
    var tilt: CGPoint = .zero
    var lift: CGFloat = 0
  }

  private(set) var now = State()
  var target = State()
  /// Per second: the tilt's x and y, and the lift.
  private var velocity = (x: 0.0, y: 0.0, lift: 0.0)
  private var time: CFTimeInterval?

  static let response = 0.35
  static let dampingFraction = 0.8

  /// Within a thousandth of the target, nearly still: the motion is over (a thousandth of 13° is 0.013°).
  var settled: Bool {
    abs(now.tilt.x - target.tilt.x) < 1e-3 && abs(now.tilt.y - target.tilt.y) < 1e-3 && abs(now.lift - target.lift) < 1e-3
      && abs(velocity.x) < 1e-2 && abs(velocity.y) < 1e-2 && abs(velocity.lift) < 1e-2
  }

  mutating func snap(to state: State) {
    target = state
    now = state
    velocity = (0, 0, 0)
    time = nil
  }

  /// The values at `to` (a frame's time): the spring run from the last step's time.
  /// At rest it only notes the time, so a new target's motion starts from the moment it was set.
  mutating func advance(to t: CFTimeInterval) {
    let last = time
    // A frame's time is ahead of now (the link steps to when its frame shows): never step the same stretch twice.
    time = max(t, last ?? t)
    guard let last, !settled else { return }
    let factor = Motion.effectiveFactor
    let dt = max(0, t - last) / (factor > 0 ? factor : 1)
    guard dt > 0 else { return }
    (now.tilt.x, velocity.x) = Self.step(now.tilt.x, velocity.x, toward: target.tilt.x, dt)
    (now.tilt.y, velocity.y) = Self.step(now.tilt.y, velocity.y, toward: target.tilt.y, dt)
    (now.lift, velocity.lift) = Self.step(now.lift, velocity.lift, toward: target.lift, dt)
    if settled {
      now = target
      velocity = (0, 0, 0)
    }
  }

  /// The underdamped spring's closed form: `value` with `speed` after `dt` seconds toward `target`.
  private static func step(_ value: CGFloat, _ speed: Double, toward target: CGFloat, _ dt: Double) -> (CGFloat, Double) {
    let w0 = 2 * Double.pi / response, zeta = dampingFraction
    let a = zeta * w0, wd = w0 * (1 - zeta * zeta).squareRoot()
    let x0 = Double(value - target), v0 = speed
    let e = exp(-a * dt), c = cos(wd * dt), s = sin(wd * dt)
    let x = e * (x0 * c + (v0 + a * x0) / wd * s)
    let v = e * (v0 * c - (a * v0 + w0 * w0 * x0) / wd * s)
    return (target + CGFloat(x), v)
  }
}

extension MemberCard {
  /// Today's turn and lift (`scaleEffect(1 + 0.025 · lift)`, then `rotation3DEffect` about y by −x · 13°, then about x by
  /// y · 13°, each at perspective 0.45), about the card's middle. Each `rotation3DEffect` is a flat projection (SwiftUI's
  /// `ProjectionTransform`, 3 × 3): the second turns the first's flattened picture, so the two are concatenated
  /// flattened, in that order, not as one 3D rotation (at a corner's full tilt that differs by about 10 pt).
  static func tiltTransform(tilt: CGPoint, lift: CGFloat) -> CATransform3D {
    var perspective = CATransform3DIdentity
    // `rotation3DEffect(perspective: 0.45)`: the vanishing point 0.45 of the card's longer side's reciprocal.
    perspective.m34 = -0.45 / max(size.width, size.height)
    func flat(_ t: CATransform3D) -> CATransform3D {
      var f = t
      // A flat picture: z in is 0 and z out is dropped (x, y and w are the 3 × 3 projection's).
      f.m13 = 0; f.m23 = 0; f.m43 = 0
      f.m31 = 0; f.m32 = 0; f.m33 = 1; f.m34 = 0
      return f
    }
    let aboutY = flat(CATransform3DConcat(CATransform3DMakeRotation(CGFloat(-tilt.x * maxTilt) * .pi / 180, 0, 1, 0), perspective))
    // y down here, as in SwiftUI: a pointer at the bottom brings the bottom edge forward.
    let aboutX = flat(CATransform3DConcat(CATransform3DMakeRotation(CGFloat(tilt.y * maxTilt) * .pi / 180, 1, 0, 0), perspective))
    let scale = CATransform3DMakeScale(1 + 0.025 * lift, 1 + 0.025 * lift, 1)
    // Row vectors: the scale first, then the turn about y, then about x.
    return CATransform3DConcat(CATransform3DConcat(scale, aboutY), aboutX)
  }

  /// Room round the card's picture for its contact shadow and hairline.
  static let pictureMargin: CGFloat = 8
  /// The ink of the name and the Dew mark: light (the setup's ink) and dark.
  static func ink(dark: Bool) -> NSColor {
    dark ? NSColor(srgbRed: 244 / 255, green: 242 / 255, blue: 239 / 255, alpha: 1) : NSColor(srgbRed: 21 / 255, green: 23 / 255, blue: 30 / 255, alpha: 1)
  }

  static func sinceText(_ date: Date) -> String { date.formatted(.dateTime.month(.abbreviated).year()).uppercased() }

  /// The card's outline: a rectangle with each corner scooped inward by a quarter circle of radius `notch` (y down), its
  /// arcs in 16 steps (`TicketShape`).
  static func ticketPath(_ rect: CGRect, notch: CGFloat = MemberCard.notch) -> CGPath {
    let r = min(notch, rect.width / 2, rect.height / 2)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
    p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
    arc(p, CGPoint(x: rect.maxX, y: rect.minY), r, 180, 90)
    p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
    arc(p, CGPoint(x: rect.maxX, y: rect.maxY), r, 270, 180)
    p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
    arc(p, CGPoint(x: rect.minX, y: rect.maxY), r, 360, 270)
    p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
    arc(p, CGPoint(x: rect.minX, y: rect.minY), r, 90, 0)
    p.closeSubpath()
    return p
  }

  private static func arc(_ p: CGMutablePath, _ center: CGPoint, _ r: CGFloat, _ from: Double, _ to: Double) {
    for i in 0...16 {
      let a = (from + (to - from) * Double(i) / 16) * .pi / 180
      p.addLine(to: CGPoint(x: center.x + r * cos(a), y: center.y + r * sin(a)))
    }
  }

  /// `TicketLightPath`: from the bottom-right notch, up the right side, round the top-right notch, along the top, into
  /// the top-left notch.
  private static func lightPath(_ rect: CGRect, inset: CGFloat) -> CGPath {
    let r = min(notch, rect.width / 2, rect.height / 2) + inset
    let br = CGPoint(x: rect.maxX, y: rect.maxY), tr = CGPoint(x: rect.maxX, y: rect.minY), tl = CGPoint(x: rect.minX, y: rect.minY)
    let p = CGMutablePath()
    p.move(to: CGPoint(x: br.x - r * 0.7071, y: br.y - r * 0.7071))
    arc(p, br, r, 225, 270)
    p.addLine(to: CGPoint(x: rect.maxX - inset, y: rect.minY + r))
    arc(p, tr, r, 90, 180)
    p.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY + inset))
    arc(p, tl, r, 0, 45)
    return p
  }

  // MARK: Its parts

  /// The name's font: the brand font Heavy at `size`.
  private static func nameFont(_ size: CGFloat) -> NSFont {
    _ = DewFont.registerBundledFonts()
    return NSFont(name: "BrandDisplay-Heavy", size: size) ?? .systemFont(ofSize: size, weight: .heavy)
  }

  /// One line of the name, the brand font Heavy's own (ascender to descender, about 54 pt at 48).
  private static let nameLine: CGFloat = {
    let font = nameFont(48)
    return ceil(font.ascender - font.descender + font.leading)
  }()

  /// The name as drawn: the brand font Heavy 48, −0.8 tracking, up to two lines 220 pt wide, scaled down (to 60 % at most) until
  /// it fits them (`.lineLimit(2).minimumScaleFactor(0.6)`).
  static func nameText(_ name: String, dark: Bool) -> (text: NSAttributedString, size: CGSize) {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byWordWrapping
    var factor: CGFloat = 1
    while true {
      let font = nameFont(48 * factor)
      let text = NSAttributedString(string: name, attributes: [.font: font, .kern: -0.8 * factor, .foregroundColor: ink(dark: dark),
                                                               .paragraphStyle: paragraph])
      let box = text.boundingRect(with: CGSize(width: 220, height: CGFloat.greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
      let longest = name.split(separator: " ").map { NSAttributedString(string: String($0), attributes: [.font: font, .kern: -0.8 * factor]).size().width }.max() ?? 0
      if (box.height <= nameLine * 2 + 1 && longest <= 220) || factor <= 0.6 {
        return (text, CGSize(width: 220, height: min(ceil(box.height), nameLine * 2)))
      }
      factor -= 0.02
    }
  }

  /// The pet name's box (`MemberPetBox`): Press Start 2P 9 pt, 0.5 tracking, in a 12 pt line, 7 × 9 pt in, then 2 more.
  private static func petText(_ key: String) -> NSAttributedString {
    _ = DewFont.registerBundledFonts()
    let font = NSFont(name: DewFont.pixelPostScriptName, size: 9) ?? .monospacedSystemFont(ofSize: 9, weight: .regular)
    return NSAttributedString(string: MemberMascot.name(key).uppercased(), attributes: [.font: font, .kern: 0.5, .foregroundColor: petInk])
  }

  private static let petInk = NSColor(srgbRed: 0x15 / 255, green: 0x17 / 255, blue: 0x1E / 255, alpha: 1)

  static func petBoxSize(_ key: String) -> CGSize {
    CGSize(width: ceil(petText(key).size().width) + 18 + 4, height: 12 + 14 + 4)
  }

  /// Where the name, the mascot and the pet-name box go in the card (`MemberCardLayout`).
  static func parts(_ content: TwinMemberCardView.Content) -> (name: CGRect, mascot: CGRect, box: CGRect) {
    let line = nameLine
    let name = nameText(content.name, dark: false).size
    let nameTop = 22 + (46 - line) / 2
    let extra = max(0, name.height - line - 1)
    let side = 236 - extra
    let box = petBoxSize(content.mascot)
    let art = TwinMascotArt.geometry(content.mascot)
    let feet = 72 + extra + side * art.bottom
    let artLeft = side * art.left(from: (side * art.bottom - box.height) / side, to: art.bottom)
    let shift = min(48, max(0, 20 + box.width + 8 - (62 + extra + artLeft)))
    let mascot = CGPoint(x: 62 + extra + shift, y: 72 + extra)
    return (CGRect(x: 20, y: nameTop, width: 220, height: name.height),
            CGRect(x: mascot.x, y: mascot.y, width: side, height: side),
            CGRect(x: max(20, mascot.x + artLeft - 8 - box.width), y: feet - box.height, width: box.width, height: box.height))
  }

  // MARK: The picture

  /// The card drawn at `scale`, `pictureMargin` round it (its contact shadow, the hairline). `still`: a picture of it to
  /// share or save (flat, a solid fill without grain, no contact shadow).
  static func picture(_ content: TwinMemberCardView.Content, dark: Bool, still: Bool, reduceTransparency: Bool, scale: CGFloat,
                      logo: CGImage?, margin: CGFloat = MemberCard.pictureMargin) -> CGImage? {
    let size = CGSize(width: MemberCard.size.width + 2 * margin, height: MemberCard.size.height + 2 * margin)
    let w = Int(ceil(size.width * scale)), h = Int(ceil(size.height * scale))
    guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    // y down, in points, the card at (margin, margin).
    cg.translateBy(x: 0, y: CGFloat(h))
    cg.scaleBy(x: scale, y: -scale)
    cg.translateBy(x: margin, y: margin)
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    let card = CGRect(origin: .zero, size: MemberCard.size)
    let shape = ticketPath(card)
    let ns = NSGraphicsContext(cgContext: cg, flipped: true)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    appearance.performAsCurrentDrawingAppearance {
      // The emboss's contact shadow, outside the ticket only (none on a picture of it).
      if !still {
        cg.saveGState()
        let outside = CGMutablePath()
        outside.addRect(card.insetBy(dx: -margin, dy: -margin))
        outside.addPath(shape)
        cg.addPath(outside)
        cg.clip(using: .evenOdd)
        // Shadows are in pixels, y up: `EmbossedEdges`' 0.75 right, 1.25 down, a 1.5 pt blur.
        cg.setShadow(offset: CGSize(width: 0.75 * scale, height: -1.25 * scale), blur: 3 * scale,
                     color: NSColor.black.withAlphaComponent(dark ? 0.45 : 0.115).cgColor)
        cg.addPath(shape)
        cg.setFillColor(NSColor.black.cgColor)
        cg.fillPath()
        cg.restoreGState()
      }
      cg.saveGState()
      cg.addPath(shape)
      cg.clip()
      // Translucent peach / carbon over the window's own glass, with a fine still grain; a flat, stronger tint with
      // Reduce Transparency; a picture of it fully solid.
      let tint = still ? 1 : reduceTransparency ? (dark ? 0.9 : 0.92) : (dark ? frostTint.dark : frostTint.light)
      cg.setFillColor(Swatch.peachCarbon.withAlphaComponent(tint).cgColor(in: appearance))
      cg.fill(card)
      if !still && !reduceTransparency { grain(cg, dark: dark) }
      let parts = parts(content)
      nameText(content.name, dark: dark).text.draw(with: parts.name, options: [.usesLineFragmentOrigin, .usesFontLeading])
      // Pixel art, scaled without smoothing; the card's edge cuts its right side off. Its asset keeps its vector data
      // (an SVG), so today's `Image` draws the paths at the card's size: drawn here the same, not a picture of it
      // scaled (a 512 px raster resampled without smoothing to 472 px dropped columns and rows of its "pixels").
      if let mascot = DewImage.nsImage(named: MemberMascot.assetName(content.mascot)) {
        cg.saveGState()
        cg.interpolationQuality = .none
        mascot.draw(in: parts.mascot, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                    hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
        cg.restoreGState()
      }
      petBox(cg, content.mascot, in: parts.box)
      if let since = content.memberSince { stamp(cg, since, dark: dark) }
      dewMark(cg, logo: logo, dark: dark, scale: scale)
      cg.restoreGState()
      // `TicketLight`: the emboss's thin light along the ticket.
      cg.saveGState()
      cg.addPath(lightPath(card, inset: 0.375))
      cg.setLineWidth(0.75)
      cg.setLineCap(.round)
      cg.replacePathWithStrokedPath()
      cg.clip()
      if let gradient = lightGradient(card.size, peak: dark ? 0.2 : 0.55) {
        cg.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: card.width, y: card.height), options: [])
      }
      cg.restoreGState()
      // In light, a hairline so the pale peach stands apart from the pale glass.
      if !dark {
        cg.addPath(shape)
        cg.setStrokeColor(NSColor.black.withAlphaComponent(0.08).cgColor)
        cg.setLineWidth(0.5)
        cg.strokePath()
      }
    }
    NSGraphicsContext.restoreGraphicsState()
    return cg.makeImage()
  }

  /// `EmbossedEdges.lightStops`: white, fading in over the top's first 8.7 pt, brightest from the top-right corner, 85 %
  /// of it 61 % of the way down the right side, a quarter at the bottom-right corner.
  private static func lightGradient(_ size: CGSize, peak: Double) -> CGGradient? {
    let w = size.width, h = size.height, d = w * w + h * h
    func onTop(_ x: CGFloat) -> CGFloat { x * w / d }
    func onRight(_ y: CGFloat) -> CGFloat { (w * w + y * h) / d }
    let places: [CGFloat] = [0, onTop(8.7), onRight(0.9), onRight(0.61 * h), 1]
    let alphas: [CGFloat] = [0, peak * 0.85, peak, peak * 0.85, peak * 0.25]
    let colors = alphas.map { NSColor.white.withAlphaComponent($0).cgColor } as CFArray
    return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: places)
  }

  /// `FrostGrain`: sparse 1 pt specks, light and dark, at a few per cent, from a fixed seed.
  private static let specks: (light: [CGPoint], dark: [CGPoint]) = {
    var seed: UInt64 = 0x6D65_6D62_6572_2D63 // "member-c"
    func next() -> UInt64 {
      seed = seed &* 6364136223846793005 &+ 1442695040888963407
      return seed >> 33
    }
    let count = Int(size.width * size.height / 36)
    var light: [CGPoint] = [], darkSpecks: [CGPoint] = []
    for i in 0..<count {
      let p = CGPoint(x: CGFloat(next() % UInt64(size.width)), y: CGFloat(next() % UInt64(size.height)))
      if i.isMultiple(of: 2) { light.append(p) } else { darkSpecks.append(p) }
    }
    return (light, darkSpecks)
  }()

  private static func grain(_ cg: CGContext, dark: Bool) {
    cg.setFillColor(NSColor.white.withAlphaComponent(dark ? 0.04 : 0.05).cgColor)
    cg.fill(specks.light.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) })
    cg.setFillColor(NSColor.black.withAlphaComponent(dark ? 0.05 : 0.03).cgColor)
    cg.fill(specks.dark.map { CGRect(origin: $0, size: CGSize(width: 1, height: 1)) })
  }

  /// `MemberPetBox`: dark ink on white (r4), inside a 2 pt dark border with a 1 pt dark line 4 pt in (r1); continuous
  /// corners, each `strokeBorder` inset by half its width (its radius with it).
  private static func petBox(_ cg: CGContext, _ key: String, in rect: CGRect) {
    cg.saveGState()
    cg.addPath(TwinShapes.continuous(rect, radius: 4))
    cg.setFillColor(NSColor.white.cgColor)
    cg.fillPath()
    cg.addPath(TwinShapes.continuous(rect.insetBy(dx: 1, dy: 1), radius: 3))
    cg.setStrokeColor(petInk.cgColor)
    cg.setLineWidth(2)
    cg.strokePath()
    cg.addPath(TwinShapes.continuous(rect.insetBy(dx: 4.5, dy: 4.5), radius: 0.5))
    cg.setLineWidth(1)
    cg.strokePath()
    cg.restoreGState()
    let text = petText(key)
    let s = text.size()
    text.draw(at: CGPoint(x: rect.minX + 2 + 9, y: rect.minY + 2 + 7 + (12 - s.height) / 2))
  }

  /// `MemberStamp`: "MEMBER SINCE" (8.5 pt bold, 1.4 tracking) over the month and year (the brand font Bold 17, 0.6), 2 pt apart,
  /// 10 × 7 / 6 pt in, a 2 pt border (r7) and a 0.75 pt ring 2.75 pt outside it (r9.5), in mandarin ink at 88 %, turned
  /// −7°; 20 pt in from the left and 22 up from the bottom. Continuous corners, as today's `RoundedRectangle`s.
  private static func stamp(_ cg: CGContext, _ date: Date, dark: Bool) {
    let ink = dark ? NSColor(srgbRed: 1, green: 180 / 255, blue: 114 / 255, alpha: 1) : NSColor(srgbRed: 233 / 255, green: 120 / 255, blue: 28 / 255, alpha: 1)
    let caption = NSAttributedString(string: "MEMBER SINCE", attributes: [.font: NSFont.systemFont(ofSize: 8.5, weight: .bold), .kern: 1.4, .foregroundColor: ink])
    _ = DewFont.registerBundledFonts()
    let dateFont = NSFont(name: "BrandDisplay-Bold", size: 17) ?? .systemFont(ofSize: 17, weight: .bold)
    let value = NSAttributedString(string: sinceText(date), attributes: [.font: dateFont, .kern: 0.6, .foregroundColor: ink])
    let cs = caption.size(), vs = value.size()
    let box = CGSize(width: ceil(max(cs.width, vs.width)) + 20, height: ceil(cs.height + 2 + vs.height) + 13)
    let frame = CGRect(x: 20, y: MemberCard.size.height - 22 - box.height, width: box.width, height: box.height)
    cg.saveGState()
    cg.setAlpha(0.88)
    cg.beginTransparencyLayer(auxiliaryInfo: nil)
    cg.translateBy(x: frame.midX, y: frame.midY)
    cg.rotate(by: -7 * .pi / 180)
    let local = CGRect(x: -box.width / 2, y: -box.height / 2, width: box.width, height: box.height)
    cg.setStrokeColor(ink.cgColor)
    cg.setLineWidth(2)
    cg.addPath(TwinShapes.continuous(local.insetBy(dx: 1, dy: 1), radius: 6))
    cg.strokePath()
    cg.setLineWidth(0.75)
    let ring = local.insetBy(dx: -2.75 + 0.375, dy: -2.75 + 0.375)
    cg.addPath(TwinShapes.continuous(ring, radius: 9.5 - 0.375))
    cg.strokePath()
    caption.draw(at: CGPoint(x: local.minX + 10, y: local.minY + 7))
    value.draw(at: CGPoint(x: local.minX + 10, y: local.minY + 7 + cs.height + 2))
    cg.endTransparencyLayer()
    cg.restoreGState()
  }

  /// The app icon (24 pt; in light, a black 14 % shadow, r1, 0.5 down) and "Dew" (the brand font Bold 15), 6 pt apart, 20 pt in
  /// from the right and 30 up from the bottom.
  private static func dewMark(_ cg: CGContext, logo: CGImage?, dark: Bool, scale: CGFloat) {
    _ = DewFont.registerBundledFonts()
    let font = NSFont(name: "BrandDisplay-Bold", size: 15) ?? .systemFont(ofSize: 15, weight: .bold)
    let word = NSAttributedString(string: "Dew", attributes: [.font: font, .foregroundColor: ink(dark: dark)])
    let ws = word.size()
    let height = max(24, ws.height)
    let right = MemberCard.size.width - 20, bottom = MemberCard.size.height - 30
    let wordX = right - ws.width
    word.draw(at: CGPoint(x: wordX, y: bottom - height + (height - ws.height) / 2))
    guard let logo else { return }
    let rect = CGRect(x: wordX - 6 - 24, y: bottom - height + (height - 24) / 2, width: 24, height: 24)
    cg.saveGState()
    if !dark { cg.setShadow(offset: CGSize(width: 0, height: -0.5 * scale), blur: 2 * scale, color: NSColor.black.withAlphaComponent(0.14).cgColor) }
    cg.interpolationQuality = .high
    cg.translateBy(x: rect.minX, y: rect.maxY)
    cg.scaleBy(x: 1, y: -1)
    cg.draw(logo, in: CGRect(origin: .zero, size: rect.size))
    cg.restoreGState()
  }

  /// The card as a PNG for sharing or saving (Arc's share and download): a still picture at 2x (512 × 808 px), its
  /// notches transparent, 144 dpi so it shows at the card's own 256 × 404 pt.
  static func png(_ content: TwinMemberCardView.Content, dark: Bool, logo: CGImage?) -> Data? {
    guard let image = picture(content, dark: dark, still: true, reduceTransparency: false, scale: 2, logo: logo, margin: 0) else { return nil }
    let rep = NSBitmapImageRep(cgImage: image)
    rep.size = size
    return rep.representation(using: .png, properties: [:])
  }
}

/// Where a mascot's art is in its square canvas (`MemberMascotArt`): its lowest opaque row, and each row's leftmost opaque
/// pixel, read once from its pixels at 128 px (unsmoothed) and kept.
@MainActor
enum TwinMascotArt {
  struct Geometry: Equatable {
    var bottom: CGFloat
    var lefts: [CGFloat]

    func left(from top: CGFloat, to bottom: CGFloat) -> CGFloat {
      guard !lefts.isEmpty else { return 0 }
      let n = CGFloat(lefts.count)
      let first = min(lefts.count - 1, max(0, Int((top * n).rounded(.down))))
      let last = min(lefts.count - 1, max(first, Int((bottom * n).rounded(.up)) - 1))
      return lefts[first...last].min() ?? 0
    }
  }

  static let whole = Geometry(bottom: 1, lefts: [0])
  private static var cache: [String: Geometry] = [:]

  static func geometry(_ key: String) -> Geometry {
    if let known = cache[key] { return known }
    let found = measure(key) ?? whole
    cache[key] = found
    return found
  }

  private static func measure(_ key: String) -> Geometry? {
    let n = 128
    guard let image = DewImage.nsImage(named: MemberMascot.assetName(key)),
          let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: n * 4, bitsPerPixel: 32),
          let context = NSGraphicsContext(bitmapImageRep: rep), let data = rep.bitmapData else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .none
    image.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
    NSGraphicsContext.restoreGraphicsState()
    func opaque(_ x: Int, _ y: Int) -> Bool { data[(y * n + x) * 4 + 3] > 40 }
    guard let bottom = (0..<n).reversed().first(where: { y in (0..<n).contains { opaque($0, y) } }) else { return nil }
    let lefts = (0..<n).map { y in CGFloat((0..<n).first { opaque($0, y) } ?? n) / CGFloat(n) }
    return Geometry(bottom: CGFloat(bottom + 1) / CGFloat(n), lefts: lefts)
  }
}

#if DEBUG && DEW_E2E
/// Snapshots: the 94 member-card mascots (`MemberMascot.all`, in order) on a sheet (SetupSnapshots+SwiftUI.swift's
/// `MascotSheet`, in AppKit): ten across in 118 pt columns 8 apart, rows 10 apart, each mascot 100 pt as the card draws
/// it (pixel art, no smoothing) over "<n>. <pet name>" and what it shows (10 pt medium, two lines, centred), 16 pt in,
/// on the card's tint (`mascots-light.png`, `mascots-dark.png`).
@MainActor
enum MascotSheet {
  static func write(dark: Bool) {
    let columns = 10, cell = CGSize(width: 118, height: 100 + 4 + 28)
    let rows = (MemberMascot.all.count + columns - 1) / columns
    let size = CGSize(width: 16 * 2 + CGFloat(columns) * cell.width + CGFloat(columns - 1) * 8,
                      height: 16 * 2 + CGFloat(rows) * cell.height + CGFloat(rows - 1) * 10)
    let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
    guard let cg = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
    cg.translateBy(x: 0, y: size.height)
    cg.scaleBy(x: 1, y: -1)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
    appearance.performAsCurrentDrawingAppearance {
      cg.setFillColor((dark ? NSColor.black : NSColor.white).cgColor)
      cg.fill(CGRect(origin: .zero, size: size))
      cg.setFillColor(Swatch.peachCarbon.withAlphaComponent(dark ? 0.9 : 1).cgColor(in: appearance))
      cg.fill(CGRect(origin: .zero, size: size))
      let ink = dark ? NSColor.white.withAlphaComponent(0.85) : NSColor.black.withAlphaComponent(0.75)
      let paragraph = NSMutableParagraphStyle()
      paragraph.alignment = .center
      paragraph.lineBreakMode = .byTruncatingTail
      for (index, mascot) in MemberMascot.all.enumerated() {
        let x = 16 + CGFloat(index % columns) * (cell.width + 8), y = 16 + CGFloat(index / columns) * (cell.height + 10)
        // Its vector paths at 100 pt, as the card draws them.
        DewImage.nsImage(named: MemberMascot.assetName(mascot.key))?
          .draw(in: CGRect(x: x + 9, y: y, width: 100, height: 100), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                hints: [.interpolation: NSNumber(value: NSImageInterpolation.none.rawValue)])
        NSAttributedString(string: "\(index + 1). \(mascot.name)\n\(mascot.description)",
                           attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium), .foregroundColor: ink, .paragraphStyle: paragraph])
          .draw(with: CGRect(x: x, y: y + 104, width: cell.width, height: 28), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      }
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let image = cg.makeImage(),
          let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
    try? data.write(to: UIScenarios.snapshotDir.appendingPathComponent("mascots-\(dark ? "dark" : "light").png"))
  }
}
#endif
