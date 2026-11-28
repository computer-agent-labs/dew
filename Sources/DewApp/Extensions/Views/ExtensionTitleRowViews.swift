import Accessibility
import AppKit
import DewCore
import SwiftUI

extension ExtensionsSystem {
  /// The pinned extensions in the main page's title pill, between reload and Copy link (`ExtensionPillLayout`).
  func pillCluster(workspaceID: UUID) -> some View {
    ExtensionPillCluster(system: self, workspaceID: workspaceID)
  }

  /// "Extensions" section of the Workspace Settings popover (the workspace's extensions, each pinned or not).
  func pinnedExtensionsSettings(workspaceID: UUID) -> some View {
    PinnedExtensionsSettingsSection(system: self, workspaceID: workspaceID)
  }
}

/// Pinned icon: 17 pt icon in a 24 pt button (the title pill's), tab-text style, tooltip with the E keycap hint,
/// right-click menu: name / Unpin (Pin for the icon of an open, unpinned extension) / Manage extensions. The icon of the
/// open popup is highlighted and reports its frame: the popup hangs from it.
struct ExtensionIconButton: View {
  /// The title pill's buttons' width.
  static let width: CGFloat = 24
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
    // The row's page's action state: the icon the extension set for it and its badge (Chrome's toolbar button).
    let action = interactive ? system.actionAppearance(info.id, in: workspaceID) : nil
    let badgeText = action?.badgeText ?? ""
    let button = Button { if interactive { system.togglePopup(info.id) } else { onTap?() } } label: {
      ExtensionIconImage(system: system, id: info.id, size: 17, image: action?.icon)
        .padding(.vertical, 6)
        .padding(.horizontal, (Self.width - 17) / 2)
    }
    .buttonStyle(.tabText)
    .background { if isOpen { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.1)) } }
    .frame(width: Self.width)
    .overlay {
      // Over the icon's corner as Chrome's: its middle on the icon's bottom edge, its right end 5 pt past the icon's
      // (a one-character badge's centre 1 pt in), longer badges growing leftward. On the button, not in its label: the
      // tab style clips the label to its rounded 7 pt box, and in the pill's 24 pt button the badge reaches 1.5 pt past
      // its right edge into that corner, which cut its right end off. The icon (17 pt) is centred in the button, so the
      // guides are from the button's centre. They go outside the `if`: the overlay ignores ones set inside a conditional.
      Group {
        if let action, !action.badgeText.isEmpty {
          ExtensionActionBadge(text: action.badgeText, background: action.badgeBackground, foreground: action.badgeTextColor)
            .e2eFrame("extension.badge.\(workspaceID?.uuidString ?? "global").\(info.id)")
        }
      }
      .alignmentGuide(HorizontalAlignment.center) { $0[.trailing] - (17 / 2 + 5) }
      .alignmentGuide(VerticalAlignment.center) { $0[VerticalAlignment.center] - 17 / 2 }
      // VoiceOver reads it as the button's custom content (below), not as an element of its own.
      .accessibilityHidden(true)
    }
    .accessibilityLabel(info.name)
    // For the speed runner outside the app, which reads only ids and a few set values: whether it runs here, in two
    // words. The badge VoiceOver used to read as the value is still read, as the button's custom content.
    .accessibilityValue(interactive ? (isActive ? "active" : "inactive") : "")
    .accessibilityCustomContent(AccessibilityCustomContentKey("Badge"), badgeText.isEmpty ? nil : Text(badgeText), importance: .high)
    .dewToolTip([DewToolTip(Self.toolTip(name: info.name, title: action?.title), shortcut: app.keycaps(.favoriteExtensionsLauncher))],
                side: .below)
    // The active window's icons only (more windows: the popup hangs from the window it opened in).
    .modifier(IconFrameReporter(system: system, id: info.id,
                                enabled: interactive && app.isActiveWindow && workspaceID != nil && workspaceID == system.currentWorkspaceID))
    if interactive {
      // By the extension's id, never its name (the runner's check: how many are known, how many active). Each main
      // window's sidebar draws its own: a runner counts within the active window's element.
      button.accessibilityIdentifier("extension.\(info.id)")
      // Pointer action: extension-menu
        .e2eFrame("extension.pinned.\(workspaceID?.uuidString ?? "global").\(info.id)").contextMenu {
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

extension ExtensionIconButton {
  /// Runs for this workspace's pages: Chrome has it on (`ExtensionInfo.isEnabled`, read live from the model, not
  /// waiting on new permissions) and Dew's scope has it on here (`ExtensionsModel.isActive`, all workspaces or this one).
  var isActive: Bool {
    guard let live = system.model.info(info.id), live.isEnabled, !live.needsPermissionApproval else { return false }
    return system.model.isActive(info.id, in: workspaceID)
  }

  /// The extension's name, or the title it set for the page (setTitle) when that says more, as Chrome's tooltip does.
  static func toolTip(name: String, title: String?) -> String {
    guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != name else { return name }
    return title
  }
}

/// An extension's badge (chrome.action.setBadgeText), drawn like Chrome's: a rounded label over the icon's bottom-right
/// corner, at most four characters and the button's width, in the extension's colours, else a neutral one with the most
/// contrasting text.
struct ExtensionActionBadge: View {
  let text: String
  let background: RGBA?
  let foreground: RGBA?
  @Environment(\.colorScheme) private var colorScheme

  /// Chrome's default (`kColorExtensionIconBadgeBackgroundDefault`, the neutral container colour).
  private var fill: RGBA {
    if let background { return RGBA(r: background.r, g: background.g, b: background.b) }  // drawn opaque, as Chrome does
    return colorScheme == .dark ? RGBA(r: 0x47 / 255, g: 0x47 / 255, b: 0x47 / 255) : RGBA(r: 0xE3 / 255, g: 0xE3 / 255, b: 0xE3 / 255)
  }

  /// The set text colour, else black or white, whichever contrasts more with the badge (`GetColorWithMaxContrast`).
  private var ink: RGBA {
    if let foreground { return foreground }
    return Self.relativeLuminance(fill) > 0.18 ? RGBA(r: 0, g: 0, b: 0) : RGBA(r: 1, g: 1, b: 1)
  }

  /// The pinned button's width.
  static let maxWidth: CGFloat = ExtensionIconButton.width

  static func relativeLuminance(_ c: RGBA) -> Double {
    func channel(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b)
  }

  var body: some View {
    Text(String(text.prefix(4)))
      .font(.system(size: 8.5, weight: .semibold))
      .monospacedDigit()
      .lineLimit(1)
      // Wider text than fits shrinks rather than covering the next extension's icon or losing characters to "…": tighter
      // first, then smaller (four "W"s need about 0.7). Counts up to "999+" fit as they are.
      .allowsTightening(true)
      .minimumScaleFactor(0.6)
      .foregroundStyle(Color(nsColor: ink.nsColor))
      .padding(.horizontal, 2.5)
      // At most the button's width (24 pt): from its right end 5 pt past the icon's, its left end goes at most 1 pt past
      // the button's left edge, 5 pt short of the next icon.
      .frame(minWidth: 12, maxWidth: Self.maxWidth, minHeight: 11)
      .fixedSize()  // as wide as its text: over the icon it's offered only the icon's 17 pt, which cut "1234" off
      .background(RoundedRectangle(cornerRadius: 3.5, style: .continuous).fill(Color(nsColor: fill.nsColor)))
      .allowsHitTesting(false)
  }
}

/// The pill's pinned extensions (`ExtensionPillLayout`): `[ghost] [open, not pinned] [puzzle] [pinned[1]] [pinned[0]]`,
/// 24 pt each as the pill's buttons, the first pinned nearest Copy link.
struct ExtensionPillCluster: View {
  let system: ExtensionsSystem
  let workspaceID: UUID

  var body: some View {
    let model = system.model
    let layout = system.pillLayout(in: workspaceID)
    HStack(spacing: 0) {
      if let ghost = layout.ghost, let info = model.info(ghost) {
        NewExtensionGhost(system: system, info: info, workspaceID: workspaceID)
      }
      if let temporary = layout.temporary, let info = model.info(temporary) {
        ExtensionIconButton(system: system, info: info, workspaceID: workspaceID, isTemporary: true)
          .transition(.opacity)
      }
      if !layout.hidden.isEmpty {
        ExtensionPillOverflowButton(system: system, workspaceID: workspaceID, hidden: layout.hidden)
      }
      ForEach(layout.inline.reversed().compactMap(model.info)) { info in
        ExtensionIconButton(system: system, info: info, workspaceID: workspaceID)
          .transition(.opacity)
      }
    }
    .frame(height: 30)
    .e2eFrame("topbar.extensions")
  }
}

/// The pill's puzzle, in the first pinned place once four or more are pinned: its dropdown holds the pinned ones that
/// don't show, as Workspace Settings' tiles (a click opens one, its badge unpins it), with no title or "+". Their popups
/// hang from it.
struct ExtensionPillOverflowButton: View {
  let system: ExtensionsSystem
  let workspaceID: UUID
  let hidden: [String]
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @State private var showing = false
  /// Its frame, and this puzzle as the reporter (`ExtensionsSystem.reportPuzzleFrame`).
  @State private var frame: CGRect?
  @State private var owner = UUID()

  var body: some View {
    let open = system.openExtensionID(in: workspaceID).map { hidden.contains($0) } ?? false
    let reports = app.isActiveWindow && workspaceID == system.currentWorkspaceID
    Button { showing.toggle() } label: {
      Image(systemName: "puzzlepiece.extension")
        .font(.system(size: 13, weight: .semibold))
        .frame(width: 24, height: 30)
        .contentShape(Rectangle())
    }
    .buttonStyle(.tabIcon)
    .background {
      if showing || open { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.1)).padding(.vertical, 3) }
    }
    .frame(width: 24)
    .accessibilityLabel("More extensions")
    .accessibilityIdentifier("extension.overflow")
    .dewToolTip([DewToolTip("More extensions")])
    .e2eFrame("extension.overflow.\(workspaceID.uuidString)")
    // The popup of one in here hangs from the puzzle (`ExtensionsSystem.popupAnchor`).
    .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { now in
      frame = now
      if reports { system.reportPuzzleFrame(now, owner: owner) }
    }
    // Its window coming to the front: its puzzle is the one popups hang from now.
    .onChange(of: reports) { _, now in if now, let frame { system.reportPuzzleFrame(frame, owner: owner) } }
    .onDisappear { system.reportPuzzleFrame(nil, owner: owner) }
    .dewPopover(isPresented: $showing, arrowEdge: .bottom) {
      HStack(spacing: 8) {
        ForEach(hidden.compactMap(system.model.info)) { info in
          ExtensionSettingsTile(system: system, info: info, workspaceID: workspaceID) { showing = false }
        }
      }
      // Room for the pin badges, which hang past the tiles' corners.
      .padding(.trailing, 5)
      .padding(.bottom, 5)
      .padding(12)
      .background {
        if LiquidGlass.isAvailable { Color.clear.popoverFill(theme.background) } else { GlassPanelSurface(blendingMode: .behindWindow) }
      }
      .inWindowAppearance()
      .e2eFrame("extension.overflow.list")
    }
  }
}

