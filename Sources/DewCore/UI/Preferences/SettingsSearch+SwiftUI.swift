import AppKit
import SwiftUI

// Settings' search in SwiftUI (SettingsSearch.swift has the list and the matching, SettingsJump.swift the jump): the
// field in the title row and the results (2026-11-26): a page in place of the tab's, a group per
// tab, each row the label, its place, and the setting's own switch or menu where the results can change it.

/// The title row's field (the Shortcuts tab's search field's look: a filled box, no focus ring), "Search settings".
struct SettingsSearchField: View {
  @Binding var text: String
  var focused: FocusState<Bool>.Binding
  let onKey: (SettingsSearchKey) -> KeyPress.Result

  static let width: CGFloat = 300
  static let height: CGFloat = 28

  var body: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: 12))
        .foregroundColor(.secondary)
        .accessibilityHidden(true)
      TextField("Search settings", text: $text)
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .focused(focused)
        .onKeyPress(.upArrow) { onKey(.up) }
        .onKeyPress(.downArrow) { onKey(.down) }
        .onKeyPress(.return) { onKey(.enter) }
        .accessibilityIdentifier("preferences.search.field")
      // Room for the clear button only while there's text (a control's space appears when it's needed).
      if !text.isEmpty {
        Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }
          .buttonStyle(.dewPlain)
          .accessibilityLabel("Clear")
      }
    }
    .padding(.horizontal, 9)
    .frame(width: Self.width, height: Self.height)
    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .contentShape(Rectangle())
    .onTapGesture { focused.wrappedValue = true }
    .uiAnchor("preferences.search")
  }
}

enum SettingsSearchKey { case up, down, enter }

extension View {
  /// Tags a Settings row Settings' search jumps to, by its title, when it's one of `SettingsSearch.rows` (rows with a
  /// setting key carry `.uiAnchor("settings.<key>")` already).
  func settingsSearchAnchor(title: String) -> some View {
    let id = SettingsSearch.rowAnchor(forTitle: title)
    return self.uiAnchor("preferences.find.\(id ?? "")", when: id != nil)
  }
}

/// One result: the tab's icon, the label with the typed part bold, its place ("General › Look") and, on the right, the
/// setting's own switch or menu (changed right there, the list stays) or a chevron. A click elsewhere on the row jumps.
struct SettingsSearchResultRow: View {
  @Environment(Palette.self) private var palette: Palette?
  let env: CommandEnvironment
  let entry: SettingsSearchEntry
  let query: String
  let held: Bool
  let pick: () -> Void
  @State private var revision = 0

  static let height: CGFloat = 44

  var body: some View {
    let accent = CommandTheme(palette).accent
    HStack(spacing: 10) {
      IconGlyph(icon: entry.tab.icon, color: held ? accent : Color.primary.opacity(0.55), font: .system(size: 13, weight: .medium), size: nil)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        label.font(SettingsMetrics.titleFont).lineLimit(1)
        Text(entry.path).font(SettingsMetrics.subtitleFont).foregroundStyle(SettingsMetrics.secondaryText).lineLimit(1)
      }
      Spacer(minLength: 8)
      control(accent: accent)
    }
    .padding(.horizontal, 10)
    .frame(height: Self.height)
    .background {
      if held {
        // The held row: the page row's embossed glass, tinted with the accent.
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(accent.opacity(0.14)).embossed(cornerRadius: 8)
      }
    }
    .contentShape(Rectangle())
    .onTapGesture(perform: pick)
    .background { if held { SettingsSearchKeepInView() } }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("preferences.search.result.\(entry.anchor)")
    .e2eFrame("preferences.search.result.\(entry.anchor)")
  }

  private var label: Text {
    var out = AttributedString(entry.label)
    for range in SettingsSearch.matchedRanges(in: entry.label, for: query) {
      if let lower = AttributedString.Index(range.lowerBound, within: out), let upper = AttributedString.Index(range.upperBound, within: out) {
        out[lower..<upper].font = SettingsMetrics.titleFont.weight(.bold)
      }
    }
    return Text(out)
  }

  @ViewBuilder private func control(accent: Color) -> some View {
    switch SettingsSearch.liveControl(entry) {
    case .toggle(let setting):
      Toggle(isOn: Binding(get: { _ = revision; return setting.get(env) == "true" },
                           set: { on in _ = try? DewSettings.set(setting.key, to: on ? "true" : "false", env: env); revision += 1 })) {}
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(accent)
        .labelsHidden()
        .accessibilityLabel(entry.label)
        .accessibilityIdentifier("preferences.search.toggle.\(setting.key)")
    case .menu(let setting, let choices):
      DewPopUpPicker(entry.label, selection: Binding(get: { _ = revision; return setting.get(env) },
                                                     set: { value in _ = try? DewSettings.set(setting.key, to: value, env: env); revision += 1 }),
                     choices: choices.map { DewChoice($0.title, $0.value) })
        .frame(width: 150)
    case nil:
      Image(systemName: "chevron.right")
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.primary.opacity(0.4))
    }
  }
}

/// Under the held result: scrolls it into the page's view as ↑↓ move it (a group's rows have no ids a
/// `ScrollViewProxy` finds, so it's the AppKit scroll view's own `scrollToVisible`).
private struct SettingsSearchKeepInView: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { KeepInView() }
  func updateNSView(_ view: NSView, context: Context) {}

  final class KeepInView: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.scrollToVisible(self.bounds.insetBy(dx: 0, dy: -8))
      }
    }
  }
}

/// The results as a page in place of the tab's, a group per tab (its name), in the tabs' order.
struct SettingsSearchPage: View {
  let env: CommandEnvironment
  let query: String
  let results: [SettingsSearchEntry]
  let held: Int
  let pick: (SettingsSearchEntry) -> Void

  var body: some View {
    let order = PreferencesCategory.allCases.filter { tab in results.contains { $0.tab.isSameTab(as: tab) } }
    SettingsPage(id: "search") {
      if results.isEmpty {
        SettingsGroup { SettingsSearchEmpty(query: query) }
      }
      ForEach(order, id: \.name) { tab in
        SettingsGroup(tab.name) {
          ForEach(results.filter { $0.tab.isSameTab(as: tab) }, id: \.anchor) { entry in
            SettingsSearchResultRow(env: env, entry: entry, query: query, held: results.firstIndex(of: entry) == held) { pick(entry) }
          }
        }
      }
    }
    .e2eFrame("preferences.search.page")
  }
}

struct SettingsSearchEmpty: View {
  let query: String
  var body: some View {
    Text("No settings match “\(query)”.")
      .font(SettingsMetrics.titleFont)
      .foregroundStyle(SettingsMetrics.secondaryText)
      .frame(maxWidth: .infinity, minHeight: SettingsSearchResultRow.height)
  }
}
