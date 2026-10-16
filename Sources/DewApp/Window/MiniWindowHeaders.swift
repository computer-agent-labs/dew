import AppKit
import DewCore
import SwiftUI

// Mini-window headers. The header's background is `TopBarWindowChrome`: dragging it moves the window,
// a double-click zooms it, a click takes the keyboard focus off the page. Every way out but Done returns the page
// to the main window (`AppEffects.returnFromMiniWindow`).

/// Mini-window header: 35 pt with 8 on top (the page card is inset 8 below
/// it). Left: the window's own traffic lights (hidden in full screen, where the native ones show) and back / forward
/// (only when possible; holding opens the history menu). Centre: favicon + title (click copies the link); hovering
/// the header reveals "<workspace icon> <workspace> /". Right: lock (locked page) or Done (strikes the title through
/// while hovered), then "Close mini-window" (pip.exit).
struct MiniWindowHeaderView: View {
  let tab: BrowserTab
  let window: MiniWindowState

  @Environment(AppState.self) private var app
  @State private var hoveringDone = false
  @State private var hoveringLock = false
  @State private var hoveringExit = false
  @State private var showWorkspaceTitle = false

  /// 55 for the traffic lights, 35 more per navigation button.
  private var leftPadding: CGFloat {
    switch (app.runtime.canGoBack(tab), tab.liveState.canGoForward) {
    case (false, false): return 55
    case (true, true): return 115
    default: return 90
    }
  }

  var body: some View {
    ZStack(alignment: .center) {
      HStack(spacing: 0) {
        Spacer(minLength: leftPadding)
        // A locked page shows the lock instead of ✓, which may have gone under the pointer.
        MiniWindowTitle(tab: tab, strikethrough: hoveringDone && !tab.locked, workspace: showWorkspaceTitle ? tab.workspace : nil)
        Spacer(minLength: 50)
      }
      .animationWrapper(.easeInOut, value: showWorkspaceTitle)

      HStack(spacing: 10) {
        if !window.isFullScreen {
          MiniWindowTrafficLights(tab: tab, isKey: window.isKey)
        }
        MiniWindowNavigationButtons(tab: tab)
        Spacer(minLength: 0)
        HStack(spacing: 0) {
          if tab.locked {
            // The lock icon, overridden with "mark as done": the page's "It's locked!" (Unlock / mark its subpages
            // done) is asked in the main window, so the page goes back there first.
            Button {
              app.effects.returnFromMiniWindow(tab)
              app.actions.removeTab(tab)
            } label: {
              Image(systemName: "lock.fill")
            }
            .buttonStyle(TabBindingButtonStyle(hovering: $hoveringLock))
            .topBarToolTip([TopBarToolTip("Unlock page")])
            .accessibilityIdentifier("miniWindow.done")
          } else {
            MiniWindowDoneButton(tab: tab, hovering: $hoveringDone)
          }
          Button { app.effects.returnFromMiniWindow(tab) } label: {
            Image(systemName: "pip.exit").scaleEffect(x: -1)
          }
          .buttonStyle(TabBindingButtonStyle(hovering: $hoveringExit))
          .topBarToolTip([TopBarToolTip("Close mini-window", shortcut: TopBarShortcut.toggleMainPagePopOut)])
          .accessibilityIdentifier("miniWindow.popOutExit")
          .e2eFrame("miniWindow.popOutExit.\(tab.id.uuidString)")
        }
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 8)
    .frame(maxWidth: .infinity, maxHeight: 35)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(TopBarWindowChrome(onHover: { showWorkspaceTitle = $0 }, alwaysShowTopBar: true, setAlwaysShowTopBar: nil))
    .nativeZoomButtonHost()
  }
}

/// Header of a mini-window opened for a link from another app: 40 pt, no
/// window controls. Left: "↖ <workspace icon>" — the page's workspace — which expands to "Open in <workspace>" plus a
/// ⌄ list of every workspace while the left of the header is hovered; clicking it shows the page there in the main
/// window. Centre: back, favicon + title (click copies the link), forward. Right: Done.
struct ExternalMiniWindowHeaderView: View {
  let tab: BrowserTab

