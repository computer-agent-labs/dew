import AppKit
import DewCore

// Surfaces the twin hasn't built yet, under the names shared code calls them by (a same-named stub that says
// so, counted as not done, never on a measured or proven route). Each comes out of this file when its surface is built.

/// The sign-in card's first-launch intro (Onboarding/Intro/SignInIntro.swift): not in the twin yet; the card shows as is.
@MainActor final class SignInIntroModel {}

@MainActor
final class SignInIntro: NSObject {
  var onFinished: () -> Void = {}

  static func start(app: AppState, window: NSWindow?, userDataDirectory: URL, heldBack: Bool,
                    arguments: [String] = ProcessInfo.processInfo.arguments) -> SignInIntro? {
    TwinStub.notBuilt("sign-in intro")
    return nil
  }
}

/// The scenario runner's snapshots of the permission guide and the setup (DevTools/PermissionGuideSnapshots.swift,
/// SetupSnapshots.swift): those screens aren't in the twin, so their scenarios take no pictures.
@MainActor
enum PermissionGuideSnapshots {
  enum StandInPane { case camera, fullDiskAccess, screenRecording, filesAndFolders }

  static func run(_ request: PermissionGuide.Request, phase: PermissionGuide.Phase, settingsGone: Bool = false,
                  waitingInDew: Bool = false, asksForLater: Bool = false, pane: StandInPane, name: String, dir: URL) async {
    TwinStub.notBuilt("permission guide snapshots")
  }

  static func compose(_ windows: [NSWindow], to url: URL) {
    TwinStub.notBuilt("permission guide snapshots")
  }
}

@MainActor
enum SetupSnapshots {
  static func makeSystem(app: AppState) -> OnboardingSystem? { TwinStub.notBuilt("setup snapshots"); return nil }
  static func run(app: AppState, window: NSWindow) async { TwinStub.notBuilt("setup snapshots") }
  static func runApps(app: AppState, window: NSWindow) async { TwinStub.notBuilt("setup snapshots") }
  static func undo() {}
}

/// Settings' scrolling page height (UI/Preferences/SettingsComponents.swift's `SettingsMetrics.pageHeight`, whose other
/// metrics are SwiftUI's), for the scenario runner's scrolls.
enum SettingsMetrics {
  static let pageHeight: CGFloat = 470
  /// The sheet's corners (`SettingsMetrics.sheetRadius`).
  static let sheetRadius: CGFloat = 18
}

/// The scenario runner's check for a tooltip still up: the twin's tooltip window.
typealias DewToolTipWindow = TwinToolTipWindow

/// The menu bar's agent item (Control/AgentStatusItem.swift).
@MainActor
final class AgentStatusItem {
  static let shared = AgentStatusItem()
  func install() { TwinStub.notBuilt("agent menu bar item") }
}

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

/// The agent permission modal (Content/Modals/AgentPermissionModalView.swift): its title, which `dew` prints, is the same.
@MainActor
enum AgentPermissionModalView {
  static func title(_ question: AgentQuestion, everySite: Bool = false) -> String {
    "\(question.agent.name) wants to \(everySite && question.allowsEverySite ? "control every site" : question.wants)"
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

/// Hindsight's "kept" panel (Hindsight/HindsightKeptPanel.swift).
@MainActor
enum HindsightKeptPanel {
  static func show(_ page: HindsightPage, forget: @escaping @MainActor () -> Void) {
    TwinStub.notBuilt("Hindsight kept panel")
  }
}

/// The guide under the import folder panel (Import/ImportFolderGuide.swift).
@MainActor
final class ImportFolderGuide {
  init(line: String, step: (index: Int, count: Int)?, palette: Palette?) {}
  func show(on panel: NSOpenPanel) { TwinStub.notBuilt("import folder guide") }
  func remove() {}
}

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
