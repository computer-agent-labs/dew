import AppKit
import DewCore

// Today's names that shared code calls, bridged to the twin's own surfaces (each is built; none is a stub: TwinStub is
// how the twin says 'not built'). An entry goes when today's file it stands in for compiles in both apps.

/// The sign-in card's first-launch intro (Onboarding/Intro/SignInIntro.swift): the twin's (Group456/TwinSignInIntro.swift).
typealias SignInIntroModel = TwinSignInIntroModel
typealias SignInIntro = TwinSignInIntro
/// Its E2E watch and captures (`--intro-watch`, `SignInIntroCapture`'s pictures) and Get started's place, which E2E
/// `intro` (IntroLaunchTests.swift) reads.
typealias SignInIntroWatch = TwinSignInIntroWatch
typealias SignInIntroCapture = TwinSignInIntroCapture
typealias SignInWelcomeButton = TwinSignInWelcomeButton

/// Settings' scrolling page height (UI/Preferences/SettingsComponents.swift's `SettingsMetrics.pageHeight`, whose other
/// metrics are SwiftUI's), for the scenario runner's scrolls.
enum SettingsMetrics {
  static let pageHeight: CGFloat = 470
  /// The sheet's corners (`SettingsMetrics.sheetRadius`).
  static let sheetRadius: CGFloat = 18
}

/// The Extensions panel (Extensions/Views/ExtensionsManagerView.swift): the twin's (Group3/TwinG3ExtensionsManager.swift),
/// whose tile columns (`tileColumns`, `tileMinWidth`, `tileMaxWidth`, `tileSpacing`) the panel's E2E measures against.
typealias ExtensionsManagerView = TwinExtensionsManager

/// The scenario runner's check for a tooltip still up: the twin's tooltip window.
typealias DewToolTipWindow = TwinToolTipWindow


/// What an agent's pointer looks like on a screenshot (`dew screen`; AgentCursorOverlay.swift's `AgentCursorDrawing`, on
/// Core Graphics): the box round its target (6 % fill, 2.5 pt brackets) and the dart on its point, white-edged.
@MainActor
enum AgentCursorDrawing {
  static func draw(_ cursor: AgentPresence.Cursor, colour: NSColor, on image: CGImage) -> CGImage? {
    let width = image.width, height = image.height
    guard cursor.viewSize.width > 0, let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // View points (top left) → image pixels (bottom left).
    let scale = CGFloat(width) / cursor.viewSize.width
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: scale, y: -scale)
    if let box = cursor.target {
      let frame = AgentPointingLayout.box(box), radius = min(8, frame.height / 2, frame.width / 2)
      context.addPath(CGPath(roundedRect: frame, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.setFillColor(colour.withAlphaComponent(0.06).cgColor)
      context.fillPath()
      context.addPath(TwinAgentShapes.brackets(in: frame, radius: radius))
      context.setStrokeColor(colour.cgColor)
      context.setLineWidth(2.5)
      context.setLineCap(.round)
      context.setLineJoin(.round)
      context.strokePath()
    }
    if let tip = cursor.point {
      let arrow = TwinAgentShapes.dart(at: tip)
      context.addPath(arrow)
      context.setFillColor(colour.cgColor)
      context.fillPath()
      context.addPath(arrow)
      context.setStrokeColor(NSColor.white.cgColor)
      context.setLineWidth(TwinAgentShapes.dartEdge)
      context.setLineJoin(.round)
      context.strokePath()
    }
    return context.makeImage()
  }
}

/// An agent's question on the page (Content/Feedback/AgentAskCard.swift): its VoiceOver announcement is the same.
@MainActor
enum AgentAskCard {
  /// Said by VoiceOver at once, over what it was reading: the person is needed. Quote marks aren't read out.
  static func announce(_ text: String) {
    let spoken = text.replacingOccurrences(of: "“", with: "").replacingOccurrences(of: "”", with: "")
    NSAccessibility.post(element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
                         userInfo: [.announcement: spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }

  /// The keyboard is in a page (its view sits in a `BrowserContainerView`) or in a text field or view: the person's keys
  /// are theirs.
  static func personIsTyping(in window: NSWindow) -> Bool {
    guard let responder = window.firstResponder else { return false }
    if responder is NSText { return true }
    var view = responder as? NSView
    while let current = view {
      if current is BrowserContainerView { return true }
      view = current.superview
    }
    return false
  }
}

/// The guide under the import folder panel (Import/ImportFolderGuide.swift): the twin's (Group456/TwinImport.swift).
typealias ImportFolderGuide = TwinImportFolderGuide

/// The command modal layer's rule (Modals/CommandModalLayer.swift; the twin's layer is `TwinModalLayer`): whether it shows
/// a modal.
@MainActor
enum CommandModalLayer {
  /// Popups are the shell's; a modal presented from a mini-window shows there, the others in the main window; ⌥⌘N's bar
  /// only in its own panel.
  static func showsContent(_ modals: ModalCenter, miniWindowTabID: UUID? = nil) -> Bool {
    guard let modal = modals.modal, !modal.isPopup, !modal.isQuickSearch else { return false }
    return modals.showingInMiniWindowTabID == miniWindowTabID
  }

  /// `DEW_COMMAND_CARD_FRESH=1`, or the palette cache's own switch (`DEW_PALETTE_CACHE_OFF=1`, which this builds on):
  /// the command bar's card is made afresh at every opening, as every other modal is (today's
  /// `CommandModalLayer.rebuildsCommandBar`; `TwinModalLayer` keeps it otherwise).
  static let rebuildsCommandBar = ProcessInfo.processInfo.environment["DEW_COMMAND_CARD_FRESH"] == "1"
    || CommandRegistry.fixedRowCacheOff
}

/// The mini-window's "Open in workspace" list (Window/MiniWindowWorkspaceList+SwiftUI.swift): which workspaces it offers.
@MainActor
enum OpenInWorkspaceList {
  static func workspaces(for tab: BrowserTab, app: AppState) -> [Workspace] {
    let current = tab.workspace
    return (current.map { [$0] } ?? []) + app.library.workspacesArray.filter { $0 !== current && app.actions.canMove(tab, to: $0) }
  }
}

extension QuickSearchPanel {
  /// Room for the bar's shadow on its left and below it (QuickSearch+SwiftUI.swift's: `GlassPanelShadow.reach`).
  static var shadowRoom: CGFloat { 40 }
}

/// A popup modal's container (Shell/ShellChrome.swift's `PopupModalContainer`): how far a popup behind another sits.
enum PopupModalContainer {
  static let behindOffset: CGFloat = 24
}
