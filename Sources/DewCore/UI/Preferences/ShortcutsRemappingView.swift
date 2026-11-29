import SwiftUI

/// Preferences › Shortcuts: shortcut-system preferences, then every remappable command
/// grouped by category with click-to-record keycap boxes, conflict flags and reset.
struct ShortcutsRemappingView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment

  @State private var searchText = ""
  @State private var filterConflicts = false
  @State private var confirmReset = false

  private var store: ShortcutStore { env.shortcuts }

  /// Commands with a row, a persisted id and no fixed shortcut, in palette order, grouped by category; commands with a
  /// default shortcut first within each category.
  private func sections(_ commands: [PaletteCommand], conflicting: Set<Shortcut>) -> [(CommandCategory, [PaletteCommand])] {
    _ = store.revision
    // Dew's remappable commands and the person's own (`UserCommands`).
    let remappable = env.shortcuts.remappableIDs
    let terms = searchText.lowercased().split(separator: " ", omittingEmptySubsequences: true)
    var result: [(CommandCategory, [PaletteCommand])] = []
    for command in commands where remappable.contains(command.id) && !command.immutableShortcut {
      let haystack = (command.row.title.lowercased() + " " + (command.row.keywords ?? "") + " " + command.shortcutStrings.joined(separator: " "))
        .split(separator: " ", omittingEmptySubsequences: true)
      if let last = terms.last {
        guard terms.dropLast().allSatisfy({ haystack.contains($0) }), haystack.contains(where: { $0.hasPrefix(last) }) else { continue }
      }
      if filterConflicts, !store.conflictingCommandIDs.contains(command.id) { continue }
      if let index = result.firstIndex(where: { $0.0 == command.row.category }) {
        result[index].1.append(command)
      } else {
        result.append((command.row.category, [command]))
      }
    }
    let defaults = store.defaultStandardMapping
    return result.map { category, commands in
      (category, commands.filter { defaults[$0.id] != nil } + commands.filter { defaults[$0.id] == nil })
    }
  }

  private var customizeTitle: String { "\(store.remappedCount) changed" }

  var body: some View {
    let conflicting = store.conflictingShortcuts
    let conflictingSet = Set(conflicting)
    let paletteCommands = env.shortcutSettingsCommands()
    // Every command's name, to name the other side of a clash: its row may be searched or filtered away, or not exist.
    let titles = conflicting.isEmpty ? [:] : env.shortcutNames(paletteCommands)
    VStack(alignment: .leading, spacing: 15) {
      // Nothing is pinned or painted here: the page scrolls on the sheet's glass like every other tab. A pinned header
      // needs a fill to hide the rows under it, and a fill showed as a flat white block over the glass.
      ScrollView(.vertical) {
        LazyVStack(alignment: .leading, spacing: 0) {
          Section {
            preferences.padding(.bottom, SettingsMetrics.groupSpacing - 10)
          } header: {
            PrefSectionHeader(title: "Options")
          }

          Section {
            ForEach(sections(paletteCommands, conflicting: conflictingSet), id: \.0) { category, commands in
              Section {
                // One card per category, like every other group in Settings.
                VStack(spacing: 0) {
                  ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                    if index > 0 { SettingsHairline() }
                    ShortcutRemapRow(env: env, command: command, conflicting: conflictingSet, titles: titles)
                      .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                      .uiAnchor("preferences.shortcuts.row.\(command.id.rawValue)")
                  }
                }
                .settingsCard()
                .padding(.bottom, SettingsMetrics.groupSpacing - 12)
              } header: {
                Text(category.sectionTitle)
                  .font(SettingsMetrics.groupLabelFont)
                  .foregroundColor(SettingsMetrics.secondaryText)
                  .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                  .padding(.top, 12)
                  .padding(.bottom, SettingsMetrics.labelSpacing)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            }
            Color.clear.frame(height: 100)
          } header: {
            VStack(spacing: 0) {
              // Only once something is changed: the tab already says "Shortcuts".
              if store.remappedCount > 0 {
                PrefSectionHeader(title: customizeTitle)
              }
              HStack(spacing: 5) {
                PrefSearchField(placeholder: "Search shortcuts", text: $searchText)
                  .uiAnchor("preferences.shortcuts.search")
                if !store.isDefaultMapping {
                  Spacer(minLength: 0)
                  Button("Reset to default") { confirmReset = true }
                    .buttonStyle(.simple(.secondary, hoveredColor: .alert))
                    .confirmationDialog("Are you sure?", isPresented: $confirmReset, presenting: store.remappedCount) { count in
                      Button("Reset \(count) shortcut".pluralize(count: count)) { store.resetAll() }
                    } message: { count in
                      Text("This will reset \(count) \("shortcut".pluralize(count: count)) to the default.")
                    }
                }
              }
              .padding(.vertical, 10)
            }
          }
        }
        .padding(.trailing, 14)
      }
      .padding(.trailing, -14)
      .settingsBottomFade()
      .e2eFrame("preferences.shortcuts.list")

      if !conflicting.isEmpty {
        HStack(spacing: 0) {
          Text(conflicting.count == 1 ? "1 shortcut shares its keys." : "\(conflicting.count) shortcuts share keys.")
            .fontWeight(.medium)
            .layoutPriority(1)
          Spacer()
          // Turning it on clears the search, so every clashing row shows (a search had hidden the
          // other side of a clash). Turning it off keeps the search.
          Button {
            filterConflicts.toggle()
            if filterConflicts { searchText = "" }
          } label: {
            Text(filterConflicts ? "Clear filter" : "Show conflicts").frame(width: 120)
          }
          .frame(maxWidth: .infinity, alignment: .center)
          .buttonStyle(.simple(filterConflicts ? theme.accent : .secondary, hoveredColor: theme.accent))
        }
      }
    }
    .onChange(of: conflicting.isEmpty) { _, noConflicts in
      if filterConflicts && noConflicts { filterConflicts = false }
    }
  }

  /// "Search from anywhere with ⌥⌘N" (the keys other apps give up: `ShortcutStore.searchFromAnyAppKeys`).
  private var searchFromAnyAppTitle: String {
    _ = store.revision
    let keys = store.searchFromAnyAppKeys.map { " with \(store.glyphs(for: $0))" } ?? ""
    return "Search from anywhere\(keys)"
  }

  private var preferences: some View {
    let settings = env.settings
    return SettingsGroup {
      SettingsPicker("Shortcut style", subtitle: "Modern is easy to learn and friendly to single keys.", id: "Preferred Shortcut System",
                     selection: Binding(get: { settings.settings.shortcutMappingMode }, set: { env.setMappingMode($0) }),
                     choices: ShortcutMappingMode.allCases.map { DewChoice($0.title, $0) })
      .uiAnchor("settings.shortcut-mapping")
      if settings.settings.shortcutMappingMode == .classic {
        SettingsToggle("Single-key shortcuts", subtitle: "Shortcuts without ⌘, like pressing a letter.", id: "Allow single key shortcuts",
                       isOn: Binding(get: { settings.settings.enableSingleKeyShortcuts }, set: { settings.settings.enableSingleKeyShortcuts = $0 }))
          .uiAnchor("settings.single-key-shortcuts")
      }
      // 2026-10-29: opt out here; its keys are remapped below ("Search from anywhere").
      SettingsToggle(searchFromAnyAppTitle, subtitle: "From other apps: the search shows over the app in front; what you pick opens in a mini-window.",
                     isOn: Binding(get: { settings.settings.searchFromAnyApp }, set: { settings.settings.searchFromAnyApp = $0 }))
        .uiAnchor("settings.search-from-any-app")
      SettingsToggle("One shortcut enters and leaves Focus mode", subtitle: "Off: Focus mode has its own key to leave.",
                     id: "Enter and Leave Focus mode with the same shortcut",
                     isOn: Binding(get: { settings.settings.mergeEnterAndExitFocusMode }, set: { settings.settings.mergeEnterAndExitFocusMode = $0 }))
        .uiAnchor("settings.same-key-for-focus-mode")
      SettingsPicker("When shortcuts clash", subtitle: "Which wins when a website uses the same keys.", id: "If shortcuts conflict…", width: 260,
                     selection: Binding(get: { settings.settings.shortcutPreference }, set: { env.setShortcutPreference($0) }),
                     choices: ShortcutModePreference.allCases.map { DewChoice($0.text, $0) })
      .uiAnchor("settings.shortcut-conflicts")
      SettingsToggle("Use Control as the override key",
                     subtitle: settings.settings.overrideModifier == .control ? "Update any shortcuts of yours that use Control."
                       : "Use it if the Globe (fn) key doesn't work for you.", id: "Use control as override modifier",
                     isOn: Binding(get: { settings.settings.overrideModifier == .control },
                                   set: { settings.settings.overrideModifier = $0 ? .control : .function }))
        .uiAnchor("settings.override-modifier")
    }
  }
}

