#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

extension UISuites {
  /// The site menu (`sitePreferencesPopover`, the title pill's "Settings for <domain>…") as a window's content, for the
  /// tweak suites (UITweaksTests.swift). The AppKit twin hosts its own (`UITweaksTests+Twin.swift`).
  static func siteMenuView(app: AppState, commands: CommandSystem, host: String?, privateProfile: ProfileKind? = nil, pageURL: URL?,
                           tabID: UUID?) -> NSView {
    NSHostingView(rootView: commands.sitePreferencesPopover(host: host, privateProfile: privateProfile, pageURL: pageURL, tabID: tabID)
      .environment(app.palette).background(Color(nsColor: .windowBackgroundColor)))
  }
}
