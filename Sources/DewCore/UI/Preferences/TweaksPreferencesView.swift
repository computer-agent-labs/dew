import SwiftUI

/// Settings › Tweaks: every tweak kept, one row each, laid out as Websites › Data and Agent access
/// are (`SettingsListPage`): found by name or site, narrowed to one kind with the menu, each with its switch and, once it
/// has changed, its versions; picked by clicking, removed with the button at the bottom. With nothing picked that button
/// is "Turn off all tweaks" (or back on). Nothing here makes a tweak: only the person keeps one an agent proposes.
struct TweaksPreferencesView: View {
  let library: BrowserLibrary
  @State private var searchText = ""
  /// The kind the list is narrowed to (`TweakRecipe.Kind`'s raw value); nil: all of them.
  @State private var kind: String?
  @State private var showDropDown = false
  /// Picked rows.
  @State private var toRemove: Set<UUID> = []

  static func intro(off: Bool, held: Bool) -> String { TweaksSettingsText.intro(off: off, held: held) }
  static func subtitle(_ tweak: Tweak, workspaceTitle: String?, trouble: String? = nil, problems: [TweakCheck.Problem] = []) -> String {
    TweaksSettingsText.subtitle(tweak, workspaceTitle: workspaceTitle, trouble: trouble, problems: problems)
  }
  static func troubleNote(_ library: BrowserLibrary, _ tweak: Tweak) -> String? { TweaksSettingsText.troubleNote(library, tweak) }
  static func actionTitle(picked: Int, allOff: Bool) -> String { TweaksSettingsText.actionTitle(picked: picked, allOff: allOff) }
  static func kinds(_ tweaks: [Tweak]) -> [String] { TweaksSettingsText.kinds(tweaks) }
  static func kindTitle(_ raw: String?) -> String { TweaksSettingsText.kindTitle(raw) }
  static func shown(_ tweaks: [Tweak], kind: String?, search: String) -> [Tweak] { TweaksSettingsText.shown(tweaks, kind: kind, search: search) }
  static func versionTitle(_ version: Int, savedAt: Date, by: String?, current: Bool) -> String {
    TweaksSettingsText.versionTitle(version, savedAt: savedAt, by: by, current: current)
  }

  var body: some View {
    let tweaks = library.tweaks
    let kinds = Self.kinds(tweaks)
    let rows = Self.shown(tweaks, kind: kind, search: searchText)
    let picked = toRemove.filter { id in tweaks.contains { $0.id == id } }
    SettingsListPage(intro: Self.intro(off: library.tweaksOff, held: library.tweaksHeldThisLaunch), searchPlaceholder: "Search tweaks",
                     searchText: $searchText,
                     state: rows.isEmpty ? .empty(tweaks.isEmpty ? "No tweaks yet" : "No tweaks match “\(searchText)”") : .rows,
                     actionTitle: Self.actionTitle(picked: picked.count, allOff: library.tweaksAllOff), actionID: "tweaks.action",
                     action: { act(picked: picked) }) {
      SettingsMenuButton(title: Self.kindTitle(kind), hasChoices: kinds.count > 1, isPresented: $showDropDown, id: "tweaks.kind") {
        SettingsMenuCell(title: Self.kindTitle(nil), selected: kind == nil, id: "tweaks.kind.all") { choose(nil) }
        ForEach(kinds, id: \.self) { k in
          SettingsMenuCell(title: Self.kindTitle(k), selected: kind == k, id: "tweaks.kind.\(k)") { choose(k) }
        }
      }
    } rows: {
      ForEach(Array(rows.enumerated()), id: \.element.id) { index, tweak in
        if index > 0 { SettingsHairline() }
        TweakRow(tweak: tweak, subtitle: Self.subtitle(tweak, workspaceTitle: workspaceTitle(tweak), trouble: Self.troubleNote(library, tweak),
                                                    problems: library.passesCheck(tweak) ? [] : TweakCheck.check(tweak.recipe).problems), allOff: library.tweaksAllOff,
                 selected: toRemove.contains(tweak.id), hoverEnabled: !showDropDown,
                 toggle: { if toRemove.contains(tweak.id) { toRemove.remove(tweak.id) } else { toRemove.insert(tweak.id) } },
                 showsOn: library.tweakShowsOn(tweak), setOn: { library.setTweak(tweak.id, on: $0) },
                 restore: { library.restoreTweak(tweak.id, version: $0) })
      }
    }
    .frame(height: SettingsMetrics.pageHeight, alignment: .top)
    .onChange(of: kinds) { _, now in if let k = kind, !now.contains(k) { kind = nil } }
  }

