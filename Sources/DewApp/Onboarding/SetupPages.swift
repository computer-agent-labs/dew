import AppKit
import DewCore
import SwiftUI

/// The setup in the card (the mocks, 2026-10-30): the step's column on the left, the app on the right.
/// The app stays put from step to step and changes with what each one sets; the column fades
/// from one step to the next.
struct SetupView: View {
  let system: OnboardingSystem
  /// The window's corners (`WindowCorners`): the card is the window.
  let cornerRadius: CGFloat

  private var model: OnboardingModel { system.model }

  /// The column shown: the page, and on the import page its stage.
  private var columnKey: String {
    model.page == .importData ? "import.\(model.importStage == .pick ? "pick" : "what")" : model.page.rawValue
  }

  var body: some View {
    SetupCard(cornerRadius: cornerRadius) {
      ZStack(alignment: .topLeading) {
        column
          .id(columnKey)
          .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: model.isBack ? -12 : 12)).animation(.easeOut(duration: 0.25).delay(0.08)),
                                  removal: .opacity.animation(.easeIn(duration: 0.12))))
      }
      .frame(width: SetupMetrics.columnWidth + 68)
    } right: {
      ZStack {
        SetupAppPreview(spec: system.previewSpec)
          .background { SetupViewAnchor { system.previewAnchor = $0 } }
          .transition(.opacity)
          .e2eFrame("setup.preview")
      }
      .animationWrapper(.easeInOut(duration: 0.35), value: model.page == .welcome)
    }
    .animationWrapper(.easeInOut(duration: 0.3), value: columnKey)
    .onChange(of: model.page, initial: true) { _, _ in system.pageDidAppear() }
    .overlay {
      Color.clear.e2eFrame("setup.page.\(columnKey)").allowsHitTesting(false)
    }
    .e2eFrame("setup.card")
  }

  private var header: SetupStepHeader {
    // Not while macOS asks about the default browser: its prompt would stay up over the pages after (2026-11-11).
    SetupStepHeader(step: model.step, count: model.stepCount, canGoBack: model.canGoBack && !system.askingForDefault,
                    showsBack: model.showsBack) { system.goBack() }
  }

  @ViewBuilder private var column: some View {
    switch model.page {
    case .importData:
      if model.importStage == .pick { ImportPickColumn(system: system, header: header) } else { ImportWhatColumn(system: system, header: header) }
    case .apps: PickAppsColumn(system: system, header: header)
    case .look: LookColumn(system: system, header: header)
    case .basics: BasicsColumn(system: system, header: header)
    case .defaultBrowser: DefaultBrowserColumn(system: system, header: header)
    case .welcome: WelcomeColumn(system: system)
    }
  }
}

// MARK: Import: pick a browser

private struct ImportPickColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  /// Rows shown before "More browsers".
  private static let shownBeforeMore = 3

  var body: some View {
    let sources = system.sources
    let picked = system.selectedBrowser
    SetupColumn(header: header, title: "Bring it all over", subtitle: "Tabs, passwords and history, as you had them.",
                primary: SetupPrimaryButton(title: picked.map { "Continue with \($0.displayName)" } ?? "Continue") {
                  if picked == nil { system.startFresh() } else { Task { await system.showWhatComesOver() } }
                },
                secondary: SetupSecondaryButton(title: "Start fresh", id: "setup.startFresh") { system.startFresh() }) {
      if sources.isEmpty {
        Text("No other browser on this Mac has anything to bring. Start fresh, and pick your apps next.")
          .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if system.showsAllSources || sources.count <= Self.shownBeforeMore + 1 {
        ScrollView(.vertical) {
          VStack(spacing: 10) { ForEach(sources) { row($0) } }.padding(1)
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: 4 * 56 + 3 * 10 + 2)
      } else {
        VStack(spacing: 10) {
          ForEach(sources.prefix(Self.shownBeforeMore)) { row($0) }
          moreRow(Array(sources.dropFirst(Self.shownBeforeMore)))
        }
      }
    }
  }

  private func icon(_ browser: ImportBrowser) -> NSImage? {
    system.importer?.iconImage(for: browser)
  }

  private func row(_ source: ImportBrowserOption) -> some View {
    let selected = system.selectedBrowser == source.browser
    return Button { system.chooseSource(source.browser) } label: {
      SetupChoiceRow(selected: selected, title: source.browser.displayName, detail: SetupImport.detail(source)) {
        SetupAppIcon(image: icon(source.browser), size: 32, fallback: source.browser.iconFallback)
      } trailing: {
        SetupRadio(on: selected)
      }
      .opacity(source.hasData ? 1 : 0.6)
    }
    .buttonStyle(SignInPressStyle())
    // VoiceOver says which browser is picked (the radio only shows it).
    .accessibilityAddTraits(selected ? .isSelected : [])
    .e2eFrame("setup.source.\(source.browser.rawValue)")
  }

  /// "Zen, Brave, Firefox, Dia and 4 more": as many names as fit the row's line.
  static func moreCaption(_ names: [String]) -> String {
    for shown in stride(from: min(4, names.count), through: 1, by: -1) {
      let rest = names.count - shown
      let caption = names.prefix(shown).joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
      if caption.count <= 34 { return caption }
    }
    return "\(names.count) more"
  }

  private func moreRow(_ rest: [ImportBrowserOption]) -> some View {
    let names = Self.moreCaption(rest.map(\.browser.displayName))
    return Button { withAppAnimation(.easeInOut(duration: 0.25)) { system.showsAllSources = true } } label: {
      SetupChoiceRow(title: "More browsers", detail: names) {
        // The first three, in the caption's order.
        SetupIconCluster(images: rest.prefix(3).map { icon($0.browser) })
      } trailing: {
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).frame(width: 18)
      }
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("setup.moreSources")
  }
}

