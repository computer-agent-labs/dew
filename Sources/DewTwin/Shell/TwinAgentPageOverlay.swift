import AppKit
import DewCore

/// What a page's agent parts show of the agents' state (marks, questions, pauses, title gaps), read in an observation
/// (outside layout) and compared as a whole: `place` (the root's layout pass) and `layout()` read only this.
struct TwinAgentPageMarks: Equatable {
  var mark: AgentPresence.PageMark?
  var questionID: UUID?
  var questionIsNotice = false
  var paused = false
  var titleGap: ClosedRange<CGFloat>?

  init() {}

  @MainActor init(_ tabID: UUID) {
    let presence = AgentPresence.shared
    mark = presence.marks[tabID]
    let question = presence.questions[tabID]
    questionID = question?.id
    questionIsNotice = question?.isNotice == true
    paused = presence.pauses[tabID] != nil
    // Only with an agent's mark or Dew Agent's notice on the page, as today's (PaneCards' `agentLabelOnEdge`): the room is
    // only asked for then, and the title's gap moves with every focus flip and title change, which re-ran both
    // observations for nothing.
    if mark != nil || questionIsNotice { titleGap = presence.titleGaps[tabID] }
  }

  /// The marker: not beside a question (the page is the person's then), beside a notice.
  var shownMark: AgentPresence.PageMark? { questionID == nil || questionIsNotice ? mark : nil }

  /// `AgentEdgeLabel.room` from what was read.
  @MainActor func room(for tabID: UUID, card: CGRect, band: CGFloat) -> ClosedRange<CGFloat>? {
    AgentEdgeLabel.room(for: tabID, card: card, band: band, paused: paused, titleGap: titleGap)
  }
}

/// The palette's colours the agent's parts draw with, read in an observation (outside layout).
struct TwinAgentLook: Equatable {
  var accent: NSColor = .controlAccentColor
  var background: NSColor = .windowBackgroundColor
  var dark = false

  init() {}

  @MainActor init(_ palette: Palette) {
    accent = palette.accent
    background = palette.background
    dark = palette.resolvedColorScheme == .dark
  }

