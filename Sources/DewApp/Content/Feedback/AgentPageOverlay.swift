import AppKit
import DewCore
import SwiftUI

/// What a page shows of the agent driving it, over the page in its pane:
/// - while a `dew` command acts on it (and `AgentPresence.linger` after), a label with the session or agent and Stop: on
///   the card's top edge (`AgentEdgeLabels`), or here at the page's top left where there's no frame
///   above the card. The glow round the card is drawn over the top bar (`AgentEdgeGlows`);
/// - a question an agent put to the person (`dew ask-human`), as a banner at the page's top with Done and Can't (and a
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
    ZStack(alignment: .top) {
      // A question makes the page the person's: the banner alone, no "agent at work" marker beside it.
      if let mark, question == nil, presence.markersHidden == 0 {
        let colour = mark.colour.map { Color(nsColor: $0.color) } ?? palette.accent
        if !labelOnEdge {
          AgentMarkerLabel(tab: tab, mark: mark, colour: colour)
            .e2eFrame("agent.marker.page.\(tab.id.uuidString)")
            .padding(.top, topInset + 10)
            .padding(.leading, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .transition(.opacity.combined(with: .offset(y: -4)))
        }
      }
      if let question {
        AgentQuestionBanner(question: question)
          .id(question.id)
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
      AgentEdgeGlow(colour: mark.colour.map { Color(nsColor: $0.color) } ?? palette.accent, cornerRadius: geometry.cornerRadius)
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
    if let tab, let room = AgentEdgeLabel.room(for: tab.id, card: card, band: geometry.toolbarBand),
       let mark = presence.marks[tab.id], presence.questions[tab.id] == nil, presence.markersHidden == 0 {
      let colour = mark.colour.map { Color(nsColor: $0.color) } ?? palette.accent
      ViewThatFits(in: .horizontal) {
        AgentMarkerLabel(tab: tab, mark: mark, colour: colour, dense: true)
        AgentMarkerLabel(tab: tab, mark: mark, colour: colour, showsName: false, dense: true)
        AgentMarkerLabel(tab: tab, mark: mark, colour: colour, showsName: false, showsPaused: false, dense: true)
      }
      .frame(maxWidth: room.upperBound - room.lowerBound, alignment: .leading)
      .e2eFrame("agent.marker.edge.\(tab.id.uuidString)")
      .offset(x: room.lowerBound, y: AgentEdgeLabel.top(of: card))
      .transition(.opacity)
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

/// The question: who asks, the message, a reply field if asked for, and Can't / Done (Can't alone for a page's permission
/// question, which has its own buttons).
struct AgentQuestionBanner: View {
  let question: AgentPresence.Question
  @State private var reply = ""
  @Environment(Palette.self) private var palette

  private var colour: Color { question.colour.map { Color(nsColor: $0.color) } ?? palette.accent }

  private var cancelStyle: StandardButtonStyle {
    let colors = ActionButtonStyle.colors(for: .cancelAction, background: palette.background, accent: palette.accent)
    return StandardButtonStyle(color: colors.background, hoveredColor: colors.hoveredBackground, radius: 8, scaleAmount: 0.98,
                               scaleStyle: .button, foregroundColor: colors.foreground, hoveredForegroundColor: colors.hoveredForeground,
                               font: .system(size: 13, weight: .semibold), horizontalPadding: 15, verticalPadding: 8)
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
      Text(question.message)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.primary)
        .lineLimit(5)
        .fixedSize(horizontal: false, vertical: true)
        .e2eFrame("agent.question.message")
      if question.allowsReply {
        TextField("Reply (optional)", text: $reply)
          .textFieldStyle(.roundedBorder)
          .accessibilityIdentifier("agent.question.reply")
          .e2eFrame("agent.question.reply")
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Can't") { answer(.cant(question.allowsReply ? reply : nil)) }
          .buttonStyle(cancelStyle)
          .dewPointerStyle(.link)
          .accessibilityIdentifier("agent.question.cant")
          .e2eFrame("agent.question.cant")
        // A page's permission question has its own Allow (`dew dialog ask`).
        if !question.forPrompt {
          Button("Done") { answer(.done(question.allowsReply ? reply : nil)) }
            .buttonStyle(.mainAction)
            .dewPointerStyle(.link)
            .accessibilityIdentifier("agent.question.done")
            .e2eFrame("agent.question.done")
        }
      }
    }
    .padding(16)
    .frame(maxWidth: 440, alignment: .leading)
    .background {
      let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
      shape.fill(palette.background)
        .overlay(alignment: .top) { Rectangle().fill(colour).frame(height: 3) }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
    }
    .accessibilityIdentifier("agent.question")
    .e2eFrame("agent.question")
  }

  private func answer(_ answer: AgentPresence.Answer) {
    AgentPresence.shared.resolve(question.id, answer)
  }
}
