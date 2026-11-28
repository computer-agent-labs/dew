import AppKit
import os
import DewCore
import SwiftUI

// SwiftUI's side of MiniWindowWorkspaceList (MiniWindowWorkspaceList.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

/// The header's ⌄: an AppKit surface takes its clicks (`WorkspaceListChevronNSView`), so a click that closes the open
/// list (the popover closes on that mouse-down) doesn't reopen it on mouse-up, as a SwiftUI button would.
struct WorkspaceListChevron: View {
  let list: MiniWindowWorkspaceList
  /// `MiniWindowState.showWorkspaceList`.
  let open: Bool
  /// The header's, for the divider beside it.
  @Binding var hovering: Bool
  @State private var pressed = false
  /// Pressed, or the list opened: the tip stays away until the pointer leaves ⌄ (it stayed up
  /// behind the open list).
  @State private var tipDismissed = false
  @Environment(AppState.self) private var app

  var body: some View {
    Image(systemName: "chevron.down")
      .pressShrink(pressed, scale: MiniWindowActionButtonStyle.pressedScale(.icon))
      .tabActionStyle(.icon, hovering: .constant(hovering || open))
      // Its own width: in the header's fixed-size group the style's flexible 25 pt would shrink to the glyph.
      .frame(width: Metrics.leftIconWidth)
      .overlay(WorkspaceListChevronSurface(list: list, onHover: { hovering = $0 }, onPress: { pressed = $0 }))
      .dewToolTip([DewToolTip("Another workspace", shortcut: app.keycaps(.moveMainPage))], externalHover: hovering,
                  showWhen: hovering && !open && !tipDismissed)
      .onChange(of: pressed) { _, pressed in if pressed { tipDismissed = true } }
      .onChange(of: open, initial: true) { _, open in if open { tipDismissed = true } }
      // Back on ⌄ while the list shows: still dismissed, or closing the list would bring it up under the pointer.
      .onChange(of: hovering) { _, hovering in tipDismissed = hovering && open }
  }
}

private struct WorkspaceListChevronSurface: NSViewRepresentable {
  let list: MiniWindowWorkspaceList
  var onHover: @MainActor (Bool) -> Void
  var onPress: @MainActor (Bool) -> Void

  func makeNSView(context: Context) -> WorkspaceListChevronNSView {
    let view = WorkspaceListChevronNSView()
    // Over the glyph, it hides the glyph's own pointing hand.
    view.pointer = true
    view.list = list
    list.attach(anchor: view)
    return view
  }

  func updateNSView(_ view: WorkspaceListChevronNSView, context: Context) {
    view.onHover = onHover
    view.onPress = onPress
    guard view.list !== list else { return }
    view.list?.detach(anchor: view)
    view.list = list
    list.attach(anchor: view)
  }

  static func dismantleNSView(_ view: WorkspaceListChevronNSView, coordinator: ()) {
    view.setPressed(false, report: false)
    view.list?.detach(anchor: view)
  }
}

/// The hosted root: the theme's light or dark follows the palette live. The popover itself takes the mini-window's
/// appearance (set from the theme, `MiniWindowRootView.preferredColorScheme`), as SwiftUI's popover did.
private struct OpenInWorkspaceListRoot: View {
  let tab: BrowserTab
  let session: WorkspaceListSession
  let go: (Workspace, Bool) -> Void
  let cancel: () -> Void
  @Environment(Palette.self) private var palette

  var body: some View {
    OpenInWorkspaceList(tab: tab, session: session, go: go, cancel: cancel)
      .preferredColorScheme(palette.resolvedColorScheme)
  }
}

/// Old `OpenInSelectorButton` popover: the page's workspace first ("– default"), then every other one; hovering a row
/// shows "Go" ("Save and Go" with "Remember for <site>" on, which saves a rule "contains <site>": that workspace for the
/// site's links from other apps). Typing filters it; ↩ goes to the first row left (2026-10-28). Laid out at fixed heights
/// (`WorkspaceListMetrics`), the rows lazily.
struct OpenInWorkspaceList: View {
  let tab: BrowserTab
  @Bindable var session: WorkspaceListSession
  let go: (Workspace, Bool) -> Void
  let cancel: () -> Void

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @FocusState private var queryFocused: Bool

  private typealias M = WorkspaceListMetrics
  private static let topID = "top"

  /// Only workspaces the page can move to (none across the private browsing boundary, `BrowserActions.canMove`), the
  /// page's own first.
  @MainActor
  static func workspaces(for tab: BrowserTab, app: AppState) -> [Workspace] {
    let current = tab.workspace
    return (current.map { [$0] } ?? []) + app.library.workspacesArray.filter { $0 !== current && app.actions.canMove(tab, to: $0) }
  }

