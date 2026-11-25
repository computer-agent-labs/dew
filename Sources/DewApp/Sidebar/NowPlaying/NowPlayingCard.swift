import AppKit
import DewCore
import SwiftUI

/// The player card, last in the sidebar: what a page this window isn't showing is playing, with its controls. One of
/// the sidebar's cards (`EmbossedCardBackground`, like the update card above it), as Arc's player is: one row at rest,
/// more with the pointer on it.
///
/// - **At rest**, one row: the page's icon (a button: to that page), previous, play / pause, next and the page's
///   speaker, spread from edge to edge, play / pause in the card's middle.
/// - **Hovered, or with one of its controls in keyboard focus,** it grows upward: who plays it (the artist, else the
///   site), small, above the title; then the page's icon, the title and ✕ on one line, a button to that page. In the
///   row below, the icon's place is taken by Picture in Picture for a page's video (Arc's button there), else by a
///   button to the page. ✕ stops the page's media and the card goes.
///
/// While the page plays music (sound, no video of its own, not muted), notes lift from its icon like smoke
/// (`NowPlayingNotes`; the first take's one still note is gone).
///
/// A title too long for its line runs once while it shows, then rests; it, the notes and the growing don't animate
/// under Reduce Motion.
struct NowPlayingCard: View {
  let tab: BrowserTab
  let session: PageMediaSession
  @Environment(AppState.self) private var app
  @Environment(\.sidebarShown) private var sidebarShown
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var hovering = false
  /// The card's control in keyboard focus (Full Keyboard Access), by its name: the card stays grown while one is.
  @FocusState private var focus: String?

  static let captionHeight: CGFloat = 14
  static let titleRowHeight: CGFloat = 20
  static let controlsRowHeight: CGFloat = 26
  static let iconSize: CGFloat = 16
  /// A control's box, and the icon's place: five across the row at the narrowest sidebar.
  static let controlWidth: CGFloat = 24
  /// From the card's side edges to its first and last boxes.
  static let sideInset: CGFloat = 7
  /// At rest: 6 + 26 + 6.
  static let restHeight: CGFloat = 38
  /// Grown, with its caption: 6 + 14 + 20 + 26 + 6.
  static let height: CGFloat = 72

  private var title: String { session.title.isEmpty ? tab.titleForTabRow : session.title }
  /// Who plays it, else the site.
  private var subtitle: String {
    if !session.artist.isEmpty { return session.artist }
    guard let host = tab.url?.host() else { return "" }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
  }

  /// Music, heard: the page plays sound with no video of its own, and isn't muted. What the notes say.
  private var playsMusic: Bool { session.isPlaying && !session.hasVideo && !tab.liveState.isMuted }

  /// The icon's top edge, from the card's: in the row at rest; grown, on the title's line (under who plays it).
  private func iconTop(grown: Bool) -> CGFloat {
    guard grown else { return 6 + (Self.controlsRowHeight - Self.iconSize) / 2 }
    return 6 + (subtitle.isEmpty ? 0 : Self.captionHeight) + (Self.titleRowHeight - Self.iconSize) / 2
  }

  var body: some View {
    let controller = app.nowPlaying!
    let grown = hovering || focus != nil
    VStack(spacing: 0) {
      if grown {
        titleRow(controller)
          .transition(.opacity)
      }
      controlsRow(controller, grown: grown)
    }
    .padding(.horizontal, Self.sideInset)
    // The same under the row at both sizes: it stays where it is while the card grows above it.
    .padding(.vertical, 6)
    .background { EmbossedCardBackground() }
    // Its buttons' tooltips go above the whole card, not over its own title row or ✕ (as the Update card's).
    .dewToolTipLane()
    // Over the card's top edge and the list's last points: nothing of theirs is taken (no layout, no clicks).
    .overlay(alignment: .topLeading) {
      NowPlayingNotes(rising: playsMusic && sidebarShown)
        .frame(width: NowPlayingNotes.size.width, height: NowPlayingNotes.size.height)
        .offset(x: Self.sideInset + Self.controlWidth / 2 - NowPlayingNotes.origin.x, y: iconTop(grown: grown) - NowPlayingNotes.origin.y)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    // With the list above it, which gives the card its room: one animation for both.
    // Pointer action: none — the hover look
    .onHover { inside in withAppAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) { hovering = inside } }
    // No exit comes when the sidebar slides away from under a still pointer: it would come back grown.
    .onChange(of: sidebarShown) { _, shown in if !shown { hovering = false } }
    .onDisappear { hovering = false }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(subtitle.isEmpty ? "Now playing, \(title)" : "Now playing, \(title), \(subtitle)")
    // ✕ only shows on the grown card: VoiceOver always has it.
    .accessibilityAction(named: "Stop and hide") { controller.dismiss() }
    .accessibilityIdentifier("sidebar.nowPlaying")
    .e2eFrame("sidebar.nowPlaying")
    .hintAnchor(.nowPlayingCard)
  }