  @State private var hoveringDone = false
  @State private var hoveringLeft = false
  @State private var openInWidth: CGFloat = 0

  var body: some View {
    ZStack(alignment: .leading) {
      HStack(spacing: 5) {
        // The "Open in" button's room; hovering it (or the button over it) expands the button.
        Color.clear
          .frame(minWidth: openInWidth)
          .layoutPriority(-1)
          .background(HoverTrackingSurface { hoveringLeft = $0 })
        if app.runtime.canGoBack(tab) {
          MiniWindowNavigationButton(tab: tab, forward: false)
            .padding(.vertical, 8)
        }
        MiniWindowTitle(tab: tab, strikethrough: hoveringDone, external: true)
          .padding(.vertical, 5)
        if tab.liveState.canGoForward {
          MiniWindowNavigationButton(tab: tab, forward: true)
            .padding(.vertical, 8)
        }
        Color.clear
          .frame(minWidth: 30)
          .layoutPriority(-1)
      }
      .lineLimit(1)
      .font(.body)

      HStack(spacing: 5) {
        OpenInButton(tab: tab, hoveringLeft: hoveringLeft)
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { openInWidth = $0 }
        Spacer(minLength: 15)
        MiniWindowDoneButton(tab: tab, hovering: $hoveringDone)
          .padding(8)
      }
    }
    .frame(maxWidth: .infinity)
    .frame(height: 40)
    .background(TopBarWindowChrome(onHover: { _ in }, alwaysShowTopBar: true, setAlwaysShowTopBar: nil))
    .animationWrapper(.fastSnap, value: hoveringLeft)
    .animationWrapper(.fastSnap, value: openInWidth)
    .animationWrapper(.fastSnap, value: app.runtime.canGoBack(tab) || tab.liveState.canGoForward)
  }

  @Environment(AppState.self) private var app
}

// MARK: - Pieces

/// Favicon + title, struck through while Done is hovered; click copies the link. The internal
/// header's is primary@80 % with a desaturating favicon and can lead with "<workspace icon> <workspace> /"; the
/// external header's takes the tab-action text colour.
private struct MiniWindowTitle: View {
  let tab: BrowserTab
  let strikethrough: Bool
  var external = false
  var workspace: Workspace?

  @Environment(AppState.self) private var app
  @State private var hovering = false

  var body: some View {
    HStack(alignment: .center, spacing: 5) {
      if let workspace {
        HStack(spacing: 5) {
          SidebarIconView(icon: workspace.workspaceIcon, font: .body.weight(.medium), size: workspace.workspaceIcon.isIconLike ? 20 : 16,
                          imageCornerRadius: 4)
          Text(workspace.displayTitle).foregroundStyle(.secondary)
          Text("/").foregroundStyle(Color.secondary.opacity(0.3))
        }
        .transition(.offset(x: 20).combined(with: .opacity))
      }
      HStack(alignment: .center, spacing: external ? 5 : 8) {
        TabFaviconView(tab: tab, size: 15)
          .saturation(external ? 1 : strikethrough ? 0.2 : 1.1)
          .animationWrapper(.easeInOut(duration: 0.2).delay(strikethrough ? 0.2 : 0), value: strikethrough)
        Text(tab.titleForTabRow)
          .foregroundStyle(Color.primary.opacity(external ? (hovering ? 0.6 : 0.4) : 0.8))
          .truncationMode(.tail)
          .layoutPriority(-1)
          .contentAnimatedStrikethrough(strikethrough, color: Color.primary.opacity(0.7))
      }
    }
    .lineLimit(1)
    .font(.body.weight(.medium))
    .padding(.horizontal, external ? 8 : 5)
    .tabActionStyle(.text, hovering: $hovering)
    .contentShape(Rectangle())
    .onTapGesture { copyLink() }
    .topBarToolTip([TopBarToolTip("Copy link", shortcut: TopBarShortcut.copyLinkMainPage)])
    .accessibilityIdentifier("miniWindow.title")
    .e2eFrame("miniWindow.title.\(tab.id.uuidString)")
  }

