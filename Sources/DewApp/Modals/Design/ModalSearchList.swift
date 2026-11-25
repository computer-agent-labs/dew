import Observation
import DewCore
import SwiftUI

/// A row of a list modal.
struct ModalOption: Identifiable {
  var id = UUID()
  var title: String
  var subtitle: String?
  var rightText: String?
  var icon: IconSpec
  var iconColor: Color?
  var iconSize: CGFloat?
  var applyCircleMask = true
  var shortcutLabels: [String]?
  var disabled = false
  var action: @MainActor () -> Void
  /// What ⌥⏎ or an ⌥-click does instead (the shelf picker's "Also here"), and what the highlighted row says while ⌥ is
  /// held. Nil: ⌥ chooses as a plain pick does.
  var optionAction: (@MainActor () -> Void)?
  var optionRightText: String?

  init(id: UUID = UUID(), title: String, subtitle: String? = nil, rightText: String? = nil, icon: IconSpec, iconColor: Color? = nil,
       iconSize: CGFloat? = nil, applyCircleMask: Bool = true, shortcutLabels: [String]? = nil, disabled: Bool = false,
       optionRightText: String? = nil, optionAction: (@MainActor () -> Void)? = nil, action: @escaping @MainActor () -> Void) {
    self.id = id; self.title = title; self.subtitle = subtitle; self.rightText = rightText; self.icon = icon; self.iconColor = iconColor
    self.iconSize = iconSize; self.applyCircleMask = applyCircleMask; self.shortcutLabels = shortcutLabels; self.disabled = disabled; self.action = action
    self.optionRightText = optionRightText; self.optionAction = optionAction
  }

  /// ⌥ held for the event choosing it (⌥⏎, an ⌥-click), or now.
  @MainActor static var optionHeld: Bool {
    (NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags).contains(.option)
  }
}

/// Keyboard/mouse highlight shared by the list and the text field: a hover takes the highlight only
/// once the pointer has moved since the rows last changed under it (`RestingPointer`: the list appeared, the text changed,
/// the keyboard scrolled it).
@MainActor
@Observable
final class HighlightState {
  var index = 0
  /// ⌥ is held: rows with an `optionAction` say what it does (`optionRightText`).
  var optionHeld = false
  @ObservationIgnored var byMouse = false
  @ObservationIgnored private var pointer = RestingPointer()

  /// Made as the list is: it appears under the pointer where it is now.
  init() { pointer.rest() }

  /// The rows change under the pointer now.
  func rest() { pointer.rest() }

  /// The field's text, resting the pointer as it changes: set here, before the view draws the rows the new text gives
  /// (a new row's hover can come in the same update).
  func resting(_ text: Binding<String>) -> Binding<String> {
    Binding(get: { text.wrappedValue }, set: { [self] in
      if $0 != text.wrappedValue { rest() }
      text.wrappedValue = $0
    })
  }

  /// The row the pointer is in, by its id, as the rows' hovers say: kept while a hover is held back too, so the first move
  /// of a pointer that rested on a row highlights that row without its leaving it (`moved`).
  @ObservationIgnored private(set) var pointerRowID: AnyHashable?

  /// A row's hover: the pointer came in (true) or left.
  func pointer(in id: AnyHashable, _ isIn: Bool) {
    if isIn { pointerRowID = id } else if pointerRowID == id { pointerRowID = nil }
  }

  /// A new list in the same card (the command bar's next opening): its rows say again where the pointer is.
  func forgetPointerRow() { pointerRowID = nil }

  /// Whether a hover is held back: the pointer hasn't moved since the rows last changed under it.
  var holdsHover: Bool { pointer.restingAt != nil }

  func hover(_ index: Int) {
    guard pointer.pointerMoved(), self.index != index else { return }
    byMouse = true
    self.index = index
  }
}

enum ModalSearchStyle { case compact, standard, history, popover
  var scale: CGFloat { self == .popover ? 0.8 : 1 }
}

private struct CommandEnvironmentKey: EnvironmentKey {
  static let defaultValue: CommandEnvironment? = nil
}

extension EnvironmentValues {
  var commandEnvironment: CommandEnvironment? {
    get { self[CommandEnvironmentKey.self] }
    set { self[CommandEnvironmentKey.self] = newValue }
  }
}

