import AppKit
import DewCore
import SwiftUI

// Mini-window header (design, 2026-10-28): the main window's top bar row in small. The header's
// background is `TopBarWindowChrome`: dragging it moves the window, a double-click zooms it, a click takes the keyboard
// focus off the page.

/// Left: the window's own traffic lights (always; hidden in full screen, where the native ones show). Centre: the
/// main window's title pill (`TitleBarPill`, back / forward in it; click edits the address here). Right, one group:
/// Done (✓, strikes the title through while hovered; the lock on a locked page), then the way back — for a page popped
/// out from the sidebar, the pop-in icon (it already lives in its workspace); for a link from another app, "Keep in
/// <workspace>" and ⌄, a list of the workspaces (M).
struct MiniWindowHeaderView: View {
  let tab: BrowserTab
  let window: MiniWindowState

  @State private var hoveringDone = false

  /// The page card's top (`MiniWindowRootView`): the buttons' 36 pt pill (a page row's) 5 pt down and 5 pt above the card,
  /// the 30 pt title pill centred on it.
  static let height: CGFloat = 46

  var body: some View {
    HStack(spacing: 10) {
      if !window.isFullScreen {
        MiniWindowTrafficLights(tab: tab, isKey: window.isKey)
      }
      TitleBarPill(tab: tab, side: false, showsWorkspace: !window.external, miniWindow: true,
                   strikethrough: hoveringDone && !tab.locked)
        .frame(minWidth: 0, maxWidth: .infinity)
      MiniWindowActions(tab: tab, window: window, hoveringDone: $hoveringDone)
    }
    .frame(height: Metrics.tabPillHeight)
    .padding(.horizontal, 12)
    .padding(.top, 5)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(TopBarWindowChrome(onHover: { _ in }, alwaysShowTopBar: true, setAlwaysShowTopBar: nil))
    .nativeZoomButtonHost()
  }
}

/// The header's ways out, one group: ✓ (or the lock), then the pop-in icon, or "Keep in <workspace>" + ⌄. Laid out like
/// a page row's buttons: 25 pt icons side by side in a 36 pt pill with 5 pt around them, on the update card's embossed
/// background. A thin divider between two buttons melds into the hover fill of either (2026-10-29).
private struct MiniWindowActions: View {
  let tab: BrowserTab
  @Bindable var window: MiniWindowState
  @Binding var hoveringDone: Bool

  @Environment(AppState.self) private var app
  @State private var hoveringLock = false
  @State private var hoveringExit = false
  @State private var hoveringKeep = false
  @State private var hoveringChevron = false

