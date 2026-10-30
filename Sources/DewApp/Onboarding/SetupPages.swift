import AppKit
import DewCore
import SwiftUI

/// The setup in the card: the step's column on the left, the app on the right. The
/// app stays put from step to step and changes with what each one sets; the column fades from one step to the next.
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
    SetupStepHeader(step: model.step, count: model.stepCount, canGoBack: model.canGoBack, showsBack: model.showsBack) { model.back() }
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
    let picked = system.selectedSource
    SetupColumn(header: header, title: "Bring it all over", subtitle: "Tabs, passwords and history, as you had them.",
                primary: SetupPrimaryButton(title: picked.map { "Continue with \($0.name)" } ?? "Continue") {
                  if picked == nil { system.startFresh() } else { Task { await system.showWhatComesOver() } }
                },
                secondary: SetupSecondaryButton(title: "Start fresh", id: "setup.startFresh") { system.startFresh() }) {
      if system.loadingSources && sources.isEmpty {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 60)
      } else if sources.isEmpty {
        Text("No other browser on this Mac has anything to bring. Start fresh, and pick your apps next.")
          .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if system.showsAllSources || sources.count <= Self.shownBeforeMore + 1 {
        ScrollView(.vertical) {
          VStack(spacing: 10) { ForEach(sources) { row($0) } }.padding(1)
        }
        .scrollIndicators(.automatic)
        .frame(maxHeight: 4 * 52 + 3 * 10 + 2)
      } else {
        VStack(spacing: 10) {
          ForEach(sources.prefix(Self.shownBeforeMore)) { row($0) }
          moreRow(Array(sources.dropFirst(Self.shownBeforeMore)))
        }
      }
    }
  }

  private func row(_ source: SetupImportSource) -> some View {
    let selected = system.selectedSourceID == source.id
    return Button { system.chooseSource(source.id) } label: {
      SetupChoiceRow(selected: selected, title: source.name, detail: source.summary ?? (source.isSystemDefault ? "Your default browser" : nil)) {
        SetupAppIcon(image: SetupIconCache.image(at: source.appURL), size: 32)
      } trailing: {
        SetupRadio(on: selected)
      }
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("setup.source.\(source.id)")
  }

  private func moreRow(_ rest: [SetupImportSource]) -> some View {
    let names = rest.prefix(4).map(\.name).joined(separator: ", ") + (rest.count > 4 ? " +\(rest.count - 4)" : "")
    return Button { withAppAnimation(.easeInOut(duration: 0.25)) { system.showsAllSources = true } } label: {
      SetupChoiceRow(title: "More browsers", detail: names) {
        // The first four, in the caption's order.
        SetupIconGrid(images: rest.prefix(4).map { SetupIconCache.image(at: $0.appURL) })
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

  private var stage: OnboardingImportStage { system.model.importStage }
  private var done: Bool { stage == .done }
  private var sourceName: String { system.selectedSource?.name ?? "your browser" }

  var body: some View {
    SetupColumn(header: header, title: done ? "All moved in" : "What comes over",
                subtitle: done ? "Right where \(sourceName) had it." : "Untick anything you’d rather leave in \(sourceName).",
                primary: primary) {
      VStack(alignment: .leading, spacing: 14) {
        list
        callout
      }
    }
  }

  private var primary: SetupPrimaryButton {
    switch stage {
    case .done:
      return SetupPrimaryButton(title: "Continue") { system.model.advance() }
    case .importing:
      return SetupPrimaryButton(title: "Bringing it over…", progress: system.progress?.fraction ?? 0) {}
    case .pick, .what:
      if system.selectedKinds.isEmpty && !system.loadingItems {
        return SetupPrimaryButton(title: "Continue without it") { system.startFresh() }
      }
      return SetupPrimaryButton(title: "Bring it over") { system.bringItOver() }
    }
  }

  @ViewBuilder private var list: some View {
    VStack(spacing: 0) {
      if system.loadingItems {
        ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 100)
      } else {
        let items = system.items
        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
          row(item, last: index == items.count - 1)
        }
      }
    }
    .padding(.vertical, 2)
    .background { SetupListWell() }
    .e2eFrame("setup.importItems")
  }

  private func row(_ item: SetupImportItem, last: Bool) -> some View {
    let on = system.selectedKinds.contains(item.kind)
    let landed = system.result?.landed.contains(item.kind) == true
    let failed = done && system.result?.failed[item.kind] != nil
    // Done: what landed is lit, the rest (skipped, left out) dimmed.
    let lit = done ? landed : on
    return Button { system.toggle(item.kind) } label: {
      HStack(spacing: 9) {
        // A disc where the row has its badge in the picture (green once it landed); a plain symbol otherwise.
        if done ? landed : item.target != nil {
          SetupRowBadge(symbol: item.symbol, done: done)
        } else {
          Image(systemName: item.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).frame(width: 18)
        }
        if done {
          Text(verbatim: item.landsAs ?? item.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
        } else {
          HStack(spacing: 5) {
            Text(verbatim: item.title).font(.system(size: 13, weight: .semibold))
            if let landsAs = item.landsAs {
              Image(systemName: "arrow.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
              Text(verbatim: landsAs).font(.system(size: 13)).foregroundStyle(.secondary)
            }
          }
          .lineLimit(1)
        }
        Spacer(minLength: 4)
        trailing(item, on: on, landed: landed, failed: failed)
      }
      .foregroundStyle(.primary)
      .opacity(lit ? 1 : 0.45)
      .padding(.horizontal, 10)
      .frame(height: 25)
      .contentShape(Rectangle())
      .overlay(alignment: .bottom) {
        if !last { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5).padding(.leading, 37) }
      }
    }
    .buttonStyle(.plain)
    .disabled(stage != .what)
    .e2eFrame("setup.importItem.\(item.id)")
  }

  @ViewBuilder private func trailing(_ item: SetupImportItem, on: Bool, landed: Bool, failed: Bool) -> some View {
    if done {
      if failed {
        Text("Didn’t come over").font(.system(size: 12)).foregroundStyle(.secondary)
      } else if !landed {
        Text("Skipped").font(.system(size: 12)).foregroundStyle(.secondary)
      } else if let count = item.count {
        Text(verbatim: count).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
      }
    } else {
      if let count = item.count { Text(verbatim: count).font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary) }
      Group {
        if stage == .importing, on, system.progress?.done.contains(item.kind) == true {
          Image(systemName: "checkmark.circle.fill").font(.system(size: 15)).foregroundStyle(Color.green)
        } else if stage == .importing, on, system.progress?.current == item.kind {
          ProgressView().controlSize(.mini)
        } else {
          SetupCheckbox(on: on)
        }
      }
      .frame(width: 16, height: 16)
      .padding(.leading, 2)
    }
  }

  @ViewBuilder private var callout: some View {
    if let problem = system.importProblem {
      if done {
        SetupPromptCallout(icon: "exclamationmark", title: "Not everything came over", detail: problem,
                           action: (title: "Try again", run: { system.retryFailed() }))
      } else {
        SetupPromptCallout(icon: "exclamationmark", title: "Nothing came over", detail: problem)
      }
    } else if done {
      SetupPromptCallout(icon: "checkmark", title: "\(sourceName) stays as it was", detail: "Nothing there was moved or deleted.", done: true)
    } else if let permission = system.upcomingPermission {
      switch permission {
      case .keychain:
        SetupPromptCallout(icon: "key.fill", title: "Your Mac will ask for your password", detail: "The one you unlock it with. Then click Allow.")
      case .browserData:
        SetupPromptCallout(icon: "lock.fill", title: "Your Mac will ask to share \(sourceName)’s data", detail: "Click **Allow** when it asks.")
      case .fullDiskAccess:
        SetupPromptCallout(icon: "lock.shield.fill", title: "Allow Dew in Full Disk Access",
                           detail: "macOS keeps \(sourceName)’s data private until you do.",
                           action: (title: "Open", run: { system.importer?.openSettings(for: .fullDiskAccess) }))
      }
    }
  }
}

// MARK: Pick your apps

private struct PickAppsColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    let picked = system.pickedApps.count
    SetupColumn(header: header, title: "Pick your apps", subtitle: "One click away, at the top of your sidebar.",
                primary: SetupPrimaryButton(title: picked == 0 ? "Continue" : "Pin \(picked) app\(picked == 1 ? "" : "s")") {
                  Task { await system.model.next() }
                },
                secondary: SetupSecondaryButton(title: "Not now", id: "setup.skipApps") { system.skipApps() }) {
      VStack(spacing: 16) {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(70), spacing: 10), count: 4), spacing: 10) {
          ForEach(OnboardingSystem.appChoices) { choice in tile(choice) }
        }
        Text(verbatim: countText).font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity)
          .e2eFrame("setup.appsCount")
      }
    }
  }

  private var countText: String {
    let picked = system.pickedApps.count
    let left = system.appletPlaces - picked
    if picked == 0 { return system.appletPlaces == 0 ? "Your applets are full" : "Pick up to \(system.appletPlaces)" }
    return left > 0 ? "\(picked) picked · \(left) spot\(left == 1 ? "" : "s") left" : "\(picked) picked · that’s all of them"
  }

  private func tile(_ choice: OnboardingSystem.AppChoice) -> some View {
    let on = system.pickedApps.contains(choice.id)
    return Button { system.togglePick(choice.id) } label: {
      VStack(spacing: 5) {
        // Every logo on the same white tile, like an app icon, so they read as one set.
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(.white)
          .overlay { PreviewFavicon(name: choice.icon, size: 17).environment(\.colorScheme, .light) }
          .frame(width: 26, height: 26)
          .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
        Text(verbatim: choice.name).font(.system(size: 11.5, weight: on ? .semibold : .regular)).foregroundStyle(.primary.opacity(on ? 1 : 0.85))
          .lineLimit(1)
      }
      .frame(width: 70, height: 62)
      .background { SetupSelectableCard(selected: on, cornerRadius: 12) }
      // Clear of the icon: 14 pt, 5 pt in.
      .overlay(alignment: .topTrailing) { if on { SetupRadio(on: true, size: 14).padding(5) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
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
          tile(.magic, "Colors from each site")
          tile(.light, "Bright and clean")
        }
        HStack(spacing: 10) {
          tile(.dark, "Easy on the eyes")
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
      .frame(width: 150, height: 120)
      .background { SetupSelectableCard(selected: on, cornerRadius: 12) }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("setup.look.\(look.rawValue)")
  }
}

// MARK: The basics

private struct BasicsColumn: View {
  let system: OnboardingSystem
  let header: SetupStepHeader

  var body: some View {
    let settings = system.settings
    SetupColumn(header: header, title: "The basics", subtitle: "Good to go as is. Change any of these later.",
                primary: SetupPrimaryButton(title: "Continue") { Task { await system.model.next() } }) {
      VStack(spacing: 10) {
        HStack(spacing: 10) {
          SetupBasicsTile(id: "search", label: "Search", detail: "From the address bar", choices: searchChoices) {
            SetupBasicsValue(text: settings.preferredSearchEngine.displayTitle, icon: OnboardingSystem.icon(for: settings.preferredSearchEngine))
          }
        }
        HStack(spacing: 10) {
          passwordsTile
          adBlockerTile
        }
        HStack(spacing: 10) {
          SetupBasicsTile(id: "ai", label: "AI", detail: "Tab names, previews", toggle: system.aiOn, flip: { system.setAI(!system.aiOn) }) {
            SetupBasicsValue(text: system.aiOn ? "On" : "Off", symbol: "sparkles", color: system.aiOn ? SetupColors.grape : .secondary)
          }
          SetupBasicsTile(id: "shortcuts", label: "Shortcuts",
                          detail: settings.shortcutMappingMode == .modern ? "One key per action" : "The ones you know",
                          choices: shortcutChoices) {
            SetupBasicsValue(text: settings.shortcutMappingMode.title, symbol: "keyboard", color: .secondary)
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

  /// "214 from Arc, synced" when the import brought passwords, else what the built-in one is.
  private func passwordsDetail(_ current: String) -> String {
    switch current {
    case ExtensionDefaults.builtIn:
      if let imported = system.importedPasswords { return "\(imported.count) from \(imported.source), synced" }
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
    [SetupMenuChoice(title: "Modern: one key per action", selected: system.settings.shortcutMappingMode == .modern) {
      system.setShortcutMode(.modern)
    },
     SetupMenuChoice(title: "Traditional: the ones you know", selected: system.settings.shortcutMappingMode == .traditional) {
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
    HStack(spacing: 6) {
      if let icon { PreviewFavicon(icon, size: 16) }
      if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(color).frame(width: 16) }
      if logo { DewImage.logoIcon.resizable().scaledToFit().frame(width: 16, height: 16) }
      Text(verbatim: text).font(.system(size: 16.5, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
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
        HStack(spacing: 6) {
          value
          Spacer(minLength: 0)
          if let toggle {
            SetupSwitch(on: toggle)
          } else {
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
          }
        }
        .frame(height: 24)
        .background { SetupMenuAnchor(box: anchor) }
        Text(detail).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 9)
      .frame(width: 150, height: 80, alignment: .topLeading)
      .background { SetupSelectableCard(selected: false, cornerRadius: 12) }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("setup.basics.\(id)")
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
      image = FaviconLoader.shared.rowImage(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: false)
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
                secondary: already ? nil : SetupSecondaryButton(title: "Not now", id: "setup.notNow") { system.model.advance() }) {
      VStack(alignment: .leading, spacing: 0) {
        // The switch, on the same neutral glass as the other steps' lists: today's browser to Dew.
        HStack(spacing: 22) {
          if !already, let name = system.defaultBrowserName {
            VStack(spacing: 8) {
              SetupAppIcon(image: SetupIconCache.image(at: system.defaultBrowserURL), size: 72)
              Text(verbatim: name).font(.system(size: 12.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            .e2eFrame("setup.currentDefault")
            Image(systemName: "arrow.right").font(.system(size: 20, weight: .semibold)).foregroundStyle(.tertiary).padding(.bottom, 22)
          }
          VStack(spacing: 8) {
            SetupAppIcon(image: SetupAppIcon.dew, size: 72)
              .overlay(alignment: .bottomTrailing) {
                if already {
                  Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(.white, Color.green).offset(x: 4, y: 4)
                }
              }
            Text(verbatim: "Dew").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.primary)
          }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 150)
        .background { SetupSelectableCard(selected: false, cornerRadius: 12) }
        Spacer(minLength: 0)
        // 15 pt above the button, as on the import's step.
        if system.defaultDeclined && !already {
          SetupPromptCallout(icon: "exclamationmark", title: "Dew isn’t your default yet",
                             detail: "Try again, or pick it later in System Settings › Desktop & Dock.")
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
      SignInLogo(size: 22).padding(.top, 34)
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
      if !system.isInDock {
        Button { system.keepInDock.toggle() } label: {
          HStack(spacing: 9) {
            SetupCheckbox(on: system.keepInDock, size: 18)
            Text("Keep Dew in the Dock").font(.system(size: 13)).foregroundStyle(.primary)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