/// Reports a title-row icon's frame in the window (the anchored popup points at it).
private struct IconFrameReporter: ViewModifier {
  let system: ExtensionsSystem
  let id: String
  let enabled: Bool
  /// This icon, as the reporter: going, it clears the frame only if it's still its own (the same extension's icon coming
  /// in its place, as an open one gets pinned, may have reported first).
  @State private var owner = UUID()

  func body(content: Content) -> some View {
    if enabled {
      content
        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { system.reportIconFrame(id, frame: $0, owner: owner) }
        .onDisappear { system.reportIconFrame(id, frame: nil, owner: owner) }
    } else {
      content
    }
  }
}

/// An extension's icon (engine PNG), falling back to `puzzlepiece.extension.fill`. One Chrome turned off until its new
/// permissions are accepted is greyed, with an orange "!" (wherever it shows: pinned, manager, settings); a click on it
/// opens Dew's prompt (`togglePopup`).
struct ExtensionIconImage: View {
  let system: ExtensionsSystem
  let id: String
  let size: CGFloat
  /// The icon the extension set for the page (setIcon), shown instead of its own.
  var image: NSImage?

  var body: some View {
    let needsYou = system.model.info(id)?.needsPermissionApproval == true
    icon
      .grayscale(needsYou ? 0.9 : 0)
      .opacity(needsYou ? 0.6 : 1)
      .overlay(alignment: .bottomTrailing) {
        if needsYou {
          let badge = max(8, (size * 0.5).rounded())
          Image(systemName: "exclamationmark.circle.fill")
            .resizable()
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, Color.orange)
            .frame(width: badge, height: badge)
            .offset(x: badge * 0.3, y: badge * 0.3)
        }
      }
  }

  @ViewBuilder private var icon: some View {
    if let icon = image ?? system.icon(id) {
      Image(nsImage: icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: size, height: size)
    } else {
      Image(systemName: "puzzlepiece.extension.fill").font(.system(size: size * 0.85, weight: .semibold)).frame(width: size, height: size)
    }
  }
}