  private func copyLink() {
    guard let url = tab.url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    app.toasts.post(Toast(title: "Copied link", text: url.host() ?? url.absoluteString, icon: "link", iconColorRole: .accent))
  }
}

/// Old `DonePageIcon` (`tipPosition: .top`): marks the page done, which closes the mini-window.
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
    .topBarToolTip([TopBarToolTip("Mark as done", shortcut: TopBarShortcut.doneMainPage)])
    .accessibilityIdentifier("miniWindow.done")
    .e2eFrame("miniWindow.done.\(tab.id.uuidString)")
    // Gone under the pointer (the page locked): no "exited" may come.
    .onDisappear { hovering = false }
  }
}

/// Back and forward, each only while possible.
private struct MiniWindowNavigationButtons: View {
  let tab: BrowserTab
  @Environment(AppState.self) private var app

  var body: some View {
    HStack(spacing: 0) {
      if app.runtime.canGoBack(tab) { MiniWindowNavigationButton(tab: tab, forward: false) }
      if tab.liveState.canGoForward { MiniWindowNavigationButton(tab: tab, forward: true) }
    }
    .animationWrapper(.fastSnap, value: app.runtime.canGoBack(tab) || tab.liveState.canGoForward)
  }
}

/// A back / forward chevron: click navigates, holding 0.5 s opens the history menu.
private struct MiniWindowNavigationButton: View {
  let tab: BrowserTab
  let forward: Bool
  @Environment(AppState.self) private var app
  @State private var hovering = false

  var body: some View {
    Image(systemName: "chevron.left")
      .rotationEffect(.degrees(forward ? 180 : 0))
      .tabActionStyle(.icon, hovering: $hovering)
      .frame(width: Metrics.leftIconWidth)
      .overlay(TopBarHistoryButtonSurface(
        onHover: { hovering = $0 },
        onClick: { forward ? app.runtime.goForward(tab) : app.runtime.goBack(tab) },
        onLongPress: { view, event in HistoryMenu.show(tab: tab, forward: forward, app: app, in: view, event: event) }))
      .topBarToolTip([TopBarToolTip(forward ? "Go forward" : "Go back", shortcut: forward ? TopBarShortcut.goForward : TopBarShortcut.goBack)],
                     externalHover: hovering)
      .transition(.scale.combined(with: .opacity))
      .accessibilityIdentifier(forward ? "miniWindow.forward" : "miniWindow.back")
  }
}