  /// The grown card's two lines above the controls: who plays it, then the icon, the title and ✕.
  private func titleRow(_ controller: NowPlayingController) -> some View {
    Button { controller.open() } label: {
      VStack(alignment: .leading, spacing: 0) {
        if !subtitle.isEmpty {
          Text(subtitle)
            .font(.system(size: 11))
            .foregroundStyle(Color.primary.opacity(0.55))
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, Self.controlWidth + 5)
            .frame(maxWidth: .infinity, minHeight: Self.captionHeight, maxHeight: Self.captionHeight, alignment: .leading)
            .e2eFrame("sidebar.nowPlaying.subtitle")
        }
        HStack(spacing: 5) {
          TabFaviconView(tab: tab, size: Self.iconSize, cornerRadius: 3.5)
            .frame(width: Self.controlWidth)
            .e2eFrame("sidebar.nowPlaying.icon")
          MarqueeText(text: title, size: 12, weight: .medium, runs: sidebarShown && !reduceMotion)
            .foregroundStyle(Color.primary.opacity(0.85))
            .e2eFrame("sidebar.nowPlaying.title")
            // ✕'s room: the title ends before it.
            .padding(.trailing, Self.controlWidth)
        }
        .frame(height: Self.titleRowHeight)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    .dewPointerStyle(.link)
    .focused($focus, equals: "open")
    .accessibilityLabel("Go to the page")
    .accessibilityIdentifier("sidebar.nowPlaying.open")
    .e2eFrame("sidebar.nowPlaying.open")
    // Beside the button, not in its label (✕ takes its own click), on the title's line.
    .overlay(alignment: .bottomTrailing) {
      Button { controller.dismiss() } label: {
        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
      }
      .buttonStyle(.tabIcon)
      .frame(width: Self.controlWidth, height: Self.titleRowHeight)
      .focused($focus, equals: "close")
      .accessibilityLabel("Stop and hide")
      .accessibilityIdentifier("sidebar.nowPlaying.close")
      .e2eFrame("sidebar.nowPlaying.close")
      .dewToolTip([DewToolTip("Stop and hide")], side: .above)
    }
  }

  /// The row both sizes have: five places from edge to edge, play / pause in the card's middle. The first is the
  /// page's icon at rest; grown, where the icon has gone up to the title, it's Picture in Picture for a page's video
  /// (in or out), else a button to the page.
  private func controlsRow(_ controller: NowPlayingController, grown: Bool) -> some View {
    let muted = tab.liveState.isMuted
    let inPictureInPicture = tab.liveState.isInPictureInPicture
    return HStack(spacing: 0) {
      ZStack {
        if !grown {
          Button { controller.open() } label: {
            TabFaviconView(tab: tab, size: Self.iconSize, cornerRadius: 3.5)
              .frame(width: Self.controlWidth, height: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(.dewPlain)
          .dewPointerStyle(.link)
          // Not a keyboard stop: focus on it would grow the card, which takes it away. The row's next control grows the
          // card, and the title above it goes to the page.
          .focusable(false)
          .accessibilityLabel("Go to the page")
          .e2eFrame("sidebar.nowPlaying.restIcon")
          .transition(.opacity)
        } else if session.hasVideo {
          // Only for a video of the page itself, where the toggle looks (`PageMediaSession.hasVideo`): a frame's video,
          // in Picture in Picture or not, isn't its to move.
          control(inPictureInPicture ? "pip.exit" : "pip.enter", inPictureInPicture ? "Back from Picture in Picture" : "Picture in Picture",
                  id: inPictureInPicture ? "pipExit" : "pip") { controller.togglePictureInPicture() }
            .transition(.opacity)
        } else {
          control("arrow.uturn.left", "Go to the page", id: "page") { controller.open() }
            .transition(.opacity)
        }
      }
      Spacer(minLength: 0)
      control("backward.fill", "Previous track", id: "previous", enabled: session.canGoPrevious) { controller.previous() }
      Spacer(minLength: 0)
      control(session.isPlaying ? "pause.fill" : "play.fill", session.isPlaying ? "Pause" : "Play", id: "play") { controller.togglePlay() }
      Spacer(minLength: 0)
      control("forward.fill", "Next track", id: "next", enabled: session.canGoNext) { controller.next() }
      Spacer(minLength: 0)
      control(muted ? "speaker.slash.fill" : "speaker.wave.2.fill", muted ? "Unmute page" : "Mute page", id: "mute") { controller.toggleMute() }
    }
    .frame(height: Self.controlsRowHeight)
  }

  /// A button of the row. Previous and next stay in place, dimmed, on a page that takes neither: the row never
  /// rearranges under the pointer.
  private func control(_ symbol: String, _ label: String, id: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: 12, weight: .bold))
    }
    .buttonStyle(.tabIcon)
    .frame(width: Self.controlWidth, height: 24)
    .focused($focus, equals: id)
    .disabled(!enabled)
    .allowsHitTesting(enabled)
    .opacity(enabled ? 1 : 0.35)
    .accessibilityLabel(label)
    .accessibilityIdentifier("sidebar.nowPlaying.\(id)")
    .e2eFrame("sidebar.nowPlaying.\(id)")
    .dewToolTip(enabled ? [DewToolTip(label)] : [], side: .above)
  }
}