/// Generic "icon + field + list" modal chrome.
struct ModalSearchList<SettingsView: View>: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @Environment(\.commandEnvironment) private var env

  var fixedPlaceholder: String?
  var placeholder = ""
  var initialText: String?
  var style: ModalSearchStyle = .standard
  var iconName: String?
  /// Header icon colour for the highlighted option.
  var iconColorOverride: ((ModalOption?) -> Color?)?
  var celebratingCompletion = false
  var primary = true
  var maxContentHeight: CGFloat = 250
  var options: [ModalOption]
  var searchOptionsOverride: ((String) -> [ModalOption])?
  var hint: ModalHintPill?
  var cancel: (() -> Void)?
  var showSettingsOverride: ((ModalOption?) -> Bool?)?
  var settingsView: (() -> SettingsView)?

  @State private var text: String
  @State private var highlight = HighlightState()
  @State private var taskComplete: ModalOption?
  @State private var contentHeight: CGFloat = 0
  @State private var showSettings = false
  @State private var flagsMonitor: Any?

  init(fixedPlaceholder: String? = nil, placeholder: String = "", initialText: String? = nil, style: ModalSearchStyle = .standard,
       iconName: String? = nil, iconColorOverride: ((ModalOption?) -> Color?)? = nil, celebratingCompletion: Bool = false, primary: Bool = true,
       maxContentHeight: CGFloat = 250,
       options: [ModalOption], searchOptionsOverride: ((String) -> [ModalOption])? = nil, hint: ModalHintPill? = nil,
       cancel: (() -> Void)? = nil, showSettingsOnOpen: Bool = false, showSettingsOverride: ((ModalOption?) -> Bool?)? = nil,
       settingsView: (() -> SettingsView)?) {
    self.fixedPlaceholder = fixedPlaceholder; self.placeholder = placeholder; self.initialText = initialText; self.style = style
    self.iconName = iconName; self.iconColorOverride = iconColorOverride; self.celebratingCompletion = celebratingCompletion; self.primary = primary; self.maxContentHeight = maxContentHeight
    self.options = options; self.searchOptionsOverride = searchOptionsOverride; self.hint = hint; self.cancel = cancel
    self.showSettingsOverride = showSettingsOverride; self.settingsView = settingsView
    self._text = State(initialValue: initialText ?? "")
    self._showSettings = State(initialValue: showSettingsOnOpen)
  }

  /// Old filtering: shortcut-label matches (fewest labels first), then title contains, then subtitle contains, then the
  /// dynamic rows from `searchOptionsOverride`.
  static func filter(_ options: [ModalOption], text: String, override: ((String) -> [ModalOption])?) -> [ModalOption] {
    var result: [ModalOption] = []
    if text.isEmpty {
      result = options
    } else if !options.isEmpty {
      let lower = text.lowercased()
      var shortcutMatches: [ModalOption] = [], titleMatches: [ModalOption] = [], subtitleMatches: [ModalOption] = []
      for option in options {
        if let labels = option.shortcutLabels, labels.map({ $0.lowercased() }).contains(lower) { shortcutMatches.append(option); continue }
        if option.title.lowercased().contains(lower) { titleMatches.append(option); continue }
        if option.subtitle?.lowercased().contains(lower) ?? false { subtitleMatches.append(option) }
      }
      shortcutMatches.sort { ($0.shortcutLabels?.count ?? 0) < ($1.shortcutLabels?.count ?? 0) }
      result = shortcutMatches + titleMatches + subtitleMatches
    }
    if let override { result += override(text) }
    return result
  }

  private var searchedOptions: [ModalOption] { Self.filter(options, text: text, override: searchOptionsOverride) }

  private func choose(_ index: Int) {
    let searched = searchedOptions
    guard !searched.isEmpty, taskComplete == nil else { return }
    let option = searched[min(index, searched.count - 1)]
    guard !option.disabled else { return }
    let action = ModalOption.optionHeld ? (option.optionAction ?? option.action) : option.action
    taskComplete = option
    text = option.title
    let delay = celebratingCompletion ? (env?.timing.modalCelebrateDelay ?? 0.5) : (env?.timing.modalChooseDelay ?? 0.3)
    let modalID = env?.modals.modalID
    Task { @MainActor in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      // Closed meanwhile (Esc, a click out) or replaced (⌘K): the choice is dropped, and the modal up now stays.
      if let env {
        guard env.modals.modalID == modalID else { return }
        env.modals.dismiss()
      }
      action()
    }
  }

  private func dismiss() {
    if let cancel { cancel() } else { env?.modals.dismiss() }
  }

  var body: some View {
    let searched = searchedOptions
    VStack(spacing: 6) {
      if let hint { hint }
      VStack(alignment: .leading, spacing: 0) {
        ModalTextFieldHeader(celebratingCompletion: celebratingCompletion, taskComplete: taskComplete != nil,
                             contentLeadingPadding: style == .popover ? 11.5 : 20.5, showSettings: $showSettings,
                             hasSettings: settingsView != nil && showSettingsOverride == nil) {
          HStack(spacing: 12) {
            Group {
              if let option = taskComplete {
                IconGlyph(icon: option.icon, color: option.iconColor, font: .system(size: 20 * style.scale).weight(.medium), size: 20 * style.scale)
              } else if let iconName {
                Image(systemName: iconName)
                  .foregroundColor(iconColorOverride?(searched[cmdSafe: highlight.index]) ?? .primary)
                  .font(.system(size: 20 * style.scale).weight(.medium))
              }
            }
            .frame(width: 20 * style.scale + 5, alignment: .leading)
            .padding(.leading, style == .standard || style == .popover ? 0 : 4)
            .padding(.trailing, style == .standard ? 15 : 0)

            HStack(spacing: 0) {
              if let fixedPlaceholder {
                Text(fixedPlaceholder + (fixedPlaceholder.last == "#" ? "" : " "))
                  .font(.system(size: 20 * style.scale, weight: .regular))
                  .foregroundColor(text.isEmpty ? Color.secondary.opacity(0.5) : .primary)
              }
              NavigableTextField(
                placeholder: placeholder, text: highlight.resting($text), fontSize: 20 * style.scale, insertionColor: primary ? theme.accent : theme.accentAlt,
                options: .init(numberOfOptions: searched.count, highlightedIndex: $highlight.index, choose: choose),
                cancel: dismiss, disabled: taskComplete != nil)
              .clipped()
            }
            .padding(.leading, -5)
          }
          .animationWrapper(.fastSnap, value: taskComplete != nil)
        } settings: {
          if let settingsView { settingsView() }
        }

        if taskComplete == nil {
          ModalOptionList(options: searched, highlight: highlight, primary: primary, choose: choose, contentHeight: $contentHeight)
            .frame(height: min(contentHeight, maxContentHeight))
        }
      }
      .onExitCommand { dismiss() }
      .modifier(ModalCardBackground(style: style))
    }
    .onChange(of: text) { _, _ in
      highlight.index = 0
      if showSettingsOverride?(searched.first) == false { showSettings = false }
    }
    .onChange(of: highlight.index) { _, index in
      if let forced = showSettingsOverride?(searched[cmdSafe: index]) { showSettings = forced }
    }
    .onAppear {
      if let forced = showSettingsOverride?(searched.first) { showSettings = forced }
      // Only lists with an ⌥ choice watch the key.
      if flagsMonitor == nil, options.contains(where: { $0.optionAction != nil }) {
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [highlight] event in
          highlight.optionHeld = event.modifierFlags.contains(.option)
          return event
        }
      }
    }
    .onDisappear {
      if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
      flagsMonitor = nil
    }
  }
}

