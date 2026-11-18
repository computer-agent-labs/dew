import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of PageHoverCardController (PageHoverCardController.swift): the card's view, kept apart so the AppKit
// twin compiles the controller without SwiftUI.

extension PageHoverCardController {
  /// The card's view for its window; `resized` hears its content's size as it changes.
  func makeCardContent(resized: @escaping @MainActor (CGSize) -> Void) -> NSView {
    let hosting = NSHostingView(rootView: PageHoverCardBubble(model: model, app: app, palette: app.palette, resized: resized))
    hosting.sizingOptions = []
    hosting.setAccessibilityElement(false)
    return hosting
  }

  /// A change to the card's content that fades in (the next row's content as the card moves over, the picture once it's
  /// decoded).
  func fadeCardContent(_ change: () -> Void) {
    // motion: at the app's length already — `PageHoverCardTiming` is scaled where it's defined
    withAnimation(.easeOut(duration: PageHoverCardTiming.fadeIn)) { change() }
  }

  /// The card's size for `info`, as it's drawn (`PageHoverCardBody.measure`).
  func measureCard(_ info: PageHoverCardInfo, cornerRadius: CGFloat) -> CGSize {
    PageHoverCardBody.measure(info, cornerRadius: cornerRadius)
  }
}

/// The card in its window: the tooltips' glass at a floating card's corner, filling the window (so it follows the
/// window as it moves over to the next row), the content on it from its top.
struct PageHoverCardBubble: View {
  let model: PageHoverCardModel
  let app: AppState
  let palette: Palette
  let resized: @MainActor (CGSize) -> Void

  var body: some View {
    let radius = PageHoverCardMetrics.cornerRadius(windowCornerRadius: app.layout.windowCornerRadius)
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    ZStack(alignment: .topLeading) {
      DewToolTipBackground(cornerRadius: radius)
      ZStack(alignment: .topLeading) {
        if let tab = model.tab {
          PageHoverCardBody(info: PageHoverCardInfo(tab: tab, app: app, picture: PageHoverCardController.picture(of: tab, app: app)),
                            image: model.image, cornerRadius: radius)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { resized($0) }
            .id(tab.id)
            // The next row's content comes in as the card moves over; the last row's goes at once.
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .clipShape(shape)
    }
    .padding(PageHoverCardMetrics.pad)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .environment(palette)
    .environment(\.colorScheme, palette.resolvedColorScheme)
    .accessibilityHidden(true)
  }
}

/// The card's content: the picture from the page's top, inset 6 pt, its corners concentric with the card's; then the
/// title (13 pt, up to 3 lines), "site · when" and the state's word under it (11 pt).
struct PageHoverCardBody: View {
  let info: PageHoverCardInfo
  let image: CGImage?
  let cornerRadius: CGFloat

  private typealias M = PageHoverCardMetrics

  var body: some View {
    // The picture first, then the title under it.
    VStack(alignment: .leading, spacing: 0) {
      if let height = info.pictureHeight {
        picture(height: height)
          .padding([.horizontal, .top], M.pictureInset)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: info.title)
          .font(.system(size: 13))
          .foregroundStyle(Color.primary)
          .lineLimit(M.titleLines)
          .truncationMode(.tail)
          .multilineTextAlignment(.leading)
          .fixedSize(horizontal: false, vertical: true)
        if info.site != nil || info.when != nil {
          subtitle
            .font(.system(size: 11))
            .lineLimit(1)
            .truncationMode(.middle)
        }
        if let state = info.state {
          HStack(spacing: 5) {
            Image(systemName: state.symbol)
              .font(.system(size: 12))
            Text(state.text)
              .font(.system(size: 11))
          }
          .foregroundStyle(.secondary)
          .padding(.top, 2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, M.textInset)
      .padding(.top, info.pictureHeight == nil ? M.textInset : M.textInset - 2)
      .padding(.bottom, M.textInset)
    }
    .frame(width: M.width, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
  }

  /// "site · when", the dot quieter than the two facts it splits (the folder peek's).
  private var subtitle: Text {
    switch (info.site, info.when) {
    case let (site?, when?):
      Text(verbatim: site).foregroundColor(.secondary) + Text(verbatim: " · ").foregroundColor(.primary.opacity(0.35))
        + Text(verbatim: when).foregroundColor(.secondary)
    case let (site?, nil): Text(verbatim: site).foregroundColor(.secondary)
    case let (nil, when?): Text(verbatim: when).foregroundColor(.secondary)
    case (nil, nil): Text(verbatim: "")
    }
  }

  private func picture(height: CGFloat) -> some View {
    let shape = RoundedRectangle(cornerRadius: M.pictureCornerRadius(cardCornerRadius: cornerRadius), style: .continuous)
    return ZStack(alignment: .top) {
      Rectangle().fill(info.pictureBackground.map { Color(rgba: $0) } ?? Color.primary.opacity(0.06))
      if let image {
        Image(decorative: image, scale: 1)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fill)
          .frame(width: M.pictureWidth, height: height, alignment: .top)
          .transition(.opacity)
      }
    }
    .frame(width: M.pictureWidth, height: height, alignment: .top)
    .clipShape(shape)
    .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
  }

  /// The card's size for `info`, as it's drawn (the picture's slot is the same with or without the picture decoded).
  @MainActor
  static func measure(_ info: PageHoverCardInfo, cornerRadius: CGFloat) -> CGSize {
    let controller = NSHostingController(rootView: PageHoverCardBody(info: info, image: nil, cornerRadius: cornerRadius))
    let size = controller.sizeThatFits(in: CGSize(width: M.width, height: 10_000))
    return CGSize(width: M.width, height: size.height.rounded(.up))
  }
}

// MARK: - Row buttons

extension View {
  /// The pointer on this button of `tab`'s row keeps the page's card away: the button's tooltip has that place.
  func pageRowButtonHover(_ tab: BrowserTab, app: AppState) -> some View {
    onHover { inside in
      if inside {
        app.sidebar.pageButtonHoverID = tab.id
      } else if app.sidebar.pageButtonHoverID == tab.id {
        app.sidebar.pageButtonHoverID = nil
      }
    }
  }
}
