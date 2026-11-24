import AppKit
import DewCore
import SwiftUI

// The tour's card: the Tips card in its large size (`HintCardView.swift`: the same glass, title face, words, glyph disc
// and last row), with what a step of the setup the person has just finished has (`SetupStepHeader`): the step dots over
// the title. A step is done by doing it, or by "Show me", which does it for the person and so moves on: "Skip tour" at
// the left, "Show me" at the right, where a hint has "Got it!". The last card has "Done".
// Also: the step's colour (the accent, its complement, the side accent; all flat) on the current dot, the small
// line under the title, the key caps, the button, the line and the ring.

extension TourStep {
  /// The step's colour: accent, accentComplement, accentAlt, then the accent again.
  @MainActor
  func colour(_ palette: Palette) -> Color {
    if HintLook.stepColour == .accent { return palette.accent }
    return switch self {
    case .lazySearch, .workspaceRow, .workspaces, .finale: palette.accent
    case .done, .askDew, .dewAgentSetup: palette.accentComplement
    case .sidebar, .split: palette.accentAlt
    }
  }

  /// The step's glyph, in the card's disc.
  var glyph: String {
    switch self {
    case .lazySearch: "magnifyingglass"
    case .done: "checkmark"
    case .split: "rectangle.split.2x1"
    case .sidebar: "sidebar.left"
    case .workspaceRow, .workspaces: "rectangle.3.group"
    case .askDew: "ellipsis.bubble.fill"
    case .dewAgentSetup: "folder.badge.gearshape"
    case .finale: "checkmark.seal.fill"
    }
  }
}

struct TourCardView: View {
  let model: TourCardModel
  var side: Edge?
  var tip: HintCardTip?
  var stage: HintStage = .shown
  /// Snapshots only (`HintPresenter.backdrop`).
  var backdrop: NSImage?
  var skip: () -> Void = {}
  var showMe: () -> Void = {}
  var finish: () -> Void = {}
  /// Set Up with Dew's card: Go ahead (or Turn on AI), and Not now.
  var goAhead: () -> Void = {}
  var notNow: () -> Void = {}

  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    let shape = HintCardShape(side: side, tip: tip)
    let colour = model.step.colour(palette)
    let ink = HintInk.onGlass(palette, colour: colour, increasedContrast: contrast == .increased)
    let subtitle = model.resumed ? "Picking up where you left off" : model.subtitle
    let airy = HintLook.gaps == .airy
    let dots = TourStepDots(index: model.stepIndex, count: model.stepCount, colour: colour)
    let showsDots = model.step != .finale
    VStack(alignment: .leading, spacing: airy ? 16 : 12) {
      VStack(alignment: .leading, spacing: airy ? 12 : 12) {
        HStack(alignment: .top, spacing: 10) {
          VStack(alignment: .leading, spacing: airy ? 12 : 10) {
            if showsDots, HintLook.dots == .top { dots }
            VStack(alignment: .leading, spacing: airy ? 6 : 2) {
              Text(model.title)
                .font(HintType.title(HintLook.tourTitle))
                .foregroundStyle(ink.title)
                .accessibilityAddTraits(.isHeader)
              // No small line under the title (it mostly repeated the title, and a tour card is now
              // title, words, actions, as a hint is). A tour picked up after a quit says so there, in the setup's grey.
              let grey = HintLook.subtitle != HintLook.Subtitle.accent || model.resumed
              if !subtitle.isEmpty, HintLook.subtitle != HintLook.Subtitle.none || model.resumed {
                Text(subtitle)
                  .font(.system(size: 13, weight: grey ? .regular : .medium))
                  .foregroundStyle(grey ? Color.primary.opacity(contrast == .increased ? 1 : 0.55)
                                   : colour.readable(on: palette.background, minimum: contrast == .increased ? 7 : Contrast.text))
                  .lineLimit(3)
              }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 0)
          if HintLook.showsGlyph(finale: model.step == .finale) {
            HintDisc(glyph: model.step.glyph, weight: .semibold, fill: ink.mainFill, ink: ink.discInk, soft: true, bare: HintLook.glyph == .bare)
              .accessibilityHidden(true)
          }
        }
        HintBodyText(parts: model.bodyParts, ink: ink.body, keyFill: colour, size: 14)
      }
      HStack(spacing: 12) {
        if showsDots, HintLook.dots == .footer { dots }
        if let result = model.result {
          // The step was just done: what happened, where the buttons were, for a beat (`HintSystem.stepDone`).
          TourResultLine(text: result, colour: colour)
        } else if model.step == .finale {
          // (Return and Esc too, while it's up: `HintSystem.finaleKeys`.)
          HintActions(main: .init(title: "Start browsing", id: "tour.card.finish", perform: finish), ink: ink, wide: true)
        } else if model.step == .dewAgentSetup {
          // Theirs to answer: no Show me, and no Skip tour (Not now is the way past it). The way on is the prompt in
          // Dew Agent's list the card points at; with AI off, "Turn on AI" first.
          HintActions(quiet: .init(title: "Not now", id: "tour.card.notNow", perform: notNow),
                      main: model.needsAI ? .init(title: "Turn on AI", id: "tour.card.goAhead", perform: goAhead) : nil,
                      ink: ink, grouped: HintLook.dots == .footer && HintLook.footer == .grouped)
        } else if model.step == .askDew, model.needsAI {
          // AI off: Not now goes on to the last card with AI still off; Turn on AI opens Settings at AI, and the card
          // is back when they are.
          HintActions(quiet: .init(title: "Not now", id: "tour.card.notNow", perform: notNow),
                      main: .init(title: "Turn on AI", id: "tour.card.showMe", perform: showMe),
                      ink: ink, grouped: HintLook.dots == .footer && HintLook.footer == .grouped)
        } else {
          HintActions(quiet: .init(title: "Skip tour", id: "tour.card.skip", perform: skip),
                      // (The sidebar step has nothing to do but read: "Next". Show me's own hop back: nothing to press.)
                      main: model.demo ? nil
                        // (Ask Dew with AI off: its Show me turns AI on first.)
                        : .init(title: model.needsAI ? "Turn on AI" : model.step == .sidebar ? "Next" : "Show me", id: "tour.card.showMe",
                                perform: showMe),
                      ink: ink, grouped: HintLook.dots == .footer && HintLook.footer == .grouped)
        }
      }
    }
    // Workspaces sits in the sidebar under the row: no wider than the sidebar (2026-11-22).
    .frame(width: model.step == .workspaces ? HintCardMetrics.narrowTextWidth : HintCardMetrics.textWidth, alignment: .leading)
    .padding(HintCardMetrics.padding)
    .padding(side.map { Edge.Set($0) } ?? [], HintCardMetrics.tipLength)
    // The words come in over the glass, which is there from the first frame (`HintCardSurface`).
    .modifier(HintAppears(stage: stage))
    .background { HintCardSurface(shape: shape, backdrop: backdrop, stage: stage) }
    .contentShape(shape)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Walkthrough")
    .accessibilityIdentifier("tour.card")
  }
}

