import AppKit
import DewCore
import SwiftUI

/// What a page shows of the agent driving it, over the page in its pane:
/// - while a `dew` command acts on it (and `AgentPresence.linger` after), a label with the session or agent and Stop: on
///   the card's top edge (`AgentEdgeLabels`), or here at the page's top left where there's no frame
///   above the card. The glow round the card is drawn over the top bar (`AgentEdgeGlows`);
/// - a question an agent put to the person (`dew ask-human`), as a card at the page's top with Done and Skip (and a
///   reply field when the agent asked for one). Nothing here takes the focus or brings Dew forward.
/// Self-contained: the pane only places it (`PaneContent`).
struct AgentPageOverlay: View {
  let tab: BrowserTab
  var topInset: CGFloat = 0
  /// The label is on the card's edge (`AgentEdgeLabels`): only the glow here.
  var labelOnEdge = false
  /// The page view's frame here, for a question's banner placed by what it points out.
  var contentFrame: CGRect = .zero
  @Environment(Palette.self) private var palette
  @State private var bannerSize: CGSize = .zero
  /// What the person typed, by question: kept when the banner moves between its two places (by the marked spot, or at
  /// the page's top when that spot is out of view), which makes a new banner.
  @State private var replies: [UUID: String] = [:]
  private var presence: AgentPresence { AgentPresence.shared }

  private func reply(_ id: UUID) -> Binding<String> {
    Binding(get: { replies[id] ?? "" }, set: { replies[id] = $0 })
  }