  /// `onAgentGlass`: the parts are drawn in the palette's appearance.
  @MainActor var appearance: NSAppearance? { NSAppearance(named: dark ? .darkAqua : .aqua) }
}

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

  /// What it shows, read in its observation (port rule 1: `place` runs in the root's layout pass and `layout()` after it,
  /// and both read only this).
  struct Shown: Equatable {
    var marks = TwinAgentPageMarks()
    var markersHidden = 0
    /// The question marks a place on the page (`pointedQuestions`), and that place once the page said where it is.
    var questionPointed = false
    var questionPointing: AgentPresence.PointingBook.Entry?
    var look = TwinAgentLook()
  }

  private var shown = Shown()
  /// The page's question (not comparable: `shown.marks.questionID` says when it's another).
  private var question: AgentPresence.Question?

  init(app: AppState, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(value: { [weak self] in self?.read() ?? Shown() }, changed: { [weak self] _ in
      guard let self else { return }
      self.take()
      self.refresh(animated: true)
    })
    take()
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

  private func read() -> Shown {
    let presence = AgentPresence.shared
    var s = Shown()
    s.marks = TwinAgentPageMarks(tab.id)
    s.markersHidden = presence.markersHidden
    if let id = s.marks.questionID { s.questionPointed = presence.pointedQuestions.contains(id) }
    s.questionPointing = AgentQuestionPlace.pointing(on: tab.id)
    s.look = TwinAgentLook(app.palette)
    return s
  }

  private func take() {
    shown = read()
    question = AgentPresence.shared.questions[tab.id]
  }

  /// The card's place in the root and its band (the label is on the card's edge when that has room). In the root's layout
  /// pass: reads only what's stored.
  func place(card: CGRect, band: CGFloat) {
    guard card != self.card || band != self.band else { return }
    self.card = card
    self.band = band
    refresh(animated: false)
  }

  /// PaneCards' `agentLabelOnEdge`.
  private var labelOnEdge: Bool {
    guard shown.marks.mark != nil || shown.marks.questionIsNotice else { return false }
    return shown.marks.room(for: tab.id, card: card, band: band) != nil
  }

  /// Shows what's stored (`shown`, `question`): from its observation, and from `place` in the root's layout pass.
  private func refresh(animated: Bool) {
    let marks = shown.marks
    let look = shown.look
    let noticeQuestion = question.flatMap { $0.isNotice ? $0 : nil }
    let onEdge = labelOnEdge
    let motion = animated ? AnimationPolicy.app(.easeOut(duration: 0.2)) : nil
    appearance = look.appearance
    // The marker: not beside a question (the page is the person's then), beside a notice.
    if let mark = marks.shownMark, shown.markersHidden == 0, !onEdge {
      let colour = TwinAgentColour.of(mark.key, mark.colour, else: look.accent)
      if let marker {
        marker.update(mark: mark, colour: colour, paused: marks.paused, look: look)
      } else {
        let view = TwinAgentMarkerLabel(app: app, tabID: tab.id, mark: mark, colour: colour, paused: marks.paused, look: look)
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
        // Dew Agent's, made by Dew's own build (`ShellExtras.agentNotice`).
        if let view = AppExtras.shell?.agentNotice(app: app, question: noticeQuestion, dense: false, look: look) {
          addSubview(view)
          notice = view
          fadeIn(view, motion: motion, dy: -4)
        } else {
          notice = nil
        }
      } else {
        notice?.look = look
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
      } else {
        banner?.look = look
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
    let view = TwinAgentQuestionBanner(app: app, question: question, reply: replies[id] ?? "", look: shown.look) { [weak self] text in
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
    // By the place it marks, off a corner, `AgentQuestionPlace.width` wide; else at the top, 16 pt in, at most 440.
    let pointedSize = banner.fittingSize(width: AgentQuestionPlace.width)
    if let place = AgentQuestionPlace.frame(pointing: shown.questionPointing, banner: pointedSize, contentFrame: contentFrame) {
      banner.pointsOut = true
      banner.frame = CGRect(x: place.midX - pointedSize.width / 2, y: place.midY - pointedSize.height / 2,
                            width: pointedSize.width, height: pointedSize.height)
      bannerPointed = true
    } else {
      banner.pointsOut = shown.questionPointed
      let width = min(440, max(0, bounds.width - 32))
      let size = banner.fittingSize(width: width)
      // Centred on a whole pixel, a half going right, as SwiftUI places it (measured: 533.5 for today's 534).
      banner.frame = CGRect(x: TwinPixel.round((bounds.width - size.width) / 2, scale: window?.backingScaleFactor ?? 2), y: topInset + 12,
                            width: size.width, height: size.height)
      bannerPointed = false
    }
    report("question", banner.frame)
  }

  // MARK: Keeping agents' drawing clear

  /// `keepsAgentDrawingClear`: where Dew's own things over the page are, for what agents draw there. Reported from layout
  /// and written to the agents' state just after it (`publishKeepClear`): a write in a layout pass reads what it writes,
  /// and the observations it wakes would wait for the next turn.
  private func report(_ name: String, _ frame: CGRect) {
    if published[name] == frame { pending.removeValue(forKey: name) } else { pending.updateValue(frame, forKey: name) }
    publishKeepClear()
  }

  private func clearKeepClear(_ name: String) {
    if published[name] == nil { pending.removeValue(forKey: name) } else { pending.updateValue(nil, forKey: name) }
    publishKeepClear()
  }

  /// What it last wrote to `AgentPresence.keepClear`, and what it's still to write (nil: take its place back).
  private var published: [String: CGRect] = [:]
  private var pending: [String: CGRect?] = [:]
  private var publishQueued = false

  private func publishKeepClear() {
    guard !pending.isEmpty, !publishQueued else { return }
    publishQueued = true
    // Holds the overlay for that turn: one that left its card still takes its places back.
    DispatchQueue.main.async { [self] in
      MainActor.assumeIsolated {
        publishQueued = false
        let presence = AgentPresence.shared
        let tabID = tab.id
        for (name, frame) in pending {
          if let frame {
            if presence.keepClear[tabID]?[name] != frame { presence.keepClear[tabID, default: [:]][name] = frame }
            presence.keepClearOwners[tabID, default: [:]][name] = ownerToken
            published[name] = frame
          } else {
            if presence.keepClearOwners[tabID]?[name] == ownerToken {
              presence.keepClear[tabID]?[name] = nil
              presence.keepClearOwners[tabID]?[name] = nil
            }
            published[name] = nil
          }
        }
        pending = [:]
      }
    }
  }

  private let ownerToken = UUID()
}

/// The marker's label on each page card's top edge (`AgentEdgeLabels`, in AppKit), over the top bar: in the empty part
/// of the card's title row, short of room the dot and Stop, short of that at the edge's left end; none behind a Peek.
/// A label comes and goes at once, as today's `.transition(.opacity)` with no animation of its own: it fades only under
/// the change's animation (an animated write, a shell motion moving the cards).
@MainActor
final class TwinAgentEdgeLabels: NSView {
  private let app: AppState
  private var parts: [(tab: UUID, marker: TwinAgentMarkerLabel?, notice: (any AgentQuestionNoticeView)?, frame: CGRect)] = []
  private var observation: TwinObservation?
  private var cards: (main: CGRect, side: CGRect?, band: CGFloat) = (.zero, nil, 0)

  /// What the labels show, read in its observation: `place` (the root's layout pass) reads only this (port rule 1).
  struct Shown: Equatable {
    var main: Page?
    var side: Page?
    var markersHidden = 0
    var peek = false
    var look = TwinAgentLook()
  }

  struct Page: Equatable {
    var tab: UUID
    var marks: TwinAgentPageMarks
  }

  private var shown = Shown()
  /// The pages' questions, by page (not comparable: `Page.marks.questionID` says when one is another).
  private var questions: [UUID: AgentPresence.Question] = [:]

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    observation = TwinObservation(value: { [weak self] in self?.read() ?? Shown() }, changed: { [weak self] motion in
      guard let self else { return }
      self.take()
      self.refresh(motion: motion)
    })
    take()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }

  private func read() -> Shown {
    var s = Shown()
    s.main = app.displayedPrimaryTab.map { Page(tab: $0.id, marks: TwinAgentPageMarks($0.id)) }
    s.side = app.displayedSecondaryTab.map { Page(tab: $0.id, marks: TwinAgentPageMarks($0.id)) }
    s.markersHidden = AgentPresence.shared.markersHidden
    s.peek = ModalLayerTwin.peekShown(app)
    s.look = TwinAgentLook(app.palette)
    return s
  }

  private func take() {
    shown = read()
    let presence = AgentPresence.shared
    questions = [:]
    for page in [shown.main, shown.side].compactMap({ $0 }) { questions[page.tab] = presence.questions[page.tab] }
  }

  /// The cards (the shell's geometry, window coordinates) and the toolbar band, under the shell's motion. In the root's
  /// layout pass: reads only what's stored.
  func place(main: CGRect, side: CGRect?, band: CGFloat, motion: Animation? = nil) {
    guard cards.main != main || cards.side != side || cards.band != band else { return }
    cards = (main, side, band)
    refresh(motion: motion)
  }

  private func refresh(motion: Animation?) {
    let old = parts
    parts = []
    appearance = shown.look.appearance
    if !shown.peek {
      add(shown.main, card: cards.main, old: old, motion: motion)
      if let side = cards.side { add(shown.side, card: side, old: old, motion: motion) }
    }
    // Gone ones go (fading under an animation).
    let kept = Set(parts.flatMap { [$0.marker as NSView?, $0.notice as NSView?] }.compactMap { $0.map(ObjectIdentifier.init) })
    for view in old.flatMap({ [$0.marker as NSView?, $0.notice as NSView?] }).compactMap({ $0 }) where !kept.contains(ObjectIdentifier(view)) {
      fade(view, in: false, motion: motion)
    }
  }

  private func add(_ page: Page?, card: CGRect, old: [(tab: UUID, marker: TwinAgentMarkerLabel?, notice: (any AgentQuestionNoticeView)?, frame: CGRect)],
                   motion: Animation?) {
    guard let page, shown.markersHidden == 0 else { return }
    let tabID = page.tab
    let marks = page.marks
    let look = shown.look
    let noticeQuestion = marks.questionIsNotice ? questions[tabID] : nil
    let mark = marks.shownMark
    guard mark != nil || noticeQuestion != nil, let room = marks.room(for: tabID, card: card, band: cards.band) else { return }
    let previous = old.first { $0.tab == tabID }
    let roomWidth = room.upperBound - room.lowerBound
    var x = room.lowerBound
    let y = AgentEdgeLabel.top(of: card)
    var marker: TwinAgentMarkerLabel?
    if let mark {
      let colour = TwinAgentColour.of(mark.key, mark.colour, else: look.accent)
      let view = previous?.marker ?? {
        let view = TwinAgentMarkerLabel(app: app, tabID: tabID, mark: mark, colour: colour, paused: marks.paused, look: look, dense: true)
        addSubview(view)
        fade(view, in: true, motion: motion)
        return view
      }()
      view.update(mark: mark, colour: colour, paused: marks.paused, look: look)
      // `ViewThatFits`: the name (not beside a notice), then the dot and Stop with Paused, then without it.
      let tries: [(showsName: Bool, showsPaused: Bool)] = (noticeQuestion == nil ? [(true, true)] : []) + [(false, true), (false, false)]
      for (i, t) in tries.enumerated() {
        view.showsName = t.showsName
        view.showsPaused = t.showsPaused
        if view.fittingSize.width <= roomWidth || i == tries.count - 1 { break }
      }
      let width = min(view.fittingSize.width, roomWidth)
      view.frame = CGRect(x: x, y: y, width: width, height: AgentEdgeLabel.height)
      E2EViewFramesTwin.tag(view, "agent.marker.edge.\(tabID.uuidString)")
      x += width + 6
      marker = view
    }
    var notice: (any AgentQuestionNoticeView)?
    if let noticeQuestion {
      let view: any AgentQuestionNoticeView
      if let kept = previous?.notice, kept.question.id == noticeQuestion.id {
        view = kept
        view.look = look
      } else if let made = AppExtras.shell?.agentNotice(app: app, question: noticeQuestion, dense: true, look: look) {
        // Dew Agent's, made by Dew's own build (`ShellExtras.agentNotice`).
        view = made
        addSubview(view)
        fade(view, in: true, motion: motion)
      } else {
        parts.append((tabID, marker, nil, card))
        return
      }
      let size = view.fittingSize(maxWidth: max(0, room.upperBound - x))
      view.frame = CGRect(x: x, y: y, width: size.width, height: size.height)
      notice = view
    }
    parts.append((tabID, marker, notice, card))
  }

  /// `.transition(.opacity)` under `motion`; with none it shows or goes at once.
  private func fade(_ view: NSView, in: Bool, motion: Animation?) {
    view.wantsLayer = true
    guard let layer = view.layer else { if !`in` { view.removeFromSuperview() }; return }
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
    if let key, DewCaller.isDewAgent(key) { return .dewAgent }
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
  private let fill = TwinGlassFillView()
  private let tint = TwinStillLayer()
  private let emboss = TwinEmboss()
  /// Its palette's background (a Magic page's colours), read in its observation: `layout()` reads only this.
  private var background: NSColor
  private var observation: TwinObservation?

  /// A colour equal across appearances (a dynamic one) resolves again in the new one: its setter compares first.
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  convenience init(app: AppState) { self.init(palette: app.palette) }

  init(palette: Palette, still: Bool = false) {
    self.palette = palette
    self.still = still
    background = palette.background
    super.init(frame: .zero)
    wantsLayer = true
    fill.wantsLayer = true
    if #available(macOS 26, *), LiquidGlass.isAvailable, !still {
      let view = TwinGlassView()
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
    observation = TwinObservation(value: { [weak self] in self?.palette.background }, changed: { [weak self] _ in
      guard let self else { return }
      self.background = self.palette.background
      self.needsLayout = true
    })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let background = background.cgColor(in: appearance)
    if #available(macOS 26, *), let glass = glass as? TwinGlassView {
      glass.frame = bounds
      glass.cornerRadius = cornerRadius
      // The opacity in the colour, as today's `FrameGlass`.
      fill.layer?.backgroundColor = background.copy(alpha: (background.alpha) * Palette.glassFillOpacity(dark: dark))
      fill.alphaValue = 1
    } else {
      fill.frame = bounds
      fill.layer?.cornerRadius = cornerRadius
      fill.layer?.cornerCurve = .continuous
      fill.layer?.backgroundColor = background
    }
    tint.frame = bounds
    tint.cornerRadius = cornerRadius
    tint.backgroundColor = colour.withAlphaComponent(colour.alphaComponent * 0.25).cgColor(in: appearance)
    emboss.update(rect: bounds, cornerRadius: cornerRadius, dark: dark, isOn: true)
    emboss.light.zPosition = 5
  }
}

/// A word that's a button on the agent's glass (Stop, Resume agent): 11–11.5 pt semibold in its colour, the link pointer,
/// Dew's tooltip.
@MainActor
final class TwinAgentWordButton: NSView {
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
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
  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) {}
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
  }
  override func accessibilityPerformPress() -> Bool { action?(); return true }
  /// A button to VoiceOver, named by its words: its label isn't a text of its own (today's `Button`).
  override func accessibilityChildren() -> [Any]? { TwinAccessibility.withoutTexts(super.accessibilityChildren() ?? []) }
}