/// App icons by URL, read once (Launch Services is slow enough to feel in a list).
@MainActor
enum SetupIconCache {
  private static var images: [URL: NSImage] = [:]

  static func image(at url: URL?) -> NSImage? {
    guard let url else { return nil }
    if let image = images[url] { return image }
    let image = NSWorkspace.shared.icon(forFile: url.path)
    images[url] = image
    return image
  }
}

// MARK: Import: what comes over, bringing it over, all moved in

private struct ImportWhatColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  private var flow: ImportFlow? { system.importFlow }
  private var stage: OnboardingImportStage { system.model.importStage }
  private var done: Bool { stage == .done }
  private var sourceName: String { system.selectedSourceName }

  var body: some View {
    let rows = system.importRows
    SetupColumn(header: header, title: done ? "All moved in" : "What comes over",
                subtitle: done ? "Right where you had it." : "Untick anything you’d rather leave in \(sourceName).",
                primary: primary) {
      VStack(alignment: .leading, spacing: 14) {
        profiles
        list(rows)
        callout
      }
    }
  }

  private var primary: SetupPrimaryButton {
    switch stage {
    case .done:
      return SetupPrimaryButton(title: "Continue") { system.leaveImport() }
    case .importing:
      let progress = flow?.progress
      let title = progress?.phase == .saving ? "Putting it in place…" : progress?.phase == .waitingForKeychain ? "Waiting for your password…"
        : progress == nil ? "Checking with your Mac…" : "Bringing it over…"
      return SetupPrimaryButton(title: title, progress: progress?.fraction ?? 0) {}
    case .pick, .what:
      if flow?.nothingSelected ?? true {
        return SetupPrimaryButton(title: "Continue without it") { system.startFresh() }
      }
      return SetupPrimaryButton(title: "Bring it over") { system.bringItOver() }
    }
  }

  /// A browser with two or more profiles: each one, ticked (all come over unless unticked). The first
  /// ticked goes into Personal, each other into a Dew profile of its name. Hidden once it's done, and with one profile.
  @ViewBuilder private var profiles: some View {
    let profiles = system.importProfiles
    if !profiles.isEmpty, !done {
      let rows = VStack(spacing: 0) {
        ForEach(Array(profiles.enumerated()), id: \.element.id) { index, profile in
          profileRow(profile, last: index == profiles.count - 1)
        }
      }
      Group {
        if profiles.count > 3 { ScrollView { rows }.frame(height: 25 * 3 + 12) } else { rows }
      }
      .padding(.vertical, 2)
      .background { SetupListWell() }
      .e2eFrame("setup.importProfiles")
    }
  }

  private func profileRow(_ profile: ImportProfile, last: Bool) -> some View {
    let on = system.isProfileOn(profile)
    let destination = system.importDestination(profile)
    return Button { system.toggleProfile(profile) } label: {
      HStack(spacing: 9) {
        Image(systemName: "person.crop.circle").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).frame(width: 18)
        HStack(spacing: 5) {
          Text(verbatim: profile.name).font(.system(size: 12.5, weight: .semibold))
          if on {
            Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
            (destination.map { Text(verbatim: $0) } ?? Text("Its own profile")).font(.system(size: 12.5)).foregroundStyle(.secondary)
          }
        }
        .lineLimit(1)
        Spacer(minLength: 4)
        SetupCheckbox(on: on).frame(width: 14, height: 14).padding(.leading, 2)
      }
      .foregroundStyle(.primary)
      .opacity(on ? 1 : 0.55)
      .padding(.horizontal, 10)
      .frame(height: 25)
      .contentShape(Rectangle())
      .overlay(alignment: .bottom) {
        if !last { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5).padding(.leading, 37) }
      }
    }
    .buttonStyle(.plain)
    .accessibilityValue(Text(on ? "On" : "Off"))
    .allowsHitTesting(stage == .what)
    .e2eFrame("setup.importProfile.\(profile.name)")
  }

  private func list(_ rows: [SetupImportRow]) -> some View {
    VStack(spacing: 0) {
      if flow?.scanning == true && rows.allSatisfy({ $0.count == nil }) {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 100)
      } else {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          self.row(row, last: index == rows.count - 1)
        }
      }
    }
    .padding(.vertical, 2)
    .background { SetupListWell() }
    .e2eFrame("setup.importItems")
  }

  private func row(_ row: SetupImportRow, last: Bool) -> some View {
    let on = system.isOn(row)
    let summary = system.importSummary
    let landed = summary?.succeeded.isDisjoint(with: row.types) == false
    let failed = done && !landed && !(summary?.failures.filter { row.types.contains($0.key) && $0.value != .unsupported }.isEmpty ?? true)
    // Done: what landed is lit, the rest (skipped, left out) dimmed.
    let lit = done ? landed : on
    return Button { system.toggle(row) } label: {
      HStack(spacing: 9) {
        // A disc where the row has its badge in the picture (green once it landed); a plain symbol otherwise.
        if done ? landed : row.target != nil {
          SetupRowBadge(symbol: row.symbol, done: done)
        } else {
          Image(systemName: Self.outline(row.symbol)).font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).frame(width: 18)
        }
        if done {
          Text(verbatim: row.landsAs ?? row.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
        } else {
          HStack(spacing: 5) {
            Text(verbatim: row.title).font(.system(size: 12.5, weight: .semibold))
            if let landsAs = row.landsAs {
              Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
              Text(verbatim: landsAs).font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
          }
          .lineLimit(1)
        }
        Spacer(minLength: 4)
        trailing(row, on: on, landed: landed, failed: failed)
      }
      .foregroundStyle(.primary)
      .opacity(lit ? 1 : 0.55)
      .padding(.horizontal, 10)
      .frame(height: 25)
      .contentShape(Rectangle())
      .overlay(alignment: .bottom) {
        if !last { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5).padding(.leading, 37) }
      }
    }
    .buttonStyle(.dewPlain)
    // VoiceOver says whether it comes over (the tick only shows it); done, the row's own words say what landed.
    .accessibilityValue(done ? Text(verbatim: "") : Text(on ? "On" : "Off"))
    // Not `.disabled`: that dims what landed.
    .allowsHitTesting(stage == .what)
    .e2eFrame("setup.importItem.\(row.id)")
  }

  /// A plain row's symbol, in outline (the discs keep the filled ones).
  static func outline(_ symbol: String) -> String {
    symbol == "key.fill" ? "key.horizontal" : symbol.replacingOccurrences(of: ".fill", with: "")
  }

  @ViewBuilder private func trailing(_ row: SetupImportRow, on: Bool, landed: Bool, failed: Bool) -> some View {
    if done {
      if failed {
        Text("Didn’t come over").font(.system(size: 11.5)).foregroundStyle(.secondary)
      } else if !landed {
        Text(verbatim: "Left in \(sourceName)").font(.system(size: 11.5)).foregroundStyle(.secondary)
      } else if let count = row.count {
        Text(verbatim: count).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary)
      }
    } else {
      if let count = row.count { Text(verbatim: count).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(.secondary) }
      Group {
        let progress = flow?.progress
        if stage == .importing, on, let progress, row.types.isSubset(of: Set(progress.done)) {
          Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(Color.green)
        } else if stage == .importing, on, let current = progress?.current, row.types.contains(current) {
          ProgressView().controlSize(.mini)
        } else {
          SetupCheckbox(on: on)
        }
      }
      .frame(width: 14, height: 14)
      .padding(.leading, 2)
    }
  }

  /// One slot under the list: the heads-up for the first prompt the user will meet, the wait for a switch in System
  /// Settings, what went wrong and what to do — never silent — or, done, that the browser kept everything.
  @ViewBuilder private var callout: some View {
    if let flow, let browser = flow.browser {
      let app = browser.appName
      if let problem = flow.problem, flow.access != .waitingForBrowserData, flow.access != .waitingForFullDiskAccess {
        SetupPromptCallout(icon: "exclamationmark", title: done ? "Not everything came over" : "Nothing came over", detail: problem.message,
                           actions: problemActions(problem, flow: flow))
          .e2eFrame("setup.importProblem")
      } else if flow.access == .waitingForBrowserData {
        SetupPromptCallout(icon: "lock.fill", title: "Turn on \(app) for Dew",
                           detail: "In the settings that opened, turn on **\(app)**, then come back here",
                           actions: waitActions(flow, settings: .browserData))
          .e2eFrame("setup.importWaiting")
      } else if flow.access == .waitingForFullDiskAccess {
        SetupPromptCallout(icon: "lock.shield.fill", title: "Waiting for Full Disk Access",
                           detail: "Drag Dew into the list that opened, then turn it on",
                           actions: waitActions(flow, settings: .fullDiskAccess))
          .e2eFrame("setup.importWaiting")
      } else if done {
        SetupPromptCallout(icon: "checkmark", title: "\(browser.displayName) stays as it was", detail: "Nothing there was changed or deleted.",
                           done: true)
      } else if let prompt = flow.activePrompt ?? flow.upcomingPrompts.first {
        switch prompt {
        case .keychain:
          SetupPromptCallout(icon: "key.fill", title: "Your Mac will ask for your password",
                             detail: "The one you unlock it with. Then click **Allow**")
            .e2eFrame("setup.importHeadsUp")
        case .browserData:
          SetupPromptCallout(icon: "lock.fill", title: "Your Mac will ask to share \(browser.displayName)’s data",
                             detail: "Turn on **\(app)** in the settings that open")
            .e2eFrame("setup.importHeadsUp")
        case .fullDiskAccess:
          SetupPromptCallout(icon: "lock.shield.fill", title: "Let Dew read \(browser.displayName)",
                             detail: "Choose **Authorize** in the window that opens")
            .e2eFrame("setup.importHeadsUp")
        }
      }
    }
  }

  private func problemActions(_ problem: ImportProblem, flow: ImportFlow) -> [SetupCalloutAction] {
    var actions: [SetupCalloutAction] = []
    if problem.canRetry { actions.append(SetupCalloutAction(title: "Try again", id: "retry") { system.retryImport() }) }
    if let permission = problem.settingsPermission {
      actions.append(SetupCalloutAction(title: "Open Settings", id: "settings") { system.openSettings(for: permission) })
    }
    if flow.mayNeedRelaunch { actions.append(SetupCalloutAction(title: "Quit & Reopen", id: "relaunch") { system.relaunchToContinue() }) }
    actions.append(SetupCalloutAction(title: problem.canContinueWithout ? "Continue without" : "Skip", id: "continue") {
      system.continueWithoutRest()
    })
    return actions
  }

  private func waitActions(_ flow: ImportFlow, settings: ImportPermission) -> [SetupCalloutAction] {
    var actions = [SetupCalloutAction(title: "Try again", id: "retry") { system.retryImport() },
                   SetupCalloutAction(title: "Open Settings", id: "settings") { system.openSettings(for: settings) }]
    if flow.mayNeedRelaunch { actions.append(SetupCalloutAction(title: "Quit & Reopen", id: "relaunch") { system.relaunchToContinue() }) }
    actions.append(SetupCalloutAction(title: "Continue without", id: "continue") { system.continueWithoutRest() })
    return actions
  }
}

