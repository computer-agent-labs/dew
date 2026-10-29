import DewCore
import SwiftUI

/// `.syncBrowserView`: the import flow in a 548 pt panel, 20 pt padding.
struct SyncBrowserModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  let flow: ImportFlow

  var body: some View {
    VStack {
      MigrateBrowserView(importer: importer, flow: flow)
    }
    .padding(20)
    .background {  // the Lazy Search glass from macOS 26, like the dialogs (2026-10-29)
      if LiquidGlass.isAvailable { PanelGlass(cornerRadius: Metrics.appCornerRadius, rimInset: 1) } else { theme.background }
    }
    .panelOverlay(showShadow: false, showOverlay: true)
  }
}

/// Old `MigrateBrowserView`: browser grid → "Import from {Browser}" (+ options popover) → extension offer. Also the
/// onboarding "Magic import" page (`onSkip` shows "Maybe later").
struct MigrateBrowserView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  @Bindable var flow: ImportFlow
  /// Onboarding: "Maybe later" / "Later" skip the step. Nil in the modal ("Later" closes it).
  var onSkip: (() -> Void)?

  @State private var hoveredOptions = false
  @State private var ellipsis = 0

  private let secondaryButtonColor: Color = .secondary.opacity(0.4)

  var body: some View {
    VStack(spacing: 20) {
      switch flow.stage {
      case .chooseBrowser:
        chooser
      case .confirm, .importing, .finished:
        confirm
      case .extensions:
        ImportExtensionsOfferView(importer: importer, flow: flow)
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

      VStack(spacing: 10) {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 150), alignment: .top), count: 3), alignment: .center, spacing: 10) {
          ForEach(importer.browsers(for: flow)) { browser in
            PrefGridTile(icon: importer.icon(for: browser), title: browser.displayName, selected: flow.browser == browser) {
              importer.select(browser, in: flow)
            }
          }
          if importer.importLegacySigmaOS != nil, flow.presetTypes == nil {
            PrefGridTile(icon: .symbol("sum"), title: "SigmaOS", selected: false) { importer.importLegacy() }
          }
        }
        .padding(1)
        .smoothCornerRadius(5)
      }
    }
  }

  // MARK: Import from {Browser}

  private var importing: Bool { flow.stage == .importing }

  private var confirm: some View {
    let browser = flow.browser ?? .chrome
    let hasData = importer.hasData(browser)
    return VStack(spacing: 10) {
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
              Text(importing ? "Import started\(String(repeating: ".", count: ellipsis))" : "Import from \(browser.displayName)")
                .font(.title2.weight(.semibold))
                .foregroundColor(.primary)
              Text(hasData ? "All your stuff: history, bookmarks, logins…" : "No \(browser.displayName) data found on this Mac")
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
        .disabled(importing || !hasData || flow.selectedTypes.isEmpty)

        Button {
          flow.showOptions = true
        } label: {
          Image(systemName: "slider.horizontal.3")
        }
        .opacity(hoveredOptions || flow.showOptions ? 0.6 : 1)
        .rotationEffect(.degrees(90))
        .buttonStyle(.plain)
        .font(.system(size: 20).weight(.semibold))
        .frame(maxWidth: .infinity, alignment: .trailing)
        .cmdHover { hoveredOptions = $0 }
        .padding(.trailing, 13)
        .animationWrapper(.easeInOut(duration: 0.1), value: hoveredOptions || flow.showOptions)
        .popover(isPresented: $flow.showOptions, arrowEdge: .trailing) {
          ImportOptionsView(flow: flow)
        }
        .disabled(importing)
        .frame(width: 50)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .smoothCornerRadius(10)

      if let error = flow.errorMessage, !importing {
        VStack(spacing: 8) {
          Text(error)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
          if flow.needsFullDiskAccess {
            Button("Open System Settings") { importer.openFullDiskAccessSettings() }
              .buttonStyle(.simple(theme.accent, slim: true))
          }
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 5)
      }

      if importing {
        VStack(alignment: .leading, spacing: 5) {
          Text("For the import to succeed, you may be asked to **authorize access** to certain folders on your computer, and to **enter your password**.")
          Text("All these operations are happening locally on your device.")
        }
        .frame(maxWidth: .infinity)
        .foregroundColor(.secondary)
        .padding(.bottom, 5)

        Button("Reset import") { importer.resetImport(flow) }
          .buttonStyle(.simple(secondaryButtonColor))
      } else {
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
    .task(id: importing) {
      guard importing else { return }
      while !Task.isCancelled {
        try? await Task.sleep(nanoseconds: 400_000_000)
        ellipsis = (ellipsis + 1) % 4
      }
    }
  }
}

/// Options popover (old: profile picker "Import from:" + one toggle per data type), 280 pt wide.
struct ImportOptionsView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @Bindable var flow: ImportFlow

  var body: some View {
    ZStack {
      Color.clear.popoverFill(theme.background)
      VStack(spacing: 10) {
        if flow.profiles.count > 1 {
          HStack(alignment: .center, spacing: 10) {
            Text("Import from:")
              .foregroundColor(.secondary)
            Picker(selection: $flow.profile) {
              ForEach(flow.profiles) { profile in
                Text(profile.name).tag(Optional(profile))
              }
            } label: {
              EmptyView()
            }
            .accentColor(theme.accent)
          }
          .padding(.horizontal, 15)
        }
        ForEach(flow.browser?.supportedTypes ?? [], id: \.self) { type in
          PrefToggleRow(title: type.title, subtitle: type.subtitle, isOn: Binding(
            get: { flow.selectedTypes.contains(type) },
            set: { on in
              if on { flow.selectedTypes.insert(type) } else { flow.selectedTypes.remove(type) }
            }))
          .padding(5)
        }
      }
      .padding(.vertical, 20)
      .padding(.horizontal, 5)
      .frame(width: 280)
    }
  }
}

