import DewCore
import SwiftUI

/// A History (⌘Y) row (picks, 2026-11-02):
/// 45 pt, the title, then the site (the full address on the highlighted row), the time at the end, or "Open ›" when
/// highlighted. The highlighted row's icon turns into a box that picks the page; once one is picked, every icon is a box
/// (☐ / ☒), as the sidebar's select mode shows them.
struct LazySearchHistoryRow: View {
  let model: LazySearchModel
  let option: LazySearchOption
  let highlighted: Bool
  /// A modifier's tint on the highlight (⌥ Replace, ⇧ Split), else nil: one neutral pill in every state.
  let highlightColor: Color?
  let actionText: String
  let picked: Bool
  let picking: Bool
  /// Fill of a picked row that isn't highlighted (the accent, quieter than the highlight).
  let pickedTint: Color
  var wantsAccent = false
  /// Slid out past the right edge: removed and going, or brought back by Undo and about to slide in.
  var slidOut = false

  /// The address without its scheme and "www.", as History shows it on the highlighted row.
  private var address: String {
    guard let url = option.url else { return option.subtitle ?? "" }
    return url.absoluteString.strip(prefix: "http://").strip(prefix: "https://").strip(prefix: "www.")
  }

  private var showsBox: Bool { picking || highlighted }

  var body: some View {
    HStack(spacing: 12) {
      ZStack {
        if showsBox, case .historyVisit(let url) = option.action {
          Button { model.toggleHistoryPick(url) } label: {
            Image(systemName: picked ? "xmark.square.fill" : "square")
              .frame(width: Metrics.leftIconWidth, height: Metrics.leftIconWidth)
              .contentShape(Rectangle())
          }
          .tabActionStyle(.icon)
          .frame(height: Metrics.leftIconWidth)
          // In the row's lane: moving down the boxes, each one's tooltip waits.
          .dewToolTip(picked ? "Unpick" : "Pick to remove", side: .leading)
          .accessibilityIdentifier("lazySearch.historyBox")
        } else {
          CommandRowIcon(icon: option.icon, wantsAccent: wantsAccent)
        }
      }
      // The favicon's 20 pt slot: the 25 pt box hangs over it, so the text never moves.
      .frame(width: CommandRowIcon.size)

      HStack(spacing: highlighted ? 24 : 6) {
        Text(verbatim: option.title)
          .lineLimit(1)
          .font(.system(size: 13, weight: .regular))
          .foregroundColor(.primary)
          .layoutPriority(1)
        // A page found by its words (Hindsight) shows the passage around them, highlighted or not: it's why it's here.
        let passage = option.id.hasPrefix(LazySearchModel.keptRowIDPrefix)
        Text(verbatim: highlighted && !passage ? address : option.subtitle ?? "")
          .lineLimit(1)
          .truncationMode(highlighted && !passage ? .middle : .tail)
          .font(.system(size: 13, weight: .regular))
          .foregroundColor(.secondary)
          .frame(minWidth: highlighted ? 140 : 70, alignment: .leading)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if highlighted && !picking {
        HStack(spacing: 4) {
          Text(actionText).foregroundColor(.secondary).fontWeight(.medium)
          Image(systemName: "chevron.right")
            .font(.body.weight(.semibold))
            .foregroundColor(.secondary)
            .frame(width: 16, height: 16)
        }
      } else if let time = option.rightText {
        Text(verbatim: time)
          .font(.system(size: 13).monospacedDigit())
          .foregroundColor(.secondary)
          .lineLimit(1)
      }
    }
    .padding(.vertical, 3)
    .frame(height: 45)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
    .background {
      if highlighted {
        LazySearchHighlight(tint: highlightColor)
      } else if picked {
        pickedTint.smoothCornerRadius(8)
      }
    }
    .dewToolTipLane()
    .padding(.horizontal, 8)
    // Only the fold and the slide animate: the highlight, "Open ›" and the address change at once (cross-fading them
    // in place overlapped "Open" and the time).
    .transaction { $0.animation = nil }
    .modifier(HistoryRowSlide(progress: slidOut ? 1 : 0))
    .contentShape(Rectangle())
    .accessibilityElement(children: .contain)
    .accessibilityAddTraits(picked ? .isSelected : [])
  }
}

extension LazySearchHistoryRow: Equatable {
  nonisolated static func == (lhs: LazySearchHistoryRow, rhs: LazySearchHistoryRow) -> Bool {
    MainActor.assumeIsolated {
      lhs.model === rhs.model && lhs.option == rhs.option && lhs.highlighted == rhs.highlighted
        && lhs.highlightColor == rhs.highlightColor && lhs.actionText == rhs.actionText && lhs.picked == rhs.picked
        && lhs.picking == rhs.picking && lhs.pickedTint == rhs.pickedTint && lhs.wantsAccent == rhs.wantsAccent
        && lhs.slidOut == rhs.slidOut
    }
  }
}

/// What History's header shows in place of "⇧ Split Screen" while pages are picked: "3 selected", then Remove (in the ⌘
/// pill's look, with its key) and Cancel. As Chrome's history swaps its search bar for a Delete bar.
struct HistoryPickBar: View {
  let count: Int
  let tint: Color
  let remove: () -> Void
  let cancel: () -> Void
  @State private var hoveringRemove = false
  @State private var hoveringCancel = false

