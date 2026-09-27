import AppKit
import DewCore
import SwiftUI

/// Section header (`TabList/TabListDivider.swift`): label 14 pt medium, section colour when that area has focus
/// (else secondary@0.8, via white × colorMultiply), icon only when focused; padding h10 t8 b2, height 34.
struct TabListDividerView: View {
  let section: TabListSection
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette

  private var title: String {
    switch section {
    case .main: return "Main"
    case .side: return "Side"
    }
  }

  private var icon: String? {
    let splitSide = app.splitScreenShowsSideTab
    switch section {
    case .main: return splitSide ? "rectangle.lefthalf.inset.fill" : "rectangle.inset.fill"
    case .side: return "rectangle.righthalf.inset.fill"
    }
  }

  private var isFocused: Bool {
    let focus = app.currentWorkspace?.liveState.focusedOn
    switch section {
    case .main: return focus == .primary
    case .side: return focus == .secondary
    }
  }

  private var color: Color {
    guard isFocused else { return Color.secondary.opacity(0.8) }
    switch section {
    case .side: return palette.accentAlt
    case .main: return palette.accent
    }
  }

  var body: some View {
    HStack(spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Text(title).lineLimit(1)
        if isFocused, let icon {
          Image(systemName: icon)
            .aspectRatio(1, contentMode: .fill)
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
        }
        Spacer()
      }
      .font(.system(size: 14).weight(.medium))
      .foregroundColor(.white)
      .colorMultiply(color)
      .animationWrapper(.interactiveSpring(), value: isFocused)
    }
    .padding(.horizontal, 10)
    .padding(.top, 8)
    .padding(.bottom, 2)
    .frame(height: 34)
    .background(palette.background)
  }
}

/// "Drop a page here …" (`TabList/EmptyTabsDropArea.swift`): body medium centred, colour section.highlighted(.mild),
/// padding 18, bg section@0.1, r5, 4 pt stroke while a page hovers it, 5 pt top padding.
struct EmptyTabsDropAreaView: View {
  let section: TabListSection
  let isTargeted: Bool
  /// Empty Quick's own line (`EmptyAreaCopy.quick`).
  var quick = false
  @Environment(Palette.self) private var palette

  var body: some View {
    let color = sidebarSectionColor(section, palette: palette)
    Text(EmptyAreaCopy.text(for: section))
      .font(.system(.body).weight(.medium))
      .multilineTextAlignment(.center)
      .foregroundColor(color.highlighted(.mild))
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .center)
      .background(color.opacity(0.1))
      .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(color.opacity(isTargeted ? 1 : 0), lineWidth: 4))
      .smoothCornerRadius(5)
      .padding(.top, 5)
      .onChange(of: isTargeted) { _, targeted in
        if targeted { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
      }
  }
}

/// "New Page" / "New Side Page" (`CreatePageButton`, TabRow.swift): opacity 0.4 → 1 on hover, hover bg icon@0.1, r10,
/// easeInOut 0.2; invisible during any drag (but still a drop target); hidden when the section already holds a fresh New
/// Page. `section == nil` is the empty-workspace button; it is always there.
struct CreatePageButtonView: View {
  let section: TabListSection?
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette
  @State private var hovering = false

  private var inSide: Bool { section == .side }
  private var hasFreshNewPage: Bool {
    guard let ws = app.currentWorkspace else { return false }
    return (inSide ? ws.secondaryTabs : ws.primaryTabs).contains(where: \.isFreshNewPage)
  }

  var body: some View {
    let iconColor = hovering ? (inSide ? palette.accentAlt : palette.accent) : Color.secondary
    VStack {
      if !hasFreshNewPage {
        Button { app.actions.newPage(inSide: inSide) } label: {
          HStack(spacing: 10) {
            Image(systemName: "plus")
              .font(.title3.weight(.medium))
              .frame(width: 15)
              .foregroundColor(iconColor)
            Text("New \(inSide ? "Side " : "")Page")
              .foregroundColor(.secondary)
            Spacer()
          }
          .padding(.leading, 10)
          .frame(height: Metrics.tabPillHeight)
          .contentShape(Rectangle())
          .opacity(hovering ? 1 : 0.4)
          .background(iconColor.opacity(hovering ? 0.1 : 0))
          .smoothCornerRadius(10)
        }
        .buttonStyle(.plain)
        .help("or just use \(inSide ? "⇧⌘T" : "⌘T")")
        .onHover { hovering = $0 && !app.sidebar.isDragging }
        .padding(.vertical, 2)
        .opacity(app.sidebar.isDragging ? 0 : 1)
        .animationWrapper(.easeInOut(duration: 0.2), value: hovering)
        .accessibilityIdentifier(inSide ? "sidebar.newSidePage" : "sidebar.newPage")
      }
    }
  }
}

