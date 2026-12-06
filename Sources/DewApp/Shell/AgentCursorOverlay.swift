import AppKit
import DewCore


/// The agent's pointer over a page it's acting on, and a box round the element it's about to act on
/// (Content/Feedback/AgentCursorOverlay.swift's `AgentCursorOverlay`, in AppKit): over the page view's frame, taking no
/// clicks; while the page has the marker, not while the person has it (paused) or a question is open on it.
@MainActor
final class AgentCursorOverlay: NSView {
  private let app: AppState
  let tab: BrowserTab
  private var box: AgentTargetBox?
  private var pointer: AgentPointer?
  private var shownSerial: Int?
  private var observation: StateObservation?

  /// What it shows, read in its observation and compared as a whole: the page's cursor while the page has the marker, not
  /// while the person has it (paused) or a question is open on it; the marker's agent; the palette's colours.
  struct Shown: Equatable {
    var cursor: AgentPresence.Cursor?
    var key: AgentCallerKey?
    var look = MarkerLook()
  }

  init(app: AppState, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    observation = StateObservation(value: { [weak self] in self?.read() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.show(self.read())
    })
    show(read())
  }

  private func read() -> Shown {
    let presence = AgentPresence.shared
    let id = tab.id
    var s = Shown()
    s.cursor = presence.cursors[id].flatMap { c in
      presence.marks[id] != nil && presence.pauses[id] == nil && presence.questions[id] == nil && presence.markersHidden == 0 ? c : nil
    }
    s.key = presence.marks[id]?.key
    s.look = MarkerLook(app.palette)
    return s
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { show(read()) }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    if window != nil { show(read()) }
  }

  override func removeFromSuperview() {
    observation?.cancel()
    pointer?.stop()
    super.removeFromSuperview()
  }

  private func show(_ shown: Shown) {
    guard let cursor = shown.cursor else {
      box?.removeFromSuperview()
      box = nil
      pointer?.stop()
      pointer?.removeFromSuperview()
      pointer = nil
      shownSerial = nil
      ViewAnchors.untag(self)
      return
    }
    ViewAnchors.tag(self, "agent.cursor.\(tab.id.uuidString)")
    let colour: NSColor = shown.key.map(DewCaller.isDewAgent) == true ? .dewAgent : cursor.colour.map(\.color) ?? shown.look.accent
    let fresh = shownSerial != cursor.serial
    shownSerial = cursor.serial
    if let target = cursor.target {
      if box == nil {
        let b = AgentTargetBox()
        addSubview(b)
        box = b
      }
      ViewAnchors.tag(box!, "agent.cursor.box.\(tab.id.uuidString)")
      box?.show(target, colour: colour, fresh: fresh)
    } else {
      box?.removeFromSuperview()
      box = nil
    }
    if let tip = cursor.point {
      if pointer == nil {
        let p = AgentPointer()
        addSubview(p)
        pointer = p
      }
      ViewAnchors.tag(pointer!, "agent.cursor.pointer.\(tab.id.uuidString)")
      pointer?.show(tip: tip, colour: colour, background: shown.look.background, label: cursor.label, serial: cursor.serial,
                    presses: cursor.kind == .click)
    } else {
      pointer?.stop()
      pointer?.removeFromSuperview()
      pointer = nil
    }
  }
}

/// The box (`AgentTargetBox`): the corner brackets (2.5 pt, round) in the session's colour a little outside the element,
/// a faint fill (6 %), a soft glow (the colour at 35 %, 4 pt), shown for a moment each time the agent acts: in with a
/// slight settle (1.06 → 1, 0.18 s ease-out), then after 1.2 s fading on 0.35 s ease-out. Animations off or Reduce
/// Motion: it appears and fades without moving.
@MainActor
final class AgentTargetBox: NSView {
  private let fill = StillLayer()
  private let edge = StillShapeLayer()
  private let brackets = StillShapeLayer()
  private var fadeTimer: Timer?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    for l in [fill, edge, brackets] {
      l.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull()]
      layer?.addSublayer(l)
    }
    for l in [edge, brackets] {
      l.fillColor = nil
      l.lineCap = .round
      l.lineJoin = .round
    }
    brackets.lineWidth = 2.5
    edge.lineWidth = 2.5 + 1.5
    layer?.opacity = 0
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var moves: Bool { AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func show(_ target: CGRect, colour: NSColor, fresh: Bool) {
    let appearance = effectiveAppearance
    let frame = AgentCursorBox.frame(target)
    let radius = AgentCursorBox.radius(frame)
    self.frame = frame
    let local = CGRect(origin: .zero, size: frame.size)
    Shapes.fill(fill, local, radius: radius)
    fill.backgroundColor = colour.withAlphaComponent(0.06).cgColor
    let path = AgentShapes.brackets(in: local, radius: radius)
    brackets.frame = local
    brackets.path = path
    brackets.strokeColor = colour.cgColor
    brackets.shadowColor = colour.withAlphaComponent(0.35).cgColor
    brackets.shadowOpacity = 1
    brackets.shadowRadius = 4
    brackets.shadowOffset = .zero
    edge.frame = local
    edge.path = path
    edge.strokeColor = NSColor.black.withAlphaComponent(0.4).cgColor
    edge.isHidden = !AgentShapes.needsLightEdge(colour, appearance: appearance)
    guard fresh, let layer else { return }
    // In, with a slight settle.
    layer.opacity = 1
    let size = CGSize(width: 1.06, height: 1.06)
    if moves {
      layer.transform = PeekSpring.transform(scale: size, of: layer, size: bounds.size)
      LayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: PeekSpring.transform(scale: CGSize(width: 1, height: 1), of: layer, size: bounds.size)),
                              animation: AnimationPolicy.app(.easeOut(duration: 0.18)))
    } else {
      layer.transform = CATransform3DIdentity
    }
    fadeTimer?.invalidate()
    fadeTimer = Timer.scheduledTimer(timeInterval: 1.2, target: self, selector: #selector(fadeOut), userInfo: nil, repeats: false)
  }

  @objc private func fadeOut() {
    guard let layer else { return }
    LayerMotion.set(layer, "opacity", to: 0, animation: AnimationPolicy.app(.easeOut(duration: 0.35)))
  }

  override func removeFromSuperview() {
    fadeTimer?.invalidate()
    super.removeFromSuperview()
  }
}