  var body: some View {
    HStack(spacing: 0) {
      if tab.locked {
        // The lock icon is "mark as done": the page's "It's locked!" (Unlock / mark its subpages done)
        // is asked in the main window, so the page goes back there first.
        Button {
          app.effects.returnFromMiniWindow(tab)
          app.actions.removeTab(tab)
        } label: {
          Image(systemName: "lock.fill")
        }
        .buttonStyle(TabBindingButtonStyle(hovering: $hoveringLock))
        .frame(width: Metrics.leftIconWidth)
        .topBarToolTip([TopBarToolTip("Unlock page")])
        .accessibilityIdentifier("miniWindow.done")
        .e2eFrame("miniWindow.done.\(tab.id.uuidString)")
      } else {
        MiniWindowDoneButton(tab: tab, hovering: $hoveringDone)
      }
      let doneHovered = tab.locked ? hoveringLock : hoveringDone
      if window.external, let workspace = tab.workspace {
        divider(hidden: doneHovered || hoveringKeep)
        keepButton(workspace)
        divider(hidden: hoveringKeep || hoveringChevron || window.showWorkspaceList)
        Button { window.showWorkspaceList.toggle() } label: { Image(systemName: "chevron.down") }
          .buttonStyle(TabBindingButtonStyle(hovering: .constant(hoveringChevron || window.showWorkspaceList)))
          .frame(width: Metrics.leftIconWidth)
          .onHover { hoveringChevron = $0 }
          .topBarToolTip([TopBarToolTip("Another workspace", shortcut: ["m"])])
          .popover(isPresented: $window.showWorkspaceList, arrowEdge: .bottom) {
            OpenInWorkspaceList(tab: tab) { workspace, remember in
              window.showWorkspaceList = false
              app.effects.openInWorkspace(tab, workspace, remember: remember)
            }
            .environment(app)
            .environment(app.palette)
          }
          .accessibilityIdentifier("miniWindow.openIn.list")
          .e2eFrame("miniWindow.openIn.list.\(tab.id.uuidString)")
      } else {
        divider(hidden: doneHovered || hoveringExit)
        Button { app.effects.returnFromMiniWindow(tab) } label: {
          Image(systemName: "pip.exit").scaleEffect(x: -1)
        }
        .buttonStyle(TabBindingButtonStyle(hovering: $hoveringExit))
        .frame(width: Metrics.leftIconWidth)
        .topBarToolTip([TopBarToolTip("Back to the main window", shortcut: TopBarShortcut.toggleMainPagePopOut)])
        .accessibilityIdentifier("miniWindow.popOutExit")
        .e2eFrame("miniWindow.popOutExit.\(tab.id.uuidString)")
      }
    }
    .frame(height: Metrics.tabPillHeight - 2 * Metrics.tabPadding)
    .padding(Metrics.tabPadding)
    .background { EmbossedCardBackground() }
    .fixedSize(horizontal: true, vertical: false)
  }

  /// A hairline between two buttons, gone while either is hovered (their fills then meet).
  private func divider(hidden: Bool) -> some View {
    Rectangle()
      .fill(Color.primary.opacity(0.12))
      .frame(width: 1, height: 14)
      .opacity(hidden ? 0 : 1)
      .animationWrapper(.easeInOut(duration: 0.1), value: hidden)
  }

  /// "Keep in <workspace icon> <workspace>": the page stays in that workspace and shows in the main window (⌥O).
  private func keepButton(_ workspace: Workspace) -> some View {
    Button { app.effects.returnFromMiniWindow(tab) } label: {
      HStack(spacing: 4) {
        Text("Keep in")
        OpenInWorkspaceIcon(workspace: workspace, size: 13)
        Text(workspace.displayTitle).lineLimit(1)
      }
      .padding(.horizontal, 6)
      .frame(maxWidth: 240)
      .contentShape(Rectangle())
    }
    // A page row's text action (13 pt, primary 40 % → 60 % hovered, the same hover fill as the icons).
    .tabActionStyle(.text, hovering: $hoveringKeep)
    .topBarToolTip([TopBarToolTip("Keep it in the main window", shortcut: TopBarShortcut.toggleMainPagePopOut)])
    .accessibilityIdentifier("miniWindow.openIn")
    .e2eFrame("miniWindow.openIn.\(tab.id.uuidString)")
  }
}

/// Old `DonePageIcon`: marks the page done, which closes the mini-window.
private struct MiniWindowDoneButton: View {
  let tab: BrowserTab
  @Binding var hovering: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    Button {
      app.actions.removeTab(tab)
      hovering = false
    } label: {
      Image(systemName: "checkmark")
    }
    .buttonStyle(TabBindingButtonStyle(hovering: $hovering))
    // Its own width: in the header's fixed-size group the style's flexible 25 pt would shrink to the glyph.
    .frame(width: Metrics.leftIconWidth)
    .topBarToolTip([TopBarToolTip("Mark as done", shortcut: TopBarShortcut.doneMainPage)])
    .accessibilityIdentifier("miniWindow.done")
    .e2eFrame("miniWindow.done.\(tab.id.uuidString)")
    // Gone under the pointer (the page locked): no "exited" may come.
    .onDisappear { hovering = false }
  }
}

