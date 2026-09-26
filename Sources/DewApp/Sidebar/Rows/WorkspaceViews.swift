import AppKit
import DewCore
import SwiftUI

/// Workspace tile (`WorkspaceRow.swift`): 38×38 r10 continuous tile (selected / drop target →
/// accentComplement@0.25; else background.highlighted(.low) shown on hover only;
/// not animated), 24 pt icon (18 pt glyph), unread dot, ⌘ number hint.
struct WorkspaceTileView: View {
  let workspace: Workspace
  let isSelected: Bool
  let isDropTarget: Bool
  let isDragPlaceholder: Bool
  /// ⌘-hold number hint (1…9) or nil.
  let number: Int?
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var isHovered = false

  private var hovered: Bool { isHovered && !app.sidebar.isDragging }

  private var backgroundColor: Color {
    if isSelected || isDropTarget || isDragPlaceholder {
      return palette.accentComplement.opacity(0.25)
    }
    return palette.background.highlighted(.low)
  }

  private var icon: WorkspaceIcon { workspace.workspaceIcon }

  var body: some View {
    ZStack {
      ZStack(alignment: .topTrailing) {
        ZStack(alignment: .center) {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(backgroundColor)
            .opacity(isSelected || isDropTarget || hovered ? 1 : 0)
            .transaction { $0.animation = nil }
            .frame(width: 38, height: 38)
            .shadow(color: workspace.showBadge ? palette.accent.opacity(0.5) : .clear, radius: 4)
          ZStack(alignment: .bottomTrailing) {
            SidebarIconView(icon: icon,
                            color: nil,
                            font: .system(size: 18).weight(.medium),
                            size: 24, ignoreSizeForIcons: true)
              .smoothCornerRadius(icon.isIconLike ? 0 : 5)
              .frame(width: 38, height: 38)
              .animationWrapper(.slowSmooth, value: hovered || isSelected)
            if let number, number <= 9 {
              ZStack {
                Image(systemName: "circle.fill").font(.system(size: 15)).foregroundColor(Color.staticBackground.highlighted(.low))
                Image(systemName: "\(number).circle.fill").font(.system(size: 14)).foregroundColor(.primary)
              }
              .padding(.bottom, 1)
              .padding(.trailing, 1)
              .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
          }
        }
        if workspace.showBadge && !isSelected {
          Circle()
            .fill(palette.accent)
            .frame(width: 8, height: 8)
            .padding([.top, .trailing], -2)
            .shadow(color: Color.secondary.opacity(0.5), radius: 2, x: -1, y: 1)
        }
      }
      .opacity(isDragPlaceholder ? 0 : 1)
      if isDragPlaceholder {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .fill(backgroundColor.opacity(0.4))
          .allowsHitTesting(false)
      }
    }
    .onHover { isHovered = $0 }
    .onChange(of: isHovered) { _, h in if h { app.sidebar.hoveredWorkspaceID = workspace.id } }
    .accessibilityIdentifier("workspaceTile.\(workspace.id.uuidString)")
  }
}

/// "+" create-workspace button (`WorkspaceListCreateButton` + `WorkspaceListButton`): 38 pt r10 background.low
/// (opacity 1 on hover / tab-drop hover, 0.5 when there are no workspaces, else 0), `plus` .title small
/// (semibold + accentComplement when highlighted), pulsing when there are no workspaces.
struct WorkspaceCreateButtonView: View {
  let isHighlighted: Bool
  let hasWorkspaces: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    let showHover = (hovering && !app.sidebar.isDragging) || isHighlighted
    let pulse = !hasWorkspaces
    ZStack {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .foregroundColor(palette.background.highlighted(.low))
        .frame(width: 38, height: 38)
        .opacity(showHover ? 1 : (pulse ? 0.5 : 0))
      Image(systemName: "plus")
        .font(.title.weight(pulse ? .semibold : .medium))
        .foregroundColor(pulse ? palette.accentComplement : .secondary)
        .opacity(showHover || pulse ? 1 : 0.5)
        .imageScale(.small)
        .padding(12)
    }
    .smoothCornerRadius(10)
    .onHover { hovering = $0 }
    .pulsing(pulse)
    .accessibilityIdentifier("workspace.create")
  }
}