  private func workspaceTitle(_ tweak: Tweak) -> String? {
    tweak.recipe.scope.workspaceID.flatMap(library.workspace(withID:))?.displayTitle
  }

  private func choose(_ k: String?) {
    kind = k
    toRemove = []
    showDropDown = false
  }

  private func act(picked: Set<UUID>) {
    if picked.isEmpty {
      library.setAllTweaksOff(!library.tweaksAllOff)
    } else {
      picked.forEach { library.removeTweak(id: $0) }
      toRemove = []
    }
  }
}

/// A tweak's row: its emoji, name and subtitle (a click picks it, as Data's rows), then its versions, once it has changed,
/// and its switch, greyed while all tweaks are off.
private struct TweakRow: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let tweak: Tweak
  let subtitle: String
  let allOff: Bool
  let selected: Bool
  let hoverEnabled: Bool
  let toggle: () -> Void
  /// On, and not paused on this Mac.
  let showsOn: Bool
  let setOn: (Bool) -> Void
  let restore: (Int) -> Void
  @State private var hovered = false
  @State private var showVersions = false

  var body: some View {
    let id = "tweak.\(tweak.id.uuidString)"
    HStack(spacing: 8) {
      Button(action: toggle) {
        HStack(spacing: 0) {
          Text(tweak.recipe.emoji)
            .font(.system(size: 16))
            .frame(width: 20)
            .padding(.trailing, 8)
          SettingsRowText(title: tweak.recipe.name, subtitle: subtitle)
          Spacer(minLength: 8)
          if selected { Image(systemName: "checkmark").foregroundColor(theme.accent) }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.dewPlain)
      .accessibilityIdentifier("preferences.row.\(id)")
      .e2eFrame("preferences.row.\(id)")

      if !tweak.versions.isEmpty {
        Button { showVersions.toggle() } label: {
          Image(systemName: "clock.arrow.circlepath")
            .foregroundColor(.secondary)
            .frame(width: 24, height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .dewToolTip("Versions")
        .accessibilityLabel("Versions")
        .dewPopover(isPresented: $showVersions, arrowEdge: .bottom) {
          VStack(spacing: 0) {
            SettingsMenuCell(title: TweaksPreferencesView.versionTitle(tweak.version, savedAt: tweak.updatedAt, by: tweak.source.by, current: true),
                             selected: true, id: "\(id).version.\(tweak.version)") { showVersions = false }
            ForEach(tweak.versions, id: \.version) { v in
              SettingsMenuCell(title: TweaksPreferencesView.versionTitle(v.version, savedAt: v.savedAt, by: v.by, current: false),
                               selected: false, id: "\(id).version.\(v.version)") {
                restore(v.version)
                showVersions = false
              }
            }
          }
        }
        .accessibilityIdentifier("preferences.versions.\(id)")
        .e2eFrame("preferences.versions.\(id)")
      }

      Toggle(isOn: Binding(get: { showsOn }, set: setOn)) {}
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(allOff ? .secondary : theme.accent)
        .labelsHidden()
        .disabled(tweak.recipe.knownKind == nil)
        .accessibilityLabel(tweak.recipe.name)
        .accessibilityIdentifier("preferences.toggle.\(id)")
        .e2eFrame("preferences.toggle.\(id)")
    }
    .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
    .padding(.vertical, 7)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.accent.opacity(selected ? 0.12 : hovered ? 0.06 : 0))
    .opacity(allOff || !tweak.isOn ? 0.75 : 1)
    .cmdHover { hovering in
      guard hoverEnabled else { return }
      hovered = hovering
    }
  }
}
