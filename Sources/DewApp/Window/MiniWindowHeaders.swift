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
  /// A link's ⌄ list (nil for a page popped out from the sidebar).
  let workspaceList: MiniWindowWorkspaceList?

  @State private var hoveringDone = false

  /// The page card's top (`MiniWindowRootView`): the buttons' 36 pt pill (a page row's) 5 pt down and 5 pt above the card,
  /// the 30 pt title pill centred on it.
  static let height: CGFloat = 46

  var body: some View {
    HStack(spacing: 10) {
      if !window.isFullScreen {
        MiniWindowTrafficLights(tab: tab, isKey: window.looksKey)
      }
      TitleBarPill(tab: tab, side: false, showsWorkspace: !window.external, miniWindow: true,
                   strikethrough: hoveringDone && !tab.locked && !tab.isApplet)
        .frame(minWidth: 0, maxWidth: .infinity)
      MiniWindowActions(tab: tab, window: window, workspaceList: workspaceList, hoveringDone: $hoveringDone)
    }
    .frame(height: Metrics.tabPillHeight)
    .padding(.horizontal, 12)
    .padding(.top, 5)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(TopBarWindowChrome(onHover: { _ in }, alwaysShowTopBar: true, setAlwaysShowTopBar: nil, identifier: "miniWindow.dragStrip"))
    .nativeZoomButtonHost()
  }
}

/// The header's ways out, one group: ✓ (or the lock), then the pop-in icon, or "Keep in <workspace>" + ⌄. Laid out like
/// a page row's buttons: 25 pt icons side by side in a 36 pt pill with 5 pt around them, on the update card's embossed
/// background. A thin divider between two buttons melds into the hover fill of either (2026-10-29).
private struct MiniWindowActions: View {
  let tab: BrowserTab
  let window: MiniWindowState
  let workspaceList: MiniWindowWorkspaceList?
  @Binding var hoveringDone: Bool

  @Environment(AppState.self) private var app
  @State private var hoveringLock = false
  @State private var hoveringExit = false
  @State private var hoveringKeep = false
  @State private var hoveringChevron = false

  var body: some View {
    HStack(spacing: 0) {
      if tab.locked {
        // A lock icon in Done's place: a locked page isn't marked as done from a mini-window, it goes back to the main
        // window, as D takes it.
        Button {
          app.effects.returnFromMiniWindow(tab)
        } label: {
          Image(systemName: "lock.fill")
        }
        .buttonStyle(MiniWindowActionButtonStyle(hovering: $hoveringLock))
        .frame(width: Metrics.leftIconWidth)
        .dewToolTip([DewToolTip("Locked: back to the main window", shortcut: app.keycaps(.doneMainPage))], externalHover: hoveringLock)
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
        if let workspaceList {
          WorkspaceListChevron(list: workspaceList, open: window.showWorkspaceList, hovering: $hoveringChevron)
            .accessibilityIdentifier("miniWindow.openIn.list")
            .e2eFrame("miniWindow.openIn.list.\(tab.id.uuidString)")
        }
      } else {
        divider(hidden: doneHovered || hoveringExit)
        Button { app.effects.returnFromMiniWindow(tab) } label: {
          Image(systemName: "pip.exit").scaleEffect(x: -1)
        }
        .buttonStyle(MiniWindowActionButtonStyle(hovering: $hoveringExit))
        .frame(width: Metrics.leftIconWidth)
        .dewToolTip([DewToolTip("Back to the main window", shortcut: app.keycaps(.toggleMainPagePopOut))], externalHover: hoveringExit)
        .accessibilityIdentifier("miniWindow.popOutExit")
        .e2eFrame("miniWindow.popOutExit.\(tab.id.uuidString)")
      }
    }
    .frame(height: Metrics.tabPillHeight - 2 * Metrics.tabPadding)
    .padding(Metrics.tabPadding)
    .background { EmbossedCardBackground(stepsUp: false) }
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

  /// "Keep in <workspace> <workspace icon>": the page stays in that workspace and shows in the main window (⌥O). The
  /// icon ends the sentence (2026-11-29); a long name truncates before it.
  private func keepButton(_ workspace: Workspace) -> some View {
    Button { app.effects.returnFromMiniWindow(tab) } label: {
      HStack(spacing: 4) {
        Text("Keep in")
        Text(workspace.displayTitle).lineLimit(1)
        OpenInWorkspaceIcon(workspace: workspace, size: 13)
      }
      .padding(.horizontal, 6)
      .frame(maxWidth: 240)
      .contentShape(Rectangle())
    }
    // A page row's text action (13 pt, primary 50 % → 60 % hovered, the same hover fill as the icons).
    .buttonStyle(MiniWindowActionButtonStyle(style: .text, hovering: $hoveringKeep))
    .dewToolTip([DewToolTip("Keep it in the main window", shortcut: app.keycaps(.toggleMainPagePopOut))], externalHover: hoveringKeep)
    .accessibilityIdentifier("miniWindow.openIn")
    .e2eFrame("miniWindow.openIn.\(tab.id.uuidString)")
  }
}

/// Old `DonePageIcon`: marks the page done, which closes the mini-window. An applet isn't marked as done: it goes back to
/// the main window, as D takes it (2026-11-10).
private struct MiniWindowDoneButton: View {
  let tab: BrowserTab
  @Binding var hovering: Bool
  @Environment(AppState.self) private var app

