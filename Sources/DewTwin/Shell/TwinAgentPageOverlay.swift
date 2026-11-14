import AppKit
import DewCore

/// What a page shows of the agent driving it (Content/Feedback/AgentPageOverlay.swift's `AgentPageOverlay`, in AppKit),
/// over the page in its card: the marker label at the page's top left where the card's edge has no room for it
/// (`AgentEdgeLabel.room`), Dew Agent's notice beside it, and a question's banner, at the page's top or off a corner of the
/// place it marks (`AgentQuestionPlace`). Nothing here takes the focus or brings Dew forward; only the buttons and the
/// banner take clicks.
@MainActor
final class TwinAgentPageOverlay: NSView {
  private let app: AppState
  let tab: BrowserTab
  private var marker: TwinAgentMarkerLabel?
  private var notice: (any AgentQuestionNoticeView)?
  private var banner: TwinAgentQuestionBanner?
  /// The banner's place: by the marked spot (`true`) or at the page's top.
  private var bannerPointed: Bool?
  /// What the person typed, by question: kept when the banner moves between its two places.
  private var replies: [UUID: String] = [:]
  private var observation: TwinObservation?
  /// The card in the root's (window's) coordinates and its band, for `AgentEdgeLabel.room`.
  private var card: CGRect = .zero
  private var band: CGFloat = 0
  var topInset: CGFloat = 0 { didSet { if topInset != oldValue { needsLayout = true } } }
  /// The page view's frame here.
  var contentFrame: CGRect = .zero { didSet { if contentFrame != oldValue { needsLayout = true } } }