/// Workspace title header (`TabList/WorkspaceTitle/WorkspaceTitleView.swift`): title button → inline
/// rename (Save / Cancel / Surprise me / Delete), icon button → icon editor popover, gear → settings popover, then the
/// extensions slot (pinned extensions are the `ExtensionsSystem`'s: `ExtensionsTitleRowSlot`).
struct WorkspaceTitleView: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var newTitle = ""
  @State private var hoveringArea = false
  @State private var width: CGFloat = 250

  private var editing: WorkspaceLiveState.EditingAttribute? { workspace.liveState.editingAttribute }
  private var isSmall: Bool { width < 220 }

  var body: some View {
    HStack(spacing: 0) {
      HStack(spacing: 0) {
        titleAndIcon
        Spacer(minLength: 0)
      }
      if editing != .title && editing != .icon {
        HStack(spacing: 0) {
          settingsButton
          ExtensionsTitleRowSlot(workspace: workspace, compact: isSmall)
        }
        .padding(.vertical, 3)
      }
    }
    .padding(.vertical, 1)
    .frame(height: Metrics.workspaceTitleHeight)
    .contentShape(Rectangle())
    .popover(isPresented: binding(for: .icon), arrowEdge: .trailing) {
      WorkspaceIconEditor(workspace: workspace)
        .frame(width: 300, height: 280)
        .background(palette.background.padding(-60))
        .onAppear { app.layout.showingLeftPanelPopover = true }
        .onDisappear { app.layout.showingLeftPanelPopover = false }
    }
    .popover(isPresented: binding(for: .settings), arrowEdge: .trailing) {
      WorkspaceSettingsPopover(workspace: workspace)
        .background(palette.background.padding(-60))
        .onAppear { app.layout.showingLeftPanelPopover = true }
        .onDisappear { app.layout.showingLeftPanelPopover = false }
    }
    .contextMenu { WorkspaceContextMenuContent(workspace: workspace) }
    .animationWrapper(.interactiveSpring(), value: editing)
    .onHover { hoveringArea = $0 }
    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width = $0 }
    .onChange(of: editing) { _, new in if new == .title { newTitle = workspace.title ?? "" } }
    .onAppear { if editing == .title { newTitle = workspace.title ?? "" } }
  }

  private func binding(for attribute: WorkspaceLiveState.EditingAttribute) -> Binding<Bool> {
    Binding(get: { workspace.liveState.editingAttribute == attribute },
            set: { workspace.liveState.editingAttribute = $0 ? attribute : (workspace.liveState.editingAttribute == attribute ? nil : workspace.liveState.editingAttribute) })
  }

  private var titleAndIcon: some View {
    HStack(spacing: 0) {
      if editing == .title {
        renameField
      } else {
        titleButton.layoutPriority(1)
        Rectangle().fill(Color.clear).frame(maxWidth: editing == .icon ? .infinity : 0)
        iconButton.layoutPriority(2)
      }
    }
    .font(.title2)
    .frame(maxWidth: .infinity, alignment: .leading)
    .animationWrapper(.slowSmooth, value: editing == .icon)
  }

  private var titleButton: some View {
    Button { workspace.liveState.editingAttribute = .title } label: {
      Text(workspace.displayTitle)
        .foregroundColor(Color.primary.opacity(0.8))
        .fontWeight(.medium)
        .kerning(0.1)
        .lineLimit(1)
        .minimumScaleFactor(0.75)
        .font(.title2)
        .frame(maxHeight: .infinity, alignment: .leading)
    }
    .buttonStyle(.standard(color: .primary.opacity(0), hoveredColor: .primary.opacity(0.08), pressedColor: .primary.opacity(0.05),
                           radius: 10, scaleAmount: nil, scaleStyle: .content, horizontalPadding: 6, verticalPadding: 5))
    .help("Rename Workspace ⌥W")
    .padding(.leading, 4)
    .accessibilityIdentifier("workspaceTitle.rename")
  }

  private var showCancel: Bool { newTitle.trimmingCharacters(in: .whitespaces).isEmpty }
  private var showSurpriseMe: Bool { showCancel && workspace.title?.trimmingCharacters(in: .whitespaces).isEmpty != false }
  private var showDelete: Bool { showCancel && !showSurpriseMe && workspace.tabs.isEmpty }

  private var renameField: some View {
    HStack(spacing: 5) {
      SidebarTextField(placeholder: "Enter title…", text: $newTitle,
                       font: .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .title2).pointSize, weight: .medium), kerning: 0.1,
                       accent: NSColor(palette.accent), onSubmit: mainAction, onCancel: exitAction)
      SaveFromTextFieldButton(showCancelButton: showCancel, surpriseMe: showSurpriseMe, allowDelete: showDelete, action: mainAction)
    }
    .padding(.leading, 10)
    .padding(.trailing, 5)
    .frame(maxHeight: .infinity)
    .background(palette.background.highlighted(.low))
    .cornerRadius(10)
  }

  private func mainAction() {
    if showDelete {
      workspace.liveState.editingAttribute = nil
      app.actions.deleteWorkspace(workspace)
      return
    }
    var icon: String?
    if showSurpriseMe {
      let pick = RandomWorkspaceNames.all.randomElement() ?? ("…", "circle.fill")
      newTitle = pick.title
      icon = pick.icon
    } else if showCancel {
      workspace.liveState.editingAttribute = nil
      newTitle = workspace.title ?? ""
      return
    }
    app.actions.editWorkspace(workspace, title: newTitle, icon: icon ?? workspace.icon ?? "")
    workspace.liveState.editingAttribute = nil
  }

  private func exitAction() {
    workspace.liveState.editingAttribute = nil
    if workspace.title?.isEmpty != false { app.actions.deleteWorkspace(workspace, undoable: false) }
  }

  private var iconButton: some View {
    Button {
      DispatchQueue.main.async { workspace.liveState.editingAttribute = editing == .icon ? nil : .icon }
    } label: {
      SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 20), size: Metrics.workspaceTitleHeight - 10, ignoreSizeForIcons: true)
        .smoothCornerRadius(5)
        .frame(width: Metrics.workspaceTitleHeight, height: Metrics.workspaceTitleHeight)
    }
    .buttonStyle(.standard(color: .primary.opacity(editing == .icon ? 0.08 : 0), hoveredColor: .primary.opacity(0.08),
                           pressedColor: .primary.opacity(0.05), radius: 10, horizontalPadding: 0, verticalPadding: 0))
    .help("Change Icon")
    .accessibilityIdentifier("workspaceTitle.icon")
  }

  private var settingsButton: some View {
    Button { workspace.liveState.editingAttribute = .settings } label: {
      Image(systemName: "gearshape.fill")
        .font(.title3)
        .frame(width: 30, height: 30)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .tabActionStyle(.text)
    .padding(.trailing, 2)
    .opacity(editing == .settings || hoveringArea ? 1 : 0)
    .animationWrapper(.slowSmooth, value: hoveringArea)
    .help("Workspace Settings")
    .accessibilityIdentifier("workspaceTitle.settings")
  }
}

