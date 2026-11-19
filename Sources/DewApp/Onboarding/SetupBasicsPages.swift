import AppKit
import DewCore
import SwiftUI

// The basics, in two steps (the one page of six tiles was cluttered, its menus were Apple's,
// not our glass): Search your way (search and AI, with Lazy Search on the right where the app opens it) and Browse in
// peace (the ad blocker, passwords, shortcuts, with the spam ad that pops). Every choice shows on the page, as cards to
// click, except the password managers, whose list can be long: those open in Dew's glass (`SetupGlassMenu`).

// MARK: Search your way

struct SearchColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    switch system.searchLayout {
    case .tiles: tilesColumn
    case .split, .bigTiles: if system.asking { askColumn } else { searchOnlyColumn }
    case .menus: menusColumn
    }
  }

  private var settings: CommandSettings { system.settings }
  private var big: Bool { system.searchLayout == .bigTiles }

  /// The split's header: AI is a step of its own, one dot more.
  private var splitHeader: SetupStepHeader {
    SetupStepHeader(step: header.step + (system.asking ? 1 : 0), count: header.count + 1, canGoBack: header.canGoBack,
                    showsBack: header.showsBack) { system.goBack() }
  }

  private var engines: [SearchEngine] { SearchEngine.allCases.filter(\.usableAsInitialDefault) }

  private var continueButton: SetupPrimaryButton {
    SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }
  }

  private var aiRow: some View {
    SetupSettingRow(id: "setup.basics.ai", title: "AI features", detail: "Dew Agent, previews, smart names", toggle: system.aiOn,
                    action: { system.setAI(!system.aiOn) }) {
      Image(systemName: "sparkles").font(.system(size: 17, weight: .medium))
        .foregroundStyle(system.aiOn ? SetupColors.grape : .secondary)
    }
  }

  // Today's: every choice on one step.
  private var tilesColumn: some View {
    SetupColumn(header: header, title: "Search your way", subtitle: "What you type in Lazy Search goes here.", primary: continueButton) {
      VStack(alignment: .leading, spacing: 0) {
        SetupSectionLabel(text: "Search with")
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(SetupChip.width), spacing: SetupChip.spacing), count: 3),
                  spacing: SetupChip.spacing) {
          ForEach(engines, id: \.rawValue) { engine in
            SetupChip(id: "setup.search.\(engine.rawValue)", title: engine.displayTitle, icon: OnboardingSystem.icon(for: engine),
                      selected: settings.preferredSearchEngine == engine) { system.setSearchEngine(engine) }
          }
        }
        aiRow.padding(.top, 16)
      }
    }
  }

  // Split, step one: the search engine alone.
  private var searchOnlyColumn: some View {
    SetupColumn(header: splitHeader, title: "Search your way", subtitle: "What you type in Lazy Search goes here.",
                primary: SetupPrimaryButton(title: "Continue") { system.asking = true }) {
      if big {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(SetupBigTile.width(3)), spacing: 10), count: 3), spacing: 10) {
          ForEach(engines, id: \.rawValue) { engine in
            SetupBigTile(id: "setup.search.\(engine.rawValue)", title: engine.displayTitle, icon: OnboardingSystem.icon(for: engine),
                         width: SetupBigTile.width(3), selected: settings.preferredSearchEngine == engine) { system.setSearchEngine(engine) }
          }
        }
      } else {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(SetupWideTile.width), spacing: 10), count: 2), spacing: 10) {
          ForEach(engines, id: \.rawValue) { engine in
            SetupWideTile(id: "setup.search.\(engine.rawValue)", title: engine.displayTitle, icon: OnboardingSystem.icon(for: engine),
                          selected: settings.preferredSearchEngine == engine) { system.setSearchEngine(engine) }
          }
        }
      }
    }
  }

  // Split, step two: AI.
  private var askColumn: some View {
    SetupColumn(header: splitHeader, title: "AI features", subtitle: "Good to go as is. Change it in Settings.", primary: continueButton) {
      aiRow
    }
  }

  // One step, each engine choice a row that opens Dew's glass menu.
  private var menusColumn: some View {
    SetupColumn(header: header, title: "Search your way", subtitle: "What you type in Lazy Search goes here.", primary: continueButton) {
      VStack(alignment: .leading, spacing: 12) {
        SetupEngineMenuRow(id: "setup.search.menu", title: "Search with", current: settings.preferredSearchEngine.displayTitle,
                           icon: OnboardingSystem.icon(for: settings.preferredSearchEngine),
                           choices: engines.map { engine in
                             SetupMenuChoice(id: engine.rawValue, title: engine.displayTitle, previewIcon: OnboardingSystem.icon(for: engine),
                                             selected: settings.preferredSearchEngine == engine) { system.setSearchEngine(engine) }
                           })
        aiRow
      }
    }
  }
}