/// One command: 40 pt rows, one keycap box per shortcut (plus an empty one while
/// recording a duplicate), revert/remove buttons on hover and while it records, the "Recording shortcut…" popover.
///
/// Hover can't feed the lazy list's layout back into itself (the app froze recording a key, 2026-11-17):
/// - its hover is its own (`hovered`): a row the lazy list takes down, or one the pointer leaves, changes no other row,
///   and a hover change redraws this row only (one `activeCommand` for the list redrew every row, and any row going
///   cleared it);
/// - while it records it stays active whatever the pointer does, so its buttons don't come and go and move the keys the
///   popover hangs from;
/// - its title keeps to one line, so the buttons that come with hover never change the row's height (a title cut off
///   shows whole in a tooltip, `dewToolTipReveal`, which measures off to the side and changes no layout).
struct ShortcutRemapRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let env: CommandEnvironment
  let command: PaletteCommand
  let conflicting: Set<Shortcut>
  /// Command titles by id, for naming what a clashing key is shared with (empty while nothing clashes).
  let titles: [CommandID: String]
  @State private var hovered = false
  @Environment(\.glassKeys) private var glassKeys

  private var active: Bool { hovered || recording?.id == command.id }

  private var store: ShortcutStore { env.shortcuts }
  private var recording: (id: CommandID, shortcut: Shortcut?)? { env.keyboard.recording }

  private var slots: [Shortcut?] {
    let shortcuts = store.shortcuts(for: command.id)
    let duplicating = recording?.id == command.id && recording?.shortcut == nil
    return shortcuts + (shortcuts.isEmpty || duplicating ? [nil] : [])
  }

  private func isRecording(_ shortcut: Shortcut?) -> Bool { recording?.id == command.id && recording?.shortcut == shortcut }

  /// What this row's clashing keys are shared with: "Same keys as Close window", or per key when several clash
  /// ("⇧⌘W same as Close window · J same as Done"). Nil without a clash.
  private var clashLine: String? {
    let clashes = store.shortcuts(for: command.id).filter(conflicting.contains).compactMap { shortcut -> (Shortcut, String)? in
      let others = store.commands(sharing: shortcut, with: command.id)
      guard !others.isEmpty else { return nil }
      // A command without a name (none of Dew's defaults: `shortcutNames`) still says the keys are taken. Once each: a
      // hidden twin goes by its visible twin's title.
      var seen = Set<String>()
      let names = others.map { titles[$0] ?? "another command" }.filter { seen.insert($0).inserted }
      return (shortcut, ListFormatter.localizedString(byJoining: names))
    }
    switch clashes.count {
    case 0: return nil
    case 1: return "Same keys as \(clashes[0].1)"
    default: return clashes.map { "\(store.glyphs(for: $0.0)) same as \($0.1)" }.joined(separator: " · ")
    }
  }

  var body: some View {
    let isDefault = store.isDefault(command.id)
    let conflicted = slots.contains { $0.map { !store.commands(sharing: $0, with: command.id).isEmpty } ?? false }
    // One row per command with its keys side by side (settings redesign, 2026-10-30; were one row per key, each with
    // the command's icon). A changed or clashing command's name is medium weight; a clash gets the warning sign.
    HStack(spacing: 8) {
      if conflicted {
        Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.alert)
      }
      let titleFont = SettingsMetrics.titleFont.weight(conflicted || !isDefault ? .medium : .regular)
      // One line; cut off (a crowded row), the whole title shows in a tooltip on hover. A clash names the other
      // command(s) under it, which fits the row's height.
      VStack(alignment: .leading, spacing: 1) {
        Text(command.row.title)
          .font(titleFont)
          .lineLimit(1)
          .dewToolTipReveal(command.row.title, font: titleFont)
        if let clashLine {
          Text(clashLine)
            .font(SettingsMetrics.subtitleFont)
            .foregroundColor(SettingsMetrics.secondaryText)
            .lineLimit(1)
            .dewToolTipReveal(clashLine, font: SettingsMetrics.subtitleFont)
            .uiAnchor("preferences.shortcuts.clash.\(command.id.rawValue)")
        }
      }
      Spacer(minLength: 8)
      if active, !isDefault {
        Button("Revert to Default") { store.resetToDefault(command.id) }
          .buttonStyle(.basic)
          .font(SettingsMetrics.subtitleFont)
      }
      ForEach(Array(slots.enumerated()), id: \.offset) { index, shortcut in
        HStack(spacing: 3) {
          if active, let shortcut {
            Button { store.clear(shortcut, for: command.id) } label: { Image(systemName: "multiply.circle.fill") }
              .buttonStyle(.basic)
              .foregroundColor(.secondary)
              .dewToolTip("Remove shortcut")
              .accessibilityLabel("Remove shortcut")
          }
          keys(shortcut)
            .e2eFrame("preferences.shortcuts.keys.\(command.id.rawValue).\(index)")
        }
      }
    }
    .frame(minHeight: SettingsMetrics.rowMinHeight + 4, alignment: .center)
    .contentShape(Rectangle())
    .cmdHover { if hovered != $0 { hovered = $0 } }
    // Pointer action: shortcut-row-menu
    .contextMenu {
      Button("Duplicate") { env.keyboard.recording = (command.id, nil) }
    }
  }

  /// One shortcut's keys in a box you click to record new keys (empty: an unassigned slot): the glass keycaps of Lazy
  /// Search (`glassKeys`; 2026-11-27: every shortcut here in our keycap design), a cap per key in macOS's order.
  ///
  /// A key that's off (a single key while "Single-key shortcuts" is off, Classic only, or under "Always the website",
  /// where it never runs over a page: `ShortcutStore.isOffOverPages`) is the same chip, dimmed as
  /// macOS dims a menu item it can't use, and says why on hover and to VoiceOver (square caps read as
  /// more prominent than the working keys beside them, and nothing said they were off).
  private func keys(_ shortcut: Shortcut?) -> some View {
    let tokens = shortcut.map(store.keycaps(for:)) ?? []
    let isConflicting = shortcut.map { !store.commands(sharing: $0, with: command.id).isEmpty } ?? false
    let offReason = shortcut.flatMap { store.offReason($0, for: command.id) }
    let off = offReason != nil
    let chip = HStack(spacing: 2) {
      if tokens.isEmpty {
        Text("").font(.system(size: 16, weight: .semibold, design: .rounded)).foregroundColor(.secondary)
      }
      // Neutral keys in a neutral chip: the accent is for switches and the selected tab.
      if let offReason {
        keyFace(tokens)
          .opacity(0.4)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Text(verbatim: KeycapView.spokenKeys(tokens) + ", off"))
          .accessibilityHint(Text(verbatim: offReason))
      } else {
        keyFace(tokens)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(Text(verbatim: KeycapView.spokenKeys(tokens)))
      }
    }
    .padding(.horizontal, glassKeys == nil ? 8 : 4)
    .frame(minWidth: 28)
    .frame(height: 26)
    .background(isRecording(shortcut) ? theme.accent.opacity(0.3) : active ? theme.accent.opacity(off ? 0.08 : 0.15)
                  : Color.primary.opacity(off ? 0.035 : 0.07))
    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(isConflicting ? Color.alert.opacity(0.7) : .clear))
    .smoothCornerRadius(6)
    // The tooltip only on an off key: its hover tracking stays off the working keys of every row (`ShortcutRemapRow`).
    return Group {
      if let offReason { chip.dewToolTip([DewToolTip(offReason)]) } else { chip }
    }
    .onTapGesture { env.keyboard.recording = (command.id, shortcut) }
    .dewPopover(isPresented: Binding(get: { isRecording(shortcut) }, set: { if !$0, isRecording(shortcut) { env.keyboard.recording = nil } }),
             arrowEdge: .top) {
      RecordingShortcutPopover(env: env, glassKeys: glassKeys)
    }
  }

  /// The keys: the glass keycaps where the app gives them (`glassKeys`), else one tight line, "⇧⌘K".
  @ViewBuilder private func keyFace(_ tokens: [String]) -> some View {
    if tokens.isEmpty {
      EmptyView()
    } else if let glassKeys {
      glassKeys(ShortcutModifiers.menuOrdered(tokens))
    } else {
      KeycapText(tokens: tokens, size: 16)
    }
  }
}