/// Greyed icon of a just-installed extension anchoring the "New extension!" popover.
struct NewExtensionGhost: View {
  let system: ExtensionsSystem
  let info: ExtensionInfo
  let workspaceID: UUID
  @Environment(AppState.self) private var app
  @State private var presented = false
  private var front: PanelKeyboard.FrontApp { .shared }
  /// It shows once the top bar is on screen (installed while a floating one is hidden, it waits rather than open from off
  /// the window).
  private var topBarShown: Bool { app.layout.currentShowTopBar }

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
      // Its click pins and opens the extension, the popover closing as it does.
      .dewPopover(isPresented: Binding(get: { presented && topBarShown }, set: { presented = $0 }), arrowEdge: .bottom,
                  anchorClickPassesThrough: true) {
        // under the title pill
        NewExtensionPopover(system: system, info: info, workspaceID: workspaceID) { presented = false }
      }
      // Not while Dew is behind another app: it would take the person's keyboard there (`PanelKeyboard`). It waits, and
      // greets them when they come back to Dew.
      .task(id: [topBarShown, front.isFront]) {
        guard topBarShown, front.isFront, !presented else { return }
        try? await Task.sleep(nanoseconds: 400_000_000)
        if !Task.isCancelled, front.isFront { presented = true }
      }
      .onChange(of: presented) { _, shown in
        if !shown {
          system.model.dismissNewExtension()
          releaseTopBar()
        }
      }
      // Pinned or gone some other way (Workspace Settings' badge, an uninstall): the top bar is free to hide again.
      .onDisappear { releaseTopBar() }
  }

  /// Lets go of this window's top bar only (another window's prompt may hold its own).
  private func releaseTopBar() {
    if app.layout.showingExtensionPrompt { withAppAnimation(.fastSnap) { app.layout.showingExtensionPrompt = false } }
  }
}