/// The card in its place under the sidebar's column, for the window's page of the moment; nothing without one. It slides
/// up from the bottom edge and pushes the list up, as the sidebar's other cards do (animated by `SidebarView`, with the
/// column above it).
struct NowPlayingSlot: View {
  @Environment(AppState.self) private var app

  var body: some View {
    let controller = app.nowPlaying!
    let card = controller.card
    VStack(spacing: 0) {
      if let card, let tab = controller.tab {
        NowPlayingCard(tab: tab, session: card.session)
          .padding(.top, 8)
          // Level with the last workspace tile, as the column's last card is without the player.
          .padding(.bottom, app.workspaceRow.isOn ? 0 : TabColumnView.bottomInset)
          .transition(.move(edge: .bottom).combined(with: .opacity))
          // One card per page: another page's slides in as a new one.
          .id(card.id)
      }
    }
  }
}

/// One line that truncates at rest and, while `runs`, slides once to its end (30 pt a second, after a beat) and waits
/// there; back at once when `runs` ends. A text that fits never moves.
private struct MarqueeText: View {
  let text: String
  let size: CGFloat
  let weight: Font.Weight
  let runs: Bool
  @State private var textWidth: CGFloat = 0
  @State private var boxWidth: CGFloat = 0

  var body: some View {
    let overflow = (max(0, textWidth - boxWidth)).rounded()
    let running = runs && overflow > 1
    Text(text)
      .font(.system(size: size, weight: weight))
      .lineLimit(1)
      .truncationMode(.tail)
      .frame(maxWidth: .infinity, alignment: .leading)
      .opacity(running ? 0 : 1)
      .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { boxWidth = $0 }
      .overlay(alignment: .leading) {
        if running {
          // A new run for another text or another width (the row gives ✕ its room): from the start again.
          MarqueeRun(text: text, size: size, weight: weight, overflow: overflow)
            .id("\(text)\(overflow)")
        }
      }
      .clipped()
      // The whole line's width, measured off screen.
      .background {
        Text(text)
          .font(.system(size: size, weight: weight))
          .lineLimit(1)
          .fixedSize()
          .hidden()
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { textWidth = $0 }
      }
  }
}

/// One pass of a `MarqueeText`: the whole line, from its start to its end.
private struct MarqueeRun: View {
  let text: String
  let size: CGFloat
  let weight: Font.Weight
  let overflow: CGFloat
  @State private var atEnd = false

  var body: some View {
    Text(text)
      .font(.system(size: size, weight: weight))
      .lineLimit(1)
      .fixedSize()
      .offset(x: atEnd ? -overflow : 0)
      // motion: as designed — the title scrolls at a reading speed (30 pt/s), not a move's length
      .animation(.linear(duration: Double(overflow) / 30).delay(0.35), value: atEnd)
      .onAppear { atEnd = true }
  }
}