// MARK: Pick your apps

private struct PickAppsColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    // The picks not yet in the sidebar: back on this page (or after a relaunch), the ones already added aren't counted.
    let adding = system.newPickCount
    SetupColumn(header: header, title: "Pick your apps", subtitle: "One click away, at the top of your sidebar.",
                primary: SetupPrimaryButton(title: adding == 0 ? "Continue" : "Add \(adding) app\(adding == 1 ? "" : "s")") {
                  Task { await system.model.next() }
                },
                secondary: SetupSecondaryButton(title: "Not now", id: "setup.skipApps") { system.skipApps() }) {
      VStack(spacing: 16) {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(70), spacing: 10), count: 4), spacing: 10) {
          ForEach(OnboardingSystem.appChoices) { choice in tile(choice) }
        }
        Text(verbatim: countText).font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
          .e2eFrame("setup.appsCount")
      }
    }
  }

  private var countText: String {
    let picked = system.pickedApps.count
    let left = system.appletPlaces - picked
    let places = system.appletPlaces
    if picked == 0 { return places == 0 ? "Your applets are full" : "Room for \(places) app\(places == 1 ? "" : "s")" }
    return left > 0 ? "\(picked) picked · room for \(left) more" : "\(picked) picked · that’s all of them"
  }

  private func tile(_ choice: OnboardingSystem.AppChoice) -> some View {
    let on = system.pickedApps.contains(choice.id)
    return Button { system.togglePick(choice.id) } label: {
      VStack(spacing: 5) {
        // Every logo on the same white tile, like an app icon, so they read as one set.
        RoundedRectangle(cornerRadius: 7.5, style: .continuous).fill(.white)
          .overlay { PreviewFavicon(name: choice.icon, size: 18).environment(\.colorScheme, .light) }
          .frame(width: 28, height: 28)
          .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
        Text(verbatim: choice.name).font(.system(size: 12, weight: .medium)).foregroundStyle(.primary.opacity(on ? 1 : 0.85))
          .lineLimit(1)
      }
      .frame(width: 70, height: 66)
      .background { SetupSelectableCard(selected: on, cornerRadius: 12) }
      // Clear of the icon: 14 pt, 5 pt in.
      .overlay(alignment: .topTrailing) { if on { SetupRadio(on: true, size: 14).padding(5) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityAddTraits(on ? .isSelected : [])
    .e2eFrame("setup.app.\(choice.icon)")
  }
}

// MARK: Look

private struct LookColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    SetupColumn(header: header, title: "Pick your look", subtitle: "Change it any time in Settings.",
                primary: SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }) {
      VStack(spacing: 10) {
        HStack(spacing: 10) {
          tile(.magic, "Tinted by each site")
          tile(.light, "Always light")
        }
        HStack(spacing: 10) {
          tile(.dark, "Always dark")
          tile(.system, "Follows your Mac")
        }
      }
    }
  }

  private func tile(_ look: ColorSchemeSetting, _ detail: String) -> some View {
    let on = system.colorScheme == look
    var spec = system.previewSpec
    spec.frameTint = nil
    return Button { system.colorScheme = look } label: {
      VStack(alignment: .leading, spacing: 2) {
        SetupLookThumbnail(look: look, spec: spec, magicTint: system.magicTint)
        Spacer(minLength: 0)
        HStack(spacing: 0) {
          Text(look.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
          Spacer(minLength: 0)
          if on { SetupRadio(on: true, size: 16) }
        }
        Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(10)
      .frame(width: 150, height: 125)
      .background { SetupSelectableCard(selected: on, cornerRadius: 12) }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityAddTraits(on ? .isSelected : [])
    .e2eFrame("setup.look.\(look.rawValue)")
  }
}

// MARK: The basics

private struct BasicsColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    let settings = system.settings
    SetupColumn(header: header, title: "The basics", subtitle: "Good to go as is. Change them in Settings.",
                primary: SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }) {
      VStack(spacing: 10) {
        HStack(spacing: 10) {
          SetupBasicsTile(id: "search", label: "Search", detail: "From the address bar", choices: searchChoices) {
            SetupBasicsValue(text: settings.preferredSearchEngine.displayTitle, icon: OnboardingSystem.icon(for: settings.preferredSearchEngine))
          }
        }
        // The two switches share a row.
        HStack(spacing: 10) {
          adBlockerTile
          SetupBasicsTile(id: "ai", label: "AI", detail: "Dew Agent, previews, names", toggle: system.aiOn, flip: { system.setAI(!system.aiOn) }) {
            SetupBasicsValue(text: system.aiOn ? "On" : "Off", symbol: "sparkles", color: system.aiOn ? SetupColors.grape : .secondary)
          }
        }
        HStack(spacing: 10) {
          passwordsTile
          SetupBasicsTile(id: "shortcuts", label: "Shortcuts",
                          detail: settings.shortcutMappingMode == .modern ? "Single keys, no ⌘" : "Like other browsers",
                          choices: shortcutChoices) {
            SetupBasicsValue(text: settings.shortcutMappingMode.title, symbol: "keyboard", color: .primary)
          }
        }
      }
    }
  }

  @ViewBuilder private var passwordsTile: some View {
    let provider = system.extensionDefaults
    let current = provider?.currentPasswordManager ?? ExtensionDefaults.builtIn
    let choice = provider?.passwordManagerChoices.first { $0.id == current }
    SetupBasicsTile(id: "passwords", label: "Passwords", detail: passwordsDetail(current), choices: passwordChoices) {
      if current == ExtensionDefaults.builtIn {
        SetupBasicsValue(text: "Dew", logo: true)
      } else {
        SetupBasicsValue(text: current == ExtensionDefaults.off ? "None" : choice?.title ?? "Extension", symbol: "key.fill", color: .secondary)
      }
    }
  }

  /// "214 from Arc" when the import brought passwords, else what the built-in one is.
  private func passwordsDetail(_ current: String) -> String {
    switch current {
    case ExtensionDefaults.builtIn:
      // "2,145 from Chrome"; with a browser's name too long for the line ("ChatGPT Atlas"), "2,145 imported".
      if let imported = system.importedPasswords {
        let from = "\(imported.count) from \(imported.source)"
        return SetupBasicsMetrics.fits(detail: from) ? from : "\(imported.count) imported"
      }
      return "Built in, synced"
    case ExtensionDefaults.off: return "Not filled in"
    default: return "An extension"
    }
  }

  @ViewBuilder private var adBlockerTile: some View {
    let provider = system.extensionDefaults
    let current = provider?.currentAdBlocker ?? ExtensionDefaults.builtIn
    let on = current != ExtensionDefaults.off
    let extensionName = current == ExtensionDefaults.builtIn || !on ? nil : provider?.adBlockerChoices.first { $0.id == current }?.title
    SetupBasicsTile(id: "adBlocker", label: "Ad blocker", detail: on ? extensionName ?? "Blocks ads and trackers" : "Shows ads",
                    toggle: on, flip: { provider?.setDefaultAdBlocker(on ? ExtensionDefaults.off : ExtensionDefaults.builtIn) }) {
      SetupBasicsValue(text: on ? "On" : "Off", symbol: on ? "checkmark.shield.fill" : "shield.slash", color: on ? .green : .secondary)
    }
  }

  // The menus: the real choices, the current one ticked.

  private func searchChoices() -> [SetupMenuChoice] {
    SearchEngine.allCases.filter(\.usableAsInitialDefault).map { engine in
      SetupMenuChoice(title: engine.displayTitle, icon: OnboardingSystem.icon(for: engine),
                      selected: system.settings.preferredSearchEngine == engine) { system.setSearchEngine(engine) }
    }
  }

  private func passwordChoices() -> [SetupMenuChoice] {
    guard let provider = system.extensionDefaults else { return [] }
    let current = provider.currentPasswordManager
    return provider.passwordManagerChoices.map { choice in
      SetupMenuChoice(title: choice.title, selected: choice.id == current) { provider.setDefaultPasswordManager(choice.id) }
    }
  }

  private func shortcutChoices() -> [SetupMenuChoice] {
    [SetupMenuChoice(title: "Modern: single keys, no ⌘", selected: system.settings.shortcutMappingMode == .modern) {
      system.setShortcutMode(.modern)
    },
     SetupMenuChoice(title: "Traditional: ⌘ keys, as in other browsers", selected: system.settings.shortcutMappingMode == .traditional) {
       system.setShortcutMode(.traditional)
     }]
  }
}