  init(app: AppState, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.refresh(animated: true) })
    refresh(animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Only its parts take clicks; the page under it gets the rest.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  override func removeFromSuperview() {
    observation?.cancel()
    for name in ["marker", "notice", "question"] { clearKeepClear(name) }
    super.removeFromSuperview()
  }

  private var presence: AgentPresence { AgentPresence.shared }

  private func readState() {
    _ = presence.marks[tab.id]
    _ = presence.questions[tab.id]?.id
    _ = presence.pauses[tab.id]
    _ = presence.markersHidden
    _ = presence.titleGaps[tab.id]
    _ = presence.pointedQuestions
    _ = presence.pointings(on: tab.id).count
    _ = app.palette.accent
    _ = app.palette.background
  }

  /// The card's place in the root and its band (the label is on the card's edge when that has room).
  func place(card: CGRect, band: CGFloat) {
    guard card != self.card || band != self.band else { return }
    self.card = card
    self.band = band
    refresh(animated: false)
  }

  /// PaneCards' `agentLabelOnEdge`.
  private var labelOnEdge: Bool {
    guard presence.marks[tab.id] != nil || presence.questions[tab.id]?.isNotice == true else { return false }
    return AgentEdgeLabel.room(for: tab.id, card: card, band: band) != nil
  }

  private func refresh(animated: Bool) {
    let mark = presence.marks[tab.id]
    let question = presence.questions[tab.id]
    let noticeQuestion = question.flatMap { $0.isNotice ? $0 : nil }
    let onEdge = labelOnEdge
    let motion = animated ? AnimationPolicy.app(.easeOut(duration: 0.2)) : nil
    appearance = TwinAgentGlass.appearance(app)
    // The marker: not beside a question (the page is the person's then), beside a notice.
    if let mark, question == nil || noticeQuestion != nil, presence.markersHidden == 0, !onEdge {
      let colour = TwinAgentColour.of(mark.key, mark.colour, else: app.palette.accent)
      if let marker {
        marker.update(mark: mark, colour: colour)
      } else {
        let view = TwinAgentMarkerLabel(app: app, tab: tab, mark: mark, colour: colour)
        E2EViewFramesTwin.tag(view, "agent.marker.page.\(tab.id.uuidString)")
        addSubview(view)
        marker = view
        fadeIn(view, motion: motion, dy: -4)
      }
    } else if let old = marker {
      marker = nil
      clearKeepClear("marker")
      fadeOut(old, motion: motion, dy: -4)
    }
    // Dew Agent's notice, by the marker.
    if let noticeQuestion, !onEdge {
      if notice?.question.id != noticeQuestion.id {
        if let old = notice { fadeOut(old, motion: motion, dy: -4) }
        // Dew Agent's, made by Dew's own build (`ShellExtras.agentNotice`); none without it.
        notice = nil
      }
    } else if let old = notice {
      notice = nil
      clearKeepClear("notice")
      fadeOut(old, motion: motion, dy: -4)
    }
    // A question's banner.
    if let question, noticeQuestion == nil {
      if banner?.question.id != question.id {
        if let old = banner { fadeOut(old, motion: motion, dy: 0) }
        // Answered: what was typed for it goes.
        replies = replies.filter { $0.key == question.id }
        makeBanner(question, motion: motion)
      }
    } else if let old = banner {
      banner = nil
      bannerPointed = nil
      replies = [:]
      clearKeepClear("question")
      fadeOut(old, motion: motion, dy: -(old.frame.maxY))
    }
    needsLayout = true
  }

  private func makeBanner(_ question: AgentPresence.Question, motion: Animation?) {
    let id = question.id
    let view = TwinAgentQuestionBanner(app: app, question: question, reply: replies[id] ?? "") { [weak self] text in
      self?.replies[id] = text
    }
    addSubview(view)
    banner = view
    bannerPointed = nil
    layoutSubtreeIfNeeded()
    layoutBanner()
    let pointed = bannerPointed == true
    fadeIn(view, motion: motion, dy: pointed ? 0 : -(view.frame.maxY))
  }

  private func fadeIn(_ view: NSView, motion: Animation?, dy: CGFloat) {
    view.wantsLayer = true
    guard let layer = view.layer, motion != nil else { return }
    layer.opacity = 0
    TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
    if dy != 0 {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.transform = CATransform3DMakeTranslation(0, dy, 0)
      CATransaction.commit()
      TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: CATransform3DIdentity), animation: motion)
    }
  }

  private func fadeOut(_ view: NSView, motion: Animation?, dy: CGFloat) {
    guard let layer = view.layer, motion != nil else { view.removeFromSuperview(); return }
    CATransaction.begin()
    CATransaction.setCompletionBlock { view.removeFromSuperview() }
    TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
    if dy != 0 {
      TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: CATransform3DMakeTranslation(0, dy, 0)), animation: motion)
    }
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    // The marker and notice: 10 pt in from the left, 10 below the band, 8 apart.
    var x: CGFloat = 10
    let y = topInset + 10
    if let marker {
      let size = marker.fittingSize
      marker.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
      x += size.width + 8
      report("marker", marker.frame)
    }
    if let notice {
      let size = notice.fittingSize(maxWidth: max(0, bounds.width - 10 - x))
      notice.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
      report("notice", notice.frame)
    }
    layoutBanner()
  }

  private func layoutBanner() {
    guard let banner else { return }
    let question = banner.question
    // By the place it marks, off a corner, `AgentQuestionPlace.width` wide; else at the top, 16 pt in, at most 440.
    let pointedSize = banner.fittingSize(width: AgentQuestionPlace.width)
    if let place = AgentQuestionPlace.frame(question, tab: tab.id, banner: pointedSize, contentFrame: contentFrame) {
      banner.pointsOut = true
      banner.frame = CGRect(x: place.midX - pointedSize.width / 2, y: place.midY - pointedSize.height / 2,
                            width: pointedSize.width, height: pointedSize.height)
      bannerPointed = true
    } else {
      banner.pointsOut = presence.pointedQuestions.contains(question.id)
      let width = min(440, max(0, bounds.width - 32))
      let size = banner.fittingSize(width: width)
      banner.frame = CGRect(x: (bounds.width - size.width) / 2, y: topInset + 12, width: size.width, height: size.height)
      bannerPointed = false
    }
    report("question", banner.frame)
  }

  /// `keepsAgentDrawingClear`: where Dew's own things over the page are, for what agents draw there.
  private func report(_ name: String, _ frame: CGRect) {
    if presence.keepClear[tab.id]?[name] != frame { presence.keepClear[tab.id, default: [:]][name] = frame }
    presence.keepClearOwners[tab.id, default: [:]][name] = ownerToken
  }

  private func clearKeepClear(_ name: String) {
    guard presence.keepClearOwners[tab.id]?[name] == ownerToken else { return }
    presence.keepClear[tab.id]?[name] = nil
    presence.keepClearOwners[tab.id]?[name] = nil
  }

  private let ownerToken = UUID()
}