/// A choice, icon beside its name, two to a row (the split's search step).
struct SetupWideTile: View {
  let id: String
  let title: String
  let icon: SetupPreviewSpec.Icon
  let selected: Bool
  let pick: () -> Void
  static let width: CGFloat = (SetupMetrics.columnWidth - 10) / 2

  var body: some View {
    Button(action: pick) {
      HStack(spacing: 10) {
        PreviewFavicon(icon, size: 20)
        Text(verbatim: title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
        Spacer(minLength: 0)
      }
      .foregroundStyle(.primary)
      .padding(.leading, 14)
      .frame(width: Self.width, height: 58)
      .background { SetupSelectableCard(selected: selected, cornerRadius: 12) }
      .overlay(alignment: .topTrailing) { if selected { SetupRadio(on: true, size: 15).padding(6) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .e2eFrame(id)
  }
}

/// A choice as a tall card, a big icon over its name (the split's big-tile form).
struct SetupBigTile: View {
  let id: String
  let title: String
  let icon: SetupPreviewSpec.Icon
  let width: CGFloat
  let selected: Bool
  let pick: () -> Void
  static func width(_ count: Int) -> CGFloat { (SetupMetrics.columnWidth - CGFloat(count - 1) * 10) / CGFloat(count) }

  var body: some View {
    Button(action: pick) {
      VStack(spacing: 9) {
        PreviewFavicon(icon, size: 26)
        Text(verbatim: title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
      }
      .foregroundStyle(.primary)
      .frame(width: width, height: 86)
      .background { SetupSelectableCard(selected: selected, cornerRadius: 12) }
      .overlay(alignment: .topTrailing) { if selected { SetupRadio(on: true, size: 15).padding(6) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .e2eFrame(id)
  }
}

/// A setting row whose choices open in Dew's glass menu (the menus form): its name, what's picked, a chevron.
private struct SetupEngineMenuRow: View {
  let id: String
  let title: String
  let current: String
  let icon: SetupPreviewSpec.Icon
  let choices: [SetupMenuChoice]
  @State private var open = false
  @State private var pending: (() -> Void)?

  var body: some View {
    SetupSettingRow(id: id, title: title, detail: current, chevron: true, action: { open.toggle() }) {
      PreviewFavicon(icon, size: 20)
    }
    .dewPopover(isPresented: $open, arrowEdge: .bottom) {
      SetupGlassMenu(id: "\(id).list", choices: choices) { pick in
        pending = pick
        open = false
      }
      .onDisappear {
        let pick = pending
        pending = nil
        pick?()
      }
    }
  }
}

// MARK: Browse in peace

struct BrowsingColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    SetupColumn(header: header, title: "Browse in peace", subtitle: "Good to go as is. Change them in Settings.",
                primary: SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }) {
      VStack(alignment: .leading, spacing: 0) {
        adBlocker
        SetupPasswordsRow(system: system).padding(.top, 16)
        SetupSectionLabel(text: "Shortcuts").padding(.top, 22)
        HStack(spacing: 10) {
          shortcutCard(.modern, line: "Single keys, no ⌘")
          shortcutCard(.traditional, line: "Same as other browsers")
        }
      }
    }
    .onAppear { system.adBlockerStartsOff() }
  }

  private var adBlocker: some View {
    let on = system.adBlockerOn
    let detail = on ? system.adBlockerExtensionName ?? "Blocks ads and trackers" : "Shows ads"
    return SetupSettingRow(id: "setup.basics.adBlocker", title: "Ad blocker", detail: detail, toggle: on,
                           action: { system.setAdBlocker(on: !on) }) {
      Image(systemName: on ? "checkmark.shield" : "shield.slash").font(.system(size: 17, weight: .medium))
        .foregroundStyle(on ? Color.green : .secondary)
    }
  }

  private func shortcutCard(_ mode: ShortcutMappingMode, line: String) -> some View {
    let on = system.settings.shortcutMappingMode == mode
    let keys = SetupShortcutExample.keys(mode), does = SetupShortcutExample.does
    return Button { system.setShortcutMode(mode) } label: {
      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: mode.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
        HStack(spacing: 4) {
          ForEach(keys, id: \.self) { SetupKeycap(text: $0) }
          Text(verbatim: does).font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.leading, 3)
        }
        Text(verbatim: line).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(10)
      .frame(width: (SetupMetrics.columnWidth - 10) / 2, alignment: .leading)
      .background { SetupSelectableCard(selected: on, cornerRadius: 12) }
      // The picked one's check, where Pick your apps' tiles have it.
      .overlay(alignment: .topTrailing) { if on { SetupRadio(on: true, size: 16).padding(8) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityAddTraits(on ? .isSelected : [])
    .e2eFrame("setup.shortcuts.\(mode.rawValue)")
  }
}

/// Passwords: what fills them in now, and a click opens the choices in Dew's glass under the row. A choice runs once the
/// glass has gone. An extension not installed yet installs quietly behind the setup, with no store page
/// (`DefaultExtensionInstalls`); the row shows the pick at once, as it will once it's in (Dew Keychain fills meanwhile).
private struct SetupPasswordsRow: View {
  let system: OnboardingSystem
  @State private var open = false
  @State private var pending: (() -> Void)?

  var body: some View {
    let provider = system.extensionDefaults
    let current = provider?.shownDefault(.passwordManager) ?? ExtensionDefaults.builtIn
    let choice = provider?.passwordManagerChoices.first { $0.id == current }
    SetupSettingRow(id: "setup.basics.passwords", title: "Passwords", detail: detail(current, name: choice?.title),
                    chevron: true, action: { open.toggle() }) {
      // The rows' one icon style: an outline symbol whose colour follows the setting.
      Image(systemName: current == ExtensionDefaults.off ? "key.slash" : "key").font(.system(size: 17, weight: .medium))
        .foregroundStyle(current == ExtensionDefaults.off ? Color.secondary : SetupColors.accent)
    }
    .dewPopover(isPresented: $open, arrowEdge: .bottom) {
      SetupGlassMenu(id: "setup.passwordsMenu", choices: choices(provider, current: current)) { pick in
        pending = pick
        open = false
      }
      .onDisappear {
        let pick = pending
        pending = nil
        pick?()
      }
    }
  }

  private func choices(_ provider: (any ExtensionDefaultsProviding)?, current: String) -> [SetupMenuChoice] {
    guard let provider else { return [] }
    return provider.passwordManagerChoices.map { choice in
      SetupMenuChoice(id: choice.id, title: choice.title, subtitle: choice.id == ExtensionDefaults.builtIn ? "Built in, synced with iCloud" : nil,
                      icon: choice.id == ExtensionDefaults.builtIn ? nil : choice.icon, logo: choice.id == ExtensionDefaults.builtIn,
                      selected: choice.id == current) { provider.setDefaultInSetup(choice.id, kind: .passwordManager) }
    }
  }

  /// "Dew Keychain · 214 from Arc" when the import brought passwords, else what fills them in.
  private func detail(_ current: String, name: String?) -> String {
    switch current {
    case ExtensionDefaults.builtIn:
      // "Dew Keychain · 214 from Arc"; with a browser's name too long for the line, "… 2,145 imported".
      if let imported = system.importedPasswords {
        let from = "Dew Keychain · \(imported.count) from \(imported.source)"
        return SetupRowDetail.fits(from, chevron: true) ? from : "Dew Keychain · \(imported.count) imported"
      }
      return "Dew Keychain, synced"
    case ExtensionDefaults.off: return "Not filled in"
    default: return name ?? "An extension"
    }
  }
}

// MARK: The parts

/// A group's name over its choices.
struct SetupSectionLabel: View {
  let text: String

  var body: some View {
    Text(verbatim: text).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).padding(.bottom, 8)
  }
}

/// One choice among a few, on the page: its icon over its name on a card, the picked one raised with the mandarin ring
/// (`SetupSelectableCard`). Three to a row; a name is never shrunk or cut (`fits`).
struct SetupChip: View {
  let id: String
  let title: String
  let icon: SetupPreviewSpec.Icon
  let selected: Bool
  let pick: () -> Void

  static let spacing: CGFloat = 8
  static let width: CGFloat = (SetupMetrics.columnWidth - 2 * spacing) / 3
  static let height: CGFloat = 42
  static let fontSize: CGFloat = 12.5
  /// The room for a name: the chip less 6 pt each side.
  static let nameWidth = width - 12

  /// `title` fits a chip at its full size.
  static func fits(_ title: String) -> Bool {
    (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: fontSize, weight: .semibold)]).width <= nameWidth
  }

  var body: some View {
    Button(action: pick) {
      VStack(spacing: 4) {
        PreviewFavicon(icon, size: 16)
        Text(verbatim: title).font(.system(size: Self.fontSize, weight: .semibold)).lineLimit(1)
      }
      .foregroundStyle(.primary)
      .frame(width: Self.width, height: Self.height)
      .background { SetupSelectableCard(selected: selected, cornerRadius: 10) }
      // The picked one's check, as on every setup card (Pick your apps' tiles: 14 pt, 5 pt in).
      .overlay(alignment: .topTrailing) { if selected { SetupRadio(on: true, size: 14).padding(5) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .e2eFrame(id)
  }
}

/// A setting across the column: its icon, its name and what it's set to, then a switch, or a chevron when a click
/// opens its choices. The whole row flips the switch or opens them.
/// A setting row's detail line (`SetupSettingRow`): its size and its room.
enum SetupRowDetail {
  static let size: CGFloat = 11.5

  /// The line's room: the column less the row's 12 pt insets, its 24 pt icon, the row's three 11 pt gaps (icon, text,
  /// spacer, control), the spacer's 6 pt and the switch (30 pt) or the chevron (22 pt).
  static func width(chevron: Bool) -> CGFloat {
    SetupMetrics.columnWidth - 2 * 12 - 24 - 3 * 11 - 6 - (chevron ? 22 : 30)
  }

  /// `text` fits the line at its size (nothing on these steps is shrunk or cut: 2026-11-11).
  static func fits(_ text: String, chevron: Bool = false) -> Bool {
    (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size)]).width <= width(chevron: chevron)
  }
}

struct SetupSettingRow<Icon: View>: View {
  let id: String
  let title: String
  let detail: String
  /// A switch: its state.
  var toggle: Bool?
  /// A click opens choices (a chevron instead of a switch).
  var chevron = false
  let action: () -> Void
  @ViewBuilder let icon: Icon

  var body: some View {
    Button(action: action) {
      HStack(spacing: 11) {
        icon.frame(width: 24, height: 24)
        VStack(alignment: .leading, spacing: 1) {
          Text(verbatim: title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
          Text(verbatim: detail).font(.system(size: SetupRowDetail.size)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 6)
        if let toggle {
          SetupSwitch(on: toggle)
        } else if chevron {
          Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .background(Circle().fill(Color.primary.opacity(0.06)))
        }
      }
      .padding(.horizontal, 12)
      .frame(width: SetupMetrics.columnWidth, height: 48)
      .background { SetupSelectableCard(selected: false, cornerRadius: 12) }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: title))
    .accessibilityValue(Text(verbatim: toggle.map { $0 ? "On" : "Off" } ?? detail))
    .accessibilityAddTraits(.isButton)
    .e2eFrame(id)
  }
}

/// A key as a keycap ("space", "⌘", "T").
struct SetupKeycap: View {
  let text: String

  var body: some View {
    Text(verbatim: text)
      .font(.system(size: 10.5, weight: .semibold, design: .rounded))
      .foregroundStyle(.primary.opacity(0.8))
      .padding(.horizontal, 5)
      .frame(minWidth: 18, minHeight: 18)
      .background {
        RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Color.primary.opacity(0.07))
          .overlay(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
          }
      }
  }
}

/// A choice in a glass menu.
struct SetupMenuChoice: Identifiable {
  let id: String
  let title: String
  var subtitle: String?
  var icon: IconSpec?
  /// A setup preview icon (an engine's) in the icon's place.
  var previewIcon: SetupPreviewSpec.Icon?
  /// Dew's own logo in the icon's place.
  var logo = false
  let selected: Bool
  let pick: () -> Void
}

/// A setup menu in Dew's glass (`dewPopover`), not AppKit's: the choices as rows with their icons, the current one
/// ticked; the pointer or ↑ ↓ light a row, Return or a click picks it, Esc closes (as the sidebar's create menu).
struct SetupGlassMenu: View {
  let id: String
  let choices: [SetupMenuChoice]
  /// The row's pick, handed back to run once the menu has gone.
  let picked: (@escaping () -> Void) -> Void
  @State private var lit: String?
  @FocusState private var focused: Bool

  static let width: CGFloat = 280

  var body: some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(choices) { row($0) }
      }
      .padding(6)
    }
    .scrollIndicators(.automatic)
    .frame(width: Self.width)
    .frame(maxHeight: 6 * 40 + 12)
    .fixedSize(horizontal: false, vertical: true)
    .focusable()
    .focusEffectDisabled()
    .focused($focused)
    .onAppear {
      lit = choices.first(where: \.selected)?.id
      Task { @MainActor in focused = true }
    }
    .onKeyPress(.downArrow) { move(1); return .handled }
    .onKeyPress(.upArrow) { move(-1); return .handled }
    .onKeyPress(.return) { pickLit(); return .handled }
    .onKeyPress(.space) { pickLit(); return .handled }
    .onExitCommand { picked {} }
    .accessibilityElement(children: .contain)
    .e2eFrame(id)
  }

  private func row(_ choice: SetupMenuChoice) -> some View {
    let isLit = lit == choice.id
    return Button { picked(choice.pick) } label: {
      HStack(spacing: 10) {
        Group {
          if choice.logo {
            DewLogoImage()
          } else if let icon = choice.icon {
            IconGlyph(icon: icon, font: .system(size: 14), size: 18)
          } else if let icon = choice.previewIcon {
            PreviewFavicon(icon, size: 18)
          }
        }
        .frame(width: 18, height: 18)
        VStack(alignment: .leading, spacing: 0) {
          Text(verbatim: choice.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
          if let subtitle = choice.subtitle {
            Text(verbatim: subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
          }
        }
        Spacer(minLength: 8)
        if choice.selected {
          Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(SetupColors.accent)
        }
      }
      .padding(.horizontal, 9)
      .frame(height: choice.subtitle == nil ? 32 : 40)
      .background(RoundedRectangle(cornerRadius: Metrics.tabRowCornerRadius - 2, style: .continuous)
        .fill(Color.primary.opacity(isLit ? 0.08 : 0)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .dewPointerStyle(.link)
    // Pointer action: none — lights the row
    .onHover { inside in if inside { lit = choice.id } }
    .animationWrapper(.easeOut(duration: 0.1), value: isLit)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: choice.title))
    .accessibilityAddTraits(choice.selected ? [.isButton, .isSelected] : .isButton)
    .e2eFrame("\(id).\(choice.id)")
  }

  private func move(_ step: Int) {
    guard !choices.isEmpty else { return }
    let index = lit.flatMap { id in choices.firstIndex { $0.id == id } }
    let next = index.map { min(max(0, $0 + step), choices.count - 1) } ?? (step > 0 ? 0 : choices.count - 1)
    lit = choices[next].id
  }

  private func pickLit() {
    guard let choice = choices.first(where: { $0.id == lit }) else { return }
    picked(choice.pick)
  }
}
