import AppKit
import DewCore
import SwiftUI

/// The update card: "Dew 0.0.96 is here!", the version it came from, and what changed, on a solid card: white in a light
/// theme, dark in a dark one. It shows just the latest update. Got it (⏎) closes it; Earlier updates shows the
/// releases before it in the
/// same card, with Back (esc). Shown once after an update (`AppDelegate.presentWhatsNewIfNeeded`) and from What's New
/// in the app menu; what it holds is `WhatsNewCard` (`WhatsNewHistory.card(afterUpdateFrom:…)`, `menuCard`). Notes are
/// inline markdown (`code`, **bold**, *italic*). The notes area is one fixed height in both views, the update and
/// Earlier updates (`notesHeight`), so the card never changes size; it scrolls when longer and fades at the bottom only
/// while more is below. It opens with what the person reported that the update fixed
/// ("Fixed what you reported", "Added what you suggested": `DewFixedReports`), from their reports (looked at again as
/// it shows).
struct WhatsNewModalView: View {
  let card: WhatsNewCard
  var reports: ReportsStore?
  let onDismiss: () -> Void
  @Environment(Palette.self) private var palette
  /// On Earlier updates. Read once from `opensOnEarlier` (the `whatsnewearlier` UI scenario).
  @State private var showingEarlier = Self.opensOnEarlier
  /// More of the list is below / above what shows (the bottom / top fade is on).
  @State private var moreBelow = false
  @State private var moreAbove = false

  static var opensOnEarlier = false

  static let width: CGFloat = 500
  static let inset: CGFloat = 36
  /// A note's font size, the space between its wrapped lines, between notes, and under a release's heading.
  static let noteSize: CGFloat = 13.5
  static let noteLineSpacing: CGFloat = 2
  static let noteSpacing: CGFloat = 8
  static let headingSpacing: CGFloat = 6
  /// The notes area's height in both views: a release's heading over three notes of two lines each (
  /// the update and the earlier ones the same size, always six lines), from the
  /// fonts' line heights.
  static var notesHeight: CGFloat {
    func line(_ font: NSFont) -> CGFloat { (font.ascender - font.descender + font.leading).rounded(.up) }
    let heading = line(NSFont.systemFont(ofSize: noteSize, weight: .semibold))
    let note = 2 * line(NSFont.systemFont(ofSize: noteSize)) + noteLineSpacing
    return (heading + headingSpacing + 3 * note + 2 * noteSpacing).rounded(.up)
  }
  static let cornerRadius: CGFloat = 18
  static let iconSize: CGFloat = 44

  private var fixed: DewFixedReports {
    DewFixedReports.shown(reports?.reports ?? [], after: card.fixesAfter, currentBuild: card.fixesThrough)
  }

  private var title: String {
    let version = card.version.isEmpty ? (card.releases.first?.version ?? "") : card.version
    return version.isEmpty ? "Dew is up to date!" : "Dew \(version) is here!"
  }