/// "New extension!" + name + icon, [📌 Pin to top bar] (old pin popover).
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
          Text(info.name).font(.caption2).foregroundColor(.secondary).lineLimit(1)
            .dewToolTipReveal(info.name, font: .caption2)
        }
        Spacer()
        ExtensionIconImage(system: system, id: info.id, size: 28)
      }
      ExtensionNavButton(title: "Pin to top bar", icon: "pin.fill", style: .mainAlt) {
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

/// Workspace Settings popover section: the workspace's extensions as tiles (2026-11-10). A click on a tile
/// opens the extension (its popup, from the top bar); the badge at its bottom-right corner pins it to the top bar or
/// unpins it; "+" adds one: another installed extension to this workspace, the Chrome Web Store, or the manager.
struct PinnedExtensionsSettingsSection: View {
  let system: ExtensionsSystem
  let workspaceID: UUID

  static let tile = CGSize(width: 48, height: 32)

  var body: some View {
    let active = system.model.activeExtensions(in: workspaceID).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    VStack(alignment: .leading, spacing: 8) {
      Text("Extensions").font(.headline).fontWeight(.medium)
      // Only once the engine has listed them: before its first listing after launch the list is empty, and "No
      // extensions are on…" showed until it came, then went, the popover shrinking 24 pt.
      if active.isEmpty && system.model.isInstalledListCurrent {
        // Installed but none on here: not "none installed".
        Text(system.model.installed.isEmpty ? "You have no extensions installed." : "No extensions are on in this workspace.")
          .foregroundColor(.secondary)
      }
      // As tall as its tiles (a scroll view's room left the popover half empty); past three rows of
      // tiles it scrolls, three rows high.
      if active.count + 1 > Self.perRow * 3 {
        ScrollView { grid(active) }.frame(height: Self.scrollHeight)
      } else {
        grid(active)
      }
    }
  }

  /// Tiles a row in the popover's 280 pt: 48 pt and 8 apart.
  static let perRow = 5
  static let scrollHeight = 3 * tile.height + 2 * 10 + 5

  private func grid(_ active: [ExtensionInfo]) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tile.width), spacing: 8)], alignment: .leading, spacing: 10) {
      ForEach(active) { info in
        ExtensionSettingsTile(system: system, info: info, workspaceID: workspaceID)
      }
      AddExtensionTile(system: system, workspaceID: workspaceID)
    }
    // Room for the pin badges, which hang past the tiles' corners.
    .padding(.trailing, 5)
    .padding(.bottom, 5)
  }
}

/// One extension of the workspace: a click opens it; its badge pins or unpins it.
private struct ExtensionSettingsTile: View {
  let system: ExtensionsSystem
  let info: ExtensionInfo
  let workspaceID: UUID
  /// Closes what the tile is in before the extension opens (the pill's puzzle dropdown); nil: Workspace Settings.
  var onOpen: (() -> Void)?
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @State private var hovered = false