extension ModalSearchList where SettingsView == EmptyView {
  init(fixedPlaceholder: String? = nil, placeholder: String = "", initialText: String? = nil, style: ModalSearchStyle = .standard,
       iconName: String? = nil, celebratingCompletion: Bool = false, primary: Bool = true, maxContentHeight: CGFloat = 250,
       options: [ModalOption], searchOptionsOverride: ((String) -> [ModalOption])? = nil, hint: ModalHintPill? = nil, cancel: (() -> Void)? = nil) {
    self.init(fixedPlaceholder: fixedPlaceholder, placeholder: placeholder, initialText: initialText, style: style, iconName: iconName,
              celebratingCompletion: celebratingCompletion, primary: primary, maxContentHeight: maxContentHeight, options: options,
              searchOptionsOverride: searchOptionsOverride, hint: hint, cancel: cancel, settingsView: nil)
  }
}

private struct ModalCardBackground: ViewModifier {
  let style: ModalSearchStyle
  func body(content: Content) -> some View {
    if style == .popover {
      content.shadow(color: Color(white: 0.1).opacity(0.03), radius: 3, y: 1)
    } else {
      content.background(PanelGlass(rimInset: 1)).panelOverlay(showOverlay: true, cornerRadius: 14)
    }
  }
}

/// 60 pt field row with "Done 🎉" / settings gear.
struct ModalTextFieldHeader<Content: View, Settings: View>: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  var celebratingCompletion: Bool
  var taskComplete: Bool
  var contentLeadingPadding: CGFloat = 20.5
  @Binding var showSettings: Bool
  var hasSettings = false
  @ViewBuilder var content: () -> Content
  @ViewBuilder var settings: () -> Settings

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ZStack {
        HStack { content() }
          .frame(height: 60)
          .padding(.leading, contentLeadingPadding)
        if celebratingCompletion && taskComplete {
          HStack {
            Spacer()
            Text("Done 🎉")
              .font(.system(size: 14, weight: .regular))
              .padding(.trailing, 10)
              .transition(.move(edge: .trailing))
          }
        } else if hasSettings {
          HStack {
            Spacer()
            Button { showSettings.toggle() } label: {
              Image(systemName: "gearshape.fill")
                .font(.title2)
                .foregroundColor(showSettings ? theme.accent : Color.secondary.opacity(0.4))
                .padding(5)
                .contentShape(Rectangle())
                .accessibilityLabel(showSettings ? "Hide options" : "Options")
            }
            .buttonStyle(.dewPlain)
            .padding(.trailing, 10)
          }
        }
      }
      .animationWrapper(.easeOut(duration: 0.1), value: celebratingCompletion && taskComplete)
      if showSettings {
        settings()
        Divider()
      }
    }
  }
}