  var body: some View {
    HStack(spacing: 8) {
      Text("\(count) selected")
        .font(.body.weight(.medium))
        .foregroundStyle(.primary)
        .monospacedDigit()
        .lineLimit(1)
        .accessibilityIdentifier("lazySearch.historyPickCount")
      Button(action: remove) {
        HStack(spacing: 4) {
          Text("Remove").fontWeight(.medium)
          Text("⌥⌘⌫").font(.body.weight(.medium)).opacity(0.7)
        }
        .foregroundStyle(hoveringRemove ? Color.primary : Color.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(tint.opacity(hoveringRemove ? 0.3 : 0.12).smoothCornerRadius(5))
        .contentShape(Rectangle())
      }
      .buttonStyle(.dewPlain)
      .cmdHover { hoveringRemove = $0 }
      .dewToolTip("Remove the picked pages from history", shortcut: Shortcut(.delete, [.command, .option]).strings, side: .above)
      .accessibilityIdentifier("lazySearch.historyRemovePicked")
      .e2eFrame("lazySearch.historyRemovePicked")
      Button(action: cancel) {
        Text("Cancel")
          .fontWeight(.medium)
          .foregroundStyle(Color.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 4)
          .background(Color.primary.opacity(hoveringCancel ? 0.08 : 0).smoothCornerRadius(Metrics.tabActionCornerRadius))
          .contentShape(Rectangle())
      }
      .buttonStyle(.dewPlain)
      .cmdHover { hoveringCancel = $0 }
      .dewToolTip("Unpick all", shortcut: ["esc"], side: .above)
      .accessibilityIdentifier("lazySearch.historyCancelPicks")
    }
    .animationWrapper(.fastSnap, value: hoveringRemove)
  }
}

/// History's last line after a search: "Remove all 12 results", every page the search finds (pick, 2026-11-02).
struct HistoryRemoveResultsButton: View {
  let count: Int
  let remove: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: remove) {
      Text(count == 1 ? "Remove this result" : "Remove all \(count) results")
        .foregroundColor(Color.secondary.opacity(hovering ? 1 : 0.8))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.primary.opacity(hovering ? 0.08 : 0).smoothCornerRadius(Metrics.tabActionCornerRadius))
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .cmdHover { hovering = $0 }
    .dewToolTip("Remove every page this search finds from history")
    .accessibilityIdentifier("lazySearch.historyRemoveResults")
    .e2eFrame("lazySearch.historyRemoveResults")
  }
}

/// A History row going (Remove) or coming back (Undo): it slides out to the right, its own width, fading on the way,
/// clipped by the card's edge (2026-11-03). An offset, not a frame: the list is a lazy stack past 20 rows, which
/// doesn't re-measure a row. Progress 0 is the row in place.
nonisolated private struct HistoryRowSlide: ViewModifier, Animatable {
  var progress: Double
  var animatableData: Double {
    get { progress }
    set { progress = newValue }
  }

  func body(content: Content) -> some View {
    let progress = progress
    content
      .visualEffect { content, proxy in content.offset(x: proxy.size.width * progress) }
      .opacity(1 - progress * 0.7)
  }
}