/// Traffic lights acting on the mini-window hosting them (old `AppVisibilityButtons(style: .colored, tab:)`): close
/// returns the page to the main window, minimise, and the system's zoom button (hover = macOS's
/// window menu, click = full screen, ⌥-click zooms). Grey while the window isn't key, like the main window's.
private struct MiniWindowTrafficLights: View {
  let tab: BrowserTab
  let isKey: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    HStack(spacing: Metrics.stoplightSpacing) {
      MiniWindowTrafficLightButton(color: .accentComplement, icon: "multiply", isKey: isKey, identifier: "miniWindow.trafficLights.close") {
        app.effects.returnFromMiniWindow(tab)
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

// MARK: - Open in

/// Old `OpenInSelectorButton`: "↖ <icon>", expanded to "↖ Open in <workspace> <icon>" + ⌄ while the left of the header
/// (or the list) is up. The button shows the page in its workspace in the main window; ⌄ lists the workspaces.
private struct OpenInButton: View {
  let tab: BrowserTab
  let hoveringLeft: Bool

  @Environment(AppState.self) private var app
  @State private var showList = false
  @State private var hoveringOpenIn = false
  @State private var hoveringChevron = false

  var body: some View {
    let expanded = hoveringLeft || showList
    HStack(spacing: 3) {
      if let workspace = tab.workspace {
        Button { app.effects.returnFromMiniWindow(tab) } label: {
          HStack(alignment: .center, spacing: 0) {
            Image(systemName: "arrow.up.left")
              .font(.system(size: 13, weight: .bold))
              .foregroundStyle(Color.primary.opacity(0.4))
              .padding(.trailing, expanded ? 5 : 3)
            if expanded {
              Text("Open in ") + Text("\(workspace.displayTitle) ").font(.system(size: 13, weight: .medium))
            }
            OpenInWorkspaceIcon(workspace: workspace, size: 13)
          }
          .lineLimit(1)
          .foregroundStyle(.secondary)
          .frame(maxHeight: .infinity)
          .padding(.leading, 5)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, 3)
        .background(Color.secondary.opacity(hoveringOpenIn ? 0.15 : 0))
        .smoothCornerRadius(5)
        .onHover { hoveringOpenIn = $0 }
        .accessibilityIdentifier("miniWindow.openIn")
        .e2eFrame("miniWindow.openIn.\(tab.id.uuidString)")

        if expanded {
          Button { showList = true } label: { Image(systemName: "chevron.down").foregroundStyle(.secondary) }
            .buttonStyle(TabBindingButtonStyle(hovering: .constant(hoveringChevron || showList)))
            .opacity(hoveringLeft ? 0.7 : 1)
            .background(Color.secondary.opacity(hoveringChevron ? 0.15 : 0))
            .smoothCornerRadius(5)
            .onHover { hoveringChevron = $0 }
            .popover(isPresented: $showList, arrowEdge: .bottom) {
              OpenInWorkspaceList(tab: tab) { workspace, remember in
                showList = false
                app.effects.openInWorkspace(tab, workspace, remember: remember)
              }
              .environment(app)
              .environment(app.palette)
            }
            .accessibilityIdentifier("miniWindow.openIn.list")
            .e2eFrame("miniWindow.openIn.list.\(tab.id.uuidString)")
        }
      }
    }
    .frame(height: 24)
    .padding(8)
  }
}

/// Old `OpenInSelectorButton` popover: the page's workspace first ("– default"), then every other one; hovering a row
/// shows "Go" ("Save and Go" with "Remember for <host>" on, which makes it the site's workspace for links from other
/// apps).
private struct OpenInWorkspaceList: View {
  let tab: BrowserTab
  let go: (Workspace, Bool) -> Void

  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var remember = false

  var body: some View {
    let current = tab.workspace
    // Only workspaces the page can move to (none across the private browsing boundary, `BrowserActions.canMove`).
    let workspaces = (current.map { [$0] } ?? []) + app.library.workspacesArray.filter { $0 !== current && app.actions.canMove(tab, to: $0) }
    VStack(alignment: .leading, spacing: 5) {
      ScrollView(.vertical, showsIndicators: false) {
        VStack(spacing: 0) {
          ForEach(workspaces) { workspace in
            OpenInWorkspaceRow(workspace: workspace, isDefault: !remember && workspace === current, remember: remember) {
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
    .frame(maxHeight: 250)
    .background(palette.background.padding(-60))
    .accessibilityIdentifier("miniWindow.openIn.popover")
  }
}

private struct OpenInWorkspaceRow: View {
  let workspace: Workspace
  let isDefault: Bool
  let remember: Bool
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
            .foregroundStyle(isDefault || hovering ? Color.primary : Color.secondary)
          if isDefault {
            Text(" – default").foregroundStyle(.secondary)
          }
        }
        .font(.body.weight(.medium))
        .lineLimit(1)
        Spacer(minLength: 0)
        if hovering {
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
      .background(palette.accent.opacity(hovering ? 0.1 : 0))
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

/// Geometric hover over its frame (an `NSTrackingArea`): not blocked by the controls drawn on
/// top of it, and click-through.
private struct HoverTrackingSurface: NSViewRepresentable {
  var onHover: @MainActor (Bool) -> Void

  func makeNSView(context: Context) -> PassthroughTrackingNSView { PassthroughTrackingNSView() }
  func updateNSView(_ view: PassthroughTrackingNSView, context: Context) { view.onHover = onHover }
}

private final class PassthroughTrackingNSView: TopBarTrackingNSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