  private var subtitle: String? {
    showingEarlier ? "Before Dew \(card.earlierBoundary)" : card.fromVersion.map { "Updated from \($0)" }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      notes
        .padding(.top, 18)
      buttonRow
        .padding(.top, 24)
    }
    .padding(Self.inset)
    .frame(width: Self.width, alignment: .leading)
    // The shadow is the card shape's alone: on the whole card it would draw under each part too (a grey haze round
    // the logo and the buttons).
    .background(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).fill(Color(rgba: inks.card))
      .shadow(color: .black.opacity(0.35), radius: 30, y: 16))
    .overlay(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous).strokeBorder(inks.edge, lineWidth: 1))
    .environment(\.colorScheme, dark ? .dark : .light)
    .modalKeyHandling(keyButtons)
    .accessibilityIdentifier("modal.whatsNew")
    .task { await reports?.refresh() }
    .onDisappear { reports?.quietFixes = nil }
  }

  // MARK: - Parts

  private var header: some View {
    VStack(alignment: .leading, spacing: 0) {
      UpdateCardLogo(size: Self.iconSize, dark: dark)
        .padding(.bottom, 14)
      Text(showingEarlier ? "Earlier updates" : title)
        .font(.system(size: 22, weight: .bold))
        .foregroundStyle(inks.ink)
        .fixedSize(horizontal: false, vertical: true)
        .e2eFrame("whatsNew.title")
      if let subtitle {
        Text(subtitle)
          .font(.system(size: 13))
          .foregroundStyle(inks.secondary)
          .padding(.top, 4)
      }
    }
  }

  private var notes: some View {
    Group {
      if showingEarlier {
        scrolling(earlierList).id("earlier")  // starts at its top
      } else {
        scrolling(latestList).id("latest")  // Back starts at its top
      }
    }
    .frame(height: Self.notesHeight)
    .e2eFrame("whatsNew.notes")
  }

  private func scrolling(_ content: some View) -> some View {
    ScrollView {
      content
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.trailing, 12)  // clear of the scroll bar
        .e2eFrame("whatsNew.list")
    }
    .scrollIndicators(.automatic)
    .onScrollGeometryChange(for: Bool.self) { geometry in
      geometry.visibleRect.maxY < geometry.contentSize.height - 1
    } action: { _, below in
      moreBelow = below
    }
    .onScrollGeometryChange(for: Bool.self) { geometry in
      geometry.visibleRect.minY > 1
    } action: { _, above in
      moreAbove = above
    }
    .mask {
      VStack(spacing: 0) {
        LinearGradient(colors: [.black.opacity(moreAbove ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
          .frame(height: 16)
        Color.black
        LinearGradient(colors: [.black, .black.opacity(moreBelow ? 0 : 1)], startPoint: .top, endPoint: .bottom)
          .frame(height: 32)
      }
    }
    .animation(Motion.scaled(.easeOut(duration: 0.15)), value: moreBelow)
    .animation(Motion.scaled(.easeOut(duration: 0.15)), value: moreAbove)
  }

  private var latestList: some View {
    VStack(alignment: .leading, spacing: 0) {
      let fixed = self.fixed
      if !fixed.problems.isEmpty { fixedSection("Fixed what you reported", fixed.problems.map(\.fixedLine), id: "whatsNew.fixed") }
      if !fixed.ideas.isEmpty { fixedSection("Added what you suggested", fixed.ideas.map(\.fixedLine), id: "whatsNew.added") }
      if !card.releases.isEmpty {
        if !fixed.isEmpty {
          Text(card.alsoLabel).font(.system(size: 13, weight: .semibold)).foregroundStyle(inks.secondary).padding(.bottom, 6)
        }
        releaseGroups(card.releases, headings: card.releasesNeedHeadings)
      }
    }
  }

  private var earlierList: some View {
    releaseGroups(card.earlier, headings: true)
  }

  private func releaseGroups(_ releases: [WhatsNewHistory.Release], headings: Bool) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      ForEach(releases, id: \.build) { release in
        VStack(alignment: .leading, spacing: Self.headingSpacing) {
          if headings {
            Text("Dew \(release.version)").font(.system(size: Self.noteSize, weight: .semibold)).foregroundStyle(inks.ink)
          }
          noteLines(release.notes)
        }
      }
    }
  }

  private func noteLines(_ notes: [String]) -> some View {
    VStack(alignment: .leading, spacing: Self.noteSpacing) {
      ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          Text("•").foregroundStyle(inks.bullet).frame(width: 10, alignment: .leading)
          Text(Self.rendered(note, dark: dark)).foregroundStyle(inks.ink).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: Self.noteSize))
        .lineSpacing(Self.noteLineSpacing)
      }
    }
  }

  private func fixedSection(_ title: String, _ lines: [String], id: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(inks.ink)
      ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
        HStack(alignment: .firstTextBaseline, spacing: 9) {
          Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(checkInk)
            .frame(width: 10, alignment: .leading)
          Text(line).foregroundStyle(inks.ink).fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: Self.noteSize))
        .lineSpacing(Self.noteLineSpacing)
      }
    }
    .padding(.bottom, 16)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }

  private var buttonRow: some View {
    let main = mainInks
    return HStack(spacing: 8) {
      if showingEarlier {
        UpdateCardButton(title: "Done", hint: "return", fill: accentFill, ink: main.label, hintInk: main.hint, action: onDismiss)
        UpdateCardButton(title: "Back", hint: "esc", fill: inks.secondaryFill, ink: inks.secondaryLabel, hintInk: inks.secondaryHint,
                         action: showLatest)
      } else {
        UpdateCardButton(title: "Got it", hint: "return", fill: accentFill, ink: main.label, hintInk: main.hint, action: onDismiss)
        if !card.earlier.isEmpty {
          UpdateCardButton(title: "Earlier updates", hint: nil, fill: inks.secondaryFill, ink: inks.secondaryLabel,
                           hintInk: inks.secondaryHint, action: showEarlier)
        }
      }
    }
  }

  private func showEarlier() { moreBelow = false; moreAbove = false; showingEarlier = true }
  private func showLatest() { moreBelow = false; moreAbove = false; showingEarlier = false }

  /// ⏎ is the main button; esc goes Back from Earlier updates, else closes.
  private var keyButtons: [ContentModalButton] {
    if showingEarlier {
      return [ContentModalButton(title: "Done", role: .mainAction, action: onDismiss),
              ContentModalButton(title: "Back", role: .cancelAction, action: showLatest)]
    }
    return [ContentModalButton(title: "Got it", role: .mainAction, action: onDismiss),
            ContentModalButton(title: "Close", role: .cancelAction, action: onDismiss)]
  }

  // MARK: - Colours

  /// The theme is dark (the card follows it).
  private var dark: Bool { palette.resolvedColorScheme == .dark }
  private var inks: UpdateCardInks { dark ? .dark : .light }

  /// The theme's accent as sRGB over the card, for the contrast maths only: the button and the ✓ draw `palette.accent`
  /// itself (a Display-P3 accent would shift if rebuilt from these components). The accent is never recoloured
  /// (2026-10-30): only the inks on and beside it change.
  private var accentRGBA: RGBA {
    guard let appearance = NSAppearance(named: dark ? .darkAqua : .aqua) else { return RGBA(r: 0.96, g: 0.38, b: 0.36) }
    return palette.accent.srgbRGBA(for: appearance).composited(over: inks.card)
  }

  private var accentFill: Color { palette.accent }

  /// The main button's label: white where it reaches 4.5:1 on the accent, else the more readable of near-black and
  /// white; its ⏎ hint in that ink at 80 % where that still reaches 3:1, else at full.
  private var mainInks: (label: Color, hint: Color) {
    let fill = accentRGBA
    let white = RGBA(r: 1, g: 1, b: 1)
    let label = white.contrastRatio(with: fill) >= Contrast.text ? white : fill.readableInk()
    let hintOpacity = label.minimumContrast(over: [fill], opacity: 0.8) >= Contrast.icon ? 0.8 : 1
    return (Color(rgba: label), Color(rgba: label).opacity(hintOpacity))
  }

  /// The ✓: the accent where it reaches 3:1 on the card, else the card's ink.
  private var checkInk: Color {
    accentRGBA.contrastRatio(with: inks.card) >= Contrast.icon ? accentFill : inks.ink
  }

  /// A note as inline markdown: whitespace kept, no blocks, links shown as their text (not clickable), `code` in the
  /// monospaced font a step smaller than the 13.5 pt notes (so it doesn't stretch the line) on a faint highlight. A note
  /// that doesn't parse shows as written.
  static func rendered(_ note: String, dark: Bool = false) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    guard var text = try? AttributedString(markdown: note, options: options) else { return AttributedString(note) }
    let runs = text.runs.map { (range: $0.range, link: $0.link != nil, code: $0.inlinePresentationIntent?.contains(.code) == true) }
    for run in runs {
      if run.link { text[run.range].link = nil }
      if run.code {
        text[run.range].backgroundColor = dark ? Color.white.opacity(0.12) : Color.black.opacity(0.07)
        text[run.range].font = Font.system(size: 12, design: .monospaced)
      }
    }
    return text
  }
}

