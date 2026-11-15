import AppKit
import DewCore
import SwiftUI

/// How the right panel opens (`DEW_RIGHT_PANEL_OPEN_OLD=1`: as before, for comparison).
/// - New: the open's width step runs right after the commit carrying its first step (`ScheduledWork.afterCommit`), not
///   10 ms later on a timer that fired behind whatever the main thread was doing; the shortcuts cheat sheet is kept
///   built after its first showing (`KeptCheatSheet`), so opening it again doesn't build its rows again.
/// - Old: the 10 ms timer, and a new cheat sheet on every showing.
/// The motion is the same either way: the same width change (0 to the saved width) on the same animation (`RootView`).
@MainActor
enum RightPanelOpen {
  /// Read at every open and every showing of the cheat sheet; a test may flip it between presses.
  static var old = ProcessInfo.processInfo.environment["DEW_RIGHT_PANEL_OPEN_OLD"] == "1"
}

/// The shortcuts cheat sheet, kept built after its first showing: its own hosting view, kept by the window
/// (`AppState.keptCheatSheet`) while the panel is closed or shows something else, and put back into the side card when the
/// cheat sheet shows again. Its rows stay built, so the open doesn't build them again (most of the main thread's work
/// before the card moved).
/// - Put back to how a new sheet starts each time it leaves the card: no search, Side Page off, at the top
///   (`CheatSheetModel.reset()`), and its search field doesn't keep the keyboard (a view out of the window can't).
/// - Shows the current shortcuts and settings: it reads them as before, and redraws on a change, kept or not; its rows are
///   worked out again at each showing, as a new sheet's were (`CheatSheetModel.showings`).
/// - Drawn with the side card's environment: the palette, the colour scheme and the animation policy are passed in as
///   `ModalBackdrop` does, the rest is the window's.
@MainActor
final class KeptCheatSheet {
  let commands: CommandSystem
  let model = CheatSheetModel()
  let host = NSHostingView(rootView: AnyView(EmptyView()))
  private var inputs: Inputs?

  private struct Inputs: Equatable {
    var palette: ObjectIdentifier?
    var colorScheme: ColorScheme
    var animationPolicy: AnimationPolicy
  }

  init(commands: CommandSystem) {
    self.commands = commands
    host.sizingOptions = []
    host.safeAreaRegions = []
    host.autoresizingMask = [.width, .height]
  }

  /// The sheet with the side card's environment. Set again only when that changes: a kept sheet isn't drawn again for
  /// being shown again.
  func update(palette: Palette?, colorScheme: ColorScheme, animationPolicy: AnimationPolicy) {
    let inputs = Inputs(palette: palette.map(ObjectIdentifier.init), colorScheme: colorScheme, animationPolicy: animationPolicy)
    guard inputs != self.inputs else { return }
    self.inputs = inputs
    host.rootView = AnyView(commands.cheatSheetView(kept: model)
      .environment(palette)
      .environment(\.colorScheme, colorScheme)
      .environment(\.animationPolicy, animationPolicy))
  }

  /// This window's kept sheet for `commands` (a new one the first time, or for another command system).
  static func kept(in app: AppState, commands: CommandSystem) -> KeptCheatSheet {
    if let kept = app.keptCheatSheet, kept.commands === commands { return kept }
    let kept = KeptCheatSheet(commands: commands)
    app.keptCheatSheet = kept
    return kept
  }
}

/// The side card's cheat sheet: the window's kept one (`KeptCheatSheet`), put into this slot while it shows and taken back
/// out when the card no longer shows it (after the card's own removal, so a closing card draws it to the end).
/// - A second card at once (a sheet reopened while the last one still fades out): that one keeps the kept sheet until it's
///   gone, and this one gets a sheet of its own, as before; the kept one is used again from the next showing.
struct KeptCheatSheetSlot: NSViewRepresentable {
  let app: AppState
  let commands: CommandSystem
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.animationPolicy) private var animationPolicy

  func makeNSView(context: Context) -> KeptCheatSheetSlotView {
    let slot = KeptCheatSheetSlotView()
    let kept = KeptCheatSheet.kept(in: app, commands: commands)
    slot.hold(kept.host.superview == nil ? kept : KeptCheatSheet(commands: commands))
    return slot
  }

  func updateNSView(_ slot: KeptCheatSheetSlotView, context: Context) {
    slot.sheet?.update(palette: palette, colorScheme: colorScheme, animationPolicy: animationPolicy)
  }

  static func dismantleNSView(_ slot: KeptCheatSheetSlotView, coordinator: ()) {
    slot.release()
  }
}

final class KeptCheatSheetSlotView: NSView {
  private(set) var sheet: KeptCheatSheet?

  override var isFlipped: Bool { true }

  func hold(_ sheet: KeptCheatSheet) {
    self.sheet = sheet
    sheet.model.shown()
    sheet.host.frame = bounds
    addSubview(sheet.host)
  }

  override func layout() {
    super.layout()
    sheet?.host.frame = bounds
  }

  /// The sheet goes back to the window, put back to how a new one starts.
  func release() {
    guard let sheet else { return }
    self.sheet = nil
    guard sheet.host.superview === self else { return }
    sheet.host.removeFromSuperview()
    sheet.model.reset()
  }
}
