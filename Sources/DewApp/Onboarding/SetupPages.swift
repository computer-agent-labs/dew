import AppKit
import DewCore
import SwiftUI

/// The setup in the card (the mocks, 2026-10-30): the step's column on the left, the app on the right (the member
/// card on the last step). The app stays put from step to step and changes with what each one sets; the column fades
/// from one step to the next.
struct SetupView: View {
  let system: OnboardingSystem
  /// The window's corners (`WindowCorners`): the card is the window.
  let cornerRadius: CGFloat

  private var model: OnboardingModel { system.model }

  /// The column shown: the page, and on the import page its stage.
  private var columnKey: String {
    if model.page == .importData {
      switch model.importStage {
      case .pick: return "import.pick"
      case .profiles: return "import.profiles"
      case .what, .importing, .done: return "import.what"
      }
    }
    if model.page == .look, system.editingCustomTheme { return "look.custom" }
    return model.page.rawValue
  }

  var body: some View {
    SetupCard(cornerRadius: cornerRadius) {
      ZStack(alignment: .topLeading) {
        column
          .id(columnKey)
          .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: model.isBack ? -12 : 12)).animation(Motion.scaled(.easeOut(duration: 0.25).delay(0.08))),
                                  removal: .opacity.animation(Motion.scaled(.easeIn(duration: 0.12)))))
      }
      .frame(width: SetupMetrics.columnWidth + 68)
    } right: {
      ZStack {
        if model.page == .welcome {
          MemberCard(name: system.memberName, memberSince: system.memberSince, look: system.memberLook,
                     fixedTilt: system.memberCardTiltForSnapshots, followsPointer: system.memberCardFollowsPointer,
                     logo: AnyView(DewLogoImage()))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity.combined(with: .scale(scale: 0.96)))
        } else {
          SetupAppPreview(spec: system.previewSpec)
            .transition(.opacity)
            .e2eFrame("setup.preview")
        }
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
      switch model.importStage {
      case .pick: ImportPickColumn(system: system, header: header)
      case .profiles: ImportProfilesColumn(system: system, header: header)
      case .what, .importing, .done: ImportWhatColumn(system: system, header: header)
      }
    case .apps: PickAppsColumn(system: system, header: header)
    case .look:
      if system.editingCustomTheme { PersonalLookColumn(system: system, header: header) } else { LookColumn(system: system, header: header) }
    case .appIcon: AppIconColumn(system: system, header: header)
    case .basics: SearchColumn(system: system, header: header)
    case .ai: AIColumn(system: system, header: header)
    // A build without Dew Agent has no such page (`OnboardingModel.leftOut`).
    case .agents: EmptyView()
    case .browsing: BrowsingColumn(system: system, header: header)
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
    SetupColumn(header: header, title: "Bring it all over", subtitle: "",
                primary: SetupPrimaryButton(title: picked.map { "Continue with \($0.displayName)" } ?? "Continue") {
                  if picked == nil { system.startFresh() } else { Task { await system.showWhatComesOver() } }
                },
                secondary: SetupSecondaryButton(title: "Start fresh", id: "setup.startFresh") { system.startFresh() }) {
      if sources.isEmpty {
        Text("Nothing to bring from other browsers.")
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

// MARK: Import: pick profiles

/// A browser with two or more profiles: its own stage between picking the browser and What comes over, inside the
/// unchanged `SetupColumn`. Up to 5 rows show; more scroll 5 rows at a time, row-snapped, with a thin always-visible bar.
private struct ImportProfilesColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader
  @State private var scrollProgress: CGFloat = 0

  private static let rowHeight: CGFloat = 44
  private static let maxUnscrolledRows = 5
  private static let scrollHeight: CGFloat = rowHeight * CGFloat(maxUnscrolledRows)

  var body: some View {
    let profiles = system.importProfiles
    SetupColumn(header: header, title: "Pick your profiles", subtitle: "", primary: primary) {
      let rows = VStack(spacing: 0) {
        ForEach(Array(profiles.enumerated()), id: \.element.id) { index, profile in
          profileRow(profile, last: index == profiles.count - 1)
        }
      }

      Group {
        if profiles.count > Self.maxUnscrolledRows {
          ScrollView(.vertical) {
            rows.scrollTargetLayout()
          }
          .id(profiles.map(\.id))
          .scrollTargetBehavior(.viewAligned(limitBehavior: .never))
          .scrollIndicators(.never)
          .scrollBounceBehavior(.basedOnSize)
          .onScrollGeometryChange(for: CGFloat.self) { geometry in
            let maxOffset = max(0, geometry.contentSize.height - geometry.visibleRect.height)
            guard maxOffset > 0 else { return 0 }
            return min(1, max(0, geometry.visibleRect.minY / maxOffset))
          } action: { _, progress in
            scrollProgress = progress
          }
          .onChange(of: profiles.map(\.id)) { _, _ in scrollProgress = 0 }
          .frame(height: Self.scrollHeight)
          .overlay(alignment: .topTrailing) {
            let trackHeight = Self.scrollHeight - 8
            let contentHeight = Self.rowHeight * CGFloat(profiles.count)
            let thumbHeight = trackHeight * (Self.scrollHeight / max(Self.scrollHeight, contentHeight))
            let thumbOffset = (trackHeight - thumbHeight) * scrollProgress
            Capsule()
              .fill(Color.primary.opacity(0.22))
              .frame(width: 3, height: thumbHeight)
              .e2eFrame("setup.importProfiles.scrollbar")
              .padding(.trailing, 4)
              .padding(.top, 4 + thumbOffset)
              .allowsHitTesting(false)
          }
        } else {
          rows
        }
      }
      .padding(.vertical, 3)
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .background { SetupListWell() }
      .e2eFrame("setup.importProfiles")
    }
  }

  private var primary: SetupPrimaryButton {
    if system.importFlow?.includedProfiles.isEmpty ?? true {
      return SetupPrimaryButton(title: "Continue without it") { system.startFresh() }
    }
    return SetupPrimaryButton(title: "Continue") { system.continueFromProfiles() }
  }

  private func profileRow(_ profile: ImportProfile, last: Bool) -> some View {
    let on = system.isProfileOn(profile)
    return Button { system.toggleProfile(profile) } label: {
      HStack(spacing: 9) {
        Image(systemName: "person.crop.circle")
          .font(.system(size: 16, weight: .medium))
          .foregroundStyle(.secondary)
          .frame(width: 18)
        Text(verbatim: profile.name)
          .font(.system(size: 13, weight: .semibold))
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 4)
        SetupCheckbox(on: on)
          .frame(width: 14, height: 14)
          .padding(.leading, 2)
      }
      .foregroundStyle(.primary)
      .opacity(on ? 1 : 0.55)
      .padding(.horizontal, 10)
      .frame(height: Self.rowHeight)
      .contentShape(Rectangle())
      .overlay(alignment: .bottom) {
        if !last { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5).padding(.leading, 37) }
      }
    }
    .buttonStyle(.dewPlain)
    .accessibilityValue(Text(on ? "On" : "Off"))
    .e2eFrame("setup.importProfile.\(profile.name)")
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
                subtitle: "",
                primary: primary) {
      VStack(alignment: .leading, spacing: 14) {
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
      let title = progress?.phase == .saving ? "Putting it in place" : progress?.phase == .waitingForKeychain ? "Waiting for your password"
        : progress == nil ? "Checking with your Mac" : "Bringing it over"
      return SetupPrimaryButton(title: title, progress: progress?.fraction ?? 0) {}
    case .pick, .profiles, .what:
      if flow?.nothingSelected ?? true {
        return SetupPrimaryButton(title: "Continue without it") { system.startFresh() }
      }
      return SetupPrimaryButton(title: "Bring it over") { system.bringItOver() }
    }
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
      if let problem = flow.problem, flow.access != .waitingForBrowserData, flow.access != .waitingForFullDiskAccess {
        SetupPromptCallout(icon: "exclamationmark", title: done ? "Not everything came over" : "Nothing came over", detail: problem.message,
                           actions: problemActions(problem, flow: flow))
          .e2eFrame("setup.importProblem")
      } else if flow.access == .waitingForBrowserData {
        SetupPromptCallout(icon: "lock.fill", title: "Dew needs access to \(browser.displayName)’s data",
                           actions: waitActions(flow, settings: .browserData))
          .e2eFrame("setup.importWaiting")
      } else if flow.access == .waitingForFullDiskAccess {
        SetupPromptCallout(icon: "lock.shield.fill", title: "Waiting for Full Disk Access",
                           detail: "Drag Dew into the list that opened, then turn it on.",
                           actions: waitActions(flow, settings: .fullDiskAccess))
          .e2eFrame("setup.importWaiting")
      } else if done {
        SetupPromptCallout(icon: "checkmark", title: "\(browser.displayName) stays as it was", done: true)
      } else if let prompt = flow.activePrompt ?? flow.upcomingPrompts.first {
        switch prompt {
        case .keychain:
          SetupPromptCallout(icon: "key.fill", title: "Your Mac will ask for your password",
                             detail: "The one you unlock it with. Then click **Allow**.")
            .e2eFrame("setup.importHeadsUp")
        case .browserData:
          SetupPromptCallout(icon: "lock.fill", title: "Let Dew read \(browser.displayName)’s data",
                             detail: "Click **Authorize** in the window that opens.")
            .e2eFrame("setup.importHeadsUp")
        case .fullDiskAccess:
          SetupPromptCallout(icon: "lock.shield.fill", title: "Let Dew read \(browser.displayName)",
                             detail: "Click **Authorize** in the window that opens.")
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
    // One row that never wraps: the step to take, the one beside it, and the way out. Once a retry still found it off
    // (macOS may only tell a reopened Dew), Quit & Reopen takes Try again's place.
    [SetupCalloutAction(title: "Open Settings", id: "settings", kind: .filled) { system.openSettings(for: settings) },
     flow.mayNeedRelaunch
       ? SetupCalloutAction(title: "Quit & Reopen", id: "relaunch", kind: .tinted) { system.relaunchToContinue() }
       : SetupCalloutAction(title: "Try again", id: "retry", kind: .tinted) { system.retryImport() },
     SetupCalloutAction(title: "Skip", id: "continue", kind: .quiet) { system.continueWithoutRest() }]
  }
}

// MARK: Pick your apps

private struct PickAppsColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    // The picks not yet in the sidebar: back on this page (or after a relaunch), the ones already added aren't counted.
    let adding = system.newPickCount
    SetupColumn(header: header, title: "Pick your pinned pages", subtitle: "",
                primary: SetupPrimaryButton(title: adding == 0 ? "Continue" : "Pin \(adding) page\(adding == 1 ? "" : "s")") {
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
    let places = system.appletPlaces
    if picked == 0 { return places == 0 ? "No pinned page slots left" : "Pick up to \(places)" }
    return "\(picked) of \(places) picked"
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

/// Three looks (2026-11-18): Magic and System as tiles, Personal under them as a wide one that opens the theme
/// picker (`PersonalLookColumn`). Light and Dark are the picker's ☀️ and 🌙; Settings keeps all five.
private struct LookColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    SetupColumn(header: header, title: "Pick your look", subtitle: "",
                primary: SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }) {
      VStack(spacing: 10) {
        HStack(spacing: 10) {
          tile(.magic, "Tinted by each site")
          tile(.system, "Follows your Mac")
        }
        personalTile
      }
    }
  }

  /// The little app in a look: the preview's, without what the page marks on it.
  private var thumbnailSpec: SetupPreviewSpec {
    var spec = system.previewSpec
    spec.frameTint = nil
    spec.customTheme = nil
    spec.accent = nil
    spec.accentDark = nil
    return spec
  }

  private func tile(_ look: ColorSchemeSetting, _ detail: String) -> some View {
    let on = system.colorScheme == look
    return Button { system.colorScheme = look } label: {
      VStack(alignment: .leading, spacing: 2) {
        SetupLookThumbnail(look: look, spec: thumbnailSpec, magicTint: system.magicTint)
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

  /// Personal (the Custom theme): the app in its colours, and a chevron, as it opens the picker.
  private var personalTile: some View {
    let on = system.colorScheme == .custom
    return Button { system.editCustomTheme() } label: {
      HStack(spacing: 14) {
        SetupLookThumbnail(look: .custom, spec: thumbnailSpec, magicTint: system.magicTint)
        VStack(alignment: .leading, spacing: 2) {
          HStack(spacing: 6) {
            Text(ColorSchemeSetting.custom.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.primary)
            if on { SetupRadio(on: true, size: 16) }
          }
          Text("Your own colors")
            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
      }
      .padding(10)
      .frame(width: 310, height: 89)
      .background { SetupSelectableCard(selected: on, cornerRadius: 12) }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityAddTraits(on ? .isSelected : [])
    .e2eFrame("setup.look.custom")
  }
}

/// Personal picked: the theme picker in the column on its own glass, as the window shows it over its corner, the app on
/// the right in the colours as they change. Back, or See the other looks, goes back to the tiles.
private struct PersonalLookColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader
  /// The picker's own size, to fit it in the column (it's taller than the room there).
  @State private var natural: CGSize = .zero

  /// The panel's margins round the picker, at full size (only the picker is scaled, not its glass).
  private static let inset = EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header.padding(.top, 26)
      GeometryReader { proxy in
        let room = CGSize(width: proxy.size.width - Self.inset.leading - Self.inset.trailing,
                          height: proxy.size.height - Self.inset.top - Self.inset.bottom)
        let scale = natural.height > 0 ? min(1, room.height / natural.height, room.width / natural.width) : 1
        ThemePickerView(theme: Binding(get: { system.customTheme }, set: { system.customTheme = $0 }), padded: false)
          .fixedSize()
          .onGeometryChange(for: CGSize.self) { $0.size } action: { natural = $0 }
          .scaleEffect(scale, anchor: .topLeading)
          .frame(width: natural.width * scale, height: natural.height * scale, alignment: .topLeading)
          .padding(Self.inset)
          .background { PanelGlass(cornerRadius: ThemePickerPanel.cornerRadius) }
          .clipShape(RoundedRectangle(cornerRadius: ThemePickerPanel.cornerRadius, style: .continuous))
          .glassPanelShadow()
          .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
          .e2eFrame("setup.look.picker")
      }
      .padding(.top, 16)
      .padding(.bottom, 14)
      SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }
      SetupSecondaryButton(title: "See the other looks", id: "setup.look.others") { system.closeCustomTheme() }.padding(.top, 4)
    }
    .frame(width: SetupMetrics.columnWidth)
    .padding(.horizontal, 34)
    .padding(.top, 30)
    .padding(.bottom, 24)
  }
}

// MARK: App icon

/// Pick your icon (2026-11-18): Settings › General › Look's App icon choices, three across. Each shows the icon
/// in the look picked for Dew, its Dark one in Dark;
/// picked, it's on the Dock at once, and in the preview's Dock.
private struct AppIconColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    SetupColumn(header: header, title: "Pick your icon", subtitle: "",
                primary: SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }) {
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 11), count: 3), alignment: .leading, spacing: 11) {
        ForEach(AppIconController.Choice.allCases, id: \.self) { tile($0) }
      }
    }
  }

  private func tile(_ choice: AppIconController.Choice) -> some View {
    let on = system.appIcon == choice
    return Button { system.appIcon = choice } label: {
      VStack(spacing: 4) {
        if let image = choice.image(dark: colorScheme == .dark) {
          // The Dock's picture: the icon's 1024 grid, its art 824 of it, so the art is about 48 pt.
          Image(nsImage: image).resizable().interpolation(.high).frame(width: 58, height: 58)
        }
        Text(verbatim: choice.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary).lineLimit(1)
      }
      .frame(width: 96, height: 92)
      .background { SetupSelectableCard(selected: on, cornerRadius: 12) }
      // Clear of the icon: 14 pt, 5 pt in.
      .overlay(alignment: .topTrailing) { if on { SetupRadio(on: true, size: 14).padding(5) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityLabel("\(choice.title) app icon")
    .accessibilityAddTraits(on ? .isSelected : [])
    .e2eFrame("setup.appIcon.\(choice.rawValue)")
  }
}

// MARK: Default browser

private struct DefaultBrowserColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    let already = system.dewIsDefault
    SetupColumn(header: header, title: already ? "Dew is your default" : "Make it the default",
                subtitle: "",
                primary: SetupPrimaryButton(title: already ? "Continue" : system.askingForDefault ? "Waiting for your Mac" : "Make Dew my default") {
                  Task { await system.model.next() }
                },
                // Not now goes on even while macOS asks (2026-11-12): someone who never answers isn't held on the
                // page. macOS's prompt stays (Dew can't take it away), and its answer still counts when it comes.
                secondary: already ? nil : SetupSecondaryButton(title: "Not now", id: "setup.notNow") {
                  if system.askingForDefault { system.notNowWhileAsking() } else { system.model.advance() }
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
                             detail: "Try again, or pick it later in System Settings › Desktop & Dock.")
            .padding(.bottom, 5)
        } else if !already {
          SetupPromptCallout(icon: "cursorarrow", title: "Your Mac will ask you to confirm", detail: "Then click **Use “Dew”**.")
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
      if system.offersSetup {
        Button { system.setUpWithDew.toggle() } label: {
          HStack(alignment: .top, spacing: 9) {
            SetupCheckbox(on: system.setUpWithDew, size: 18)
            VStack(alignment: .leading, spacing: 2) {
              // The command's own name, "Set up with Dew", and one line.
              Text("Set Up with Dew").font(.system(size: 13)).foregroundStyle(.primary)
              Text("Sets up Dew from your import")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .accessibilityValue(Text(system.setUpWithDew ? "On" : "Off"))
        .padding(.bottom, 20)
        .e2eFrame("setup.setUpWithDew")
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
