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
  @Environment(Palette.self) private var palette
  private var presence: AgentPresence { AgentPresence.shared }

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
        AgentQuestionBanner(question: question, pointsOut: presence.pointedQuestions.contains(question.id))
          .id(question.id)
          .keepsAgentDrawingClear(tab.id, "question")
          .padding(.top, topInset + 12)
          .padding(.horizontal, 16)
          .transition(.opacity.combined(with: .move(edge: .top)))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animationWrapper(.easeOut(duration: 0.2), value: mark != nil)
    .animationWrapper(.easeOut(duration: 0.2), value: question?.id)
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
      AgentEdgeGlow(colour: AgentPresence.colour(of: mark.key, mark.colour, else: palette.accent), cornerRadius: geometry.cornerRadius)
        .frame(width: card.width, height: card.height)
        .e2eFrame("agent.glow.\(tab.id.uuidString)")
        .position(x: card.midX, y: card.midY)
        .transition(.opacity)
    }
  }
}

/// The glow along a card's edge: a crisp 2 pt line in the colour with a soft light inside it, breathing slowly so it
/// reads as "something is happening" without pulling the eye.
private struct AgentEdgeGlow: View {
  let colour: Color
  let cornerRadius: CGFloat
  @State private var breathing = false
  @Environment(\.animationPolicy) private var policy
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: WindowCorners.style)
    ZStack {
      shape.strokeBorder(colour.opacity(breathing ? 0.35 : 0.55), lineWidth: 10).blur(radius: 10)
      shape.strokeBorder(colour.opacity(0.9), lineWidth: 2)
    }
    .clipShape(shape)
    .allowsHitTesting(false)
    .onAppear {
      guard policy.enabled, !reduceMotion else { return }
      withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) { breathing = true }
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
    if let tab, let room = AgentEdgeLabel.room(for: tab.id, card: card, band: geometry.toolbarBand), presence.markersHidden == 0 {
      let notice = presence.questions[tab.id].flatMap { $0.isNotice ? $0 : nil }
      let mark = presence.questions[tab.id] == nil || notice != nil ? presence.marks[tab.id] : nil
      if mark != nil || notice != nil {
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
    if E2EViewFrames.enabled { lastCheck[tabID] = "card \(card) band \(band) gap \(String(describing: AgentPresence.shared.titleGaps[tabID]))" }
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
  @Environment(Palette.self) private var palette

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
      divider
      Button { AgentPresence.shared.stop(mark.key) } label: {
        Text("Stop")
          .font(.system(size: dense ? 11 : 11.5, weight: .semibold))
          .foregroundStyle(Color.alertRed)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .dewPointerStyle(.link)
      .help("Stop \(mark.label): its next commands are refused until you resume it")
      .accessibilityIdentifier("agent.marker.stop")
      .e2eFrame("agent.marker.stop.\(tab.id.uuidString)")
      if paused { divider }
      if paused, showsPaused {
        Text("Paused")
          .font(.system(size: dense ? 11 : 11.5, weight: .semibold))
          .foregroundStyle(.secondary)
          .fixedSize()
          .allowsHitTesting(false)
          .accessibilityIdentifier("agent.marker.paused")
      }
      if paused {
        Button { AgentPresence.shared.resumePage(tab.id) } label: {
          Text("Resume agent")
            .font(.system(size: dense ? 11 : 11.5, weight: .semibold))
            .foregroundStyle(colour)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dewPointerStyle(.link)
        .help("Hand this page back to \(mark.label): its next step goes ahead")
        .accessibilityIdentifier("agent.marker.resume")
        .e2eFrame("agent.marker.resume.\(tab.id.uuidString)")
      }
    }
    .padding(.horizontal, dense ? 9 : 10)
    .padding(.vertical, dense ? 3 : 5)
    .frame(height: dense ? AgentEdgeLabel.height : nil)
    .fixedSize()
    .background {
      Capsule().fill(palette.background)
        .overlay(Capsule().strokeBorder(colour.opacity(0.7), lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
        .allowsHitTesting(false)  // only Stop and Resume agent take clicks: the rest lets them through to what's under it
    }
    .accessibilityIdentifier("agent.marker")
    .e2eFrame("agent.marker.\(tab.id.uuidString)")
  }

  private var divider: some View {
    Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 1, height: dense ? 10 : 12).allowsHitTesting(false)
  }
}

/// The question, asked as Dew asks (`AgentAskCard`, as Dew Agent's card in its panel): who needs the person, the message, a
/// reply field if asked for, and Done / Skip (Skip alone for a page's permission question, which has its own buttons).
/// Skip answers the agent as "Can't" (`dew ask-human`'s exit 11).
struct AgentQuestionBanner: View {
  let question: AgentPresence.Question
  /// It was asked with `--point`: the place is marked on the page (drawn, not something VoiceOver reads).
  var pointsOut = false
  @State private var reply = ""
  @Environment(Palette.self) private var palette

  /// The agent's colour; Dew Agent's own (its question is Dew Agent's, as its panel card is).
  private var colour: Color { AgentPresence.colour(of: question.key, question.colour, else: palette.accent) }

  private var buttons: [ContentModalButton] {
    var buttons: [ContentModalButton] = []
    // A page's permission question has its own Allow (`dew dialog ask`).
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
    AgentAskCard(title: "\(question.label) needs you", text: question.message, colour: colour, reply: question.allowsReply ? $reply : nil,
                 announcement: "\(question.label) needs you: \(question.message)", buttons: buttons)
      .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
      .accessibilityIdentifier("agent.question")
      .accessibilityHint(pointsOut ? "\(question.label) marked the place on the page" : "")
      .e2eFrame("agent.question")
  }

  private func answer(_ answer: AgentPresence.Answer) {
    AgentPresence.shared.resolve(question.id, answer)
  }
}

extension AgentPresence {
  /// An agent's colour on a page (its marker, glow, pointer and question): its session's; Dew Agent's own purple, as its chat
  /// cards are; else `fallback` (Dew's accent).
  static func colour(of key: AgentCallerKey?, _ colour: AgentColour?, else fallback: Color) -> Color {
    if key == .agent(DewCaller.processKey(.dewAgent)) { return .dewAgent }
    return colour.map { Color(nsColor: $0.color) } ?? fallback
  }
}

extension View {
  /// Dew's own thing over a page, which what agents draw there keeps off (`AgentPresence.keepClear`, `AgentPointOverlay`).
  func keepsAgentDrawingClear(_ tabID: UUID, _ name: String) -> some View {
    onGeometryChange(for: CGRect.self) { $0.frame(in: .named(AgentPointOverlay.cardSpace)) } action: { frame in
      AgentPresence.shared.keepClear[tabID, default: [:]][name] = frame
    }
    .onDisappear { AgentPresence.shared.keepClear[tabID]?[name] = nil }
  }
}
