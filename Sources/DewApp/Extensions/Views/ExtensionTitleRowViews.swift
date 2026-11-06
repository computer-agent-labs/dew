import AppKit
import DewCore
import SwiftUI

extension ExtensionsSystem {
  /// Pinned extensions of a workspace title row (above the first page): `[⋮ menu] [pinned[2]] [pinned[1]] [pinned[0]]
  /// [new-extension ghost]`. The ⋮ menu shows when the row is narrow or more than three extensions are pinned.
  func titleRowCluster(workspaceID: UUID, rowWidth: CGFloat, rowHovered: Bool) -> some View {
    ExtensionTitleRowCluster(system: self, workspaceID: workspaceID, rowWidth: rowWidth, rowHovered: rowHovered)
  }

  /// "Pinned Extensions" section of the Workspace Settings popover.
  func pinnedExtensionsSettings(workspaceID: UUID) -> some View {
    PinnedExtensionsSettingsSection(system: self, workspaceID: workspaceID)
  }
}

/// Old `WorkspaceTitleView` right cluster, without the gear (the workspace title opens Workspace Settings now).
struct ExtensionTitleRowCluster: View {
  let system: ExtensionsSystem
  let workspaceID: UUID
  let rowWidth: CGFloat
  let rowHovered: Bool

  var body: some View {
    let model = system.model
    let pinned = model.pinnedExtensions(in: workspaceID)
    let layout = ExtensionTitleRowLayout.make(rowWidth: Double(rowWidth), pinnedCount: pinned.count)
    let inline = Array(pinned.prefix(layout.inlineCount))
    // The open popup hangs from its icon: an extension that isn't pinned (or is in the ⋮ menu) shows here while open,
    // left of the pinned ones so they don't move. It isn't saved as pinned.
    let openID = system.openExtensionID(in: workspaceID)
    let temporary = openID.flatMap { id in inline.contains { $0.id == id } ? nil : model.info(id) }
    let newID = model.newlyInstalledID
    let showGhost = newID != nil && newID != temporary?.id && workspaceID == system.currentWorkspaceID
      && !model.isPinned(newID!, in: workspaceID)
    HStack(spacing: 0) {
      if layout.showsMenu {
        ExtensionOverflowMenu(system: system, workspaceID: workspaceID,
                              extensions: pinned.dropFirst(layout.inlineCount).filter { $0.id != temporary?.id },
                              visible: rowHovered || layout.inlineCount == 0)
      }
      if let temporary {
        ExtensionIconButton(system: system, info: temporary, workspaceID: workspaceID, isTemporary: !model.isPinned(temporary.id, in: workspaceID))
          .transition(.opacity)
      }
      ForEach(Array(inline.reversed())) { info in
        ExtensionIconButton(system: system, info: info, workspaceID: workspaceID)
          .transition(.opacity)
      }
      if showGhost, let newID, let info = model.info(newID) {
        NewExtensionGhost(system: system, info: info, workspaceID: workspaceID)
      }
    }
    .padding(.vertical, 3)
    .padding(.horizontal, 4)
    .padding(.horizontal, -4)
  }
}

/// Pinned icon: 17 pt icon in a 29 pt button, tab-text style, tooltip with the E keycap hint,
/// right-click menu: name / Unpin (Pin for the icon of an open, unpinned extension) / Manage extensions. The icon of the
/// open popup is highlighted and reports its frame: the popup hangs from it.
struct ExtensionIconButton: View {
  let system: ExtensionsSystem
  let info: ExtensionInfo
  let workspaceID: UUID?
  var interactive = true
  /// Shown only while its popup is open (not pinned).
  var isTemporary = false
  /// A click on a non-interactive icon (the "New extension!" ghost).
  var onTap: (() -> Void)?
  @Environment(AppState.self) private var app