/// A link from another app's first mini-window (once): where links open and the two ways out.
struct MiniWindowExternalTip: View {
  let tab: BrowserTab
  let dismiss: () -> Void
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let shortcuts = app.commandSystem?.env.shortcuts
    let keep = shortcuts?.displayShortcut(for: .toggleMainPagePopOut)?.glyphDescription ?? "⌥O"
    let done = shortcuts?.displayShortcut(for: .doneMainPage)?.glyphDescription ?? "D"
    VStack(alignment: .leading, spacing: 2) {
      Text("Links from other apps open here").font(.body.weight(.semibold))
      Text("\(keep) keeps it in \(tab.workspace?.displayTitle ?? "its workspace") · \(done) when you're done")
        .font(.callout)
        .opacity(0.9)
    }
    .foregroundStyle(.white)
    .padding(.vertical, 9)
    .padding(.leading, 12)
    .padding(.trailing, 26)
    .frame(width: 260, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.accent))
    .overlay(alignment: .topTrailing) {
      Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)) }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.8))
        .padding(8)
        .accessibilityIdentifier("miniWindow.tip.dismiss")
        .e2eFrame("miniWindow.tip.dismiss")
    }
    .withElevation(.high)
    .accessibilityIdentifier("miniWindow.tip")
    .e2eFrame("miniWindow.tip.\(tab.id.uuidString)")
  }
}

/// Traffic lights acting on the mini-window hosting them: close
/// closes it quietly, the page kept in its workspace (2026-10-28), minimise,
/// and the system's zoom button (hover = macOS's window menu, click = full screen, ⌥-click zooms). Grey while the window
/// isn't key, like the main window's.
private struct MiniWindowTrafficLights: View {
  let tab: BrowserTab
  let isKey: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    HStack(spacing: Metrics.stoplightSpacing) {
      MiniWindowTrafficLightButton(color: .accentComplement, icon: "multiply", isKey: isKey, identifier: "miniWindow.trafficLights.close") {
        app.effects.closeMiniWindow(tab)
      }
      MiniWindowTrafficLightButton(color: .accentMain, icon: "minus", isKey: isKey, identifier: "miniWindow.trafficLights.minimize") {
        app.effects.miniWindows.window(for: tab.id)?.miniaturize(nil)
      }
      MiniWindowTrafficLightButton(color: .accentSide, icon: "arrow.up.backward.and.arrow.down.forward", isKey: isKey,
                                   identifier: "miniWindow.trafficLights.fullScreen", action: nil)
    }
    .contentShape(RoundedRectangle(cornerRadius: (Metrics.stoplightSize + 10) / 2))
  }
}

private struct MiniWindowTrafficLightButton: View {
  let color: Color
  let icon: String
  let isKey: Bool
  let identifier: String
  /// nil: the system's zoom button takes the clicks (`nativeZoomButton`).
  let action: (() -> Void)?
  @State private var hovered = false

  private let size = Metrics.stoplightSize
  private var glyphSize: CGFloat { icon == "minus" ? (size / 2) * 2.squareRoot() : size / 2 }

  var body: some View {
    Group {
      if let action {
        Button(action: action) { light }
          .buttonStyle(.plain)
          .onHover { hovered = $0 }
      } else {
        light.nativeZoomButton { hovered = $0 }
      }
    }
    .animationWrapper(.easeInOut(duration: 0.1), value: hovered)
    .accessibilityIdentifier(identifier)
    .e2eFrame(identifier)
  }

  private var light: some View {
    ZStack {
      Circle().fill(isKey ? color : Color.gray.opacity(0.5))
      Circle().strokeBorder(isKey ? color.opacity(0.5) : Color.secondary.opacity(0.5), lineWidth: 1).blendMode(.multiply)
      Image(systemName: icon)
        .resizable()
        .font(.system(size: 12, weight: .heavy, design: .rounded))
        .foregroundStyle(color.opacity(0.5))
        .opacity(hovered ? 1 : 0)
        .blendMode(.multiply)
        .aspectRatio(contentMode: .fit)
        .frame(width: glyphSize, height: glyphSize)
    }
    .frame(width: size, height: size)
  }
}


