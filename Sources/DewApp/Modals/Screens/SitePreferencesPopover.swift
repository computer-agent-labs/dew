import DewCore
import SwiftUI

extension CommandSystem {
  /// Page settings popover (title-bar / tab context menu "Settings for <domain>…"), 350 wide. `privateProfile`: the page
  /// is private (`AppState.privateProfile(of:)`), see `sitePreferenceEditor`.
  func sitePreferencesPopover(host: String?, isSideTab: Bool = false, privateProfile: ProfileKind? = nil) -> some View {
    Group {
      if let editor = sitePreferenceEditor(host: host, privateProfile: privateProfile) {
        SitePreferencesView(editor: editor, workspaces: env.context.workspaces, showsWebsiteData: true, env: env)
          .tint(isSideTab ? CommandTheme(nil).accentAlt : nil)
          .frame(width: 350)
      }
    }
    .environment(\.commandEnvironment, env)
    .environment(\.commandImageCache, imageCache)
  }

  /// The editor of `host`'s settings. On a private page (`privateProfile`, its off-the-record context) edits stay in
  /// memory for the session (`PrivateSitePreferenceStore`: never saved or synced) and its content settings (camera,
  /// location…) go to that context only.
  func sitePreferenceEditor(host: String?, privateProfile: ProfileKind?) -> SitePreferenceEditor? {
    guard let sites = sitePreferences else { return nil }
    guard let privateProfile else { return SitePreferenceEditor(host: host, store: sites.store, engine: sites.engine) }
    guard let privateStore = sites.privateStore else { return nil }
    return SitePreferenceEditor(host: host, store: privateStore, engine: sites.engine, profile: privateProfile)
  }
}