/// The marker's label on each page card's top edge (`AgentEdgeLabels`, in AppKit), over the top bar: in the empty part
/// of the card's title row, short of room the dot and Stop, short of that at the edge's left end; none behind a Peek.
@MainActor
final class TwinAgentEdgeLabels: NSView {
  private let app: AppState
  private var parts: [(tab: UUID, marker: TwinAgentMarkerLabel?, notice: (any AgentQuestionNoticeView)?, frame: CGRect)] = []
  private var observation: TwinObservation?
  private var cards: (main: CGRect, side: CGRect?, band: CGFloat) = (.zero, nil, 0)

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(read: { [weak self] in self?.readState() }, changed: { [weak self] _ in self?.refresh() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  private func readState() {
    let presence = AgentPresence.shared
    for tab in [app.displayedPrimaryTab, app.displayedSecondaryTab].compactMap({ $0 }) {
      _ = presence.marks[tab.id]
      _ = presence.questions[tab.id]?.id
      _ = presence.pauses[tab.id]
      _ = presence.titleGaps[tab.id]
    }
    _ = presence.markersHidden
    _ = ModalLayerTwin.peekShown(app)
    _ = app.palette.accent
  }

  /// The cards (the shell's geometry, window coordinates) and the toolbar band.
  func place(main: CGRect, side: CGRect?, band: CGFloat) {
    guard cards.main != main || cards.side != side || cards.band != band else { return }
    cards = (main, side, band)
    refresh()
  }

  private func refresh() {
    let old = parts
    parts = []
    appearance = TwinAgentGlass.appearance(app)
    if !ModalLayerTwin.peekShown(app) {
      add(app.displayedPrimaryTab, card: cards.main, old: old)
      if let side = cards.side { add(app.displayedSecondaryTab, card: side, old: old) }
    }
    // Gone ones fade out.
    let kept = Set(parts.flatMap { [$0.marker as NSView?, $0.notice as NSView?] }.compactMap { $0.map(ObjectIdentifier.init) })
    for view in old.flatMap({ [$0.marker as NSView?, $0.notice as NSView?] }).compactMap({ $0 }) where !kept.contains(ObjectIdentifier(view)) {
      fade(view, in: false)
    }
  }

  private func add(_ tab: BrowserTab?, card: CGRect, old: [(tab: UUID, marker: TwinAgentMarkerLabel?, notice: (any AgentQuestionNoticeView)?, frame: CGRect)]) {
    let presence = AgentPresence.shared
    guard let tab, presence.markersHidden == 0 else { return }
    let noticeQuestion = presence.questions[tab.id].flatMap { $0.isNotice ? $0 : nil }
    let mark = presence.questions[tab.id] == nil || noticeQuestion != nil ? presence.marks[tab.id] : nil
    guard mark != nil || noticeQuestion != nil, let room = AgentEdgeLabel.room(for: tab.id, card: card, band: cards.band) else { return }
    let previous = old.first { $0.tab == tab.id }
    let roomWidth = room.upperBound - room.lowerBound
    var x = room.lowerBound
    let y = AgentEdgeLabel.top(of: card)
    var marker: TwinAgentMarkerLabel?
    if let mark {
      let colour = TwinAgentColour.of(mark.key, mark.colour, else: app.palette.accent)
      let view = previous?.marker ?? {
        let view = TwinAgentMarkerLabel(app: app, tab: tab, mark: mark, colour: colour, dense: true)
        addSubview(view)
        fade(view, in: true)
        return view
      }()
      view.update(mark: mark, colour: colour)
      // `ViewThatFits`: the name (not beside a notice), then the dot and Stop with Paused, then without it.
      let tries: [(showsName: Bool, showsPaused: Bool)] = (noticeQuestion == nil ? [(true, true)] : []) + [(false, true), (false, false)]
      for (i, t) in tries.enumerated() {
        view.showsName = t.showsName
        view.showsPaused = t.showsPaused
        if view.fittingSize.width <= roomWidth || i == tries.count - 1 { break }
      }
      let width = min(view.fittingSize.width, roomWidth)
      view.frame = CGRect(x: x, y: y, width: width, height: AgentEdgeLabel.height)
      E2EViewFramesTwin.tag(view, "agent.marker.edge.\(tab.id.uuidString)")
      x += width + 6
      marker = view
    }
    var notice: (any AgentQuestionNoticeView)?
    if let noticeQuestion {
      let view: any AgentQuestionNoticeView
      if let kept = previous?.notice, kept.question.id == noticeQuestion.id {
        view = kept
      } else {
        // Dew Agent's, made by Dew's own build (`ShellExtras.agentNotice`); none without it.
        parts.append((tab.id, marker, nil, card))
        return
      }
      let size = view.fittingSize(maxWidth: max(0, room.upperBound - x))
      view.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
      notice = view
    }
    parts.append((tab.id, marker, notice, card))
  }

  private func fade(_ view: NSView, in: Bool) {
    view.wantsLayer = true
    guard let layer = view.layer else { return }
    let motion = AnimationPolicy.app(.easeInOut(duration: 0.35))
    if `in` {
      guard motion != nil else { return }
      layer.opacity = 0
      TwinLayerMotion.set(layer, "opacity", to: 1, animation: motion)
    } else if motion == nil {
      view.removeFromSuperview()
    } else {
      CATransaction.begin()
      CATransaction.setCompletionBlock { view.removeFromSuperview() }
      TwinLayerMotion.set(layer, "opacity", to: 0, animation: motion)
      CATransaction.commit()
    }
  }
}

/// An agent's colour on a page (`AgentPresence.colour(of:_:else:)`): its session's; Dew Agent's purple; else `fallback`.
@MainActor
enum TwinAgentColour {
  static func of(_ key: AgentCallerKey?, _ colour: AgentColour?, else fallback: NSColor) -> NSColor {
    if key == .agent(DewCaller.processKey(.dewAgent)) { return .dewAgent }
    return colour?.color ?? fallback
  }

  /// `AgentBannerButtonStyle.ink`: white on a deep colour, near-black on a light one.
  static func ink(_ colour: AgentColour) -> NSColor {
    func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    let (r, g, b) = colour.rgb
    let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    return 1.05 / (luminance + 0.05) >= 3 ? .white : NSColor.black.withAlphaComponent(0.85)
  }
}

/// The agent's tinted glass under every agent part on a page (`AgentPointGlass`, in AppKit): Liquid Glass in the page
/// rows' corner, the frame colour over it at the glass fill, the agent's colour at 25 % over that, embossed; solid before
/// macOS 26. In the palette's appearance (`onAgentGlass`).
@MainActor
final class TwinAgentGlass: NSView {
  private let palette: Palette
  /// Drawn still (a page's screenshot): solid, no glass.
  private let still: Bool
  var colour: NSColor = .clear { didSet { if colour != oldValue { needsLayout = true } } }
  var cornerRadius: CGFloat = Metrics.tabRowCornerRadius { didSet { if cornerRadius != oldValue { needsLayout = true } } }
  private var glass: NSView?
  private let fill = NSView()
  private let tint = TwinStillLayer()
  private let emboss = TwinEmboss()
  /// Its palette's background (a Magic page's colours): laid out again, the parent setting the same `colour`.
  private var observation: TwinObservation?

  /// A colour equal across appearances (a dynamic one) resolves again in the new one: its setter compares first.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  static func appearance(_ app: AppState) -> NSAppearance? {
    NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
  }

  convenience init(app: AppState) { self.init(palette: app.palette) }

  init(palette: Palette, still: Bool = false) {
    self.palette = palette
    self.still = still
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    if #available(macOS 26, *), LiquidGlass.isAvailable, !still {
      let view = NSGlassEffectView()
      view.contentView = fill
      addSubview(view)
      glass = view
    } else {
      addSubview(fill)
    }
    tint.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    tint.cornerCurve = .continuous
    layer?.addSublayer(tint)
    // Over the glass subview (a sublayer of the view's own layer is drawn under its subviews').
    tint.zPosition = 4
    layer?.insertSublayer(emboss.shadow, at: 0)
    layer?.addSublayer(emboss.light)
    observation = TwinObservation(read: { [weak self] in _ = self?.palette.background }, changed: { [weak self] _ in self?.needsLayout = true })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let background = palette.background.cgColor(in: appearance)
    if #available(macOS 26, *), let glass = glass as? NSGlassEffectView {
      glass.frame = bounds
      glass.cornerRadius = cornerRadius
      fill.layer?.backgroundColor = background
      fill.alphaValue = Palette.glassFillOpacity(dark: dark)
    } else {
      fill.frame = bounds
      fill.layer?.cornerRadius = cornerRadius
      fill.layer?.cornerCurve = .continuous
      fill.layer?.backgroundColor = background
    }
    tint.frame = bounds
    tint.cornerRadius = cornerRadius
    tint.backgroundColor = colour.withAlphaComponent(colour.alphaComponent * 0.25).cgColor
    emboss.update(rect: bounds, cornerRadius: cornerRadius, dark: dark, isOn: true)
    emboss.light.zPosition = 5
  }
}

