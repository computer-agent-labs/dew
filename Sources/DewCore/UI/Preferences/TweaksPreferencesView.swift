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

  /// The grey line above the list: what to do, and why nothing runs when that's so.
  static func intro(off: Bool, held: Bool) -> String {
    if held && !off { return "Dew opened with ⌥ held, so tweaks are off until you turn them back on." }
    if off { return "All tweaks are off. Turn them back on below." }
    return "Ask Dew for a tweak. Switch one off, or pick some to remove them."
  }

  /// A row's subtitle: its kind, where it applies, and what keeps it from running when it's on.
  static func subtitle(_ tweak: Tweak, workspaceTitle: String?, trouble: String? = nil, problems: [TweakCheck.Problem] = []) -> String {
    var parts: [String] = [tweak.recipe.isAICommand ? "AI command" : tweak.recipe.knownKind?.title ?? "Needs a newer Dew"]
    if let blocked = blockedReason(problems) { parts.append(blocked) }
    if let site = tweak.recipe.scope.site { parts.append(site) }
    if tweak.recipe.scope.workspaceID != nil { parts.append(workspaceTitle.map { "Only in \($0)" } ?? "Its workspace is gone") }
    if tweak.version > 1 { parts.append("Version \(tweak.version)") }
    if let trouble { parts.append(trouble) }
    return parts.joined(separator: " · ")
  }

  /// Why a tweak that came by sync doesn't run here, when its kind alone doesn't say: a step this Dew doesn't know
  /// (likely a newer Dew's), else anything else its check refuses.
  static func blockedReason(_ problems: [TweakCheck.Problem]) -> String? {
    guard !problems.isEmpty, !problems.contains(where: { if case .unknownKind = $0 { true } else { false } }) else { return nil }
    let stepProblem = problems.contains { problem in
      switch problem {
      case .badStep, .pageStep, .commandStep, .noSteps, .tooManySteps: true
      default: false
      }
    }
    return stepProblem ? "Needs a newer Dew" : "Can't run here"
  }

  /// What's wrong with a page tweak that's on, on this Mac: paused after a crash, stopped finding what it acts on, or
  /// too slow on a page. Nil when nothing is.
  static func troubleNote(_ library: BrowserLibrary, _ tweak: Tweak) -> String? {
    guard tweak.isOn else { return nil }
    if library.tweaksPausedHere.contains(tweak.id) { return "Paused on this Mac" }
    switch library.tweakTrouble[tweak.id] {
    case .stoppedMatching: return "Stopped working"
    case .tooSlow: return "Too slow on a page"
    case nil: return nil
    }
  }

  /// The button at the bottom: what's picked, else all tweaks off or back on (search aside, as Data's clears all).
  static func actionTitle(picked: Int, allOff: Bool) -> String {
    if picked > 0 { return "Remove \(picked) \("tweak".pluralize(count: picked))" }
    return allOff ? "Turn tweaks back on" : "Turn off all tweaks"
  }

  /// The kinds the menu offers: those that have a tweak, in `Kind`'s order, then any a newer Dew made.
  static func kinds(_ tweaks: [Tweak]) -> [String] {
    let present = Set(tweaks.map(\.recipe.kind))
    let known = TweakRecipe.Kind.allCases.map(\.rawValue).filter(present.contains)
    return known + present.subtracting(known).sorted()
  }

  static func kindTitle(_ raw: String?) -> String {
    guard let raw else { return "All tweaks" }
    return TweakRecipe.Kind(rawValue: raw).map { "\($0.title)s" } ?? "From a newer Dew"
  }

  /// The rows shown: of the chosen kind, whose name or site matches the search.
  static func shown(_ tweaks: [Tweak], kind: String?, search: String) -> [Tweak] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return tweaks.filter { t in
      (kind == nil || t.recipe.kind == kind)
        && (query.isEmpty || t.recipe.name.lowercased().contains(query) || (t.recipe.scope.site?.contains(query) ?? false))
    }
  }

  /// How a version reads in its menu: "Version 2 · 4 Nov · Dew Agent".
  static func versionTitle(_ version: Int, savedAt: Date, by: String?, current: Bool) -> String {
    let when = current ? "now" : savedAt.formatted(.dateTime.day().month(.abbreviated))
    return (["Version \(version)", when] + [by].compactMap { $0 }).joined(separator: " · ")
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
