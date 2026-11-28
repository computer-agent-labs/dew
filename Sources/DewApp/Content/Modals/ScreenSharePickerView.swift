import AppKit
import DewCore
import SwiftUI

/// Dew's screen share picker (`ScreenSharePicker`, Chromium patch 0053): a page asks to share the screen and the person
/// picks one of the window's pages, a window or the entire screen; a window or a screen is then picked in macOS's own
/// picker. The card is the prompts' own (`ContentModalCard`, wide); a page asking for itself (`preferCurrentTab`) gets
/// the skinny card with only that page ("Share this page?"). The AppKit twin's is `TwinScreenSharePicker`.
struct ScreenSharePickerView: View {
  let request: any MediaCaptureRequest
  let picker: ScreenSharePicker
  let onDismiss: () -> Void

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var choice: ScreenSharePicker.Choice?
  @State private var sound: [ScreenShareKind: Bool] = [:]
  @State private var hovered: ScreenSharePicker.Choice?
  /// The room around the card (a pane's, a mini-window's): under the wide card's width the picker drops its picture
  /// column (a side pane grows to fit the whole picker first, `SideCardFit`).
  @Environment(\.modalCardRoom) private var cardRoom

  /// The list beside the chosen page's picture, or the list alone where the wide card doesn't fit.
  private var showsPicture: Bool { cardRoom >= Metrics.modalWidthWide }

  init(request: any MediaCaptureRequest, picker: ScreenSharePicker, onDismiss: @escaping () -> Void) {
    self.request = request
    self.picker = picker
    self.onDismiss = onDismiss
    _choice = State(initialValue: picker.initialChoice)
  }

  private var soundOn: Bool {
    guard let choice, picker.offersSound(for: choice) else { return false }
    return sound[choice.kind] ?? picker.soundOnByDefault(for: choice)
  }

  // Each answer waits out the card's answer guard (`PageCards.answerWaiting`), as a site question's answers do.
  private func share() {
    guard !PageCards.answerWaiting(screenShare: request), let choice, let source = picker.source(for: choice) else { return }
    request.share(source, sound: soundOn)
    onDismiss()
  }