// MARK: - Workspace list

/// Old `OpenInSelectorButton` popover: the page's workspace first ("– default"), then every other one; hovering a row
/// shows "Go" ("Save and Go" with "Remember for <host>" on, which makes it the site's workspace for links from other
/// apps). Typing filters it; ↩ goes to the first row left (2026-10-28).
private struct OpenInWorkspaceList: View {
  let tab: BrowserTab
  let go: (Workspace, Bool) -> Void

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var remember = false
  @State private var query = ""
  @FocusState private var queryFocused: Bool

  var body: some View {
    let current = tab.workspace
    // Only workspaces the page can move to (none across the private browsing boundary, `BrowserActions.canMove`).
    let all = (current.map { [$0] } ?? []) + app.library.workspacesArray.filter { $0 !== current && app.actions.canMove(tab, to: $0) }
    let trimmed = query.trimmingCharacters(in: .whitespaces)
    let workspaces = trimmed.isEmpty ? all : all.filter { $0.displayTitle.localizedCaseInsensitiveContains(trimmed) }
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Workspace…", text: $query)
          .textFieldStyle(.plain)
          .focused($queryFocused)
          .onSubmit { if let first = workspaces.first { go(first, remember) } }
          .accessibilityIdentifier("miniWindow.openIn.filter")
      }
      .font(.body)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 0) {
          ForEach(workspaces) { workspace in
            OpenInWorkspaceRow(workspace: workspace, isDefault: !remember && workspace === current, remember: remember,
                               highlighted: !trimmed.isEmpty && workspace === workspaces.first) {
              go(workspace, remember)
            }
          }
        }
      }
      .padding(.bottom, -5)
      Divider()
        .opacity(0.5)
        .padding(.horizontal, 7)
      HStack(spacing: 5) {
        Spacer(minLength: 0)
        (Text("Remember for ").font(.caption) + Text(tab.url?.host() ?? "this website").font(.caption.weight(.medium)))
          .foregroundStyle(Color.secondary.opacity(0.7))
          .lineLimit(1)
        Toggle("", isOn: $remember)
          .toggleStyle(.switch)
          .labelsHidden()
          .scaleEffect(0.6)
          .tint(palette.accent)
          .accessibilityIdentifier("miniWindow.openIn.remember")
      }
    }
    .padding(5)
    .frame(width: 300)
    .frame(maxHeight: 290)
    .onAppear { queryFocused = true }
    .background(palette.background.padding(-60))
    .accessibilityIdentifier("miniWindow.openIn.popover")
  }
}

private struct OpenInWorkspaceRow: View {
  let workspace: Workspace
  let isDefault: Bool
  let remember: Bool
  /// The row ↩ goes to (the first one a typed filter leaves).
  var highlighted = false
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
      .frame(height: 32)
      .background(palette.accent.opacity(hovering || highlighted ? 0.1 : 0))
      .smoothCornerRadius(6)
      .contentShape(Rectangle())
      .onHover { hovering = $0 }
      .frame(minWidth: 200)
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("miniWindow.openIn.workspace")
    .e2eFrame("miniWindow.openIn.workspace.\(workspace.id.uuidString)")
  }
}

/// A workspace's icon at the header's text size (old: a letter → "<letter>.circle.fill", emoji, SF Symbol; images too).
private struct OpenInWorkspaceIcon: View {
  let workspace: Workspace
  let size: CGFloat

  var body: some View {
    let icon = workspace.workspaceIcon
    SidebarIconView(icon: icon, font: .system(size: size), size: icon.isIconLike ? size + 3 : size, imageCornerRadius: 3)
  }
}