/// "Recording shortcut…" with the live modifier keycaps (override key excluded), and why the last keys were refused
/// (⌘Q: `ShortcutStore.refusal`), in the warning style of a clashing row, while it goes on recording.
struct RecordingShortcutPopover: View {
  let env: CommandEnvironment
  /// The rows' glass keycaps (`ShortcutRemapRow.glassKeys`), passed in: the popover's content is hosted on its own.
  var glassKeys: GlassKeys? = nil
  var body: some View {
    let flags = env.keyboard.currentModifiers.subtracting(env.overrideFlag).flagStrings
    VStack(spacing: 8) {
      Text("Recording shortcut…")
      // One slot under the title (empty while no key is held): the held keys, then the refusal, 8 apart, so the note
      // sits 8 under the title, not 16 under an empty keycap row.
      VStack(spacing: 8) {
        if !flags.isEmpty, let glassKeys {
          glassKeys(ShortcutModifiers.menuOrdered(flags))
        } else if !flags.isEmpty {
          HStack(spacing: 2) {
            ForEach(ShortcutModifiers.menuOrdered(flags), id: \.self) { flag in
              KeycapView(token: flag, size: 18, style: flags.contains("shift") ? .secondary : .primary)
            }
          }
        }
        if let refused = env.keyboard.recordingRefused, let refusal = env.shortcuts.refusal(refused, for: env.keyboard.recording?.id) {
          HStack(spacing: 4) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.alert)
            Text(refusal)
          }
          .font(SettingsMetrics.subtitleFont)
          .accessibilityElement(children: .combine)
          .uiAnchor("preferences.shortcuts.refused")
        }
      }
    }
    .padding(.horizontal, 20)
    .padding(.vertical, 15)
  }
}