  var body: some View {
    let pinned = system.model.isPinned(info.id, in: workspaceID)
    Button { open() } label: {
      ExtensionIconImage(system: system, id: info.id, size: 18)
        .frame(width: PinnedExtensionsSettingsSection.tile.width, height: PinnedExtensionsSettingsSection.tile.height)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovered ? 0.1 : 0.06)))
        .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .dewPointerStyle(.link)
    .dewToolTip([DewToolTip(info.name)])
    .accessibilityLabel(info.name)
    .accessibilityHint("Opens the extension")
    .e2eFrame("workspaceSettings.extension.\(info.id)")
    .overlay(alignment: .bottomTrailing) {
      Button { system.model.setPinned(info.id, in: workspaceID, pinned: !pinned) } label: {
        Image(systemName: pinned ? "pin.fill" : "pin")
          .font(.system(size: 7.5, weight: .bold))
          .foregroundStyle(pinned ? theme.background : Color.primary.opacity(0.55))
          .frame(width: 15, height: 15)
          .background {
            Circle().fill(pinned ? theme.accent : theme.background)
              .overlay { if !pinned { Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1) } }
          }
          .contentShape(Circle())
      }
      .buttonStyle(.dewPlain)
      .dewPointerStyle(.link)
      .offset(x: 5, y: 5)
      .accessibilityLabel(pinned ? "Unpin \(info.name)" : "Pin \(info.name)")
      .accessibilityAddTraits(pinned ? .isSelected : [])
      .e2eFrame("workspaceSettings.extensionPin.\(info.id)")
    }
  }

  /// The settings close first: the extension's popup hangs from the top bar, under them.
  private func open() {
    if let onOpen { onOpen() } else { app.library.workspace(withID: workspaceID)?.liveState.editingAttribute = nil }
    let id = info.id
    Task { @MainActor in system.togglePopup(id) }
  }
}

/// "+": another installed extension added to this workspace, more from the Chrome Web Store, or the manager.
private struct AddExtensionTile: View {
  let system: ExtensionsSystem
  let workspaceID: UUID
  @Environment(AppState.self) private var app
  @State private var hovered = false

  private var menuItems: [DewMenuItem] {
    var items: [DewMenuItem] = []
    let others = system.model.disabled(in: workspaceID)
    if !others.isEmpty {
      items.append(.section("Add to this workspace", others.map { info in
        .button(info.name, image: system.icon(info.id)?.resized(to: 17)) {
          system.model.enableInWorkspace(info.id, workspace: workspaceID)
          // Chrome's on/off follows, as from the manager (for the workspace in front; these settings may be another's):
          // added to the workspace in front, it runs in its pages now, not after the next workspace switch.
          Task { await system.model.syncChromeEnabledState(for: system.currentWorkspaceID) }
        }
      }))
      items.append(.divider)
    }
    items.append(.button("Find extensions…", systemImage: "magnifyingglass") {
      app.library.workspace(withID: workspaceID)?.liveState.editingAttribute = nil
      app.createTab(url: URL(string: "https://chromewebstore.google.com")!, options: TabOpenOptions(workspaceID: workspaceID))
    })
    items.append(.button("Manage extensions", systemImage: "puzzlepiece.extension") {
      app.library.workspace(withID: workspaceID)?.liveState.editingAttribute = nil
      system.toggleManager()
    })
    return items
  }

  var body: some View {
    let items = menuItems
    Menu {
      DewMenuContent(items)
    } label: {
      Image(systemName: "plus")
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(Color.primary.opacity(0.75))
        .frame(width: PinnedExtensionsSettingsSection.tile.width, height: PinnedExtensionsSettingsSection.tile.height)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hovered ? 0.1 : 0.06)))
        .contentShape(Rectangle())
    }
    .menuStyle(.button)
    .menuIndicator(.hidden)
    // `.plain`, not `.dewPlain`: a button-style Menu takes only a ButtonStyle, and `.dewPlain` (a primitive style) left
    // it drawing its default bezel around the tile. The pointing hand is the `dewPointerStyle` below. `make lint` keeps it.
    .buttonStyle(.plain)
    .fixedSize()
    .opensMenu(items)
    // Pointer action: none — the hover look
    .onHover { hovered = $0 }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .dewPointerStyle(.link)
    .accessibilityLabel("Add extensions")
    .e2eFrame("workspaceSettings.addExtension")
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
    .buttonStyle(.dewPlain)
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