/// A word that's a button on the agent's glass (Stop, Resume agent): 11–11.5 pt semibold in its colour, the link pointer,
/// Dew's tooltip.
@MainActor
final class TwinAgentWordButton: NSView {
  let label = TwinLabel(labelWithString: "")
  var action: (() -> Void)?
  private var tip: TwinToolTip?

  init(app: AppState, title: String, size: CGFloat, color: NSColor, tip: @escaping () -> String) {
    super.init(frame: .zero)
    label.font = .systemFont(ofSize: size, weight: .semibold)
    label.stringValue = title
    label.textColor = color
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    self.tip = TwinToolTip(on: self, app: app, text: tip)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize {
    let s = label.intrinsicContentSize
    return NSSize(width: ceil(s.width - 4), height: ceil(s.height))
  }

  override func layout() {
    super.layout()
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: -2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }

  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
  override func mouseDown(with event: NSEvent) {}
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
  override func accessibilityPerformPress() -> Bool { action?(); return true }
}

/// "● fix login · Claude Code | Stop" (`AgentMarkerLabel`, in AppKit): on the card's edge (`dense`) or at the page's top
/// left. Paused: a pause sign for the dot, "Paused" after the name and Resume agent after Stop. Only Stop and Resume
/// agent take clicks.
@MainActor
final class TwinAgentMarkerLabel: NSView {
  private let app: AppState
  let tab: BrowserTab
  private(set) var mark: AgentPresence.PageMark
  private var colour: NSColor
  let dense: Bool
  var showsName = true { didSet { if showsName != oldValue { needsLayout = true } } }
  var showsPaused = true { didSet { if showsPaused != oldValue { needsLayout = true } } }
  private let glass: TwinAgentGlass
  private let dot = TwinStillLayer()
  private let name = TwinLabel(labelWithString: "")
  private let pausedText = TwinLabel(labelWithString: "Paused")
  private let dividers = [TwinStillLayer(), TwinStillLayer()]
  private let stop: TwinAgentWordButton
  private let resume: TwinAgentWordButton

