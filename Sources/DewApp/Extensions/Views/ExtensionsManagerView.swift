import AppKit
import DewCore
import SwiftUI
import UniformTypeIdentifiers

extension ExtensionsSystem {
  /// Right-panel "Extensions" side view (⌥E).
  func managerView() -> some View { ExtensionsManagerView(system: self) }
}

/// Extensions Manager: header (Back · Extensions ⓘ · +), info nudge, default password
/// manager / ad blocker, then the three drop zones "Active everywhere" / "Active in <workspace>" / "Disabled" with
/// draggable tiles, pin toggles and the tile context menu. "+" switches to the store mode.
struct ExtensionsManagerView: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.commandEnvironment) private var env
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem

  @State private var storeMode: Bool
  @State private var showInfo: Bool
  @State private var hoveringInfo = false
  @State private var dragOver: DropTarget?
  @State private var dragging = false
  @State private var hoveredSection: DropTarget?
  @State private var hoveredDefault: String?

  enum DropTarget: Hashable { case global, workspace, disabled }

  /// The ⌘-hover hint of a section: the shortcut that opens it.
  private func keycaps(_ id: CommandID) -> [String] { env?.shortcuts.keycaps(for: id) ?? [] }

  init(system: ExtensionsSystem) {
    self.system = system
    _storeMode = State(initialValue: system.model.installed.isEmpty)
    _showInfo = State(initialValue: false)
  }

  private var model: ExtensionsModel { system.model }
  private var workspaceID: UUID? { system.currentWorkspaceID }

  var body: some View {
    VStack(spacing: 10) {
      header
      if showInfo && !storeMode { infoNudge }
      if storeMode {
        ExtensionNavButton(title: "Open Chrome Extension Store", icon: "cart.fill", style: .plainFilled(.information), bloated: true) {
          system.openWebStore()
        }
        ScrollView { ExtensionsStoreGrid(system: system) }
      } else {
        ScrollView { sections }
      }
    }
    .frame(minWidth: 0)
    .padding(15)
    .animationWrapper(.interactiveSpring(), value: showInfo)
  }

  // MARK: Header

  private var header: some View {
    ZStack {
      HStack {
        Button {
          if storeMode { storeMode = false } else { system.context.toggleSideView(.extensions) }
        } label: {
          HStack(spacing: 3) {
            Image(systemName: "chevron.left").font(.body)
            Text("Back").font(.body).lineLimit(1)
          }
        }
        .buttonStyle(.basic)
        .padding(.bottom, 4)
        .e2eFrame("extensions.back")
        Spacer()
        if storeMode {
          let items: [DewMenuItem] = [.section("Advanced", [
            .button("Load unpacked extension", systemImage: "puzzlepiece.extension.fill") { system.loadUnpacked() },
          ])]
          Menu {
            DewMenuContent(items)
          } label: {
            Image(systemName: "ellipsis.circle.fill").font(.system(size: 20, weight: .semibold)).foregroundColor(.secondary)
          }
          .menuStyle(.button)
          .menuIndicator(.hidden)
          .buttonStyle(.basic)
          .frame(width: 23, height: 23, alignment: .trailing)
          .opensMenu(items)
          .accessibilityLabel("More")
        } else {
          Button { storeMode = true } label: { Image(systemName: "plus.app.fill").foregroundColor(.secondary) }
            .buttonStyle(.basic)
            .font(.title)
            .dewToolTip("Add extensions")
            .accessibilityLabel("Add extensions")
        }
      }
      HStack(spacing: 6) {
        Text(storeMode ? "Popular Extensions" : "Extensions")
        if !storeMode {
          Button {
            showInfo.toggle()
          } label: {
            Image(systemName: "questionmark.circle\(showInfo || hoveringInfo ? ".fill" : "")")
              .foregroundColor(showInfo || hoveringInfo ? .information : Color.secondary.opacity(0.7))
          }
          .buttonStyle(.dewPlain)
          .font(.title2)
          .cmdHover { hoveringInfo = $0 }
          .e2eFrame("extensions.info.toggle")
        }
      }
      .lineLimit(2)
      .font(.title2.bold())
      .padding(.vertical, 10)
      .padding(.horizontal, 60)
    }
  }

  private var infoNudge: some View {
    VStack(alignment: .leading, spacing: 25) {
      VStack(spacing: 10) {
        Image(systemName: "lightbulb.fill").font(.system(.title, design: .rounded).bold()).foregroundColor(.information)
        Text("Extensions in Dew").font(.system(.title2, design: .rounded).bold()).padding(.bottom, 15).foregroundColor(.primary)
      }
      .frame(maxWidth: .infinity)
      VStack(alignment: .leading, spacing: 20) {
        infoRow("🧩", "Download any extension",
                "You can download extensions directly from the Chrome Extension Store, except ad-blockers (because it's already built-in!).")
        infoRow("👌", "Workspace-specific", "Choose which workspaces to activate your extensions in. They're installed in every workspace; each profile keeps their sign-in separate.")
        infoRow("📌", "Pinned", "Pin any extension to easily access it from your left panel.")
      }
      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button {
          showInfo = false
        } label: {
          Text("Got it!")
            .font(.system(.body, design: .rounded)).fontWeight(.semibold)
            .padding(7)
            .frame(maxWidth: 120)
            .foregroundColor(theme.background)
            .background(Color.information)
            .smoothCornerRadius(5)
        }
        .buttonStyle(.dewPlain)
        .e2eFrame("extensions.info.gotIt")
      }
      .frame(maxHeight: 15)
      .padding(.trailing, -10)
    }
    .padding(.horizontal, 25)
    .padding(.vertical, 20)
    // Its tint over the side panel's glass from macOS 26 (2026-10-29); over the theme colour before.
    .background(ZStack { if !LiquidGlass.isAvailable { theme.background }; Color.information.opacity(0.1) })
    .smoothCornerRadius(8)
    .e2eFrame("extensions.info")
  }

  private func infoRow(_ emoji: String, _ title: String, _ text: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(LocalizedStringKey("\(emoji) **\(title)**")).foregroundColor(.primary).font(.system(.title3, design: .rounded))
      Text(text).foregroundColor(.secondary).font(.system(.body, design: .rounded)).fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: Sections

  @ViewBuilder private var sections: some View {
    let pmID = ExtensionDefaults.normalizedPasswordManager(model.settings.defaultPasswordManager)
    let blockerID = model.settings.defaultAdBlocker
    let defaults = model.globallyActive().filter { $0.id == pmID || $0.id == blockerID }
    let global = model.globallyActive().filter { $0.id != pmID && $0.id != blockerID }
    let inWorkspace = workspaceID.map { model.workspaceOnlyActive(in: $0) } ?? []
    let disabled = model.disabled(in: workspaceID)
    let workspaceLabel = system.workspaceLabel(workspaceID) ?? "this workspace"

    VStack(alignment: .leading, spacing: 10) {
      ForEach(defaults) { info in
        VStack(alignment: .leading, spacing: 7) {
          ExtensionSectionTitle(title: info.id == pmID ? "Password manager" : "Ad blocker", icon: info.id == pmID ? "key.fill" : "shield.checkerboard",
                                keycaps: info.id == pmID && hoveredDefault == info.id ? keycaps(.openPasswordManager) : [], scale: 0.9)
          tile(info, scope: .global, draggable: false)
        }
        .cmdHover { hoveredDefault = $0 ? info.id : nil }
      }

      VStack(alignment: .leading, spacing: 7) {
        ExtensionSectionTitle(title: "Active everywhere", icon: "star.fill", keycaps: hoveredSection == .global ? keycaps(.favoriteExtensionsLauncher) : [], scale: 0.9)
        dropZone(.global, color: .star, isEmpty: global.isEmpty,
                 idleText: "Extensions here are active in all workspaces!", dropText: "Activate for all workspaces!") {
          grid(global, scope: .global)
        }
      }
      .cmdHover { hoveredSection = $0 ? .global : nil }

      if let workspaceID {
        VStack(alignment: .leading, spacing: 7) {
          ExtensionSectionTitle(title: "Active in \(system.workspace(workspaceID)?.title ?? "this workspace")",
                                icon: system.workspace(workspaceID)?.icon.nilIfEmpty ?? "paperclip",
                                keycaps: hoveredSection == .workspace ? keycaps(.favoriteExtensionsLauncher) : [])
          dropZone(.workspace, color: theme.accent, isEmpty: inWorkspace.isEmpty,
                   idleText: "Extensions here are only active in \(workspaceLabel)", dropText: "Activate for \(workspaceLabel) only!") {
            grid(inWorkspace, scope: .workspace(workspaceID))
          }
          if system.workspace(workspaceID)?.hasOwnProfile == true {
            Text(WorkspaceProfileTexts.extensionsInSeparateProfile)
              .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
              .padding(.horizontal, 10)
          }
        }
        .cmdHover { hoveredSection = $0 ? .workspace : nil }
      }

      VStack(alignment: .leading, spacing: 7) {
        if !disabled.isEmpty || dragOver == .disabled {
          ExtensionSectionTitle(title: "Disabled", icon: "circle.slash", keycaps: hoveredSection == .disabled ? keycaps(.toggleExtensionsManager) : [])
          dropZone(.disabled, color: .secondary, isEmpty: disabled.isEmpty, idleText: "", dropText: "Drop here to disable!", tintWhenIdle: false) {
            grid(disabled, scope: .disabled).saturation(0.2)
          }
        } else {
          Color.clear.frame(height: 60)
            // Pointer action: extension-drag
            .onDrop(of: [UTType.plainText, UTType.utf8PlainText], delegate: dropDelegate(.disabled))
        }
      }
      .cmdHover { hoveredSection = $0 ? .disabled : nil }

      if !system.unpackedRecord.entries.isEmpty { unpackedRow }
    }
  }

  /// "From folders on your Mac · 2": the page of the other browsers' extensions from folders (`dew://unpacked-extensions`),
  /// with how many aren't in Dew yet; shown once an import found any.
  private var unpackedRow: some View {
    let toAdd = system.unpackedToAdd
    return Button { system.openUnpackedExtensionsPage() } label: {
      HStack(spacing: 8) {
        Image(systemName: "folder.fill").foregroundColor(.secondary)
        Text("From folders on your Mac").fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
        if toAdd > 0 { Text("\(toAdd)").fontWeight(.semibold).foregroundColor(.secondary) }
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundColor(.secondary)
      }
      .padding(.horizontal, 12)
      .frame(height: 34)
      .background(theme.background.highlighted(.low))
      .smoothCornerRadius(8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .accessibilityLabel(toAdd > 0 ? "From folders on your Mac, \(toAdd) to add" : "From folders on your Mac")
    .e2eFrame("extensions.unpacked")
  }

  private func dropZone<Content: View>(_ target: DropTarget, color: Color, isEmpty: Bool, idleText: String, dropText: String, tintWhenIdle: Bool = true,
                                       @ViewBuilder content: () -> Content) -> some View {
    let over = dragOver == target
    return VStack(spacing: 0) {
      if !isEmpty { content() }
      if over || (isEmpty && tintWhenIdle) {
        Text(dragging && over ? dropText : idleText)
          .font(.body)
          .fontWeight(.medium)
          .multilineTextAlignment(.center)
          .foregroundColor(color == .secondary ? .secondary : color.highlighted(.mild))
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.bottom, isEmpty ? 0 : 10)
          .padding(.horizontal, 15)
      }
    }
    .frame(minHeight: 60)
    .e2eFrame("extension.section.\(target)")
    .background(color.opacity(over || (isEmpty && tintWhenIdle) ? 0.1 : 0))
    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(color, lineWidth: dragging && over ? 4 : 0))
    .smoothCornerRadius(5)
    // Pointer action: extension-drag
    .onDrop(of: [UTType.plainText, UTType.utf8PlainText], delegate: dropDelegate(target))
  }

  private func dropDelegate(_ target: DropTarget) -> ExtensionsManagerDropDelegate {
    ExtensionsManagerDropDelegate(target: target, dragOver: $dragOver, dragging: $dragging) { id in
      guard let workspace = workspaceID else {
        if target == .global { model.move(id, to: .global, from: nil) }
        return
      }
      switch target {
      case .global: model.move(id, to: .global, from: workspace)
      case .workspace: model.move(id, to: .workspace(workspace), from: workspace)
      case .disabled:
        system.disable(id)
        return
      }
      Task { await model.syncChromeEnabledState(for: workspace) }
    }
  }

  private func grid(_ items: [ExtensionInfo], scope: ExtensionScope) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .top)], spacing: 10) {
      ForEach(items) { info in tile(info, scope: scope, draggable: true) }
    }
    .padding(1)
  }

  @ViewBuilder private func tile(_ info: ExtensionInfo, scope: ExtensionScope, draggable: Bool) -> some View {
    let tile = ExtensionManagerTile(system: system, info: info, scope: scope, workspaceID: workspaceID)
    if draggable {
      // Pointer action: extension-drag
      tile.onDrag {
        dragging = true
        return NSItemProvider(object: info.id as NSString)
      }
    } else {
      tile
    }
  }
}