/// Workspace settings popover (`WorkspaceSettingsPopover.swift`, 310 wide): header, Separate Profiles / Incognito
/// toggles (edits THIS workspace — fixes the old bug that edited `currentWorkspace`), then the extensions slot.
struct WorkspaceSettingsPopover: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        SidebarIconView(icon: workspace.workspaceIcon, font: .system(size: 18), size: 22, ignoreSizeForIcons: true)
        Text("Settings for \(workspace.displayTitle)").font(.headline).lineLimit(1)
        Spacer()
      }
      Text("Preferences").font(.subheadline.weight(.medium)).foregroundColor(.secondary)
      toggle("Separate Profiles", help: "Pages in this workspace get their own cookies, logins and storage.",
             isOn: Binding(get: { workspace.separateCookies }, set: { app.actions.editWorkspace(workspace, separateCookies: $0, userInitiated: false) }))
        .disabled(workspace.isPrivate)
      toggle("Incognito", help: "Nothing from this workspace is saved on disk (history, cookies, storage).",
             isOn: Binding(get: { workspace.isPrivate }, set: { app.actions.editWorkspace(workspace, isPrivate: $0, userInitiated: false) }))
      ExtensionsSettingsSlot(workspace: workspace)
    }
    .padding(15)
    .frame(width: 310)
  }

  private func toggle(_ title: String, help: String, isOn: Binding<Bool>) -> some View {
    HStack {
      Text(title).fontWeight(.medium).foregroundColor(isOn.wrappedValue ? .primary : .secondary)
      Image(systemName: "questionmark.circle.fill").foregroundColor(.secondary.opacity(0.5)).help(help)
      Spacer()
      Toggle("", isOn: isOn).toggleStyle(.switch).tint(palette.accent).scaleEffect(0.8, anchor: .trailing).labelsHidden()
    }
  }
}

