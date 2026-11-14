import DewCore
import SwiftUI

struct RecentPagesSwitcherView: View {
  let env: CommandEnvironment
  let maxHeight: CGFloat
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text("Recent pages")
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(Array(env.recentPages.pages.enumerated()), id: \.element.id) { index, snapshot in
              let page = env.context.tab(snapshot.id) ?? snapshot
              Button { env.commitRecentPage(index: index) } label: {
                HStack(spacing: 12) {
                  // The bar's row: a light plate behind near-black favicons in dark mode.
                  CommandRowIcon(icon: page.rowIcon)
                    .background { DarkFaviconPlate(icon: page.rowIcon) }
                  Text(page.rowTitle).lineLimit(1)
                  if page.workspaceID != env.context.currentWorkspaceID,
                     let workspace = env.context.workspaces.first(where: { $0.id == page.workspaceID }) {
                    HStack(spacing: 4) {
                      Text("–")
                      IconGlyph(icon: workspace.iconSpec, color: .secondary, font: .system(size: 12), size: 16)
                      Text(workspace.title).lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                  }
                  Spacer(minLength: 0)
                  if page.isCapturingCamera { Image(systemName: "video.fill").accessibilityLabel("Using camera") }
                  if page.isCapturingMicrophone { Image(systemName: "mic.fill").accessibilityLabel("Using microphone") }
                }
                .font(.system(size: 13))
                .padding(.horizontal, 12)
                .frame(height: 45)
                .contentShape(Rectangle())
                .background {
                  if env.recentPages.highlightedIndex == index { LazySearchHighlight(tint: nil) }
                }
              }
              .buttonStyle(.dewPlain)
              .environment(\.commandImagesOffline, page.isPrivate)
              .id(index)
              .accessibilityAddTraits(env.recentPages.highlightedIndex == index ? .isSelected : [])
            }
          }
        }
        .frame(height: min(CGFloat(env.recentPages.pages.count * 45), max(45, maxHeight - 44)))
        .onAppear { proxy.scrollTo(env.recentPages.highlightedIndex) }
        .onChange(of: env.recentPages.highlightedIndex) { _, index in proxy.scrollTo(index) }
      }
    }
    .padding(8)
    // The command bar's card: its glass, the near-opaque light fill under it, its 14 pt corners and rim.
    .background(PanelGlass(rimInset: 1))
    .background(colorScheme == .light ? Color(white: 0.957).opacity(0.94) : Color.clear)
    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    .panelOverlay(showOverlay: true, cornerRadius: 14)
  }
}