/// A basic's value: its icon (a favicon, a symbol or the logo) and its name, the tile's biggest text.
private struct SetupBasicsValue: View {
  let text: String
  var icon: SetupPreviewSpec.Icon?
  var symbol: String?
  var color: Color = .secondary
  var logo = false

  var body: some View {
    HStack(spacing: SetupBasicsMetrics.iconGap) {
      // A solid square mark (Perplexity) inset a little, so it weighs the same as the airy ones.
      if let icon { PreviewFavicon(icon, size: icon == .asset("perplexity") ? 14 : 16).frame(width: 16, height: 16) }
      if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).frame(width: 16) }
      if logo { DewLogoImage().frame(width: 16, height: 16) }
      // One size for every value (2026-11-11): the tile makes room for the widest offered ("DuckDuckGo").
      Text(verbatim: text).font(.system(size: SetupBasicsMetrics.valueSize, weight: .semibold)).lineLimit(1)
    }
  }
}

/// One of the basics, three levels of type: the setting, its value (a menu of the choices, or a switch) and what it
/// means. The whole tile opens the menu or flips the switch.
private struct SetupBasicsTile<Value: View>: View {
  let id: String
  let label: String
  let detail: String
  var choices: (() -> [SetupMenuChoice])?
  /// A switch instead of a menu: its state, and flipping it.
  var toggle: Bool?
  var flip: (() -> Void)?
  @ViewBuilder let value: Value
  @State private var anchor = SetupMenuAnchor.Box()

