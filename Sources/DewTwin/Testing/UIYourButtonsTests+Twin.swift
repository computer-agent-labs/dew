import AppKit
import DewCore

// UIYourButtonsTests+SwiftUI.swift's half in the twin: its motion (`TwinMotion`, ungated as `withAnimation` is).

extension UISuites {
  /// The top bar held as a guide holds it (or let go) on a slow linear curve (2.5 s), so a capture catches it mid-reveal.
  @MainActor static func holdTopBarSlowly(_ hold: Bool, app: AppState) {
    TwinMotion.with(.linear(duration: 2.5)) { app.layout.guideHoldsTopBar = hold }
  }
}

/// Today's title pill's test hook (TopBarView.swift's `TitleBarPill.showSiteSettings`): the site's settings shown from a
/// test. The twin's pill (TwinTitlePill) doesn't answer it yet, so the spec posting it waits there.
enum TitleBarPill {
  static let showSiteSettings = Notification.Name("dew.titleBar.showSiteSettings")
}