/// The update card's colours, light (a white card) and dark. Contrast on each card: secondary text and hints ≥ 4.5:1,
/// the bullets ≥ 3:1.
struct UpdateCardInks {
  let card: RGBA
  let edge: Color
  let ink: Color
  let secondary: Color
  let bullet: Color
  let secondaryFill: Color
  let secondaryLabel: Color
  let secondaryHint: Color

  static let light = UpdateCardInks(
    card: RGBA(r: 1, g: 1, b: 1), edge: .black.opacity(0.08),
    ink: Color(red: 0.11, green: 0.11, blue: 0.12),  // #1C1C1E
    secondary: Color(red: 0.43, green: 0.43, blue: 0.45),  // #6E6E73, 5.07:1 on white
    bullet: Color(red: 0.56, green: 0.56, blue: 0.58),  // #8E8E93
    secondaryFill: Color(red: 0.94, green: 0.94, blue: 0.95),  // #F0F0F2
    secondaryLabel: Color(red: 0.23, green: 0.23, blue: 0.24),  // #3A3A3C
    secondaryHint: Color(red: 0.39, green: 0.39, blue: 0.40))  // #636366, 5.26:1 on #F0F0F2

  static let dark = UpdateCardInks(
    card: RGBA(r: 0.15, g: 0.15, b: 0.16), edge: .white.opacity(0.10),  // #262629
    ink: Color(red: 0.95, green: 0.95, blue: 0.96),  // #F2F2F4
    secondary: Color(red: 0.63, green: 0.63, blue: 0.65),  // #A1A1A6, 5.9:1 on #262629
    bullet: Color(red: 0.56, green: 0.56, blue: 0.58),  // #8E8E93, about 4.6:1
    secondaryFill: Color(red: 0.23, green: 0.23, blue: 0.24),  // #3A3A3C
    secondaryLabel: Color(red: 0.90, green: 0.90, blue: 0.92),  // #E5E5EA
    secondaryHint: Color(red: 0.68, green: 0.68, blue: 0.70))  // #AEAEB2, 5.1:1 on #3A3A3C
}