  var body: some View {
    Button {
      if let flip { flip() } else if let choices { SetupMenu.show(choices(), under: anchor.view) }
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        Text(label).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        // The value fills the row and pushes the control to the edge: one gap between them (a Spacer would be a child
        // of its own, two gaps, and "DuckDuckGo" was cut off).
        HStack(spacing: SetupBasicsMetrics.controlGap) {
          value
            .frame(maxWidth: .infinity, alignment: .leading)
            .e2eFrame("setup.basics.\(id).value")
          if let toggle {
            SetupSwitch(on: toggle)
          } else {
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
          }
        }
        .frame(height: 24)
        .background { SetupMenuAnchor(box: anchor) }
        // One size for every tile's line (a shrunk one read as inconsistent): the words fit instead
        // (`fits`).
        Text(detail).font(.system(size: SetupBasicsMetrics.detailSize)).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(.horizontal, SetupBasicsMetrics.sidePadding)
      .padding(.vertical, 9)
      .frame(width: SetupBasicsMetrics.tileWidth, height: 80, alignment: .topLeading)
      .background { SetupSelectableCard(selected: false, cornerRadius: 12) }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("setup.basics.\(id)")
  }
}

/// The basics' tiles: two side by side fill the step's column (2 × 150 + 10 = 310), every value and line at one size.
/// The room inside (8 pt sides, 4 pt gaps) is what the widest value offered needs: "DuckDuckGo" at 16 pt semibold is
/// 98.8 pt, beside its 16 pt icon and the menu's 10 pt chevron (nothing shrinks).
enum SetupBasicsMetrics {
  static let tileWidth: CGFloat = 150
  static let sidePadding: CGFloat = 8
  /// Between a value's icon and its name, and between the value and the chevron or switch.
  static let iconGap: CGFloat = 4
  static let controlGap: CGFloat = 4
  static let valueSize: CGFloat = 16
  static let detailSize: CGFloat = 11.5
  /// The room a line under the value has: the tile less its sides.
  static var lineWidth: CGFloat { tileWidth - 2 * sidePadding }
  /// The room a value's name has next to its 16 pt icon and a 10 pt chevron.
  static var valueWidth: CGFloat { lineWidth - 16 - iconGap - controlGap - 10 }

