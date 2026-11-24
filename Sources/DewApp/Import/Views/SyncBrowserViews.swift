import AppKit
import DewCore
import SwiftUI

/// `.syncBrowserView`: the import flow in a 548 pt panel, 20 pt padding.
struct SyncBrowserModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  let flow: ImportFlow

  /// The 18 pt of the app's other sheets (Settings, the dialogs), not the old 8 pt card radius.
  static let cornerRadius: CGFloat = 18

  var body: some View {
    VStack {
      MigrateBrowserView(importer: importer, flow: flow)
    }
    .padding(20)
    .background {  // the Lazy Search glass from macOS 26, like the dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: Self.cornerRadius, rimInset: 1) } else { theme.background }
    }
    .panelOverlay(showShadow: false, showOverlay: true, cornerRadius: Self.cornerRadius)
    .e2eFrame("import.sheet")
    // In a short window the card stops this far above the window's bottom (the browser grid gives way, `chooser`).
    .padding(.bottom, 24)
    .onDisappear { importer.importViewDidClose(flow) }
  }
}

/// Old `MigrateBrowserView`: browser grid → "Import from {Browser}" (+ options popover) → extension offer. Also the
/// onboarding "Magic import" page (`onSkip` shows "Maybe later"). Says what macOS will ask before it asks, shows the
/// progress, and when something was declined or stopped, says so with a way to retry or go on without it.
struct MigrateBrowserView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  @Bindable var flow: ImportFlow
  /// Onboarding: "Maybe later" / "Later" skip the step. Nil in the modal ("Later" closes it).
  var onSkip: (() -> Void)?

  @State private var hoveredOptions = false

  private let secondaryButtonColor: Color = .secondary.opacity(0.4)

  var body: some View {
    VStack(spacing: 20) {
      switch flow.stage {
      case .chooseBrowser:
        chooser
      case .confirm, .importing, .finished:
        confirm
      case .extensions:
        ImportExtensionsListView(importer: importer, flow: flow)
      }
    }
    .frame(maxWidth: flow.stage == .chooseBrowser || flow.stage == .extensions ? nil : 385)
    .animationWrapper(.easeInOut(duration: 0.2), value: flow.stage)
  }

  // MARK: Browser grid

  private var chooser: some View {
    VStack(spacing: 20) {
      HStack {
        Color.clear.frame(maxWidth: .infinity)
        Text("Choose a browser to import from:")
          .fixedSize(horizontal: true, vertical: false)
          .frame(maxWidth: .infinity, alignment: .center)
        if let onSkip {
          Button("Maybe later", action: onSkip)
            .buttonStyle(.simple(Color.secondary.opacity(0.7)))
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
          Color.clear.frame(maxWidth: .infinity)
        }
      }
      .font(.system(size: 16).weight(.medium))
      .foregroundColor(.secondary)
      .frame(maxHeight: 35)
      .e2eFrame("import.title")

      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 150), alignment: .top), count: 3), alignment: .center, spacing: 10) {
          ForEach(options) { option in
            PrefGridTile(icon: importer.icon(for: option.browser), title: option.browser.displayName, text: tileText(option),
                         textLines: 2, selected: flow.browser == option.browser) {
              importer.select(option.browser, in: flow)
            }
            .e2eFrame("import.tile.\(option.browser.rawValue)")
          }
          if showsSigmaOS {
            PrefGridTile(icon: importer.legacySigmaOSIcon(), title: "SigmaOS", textLines: 2, selected: false) { importer.importLegacy() }
              .e2eFrame("import.tile.sigmaos")
          }
        }
        .padding(1)
        .smoothCornerRadius(5)
        .e2eFrame("import.grid.tiles")
      }
      // Tiles of 123 and 10 between, 1 above and below: two rows and most of a third show (330, like the report's lists),
      // then it scrolls. In a short window the grid gives way first, down to one row; the title stays.
      .frame(minHeight: min(gridHeight, 125), maxHeight: min(gridHeight, 330))
      .layoutPriority(-1)
      .e2eFrame("import.grid")
    }
  }

  private var showsSigmaOS: Bool { importer.importLegacySigmaOS != nil && flow.presetTypes == nil }

  /// The grid's tiles' height, all rows showing.
  private var gridHeight: CGFloat {
    let rows = (options.count + (showsSigmaOS ? 1 : 0) + 2) / 3
    return CGFloat(rows) * 133 - 10 + 2
  }

  /// The browsers found on this Mac, else every one (nothing installed: the user may still have data elsewhere).
  private var options: [ImportBrowserOption] {
    flow.browsers.isEmpty
      ? importer.browsers(for: flow).map { ImportBrowserOption(browser: $0, isInstalled: false, hasData: false, isDefault: false) }
      : flow.browsers
  }

  private func tileText(_ option: ImportBrowserOption) -> String? {
    if let summary = option.summary, !summary.isEmpty { return summary }
    return option.permission == .fullDiskAccess ? "Needs your OK" : nil
  }

  // MARK: Import from {Browser}

  private var importing: Bool { flow.stage == .importing }
  private var busy: Bool { importing || flow.access == .checking || flow.access == .authorizingFolder }

  private var confirm: some View {
    let browser = flow.browser ?? .chrome
    let hasData = importer.hasData(browser)
    // Waiting for the Files & Folders switch: the step hangs off the browser's card, its lower part (`waitingTray`).
    let waiting = !importing && flow.problem == nil && flow.access == .waitingForBrowserData
    let bottomRadius: CGFloat = waiting ? 0 : 10
    return VStack(spacing: 10) {
      VStack(spacing: 0) {
        ZStack(alignment: .trailing) {
          Button {
            importer.startImport(flow)
          } label: {
            HStack(spacing: 15) {
              ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                  .fill(Color.white.opacity(0.8))
                IconGlyph(icon: importer.icon(for: browser), font: .system(size: 28), size: 32)
                  .foregroundColor(.primary)
              }
              .frame(width: 45, height: 45)

              VStack(alignment: .leading) {
                Text(importing ? "Importing from \(browser.displayName)…" : "Import from \(browser.displayName)")
                  .font(.title2.weight(.semibold))
                  .foregroundColor(.primary)
                Text(hasData ? subtitle(browser) : "No \(browser.displayName) data found on this Mac")
                  .foregroundColor(.secondary)
                  .lineLimit(1)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(8)
            .padding(.trailing, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.simple(importer.accent(for: browser) ?? theme.accent))
          .layoutPriority(2)
          .disabled(busy || !hasData || flow.nothingSelected)
          .accessibilityIdentifier("import.start")

          Button {
            flow.showOptions = true
          } label: {
            Image(systemName: "slider.horizontal.3")
          }
          .opacity(hoveredOptions || flow.showOptions ? 0.6 : 1)
          .rotationEffect(.degrees(90))
          .buttonStyle(.dewPlain)
          .font(.system(size: 20).weight(.semibold))
          .frame(maxWidth: .infinity, alignment: .trailing)
          .cmdHover { hoveredOptions = $0 }
          .padding(.trailing, 13)
          .animationWrapper(.easeInOut(duration: 0.1), value: hoveredOptions || flow.showOptions)
          .dewPopover(isPresented: $flow.showOptions, arrowEdge: .trailing) {
            ImportOptionsView(importer: importer, flow: flow)
          }
          .disabled(busy)
          .frame(width: 50)
          .dewToolTip([DewToolTip("Import options")])
          .accessibilityLabel("Import options")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: bottomRadius,
                                          bottomTrailingRadius: bottomRadius, topTrailingRadius: 10, style: .continuous))
        if waiting { waitingTray(browser) }
      }

      if importing {
        progress
      } else if let problem = flow.problem {
        problemView(problem)
      } else if flow.access == .waitingForFullDiskAccess {
        waitingForFullDiskAccess
      } else if flow.access == .waitingForBrowserData {
        EmptyView()  // in the card (`waitingTray`)
      } else if flow.access == .authorizingFolder {
        note("Choose **Authorize** in the window that opened.")
      } else if flow.access == .checking {
        note("Checking that macOS lets Dew see \(browser.appName)'s data…")
      } else if hasData {
        headsUp(browser)
      }

      if !importing {
        HStack(spacing: 10) {
          Button {
            importer.chooseOtherBrowser(flow)
          } label: {
            Text("Other browsers")
              .foregroundColor(.secondary)
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.simple(secondaryButtonColor))

          Button {
            if let onSkip { onSkip() } else { importer.dismiss() }
          } label: {
            Text("Later")
              .foregroundColor(.secondary)
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.simple(secondaryButtonColor))
        }
        .padding(.horizontal, 1.5)
        .font(.system(size: 17))
      }
    }
  }

  /// What will come in: Arc "2 spaces · 7 pinned · 6 favorites", else the kinds picked ("Logins, passwords and
  /// history").
  private func subtitle(_ browser: ImportBrowser) -> String {
    if flow.problem == nil, let summary = flow.scan?.summary, browser.importsSpaces, !summary.isEmpty { return summary }
    let names = flow.kinds.filter { flow.selectedTypes.contains($0.type) && $0.count != 0 }.map { $0.title.lowercased() }
    guard let first = names.first else { return "Nothing selected" }
    return ListFormatter.localizedString(byJoining: [first.prefix(1).uppercased() + first.dropFirst()] + names.dropFirst())
  }

  /// Before the import: what macOS will ask, so its prompts aren't a surprise.
  @ViewBuilder private func headsUp(_ browser: ImportBrowser) -> some View {
    let prompts = flow.upcomingPrompts
    if !prompts.isEmpty {
      VStack(alignment: .leading, spacing: 5) {
        ForEach(Array(prompts.enumerated()), id: \.element) { index, prompt in
          Text(.init(headsUpText(prompt, browser: browser, first: index == 0)))
        }
        Text("Everything stays on your Mac.")
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .foregroundColor(.secondary)
      .padding(.bottom, 5)
    }
  }

  private func headsUpText(_ prompt: ImportPermission, browser: ImportBrowser, first: Bool) -> String {
    switch prompt {
    case .fullDiskAccess:
      return "Choose **Authorize** in the window that opens, so Dew can read Safari."
    case .browserData:
      return "macOS keeps \(browser.appName)'s data from other apps. Choose **Authorize** in the window that opens, so Dew can read it."
    case .keychain:
      return "\(first ? "macOS" : "Then macOS") will ask for your Mac password to unlock \(browser.displayName)'s saved logins: enter it and choose **Allow**."
    }
  }

  private var progress: some View {
    VStack(alignment: .leading, spacing: 8) {
      ProgressView(value: flow.progress?.fraction ?? 0)
        .progressViewStyle(.linear)
        .tint(theme.accent)
      Text(.init(progressText))
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
      Button(flow.progress?.cancelling == true ? "Stopping…" : "Stop import") { importer.cancelImport(flow) }
        .buttonStyle(.simple(secondaryButtonColor))
        .disabled(flow.progress?.cancelling == true)
        .frame(maxWidth: .infinity)
    }
    .padding(.bottom, 5)
  }

  private var progressText: String {
    let browser = flow.browser?.displayName ?? "your browser"
    guard let progress = flow.progress else { return "" }
    switch progress.phase {
    case .waitingForKeychain:
      return "Enter your Mac password in the Keychain prompt to bring \(browser)'s logins, then choose **Allow**."
    case .saving:
      return "Saving to Dew…"
    case .reading:
      guard let current = progress.current else { return "Starting…" }
      return "Importing your \(current.title(for: flow.browser ?? .chrome).lowercased())…"
    }
  }

  private var waitingForFullDiskAccess: some View {
    VStack(spacing: 8) {
      note("Waiting for Full Disk Access: turn on **Dew** in the list System Settings opened. The import goes on by itself.")
      // macOS doesn't add an app to that list by itself: dragging the app in adds it (then its switch is turned on).
      HStack(spacing: 10) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
          .resizable()
          .frame(width: 36, height: 36)
          // Pointer action: permission-drag
          .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
          .dewToolTip("Drag into the Full Disk Access list")
        Text("Not in the list? Drag this icon into it.")
          .foregroundColor(.secondary)
      }
      HStack(spacing: 8) {
        Button("Open System Settings") { importer.openSettings(for: .fullDiskAccess) }
          .buttonStyle(.simple(theme.accent, slim: true))
        if flow.mayNeedRelaunch {
          Button("Turned it on? Quit & Reopen") { importer.relaunchToContinue(flow) }
            .buttonStyle(.simple(secondaryButtonColor, slim: true))
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.bottom, 5)
  }

  /// Waiting for the Files & Folders switch: the browser card's lower part, a lighter tint of its colour, with the
  /// step's own buttons (the browser's tint, as the card). The guide strip over System Settings says which switch.
  private func waitingTray(_ browser: ImportBrowser) -> some View {
    let tint = importer.accent(for: browser) ?? theme.accent
    return VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        Image(systemName: "lock.fill")
          .font(.system(size: 11, weight: .semibold))
        Text(.init("Dew needs access to **\(browser.appName)**'s data. Turn it on in System Settings."))
          .fixedSize(horizontal: false, vertical: true)
      }
      .foregroundColor(.secondary)
      HStack(spacing: 8) {
        Button("Open System Settings") { importer.openSettings(for: .browserData) }
          .buttonStyle(.simple(tint, slim: true))
        Button("Try again") { importer.allowAccess(flow) { importer.startImport(flow) } }
          .buttonStyle(.simple(secondaryButtonColor, slim: true))
        if flow.mayNeedRelaunch {
          Button("Turned it on? Quit & Reopen") { importer.relaunchToContinue(flow) }
            .buttonStyle(.simple(secondaryButtonColor, slim: true))
        }
      }
      .padding(.leading, 18)
    }
    .padding(.horizontal, 14)
    .padding(.top, 11)
    .padding(.bottom, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(tint.opacity(0.13))
    .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10, style: .continuous))
  }

  @ViewBuilder private func retryButton(_ problem: ImportProblem, primary: Bool) -> some View {
    if problem.canRetry {
      Button("Try again") { importer.retryDeclined(flow) }
        .buttonStyle(.simple(primary ? theme.accent : secondaryButtonColor, slim: true))
        .accessibilityIdentifier("import.retry")
    }
  }

  private func problemView(_ problem: ImportProblem) -> some View {
    VStack(spacing: 8) {
      note(problem.message)
      // Safari's folder panel closed: picking it again comes first, Full Disk Access is the way around it.
      let retryFirst = problem.kind == .folderNotAuthorized
      HStack(spacing: 8) {
        if retryFirst { retryButton(problem, primary: true) }
        if let permission = problem.settingsPermission {
          Button("Open System Settings") {
            if permission == .keychain { importer.openSettings(for: permission) } else { importer.allowInSettings(flow) }
          }
          .buttonStyle(.simple(retryFirst ? secondaryButtonColor : theme.accent, slim: true))
        }
        if !retryFirst { retryButton(problem, primary: problem.settingsPermission == nil) }
        if problem.canContinueWithout {
          Button("Continue without") { importer.finishWithoutDeclined(flow) }
            .buttonStyle(.simple(secondaryButtonColor, slim: true))
            .accessibilityIdentifier("import.continueWithout")
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(.bottom, 5)
  }

  private func note(_ text: String) -> some View {
    Text(.init(text))
      .foregroundColor(.secondary)
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.bottom, 5)
  }
}

/// Options popover (old: profile picker "Import from:"; now a tick per profile, then one toggle per data type), 320 pt wide. Each kind shows how
/// much there is and what macOS asks for it. Esc closes it.
struct ImportOptionsView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  @Bindable var flow: ImportFlow

  var body: some View {
    ZStack {
      Color.clear.popoverFill(theme.background)
      VStack(alignment: .leading, spacing: 14) {
        if flow.showsProfiles {
          // Every profile comes over by default; untick one to leave it. The first ticked goes into Personal, the others
          // into Dew profiles of their names.
          VStack(alignment: .leading, spacing: 8) {
            Text("Profiles").font(.system(size: 11, weight: .semibold)).foregroundColor(.secondary)
            ForEach(Array(flow.profiles.enumerated()), id: \.element.id) { _, profile in
              PrefToggleRow(title: profile.name, subtitle: nil, disabled: false,
                            note: flow.isIncluded(profile) ? importer.destination(of: profile, in: flow) ?? "Its own profile" : nil,
                            isOn: Binding(get: { flow.isIncluded(profile) }, set: { _ in importer.toggleProfile(profile, in: flow) }))
            }
          }
          Divider()
        }
        ForEach(flow.kinds) { kind in
          PrefToggleRow(title: kind.title, subtitle: subtitle(kind), disabled: kind.count == 0, note: countText(kind), isOn: Binding(
            get: { flow.selectedTypes.contains(kind.type) },
            set: { on in
              if on { flow.selectedTypes.insert(kind.type) } else { flow.selectedTypes.remove(kind.type) }
            }))
        }
      }
      .padding(16)
      .frame(width: 320)
    }
    .onExitCommand { flow.showOptions = false }
  }

  private func countText(_ kind: ImportKindOption) -> String? {
    guard let count = kind.count else { return nil }
    return count == 0 ? "None" : count.formatted()
  }

  private func subtitle(_ kind: ImportKindOption) -> String? {
    let asks = kind.permissions.contains(.keychain) && !flow.keychainAllowed ? "Asks for your Mac password once." : nil
    let text = [kind.subtitle.isEmpty ? nil : kind.subtitle, asks].compactMap { $0 }.joined(separator: " ")
    return text.isEmpty ? nil : text
  }
}

