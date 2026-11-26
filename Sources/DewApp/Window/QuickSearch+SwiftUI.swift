import AppKit
import DewCore
import Observation
import SwiftUI

// SwiftUI's side of QuickSearch (QuickSearch.swift): kept apart so the AppKit twin compiles the
// rest without SwiftUI.

/// The panel's appearance, read in a body so it follows the palette while the bar stays open (a page's colours arriving,
/// the Mac's appearance flipping): read once in `show`, it stayed what it was then while the bar's glass took the new
/// frame colour.
private struct QuickSearchColorScheme: ViewModifier {
  let palette: Palette

  func body(content: Content) -> some View {
    content.preferredColorScheme(palette.resolvedColorScheme)
  }
}

/// The bar alone, filling the panel; the panel closes once the bar goes (Esc, a pick). Laid out at its own height
/// whatever the panel's (so the size it reports doesn't follow the panel's), which the panel then takes.
private struct QuickSearchPanelView: View {
  let system: CommandSystem
  /// The screen's room: on a short screen the bar is cut at the bottom rather than taller than the screen.
  let maxHeight: CGFloat
  let resized: @MainActor (CGSize) -> Void
  let closed: @MainActor () -> Void

  var body: some View {
    let modals = system.env.modals
    ZStack(alignment: .topTrailing) {
      if let modal = modals.modal, modal.isQuickSearch {
        let dimensions = ModalLayout.dimensions(for: modal)
        CommandModalContent(system: system, modal: modal, modalID: modals.modalID,
                            windowSize: CGSize(width: QuickSearchPanel.barWidth, height: maxHeight))
          .id(modals.modalID)
          .frame(width: dimensions.width.map { min($0, QuickSearchPanel.barWidth) }, height: dimensions.height)
          .fixedSize(horizontal: false, vertical: true)
          // Its size from its first layout on (`onGeometryChange` reported none for the glass bar).
          .background {
            GeometryReader { proxy in
              Color.clear
                .onAppear { resized(proxy.size) }
                .onChange(of: proxy.size) { _, size in resized(size) }
            }
          }
          .compositingGroup()
          .glassPanelShadow()
          // At the screen's corner: on the right its shadow fades out within the inset, where the panel ends (above it
          // there is none; on the left and below, `shadowRoom`).
          .environment(\.panelShadowRoom, ShadowFade(trailing: QuickSearchPanel.cornerInset))
          .padding(.top, QuickSearchPanel.cornerInset)
          .padding(.trailing, QuickSearchPanel.cornerInset)
          .padding(.leading, QuickSearchPanel.shadowRoom)
          .padding(.bottom, QuickSearchPanel.shadowRoom)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
    .environment(\.commandEnvironment, system.env)
    .environment(\.commandImageCache, system.imageCache)
    .ignoresSafeArea()
    .onChange(of: modals.modal?.isQuickSearch == true) { _, shown in if !shown { Task { @MainActor in closed() } } }
  }
}

extension QuickSearchPanel {
  /// Room for the bar's shadow on its left and below it (above and right, it's at the screen's corner).
  static var shadowRoom: CGFloat { GlassPanelShadow<Rectangle>.reach }

  /// The panel's content: the command bar (`QuickSearchPanelView`), sized by the bar.
  func makePanelView(system: CommandSystem, app: AppState, maxHeight: CGFloat, resized: @escaping @MainActor (CGSize) -> Void,
                     closed: @escaping @MainActor () -> Void) -> NSView {
    let root = QuickSearchPanelView(system: system, maxHeight: maxHeight, resized: resized, closed: closed)
      .environment(app)
      .environment(app.palette)
      .modifier(QuickSearchColorScheme(palette: app.palette))
      .sidebarAnimationPolicy(app)
    let hosting = NSHostingView(rootView: root)
    hosting.sizingOptions = []
    return hosting
  }
}