/// The agent's pointer (`AgentPointer`): a paper dart in the session's colour with a 2 pt white edge and a small shadow,
/// its tip on the point, and the agent's name in a tag below it (a dot and the name, 11 pt semibold, on the agent's
/// glass with the colour at 25 %, r10, 20 pt high, 9 pt in, 2 pt down). It glides to a new point (spring 0.42 / 0.86),
/// leans into the move (up to 10°, 0.12 s, then back on spring 0.45 / 0.55), presses a little when it clicks (to 84 %),
/// and sways while it waits (±4° and about a point every 1.8 s, fading in once it has been still 0.8 s). Animations off
/// or Reduce Motion: it jumps and keeps still.
@MainActor
final class AgentPointer: NSView {
  /// Sways while it waits.
  private let sway = StillLayer()
  /// Leans and presses.
  private let glyph = StillLayer()
  private let dartEdge = StillShapeLayer()
  private let dart = StillShapeLayer()
  private let tagView = NSView()
  private let tagGlass = StillLayer()
  private let tagTint = StillLayer()
  /// `AgentPointGlass`'s `.embossed(cornerRadius:)`: the soft shadow outside the tag, the light inside its edge.
  private let emboss = Emboss()
  private let dot = StillLayer()
  private let name = Label(labelWithString: "")
  private var tip: CGPoint?
  private var serial: Int?
  private var movedAt = Date()
  private var swayTimer: Timer?

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    sway.anchorPoint = .zero
    layer?.addSublayer(sway)
    sway.addSublayer(glyph)
    glyph.anchorPoint = .zero
    for l in [dartEdge, dart] {
      l.lineCap = .round
      l.lineJoin = .round
      glyph.addSublayer(l)
    }
    dartEdge.fillColor = nil
    dartEdge.lineWidth = AgentShapes.dartEdge + 1.5
    dart.lineWidth = AgentShapes.dartEdge
    dart.strokeColor = NSColor.white.cgColor
    glyph.shadowColor = NSColor.black.cgColor
    glyph.shadowOpacity = 0.3
    glyph.shadowRadius = 2
    glyph.shadowOffset = Shadow.offset(down: 1, for: glyph)
    tagView.wantsLayer = true
    tagView.layer?.cornerRadius = Metrics.tabRowCornerRadius
    tagView.layer?.cornerCurve = .continuous
    tagView.layer?.masksToBounds = true
    tagView.layer?.addSublayer(tagGlass)
    tagView.layer?.addSublayer(tagTint)
    dot.cornerRadius = 3
    tagView.layer?.addSublayer(dot)
    DewType.track(name, 11, weight: .semibold)
    tagView.addSubview(name)
    addSubview(tagView)
    layer?.insertSublayer(emboss.shadow, below: tagView.layer)
    layer?.addSublayer(emboss.light)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  private var moves: Bool { AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  func stop() {
    swayTimer?.invalidate()
    swayTimer = nil
  }

  /// `background`: the palette's, under the tag's tint.
  func show(tip new: CGPoint, colour: NSColor, background: NSColor, label: String, serial newSerial: Int, presses: Bool) {
    let appearance = effectiveAppearance
    // The dart.
    let path = AgentShapes.dart(at: .zero)
    dart.path = path
    dart.fillColor = colour.cgColor
    dartEdge.path = path
    dartEdge.strokeColor = NSColor.black.withAlphaComponent(0.4).cgColor
    dartEdge.isHidden = !AgentShapes.needsLightEdge(colour, appearance: appearance)
    glyph.bounds = CGRect(origin: .zero, size: AgentShapes.dartSize)
    // The tag under it.
    name.stringValue = label
    name.textColor = .labelColor
    let ns = name.intrinsicContentSize
    let tagSize = CGSize(width: 8 + 6 + 5 + ns.width - 4 + 8, height: DewType.height(20))
    tagGlass.frame = CGRect(origin: .zero, size: tagSize)
    tagGlass.backgroundColor = background.cgColor(in: appearance)
    tagTint.frame = tagGlass.frame
    tagTint.backgroundColor = colour.withAlphaComponent(0.25).cgColor
    dot.frame = CGRect(x: 8, y: 7, width: 6, height: 6)
    dot.backgroundColor = colour.cgColor
    name.frame = CGRect(x: 8 + 6 + 5 - 2, y: (20 - ns.height) / 2, width: ns.width, height: ns.height)
    let size = CGSize(width: max(AgentShapes.dartSize.width, 9 + tagSize.width), height: AgentShapes.dartSize.height + 1 + 2 + 20)
    tagView.frame = CGRect(x: 9, y: AgentShapes.dartSize.height + 1 + 2, width: tagSize.width, height: tagSize.height)
    emboss.update(rect: tagView.frame, cornerRadius: Metrics.tabRowCornerRadius, dark: ColorMath.isDark(effectiveAppearance), isOn: true)
    sway.frame = CGRect(origin: .zero, size: AgentShapes.dartSize)
    glyph.position = .zero
    // Where it goes: glides there, leaning into the move.
    let target = CGRect(origin: new, size: size)
    if let old = tip, old != new {
      movedAt = Date()
      waitForStill()
      if moves {
        LayerMotion.set(self, frame: target, animation: AnimationPolicy.app(.spring(response: 0.42, dampingFraction: 0.86)))
        let dx = Double(new.x - old.x), distance = Double(hypot(new.x - old.x, new.y - old.y))
        if distance > 4 {
          let lean = max(-10, min(10, dx / distance * min(10, distance / 12)))
          setGlyph(lean: lean, pressed: false, animation: AnimationPolicy.app(.easeOut(duration: 0.12)))
          DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(0.2)) { [weak self] in
            self?.setGlyph(lean: 0, pressed: false, animation: AnimationPolicy.app(.spring(response: 0.45, dampingFraction: 0.55)))
          }
        }
      } else {
        frame = target
      }
    } else if tip == nil {
      frame = target
      movedAt = Date()
      waitForStill()
    }
    tip = new
    // A click: a little press once it's there.
    if serial != newSerial {
      serial = newSerial
      if moves, presses {
        // Once it's there: its spring's 0.3 s, at the app's length (`Motion.duration`).
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(0.3)) { [weak self] in
          self?.setGlyph(lean: 0, pressed: true, animation: AnimationPolicy.app(.easeIn(duration: 0.07)))
          DispatchQueue.main.asyncAfter(deadline: .now() + Motion.duration(0.09)) { [weak self] in
            self?.setGlyph(lean: 0, pressed: false, animation: AnimationPolicy.app(.spring(response: 0.3, dampingFraction: 0.5)))
          }
        }
      }
    }
  }

  /// The glyph's lean (degrees) and press (to 84 %), about its tip.
  private func setGlyph(lean: Double, pressed: Bool, animation: Animation?) {
    var t = CATransform3DMakeRotation(CGFloat(lean * .pi / 180), 0, 0, 1)
    if pressed { t = CATransform3DScale(t, 0.84, 0.84, 1) }
    LayerMotion.replace(glyph, "transform", to: NSValue(caTransform3D: t), animation: animation)
  }

  /// Still after 0.8 s with no move: the sway's clock runs only then (none while it glides).
  private func waitForStill() {
    stop()
    sway.transform = CATransform3DIdentity
    guard moves else { return }
    let at = movedAt
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
      guard let self, self.movedAt == at, self.superview != nil else { return }
      self.swayTimer = Timer.scheduledTimer(timeInterval: 1.0 / 30, target: self, selector: #selector(self.swayTick), userInfo: nil, repeats: true)
    }
  }

  @objc private func swayTick() {
    let now = Date()
    let amount = max(0, min(1, (now.timeIntervalSince(movedAt) - 0.8) / 0.6))
    let phase = now.timeIntervalSinceReferenceDate * 2 * .pi / 1.8
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    var t = CATransform3DMakeTranslation(0, CGFloat(sin(phase * 0.5 + 1) * 1.2 * amount), 0)
    t = CATransform3DRotate(t, CGFloat(sin(phase) * 4 * amount * .pi / 180), 0, 0, 1)
    sway.transform = t
    CATransaction.commit()
  }
}