/// Section heading (old `SectionDivider(indented: false, hideLine: true)`): icon (title2), medium secondary title,
/// keycaps on hover.
struct ExtensionSectionTitle: View {
  let title: String
  var icon: String?
  var keycaps: [String] = []
  var scale: CGFloat = 1

  var body: some View {
    HStack(spacing: 8) {
      if let icon {
        IconGlyph(icon: .symbol(icon), color: .secondary, font: .system(.title2), size: nil).scaleEffect(scale)
      }
      Text(title).fontWeight(.medium).foregroundColor(.secondary).lineLimit(1)
      if !keycaps.isEmpty {
        HStack(spacing: 0) {
          ForEach(Array(ShortcutModifiers.menuOrdered(keycaps).enumerated()), id: \.offset) { _, key in KeycapView(token: key, size: 16, style: .primary) }
        }
      }
      Spacer()
    }
    .padding(.top, 20)
    .padding(.leading, 10)
    .frame(minWidth: 0)
  }
}

/// Manager tile: icon 35, name, click toggles the
/// popup (disabled tiles enable in the current workspace), pin toggle top-right, context menu.
struct ExtensionManagerTile: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem
  let info: ExtensionInfo
  let scope: ExtensionScope
  let workspaceID: UUID?
  @State private var hovered = false
  @State private var pinHovered = false

  private var model: ExtensionsModel { system.model }
  private var isPinned: Bool { model.isPinned(info.id, in: workspaceID) }

  var body: some View {
    ZStack(alignment: .topTrailing) {
      VStack(alignment: .center, spacing: 5) {
        ExtensionIconImage(system: system, id: info.id, size: 35)
          .frame(maxWidth: .infinity)
          .padding(.top, 10)
        Spacer(minLength: 0)
        Text(info.name).fontWeight(.medium).multilineTextAlignment(.center).foregroundColor(.primary)
        if info.needsPermissionApproval {
          // Chrome turned it off until its update's new permissions are accepted: a click opens Dew's prompt.
          Text("Needs your OK").font(.caption).fontWeight(.medium).foregroundColor(.orange)
            .e2eFrame("extension.tile.needsPermissions.\(info.id)")
        }
      }
      .padding(10)
      .padding(.bottom, 5)
      .background(theme.background.highlighted(.low).opacity(hovered ? 0.5 : 0))
      .smoothCornerRadius(5)
      .contentShape(Rectangle())
      .onTapGesture {
        if info.needsPermissionApproval {
          system.reviewNewPermissions(info.id, activate: scope == .disabled)
        } else if scope == .disabled, let workspaceID {
          model.enableInWorkspace(info.id, workspace: workspaceID)
          Task { await model.syncChromeEnabledState(for: workspaceID) }
        } else {
          system.togglePopup(info.id)
        }
      }
      .cmdHover { hovered = $0 }

      if scope != .disabled {
        Button { model.setPinned(info.id, in: workspaceID, pinned: !isPinned) } label: {
          Image(systemName: "pin.fill")
            .font(.system(.title2))
            .foregroundColor(isPinned ? theme.accent.opacity(pinHovered ? 0.7 : 1) : Color.secondary.opacity(pinHovered ? 0.5 : 0.1))
            .opacity(pinHovered ? 0.7 : 1)
        }
        .buttonStyle(.dewPlain)
        .cmdHover { pinHovered = $0 }
        .dewToolTip(isPinned ? "Unpin" : "Pin to left panel")
        .accessibilityLabel(isPinned ? "Unpin \(info.name)" : "Pin \(info.name)")
        .e2eFrame("extension.tile.pin.\(info.id)")
        .padding(10)
      }
    }
    .e2eFrame("extension.tile.\(info.id)")
    // Pointer action: extension-menu
    .contextMenu { ExtensionTileMenu(system: system, info: info, scope: scope, workspaceID: workspaceID) }
  }
}