/// Floating drag preview (`TabDragPreview.swift`): row card (36 pt, ≤ 250 wide, palette background, r10 continuous,
/// shadow primary@0.2 r3), stacked second card + count badge for multi-drags; outside the window it morphs into a
/// mini-window mock (170×165, r5, three 7 pt lights, 30 pt favicon, title) with `.spring()`.
struct TabDragPreviewView: View {
  let session: TabDragSession
  let width: CGFloat
  @Environment(Palette.self) private var palette
  @State private var showStack = false

  private var count: Int { session.roots.count + session.selectedTabs.filter { $0.parent.map(session.isSelected) ?? false }.count }

  var body: some View {
    let tab = session.draggingTab
    let multi = session.selectedTabs.count > 1
    ZStack(alignment: .top) {
      if !session.isOutsideWindow {
        ZStack(alignment: .topTrailing) {
          if multi && showStack {
            card(tab).offset(x: 5, y: 5).opacity(0.8)
          }
          card(tab)
          if multi && showStack {
            badge.offset(x: 8, y: -8)
              .transition(.scale.animation(.spring(response: 0.1, blendDuration: 0.2)))
          }
        }
        .frame(width: width, height: Metrics.tabPillHeight)
        .transition(.maskedScaleY(anchor: .top).combined(with: .opacity))
      } else {
        ZStack(alignment: .topTrailing) {
          if multi && showStack { miniWindow(tab).offset(x: 8, y: 8).opacity(0.8) }
          miniWindow(tab)
          if multi && showStack { badge.offset(x: 8, y: -8) }
        }
        .transition(.scale(scale: 0.3, anchor: .top).combined(with: .opacity))
      }
    }
    .padding(.top, 0)
    .animation(.spring(), value: session.isOutsideWindow)
    .environment(\.colorScheme, palette.preferredColorScheme ?? .light)
    .onAppear { DispatchQueue.main.async { withAnimation(.interactiveSpring()) { showStack = true } } }
  }

  private func card(_ tab: BrowserTab) -> some View {
    HStack(spacing: 0) {
      TabFaviconView(tab: tab).frame(width: Metrics.leftIconWidth)
      Text(tab.titleForTabRow).lineLimit(1).truncationMode(.tail).font(.body)
      Spacer(minLength: 0)
    }
    .padding(.leading, 5)
    .padding(.trailing, 10)
    .frame(height: Metrics.tabPillHeight)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(palette.background)
      .shadow(color: .primary.opacity(0.2), radius: 3))
  }

  private var badge: some View {
    Text("\(session.roots.count)")
      .font(.system(size: 14))
      .foregroundColor(palette.background)
      .frame(width: 20, height: 20)
      .background(Circle().fill(palette.accent))
  }

  private func miniWindow(_ tab: BrowserTab) -> some View {
    VStack(spacing: 10) {
      HStack(spacing: 4) {
        Circle().fill(Color.accentComplement).frame(width: 7, height: 7)
        Circle().fill(Color.accentMain).frame(width: 7, height: 7)
        Circle().fill(Color.accentSide).frame(width: 7, height: 7)
        Spacer()
      }
      .padding(8)
      Spacer(minLength: 0)
      TabFaviconView(tab: tab, size: 30)
      Text(tab.titleForTabRow).font(.caption).lineLimit(2).multilineTextAlignment(.center).padding(.horizontal, 10)
      Spacer(minLength: 0)
    }
    .frame(width: 170, height: 165)
    .background(RoundedRectangle(cornerRadius: 5).fill(Color.staticBackground.darken(by: 0.2)))
    .shadow(color: .primary.opacity(0.2), radius: 3)
  }
}
