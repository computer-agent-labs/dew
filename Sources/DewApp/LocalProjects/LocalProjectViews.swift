import AppKit
import DewCore
import SwiftUI

/// The title pill's project button on a page served from this Mac: the project's name and
/// branch (`storefront · main`), a dot while files are changed. A click opens its card.
struct LocalProjectChip: View {
  @Environment(\.toolbarInk) private var ink
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  let tab: BrowserTab
  let side: Bool
  /// Its mark alone (`ProjectFold.icon`): the pill is short of room for its words.
  var iconOnly = false
  @State private var showing = false
  @State private var hovering = false

  static let font = LocalProjectButtonMetrics.font
  static let horizontalPadding = LocalProjectButtonMetrics.horizontalPadding
  static let dotRoom = LocalProjectButtonMetrics.dotRoom
  static let markRoom = LocalProjectButtonMetrics.markRoom
  /// Longest label before it's cut: the pill's title keeps its room.
  static let maxWidth = LocalProjectButtonMetrics.maxWidth

  /// The button's label (`LocalProjectChipLabel`, shared with the AppKit app's pill).
  typealias Label = LocalProjectChipLabel

  /// What the button shows for `state` (and the server Dew runs for it). Nil: no button.
  static func label(_ state: LocalProjects.State, run: DevServers.Run? = nil) -> Label? {
    LocalProjectChipLabel.make(state, run: run)
  }

  /// Its width in the pill, from its label and its error count (the pill adds up its buttons' room before laying them
  /// out).
  static func width(_ label: Label, errors: Int = 0) -> CGFloat { LocalProjectButtonMetrics.width(label, errors: errors) }

  static let badgeFont = LocalProjectButtonMetrics.badgeFont
  static func errorsText(_ count: Int) -> String { LocalProjectButtonMetrics.errorsText(count) }

  var body: some View {
    if let (address, state) = app.localProjects.state(for: tab.url),
       let whole = Self.label(state, run: app.localProjects.servers.run(for: state)) {
      let label = iconOnly ? whole.iconOnly : whole
      let accent = side ? palette.accentAlt : palette.accent
      Button { showing.toggle() } label: {
        HStack(spacing: 5) {
          if let server = label.server {
            Circle().fill(server == .running ? Color.green : Color.red).frame(width: 6, height: 6)
              .accessibilityIdentifier(server == .running ? "topbar.localProject.running" : "topbar.localProject.failed")
              .e2eFrame(server == .running ? "topbar.localProject.running" : "topbar.localProject.failed")
          }
          Image(systemName: label.mark.rawValue).font(.system(size: LocalProjectButtonMetrics.markSize(label.mark), weight: .semibold))
            .frame(width: Self.markRoom)
          if let text = label.text { Text(text).font(Font(Self.font)).lineLimit(1).truncationMode(.middle) }
          if label.dot { Circle().fill(accent).frame(width: 6, height: 6) }
          let errors = app.localProjects.errors.count(for: tab)
          if errors > 0 {
            // The watched page's errors (slice 3): red, counted.
            Text(Self.errorsText(errors)).font(Font(Self.badgeFont)).foregroundStyle(.white)
              .padding(.horizontal, 5).frame(height: 16)
              .background(Color.red.opacity(0.85), in: Capsule())
              .fixedSize()
              .accessibilityIdentifier("topbar.localProject.errors")
              .e2eFrame("topbar.localProject.errors")
          }
        }
        .foregroundColor(showing || hovering ? ink?.accent(accent, opacity: 0.9) ?? accent : ink?.icon ?? .secondary)
        .padding(.horizontal, Self.horizontalPadding)
        .frame(height: 22)
        .background {
          RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(showing ? accent.opacity(0.14) : Color.primary.opacity(hovering ? 0.08 : 0.05))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
      }
      .buttonStyle(PressShrinkButtonStyle(scale: 0.96))
      .dewPointerStyle(.link)
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
      .dewToolTip([DewToolTip(whole.help)])
      .accessibilityLabel(LocalProjectButtonMetrics.accessibility(whole, errors: app.localProjects.errors.count(for: tab)))
      .accessibilityIdentifier("topbar.localProject")
      .e2eFrame(side ? "topbar.side.localProject" : "topbar.localProject")
      // A guarded folder not read yet: opening the card reads it and macOS asks; the card stays beside its prompt.
      .dewPopover(isPresented: $showing, arrowEdge: .bottom,
                  staysWhileDewIsBehind: app.localProjects.found(for: tab.url)?.guardedPlace != nil) {
        LocalProjectCard(tab: tab, address: address) { showing = false }
          .inWindowAppearance()
          .environment(palette)
          .environment(app)
          .e2eFrame("localProject.card")
      }
      .onChange(of: showing) { _, open in if open { app.localProjects.cardOpened(for: tab.url, tab: tab.id) } }
      .onChange(of: tab.url) { showing = false }
      // macOS's prompt for a guarded folder closed the card: it opens again once the folder's been read (or refused).
      .onChange(of: app.localProjects.reopenCard) { _, request in
        guard let request, app.localProjects.reopens(request, for: tab) else { return }
        app.localProjects.tookReopen()
        if !showing { showing = true }
      }
    }
  }
}

extension View {
  /// The project's card for `tab`'s page, from this view (the "…" a folded project button is in, `ProjectFold.folded`).
  func localProjectCard(tab: BrowserTab?, isPresented: Binding<Bool>) -> some View {
    modifier(LocalProjectCardPopover(tab: tab, isPresented: isPresented))
  }
}

/// `localProjectCard`: the card `LocalProjectChip` opens, from somewhere else.
private struct LocalProjectCardPopover: ViewModifier {
  let tab: BrowserTab?
  @Binding var isPresented: Bool
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  func body(content: Content) -> some View {
    content
      .dewPopover(isPresented: $isPresented, arrowEdge: .bottom,
                  staysWhileDewIsBehind: app.localProjects.found(for: tab?.url)?.guardedPlace != nil) {
        if let tab, let (address, _) = app.localProjects.state(for: tab.url) {
          LocalProjectCard(tab: tab, address: address) { isPresented = false }
            .inWindowAppearance()
            .environment(palette)
            .environment(app)
            .e2eFrame("localProject.card")
        }
      }
      .onChange(of: isPresented) { _, open in if open, let tab { app.localProjects.cardOpened(for: tab.url, tab: tab.id) } }
      .onChange(of: tab?.url) { isPresented = false }
  }
}

extension LocalProjects.State {
  var isFound: Bool { if case .found = self { return true } else { return false } }
}

/// The project's card: where it's served from, the folder in the person's editor, Finder
/// or Terminal, its other local pages, its repository and site, the command that starts it, and Open on your phone.
struct LocalProjectCard: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  let tab: BrowserTab
  let address: LocalAddress
  let close: () -> Void
  @State private var showsQR = false