  var body: some View {
    let mark = presence.marks[tab.id]
    let question = presence.questions[tab.id]
    let notice = question.flatMap { $0.isNotice ? $0 : nil }
    ZStack(alignment: .top) {
      // A question makes the page the person's: the banner alone, no "agent at work" marker beside it. A notice leaves
      // the page to the person as it is: the marker stays, the notice beside it.
      HStack(spacing: 8) {
        if let mark, question == nil || notice != nil, presence.markersHidden == 0, !labelOnEdge {
          AgentMarkerLabel(tab: tab, mark: mark, colour: AgentPresence.colour(of: mark.key, mark.colour, else: palette.accent))
            .e2eFrame("agent.marker.page.\(tab.id.uuidString)")
            .keepsAgentDrawingClear(tab.id, "marker")
            .transition(.opacity.combined(with: .offset(y: -4)))
        }
      }
      .padding(.top, topInset + 10)
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, alignment: .leading)
      if let question, notice == nil {
        if let place = AgentQuestionPlace.frame(question, tab: tab.id, banner: bannerSize, contentFrame: contentFrame) {
          // By the place it marks, off a corner, with the arrow to it.
          AgentQuestionBanner(question: question, reply: reply(question.id), pointsOut: true, width: AgentQuestionPlace.width)
            .id(question.id)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { bannerSize = $0 }
            .keepsAgentDrawingClear(tab.id, "question")
            .position(x: place.midX, y: place.midY)
            .transition(.opacity)
        } else {
          AgentQuestionBanner(question: question, reply: reply(question.id), pointsOut: presence.pointedQuestions.contains(question.id))
            .id(question.id)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { bannerSize = $0 }
            .keepsAgentDrawingClear(tab.id, "question")
            .padding(.top, topInset + 12)
            .padding(.horizontal, 16)
            .transition(.opacity.combined(with: .move(edge: .top)))
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animationWrapper(.easeOut(duration: 0.2), value: mark != nil)
    .animationWrapper(.easeOut(duration: 0.2), value: question?.id)
    // Answered: what was typed for it goes.
    .onChange(of: question?.id) { _, id in replies = replies.filter { $0.key == id } }
  }
}

/// The glow round each page card an agent is acting on (main and side), top bar included: drawn in the chrome layer,
/// over the top bar, which would otherwise hide its top edge; it takes no clicks. Not while a question is open on the
/// page or the person has it (paused): the page is theirs then. Not behind a Peek (as the labels).
struct AgentEdgeGlows: View {
  let geometry: ShellGeometry
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    ZStack(alignment: .topLeading) {
      if !ModalLayer.peekShown(app) {
        glow(for: app.displayedPrimaryTab, card: geometry.mainCard)
        if let side = geometry.sideCard { glow(for: app.displayedSecondaryTab, card: side) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .allowsHitTesting(false)
  }

  @ViewBuilder
  private func glow(for tab: BrowserTab?, card: CGRect) -> some View {
    let presence = AgentPresence.shared
    if let tab, let mark = presence.marks[tab.id], presence.questions[tab.id] == nil, presence.pauses[tab.id] == nil,
       presence.markersHidden == 0, tab.liveState.miniWindowID == nil, !tab.liveState.inFullscreenWindow {
      let colour = AgentPresence.colour(of: mark.key, mark.colour, else: palette.accent)
      Group {
        if AgentGlowDrawing.swiftUI {
          AgentEdgeGlow(colour: colour, cornerRadius: geometry.cornerRadius)
        } else {
          AgentEdgeGlowLayer(colour: colour, cornerRadius: geometry.cornerRadius)
        }
      }
        .frame(width: card.width, height: card.height)
        .e2eFrame("agent.glow.\(tab.id.uuidString)")
        .position(x: card.midX, y: card.midY)
        .transition(.opacity)
    }
    #if DEW_MAX_GLASS
    // The max glass twin's measurement switch (MaxGlass.glowAlways): the glow with no agent, for the glass under it.
    // Drawn as the real glow is (above), so a run measures the glass under the glow the app draws.
    if MaxGlass.glowAlways, let tab, presence.marks[tab.id] == nil {
      Group {
        if AgentGlowDrawing.swiftUI {
          AgentEdgeGlow(colour: palette.accent, cornerRadius: geometry.cornerRadius)
        } else {
          AgentEdgeGlowLayer(colour: palette.accent, cornerRadius: geometry.cornerRadius)
        }
      }
        .frame(width: card.width, height: card.height)
        .position(x: card.midX, y: card.midY)
    }
    #endif
  }
}

/// The glow along a card's edge: a soft light inside it in the colour, no line (the soft light,
/// a bit stronger), breathing slowly so it reads as "something is happening" without pulling the eye. Its numbers
/// (`AgentGlowLook`) are drawn by one Core Animation layer (`AgentEdgeGlowLayer`); this SwiftUI view, which breathes by a
/// `repeatForever` animation SwiftUI drives on the main thread, is kept behind `DEW_AGENT_GLOW_SWIFTUI=1`.
private struct AgentEdgeGlow: View {
  let colour: Color
  let cornerRadius: CGFloat
  @State private var breathing = false
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
    shape.strokeBorder(colour.opacity(breathing ? AgentGlowLook.dimOpacity : AgentGlowLook.brightOpacity), lineWidth: AgentGlowLook.lineWidth)
      .blur(radius: AgentGlowLook.blurRadius)
      .clipShape(shape)
      .allowsHitTesting(false)
      .onAppear {
        guard policy.enabled, !reduceMotion, !AgentGlowDrawing.stillForTests else { return }
        // motion: as designed — an endless breathing glow (its period isn't a move)
        withAnimation(.easeInOut(duration: AgentGlowLook.breathDuration).repeatForever(autoreverses: true)) { breathing = true }
      }
  }
}

/// The marker's label on each page card's top edge, half on the frame and half on the card, in the empty part of the
/// card's title row (between its left-hand controls and the title: `AgentPresence.titleGaps`), so it covers neither the
/// page nor the row's title and buttons (2026-11-04). Drawn over the top bar, where the row's own
/// layer would take its clicks. Short of room it's the dot and Stop; short of that (a narrow side card), at the card's
/// left end of the edge, above the row's buttons (its lower half is the row's empty top, clear of them), never over the
/// page's content. Only with no frame or title row above the card (full screen, focus mode) is the label on the page
/// (`AgentPageOverlay`).
struct AgentEdgeLabels: View {
  let geometry: ShellGeometry
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    ZStack(alignment: .topLeading) {
      if !ModalLayer.peekShown(app) {
        label(for: app.displayedPrimaryTab, card: geometry.mainCard)
        if let side = geometry.sideCard { label(for: app.displayedSecondaryTab, card: side) }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  @ViewBuilder
  private func label(for tab: BrowserTab?, card: CGRect) -> some View {
    let presence = AgentPresence.shared
    if let tab, presence.markersHidden == 0 {
      let notice = presence.questions[tab.id].flatMap { $0.isNotice ? $0 : nil }
      let mark = presence.questions[tab.id] == nil || notice != nil ? presence.marks[tab.id] : nil
      // The mark or notice first: `room` reads the title's gap, which moves on every frame the title does.
      if mark != nil || notice != nil, let room = AgentEdgeLabel.room(for: tab.id, card: card, band: geometry.toolbarBand) {
        HStack(spacing: 6) {
          if let mark {
            let colour = AgentPresence.colour(of: mark.key, mark.colour, else: palette.accent)
            ViewThatFits(in: .horizontal) {
              if notice == nil { AgentMarkerLabel(tab: tab, mark: mark, colour: colour, dense: true) }
              AgentMarkerLabel(tab: tab, mark: mark, colour: colour, showsName: false, dense: true)
              AgentMarkerLabel(tab: tab, mark: mark, colour: colour, showsName: false, showsPaused: false, dense: true)
            }
            .layoutPriority(1)
            .e2eFrame("agent.marker.edge.\(tab.id.uuidString)")
          }
        }
        .frame(maxWidth: room.upperBound - room.lowerBound, alignment: .leading)
        .offset(x: room.lowerBound, y: AgentEdgeLabel.top(of: card))
        .transition(.opacity)
      }
    }
  }
}

enum AgentEdgeLabel {
  /// The dense label's height: half of it over the frame's margin above the card (less where the margin is narrower).
  static let height: CGFloat = 18
  /// The least frame above the card for the label to sit on its edge.
  static let leastMargin: CGFloat = 4

  /// The label's top (window y): centred on the card's top edge, or as high as the window lets it, still across the edge.
  static func top(of card: CGRect) -> CGFloat { max(1, card.minY - height / 2) }
  /// The dot and Stop alone.
  static let compactWidth: CGFloat = 62
  /// Paused: the sign, Resume agent and Stop.
  static let pausedCompactWidth: CGFloat = 150
  /// E2E diagnostics: what `room` was last given, per page.
  @MainActor static var lastCheck: [UUID: String] = [:]

  /// The part of the card's top edge (window x) the label may use, or nil: no title row (`band` 0) or no frame above the
  /// card. The title row's empty part when it has room for the dot and Stop, else the edge's left end.
  @MainActor static func room(for tabID: UUID, card: CGRect, band: CGFloat) -> ClosedRange<CGFloat>? {
    if UIAnchors.underE2E { lastCheck[tabID] = "card \(card) band \(band) gap \(String(describing: AgentPresence.shared.titleGaps[tabID]))" }
    guard band > 0, card.minY >= leastMargin else { return nil }
    let least = AgentPresence.shared.pauses[tabID] == nil ? compactWidth : pausedCompactWidth
    if let gap = AgentPresence.shared.titleGaps[tabID] {
      let lower = max(gap.lowerBound, card.minX + 8) + 4
      let upper = min(gap.upperBound, card.maxX) - 10
      if upper - lower >= least { return lower...upper }
    }
    // Up to where the title starts, clear of it.
    let lower = card.minX + 12
    let upper = min(card.maxX - 12, (AgentPresence.shared.titleGaps[tabID]?.upperBound).map { $0 - 6 } ?? lower + leftEndWidth)
    guard upper - lower >= compactWidth else { return nil }
    return lower...upper
  }

  /// How much of the edge's left end the label may take when the title row has no room and its title isn't measured.
  static let leftEndWidth: CGFloat = 220
}

/// "● fix login · Claude Code | Stop": on the card's edge (`dense`, `AgentEdgeLabels`), or at the page's top left.
/// Without `showsName`, the dot and Stop. While the person has the page (paused): a pause sign for the dot, and
/// "Paused" and Resume agent after Stop, so Stop stays where it was (without `showsPaused`, Resume agent alone after it).
struct AgentMarkerLabel: View {
  let tab: BrowserTab
  let mark: AgentPresence.PageMark
  let colour: Color
  var showsName = true
  var showsPaused = true
  var dense = false

  private var paused: Bool { AgentPresence.shared.pauses[tab.id] != nil }

  var body: some View {
    HStack(spacing: dense ? 6 : 7) {
      if paused {
        Image(systemName: "pause.fill").font(.system(size: 8, weight: .bold)).foregroundStyle(colour).frame(width: 7, height: 7)
          .allowsHitTesting(false)
      } else {
        Circle().fill(colour).frame(width: 7, height: 7).allowsHitTesting(false)
      }
      if showsName {
        Text(mark.label)
          .font(.system(size: dense ? 11 : 11.5, weight: .semibold))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .fixedSize()
          .allowsHitTesting(false)
      }
      // Paused says what the agent is, so it sits with its name.
      if paused, showsPaused {
        Text("Paused")
          .font(.system(size: dense ? 11 : 11.5, weight: .semibold))
          .foregroundStyle(.secondary)
          .fixedSize()
          .allowsHitTesting(false)
          .accessibilityIdentifier("agent.marker.paused")
      }
      divider
      Button { AgentPresence.shared.stop(mark.key) } label: {
        Text("Stop")
          .font(.system(size: dense ? 11 : 11.5, weight: .semibold))
          .foregroundStyle(Color.alertRed)
          .contentShape(Rectangle())
      }
      .buttonStyle(.dewPlain)
      .dewPointerStyle(.link)
      .dewToolTip("Stop \(mark.label): its next commands are refused until you resume it")
      .accessibilityIdentifier("agent.marker.stop")
      .e2eFrame("agent.marker.stop.\(tab.id.uuidString)")
      if paused {
        divider
        Button { AgentPresence.shared.resumePage(tab.id) } label: {
          Text("Resume agent")
            .font(.system(size: dense ? 11 : 11.5, weight: .semibold))
            .foregroundStyle(colour)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .dewPointerStyle(.link)
        .dewToolTip("Hand this page back to \(mark.label): its next step goes ahead")
        .accessibilityIdentifier("agent.marker.resume")
        .e2eFrame("agent.marker.resume.\(tab.id.uuidString)")
      }
    }
    .padding(.horizontal, dense ? 9 : 10)
    .padding(.vertical, dense ? 3 : 5)
    .frame(height: dense ? AgentEdgeLabel.height : nil)
    .fixedSize()
    .background {
      // The agent's tinted glass, as every agent part (pick, 2026-11-10).
      AgentPointGlass(colour: colour)
        .allowsHitTesting(false)  // only Stop and Resume agent take clicks: the rest lets them through to what's under it
    }
    .onAgentGlass()
    .accessibilityIdentifier("agent.marker")
    .e2eFrame("agent.marker.\(tab.id.uuidString)")
  }

  private var divider: some View {
    Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: dense ? 10 : 12).allowsHitTesting(false)
  }
}

/// The question on the page, on the agent's glass (picks, 2026-11-09/11; Dew Agent's chat keeps `AgentAskCard`): who
/// needs the person, the message, a reply field if asked for, and Skip / Done (Skip alone for a page's permission
/// question, which has its own buttons), with ↩ and esc and VoiceOver as Dew's cards. Skip answers the agent as "Can't"
/// (`dew ask-human`'s exit 11).
struct AgentQuestionBanner: View {
  let question: AgentPresence.Question
  /// Questions VoiceOver has read out: once each, though the banner is made again when it moves.
  @MainActor static var announced = Set<UUID>()
  /// The text's width as laid out.
  @State private var textWidth: CGFloat = 0
  /// The reply field's text (`AgentPageOverlay` keeps it).
  @Binding var reply: String
  /// It was asked with `--point`: the place is marked on the page (drawn, not something VoiceOver reads).
  var pointsOut = false
  /// Placed by the place it marks (`AgentQuestionPlace`): its width.
  var width: CGFloat?
  @Environment(Palette.self) private var palette

  /// The agent's colour; Dew Agent's own (its question is Dew Agent's, as its panel card is).
  private var colour: Color { AgentPresence.colour(of: question.key, question.colour, else: palette.accent) }
  /// Done's label on its colour (`AgentBannerButtonStyle.ink`); white on Dew Agent's.
  private var ink: Color {
    if DewCaller.isDewAgent(question.key) { return .white }
    return question.colour.map(AgentBannerButtonStyle.ink) ?? palette.background
  }

  /// What its keys and buttons do: Done (not for a page's permission question, which has its own Allow:
  /// `dew dialog ask`) and Skip, which answers the agent as "Can't".
  private var buttons: [ContentModalButton] {
    var buttons: [ContentModalButton] = []
    if !question.forPrompt {
      buttons.append(ContentModalButton(title: "Done", role: .mainAction, testID: "agent.question.done") {
        answer(.done(question.allowsReply ? reply : nil))
      })
    }
    buttons.append(ContentModalButton(title: "Skip", role: .cancelAction, testID: "agent.question.cant") {
      answer(.cant(question.allowsReply ? reply : nil))
    })
    return buttons
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 7) {
        Image(systemName: "hand.raised.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(colour)
        Text("\(question.label) needs you")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      message
      if question.allowsReply {
        TextField("Reply (optional)", text: $reply)
          .textFieldStyle(.roundedBorder)
          .onSubmit { press(.mainAction) }
          .onExitCommand { press(.cancelAction) }
          .accessibilityIdentifier("agent.question.reply")
          .e2eFrame("agent.question.reply")
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        // Skip first, Done at the end, as on Dew's cards.
        ForEach(orderedButtons) { button in
          bannerButton(button)
        }
      }
    }
    // Its text's width as laid out (a narrow pane's banner is narrower than 440 pt): the message is measured at it.
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { textWidth = $0 }
    .padding(16)
    .frame(width: width, alignment: .leading)
    .frame(maxWidth: 440, alignment: .leading)
    .fixedSize(horizontal: width != nil, vertical: width != nil)
    // The agent's glass, like its tags and notes (the white card with a colour bar looked too much
    // like Chrome's; 2026-11-11: this over the shared white card, keeping its keys, "Skip" and VoiceOver).
    .background { AgentPointGlass(colour: colour) }
    .onAgentGlass()
    // ↩ is Done and esc Skip, as on Dew's cards, unless the person is typing in the page or a field.
    .background(ContentKeyMonitor(handler: key))
    .onAppear {
      guard Self.announced.insert(question.id).inserted else { return }
      AgentAskCard.announce("\(question.label) needs you: \(question.message)")
    }
    .accessibilityIdentifier("agent.question")
    .accessibilityHint(pointsOut ? "\(question.label) marked the place on the page" : "")
    .e2eFrame("agent.question")
  }

  /// The tallest the message gets before it scrolls, so the reply field and buttons stay on the page.
  static let messageMaxHeight: CGFloat = 240

  /// The whole message; a long one scrolls in the banner.
  @ViewBuilder private var message: some View {
    let text = Text(question.message)
      .font(.system(size: 15, weight: .semibold))
      .foregroundStyle(.primary)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    let font = NSFont.systemFont(ofSize: 15, weight: .semibold)
    let height = AgentPointingText.height(question.message, font, width: textWidth > 0 ? textWidth : (width ?? 440) - 32,
                                          lines: 1000)
    if height > Self.messageMaxHeight {
      ScrollView(.vertical) { text }
        .frame(height: Self.messageMaxHeight)
        .e2eFrame("agent.question.message")
    } else {
      text.e2eFrame("agent.question.message")
    }
  }

  private var orderedButtons: [ContentModalButton] {
    buttons.filter { $0.role != .mainAction } + buttons.filter { $0.role == .mainAction }
  }

  private func bannerButton(_ button: ContentModalButton) -> some View {
    let main = button.role == .mainAction
    let id = button.testID ?? ""
    return Button(button.title) { button.action() }
      .buttonStyle(AgentBannerButtonStyle(main: main, colour: colour, ink: ink))
      .dewPointerStyle(.link)
      .dewToolTip(main ? "Done" : "Skip", shortcut: main ? ["return"] : ["esc"])
      .accessibilityIdentifier(id)
      .e2eFrame(id)
  }

  /// ↩ and esc, unless the person is typing in the page or a field.
  private func key(_ event: NSEvent) -> Bool {
    guard let window = event.window, !AgentAskCard.personIsTyping(in: window) else { return false }
    for button in buttons where !button.triggerShortcuts.isEmpty && event.matches(keyCapTokens: button.triggerShortcuts) {
      button.action()
      return true
    }
    return false
  }

  private func press(_ role: ActionButtonStyle.Role) {
    buttons.first { $0.role == role }?.action()
  }

  private func answer(_ answer: AgentPresence.Answer) {
    AgentPresence.shared.resolve(question.id, answer)
  }
}

extension AgentPresence {
  /// An agent's colour on a page (its marker, glow, pointer and question): its session's; Dew Agent's own purple, as its chat
  /// cards are; else `fallback` (Dew's accent).
  static func colour(of key: AgentCallerKey?, _ colour: AgentColour?, else fallback: Color) -> Color {
    if let key, DewCaller.isDewAgent(key) { return .dewAgent }
    return colour.map { Color(nsColor: $0.color) } ?? fallback
  }
}

extension View {
  /// Dew's own thing over a page, which what agents draw there keeps off (`AgentPresence.keepClear`, `AgentPointOverlay`).
  func keepsAgentDrawingClear(_ tabID: UUID, _ name: String) -> some View {
    modifier(KeepsAgentDrawingClear(tabID: tabID, name: name))
  }
}

private struct KeepsAgentDrawingClear: ViewModifier {
  let tabID: UUID
  let name: String
  @State private var token = UUID()

  func body(content: Content) -> some View {
    content
      .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AgentPointOverlay.cardSpace)) } action: { frame in
        let presence = AgentPresence.shared
        presence.keepClear[tabID, default: [:]][name] = frame
        presence.keepClearOwners[tabID, default: [:]][name] = token
      }
      .onDisappear {
        let presence = AgentPresence.shared
        guard presence.keepClearOwners[tabID]?[name] == token else { return }
        presence.keepClear[tabID]?[name] = nil
        presence.keepClearOwners[tabID]?[name] = nil
      }
  }
}

/// Where a question's banner goes when it marks a place on the page (`ask-human --point`; pick, 2026-11-09): off
/// a corner of the box like an arrow's note (`AgentPointingLayout.note`, `far`), `width` wide, so the question and the
/// place are one look apart, the arrow between (`AgentPointOverlay`). `nil` (the page's top) while it marks nothing, its
/// size isn't known yet, or the place is out of view.
@MainActor
enum AgentQuestionPlace {
  static let width: CGFloat = 320

  static func frame(_ question: AgentPresence.Question, tab: UUID, banner: CGSize, contentFrame: CGRect) -> CGRect? {
    guard banner.width > 0, contentFrame.width > 0,
          let entry = AgentPresence.shared.pointings(on: tab).first(where: { $0.item.fromQuestion && !$0.item.pending }),
          let rect = entry.item.rect else { return nil }
    let view = contentFrame.size
    let box = AgentPointingLayout.box(AgentCursorGeometry.viewRect(rect, facts: entry.item.facts, viewWidth: view.width))
    guard AgentPointingLayout.offView(box, view: view) == nil else { return nil }
    let size = CGSize(width: width, height: banner.height)
    return AgentPointingLayout.note(size: size, box: box, view: view, far: true)
      .offsetBy(dx: contentFrame.minX, dy: contentFrame.minY)
  }
}

/// The banner's buttons (pick of four, 2026-11-09): compact like the update card's, 28 pt tall with 7 pt corners;
/// Done solid in the agent's colour, so it's plainly the thing to press on the agent's glass (the app's orange fought
/// the tint); Can't a quiet chip whose label stays readable (the cancel style's looked switched off on the glass).
struct AgentBannerButtonStyle: ButtonStyle {
  let main: Bool
  let colour: Color
  /// Done's label.
  let ink: Color

  func makeBody(configuration: Configuration) -> some View {
    AgentBannerButton(configuration: configuration, main: main, colour: colour, ink: ink)
      .dewButtonPointer()
  }

  /// White on a deep colour (amaranth, hexflame, persimmon: 3.7–5.9 : 1, bold), near-black on a light one (sunrise, sky,
  /// poison, where white is 1.3–2.9 : 1). The label changes, never the agent's colour.
  static func ink(_ colour: AgentColour) -> Color {
    func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    let (r, g, b) = colour.rgb
    let luminance = 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    return 1.05 / (luminance + 0.05) >= 3 ? .white : Color.black.opacity(0.85)
  }
}

private struct AgentBannerButton: View {
  let configuration: ButtonStyleConfiguration
  let main: Bool
  let colour: Color
  let ink: Color
  @State private var hovering = false

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
    configuration.label
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(main ? ink : Color.primary.opacity(0.8))
      .padding(.horizontal, 13)
      .frame(height: 28)
      .background {
        if main {
          shape.fill(colour.opacity(hovering ? 1 : 0.92))
        } else {
          shape.fill(Color.primary.opacity(hovering ? 0.12 : 0.08))
        }
      }
      .contentShape(shape)
      .scaleEffect(configuration.isPressed ? 0.97 : 1)
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
  }
}