/// The card's icon: Dew's logo tile, the icon picked in Settings › App icon, in the card's look (Light on the white
/// card, Dark on the dark one), with the sign-in card's edge (SignInCard: corner 0.225 of the tile, a 7 % hairline).
private struct UpdateCardLogo: View {
  let size: CGFloat
  let dark: Bool

  var body: some View {
    DewImage.logoIcon(AppIconController.shared.choice.rawValue)
      .resizable().interpolation(.high).aspectRatio(1, contentMode: .fit)
      .environment(\.colorScheme, dark ? .dark : .light)
      .frame(width: size, height: size)
      .overlay {
        RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
          .strokeBorder(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.07), lineWidth: 0.5)
      }
      .accessibilityHidden(true)
  }
}

/// The update card's buttons: 40 tall, 9 pt corners, hugging their title with 16 pt each side, a key hint ("⏎",
/// "esc") after the title.
private struct UpdateCardButton: View {
  let title: String
  let hint: String?
  let fill: Color
  let ink: Color
  let hintInk: Color
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 18) {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink)
        if let hint {
          Group {
            if hint == "return" { Image(systemName: "return").font(.system(size: 11, weight: .medium)) } else { Text(hint).font(.system(size: 12)) }
          }
          .foregroundStyle(hintInk)
        }
      }
      .padding(.horizontal, 16)
      .frame(height: 40)
      .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(fill))
      .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .accessibilityIdentifier("promptModal.button.\(title)")
    .e2eFrame("promptModal.button.\(title)")
  }
}