/// "● fix login · Claude Code | Stop" (`AgentMarkerLabel`, in AppKit): on the card's edge (`dense`) or at the page's top
/// left. Paused: a pause sign for the dot, "Paused" after the name and Resume agent after Stop. Only Stop and Resume
/// agent take clicks.
@MainActor
final class TwinAgentMarkerLabel: NSView {
  private let app: AppState
  let tabID: UUID
  private(set) var mark: AgentPresence.PageMark
  private var colour: NSColor
  /// The page is paused (the person has it) and the palette's look, from its overlay's observation.
  private var paused: Bool
  private var look: TwinAgentLook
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

  private var fontSize: CGFloat { dense ? 11 : 11.5 }

  init(app: AppState, tabID: UUID, mark: AgentPresence.PageMark, colour: NSColor, paused: Bool, look: TwinAgentLook,
       dense: Bool = false) {
    self.app = app
    self.tabID = tabID
    self.mark = mark
    self.colour = colour
    self.paused = paused
    self.look = look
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
    TwinAccessibility.setIdentifier("agent.marker.paused", on: pausedText)
    for d in dividers {
      d.actions = ["bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(d)
      d.zPosition = 10
    }
    stop.action = { [weak self] in if let self { AgentPresence.shared.stop(self.mark.key) } }
    stop.setAccessibilityIdentifier("agent.marker.stop")
    E2EViewFramesTwin.tag(stop, "agent.marker.stop.\(tabID.uuidString)")
    resume.action = { [weak self] in if let self { AgentPresence.shared.resumePage(self.tabID) } }
    resume.setAccessibilityIdentifier("agent.marker.resume")
    E2EViewFramesTwin.tag(resume, "agent.marker.resume.\(tabID.uuidString)")
    addSubview(stop)
    addSubview(resume)
    setAccessibilityIdentifier("agent.marker")
    E2EViewFramesTwin.tag(self, "agent.marker.\(tabID.uuidString)")
    name.stringValue = mark.label
    resume.label.textColor = colour
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Only Stop and Resume agent take clicks.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === stop || hit === resume || hit?.isDescendant(of: stop) == true || hit?.isDescendant(of: resume) == true ? hit : nil
  }

  /// The pause glyph (a layer) to VoiceOver while paused, made once (today's `Image(systemName: "pause.fill")`; the dot is
  /// a shape, no element).
  private var pauseElement: NSAccessibilityElement?

  /// Today's label sets `agent.marker` on its `HStack`, which isn't an element: each element in it carries the id, over
  /// `agent.marker.paused` / `.stop` / `.resume` (`TwinAccessibility.identified`).
  override func accessibilityChildren() -> [Any]? {
    var children = TwinAccessibility.unignored(super.accessibilityChildren() ?? [])
    if paused, !dot.frame.isEmpty,
       let element = TwinAccessibility.iconElement(.symbol("pause.fill"), parent: self, frame: dot.frame, reuse: pauseElement) {
      pauseElement = element
      children.insert(element, at: 0)
    }
    return TwinAccessibility.identified(accessibilityIdentifier(), children)
  }

  func update(mark: AgentPresence.PageMark, colour: NSColor, paused: Bool, look: TwinAgentLook) {
    guard mark != self.mark || colour != self.colour || paused != self.paused || look != self.look else { return }
    self.mark = mark
    self.colour = colour
    self.paused = paused
    self.look = look
    if name.stringValue != mark.label { name.stringValue = mark.label }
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
    appearance = look.appearance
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
          image.apply(to: dot)
          dot.contentsGravity = .center
        } else {
          TwinSymbols.clear(dot); dot.contents = nil
          dot.backgroundColor = colour.cgColor(in: appearance)
          dot.cornerRadius = 3.5
        }
        dot.frame = CGRect(x: x, y: mid - 3.5, width: 7, height: 7)
      } else if let layer = piece as? CALayer {
        let h: CGFloat = dense ? 10 : 12
        layer.backgroundColor = NSColor.labelColor.opacity(0.15).cgColor(in: appearance)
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
/// (scrolling past 240 pt), a reply field if asked for (and under it, 10 pt down, why the reply can't be taken as typed:
/// 12 pt red), and Skip / Done (Skip alone for a page's permission question); ↩ is Done and esc Skip unless the person is
/// typing in the page or a field. Skip answers "Can't".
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
  /// The reply field's fill (a native field on the agent's glass): a view between the glass and the field. As a sublayer
  /// of this view it went under the glass (a subview, whose layer AppKit keeps in the subviews' order among this view's
  /// sublayers): the field had no fill or edge.
  private let replyFill = NSView()
  /// Why the reply can't be taken as typed (too long for its thread's synced record).
  private let problemLabel = TwinWrapLabel(wrappingLabelWithString: "")
  private var problem: String? {
    didSet {
      guard problem != oldValue else { return }
      problemLabel.stringValue = problem ?? ""
      problemLabel.isHidden = problem == nil
      needsLayout = true
      superview?.needsLayout = true
    }
  }
  private var buttons: [TwinAgentBannerButton] = []
  private var keyMonitor: Any?
  private let replied: (String) -> Void
  /// The palette's look, from its overlay's observation: `layout()` reads only this.
  var look: TwinAgentLook { didSet { if look != oldValue { needsLayout = true } } }
  static let messageMaxHeight: CGFloat = 240
  /// One semibold line on the card (who needs you is its header): the message in the body's medium weight (main d232ae139).
  private static let messageFont = NSFont.systemFont(ofSize: 14, weight: .medium)

  private var colour: NSColor { TwinAgentColour.of(question.key, question.colour, else: look.accent) }
  private var ink: NSColor {
    if DewCaller.isDewAgent(question.key) { return .white }
    return question.colour.map(TwinAgentColour.ink) ?? look.background
  }

  init(app: AppState, question: AgentPresence.Question, reply text: String, look: TwinAgentLook,
       replied: @escaping (String) -> Void) {
    self.app = app
    self.question = question
    self.look = look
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
      // A native field on the agent's glass, filled as Skip is, not a web form's bordered box (main d232ae139): plain, 9 pt
      // in, 28 pt tall, on white at 75 % (black at 30 % in dark), r7.
      reply.isBezeled = false
      reply.drawsBackground = false
      reply.focusRingType = .none
      reply.font = .systemFont(ofSize: 13)
      replyFill.wantsLayer = true
      replyFill.layer?.cornerRadius = 7
      replyFill.layer?.cornerCurve = .continuous
      addSubview(replyFill)
      reply.delegate = self
      TwinAccessibility.setIdentifier("agent.question.reply", on: reply)
      E2EViewFramesTwin.tag(reply, "agent.question.reply")
      addSubview(reply)
      problemLabel.font = .systemFont(ofSize: 12)
      problemLabel.textColor = .systemRed
      problemLabel.isSelectable = false
      problemLabel.isHidden = true
      TwinAccessibility.setIdentifier("agent.question.problem", on: problemLabel)
      addSubview(problemLabel)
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
    // Any key but ↩, keypad Enter and esc is never the card's: it goes on before the window and the typing walk up the
    // first responder's views (`DEW_KEY_PATH_FULL=1`: after them, as before).
    if !KeyPathSwitch.full, ![36, 76, 53].contains(event.keyCode) { return false }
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

  func controlTextDidChange(_ obj: Notification) {
    problem = nil
    replied(reply?.stringValue ?? "")
  }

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
    // The person's alone (`answerByPerson`): another agent's delivered click or key is refused, the question stays up.
    // Too long for its thread's synced record: the banner stays, with what to do under the field.
    problem = AgentPresence.shared.answerByPerson(question.id, main ? .done(text) : .cant(text))
  }

  /// The problem line's height under the field (10 pt down), 0 while there's none.
  private func problemHeight(width: CGFloat) -> CGFloat {
    guard reply != nil, problem != nil else { return 0 }
    return 10 + ceil(problemLabel.sizeThatFits(NSSize(width: width + 4, height: .greatestFiniteMagnitude)).height)
  }

  /// The message's height as today's `Text` takes it: a line as tall as a label's in that font (19 pt for one line
  /// where the measured text is 18), the rest of the lines as measured.
  private func messageHeight(width: CGFloat) -> CGFloat {
    let measured = AgentPointingText.height(question.message, Self.messageFont, width: width, lines: 1000)
    let font = Self.messageFont
    return measured + max(0, Self.messageLabelLine - ceil(font.ascender - font.descender + font.leading))
  }

  /// A one-line label's height in the message's font.
  private static let messageLabelLine: CGFloat = {
    let label = NSTextField(labelWithString: "Ag")
    label.font = messageFont
    return ceil(label.intrinsicContentSize.height)
  }()

  /// The header row's height: today's HStack of the hand (12 pt semibold) and the label, as tall as the taller.
  private func headerHeight(scale: CGFloat) -> CGFloat {
    let hand = TwinSymbols.image("hand.raised.fill", pointSize: 12, weight: .semibold, color: colour, appearance: effectiveAppearance, scale: scale)
    return max(ceil(header.intrinsicContentSize.height), hand?.size.height ?? 0)
  }

  /// Its size at `width`: 16 pt in, the header, 10, the message, (10, the field,) 10, the buttons' row.
  func fittingSize(width: CGFloat) -> NSSize {
    let inner = max(0, width - 32)
    let headerH = TwinPixel.round(16 + headerHeight(scale: window?.backingScaleFactor ?? 2), scale: window?.backingScaleFactor ?? 2) - 16
    let messageH = min(messageHeight(width: inner), Self.messageMaxHeight)
    let replyH: CGFloat = reply == nil ? 0 : 28 + 10 + problemHeight(width: inner)
    return NSSize(width: width, height: 16 + headerH + 10 + messageH + replyH + 10 + TwinAgentBannerButton.height + 16)
  }

  override func layout() {
    super.layout()
    appearance = look.appearance
    let appearance = effectiveAppearance
    let scale = window?.backingScaleFactor ?? 2
    glass.colour = colour
    glass.frame = bounds
    let inner = max(0, bounds.width - 32)
    var y: CGFloat = 16
    // The row as tall as the taller of the hand and the label; what comes under it on a whole pixel (SwiftUI's VStack).
    let rowH = headerHeight(scale: scale)
    let headerH = TwinPixel.round(y + rowH, scale: scale) - y
    var x: CGFloat = 16
    if let image = TwinSymbols.image("hand.raised.fill", pointSize: 12, weight: .semibold, color: colour, appearance: appearance, scale: scale) {
      image.apply(to: hand)
      hand.frame = CGRect(x: x, y: TwinPixel.round(y + (rowH - image.size.height) / 2, scale: scale), width: image.size.width, height: image.size.height)
      x += image.size.width + 7
    }
    header.textColor = .secondaryLabelColor
    let labelH = ceil(header.intrinsicContentSize.height)
    header.frame = CGRect(x: x - 2, y: TwinPixel.round(y + (rowH - labelH) / 2, scale: scale), width: max(0, bounds.width - 16 - x + 4), height: labelH)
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
      replyFill.frame = CGRect(x: 16, y: y, width: inner, height: 28)
      replyFill.layer?.backgroundColor = (ColorMath.isDark(appearance) ? NSColor.black.withAlphaComponent(0.3) : NSColor.white.withAlphaComponent(0.75))
        .cgColor(in: appearance)
      let h = ceil(reply.intrinsicContentSize.height)
      reply.frame = CGRect(x: 16 + 9, y: y + (28 - h) / 2, width: max(0, inner - 18), height: h)
      y += 28 + 10
      let ph = problemHeight(width: inner)
      if ph > 0 { problemLabel.frame = CGRect(x: 16 - 2, y: y, width: inner + 4, height: ph - 10) }
      y += ph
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
  /// The first click into a window that isn't key (or with Dew behind) presses it, as on today's Button.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  static let height: CGFloat = 30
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
    fill.cornerRadius = 8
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
    // Skip in the label's own colour on a neutral fill, as the agents' dialogs draw their way out (climb A): over
    // the agent's tinted glass a see-through grey read as switched off.
    let dark = ColorMath.isDark(appearance)
    fill.backgroundColor = main ? colour.withAlphaComponent(hovering ? 1 : 0.92).cgColor(in: appearance)
      : (dark ? NSColor.black.withAlphaComponent(hovering ? 0.4 : 0.3) : NSColor.white.withAlphaComponent(hovering ? 0.9 : 0.75)).cgColor(in: appearance)
    label.textColor = main ? ink : NSColor.labelColor
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: (bounds.width - s.width) / 2, y: (bounds.height - s.height) / 2, width: s.width, height: s.height)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: none — the hover look
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: none — the hover look
  override func mouseEntered(with event: NSEvent) { hovering = true; needsLayout = true }
  // Pointer action: none — the hover look
  override func mouseExited(with event: NSEvent) { hovering = false; needsLayout = true }
  override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }

  private func setPressed(_ on: Bool) {
    pressed = on
    guard let layer else { return }
    let scale: CGFloat = on ? 0.97 : 1
    let t = CATransform3DTranslate(CATransform3DMakeScale(scale, scale, 1), bounds.width * (1 - scale) / (2 * scale), bounds.height * (1 - scale) / (2 * scale), 0)
    TwinLayerMotion.replace(layer, "transform", to: NSValue(caTransform3D: t), animation: AnimationPolicy.app(.interactiveSpring()))
  }

  // Pointer action: none — a button
  override func mouseDown(with event: NSEvent) { setPressed(true) }
  // Pointer action: none — a button
  override func mouseUp(with event: NSEvent) {
    setPressed(false)
    if bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
  }
  override func accessibilityPerformPress() -> Bool { action(); return true }
}
