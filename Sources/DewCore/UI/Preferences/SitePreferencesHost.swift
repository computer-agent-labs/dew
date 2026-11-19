import Foundation

/// What the site-settings screens need from the app: the preference rows and the engine for content settings.
@MainActor
public struct SitePreferencesHost {
  public var store: any SitePreferenceStore
  public var engine: (any BrowserEngine)?
  /// Where a private page's edits go (`PrivateSitePreferenceStore`); nil: private pages edit `store` too.
  public var privateStore: (any SitePreferenceStore)?
  public init(store: any SitePreferenceStore, engine: (any BrowserEngine)?, privateStore: (any SitePreferenceStore)? = nil) {
    self.store = store
    self.engine = engine
    self.privateStore = privateStore
  }
}