/// Tile context menu (old `contextMenuItems(forActiveGlobalExtension:global:enabled:)`).
struct ExtensionTileMenu: View {
  let system: ExtensionsSystem
  let info: ExtensionInfo
  let scope: ExtensionScope
  let workspaceID: UUID?

  var body: some View {
    let model = system.model
    let enabled = scope != .disabled
    let global = scope == .global
    if info.needsPermissionApproval {
      Button("Allow new permissions…") { system.reviewNewPermissions(info.id, activate: scope == .disabled) }
      Divider()
    }
    if enabled {
      Button("Options") { system.openOptions(info.id) }.disabled(info.optionsURL == nil)
      Divider()
      Toggle("Pin to left panel", isOn: Binding(get: { model.isPinned(info.id, in: workspaceID) },
                                                set: { model.setPinned(info.id, in: workspaceID, pinned: $0) }))
    }
    if !global || !enabled {
      Button("Activate in all workspaces") {
        model.move(info.id, to: .global, from: workspaceID)
        Task { await model.syncChromeEnabledState(for: workspaceID) }
      }
    }
    if (global || !enabled), let workspaceID {
      Button(system.workspaceLabel(workspaceID).map { "Activate only in \($0)" } ?? "Activate only in this workspace") {
        model.move(info.id, to: .workspace(workspaceID), from: workspaceID)
        Task { await model.syncChromeEnabledState(for: workspaceID) }
      }
    }
    Divider()
    if enabled {
      Button("Disable") { system.disable(info.id) }
    }
    Button("Uninstall") { system.uninstall(info.id) }
    Divider()
    Button("Check for updates") {
      Task {
        await model.controller.refresh()
        system.context.showToast(ToastRequest(title: "Already up to date!", subtitle: "\(info.name) \(info.version)", icon: "checkmark.circle.fill",
                                              importance: .critical, sentiment: .positive))
      }
    }
    Text("Version: \(info.version)")
  }
}