  /// `text` fits the line under the value at its size (no tile's line shrinks or is cut off).
  static func fits(detail text: String) -> Bool {
    width(text, NSFont.systemFont(ofSize: detailSize)) <= lineWidth
  }

  /// `text` fits as a menu tile's value (no value shrinks).
  static func fits(value text: String) -> Bool {
    width(text, NSFont.systemFont(ofSize: valueSize, weight: .semibold)) <= valueWidth
  }

  private static func width(_ text: String, _ font: NSFont) -> CGFloat {
    (text as NSString).size(withAttributes: [.font: font]).width
  }
}

/// A choice in a basic's menu.
struct SetupMenuChoice {
  let title: String
  var icon: SetupPreviewSpec.Icon?
  let selected: Bool
  let pick: () -> Void
}

/// The view a menu hangs from.
struct SetupMenuAnchor: NSViewRepresentable {
  @MainActor final class Box { weak var view: NSView? }
  let box: Box

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    box.view = view
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) { box.view = nsView }
}

/// A basic's menu, under its pill (an AppKit menu: the system's look, keys and checkmarks).
@MainActor
enum SetupMenu {
  static func show(_ choices: [SetupMenuChoice], under view: NSView?) {
    guard let view, !choices.isEmpty else { return }
    let menu = NSMenu()
    let target = Target(choices: choices)
    for (index, choice) in choices.enumerated() {
      let item = NSMenuItem(title: choice.title, action: #selector(Target.pick(_:)), keyEquivalent: "")
      item.target = target
      item.tag = index
      item.state = choice.selected ? .on : .off
      item.image = choice.icon.flatMap(image(for:))
      menu.addItem(item)
    }
    // AppKit views aren't flipped: just under the pill is below its bottom edge.
    withExtendedLifetime(target) {
      _ = menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4), in: view)
    }
  }

  private static func image(for icon: SetupPreviewSpec.Icon) -> NSImage? {
    let image: NSImage?
    switch icon {
    case .asset(let name): image = NSImage(named: "signin-fav-\(name)")
    case .dew: image = NSApp.applicationIconImage
    case let .site(page, favicon):
      // A site's icon not fetched yet (Ecosia's, the first time the menu opens): a magnifier, so the row lines up.
      image = FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: false)
        ?? NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
    }
    guard let copy = image?.copy() as? NSImage else { return nil }
    copy.size = NSSize(width: 16, height: 16)
    return copy
  }

  @MainActor final class Target: NSObject {
    let choices: [SetupMenuChoice]
    init(choices: [SetupMenuChoice]) { self.choices = choices }
    @objc func pick(_ sender: NSMenuItem) { choices[sender.tag].pick() }
  }
}