  var body: some View {
    Button {
      if tab.isApplet { app.effects.returnFromMiniWindow(tab) } else { app.markDoneByPointer([tab]) }
      hovering = false
    } label: {
      Image(systemName: "checkmark")
    }
    .buttonStyle(MiniWindowActionButtonStyle(hovering: $hovering))
    // Its own width: in the header's fixed-size group the style's flexible 25 pt would shrink to the glyph.
    .frame(width: Metrics.leftIconWidth)
    .dewToolTip([DewToolTip(tab.isApplet ? "Done: back to the main window" : "Mark as done", shortcut: app.keycaps(.doneMainPage))],
                externalHover: hovering)
    .accessibilityIdentifier("miniWindow.done")
    .e2eFrame("miniWindow.done.\(tab.id.uuidString)")
    // Gone under the pointer (the page locked): no "exited" may come.
    .onDisappear { hovering = false }
  }
}

/// A header button: a page row's action look (`tabActionStyle`: hover fill, pointing hand), its glyph or words
/// shrinking while held and springing back. Its hover (the fill, and
/// the tooltip through `externalHover`) also comes from an AppKit tracking area (`MiniWindowHoverSurface`).
struct MiniWindowActionButtonStyle: ButtonStyle {
  var style: TabActionStyle = .icon
  @Binding var hovering: Bool

  /// How far the label shrinks while held: words less than a glyph.
  static func pressedScale(_ style: TabActionStyle) -> CGFloat { style == .icon ? 0.85 : 0.95 }

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .pressShrink(configuration.isPressed, scale: Self.pressedScale(style))
      .tabActionStyle(style, hovering: $hovering)
      // The click area stays the button's full size while its label shrinks.
      .contentShape(Rectangle())
      .dewButtonPointer()
      .overlay(MiniWindowHoverSurface(onHover: { hovering = $0 }))
  }
}

/// The header button's hover from AppKit, as the ⌄ beside it and the title pill's back and forward have it: SwiftUI's
/// own hover (`onHover`, `pointerStyle`) can go dead for a whole mini-window while AppKit's tracking areas in it still
/// hear the pointer (measured on macOS 27.2: after a link's mini-window closed with the close light and typing in a
/// sign-in pop-up, a link that reached Dew without activating it — `open -g`, a launcher — opened one whose header showed
/// no hover fill, tooltip or pointing hand until the pointer left the window; AppKit areas over the same button, key-only
/// ones included, got every enter and move). Activating Dew or moving the keyboard away and back revived it only
/// sometimes, and would take focus; this changes nothing about focus. Hover only: clicks pass through to the button.
/// The title pill's zones and buttons and the close and minimise lights have theirs from it too, in a mini-window.
struct MiniWindowHoverSurface: NSViewRepresentable {
  /// Its pointing hand, over a button (SwiftUI's goes with its hover); not over a zone that only lights.
  var pointer = true
  var onHover: @MainActor (Bool) -> Void

  func makeNSView(context: Context) -> MiniWindowHoverNSView { MiniWindowHoverNSView() }

  func updateNSView(_ view: MiniWindowHoverNSView, context: Context) {
    view.onHover = onHover
    view.pointer = pointer
  }
}

