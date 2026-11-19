import DewCore
import SwiftUI

extension CommandSystem {
  /// Page settings popover (title-bar / tab context menu "Settings for <domain>…"), 350 wide. `privateProfile`: the page
  /// is private (`AppState.privateProfile(of:)`); `pageProfile`: the page's profile (`AppState.pageProfile(of:)`), see
  /// `sitePreferenceEditor`.
  func sitePreferencesPopover(host: String?, isSideTab: Bool = false, privateProfile: ProfileKind? = nil,
                              pageProfile: ProfileKind? = nil, pageURL: URL? = nil, tabID: UUID? = nil) -> some View {
    Group {
      if let editor = sitePreferenceEditor(host: host, privateProfile: privateProfile, pageProfile: pageProfile, pageURL: pageURL) {
        SitePreferencesView(editor: editor, showsWebsiteData: true, env: env, tabID: tabID)
          .tint(isSideTab ? CommandTheme(nil).accentAlt : nil)
          .frame(width: 350)
      }
    }
    .environment(\.commandEnvironment, env)
    .environment(\.commandImageCache, imageCache)
  }
}