/// Workspace icon editor (`WorkspaceIconEditor.swift` / `IconPicker.swift`, 300×280): Emojis | Icons | Custom tabs,
/// search field, 7-column grid (33 pt, cells 35×35 r8, hover accent@0.2, selection accent@0.5); picking applies live.
struct WorkspaceIconEditor: View {
  let workspace: Workspace
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var tab = 0
  @State private var query = ""
  @State private var linkText = ""
  @Namespace private var ns

  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 0) {
        ForEach(Array(["Emojis", "Icons", "Custom"].enumerated()), id: \.offset) { i, title in
          Button { tab = i } label: {
            Text(title)
              .font(.headline.weight(.medium))
              .foregroundColor(tab == i ? palette.accent : .secondary)
              .frame(maxWidth: .infinity, minHeight: 30)
              .background {
                if tab == i { RoundedRectangle(cornerRadius: 5).fill(palette.accent.opacity(0.1)).matchedGeometryEffect(id: "tab", in: ns) }
              }
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
      .animation(.interactiveSpring(), value: tab)
      if tab < 2 {
        HStack(spacing: 5) {
          Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundColor(.secondary)
          TextField("Search emojis by keyword", text: $query).textFieldStyle(.plain)
          if !query.isEmpty {
            Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundColor(.secondary) }.buttonStyle(.plain)
          }
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 5).fill(palette.background.highlighted(.low)))
        ScrollView {
          LazyVGrid(columns: Array(repeating: GridItem(.fixed(33), spacing: 1), count: 7), spacing: 1, pinnedViews: [.sectionHeaders]) {
            if tab == 0 {
              ForEach(EmojiCatalog.sections(matching: query), id: \.title) { section in
                Section {
                  ForEach(section.items, id: \.self) { emoji in cell(emoji, isEmoji: true) }
                } header: { header(section.title) }
              }
            } else {
              Section {
                ForEach(SymbolCatalog.symbols(matching: query), id: \.self) { name in cell(name, isEmoji: false) }
              } header: { header("Icons") }
            }
          }
          .frame(width: 280)
        }
      } else {
        customTab
      }
    }
    .padding(10)
  }

  private func header(_ title: String) -> some View {
    Text(title).font(.subheadline.weight(.medium)).foregroundColor(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).background(palette.background)
  }

  private func cell(_ value: String, isEmoji: Bool) -> some View {
    IconCell(value: value, isEmoji: isEmoji, selected: workspace.icon == value) {
      app.actions.editWorkspace(workspace, icon: value, iconURL: .some(nil))
    }
  }

  private var customTab: some View {
    VStack(spacing: 10) {
      Button {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url { storeIcon(from: url) }
      } label: {
        VStack(spacing: 8) {
          Image(systemName: "photo.badge.plus.fill").font(.system(size: 55))
          Text("Drop an image here or click to upload from files").font(.callout).multilineTextAlignment(.center)
        }
        .foregroundColor(palette.accent)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 8).fill(palette.accent.opacity(0.1)))
      }
      .buttonStyle(.plain)
      .onDrop(of: [.image, .fileURL], isTargeted: nil) { providers in
        for p in providers {
          _ = p.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor in storeIcon(from: url) }
          }
        }
        return true
      }
      TextField("Paste link to a website or image…", text: $linkText)
        .textFieldStyle(.roundedBorder)
        .onSubmit {
          guard let url = URL(string: linkText), url.scheme?.hasPrefix("http") == true else { return }
          let isImage = ["png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "ico"].contains(url.pathExtension.lowercased())
          app.actions.editWorkspace(workspace, iconURL: .some(isImage ? url : FaviconLoader.faviconURL(forSite: url)))
        }
    }
  }

  /// Copies the image into the profile's app-support folder.
  private func storeIcon(from url: URL) {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Dew/WorkspaceIcons", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appendingPathComponent("\(workspace.id.uuidString).\(url.pathExtension.isEmpty ? "png" : url.pathExtension)")
    try? FileManager.default.removeItem(at: dest)
    guard (try? FileManager.default.copyItem(at: url, to: dest)) != nil else { return }
    app.actions.editWorkspace(workspace, iconURL: .some(dest))
  }
}

