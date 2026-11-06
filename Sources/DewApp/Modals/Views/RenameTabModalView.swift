import DewCore
import SwiftUI

/// `.renameTab(tabID:)`: a 60 pt field row (not the list chrome) with a favicon well and a
/// system 20 pt light field. ⏎ trims and commits via `context.renameTab`, shows "Done 🎉", then dismisses after
/// 0.5 s (repeated ⏎ while celebrating is ignored); ⎋ dismisses without committing.
struct RenameTabModalView: View {
  @Environment(\.commandEnvironment) private var env
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }

  /// The 14 pt of the Lazy Search bar it looks like (the old 8 pt card radius before).
  static let cornerRadius: CGFloat = 14

  let tabID: UUID

  @State private var text: String
  @State private var taskComplete = false

  init(tabID: UUID, initialText: String) {
    self.tabID = tabID
    self._text = State(initialValue: initialText)
  }

  private var tab: TabSummary? { env?.context.tab(tabID) }

  private func commit() {
    guard !taskComplete, let env else { return }
    env.context.renameTab(tabID, title: text.trimmingCharacters(in: .whitespaces))
    taskComplete = true
    let modalID = env.modals.modalID
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: 500_000_000)
      // Another modal opened meanwhile (⌘K) stays up.
      if env.modals.modalID == modalID { env.modals.dismiss() }
    }
  }

  var body: some View {
    ModalTextFieldHeader(celebratingCompletion: true, taskComplete: taskComplete) {
      ZStack {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
          .foregroundColor(theme.background.highlighted(.low))
          .frame(width: 31, height: 31)

        IconGlyph(icon: tab?.faviconURL.map { .image($0, fallback: "safari") } ?? .symbol("safari"),
                  color: text.isEmpty ? .secondary : .primary, size: 25)
          // A private page's icon only from this Mac.
          .environment(\.commandImagesOffline, tab?.isPrivate == true)
      }
      .padding(.trailing, 12)

      NavigableTextField(
        placeholder: tab?.title ?? "", text: $text, fontSize: 20, fontWeight: .light, insertionColor: theme.accent,
        options: .init(numberOfOptions: 1, wrapAround: false, highlightedIndex: .constant(0), allowComplete: false, choose: { _ in commit() }),
        cancel: { env?.modals.dismiss() }, disabled: taskComplete)
        .clipped()
    }
    .background(theme.background)
    .panelOverlay(showOverlay: true, cornerRadius: Self.cornerRadius)
  }
}
