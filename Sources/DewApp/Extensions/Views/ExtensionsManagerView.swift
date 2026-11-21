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
/// draggable tiles, pin toggles and the tile context menu. "+" opens a menu: the Chrome Web Store, or Load unpacked….
/// With nothing installed, a line and the same two actions take the sections' place.
struct ExtensionsManagerView: View {
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.commandEnvironment) private var env
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem

  @State private var showInfo: Bool
  @State private var hoveringInfo = false
  @State private var dragOver: DropTarget?
  @State private var dragging = false
  @State private var hoveredSection: DropTarget?
  @State private var hoveredDefault: String?
  /// The width the sections fill, which the tiles' columns come from (`tileColumns`). Measured on a flexible container
  /// inside the scroll view: the scroll view itself counts a legacy scroll bar's 17 pt, and the sections alone would be
  /// held at their old width by the fixed columns when the panel narrows. Starts at the panel's usual width less its
  /// padding, so the first frame before the measurement already has the usual columns.
  @State private var sectionsWidth: CGFloat = RightPanelState.initialWidth - 30

  enum DropTarget: Hashable { case global, workspace, disabled }

  /// The ⌘-hover hint of a section: the shortcut that opens it.
  private func keycaps(_ id: CommandID) -> [String] { env?.shortcuts.keycaps(for: id) ?? [] }

  init(system: ExtensionsSystem) {
    self.system = system
    _showInfo = State(initialValue: false)
  }

  private var model: ExtensionsModel { system.model }
  private var workspaceID: UUID? { system.currentWorkspaceID }

  var body: some View {
    VStack(spacing: 10) {
      header
      if showInfo { infoNudge }
      ScrollView {
        VStack(spacing: 0) {
          // Nothing until the engine's first listing (about two seconds after launch), so "No extensions left" never flashes.
          if !model.installed.isEmpty { sections } else if model.isInstalledListCurrent { emptyState }
        }
        .frame(minWidth: 0, maxWidth: .infinity)  // the room beside any scroll bar, whatever the content's own width
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { sectionsWidth = $0 }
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
          system.context.toggleSideView(.extensions)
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
        addMenu
      }
      HStack(spacing: 6) {
        Text("Extensions")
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
      .lineLimit(2)
      .font(.title2.bold())
      .padding(.vertical, 10)
      .padding(.horizontal, 60)
    }
  }

  /// "+": the two ways to add an extension (the bundled Popular page went, 2026-11-19).
  private var addItems: [DewMenuItem] {
    [
      .button("Chrome Web Store", systemImage: "bag.fill") { system.openWebStore() },
      .divider,
      // A developer's option (2026-11-20): here, under the divider, and not on the empty panel.
      .button("Load unpacked…", systemImage: "folder.fill") { system.loadUnpacked() },
    ]
  }

  private var addMenu: some View {
    let items = addItems
    return Menu {
      DewMenuContent(items)
    } label: {
      Image(systemName: "plus.app.fill").font(.title).foregroundColor(.secondary)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.basic)
    .fixedSize()
    .opensMenu(items)
    .dewToolTip("Add extensions")
    .accessibilityLabel("Add extensions")
    .e2eFrame("extensions.add")
  }

  /// Nothing installed: a line and the Chrome Web Store, rather than three empty drop zones. Load unpacked… stays in "+".
  private var emptyState: some View {
    VStack(spacing: 12) {
      Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 30, weight: .semibold)).foregroundColor(.secondary.opacity(0.6))
      Text("No extensions left")
        .font(.body).foregroundColor(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
      ExtensionNavButton(title: "Chrome Web Store", icon: "bag.fill", style: .plainFilled(.information), bloated: true) {
        system.openWebStore()
      }
      .frame(maxWidth: 240)
      .e2eFrame("extensions.empty.webStore")
      if !system.unpackedRecord.entries.isEmpty { unpackedRow.padding(.top, 8) }
    }
    .padding(.horizontal, 10)
    .padding(.top, 30)
    .frame(maxWidth: .infinity)
    .e2eFrame("extensions.empty")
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
    let passwords = model.globallyActive().first { $0.id == pmID }
    let blocker = model.globallyActive().first { $0.id == blockerID && $0.id != pmID }
    let global = model.globallyActive().filter { $0.id != pmID && $0.id != blockerID }
    let inWorkspace = workspaceID.map { model.workspaceOnlyActive(in: $0) } ?? []
    let disabled = model.disabled(in: workspaceID)
    let workspaceLabel = system.workspaceLabel(workspaceID) ?? "this workspace"
    let columns = Self.tileColumns(width: sectionsWidth - 2)  // a grid's width: the sections' less its 1 pt padding

    VStack(alignment: .leading, spacing: 10) {
      if passwords != nil || blocker != nil { defaultsRow(passwords: passwords, blocker: blocker, columns: columns) }

      VStack(alignment: .leading, spacing: 7) {
        ExtensionSectionTitle(title: "Active everywhere", icon: "star.fill", keycaps: hoveredSection == .global ? keycaps(.favoriteExtensionsLauncher) : [], scale: 0.9)
        dropZone(.global, color: .star, isEmpty: global.isEmpty,
                 idleText: "Extensions here are active in all workspaces!", dropText: "Activate for all workspaces!") {
          grid(global, scope: .global, columns: columns)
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
            grid(inWorkspace, scope: .workspace(workspaceID), columns: columns)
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
            grid(disabled, scope: .disabled, columns: columns).saturation(0.2)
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
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
  }

  /// Passwords and the ad blocker on the grids' first two columns (the ad blocker next to Passwords,
  /// not on the last column), each tile a grid tile's size. One above the other only when the grid has one column. A
  /// title a few points wider than its column (the narrowest is 96 pt, the titles about 103) runs over beside it:
  /// Passwords' into the gap after it, the ad blocker's into its own column's left, so the two stay apart.
  @ViewBuilder private func defaultsRow(passwords: ExtensionInfo?, blocker: ExtensionInfo?, columns: (count: Int, width: CGFloat)) -> some View {
    Group {
      if columns.count >= 2 {
        HStack(alignment: .firstTextBaseline, spacing: Self.tileSpacing) {  // the titles' text in line, whatever their icons' heights
          // Each slot is always there (an empty one holds its width), so a lone ad blocker still sits on column 2.
          Group { if let passwords { defaultSection(passwords, isPasswords: true, tileWidth: columns.width) } else { Color.clear.frame(height: 0) } }
            .frame(width: columns.width, alignment: .leading)
          Group { if let blocker { defaultSection(blocker, isPasswords: false, tileWidth: columns.width) } else { Color.clear.frame(height: 0) } }
            .frame(width: columns.width, alignment: .leading)
        }
      } else {
        VStack(alignment: .leading, spacing: 10) {
          if let passwords { defaultSection(passwords, isPasswords: true, tileWidth: columns.width) }
          if let blocker { defaultSection(blocker, isPasswords: false, tileWidth: columns.width) }
        }
      }
    }
    .padding(.leading, 1)  // the grids' own padding, so the tiles line up
  }

  /// Passwords or the ad blocker: its title, and its tile the size of the grids' tiles below (2026-11-20).
  private func defaultSection(_ info: ExtensionInfo, isPasswords: Bool, tileWidth: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      // Whole, over its tile's width: when it's wider, Passwords' runs over to the right and the ad blocker's to the left.
      // If ⌘P's keycaps are ever shown here, they widen the Passwords title by about 48 pt and would overlap the ad
      // blocker's at two columns: leave them out of this title, or stack.
      HStack(spacing: 0) {
        ExtensionSectionTitle(title: isPasswords ? "Passwords" : "Ad blocker", icon: isPasswords ? "key.fill" : "shield.checkerboard",
                              keycaps: isPasswords && hoveredDefault == info.id ? keycaps(.openPasswordManager) : [], scale: 0.9)
          .fixedSize()
        Spacer(minLength: 0)
      }
      .frame(width: tileWidth, alignment: isPasswords ? .leading : .trailing)
      tile(info, scope: .global, draggable: false).frame(width: tileWidth)
    }
    .cmdHover { hoveredDefault = $0 ? info.id : nil }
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

  /// About three tiles a row in the panel's usual width (400 pt), more in a wider one.
  static let tileMinWidth: CGFloat = 96
  static let tileMaxWidth: CGFloat = 140
  static let tileSpacing: CGFloat = 8

  /// The tiles' columns in `width`: as many as fit `tileMinWidth` wide with `tileSpacing` between, sharing the width up
  /// to `tileMaxWidth` each. The grids and the two default tiles all take their width from here, so every tile matches.
  static func tileColumns(width: CGFloat) -> (count: Int, width: CGFloat) {
    guard width > 0 else { return (1, tileMinWidth) }
    let count = max(1, Int((width + tileSpacing) / (tileMinWidth + tileSpacing)))
    let shared = (width - tileSpacing * CGFloat(count - 1)) / CGFloat(count)
    return (count, min(tileMaxWidth, shared).rounded(.down))
  }

  private func grid(_ items: [ExtensionInfo], scope: ExtensionScope, columns: (count: Int, width: CGFloat)) -> some View {
    LazyVGrid(columns: Array(repeating: GridItem(.fixed(columns.width), spacing: Self.tileSpacing, alignment: .top), count: columns.count),
              alignment: .leading, spacing: Self.tileSpacing) {
      ForEach(items) { info in tile(info, scope: scope, draggable: true) }
    }
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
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
        // One height for every glyph, so titles side by side (the key, the shield) line up and so do their tiles.
        IconGlyph(icon: .symbol(icon), color: .secondary, font: .system(.title2), size: nil).scaleEffect(scale).frame(height: 22)
      }
      Text(title).fontWeight(.medium).foregroundColor(.secondary).lineLimit(1)
        .e2eFrame("extension.sectionTitle.\(title)")
      if !keycaps.isEmpty {
        HStack(spacing: 0) {
          ForEach(Array(ShortcutModifiers.menuOrdered(keycaps).enumerated()), id: \.offset) { _, key in KeycapView(token: key, size: 16, style: .primary) }
        }
      }
    }
    // The row's width without a trailing Spacer, whose 8 pt of spacing counted in the title's whole width, so a default's
    // title (`ExtensionsManagerView.defaultsRow`) didn't fit a column its text fits.
    .frame(maxWidth: .infinity, alignment: .leading)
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
      VStack(alignment: .center, spacing: 6) {
        ExtensionIconImage(system: system, id: info.id, size: 30)
          .frame(maxWidth: .infinity)
          .padding(.top, 4)
        Text(info.name).font(.callout).fontWeight(.medium).multilineTextAlignment(.center)
          .lineLimit(2, reservesSpace: true)  // two lines' room in every tile, so all tiles are one height
          .foregroundColor(.primary).fixedSize(horizontal: false, vertical: true)
        if info.needsPermissionApproval {
          // Chrome turned it off until its update's new permissions are accepted: a click opens Dew's prompt.
          Text("Needs your OK").font(.caption).fontWeight(.medium).foregroundColor(.orange)
            .e2eFrame("extension.tile.needsPermissions.\(info.id)")
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, alignment: .top)
      .background(theme.background.highlighted(.low).opacity(hovered ? 0.8 : 0.4))
      .smoothCornerRadius(8)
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
          // In the tile's corner; an unpinned one shows faintly, more so while the tile is hovered.
          Image(systemName: "pin.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(isPinned ? theme.accent.opacity(pinHovered ? 0.7 : 1)
                             : Color.secondary.opacity(pinHovered ? 0.6 : hovered ? 0.3 : 0.12))
            .frame(width: 22, height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.dewPlain)
        .cmdHover { pinHovered = $0 }
        .dewToolTip(isPinned ? "Unpin" : "Pin to left panel")
        .accessibilityLabel(isPinned ? "Unpin \(info.name)" : "Pin \(info.name)")
        .e2eFrame("extension.tile.pin.\(info.id)")
        .padding(3)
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