// MARK: Default browser

private struct DefaultBrowserColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    let already = system.dewIsDefault
    SetupColumn(header: header, title: "Make it the default",
                subtitle: already ? "Dew opens your links already." : "Links from Mail and Slack open in Dew.",
                primary: SetupPrimaryButton(title: already ? "Continue" : system.askingForDefault ? "Waiting for your Mac…" : "Make Dew my default") {
                  Task { await system.model.next() }
                },
                // While macOS asks, Cancel (2026-11-12): someone who never answers isn't held on the page. Setup
                // goes on and macOS's prompt stays (Dew can't take it away); its answer still counts when it comes.
                secondary: already ? nil : SetupSecondaryButton(title: system.askingForDefault ? "Cancel" : "Not now", id: "setup.notNow") {
                  if system.askingForDefault { system.cancelDefaultAsk() } else { system.model.advance() }
                }) {
      VStack(alignment: .leading, spacing: 0) {
        // The switch, on the same neutral glass as the other steps' lists: today's browser to Dew, down to the callout.
        HStack(spacing: 22) {
          if !already, let name = system.defaultBrowserName {
            VStack(spacing: 8) {
              SetupAppIcon(image: SetupIconCache.image(at: system.defaultBrowserURL), size: 80)
              Text(verbatim: name).font(.system(size: 13.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .e2eFrame("setup.currentDefault")
            Image(systemName: "arrow.right").font(.system(size: 19, weight: .semibold)).foregroundStyle(.secondary).padding(.bottom, 25)
          }
          VStack(spacing: 8) {
            SetupAppIcon(image: SetupAppIcon.dew, size: 80)
              .overlay(alignment: .bottomTrailing) {
                if already {
                  Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(.white, Color.green).offset(x: 4, y: 4)
                }
              }
            Text(verbatim: "Dew").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { SetupSelectableCard(selected: false, cornerRadius: 12) }
        .padding(.bottom, 14)
        // 15 pt above the button, as on the import's step.
        if system.defaultDeclined && !already {
          SetupPromptCallout(icon: "exclamationmark", title: "Dew isn’t your default yet",
                             detail: "Try again, or pick it later in System Settings › Desktop & Dock")
            .padding(.bottom, 5)
        } else if !already {
          SetupPromptCallout(icon: "cursorarrow", title: "Your Mac will ask you to confirm", detail: "Then click **Use “Dew”**")
            .padding(.bottom, 5)
        }
      }
    }
  }
}

// MARK: Welcome

private struct WelcomeColumn: View {
  let system: OnboardingSystem

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      // The finale bookends the sign-in: its logo where the steps were, its hero type.
      SignInLogo().padding(.top, 37)
      Spacer()
      Text(verbatim: "you’re in,\n\(system.firstName)")
        .font(DewFont.display(50, weight: .bold))
        .lineSpacing(-50 * 0.18)
        .foregroundStyle(.primary)
        .lineLimit(2)
        .minimumScaleFactor(0.6)
        // The sign-in's three strokes, after the hero line.
        .overlay(alignment: .topTrailing) { SignInSpark(size: 50) }
        .padding(.top, 40)
        .e2eFrame("setup.welcomeTitle")
      Text("Welcome home.").font(.system(size: 13.5)).foregroundStyle(.secondary).padding(.top, 14)
      Spacer()
      if system.offersKeepInDock {
        Button { system.keepInDock.toggle() } label: {
          HStack(spacing: 9) {
            SetupCheckbox(on: system.keepInDock, size: 18)
            Text("Keep Dew in the Dock").font(.system(size: 13)).foregroundStyle(.primary)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .accessibilityValue(Text(system.keepInDock ? "On" : "Off"))
        .padding(.bottom, 20)
        .e2eFrame("setup.keepInDock")
      }
      SetupPrimaryButton(title: "Let’s go", icon: "arrow.right") { Task { await system.model.next() } }
      Color.clear.frame(height: SetupMetrics.secondaryRoom)
    }
    .frame(width: SetupMetrics.columnWidth)
    .padding(.horizontal, 34)
    .padding(.top, 30)
    .padding(.bottom, 24)
  }
}