  private var projects: LocalProjects { app.localProjects }
  private var defaults: UserDefaults { app.services.machineDefaults }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      switch projects.state(for: tab.url)?.state {
      case .found(let found)?: foundBody(found)
      case .cantTell(let reason)?: cantTellBody(reason)
      case .notRunning(let remembered)?: notRunningBody(remembered)
      case .nothing?: notRunningBody(nil)
      case .looking?, nil: Text("Looking…").foregroundStyle(.secondary).padding(.vertical, 6)
      }
    }
    .padding(14)
    .frame(width: 360, alignment: .leading)
    .accessibilityIdentifier("localProject.card")
  }

  // MARK: Found

  @ViewBuilder private func foundBody(_ found: LocalProjects.Found) -> some View {
    let project = found.project
    HStack(spacing: 8) {
      ProjectGlyph(size: 18)
      Text(project.name).font(.system(size: 15, weight: .semibold)).lineLimit(1)
      if let branch = project.branch {
        HStack(spacing: 3) {
          Image(systemName: "arrow.triangle.branch").font(.system(size: 10, weight: .semibold))
          Text(found.changed.map { $0 > 0 ? "\(branch) · \($0) changed" : branch } ?? branch).lineLimit(1)
        }
        .font(.system(size: 11.5)).foregroundStyle(.secondary)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityIdentifier("localProject.branch")
      }
      Spacer(minLength: 0)
    }
    (Text("Served by ") + Text(found.tool).fontWeight(.semibold) + Text(" from ") + Text(project.shortPath).font(.system(size: 11.5, design: .monospaced)))
      .font(.system(size: 12)).foregroundStyle(.secondary)
      .lineLimit(2)
      .padding(.top, 6)
      .accessibilityIdentifier("localProject.servedBy")
    if found.manual {
      HStack(spacing: 6) {
        Text("Linked by you").font(.system(size: 11.5)).foregroundStyle(.secondary)
        Button("Unlink") { projects.unlink(tab.url) }
          .buttonStyle(.link).font(.system(size: 11.5))
      }
      .padding(.top, 3)
    }
    if let place = found.guardedPlace, projects.askingShown.contains(project.folder.path) {
      // Opening the card reads the folder, and it's taking a moment: macOS's prompt for it is up now.
      Text("macOS is asking before Dew reads \(place).").font(.system(size: 12)).foregroundStyle(.secondary)
        .accessibilityIdentifier("localProject.asking")
        .padding(.top, 10)
    } else if let place = found.refusedPlace {
      VStack(alignment: .leading, spacing: 6) {
        Text("macOS didn't let Dew read \(place). To allow it: System Settings › Privacy & Security › Files and Folders.")
          .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("localProject.refused")
        ProjectCardButton(title: "Open Privacy Settings", id: "localProject.privacySettings") {
          if let url = LocalProjectCardContent.filesAndFoldersSettings { NSWorkspace.shared.open(url) }
        }
      }
      .padding(.top, 10)
    }
    actions(project.folder).padding(.top, 12)
    if let run = projects.servers.run(for: project.folder) {
      DevServerControls(run: run, tab: tab, close: close).padding(.top, 10)
    }
    if found.guardedPlace == nil {
      LocalPageErrorsSection(tab: tab, project: project, close: close).padding(.top, 12)
    }
    let others = projects.otherPages[project.folder.path] ?? []
    if !others.isEmpty {
      section("Pages from this project")
      ForEach(others) { page in
        ProjectCardRow(title: page.label, detail: page.tool, glyph: AnyView(ProjectGlyph(size: 16))) { open(page.url) }
          .accessibilityIdentifier("localProject.page.\(page.label)")
      }
    }
    let links = links(project)
    if !links.isEmpty {
      section("Links")
      ForEach(links, id: \.url) { link in
        ProjectCardRow(title: link.title, detail: link.detail, glyph: AnyView(Image(systemName: link.icon).frame(width: 16))) { open(link.url) }
      }
    }
    if let command = found.command {
      Divider().padding(.top, 12)
      HStack(spacing: 8) {
        Text("Starts with").font(.system(size: 12)).foregroundStyle(.secondary)
        Text(command).font(.system(size: 11.5, design: .monospaced)).lineLimit(1).truncationMode(.middle)
          .textSelection(.enabled)
          .accessibilityIdentifier("localProject.command")
        Spacer(minLength: 4)
        Button { copy(command) } label: { Image(systemName: "doc.on.doc") }
          .buttonStyle(PressShrinkButtonStyle()).foregroundStyle(.secondary)
          .dewToolTip([DewToolTip("Copy command")])
          .accessibilityLabel("Copy command")
      }
      .padding(.top, 10)
    }
    if found.allInterfaces, let ip = ProjectApps.networkAddress() {
      let phoneURL = Self.phoneURL(tab.url, host: ip)
      Divider().padding(.top, 10)
      Button { withAppAnimation(.easeOut(duration: 0.2)) { showsQR.toggle() } } label: {
        HStack(spacing: 8) {
          Image(systemName: "qrcode").frame(width: 16)
          Text("Open on your phone").font(.system(size: 12))
          Spacer(minLength: 4)
          Text("\(ip):\(address.port)").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .padding(.top, 10)
      .accessibilityIdentifier("localProject.phone")
      .e2eFrame("localProject.phone")
      if showsQR, let image = ProjectApps.qrCode(phoneURL, size: 140) {
        Image(nsImage: image).interpolation(.none).resizable().frame(width: 140, height: 140)
          .e2eFrame("localProject.qr")
          .frame(maxWidth: .infinity).padding(.top, 8)
      }
    }
  }

  @ViewBuilder private func actions(_ folder: URL) -> some View {
    let editors = ProjectApps.editors
    let terminals = ProjectApps.terminals
    HStack(spacing: 6) {
      if let editor = ProjectApps.preferred(editors, key: ProjectApps.editorKey, defaults: defaults) {
        ProjectCardButton(title: "Open in \(editor.name)", id: "localProject.openEditor", icon: editor.url) {
          ProjectApps.open(folder, with: editor, key: ProjectApps.editorKey, defaults: defaults)
          close()
        }
        if editors.count > 1 {
          Menu {
            ForEach(editors) { other in
              Button(other.name) { ProjectApps.open(folder, with: other, key: ProjectApps.editorKey, defaults: defaults); close() }
            }
          } label: { Image(systemName: "chevron.down") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Open in another editor")
        }
      }
      ProjectCardButton(title: "Finder", id: "localProject.finder") {
        NSWorkspace.shared.activateFileViewerSelecting([folder])
        close()
      }
      if let terminal = ProjectApps.preferred(terminals, key: ProjectApps.terminalKey, defaults: defaults) {
        ProjectCardButton(title: terminal.name == "Terminal" ? "Terminal" : terminal.name, id: "localProject.terminal") {
          ProjectApps.open(folder, with: terminal, key: ProjectApps.terminalKey, defaults: defaults)
          close()
        }
      }
    }
  }

  private func links(_ project: LocalProject) -> [LocalProjectCardContent.Link] { LocalProjectCardContent.links(project) }

  /// The page's own address with the Mac's network address for its host: its scheme, port, path and query kept.
  static func phoneURL(_ url: URL?, host: String) -> String { LocalProjectCardContent.phoneURL(url, host: host) }

  // MARK: Not running

  /// Nothing listens: the project Dew remembers for the address (its folder in the terminal, its command), or just that.
  @ViewBuilder private func notRunningBody(_ remembered: RememberedProject?) -> some View {
    let words = LocalProjectCopy.refused(address, remembered: remembered)
    HStack(spacing: 8) {
      ProjectGlyph(size: 18)
      Text(words.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
    }
    Text(words.text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
      .accessibilityIdentifier("localProject.notRunning")
    if let run = projects.servers.run(for: remembered?.folderURL) {
      // Dew started it and it isn't listening yet, or it ended.
      DevServerControls(run: run, tab: tab, starting: true, close: close).padding(.top, 12)
    } else if let plan = projects.startPlan(for: tab.url) {
      // Its own script, in its folder (never the remembered command): Start in place of Open in Terminal.
      DevServerStartButton(plan: plan, tab: tab) { start in
        HStack(spacing: 6) {
          ProjectCardButton(title: "Start", id: "localProject.notRunning.start", action: start)
          if let command = words.command {
            ProjectCardButton(title: "Copy command", id: "localProject.notRunning.copy") { copy(command) }
          }
        }
      }
      .padding(.top, 12)
    } else if let folder = words.folder {
      HStack(spacing: 6) {
        if let terminal = ProjectApps.preferred(ProjectApps.terminals, key: ProjectApps.terminalKey, defaults: defaults) {
          ProjectCardButton(title: "Open in \(terminal.name)", id: "localProject.notRunning.terminal") {
            ProjectApps.open(folder, with: terminal, key: ProjectApps.terminalKey, defaults: defaults)
            close()
          }
        }
        if let command = words.command {
          ProjectCardButton(title: "Copy command", id: "localProject.notRunning.copy") { copy(command) }
        }
      }
      .padding(.top, 12)
    }
  }

  // MARK: Can't tell

  @ViewBuilder private func cantTellBody(_ reason: CantTell) -> some View {
    let copy = LocalProjectCopy.cantTell(reason, address: address)
    HStack(spacing: 8) {
      ProjectGlyph(size: 18)
      Text(copy.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
    }
    Text(copy.text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
    HStack(spacing: 6) {
      if reason == .airPlay {
        ProjectCardButton(title: "Open AirDrop & Handoff Settings", id: "localProject.airPlaySettings") {
          if let url = LocalProjectCardContent.airPlaySettings { NSWorkspace.shared.open(url) }
          close()
        }
      } else {
        ProjectCardButton(title: "Choose Folder", id: "localProject.chooseFolder") { chooseFolder() }
      }
    }
    .padding(.top, 12)
  }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = "Link"
    panel.message = "Choose the project folder that serves \(address.label)"
    close()
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    projects.link(tab.url, to: folder)
  }

  // MARK: Pieces

  private func section(_ title: String) -> some View {
    Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary).padding(.top, 12).padding(.bottom, 2)
  }

  private func open(_ url: URL) {
    close()
    app.createTab(url: url, options: TabOpenOptions(parentID: tab.id))
  }

  private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    app.toasts.post(Toast(title: "Copied command", text: text, icon: "doc.on.doc", iconColorRole: .accent))
  }
}

/// The project mark: `</>` on a dark tile.
struct ProjectGlyph: View {
  var size: CGFloat
  var body: some View {
    Image(systemName: "chevron.left.forwardslash.chevron.right")
      .font(.system(size: size * 0.5, weight: .bold))
      .foregroundStyle(.white)
      .frame(width: size, height: size)
      .background(Color(white: 0.17), in: RoundedRectangle(cornerRadius: size * 0.25, style: .continuous))
  }
}

private struct ProjectCardButton: View {
  let title: String
  let id: String
  var icon: URL?
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if let icon { Image(nsImage: NSWorkspace.shared.icon(forFile: icon.path)).resizable().frame(width: 15, height: 15) }
        Text(title).lineLimit(1)
      }
    }
    .buttonStyle(StandardButtonStyle(color: Color.primary.opacity(0.06), hoveredColor: Color.primary.opacity(0.11), radius: 7,
                                     font: .system(size: 12.5, weight: .medium), horizontalPadding: 10, verticalPadding: 6))
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}

private struct ProjectCardRow: View {
  let title: String
  let detail: String
  let glyph: AnyView
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 9) {
        glyph
        Text(title).font(.system(size: 12.5)).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 6)
        Text(detail).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(.horizontal, 6)
      .frame(height: 28)
      .background(Color.primary.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    // Pointer action: none — the hover look
    .onHover { hovering = $0 }
    .dewPointerStyle(.link)
  }
}