  private func refuse() {
    guard !PageCards.answerWaiting(screenShare: request) else { return }
    request.respond(allowed: [], remember: false)
    onDismiss()
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: ScreenSharePicker.shareTitle, role: .mainAction, shortcutEnabled: choice != nil,
                        testID: "modal.screenShare.share") { share() },
     ContentModalButton(title: ScreenSharePicker.refuseTitle, role: .cancelAction, testID: "modal.screenShare.refuse") { refuse() }]
  }

  var body: some View {
    Group {
      if picker.isThisPageOnly {
        ContentModalCard(title: PromptCopy.host(request.origin), icon: .icon(ScreenSharePicker.sharingIcon),
                         text: ScreenSharePicker.thisPagePrompt, buttons: buttons, contentSpacing: 12, buttonsSideBySide: true,
                         textTopPadding: ScreenSharePicker.promptTopPadding) {
          VStack(alignment: .leading, spacing: 12) {
            if let page = picker.pages.first { ScreenSharePagePicture(page: page, height: 150) }
            soundBox
          }
        }
      } else {
        ContentModalCard(title: PromptCopy.host(request.origin), icon: .icon(ScreenSharePicker.sharingIcon),
                         text: ScreenSharePicker.prompt, buttons: buttons, contentSpacing: 12,
                         width: showsPicture ? Metrics.modalWidthWide : Metrics.modalWidthSkinny,
                         buttonsSideBySide: true, textTopPadding: ScreenSharePicker.promptTopPadding) {
          VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
              if showsPicture {
                list.frame(width: 250)
                preview
              } else {
                list
              }
            }
            .frame(height: ScreenSharePickerMetrics.bodyHeight)
            soundBox
          }
        }
      }
    }
    .modalKeyHandling(buttons)
    .background(ContentKeyMonitor { event in moveChoice(event) })
    .accessibilityIdentifier("modal.screenShare")
  }

  // MARK: List

  /// The pages scroll; A window and Entire screen stay under them, always in sight.
  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !picker.pages.isEmpty {
        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            Text(ScreenSharePicker.pagesSection)
              .font(.system(size: 12, weight: .semibold))
              .foregroundStyle(.secondary)
              .padding(.horizontal, 8)
              .padding(.bottom, 2)
            ForEach(picker.pages) { page in
              row(.page(page.id), title: page.title) {
                if let tab = app.library.tab(withID: page.id) { TabFaviconView(tab: tab) } else { FaviconPlaceholder(size: 15) }
              }
            }
          }
          .padding([.horizontal, .top], 6)
          .padding(.bottom, 2)
        }
        .scrollIndicators(.automatic)
        if picker.offersWindow || picker.offersScreen {
          Divider().padding(.horizontal, 14).padding(.vertical, 4)
        }
      }
      VStack(alignment: .leading, spacing: 2) {
        if picker.offersWindow { systemRow(.window, title: ScreenSharePicker.windowLabel, icon: ScreenSharePicker.windowIcon) }
        if picker.offersScreen { systemRow(.screen, title: ScreenSharePicker.screenLabel, icon: ScreenSharePicker.screenIcon) }
      }
      .padding([.horizontal, .bottom], 6)
      .padding(.top, picker.pages.isEmpty ? 6 : 0)
      if picker.pages.isEmpty { Spacer(minLength: 0) }
    }
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
  }

  private func systemRow(_ choice: ScreenSharePicker.Choice, title: String, icon: String) -> some View {
    row(choice, title: title) {
      Image(systemName: icon).font(.system(size: 13)).foregroundStyle(.secondary)
    }
  }

  /// A page row's look (design rule K13): 36 tall, radius 10, its icon 15 in a 25 slot, title 13; the choice is the raised key in the
  /// accent at 25 % (design rule G14), a hovered row two thirds of that, flat.
  private func row<Icon: View>(_ rowChoice: ScreenSharePicker.Choice, title: String, @ViewBuilder icon: () -> Icon) -> some View {
    let isChosen = choice == rowChoice
    let shape = RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius, style: .continuous)
    return Button { choice = rowChoice } label: {
      HStack(spacing: 4) {
        icon().frame(width: 15, height: 15).frame(width: 25)
        Text(title).font(.system(size: 13)).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 4)
      }
      .frame(height: 36)
      .padding(.trailing, 8)
      .contentShape(shape)
      .background {
        shape.fill(isChosen ? rowTint(0.25) : hovered == rowChoice ? rowTint(0.25 * 2 / 3) : .clear)
          .keyEdge(isChosen, cornerRadius: Metrics.tabRowCornerRadius)
          .embossed(isChosen)
      }
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — highlights the row (its click is the row's button)
    .onHover { hovered = $0 ? rowChoice : (hovered == rowChoice ? nil : hovered) }
    .accessibilityAddTraits(isChosen ? .isSelected : [])
    .accessibilityIdentifier(ScreenSharePickerMetrics.identifier(for: rowChoice, picker: picker))
    .e2eFrame(ScreenSharePickerMetrics.identifier(for: rowChoice, picker: picker))
  }

  private func rowTint(_ opacity: Double) -> Color {
    if let neutral = palette.neutralSelection?.page { return opacity >= 0.25 ? neutral : palette.frameHighlight }
    return palette.accent.opacity(opacity)
  }

  // MARK: Preview

  @ViewBuilder private var preview: some View {
    VStack(spacing: 8) {
      switch choice {
      case .page(let id):
        if let page = picker.page(id) { ScreenSharePagePicture(page: page, height: nil) }
      case .window, .screen:
        Spacer(minLength: 0)
        Image(systemName: choice == .window ? ScreenSharePicker.windowIcon : ScreenSharePicker.screenIcon)
          .font(.system(size: 30, weight: .regular))
          .foregroundStyle(.secondary)
        if let next = choice.flatMap({ ScreenSharePicker.nextStep(for: $0.kind) }) {
          Text(next).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        Spacer(minLength: 0)
      case nil:
        Spacer(minLength: 0)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
  }

  // MARK: Sound

  /// The sound row: the switch where the choice offers sound (the kit's switch, design rule K21: small, the accent when on), with a
  /// speaker that says the state at a glance; the note where the engine shares the Mac's sound anyway; for a choice
  /// with neither, its place kept empty, so nothing moves as the choice does (design rule S4).
  @ViewBuilder private var soundBox: some View {
    if picker.reservesSoundRow {
      ZStack(alignment: .leading) {
        if let choice, picker.offersSound(for: choice) {
          soundRow(ScreenSharePicker.soundLabel(for: choice.kind), on: soundOn) {
            SettingsSwitch(ScreenSharePicker.soundLabel(for: choice.kind), testID: "modal.screenShare.sound",
                           isOn: Binding(get: { soundOn }, set: { sound[choice.kind] = $0 }))
          }
        } else if let note = choice.flatMap({ picker.soundNote(for: $0) }) {
          soundRow(note, on: true, secondary: true) { EmptyView() }
        }
        // The row's height whatever shows.
        soundRow(ScreenSharePicker.soundLabel(for: .page), on: true) {
          SettingsSwitch(ScreenSharePicker.soundLabel(for: .page), isOn: .constant(false))
        }
        .hidden().accessibilityHidden(true)
      }
    }
  }

  /// The speaker (`ScreenSharePicker.soundIcon(on:)`, the secondary colour: state, not an accent), the words, the control
  /// at the row's end.
  private func soundRow<Control: View>(_ text: String, on: Bool, secondary: Bool = false, @ViewBuilder control: () -> Control) -> some View {
    HStack(spacing: 8) {
      Image(systemName: ScreenSharePicker.soundIcon(on: on))
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
        .frame(width: 18)
        .accessibilityHidden(true)
      Text(text).font(.system(size: 13)).foregroundStyle(secondary ? .secondary : .primary)
      Spacer(minLength: 8)
      control()
    }
    .padding(.horizontal, 4)
  }

  /// ↑ / ↓ move the choice (the first or last when none).
  private func moveChoice(_ event: NSEvent) -> Bool {
    guard event.keyCode == 125 || event.keyCode == 126,
          event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
          !(event.window?.firstResponder is NSText) else { return false }
    let all = picker.choices
    guard !all.isEmpty else { return false }
    let down = event.keyCode == 125
    let index = choice.flatMap { all.firstIndex(of: $0) }
    let next = index.map { min(max($0 + (down ? 1 : -1), 0), all.count - 1) } ?? (down ? 0 : all.count - 1)
    choice = all[next]
    return true
  }
}

enum ScreenSharePickerMetrics {
  /// The list and the picture beside it.
  static let bodyHeight: CGFloat = 260

  static func identifier(for choice: ScreenSharePicker.Choice, picker: ScreenSharePicker) -> String {
    switch choice {
    case .page(let id): return "modal.screenShare.page.\(picker.pages.firstIndex { $0.id == id } ?? -1)"
    case .window: return "modal.screenShare.window"
    case .screen: return "modal.screenShare.screen"
    }
  }
}

/// A page's picture in the picker (`ScreenSharePictures`), else its icon; its site under it.
struct ScreenSharePagePicture: View {
  let page: ScreenSharePicker.Page
  /// Fixed (the skinny card's), nil: as tall as it's given.
  let height: CGFloat?

  @Environment(AppState.self) private var app
  @State private var image: NSImage?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ZStack {
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04))
        if let image {
          Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else if let tab = app.library.tab(withID: page.id) {
          TabFaviconView(tab: tab, size: 30, cornerRadius: 6)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: height ?? .infinity)
      .frame(height: height)
      Text(page.host).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
    }
    .task(id: page.id) { image = await ScreenSharePictures.picture(of: page, app: app) }
  }
}
