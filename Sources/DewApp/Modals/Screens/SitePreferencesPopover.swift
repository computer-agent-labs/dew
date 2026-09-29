import DewCore
import SwiftUI

extension CommandSystem {
  /// Page settings popover (title-bar / tab context menu "Settings for <domain>…"), 350 wide.
  func sitePreferencesPopover(host: String?, isSideTab: Bool = false) -> some View {
    Group {
      if let sites = sitePreferences {
        SitePreferencesView(editor: SitePreferenceEditor(host: host, store: sites.store, engine: sites.engine), workspaces: env.context.workspaces,
                            showsWebsiteData: true, env: env)
          .tint(isSideTab ? CommandTheme(nil).accentAlt : nil)
          .frame(width: 350)
      }
    }
    .environment(\.commandEnvironment, env)
    .environment(\.commandImageCache, imageCache)
  }
}
