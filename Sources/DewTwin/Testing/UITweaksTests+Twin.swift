#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  /// The site menu as a window's content, for the tweak suites (UITweaksTests.swift; today's hosts
  /// `sitePreferencesPopover` in SwiftUI, `UITweaksTests+SwiftUI.swift`): the twin's `TwinSitePreferencesView`, 350 wide,
  /// as the title pill's popover shows it, on the window's background.
  static func siteMenuView(app: AppState, commands: CommandSystem, host: String?, privateProfile: ProfileKind? = nil, pageURL: URL?,
                           tabID: UUID?) -> NSView {
    let root = SiteMenuRoot()
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    guard let editor = commands.sitePreferenceEditor(host: host, privateProfile: privateProfile, pageURL: pageURL) else { return root }
    let content = TwinSitePreferencesView(editor: editor, env: commands.env, app: app, showsWebsiteData: true, tabID: tabID)
    content.frame = CGRect(x: 0, y: 0, width: 350, height: content.height(width: 350))
    root.addSubview(content)
    root.content = content
    return root
  }

  private final class SiteMenuRoot: NSView {
    weak var content: TwinSitePreferencesView?
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      // Its height again once it's in the window (its rows measured there).
      if let content { content.frame = CGRect(x: 0, y: 0, width: 350, height: content.height(width: 350)) }
    }
  }
}