/// After an import with Web Store extensions: add the same ones (their store pages open; "Add to Chrome" shows the
/// Dew install prompt). Replaces the old "Import successful!" alert, whose extensions installed silently.
struct ImportExtensionsOfferView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  let flow: ImportFlow

  private var browserName: String { flow.browser?.displayName ?? "your browser" }

  var body: some View {
    VStack(spacing: 18) {
      ModalDialogPageContent(
        icon: .symbol("✅"), title: "Import successful!",
        text: "Add your \(browserName) extensions from the Chrome Web Store. They'll be disabled by default: activate them later in the workspaces you need them in.")

      ScrollView {
        VStack(spacing: 6) {
          ForEach(flow.extensions) { item in
            row(item)
          }
        }
        .padding(.horizontal, 2)
      }
      .frame(maxHeight: min(CGFloat(flow.extensions.count) * 44, 264))

      HStack(spacing: 8) {
        ModalActionButtonView(button: ModalButton(title: "Add all", icon: .symbol("puzzlepiece.extension.fill"), style: .mainAction) {
          importer.requestAllInstalls(flow)
        }, skinny: false)
        Spacer(minLength: 0)
        ModalActionButtonView(button: ModalButton(title: "Maybe later", style: .cancelAction) {
          importer.finishExtensions(flow)
        }, skinny: false)
      }
    }
    .padding(.horizontal, 10)
    .padding(.bottom, 5)
  }

  private func row(_ item: ImportedExtension) -> some View {
    let installed = importer.isInstalled(item.id)
    let requested = flow.requestedExtensionIDs.contains(item.id)
    return HStack(spacing: 10) {
      IconGlyph(icon: item.iconFile.map { .image($0, fallback: "puzzlepiece.extension.fill") } ?? .symbol("puzzlepiece.extension.fill"),
                font: .system(size: 18), size: 24)
        .frame(width: 28, height: 28)
      Text(item.name)
        .font(.system(size: 14, weight: .medium))
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if installed {
        Label("Installed", systemImage: "checkmark")
          .foregroundColor(.secondary)
      } else {
        Button(requested ? "Opened" : "Add") {
          importer.requestInstall(item.id, in: flow, switchToTab: false)
        }
        .buttonStyle(.simple(theme.accent, slim: true))
        .disabled(requested)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(theme.background.highlighted(.low))
    .smoothCornerRadius(8)
  }
}