/// Drop delegate moving a dragged extension id between the manager sections.
struct ExtensionsManagerDropDelegate: DropDelegate {
  let target: ExtensionsManagerView.DropTarget
  @Binding var dragOver: ExtensionsManagerView.DropTarget?
  @Binding var dragging: Bool
  let move: @MainActor (String) -> Void

  func dropEntered(info: DropInfo) { dragOver = target }
  func dropExited(info: DropInfo) { if dragOver == target { dragOver = nil } }
  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

  func performDrop(info: DropInfo) -> Bool {
    dragOver = nil
    dragging = false
    guard let provider = info.itemProviders(for: [UTType.plainText, UTType.utf8PlainText]).first else { return false }
    _ = provider.loadObject(ofClass: NSString.self) { object, _ in
      guard let id = object as? String else { return }
      Task { @MainActor in move(id) }
    }
    return true
  }
}

/// Store mode: bundled "Popular" list (the Dew catalogue server is not used); tiles open the Web Store page, whose
/// "Add to Dew" flow shows the install prompt. Installed tiles uninstall on click (old behaviour).
struct ExtensionsStoreGrid: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem

  struct Entry: Identifiable {
    let id: String
    let name: String
    let category: String
  }

  static let popular: [Entry] = [
    Entry(id: "aeblfdkhhhdcdjpifhhbdiojplfjncoa", name: "1Password", category: "Password Manager"),
    Entry(id: "nngceckbapebfimnlniiiahkandclblb", name: "Bitwarden", category: "Password Manager"),
    Entry(id: "fdjamakpfbbddfjaooikfcpapjohcfmg", name: "Dashlane", category: "Password Manager"),
    Entry(id: "hdokiejnpimakedhajhdlcegeplioahd", name: "LastPass", category: "Password Manager"),
    Entry(id: "bfogiafebfohielmmehodmfbbebbbpei", name: "Keeper", category: "Password Manager"),
    Entry(id: ExtensionDefaults.recommendedAdBlockerID, name: "uBlock Origin Lite", category: "Ad Blocker"),
    Entry(id: "kbfnbcaeplbcioakkpcpgfkobkghlhen", name: "Grammarly", category: "Productivity"),
    Entry(id: "eimadpbcbfnmbkopoojfekhnkhdbieeh", name: "Dark Reader", category: "Productivity"),
  ]

  var body: some View {
    let categories = Self.popular.reduce(into: [String]()) { if !$0.contains($1.category) { $0.append($1.category) } }
    VStack(alignment: .leading, spacing: 10) {
      ForEach(categories, id: \.self) { category in
        ExtensionSectionTitle(title: category)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), alignment: .top)], spacing: 10) {
          ForEach(Self.popular.filter { $0.category == category }) { entry in
            StoreTile(system: system, entry: entry)
          }
        }
      }
    }
  }

  private struct StoreTile: View {
    @Environment(Palette.self) private var palette: Palette?
    let system: ExtensionsSystem
    let entry: Entry
    @State private var hovered = false

    var body: some View {
      let installed = system.model.info(entry.id) != nil
      ZStack(alignment: .topTrailing) {
        VStack(spacing: 5) {
          ExtensionIconImage(system: system, id: entry.id, size: 35).frame(maxWidth: .infinity).padding(.top, 10)
          Text(entry.name).fontWeight(.medium).multilineTextAlignment(.center)
          Text(installed ? "Installed" : "Download now").fontWeight(.light).foregroundColor(.secondary).opacity(installed || hovered ? 1 : 0)
        }
        .padding(10)
        .padding(.bottom, 5)
        .background(CommandTheme(palette).background.highlighted(.low).opacity(hovered ? 0.5 : 0))
        .smoothCornerRadius(5)
        .contentShape(Rectangle())
        .onTapGesture {
          if installed { system.uninstall(entry.id) } else { openDetail() }
        }
        .cmdHover { hovered = $0 }
        Button(action: openDetail) { Image(systemName: "info.circle.fill").foregroundColor(.secondary) }
          .buttonStyle(.dewPlain)
          .dewToolTip("Open in the Web Store")
          .accessibilityLabel("Open \(entry.name) in the Web Store")
          .padding(10)
      }
    }

    private func openDetail() {
      system.context.openWebStorePage(entry.id)
    }
  }
}

extension String {
  var nilIfEmpty: String? { isEmpty ? nil : self }
}