/// "✓ Marked as done": a step's result, in its colour, the height of the buttons' row so the card doesn't change size.
struct TourResultLine: View {
  let text: String
  let colour: Color
  @Environment(Palette.self) private var palette
  @Environment(\.colorSchemeContrast) private var contrast

  var body: some View {
    Label(text, systemImage: "checkmark.circle.fill")
      .font(.system(size: 14, weight: .medium))
      .foregroundStyle(colour.readable(on: palette.background, minimum: contrast == .increased ? 7 : Contrast.text))
      .frame(maxWidth: .infinity, minHeight: HintButtonStyle.height, alignment: .leading)
      .accessibilityIdentifier("tour.card.result")
  }
}

/// Which step this is: the setup's dots (`SetupStepHeader`): this one a short bar in the step's colour, the ones
/// done darker than the ones to come.
struct TourStepDots: View {
  let index: Int
  let count: Int
  let colour: Color

  private func fill(_ i: Int, _ style: HintLook.DotStyle) -> Color {
    switch style {
    case .now: i == index ? colour : Color.primary.opacity(i < index ? 0.35 : 0.14)
    case .two, .small, .count: i == index ? colour : Color.primary.opacity(0.35)
    case .neutral: i == index ? Color.primary.opacity(0.7) : Color.primary.opacity(0.2)
    }
  }

  var body: some View {
    let style = HintLook.dotStyle
    // The dot's size, the current one's width, and the gap between them.
    let dot: CGFloat = style == .small ? 7 : style == .two ? 5 : 6
    let pill: CGFloat = style == .small ? 24 : style == .two ? 16 : 18
    HStack(spacing: style == .now ? 5 : 6) {
      if style == .count {
        // One bar in the step's colour, and the count in words.
        Capsule().fill(colour).frame(width: 18, height: 6)
        Text("\(index) of \(count)").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.primary.opacity(0.55))
      } else {
        ForEach(1...max(count, 1), id: \.self) { i in
          Capsule()
            .fill(fill(i, style))
            .frame(width: i == index ? pill : dot, height: dot)
        }
      }
    }
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Step \(index) of \(count)")
    .accessibilityIdentifier("tour.card.step")
  }
}
