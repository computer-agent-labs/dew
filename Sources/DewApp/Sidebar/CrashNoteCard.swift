import AppKit
import DewCore
import SwiftUI

/// "🩹 Dew quit unexpectedly" / "Report saved on this Mac only." / [Show report] / ✕ under the pages on the launch after
/// the app quit unexpectedly (`CrashNote`, 2026-10-30): where "✨ Update ready" lives, in the same
/// embossed card (`UpdateReadyCard`). Show report opens Finder with the report selected; it and ✕ both put the
/// note away for good. Pages that crashed give "A page crashed last time" with ✕ only. While it shows, the Update ready
/// card waits under it (`TabColumnView`). Report it opens Help's send sheet with the crash report ticked;
/// the note goes once that's sent.
struct CrashNoteCard: View {
  let note: CrashNote
  /// Show report (true) or ✕ (false).
  let act: (_ showReport: Bool) -> Void
  /// Report it.
  var report: (() -> Void)?
  @Environment(Palette.self) private var palette

  /// The emoji's width and the gap after it: the lines under the title start where it does (the design's 25 pt).
  private static let emojiWidth: CGFloat = 19
  private static let gap: CGFloat = 6

  var body: some View {
    // The design is 13 pt at the 246 pt column. The pages' column can be 142 to 282 pt wide, so narrower ones get 12 pt,
    // then a title on two lines.
    ViewThatFits(in: .horizontal) {
      card(size: 13, wraps: false)
      card(size: 12, wraps: false)
      card(size: 12, wraps: true)
    }
    .background { EmbossedCardBackground() }
    .transition(.move(edge: .bottom).combined(with: .opacity))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sidebar.crashNote")
    .e2eFrame("sidebar.crashNote")
  }

  private func card(size: CGFloat, wraps: Bool) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: wraps ? .top : .center, spacing: Self.gap) {
        Text("🩹")
          .frame(width: Self.emojiWidth, alignment: .leading)
        Text(note.title)
          .foregroundStyle(Color.primary.opacity(0.85))
          .lineLimit(wraps ? 2 : 1)
          .fixedSize(horizontal: !wraps, vertical: wraps)
          .accessibilityIdentifier("sidebar.crashNote.title")
        Spacer(minLength: 4)
        CrashNoteCloseButton { act(false) }
      }
      .font(.system(size: size))
      VStack(alignment: .leading, spacing: 0) {
        Text(note.detail)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .lineLimit(wraps ? 2 : 1)
          .fixedSize(horizontal: !wraps, vertical: wraps)
          .padding(.top, 3)
        if report != nil || note.hasReport {
          let buttons = Group {
            if let report {
              CrashNoteButton(title: "Report it", id: "sidebar.crashNote.reportIt", main: true, action: report)
            }
            if note.hasReport {
              CrashNoteButton(title: "Show report", id: "sidebar.crashNote.showReport", main: report == nil) { act(true) }
            }
          }
          if wraps {
            VStack(alignment: .leading, spacing: 6) { buttons }.padding(.top, 9)
          } else {
            HStack(spacing: 6) { buttons }.padding(.top, 9)
          }
        }
      }
      .padding(.leading, Self.emojiWidth + Self.gap)
    }
    .padding(EdgeInsets(top: 10, leading: 12, bottom: 11, trailing: 10))
  }
}

/// Report it and Show report: the Update ready card's button (24 pt, r6, 12 pt bold); the main one in the browser's
/// main-action colours, the other in its secondary ones.
private struct CrashNoteButton: View {
  let title: String
  let id: String
  let main: Bool
  let action: () -> Void
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    let colors = ActionButtonStyle.colors(for: main ? .mainAction : .secondaryAction, background: palette.background, accent: palette.accent)
    Button(action: action) {
      Text(title)
        .font(.system(size: 12, weight: .bold))
        .foregroundStyle(hovering ? colors.hoveredForeground : colors.foreground)
        .lineLimit(1)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(hovering ? colors.hoveredBackground : colors.background))
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.dewPlain)
    .fixedSize()
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}

/// ✕: 18 pt, its glyph in the secondary colour, a faint chip under it on hover (r5).
private struct CrashNoteCloseButton: View {
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark")
        .font(.system(size: 9.5, weight: .bold))
        .foregroundStyle(Color.secondary.opacity(0.9))
        .frame(width: 18, height: 18)
        .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
          .fill(Color.primary.opacity(hovering ? 0.07 : 0)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .accessibilityLabel("Close")
    .accessibilityIdentifier("sidebar.crashNote.close")
    .e2eFrame("sidebar.crashNote.close")
  }
}