private struct IconCell: View {
  let value: String
  let isEmoji: Bool
  let selected: Bool
  let action: () -> Void
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Group {
        if isEmoji { Text(value).font(.title) } else { Image(systemName: value).font(.title2) }
      }
      .frame(width: 35, height: 35)
      .background(RoundedRectangle(cornerRadius: 8).fill(selected ? palette.accent.opacity(0.5) : hovering ? palette.accent.opacity(0.2) : .clear))
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
  }
}

/// Emoji data (bundled `SidebarEmojis.tsv`: emoji, Unicode group index, keywords) + the old Favorites row.
enum EmojiCatalog {
  struct Section { let title: String; let items: [String] }
  static let favorites = ["🐵", "💼", "📖", "💻", "💬", "📆", "🧬", "❤️", "✉️", "🧭", "🦄", "🎲", "📈", "✅", "📝", "👀", "🥑", "🧠", "🚀", "😇"]
  static let groupNames = ["Smileys & Emotion", "People & Body", "Component", "Animals & Nature", "Food & Drink",
                           "Travel & Places", "Activities", "Objects", "Symbols", "Flags"]
  nonisolated(unsafe) private static var cache: [(emoji: String, group: Int, keywords: String)]?

  static var all: [(emoji: String, group: Int, keywords: String)] {
    if let cache { return cache }
    guard let url = Bundle.main.url(forResource: "SidebarEmojis", withExtension: "tsv"),
          let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    let rows = text.split(separator: "\n").compactMap { line -> (String, Int, String)? in
      let parts = line.split(separator: "\t", maxSplits: 2).map(String.init)
      guard parts.count >= 2, let g = Int(parts[1]) else { return nil }
      return (parts[0], g, parts.count > 2 ? parts[2].lowercased() : "")
    }
    cache = rows
    return rows
  }

  static func sections(matching query: String) -> [Section] {
    let q = query.lowercased().trimmingCharacters(in: .whitespaces)
    if !q.isEmpty {
      return [Section(title: "Results", items: all.filter { $0.keywords.contains(q) }.map(\.emoji))]
    }
    var out = [Section(title: "Favorites", items: favorites)]
    let grouped = Dictionary(grouping: all, by: \.group)
    for (i, name) in groupNames.enumerated() where i != 2 {
      if let items = grouped[i] { out.append(Section(title: name, items: items.map(\.emoji))) }
    }
    return out
  }
}