extension ModalTextFieldHeader where Settings == EmptyView {
  init(celebratingCompletion: Bool, taskComplete: Bool, contentLeadingPadding: CGFloat = 20.5, @ViewBuilder content: @escaping () -> Content) {
    self.init(celebratingCompletion: celebratingCompletion, taskComplete: taskComplete, contentLeadingPadding: contentLeadingPadding,
              showSettings: .constant(false), hasSettings: false, content: content, settings: { EmptyView() })
  }
}

/// Scrollable option list with keyboard auto-scroll and hover highlight.
struct ModalOptionList: View {
  let options: [ModalOption]
  let highlight: HighlightState
  var primary = true
  let choose: (Int) -> Void
  @Binding var contentHeight: CGFloat

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
            ModalOptionRow(option: option, highlighted: highlight.index == index, primary: primary,
                           optionHeld: highlight.optionHeld && highlight.index == index)
              .id(option.id)
              .onTapGesture { choose(index) }
              // Pointer action: none — highlights the row
              .onHover { hovering in
                highlight.pointer(in: option.id, hovering)
                if hovering { highlight.hover(index) }
              }
          }
        }
        .padding(.bottom, 8)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
      }
      // While a hover is held back (`RestingPointer`), the first move counts in the row the pointer rested on too, which
      // sends no new hover: one handler on the list, which does nothing otherwise (not one on every row, whose
      // re-renders as the highlight moved cost frames while the pointer swept the rows).
      // Pointer action: none — highlights the row the pointer rested on, at its first move
      .onContinuousHover { phase in
        guard case .active = phase, highlight.holdsHover, let id = highlight.pointerRowID,
              let index = options.firstIndex(where: { AnyHashable($0.id) == id }) else { return }
        highlight.hover(index)
      }
      .onChange(of: highlight.index) { previous, index in
        guard !highlight.byMouse else { highlight.byMouse = false; return }
        guard !options.isEmpty else { return }
        let target = index > previous ? min(index + 1, options.count - 1) : max(index - 1, 0)
        // The keyboard scrolls the rows under the pointer.
        highlight.rest()
        proxy.scrollTo(options[target].id)
      }
    }
  }
}

/// Row of a list modal.
struct ModalOptionRow: View {
  /// Concentric with the 14 pt panel it sits 8 pt inside (14 − 8; it was 8).
  static let highlightRadius: CGFloat = 6

  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let option: ModalOption
  let highlighted: Bool
  var primary = true
  var skinny = false
  /// ⌥ held on this row: it shows `optionRightText`.
  var optionHeld = false
  @State private var pulsed = false

  private var iconSize: CGFloat {
    if let size = option.iconSize { return size }
    let name: String?
    switch option.icon {
    case .symbol(let s): name = s
    case .favicon(_, let fallback), .image(_, let fallback): name = fallback
    default: name = nil
    }
    if let name, name.contains("circle.fill") {
      let chars = Array(name)
      return chars.count > 1 && chars[1] == "." ? 27 : 20
    }
    return 16
  }