  private var paused: Bool { AgentPresence.shared.pauses[tab.id] != nil }
  private var fontSize: CGFloat { dense ? 11 : 11.5 }

  init(app: AppState, tab: BrowserTab, mark: AgentPresence.PageMark, colour: NSColor, dense: Bool = false) {
    self.app = app
    self.tab = tab
    self.mark = mark
    self.colour = colour
    self.dense = dense
    glass = TwinAgentGlass(app: app)
    let size: CGFloat = dense ? 11 : 11.5
    stop = TwinAgentWordButton(app: app, title: "Stop", size: size, color: .alertRed,
                               tip: { "Stop \(mark.label): its next commands are refused until you resume it" })
    resume = TwinAgentWordButton(app: app, title: "Resume agent", size: size, color: colour,
                                 tip: { "Hand this page back to \(mark.label): its next step goes ahead" })
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(glass)
    dot.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(dot)
    dot.zPosition = 10
    for label in [name, pausedText] {
      label.font = .systemFont(ofSize: size, weight: .semibold)
      label.lineBreakMode = .byClipping
      addSubview(label)
    }
    pausedText.setAccessibilityIdentifier("agent.marker.paused")
    for d in dividers {
      d.actions = ["bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(d)
      d.zPosition = 10
    }
    stop.action = { [weak self] in if let self { AgentPresence.shared.stop(self.mark.key) } }
    stop.setAccessibilityIdentifier("agent.marker.stop")
    E2EViewFramesTwin.tag(stop, "agent.marker.stop.\(tab.id.uuidString)")
    resume.action = { [weak self] in if let self { AgentPresence.shared.resumePage(self.tab.id) } }
    resume.setAccessibilityIdentifier("agent.marker.resume")
    E2EViewFramesTwin.tag(resume, "agent.marker.resume.\(tab.id.uuidString)")
    addSubview(stop)
    addSubview(resume)
    setAccessibilityIdentifier("agent.marker")
    E2EViewFramesTwin.tag(self, "agent.marker.\(tab.id.uuidString)")
    update(mark: mark, colour: colour)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Only Stop and Resume agent take clicks.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === stop || hit === resume || hit?.isDescendant(of: stop) == true || hit?.isDescendant(of: resume) == true ? hit : nil
  }

  func update(mark: AgentPresence.PageMark, colour: NSColor) {
    self.mark = mark
    self.colour = colour
    name.stringValue = mark.label
    resume.label.textColor = colour
    needsLayout = true
  }

  /// The pieces in order, with their widths: (dot, name, Paused, divider, Stop, divider, Resume).
  private var pieces: [(view: AnyObject, width: CGFloat)] {
    var out: [(AnyObject, CGFloat)] = [(dot, 7)]
    if showsName { out.append((name, ceil(name.intrinsicContentSize.width - 4))) }
    if paused, showsPaused { out.append((pausedText, ceil(pausedText.intrinsicContentSize.width - 4))) }
    out.append((dividers[0], 1))
    out.append((stop, stop.fittingSize.width))
    if paused {
      out.append((dividers[1], 1))
      out.append((resume, resume.fittingSize.width))
    }
    return out
  }

  private var spacing: CGFloat { dense ? 6 : 7 }
  private var padding: CGFloat { dense ? 9 : 10 }

  override var fittingSize: NSSize {
    let p = pieces
    let width = 2 * padding + p.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(0, p.count - 1))
    let lineHeight = ceil(name.intrinsicContentSize.height)
    return NSSize(width: ceil(width), height: dense ? AgentEdgeLabel.height : lineHeight + 10)
  }

