import DewCore
import SwiftUI

/// A page row's screen share buttons (`ScreenSharePicker` copy): the mark on the page that shares and on the page shown
/// in its share, which stops it (macOS's own menu-bar item stops a window or a screen too), and, on another page's row
/// under the pointer while a page is shared, "Share this page instead" (Chrome's, Arc's sidebar button). The AppKit
/// twin's are in `TwinTabRow`.
struct ScreenShareRowButtons: View {
  let tab: BrowserTab
  let hovered: Bool
  @Environment(AppState.self) private var app
  @State private var hoveringStop = false

  var body: some View {
    if tab.liveState.screenShare != nil || tab.liveState.sharedBy != nil {
      let stopShows = hoveringStop || ScreenSharePicker.scenarioStopHover == tab.id
      Button { app.runtime.stopScreenShare(involving: tab) } label: {
        Image(systemName: stopShows ? ScreenSharePicker.stopIcon : ScreenSharePicker.sharingIcon)
      }
      // As the mini-window button: its own hover shows what a click does.
      .buttonStyle(TabBindingButtonStyle(hovering: $hoveringStop))
      .onDisappear { hoveringStop = false }
      .dewToolTip([DewToolTip(ScreenSharePicker.stopTitle)], side: .trailing)
      .accessibilityLabel(ScreenSharePicker.stopTitle)
      .accessibilityIdentifier("tabRow.screenShare.stop")
      .e2eFrame("tabRow.screenShare.stop.\(tab.id.uuidString)")
      .transition(.scale)
    } else if hovered, app.runtime.shareInsteadOwner(for: tab) != nil {
      Button { app.runtime.shareInstead(tab) } label: {
        Image(systemName: ScreenSharePicker.shareInsteadIcon)
      }
      .buttonStyle(.tabIcon)
      .dewToolTip([DewToolTip(ScreenSharePicker.shareInsteadTitle)], side: .trailing)
      .accessibilityLabel(ScreenSharePicker.shareInsteadTitle)
      .accessibilityIdentifier("tabRow.screenShare.instead")
      .e2eFrame("tabRow.screenShare.instead.\(tab.id.uuidString)")
      .transition(.scale)
    }
  }
}