/// After an import with Web Store extensions: they install by themselves (`ImportSystem.installExtensions`), and this
/// lists them as they come in. "Done" closes it; the ones still adding go on behind. Replaces the offer to open their
/// store pages ("Add all" / "Maybe later").
struct ImportExtensionsListView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  let flow: ImportFlow

  private var browserName: String { flow.browser?.displayName ?? "your browser" }

  var body: some View {
    let items = flow.installer?.shown ?? flow.extensions.map { ImportExtensionInstaller.Item(ext: $0, state: .waiting) }
    let anyOff = items.contains { !$0.ext.isEnabled }
    let adding = flow.installer.map { !$0.isFinished && $0.handledCount < $0.total } ?? true
    VStack(spacing: 18) {
      ModalDialogPageContent(
        icon: .symbol("🧩"), title: "Your extensions",
        text: "\(adding ? "Adding your \(browserName) extensions. They're" : "Your \(browserName) extensions are") on in every workspace"
          + "\(anyOff ? ", except those you had turned off" : "").")

      if !items.isEmpty {
        ScrollView {
          VStack(spacing: 6) {
            ForEach(items) { item in
              row(item)
            }
          }
          .padding(.horizontal, 2)
        }
        // rows of 38 and 6 between: five whole (four above the folders' row), then it scrolls
        .frame(maxHeight: max(0, min(CGFloat(items.count) * 44 - 6, flow.folderCount > 0 ? 218 : 262)))
        .e2eFrame("import.extensions.list")
      }

      if flow.folderCount > 0 { foldersRow }

      HStack(spacing: 8) {
        Spacer(minLength: 0)
        ModalActionButtonView(button: ModalButton(title: "Done", style: .mainAction) {
          importer.finishExtensions(flow)
        }, skinny: false)
      }
    }
    .padding(.horizontal, 10)
    .padding(.bottom, 5)
  }

  /// "2 extensions from folders · Review": the other browser's extensions from folders wait on their own page
  /// (`dew://unpacked-extensions`), which Review opens (the import closes; the store's go on adding behind).
  private var foldersRow: some View {
    let n = flow.folderCount
    return Button {
      importer.finishExtensions(flow)
      importer.commands.extensions?.openUnpackedExtensionsPage()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "folder.fill").font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 28, height: 28)
        Text("\(n) extension\(n == 1 ? "" : "s") from folders").font(.system(size: 14, weight: .medium))
          .frame(maxWidth: .infinity, alignment: .leading)
        Text("Review").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.accent)
        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(theme.accent)
      }
      .padding(.horizontal, 10)
      .frame(height: 38)
      .background(theme.background.highlighted(.low))
      .smoothCornerRadius(8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .padding(.horizontal, 2)
    .e2eFrame("import.extensions.folders")
  }

  private func row(_ item: ImportExtensionInstaller.Item) -> some View {
    HStack(spacing: 10) {
      IconGlyph(icon: item.ext.iconFile.map { .image($0, fallback: "puzzlepiece.extension.fill") } ?? .symbol("puzzlepiece.extension.fill"),
                font: .system(size: 18), size: 24)
        .frame(width: 28, height: 28)
      Text(item.ext.name)
        .font(.system(size: 14, weight: .medium))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      status(item)
    }
    .padding(.horizontal, 10)
    .frame(height: 38)
    .background(theme.background.highlighted(.low))
    .smoothCornerRadius(8)
    .e2eFrame("import.extensions.\(item.id)")
  }

  @ViewBuilder
  private func status(_ item: ImportExtensionInstaller.Item) -> some View {
    switch item.state {
    case .waiting:
      Text("Waiting").foregroundColor(.secondary)
    case .adding, .needsApproval: // one asking for more: pending until Dew's prompt for it is answered
      ProgressView().controlSize(.small)
    case .added:
      Label(item.landsOn ? "Added" : "Added, off", systemImage: "checkmark").foregroundColor(.secondary)
    case .declined, .notOnStore: // its prompt answered no: nothing to say (one not on the store has no row)
      EmptyView()
    case .stopped:
      Text("Not added").foregroundColor(.secondary)
    case .storePage:
      Button("Open in Web Store") { importer.context.openWebStorePage(item.id, switchToTab: true) }
        .buttonStyle(.simple(theme.accent, slim: true))
    }
  }
}