  override func layout() {
    super.layout()
    appearance = TwinAgentGlass.appearance(app)
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    glass.colour = colour
    glass.frame = bounds
    name.isHidden = !showsName
    pausedText.isHidden = !(paused && showsPaused)
    resume.isHidden = !paused
    dividers[1].isHidden = !paused
    name.textColor = .labelColor
    pausedText.textColor = .secondaryLabelColor
    let mid = bounds.height / 2
    var x = padding
    for (piece, width) in pieces {
      if let layer = piece as? CALayer, layer === dot {
        if paused, let image = TwinSymbols.image("pause.fill", pointSize: 8, weight: .bold, color: colour, appearance: appearance, scale: scale) {
          dot.backgroundColor = nil
          dot.cornerRadius = 0
          dot.contents = image.image
          dot.contentsScale = image.scale
          dot.contentsGravity = .center
        } else {
          dot.contents = nil
          dot.backgroundColor = colour.cgColor
          dot.cornerRadius = 3.5
        }
        dot.frame = CGRect(x: x, y: mid - 3.5, width: 7, height: 7)
      } else if let layer = piece as? CALayer {
        let h: CGFloat = dense ? 10 : 12
        layer.backgroundColor = NSColor.labelColor.withAlphaComponent(0.15).cgColor(in: appearance)
        layer.frame = CGRect(x: x, y: mid - h / 2, width: 1, height: h)
      } else if let label = piece as? NSTextField {
        let h = ceil(label.intrinsicContentSize.height)
        label.frame = CGRect(x: x - 2, y: mid - h / 2, width: width + 4, height: h)
      } else if let button = piece as? NSView {
        let h = ceil(button.fittingSize.height)
        button.frame = CGRect(x: x, y: mid - h / 2, width: width, height: h)
      }
      x += width + spacing
    }
  }
}

/// The question on the page, on the agent's glass (`AgentQuestionBanner`, in AppKit): "✋ <who> needs you", the message
/// (scrolling past 240 pt), a reply field if asked for, and Skip / Done (Skip alone for a page's permission question);
/// ↩ is Done and esc Skip unless the person is typing in the page or a field. Skip answers "Can't".
@MainActor
final class TwinAgentQuestionBanner: NSView, NSTextFieldDelegate {
  private let app: AppState
  let question: AgentPresence.Question
  /// It marks a place on the page (`--point`): VoiceOver's hint.
  var pointsOut = false { didSet { setAccessibilityHelp(pointsOut ? "\(question.label) marked the place on the page" : "") } }
  private let glass: TwinAgentGlass
  private let hand = TwinStillLayer()
  private let header = TwinLabel(labelWithString: "")
  private let message = TwinWrapLabel(wrappingLabelWithString: "")
  private let scroll = NSScrollView()
  private let reply: NSTextField?
  private var buttons: [TwinAgentBannerButton] = []
  private var keyMonitor: Any?
  private let replied: (String) -> Void
  static let messageMaxHeight: CGFloat = 240
  private static let messageFont = NSFont.systemFont(ofSize: 15, weight: .semibold)

  private var colour: NSColor { TwinAgentColour.of(question.key, question.colour, else: app.palette.accent) }
  private var ink: NSColor {
    if question.key == .agent(DewCaller.processKey(.dewAgent)) { return .white }
    return question.colour.map(TwinAgentColour.ink) ?? app.palette.background
  }

