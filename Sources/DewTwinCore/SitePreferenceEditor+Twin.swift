import Foundation

extension SitePreferenceEditor {
  /// `websiteDataSite` for the twin's site menu (`TwinSitePreferencesView`, in the app module): the registrable site the
  /// page's "Clear site data" clears, as today's `SitePreferencesView` (DewCore) reads it.
  public var twinWebsiteDataSite: String? { websiteDataSite }
}