  var body: some View {
    let isOpen = interactive && workspaceID.flatMap(system.openExtensionID(in:)) == info.id
    let button = Button { if interactive { system.togglePopup(info.id) } else { onTap?() } } label: {
      ExtensionIconImage(system: system, id: info.id, size: 17).padding(6)
    }
    .buttonStyle(.tabText)
    .background { if isOpen { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.1)) } }
    .frame(width: 29)
    .accessibilityLabel(info.name)
    .topBarToolTip([TopBarToolTip(info.name, shortcut: app.keycaps(.favoriteExtensionsLauncher))])
    // The active window's icons only (more windows: the popup hangs from the window it opened in).
    .modifier(IconFrameReporter(system: system, id: info.id,
                                enabled: interactive && app.isActiveWindow && workspaceID != nil && workspaceID == system.currentWorkspaceID))
    if interactive {
      button.e2eFrame("extension.pinned.\(workspaceID?.uuidString ?? "global").\(info.id)").contextMenu {
        Button {} label: {
          if let icon = system.icon(info.id) { Image(nsImage: icon.resized(to: 16)) }
          Text(info.name)
        }
        .disabled(true)
        if isTemporary {
          Button { system.model.setPinned(info.id, in: workspaceID, pinned: true) } label: { Label("Pin", systemImage: "pin") }
        } else {
          Button { system.model.setPinned(info.id, in: workspaceID, pinned: false) } label: { Label("Unpin", systemImage: "pin.slash") }
        }
        Divider()
        Button { system.toggleManager() } label: { Label("Manage extensions", systemImage: "puzzlepiece.extension") }
      }
    } else {
      button
    }
  }
}

/// Reports a title-row icon's frame in the window (the anchored popup points at it).
private struct IconFrameReporter: ViewModifier {
  let system: ExtensionsSystem
  let id: String
  let enabled: Bool

  func body(content: Content) -> some View {
    if enabled {
      content
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { system.reportIconFrame(id, frame: $0) }
        .onDisappear { system.reportIconFrame(id, frame: nil) }
    } else {
      content
    }
  }
}

/// An extension's icon (engine PNG), falling back to `puzzlepiece.extension.fill`.
struct ExtensionIconImage: View {
  let system: ExtensionsSystem
  let id: String
  let size: CGFloat

  var body: some View {
    if let icon = system.icon(id) {
      Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: size, height: size)
    } else {
      Image(systemName: "puzzlepiece.extension.fill").font(.system(size: size * 0.85, weight: .semibold)).frame(width: size, height: size)
    }
  }
}

/// Vertical "⋯" menu (old overflow `Menu`): overflow extensions, divider, Workspace Settings.
struct ExtensionOverflowMenu: View {
  let system: ExtensionsSystem
  let workspaceID: UUID
  let extensions: [ExtensionInfo]
  let visible: Bool

  private var menuItems: [DewMenuItem] {
    var items: [DewMenuItem] = extensions.map { info in
      .button(info.name, image: system.icon(info.id)?.resized(to: 17)) { system.togglePopup(info.id) }
    }
    if !extensions.isEmpty { items.append(.divider) }
    items.append(.button("Workspace Settings", systemImage: "gearshape.fill") { system.openWorkspaceSettings(workspaceID) })
    return items
  }

  var body: some View {
    let items = menuItems
    Menu {
      DewMenuContent(items)
    } label: {
      Image(systemName: "ellipsis").rotationEffect(.degrees(-90)).padding(6)
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    .buttonStyle(.tabIcon)
    .fixedSize()
    .opensMenu(items)
    .accessibilityLabel("More extensions")
    .opacity(visible ? 1 : 0)
    .animationWrapper(.slowSmooth, value: visible)
    .e2eFrame("extension.menu.\(workspaceID.uuidString)")
  }
}

/// Greyed icon of a just-installed extension anchoring the "New extension!" popover.
struct NewExtensionGhost: View {
  let system: ExtensionsSystem
  let info: ExtensionInfo
  let workspaceID: UUID
  @State private var presented = false
  /// It shows once the sidebar is on screen (installed while it's hidden, it waits rather than open past its edge).
  @Environment(\.sidebarShown) private var sidebarShown

  var body: some View {
    // A click pins it and opens its popup: it looks pinned already, and a click did nothing (2026-11-04).
    ExtensionIconButton(system: system, info: info, workspaceID: workspaceID, interactive: false) {
      presented = false
      system.model.setPinned(info.id, in: workspaceID, pinned: true)
      system.model.dismissNewExtension()
      system.togglePopup(info.id)
    }
      .e2eFrame("extension.newGhost.\(workspaceID.uuidString).\(info.id)")
      .grayscale(0.8)
      .opacity(0.5)
      .popover(isPresented: Binding(get: { presented && sidebarShown }, set: { presented = $0 }), arrowEdge: .trailing) {
        // beside the title row, like Workspace Settings
        NewExtensionPopover(system: system, info: info, workspaceID: workspaceID) { presented = false }
      }
      .task(id: sidebarShown) {
        guard sidebarShown, !presented else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        if !Task.isCancelled { presented = true }
      }
      .onChange(of: presented) { _, shown in if !shown { system.model.dismissNewExtension() } }
  }
}

/// "New extension!" + name + icon, [📌 Pin to left panel] (old pin popover).
struct NewExtensionPopover: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem
  let info: ExtensionInfo
  let workspaceID: UUID
  let dismiss: () -> Void