  init(app: AppState, question: AgentPresence.Question, reply text: String, replied: @escaping (String) -> Void) {
    self.app = app
    self.question = question
    self.replied = replied
    glass = TwinAgentGlass(app: app)
    reply = question.allowsReply ? NSTextField(string: text) : nil
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(glass)
    layer?.addSublayer(hand)
    hand.zPosition = 10
    header.font = .systemFont(ofSize: 12, weight: .semibold)
    header.stringValue = "\(question.label) needs you"
    header.lineBreakMode = .byTruncatingTail
    addSubview(header)
    message.font = Self.messageFont
    message.stringValue = question.message
    message.isSelectable = false
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = TwinSettingsPage.Flipped()
    scroll.documentView?.addSubview(message)
    addSubview(scroll)
    E2EViewFramesTwin.tag(scroll, "agent.question.message")
    if let reply {
      reply.placeholderString = "Reply (optional)"
      reply.bezelStyle = .roundedBezel
      reply.font = .systemFont(ofSize: 13)
      reply.delegate = self
      reply.setAccessibilityIdentifier("agent.question.reply")
      E2EViewFramesTwin.tag(reply, "agent.question.reply")
      addSubview(reply)
    }
    // Skip first, Done at the end, as on Dew's cards.
    let skip = TwinAgentBannerButton(app: app, title: "Skip", main: false, tip: "Skip", shortcut: ["esc"]) { [weak self] in self?.answer(main: false) }
    skip.setAccessibilityIdentifier("agent.question.cant")
    E2EViewFramesTwin.tag(skip, "agent.question.cant")
    buttons.append(skip)
    if !question.forPrompt {
      let done = TwinAgentBannerButton(app: app, title: "Done", main: true, tip: "Done", shortcut: ["return"]) { [weak self] in self?.answer(main: true) }
      done.setAccessibilityIdentifier("agent.question.done")
      E2EViewFramesTwin.tag(done, "agent.question.done")
      buttons.append(done)
    }
    buttons.forEach(addSubview)
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityIdentifier("agent.question")
    E2EViewFramesTwin.tag(self, "agent.question")
    if AgentQuestionBannerAnnounced.ids.insert(question.id).inserted {
      AgentAskCard.announce("\(question.label) needs you: \(question.message)")
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
      keyMonitor = nil
    } else if keyMonitor == nil {
      keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, self.key(event) else { return event }
        return nil
      }
    }
  }

  /// ↩ and esc in its window, unless the person is typing in the page or a field.
  private func key(_ event: NSEvent) -> Bool {
    guard let window, event.window === window, !AgentAskCard.personIsTyping(in: window),
          event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function]).isEmpty else { return false }
    switch event.keyCode {
    case 36, 76:
      guard !question.forPrompt else { return false }
      answer(main: true)
      return true
    case 53:
      answer(main: false)
      return true
    default:
      return false
    }
  }

  func controlTextDidChange(_ obj: Notification) { replied(reply?.stringValue ?? "") }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    if selector == #selector(NSResponder.insertNewline(_:)) { press(main: true); return true }
    if selector == #selector(NSResponder.cancelOperation(_:)) { press(main: false); return true }
    return false
  }

  private func press(main: Bool) {
    if main, question.forPrompt { return }
    answer(main: main)
  }

  private func answer(main: Bool) {
    let text = question.allowsReply ? (reply?.stringValue ?? "") : nil
    AgentPresence.shared.resolve(question.id, main ? .done(text) : .cant(text))
  }

  private func messageHeight(width: CGFloat) -> CGFloat {
    AgentPointingText.height(question.message, Self.messageFont, width: width, lines: 1000)
  }

  /// Its size at `width`: 16 pt in, the header, 10, the message, (10, the field,) 10, the buttons' row.
  func fittingSize(width: CGFloat) -> NSSize {
    let inner = max(0, width - 32)
    let headerH = ceil(header.intrinsicContentSize.height)
    let messageH = min(messageHeight(width: inner), Self.messageMaxHeight)
    let replyH = reply.map { ceil($0.intrinsicContentSize.height) + 10 } ?? 0
    return NSSize(width: width, height: 16 + headerH + 10 + messageH + replyH + 10 + TwinAgentBannerButton.height + 16)
  }

  override func layout() {
    super.layout()
    appearance = TwinAgentGlass.appearance(app)
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    glass.colour = colour
    glass.frame = bounds
    let inner = max(0, bounds.width - 32)
    var y: CGFloat = 16
    let headerH = ceil(header.intrinsicContentSize.height)
    var x: CGFloat = 16
    if let image = TwinSymbols.image("hand.raised.fill", pointSize: 12, weight: .semibold, color: colour, appearance: appearance, scale: scale) {
      hand.contents = image.image
      hand.contentsScale = image.scale
      hand.frame = CGRect(x: x, y: y + (headerH - image.size.height) / 2, width: image.size.width, height: image.size.height)
      x += image.size.width + 7
    }
    header.textColor = .secondaryLabelColor
    header.frame = CGRect(x: x - 2, y: y, width: max(0, bounds.width - 16 - x + 4), height: headerH)
    y += headerH + 10
    let full = messageHeight(width: inner)
    let shown = min(full, Self.messageMaxHeight)
    message.textColor = .labelColor
    message.preferredMaxLayoutWidth = inner
    scroll.frame = CGRect(x: 16 - 2, y: y, width: inner + 4, height: shown)
    scroll.documentView?.frame = CGRect(x: 0, y: 0, width: inner + 4, height: full)
    message.frame = CGRect(x: 0, y: 0, width: inner + 4, height: full)
    scroll.hasVerticalScroller = full > Self.messageMaxHeight
    y += shown + 10
    if let reply {
      let h = ceil(reply.intrinsicContentSize.height)
      reply.frame = CGRect(x: 16, y: y, width: inner, height: h)
      y += h + 10
    }
    var right = bounds.width - 16
    for button in buttons.reversed() {
      let w = button.fittingSize.width
      right -= w
      button.colour = colour
      button.ink = ink
      button.frame = CGRect(x: right, y: y, width: w, height: TwinAgentBannerButton.height)
      right -= 8
    }
  }
}