  var body: some View {
    HStack(alignment: .center, spacing: skinny ? 2 : 10) {
      IconGlyph(icon: option.icon, color: option.iconColor, font: .system(size: iconSize, weight: .regular), size: 30,
                applyCircleMask: option.applyCircleMask && !option.icon.isIconLike)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: option.title)
          .font(.system(size: 14, weight: .regular))
          .padding(.leading, skinny ? 0 : 10)
          .foregroundColor(.primary)
        if let subtitle = option.subtitle {
          Text(verbatim: subtitle)
            .font(.system(size: 14, weight: .regular))
            .padding(.leading, skinny ? 0 : 10)
            .foregroundColor(.secondary)
        }
      }
      .opacity(highlighted ? 1 : 0.7)
      Spacer()
      if let rightText = optionHeld ? (option.optionRightText ?? option.rightText) : option.rightText {
        Spacer()
        Text(rightText)
          .font(.system(size: 14, weight: .regular))
          .padding(.leading, 10)
          .foregroundColor(.secondary)
      }
      if let labels = option.shortcutLabels {
        HStack(alignment: .center, spacing: 0) {
          ForEach(Array(ShortcutModifiers.menuOrdered(labels).enumerated()), id: \.offset) { _, label in
            KeycapView(token: label, style: KeycapView.style(for: labels))
          }
        }
      }
    }
    .padding(.horizontal, skinny ? 10 : 20)
    .padding(.vertical, skinny ? 5 : 15)
    .background(
      HoveredSurface(tint: primary ? theme.accent : theme.accentAlt)
        .opacity(highlighted ? 1 : 0)
        .clipShape(RoundedRectangle(cornerRadius: Self.highlightRadius, style: .continuous))
        .padding(.horizontal, 8)
    )
    .contentShape(Rectangle())
    .scaleEffect(pulsed ? 1.008 : 1)
    .animationWrapper(.fastSnap, value: pulsed)
    .onChange(of: highlighted) { _, isHighlighted in
      guard isHighlighted else { return }
      pulsed = true
      Task { @MainActor in
        try? await Task.sleep(nanoseconds: 100_000_000)
        pulsed = false
      }
    }
  }
}

/// Hint pill shown above a list modal after a delay. The Lazy Search glass from macOS 26
/// (2026-10-29).
struct ModalHintPill: View {
  /// A one-line bar: the 14 pt of the bar under it (it was 8).
  static let cornerRadius: CGFloat = 14
  /// Its height on one line: the 30 pt glyph and 5 pt above and below (`CommandModalLayer` lays the tour's line over the
  /// bar by it).
  static let lineHeight: CGFloat = 40

  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let title: String
  var icon = "💡"
  var shortcutText: String?
  var shortcutLabels: [String]?
  var showAfter: TimeInterval = 2
  var fadeInDuration: TimeInterval = 1
  @State private var showing = false

  var body: some View {
    HStack(spacing: 10) {
      IconGlyph(icon: .symbol(icon), font: .system(size: 24), size: 30)
      HStack(alignment: .firstTextBaseline, spacing: 0) {
        Text(LocalizedStringKey(title))
          .font(.system(size: 14))
          .foregroundColor(.primary)
          .lineLimit(1)
        Spacer(minLength: 10)
        if let shortcutLabels {
          HStack(alignment: .center, spacing: 0) {
            Text(shortcutText ?? "next time, hit ")
              .foregroundColor(.secondary)
              .lineLimit(1)
              .padding(.trailing, 1)
            ForEach(Array(ShortcutModifiers.menuOrdered(shortcutLabels).enumerated()), id: \.offset) { _, label in
              KeycapView(token: label, style: KeycapView.style(for: shortcutLabels))
            }
          }
          .layoutPriority(2)
        }
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 5)
    .background { if LiquidGlass.isAvailable { PanelGlass(cornerRadius: Self.cornerRadius, rimInset: 1) } else { theme.background } }
    .opacity(showing ? 1 : 0)
    .panelOverlay(showOverlay: true, cornerRadius: Self.cornerRadius)
    .offset(y: showing ? 0 : 50)
    .animationWrapper(.easeInOut(duration: fadeInDuration), value: showing)
    .task {
      try? await Task.sleep(nanoseconds: UInt64(showAfter * 1_000_000_000))
      guard !Task.isCancelled else { return }
      showing = true
    }
  }
}

extension Array {
  subscript(cmdSafe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
