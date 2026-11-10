import DewCore
import SwiftUI

/// "What's new in 0.0.4": one line per change, grouped by version when several updates are shown at once (the app
/// skipped some). Shown once after an update (`AppDelegate.presentWhatsNewIfNeeded`) and from What's New… in the app
/// menu. Notes are inline markdown (`code`, **bold**, *italic*); a list taller than the cap scrolls, and fades at the
/// bottom until it's scrolled to the end. It opens with what the person reported that these releases fixed ("Fixed what
/// you reported", "Added what you suggested": `DewFixedReports`), from their reports (looked at again as it shows).
struct WhatsNewModalView: View {
  let releases: [WhatsNewHistory.Release]
  /// The build the person updated from (fixes after it, up to this build, are listed); nil from the menu: the oldest
  /// release shown, inclusive.
  var since: Int?
  var reports: ReportsStore?
  let onDismiss: () -> Void
  @Environment(Palette.self) private var palette
  /// More of the list is below what shows (the bottom fade is on).
  @State private var moreBelow = false

  /// This app's build (E2E gives a development build, which has none, a published one's).
  static var currentBuild: () -> Int? = { AppVersion.build() }

  private var fixed: DewFixedReports {
    DewFixedReports.shown(reports?.reports ?? [], after: since ?? (releases.map(\.build).min().map { $0 - 1 }), currentBuild: Self.currentBuild())
  }

  private var title: String {
    releases.first.map { "What's new in \($0.version)" } ?? "What's new in \(AppVersion.display().split(separator: " ").first.map(String.init) ?? "Dew")"
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Got it", role: .mainAction, action: onDismiss)]
  }

  var body: some View {
    ContentModalCard(title: title, icon: .icon("sparkles"), buttons: buttons) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          let fixed = self.fixed
          if !fixed.problems.isEmpty { section("Fixed what you reported", fixed.problems.map(\.fixedLine), id: "whatsNew.fixed") }
          if !fixed.ideas.isEmpty { section("Added what you suggested", fixed.ideas.map(\.fixedLine), id: "whatsNew.added") }
          ForEach(releases, id: \.build) { release in
            VStack(alignment: .leading, spacing: 6) {
              if releases.count > 1 || !fixed.isEmpty {
                Text(release.version).font(.body.weight(.semibold))
              }
              ForEach(Array(release.notes.enumerated()), id: \.offset) { _, note in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                  Text("•").foregroundStyle(.secondary)
                  Text(Self.rendered(note)).fixedSize(horizontal: false, vertical: true)
                }
              }
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .onScrollGeometryChange(for: Bool.self) { geometry in
        geometry.visibleRect.maxY < geometry.contentSize.height - 1
      } action: { _, below in
        moreBelow = below
      }
      .mask {
        VStack(spacing: 0) {
          Color.black
          LinearGradient(colors: [.black, .black.opacity(moreBelow ? 0 : 1)], startPoint: .top, endPoint: .bottom)
            .frame(height: 28)
        }
      }
      .animation(.easeOut(duration: 0.15), value: moreBelow)
      .frame(maxHeight: 320)
      .fixedSize(horizontal: false, vertical: true)
    }
    .modalKeyHandling(buttons + [ContentModalButton(title: "Close", role: .cancelAction, action: onDismiss)])
    .accessibilityIdentifier("modal.whatsNew")
    .task { await reports?.refresh() }
    .onDisappear { reports?.quietFixes = nil }
  }

  private func section(_ title: String, _ lines: [String], id: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.body.weight(.semibold))
      ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Image(systemName: "checkmark.circle.fill").font(.caption).foregroundStyle(palette.accent)
          Text(line).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }

  /// A note as inline markdown: whitespace kept, no blocks, links shown as their text (not clickable), `code` in the
  /// monospaced font on a faint highlight. A note that doesn't parse shows as written.
  static func rendered(_ note: String) -> AttributedString {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
    guard var text = try? AttributedString(markdown: note, options: options) else { return AttributedString(note) }
    let runs = text.runs.map { (range: $0.range, link: $0.link != nil, code: $0.inlinePresentationIntent?.contains(.code) == true) }
    for run in runs {
      if run.link { text[run.range].link = nil }
      if run.code { text[run.range].backgroundColor = Color.primary.opacity(0.09) }
    }
    return text
  }
}