final class MiniWindowHoverNSView: TopBarTrackingNSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A link from another app's first mini-window (once): where links open and the two ways out. And where the
/// page is kept, and that this site's links can always go to a workspace of its own.
struct MiniWindowExternalTip: View {
  let tab: BrowserTab
  let dismiss: () -> Void
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  var body: some View {
    let shortcuts = app.commandSystem?.env.shortcuts
    // Each half only with its key: a command without a shortcut has nothing to teach.
    let keys = [shortcuts?.glyphs(for: .toggleMainPagePopOut).map { "\($0) keeps it open" },
                shortcuts?.glyphs(for: .doneMainPage).map { "\($0) when you're done" }].compactMap { $0 }
    let home = tab.workspace?.displayTitle ?? "its workspace"
    // Not for a private page: rules are saved, and its site stays private (`openInWorkspace`).
    let site = tab.workspace?.isPrivate == true ? nil : LinkRule.siteText(for: tab.url)
    VStack(alignment: .leading, spacing: 5) {
      Text("Fresh from another app").font(.body.weight(.semibold))
      Text("Links from other apps open in this small window. This one is kept in \(home).")
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
      if let site {
        Text("Always want \(site) in one workspace? Pick it in the list up here and keep Remember on. That's a waypoint.")
          .font(.callout)
          .fixedSize(horizontal: false, vertical: true)
      }
      if !keys.isEmpty {
        Text(keys.joined(separator: " · "))
          .font(.callout)
          .opacity(0.8)
      }
    }
    // White where it reads on the accent; a light accent (Magic: a yellow or lime page) takes a dark ink.
    .foregroundStyle(Color.white.readable(on: palette.accent))
    .padding(.vertical, 9)
    .padding(.leading, 12)
    .padding(.trailing, 26)
    .frame(width: 290, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(palette.accent))
    .overlay(alignment: .topTrailing) {
      Button(action: dismiss) { Image(systemName: "xmark").font(.caption.weight(.bold)) }
        .buttonStyle(.dewPlain)
        .foregroundStyle(Color.white.readable(on: palette.accent, minimum: Contrast.icon, opacity: 0.8).opacity(0.8))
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
  /// The lights under the pointer, each from AppKit's hover; any one shows all three glyphs, as macOS's stoplights.
  @State private var hovered: Set<String> = []

  var body: some View {
    let glyphs = !hovered.isEmpty
    HStack(spacing: Metrics.stoplightSpacing) {
      MiniWindowTrafficLightButton(color: .accentComplement, icon: "multiply", label: "Close", isKey: isKey, glyphs: glyphs,
                                   identifier: "miniWindow.trafficLights.close", onHover: hover) {
        app.effects.closeMiniWindow(tab)
      }
      MiniWindowTrafficLightButton(color: Swatch.mandarin, icon: "minus", label: "Minimize", isKey: isKey, glyphs: glyphs,
                                   identifier: "miniWindow.trafficLights.minimize", onHover: hover) {
        app.effects.miniWindows.window(for: tab.id)?.miniaturize(nil)
      }
      MiniWindowTrafficLightButton(color: .accentSide, icon: "arrow.up.backward.and.arrow.down.forward", label: nil, isKey: isKey,
                                   glyphs: glyphs, identifier: "miniWindow.trafficLights.fullScreen", onHover: hover, action: nil)
    }
    .contentShape(RoundedRectangle(cornerRadius: (Metrics.stoplightSize + 10) / 2))
    .animationWrapper(.easeInOut(duration: 0.1), value: glyphs)
  }

  private func hover(_ identifier: String, _ inside: Bool) {
    if inside { hovered.insert(identifier) } else { hovered.remove(identifier) }
  }
}

private struct MiniWindowTrafficLightButton: View {
  let color: Color
  let icon: String
  /// What VoiceOver says (as the browser window's lights); nil for the fig light, whose system zoom button speaks for it.
  let label: String?
  let isKey: Bool
  /// The glyph shows: the pointer is on one of the three lights (`MiniWindowTrafficLights`).
  let glyphs: Bool
  let identifier: String
  /// This light's hover, by its identifier, to the group.
  let onHover: @MainActor (String, Bool) -> Void
  /// nil: the system's zoom button takes the clicks (`nativeZoomButton`).
  let action: (() -> Void)?

  private let size = Metrics.stoplightSize
  private var glyphSize: CGFloat { icon == "minus" ? (size / 2) * 2.squareRoot() : size / 2 }

  var body: some View {
    Group {
      if let action {
        Button(action: action) { light }
          .buttonStyle(.dewPlain)
          // Its glyph from AppKit's hover, as the fig light's (`nativeZoomButton`): SwiftUI's can go dead for a whole
          // mini-window (`MiniWindowHoverSurface`), its pointing hand with it.
          .overlay(MiniWindowHoverSurface(onHover: { onHover(identifier, $0) }))
          .accessibilityLabel(label ?? "")
      } else {
        light.nativeZoomButton { onHover(identifier, $0) }
          .accessibilityHidden(true)
      }
    }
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
        .foregroundStyle(Color(nsColor: StoplightGlyph.ink))
        .opacity(glyphs ? 1 : 0)
        .aspectRatio(contentMode: .fit)
        .frame(width: glyphSize, height: glyphSize)
    }
    .frame(width: size, height: size)
  }
}