  var body: some View {
    let current = tab.workspace
    let all = Self.workspaces(for: tab, app: app)
    let trimmed = session.query.trimmingCharacters(in: .whitespaces)
    let workspaces = trimmed.isEmpty ? all : all.filter { $0.displayTitle.localizedCaseInsensitiveContains(trimmed) }
    VStack(alignment: .leading, spacing: M.spacing) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Workspace…", text: $session.query)
          .textFieldStyle(.plain)
          .focused($queryFocused)
          .onSubmit { if let first = workspaces.first { go(first, session.remember) } }
          .accessibilityIdentifier("miniWindow.openIn.filter")
      }
      .font(.body)
      .padding(.horizontal, 10)
      .frame(height: M.searchHeight)
      ScrollViewReader { proxy in
        ScrollView(.vertical, showsIndicators: false) {
          LazyVStack(spacing: 0) {
            Color.clear.frame(height: 0).id(Self.topID)
            ForEach(workspaces) { workspace in
              OpenInWorkspaceRow(workspace: workspace, isDefault: !session.remember && workspace === current, remember: session.remember && !workspace.isAgents,
                                 highlighted: !trimmed.isEmpty && workspace === workspaces.first, hiddenCount: session.scrollResetRequest) {
                go(workspace, session.remember)
              }
            }
          }
        }
        .onChange(of: session.scrollResetRequest) { proxy.scrollTo(Self.topID, anchor: .top) }
      }
      .frame(height: M.rowsHeight)
      .padding(.bottom, -M.rowsOverlap)
      Divider()
        .opacity(0.5)
        .padding(.horizontal, 7)
        .frame(height: M.dividerHeight)
      HStack(spacing: 5) {
        Spacer(minLength: 0)
        // What a rule saved here matches: the site the page is on, without "www." (`LinkRule.siteText(for:)`).
        (Text("Remember for ").font(.caption) + Text(LinkRule.siteText(for: tab.url) ?? "this website").font(.caption.weight(.medium)))
          .foregroundStyle(Color.secondary.opacity(0.7))
          .lineLimit(1)
        Toggle("", isOn: $session.remember)
          .toggleStyle(.switch)
          .labelsHidden()
          .scaleEffect(0.6)
          .tint(palette.accent)
          .accessibilityIdentifier("miniWindow.openIn.remember")
      }
      .frame(height: M.footerHeight)
    }
    .padding(M.inset)
    .frame(width: M.width, height: M.height, alignment: .top)
    .onChange(of: session.focusRequest) { queryFocused = true }
    .onExitCommand(perform: cancel)
    .popoverFill(palette.background)
    .accessibilityIdentifier("miniWindow.openIn.popover")
    .e2eFrame("miniWindow.openIn.popover")
  }
}

private struct OpenInWorkspaceRow: View {
  let workspace: Workspace
  let isDefault: Bool
  let remember: Bool
  /// The row ↩ goes to (the first one a typed filter leaves).
  var highlighted = false
  /// `WorkspaceListSession.scrollResetRequest`: ordered out under the pointer, a row gets no hover exit; the next showing
  /// starts without its "Go".
  var hiddenCount = 0
  let go: () -> Void

  @Environment(Palette.self) private var palette
  @State private var hovering = false

  var body: some View {
    Button(action: go) {
      HStack(spacing: 5) {
        OpenInWorkspaceIcon(workspace: workspace, size: 15)
          .frame(width: 18)
        HStack(spacing: 0) {
          Text(workspace.displayTitle)
            .foregroundStyle(isDefault || hovering || highlighted ? Color.primary : Color.secondary)
          if isDefault {
            Text(" – default").foregroundStyle(.secondary)
          }
        }
        .font(.body.weight(.medium))
        .lineLimit(1)
        Spacer(minLength: 0)
        if hovering || highlighted {
          HStack(spacing: 4) {
            Text(remember ? "Save and Go" : "Go")
              .foregroundStyle(palette.accent.opacity(0.8))
              .fontWeight(.medium)
            Image(systemName: "arrow.right")
              .foregroundStyle(palette.accent)
              .font(.body.weight(.medium))
          }
        }
      }
      .padding(.vertical, 8)
      .padding(.horizontal, 10)
      .frame(height: WorkspaceListMetrics.rowHeight)
      .background(palette.accent.opacity(hovering || highlighted ? 0.1 : 0))
      .smoothCornerRadius(6)
      .contentShape(Rectangle())
      // Pointer action: none — the hover look
      .onHover { hovering = $0 }
      .onChange(of: hiddenCount) { hovering = false }
      .frame(minWidth: 200)
    }
    .buttonStyle(.dewPlain)
    .accessibilityIdentifier("miniWindow.openIn.workspace")
    .e2eFrame("miniWindow.openIn.workspace.\(workspace.id.uuidString)")
  }
}

/// A workspace's icon at the header's text size (old: a letter → "<letter>.circle.fill", emoji, SF Symbol; images too).
struct OpenInWorkspaceIcon: View {
  let workspace: Workspace
  let size: CGFloat

  var body: some View {
    let icon = workspace.workspaceIcon
    WorkspaceIconOrGlyph(workspace: workspace, glyphSize: size * 4 / 3) {
      SidebarIconView(icon: icon, font: .system(size: size), size: icon.isIconLike ? size + 3 : size, imageCornerRadius: 3)
    }
  }
}

extension MiniWindowWorkspaceList {
  /// The list's view (`OpenInWorkspaceListRoot`), sized by the popover only: no intrinsic size for AppKit to ask SwiftUI for.
  func makeListView(tab: BrowserTab, session: WorkspaceListSession) -> NSView {
    let root = OpenInWorkspaceListRoot(tab: tab, session: session,
                                       go: { [weak self] workspace, remember in self?.go(workspace, remember: remember) },
                                       cancel: { [weak self] in self?.close() })
      .environment(app)
      .environment(app.palette)
      .environment(\.faviconLoader, FaviconLoader.shared)
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    return hosting
  }
}