/// Questions VoiceOver has read out: once each, though the banner is made again when it moves.
@MainActor
enum AgentQuestionBannerAnnounced {
  static var ids = Set<UUID>()
}

/// The banner's buttons (`AgentBannerButtonStyle`, in AppKit): 28 pt tall, 7 pt corners, 13 pt semibold, 13 pt in; Done
/// solid in the agent's colour (92 %, all of it under the pointer), Skip a quiet chip (primary at 8 %, 12 % under the
/// pointer); pressed, 97 %.
@MainActor
final class TwinAgentBannerButton: NSView {
  static let height: CGFloat = 28
  private let main: Bool
  private let label = TwinLabel(labelWithString: "")
  private let fill = TwinStillLayer()
  private let action: () -> Void
  private var hovering = false
  private var pressed = false
  private var tracking: NSTrackingArea?
  private var tip: TwinToolTip?
  var colour: NSColor = .controlAccentColor { didSet { if colour != oldValue { needsLayout = true } } }
  var ink: NSColor = .white { didSet { if ink != oldValue { needsLayout = true } } }

  /// A colour equal across appearances (a dynamic one) resolves again in the new one: its setter compares first.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  init(app: AppState, title: String, main: Bool, tip: String, shortcut: [String], action: @escaping () -> Void) {
    self.main = main
    self.action = action
    super.init(frame: .zero)
    wantsLayer = true
    fill.cornerRadius = 7
    fill.cornerCurve = .continuous
    fill.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull()]
    layer?.addSublayer(fill)
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.stringValue = title
    addSubview(label)
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel(title)
    self.tip = TwinToolTip(on: self, app: app, text: { tip }, shortcut: { shortcut })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override var fittingSize: NSSize { NSSize(width: ceil(label.intrinsicContentSize.width - 4) + 26, height: Self.height) }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    fill.frame = bounds
    fill.backgroundColor = main ? colour.withAlphaComponent(hovering ? 1 : 0.92).cgColor
      : NSColor.labelColor.withAlphaComponent(hovering ? 0.12 : 0.08).cgColor(in: appearance)
    label.textColor = main ? ink : NSColor.labelColor.withAlphaComponent(0.8)
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

  private func setPressed(_ on: Bool) {
    pressed = on
    guard let layer else { return }
    let scale: CGFloat = on ? 0.97 : 1
    let t = CATransform3DTranslate(CATransform3DMakeScale(scale, scale, 1), bounds.width * (1 - scale) / (2 * scale), bounds.height * (1 - scale) / (2 * scale), 0)
    TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: t), animation: AnimationPolicy.app(.interactiveSpring()))
  }

  override func mouseDown(with event: NSEvent) { setPressed(true) }
  override func mouseUp(with event: NSEvent) {
    setPressed(false)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
  }
  override func accessibilityPerformPress() -> Bool { action(); return true }
}