/// A curated SF Symbols set for workspace icons.
enum SymbolCatalog {
  static let all = [
    "house.fill", "briefcase.fill", "book.fill", "graduationcap.fill", "cart.fill", "creditcard.fill", "gamecontroller.fill",
    "music.note", "film.fill", "tv.fill", "camera.fill", "photo.fill", "paintbrush.fill", "pencil", "hammer.fill",
    "wrench.and.screwdriver.fill", "gearshape.fill", "cpu.fill", "terminal.fill", "chevron.left.forwardslash.chevron.right",
    "globe", "airplane", "car.fill", "bicycle", "map.fill", "leaf.fill", "flame.fill", "drop.fill", "bolt.fill", "sun.max.fill",
    "moon.fill", "cloud.fill", "snowflake", "heart.fill", "star.fill", "flag.fill", "bell.fill", "tag.fill", "bookmark.fill",
    "folder.fill", "tray.full.fill", "archivebox.fill", "doc.text.fill", "calendar", "clock.fill", "alarm.fill", "timer",
    "chart.bar.fill", "chart.pie.fill", "dollarsign.circle.fill", "building.2.fill", "person.fill", "person.2.fill",
    "person.3.fill", "bubble.left.fill", "envelope.fill", "phone.fill", "video.fill", "mic.fill", "headphones", "lightbulb.fill",
    "brain.head.profile", "stethoscope", "cross.case.fill", "pills.fill", "dumbbell.fill", "sportscourt.fill", "trophy.fill",
    "gift.fill", "fork.knife", "cup.and.saucer.fill", "pawprint.fill", "tortoise.fill", "hare.fill", "ant.fill", "ladybug.fill",
    "sparkles", "wand.and.stars", "puzzlepiece.fill", "lock.fill", "key.fill", "shield.fill", "atom", "function", "sum",
    "number", "at", "link", "paperplane.fill", "tray.fill", "shippingbox.fill", "hammer.circle.fill", "scissors"
  ]

  static func symbols(matching query: String) -> [String] {
    let q = query.lowercased().trimmingCharacters(in: .whitespaces)
    return q.isEmpty ? all : all.filter { $0.contains(q) }
  }
}

/// Sidebar footer (`TabList.swift` footer): "Last save" is backend (stubbed out); action buttons gift /
/// help / cheat sheet: 14 pt semibold secondary@0.25 → 0.7 on hover, scale 1.05.
struct SidebarFooterView: View {
  @Environment(AppState.self) private var app

  var body: some View {
    HStack(alignment: .lastTextBaseline, spacing: 0) {
      Spacer(minLength: 10)
      HStack(alignment: .bottom, spacing: 6) {
        FooterButton(icon: "gift.fill", help: "Earn credits") {}
        FooterButton(icon: "questionmark.circle.fill", help: "FAQ, Feedback, Tutorials…") {}
        FooterButton(icon: "command.circle.fill", help: "Cheat Sheet") {
          app.rightPanel.sideViewType = .cheatSheet
          app.rightPanel.showing.toggle()
        }
      }
    }
    .padding([.trailing, .top], Metrics.appMargin)
  }
}

private struct FooterButton: View {
  let icon: String
  let help: String
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      Image(systemName: icon)
        .font(.system(size: 14, weight: .semibold))
        .foregroundColor(Color.secondary.opacity(hovering ? 0.7 : 0.25))
        .scaleEffect(hovering ? 1.05 : 1)
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .animation(.interactiveSpring(), value: hovering)
    .help(help)
  }
}

/// Tile preview while dragging a workspace (selected look).
struct WorkspaceDragPreviewView: View {
  let workspace: Workspace
  var body: some View {
    WorkspaceTileView(workspace: workspace, isSelected: true, isDropTarget: false, isDragPlaceholder: false, number: nil)
      .frame(width: 38, height: 38)
  }
}