  var body: some View {
    VStack(spacing: 10) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 2) {
          Text("New extension!").font(.system(size: 14, weight: .bold))
          Text(info.name).font(.caption2).foregroundColor(.secondary).lineLimit(1).help(info.name)
        }
        Spacer()
        ExtensionIconImage(system: system, id: info.id, size: 28)
      }
      ExtensionNavButton(title: "Pin to left panel", icon: "pin.fill", style: .mainAlt) {
        system.model.setPinned(info.id, in: workspaceID, pinned: true)
        system.model.dismissNewExtension()
        dismiss()
      }
    }
    .padding(.horizontal, 15)
    .padding(.vertical, 17)
    .frame(width: 220)
    .background {
      // The popover is Liquid Glass itself from macOS 26, frosted like the other popovers (2026-10-29); a blur behind
      // the window before.
      if LiquidGlass.isAvailable { Color.clear.popoverFill(theme.background) } else { GlassPanelSurface(blendingMode: .behindWindow) }
    }
  }
}

/// Workspace Settings popover section (old "Pinned Extensions" grid).
struct PinnedExtensionsSettingsSection: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: ExtensionsSystem
  let workspaceID: UUID

  var body: some View {
    let active = system.model.activeExtensions(in: workspaceID).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    VStack(alignment: .leading, spacing: 8) {
      Text("Pinned Extensions").font(.headline).fontWeight(.medium)
      // Installed but none on here: not "none installed".
      Text(active.isEmpty
           ? (system.model.installed.isEmpty ? "You have no extensions installed." : "No extensions are on in this workspace.")
           : "Select an extension to pin to this workspace:")
        .foregroundColor(.secondary)
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 29), spacing: 4)], alignment: .leading, spacing: 4) {
          ForEach(active) { info in
            let pinned = system.model.isPinned(info.id, in: workspaceID)
            Button { system.model.setPinned(info.id, in: workspaceID, pinned: !pinned) } label: {
              ExtensionIconImage(system: system, id: info.id, size: 17).padding(6)
            }
            .buttonStyle(.plain)
            .opacity(pinned ? 1 : 0.5)
            .saturation(pinned ? 1 : 0.5)
            .background(theme.accent.opacity(pinned ? 0.3 : 0).smoothCornerRadius(5))
            .help(info.name)
            .accessibilityLabel(info.name)
            .accessibilityAddTraits(pinned ? .isSelected : [])
          }
        }
      }
      .frame(maxHeight: 100)
      ExtensionNavButton(title: "Manage all extensions", style: .cancel) { system.toggleManager() }
    }
  }
}

/// Old `NavigationButton` (main / mainAlt / cancel / plainFilled), kept local to the extensions UI.
struct ExtensionNavButton: View {
  enum Style { case main, mainAlt, cancel, plainFilled(Color), hollow(Color) }
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let title: String
  var icon: String?
  let style: Style
  var bloated = false
  let action: () -> Void
  @State private var hovered = false

  private var background: Color {
    switch style {
    case .main: return theme.accent.highlighted(hovered ? .low : nil)
    case .mainAlt: return theme.accentAlt.highlighted(hovered ? .low : nil)
    case .cancel: return theme.background.highlighted(.low).highlighted(hovered ? .low : nil)
    case .plainFilled(let color): return color.highlighted(hovered ? .low : nil)
    case .hollow: return .clear
    }
  }

  private var foreground: Color {
    switch style {
    case .main, .mainAlt, .plainFilled: return theme.background
    case .cancel: return .secondary
    case .hollow(let color): return color
    }
  }

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let icon { Image(systemName: icon) }
        Text(title).lineLimit(1)
      }
      .font(.system(size: bloated ? 12 : 13, weight: .semibold))
      .foregroundColor(foreground)
      .frame(maxWidth: .infinity)
      .padding(bloated ? 10 : 8)
      .background(background)
      .overlay {
        if case .hollow(let color) = style {
          RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(color, lineWidth: 1.5)
        }
      }
      .smoothCornerRadius(7)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .cmdHover { hovered = $0 }
  }
}

extension NSImage {
  func resized(to side: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
      self.draw(in: rect)
      return true
    }
    return image
  }
}
