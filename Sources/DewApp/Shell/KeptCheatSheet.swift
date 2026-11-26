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
struct KeptCheatSheetRoot: View {
  let commands: CommandSystem
  let model: CheatSheetModel
  let palette: Palette?
  let colorScheme: ColorScheme
  let animationPolicy: AnimationPolicy
  let ready: Bool

  var body: some View {
    if ready {
      CommandCheatSheetView(env: commands.env, kept: model)
        .environment(\.commandImageCache, commands.imageCache)
        .environment(palette)
        .environment(\.colorScheme, colorScheme)
        .environment(\.animationPolicy, animationPolicy)
    }
  }
}

@MainActor
final class KeptCheatSheet {
  let commands: CommandSystem
  let model = CheatSheetModel()
  let host: NSHostingView<KeptCheatSheetRoot>
  private var inputs: Inputs?

  private struct Inputs: Equatable {
    var palette: ObjectIdentifier?
    var colorScheme: ColorScheme
    var animationPolicy: AnimationPolicy
  }

  init(commands: CommandSystem) {
    self.commands = commands
    host = NSHostingView(rootView: KeptCheatSheetRoot(commands: commands, model: model, palette: nil,
                                                      colorScheme: .light, animationPolicy: .app, ready: false))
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
    host.rootView = KeptCheatSheetRoot(commands: commands, model: model, palette: palette,
                                       colorScheme: colorScheme, animationPolicy: animationPolicy, ready: true)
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
  /// Its side card is kept closed (`SidePaneCard.parked`). Passed in, not through the environment: a change there would
  /// update every platform view in the card at the close (their `updateNSView`, some redrawing), not only this slot.
  var parked = false

  func makeNSView(context: Context) -> KeptCheatSheetSlotView {
    let slot = KeptCheatSheetSlotView()
    let kept = KeptCheatSheet.kept(in: app, commands: commands)
    // A card that comes in kept closed (the sheet asked for while the panel opens on it): held hidden, its showing
    // counted when it opens.
    slot.hold(kept.host.superview == nil ? kept : KeptCheatSheet(commands: commands), parked: parked)
    return slot
  }

  func updateNSView(_ slot: KeptCheatSheetSlotView, context: Context) {
    slot.sheet?.update(palette: palette, colorScheme: colorScheme, animationPolicy: animationPolicy)
    slot.park(parked)
  }

  static func dismantleNSView(_ slot: KeptCheatSheetSlotView, coordinator: ()) {
    slot.release()
  }
}

final class KeptCheatSheetSlotView: NSView {
  private(set) var sheet: KeptCheatSheet?
  /// Its side card is kept closed (`SidePaneCard.parked`): the sheet stays in the window, not drawn from the close's first
  /// frame (its card goes at once), its hosting view hidden after `hideDelay` (no clicks, keyboard, cursor rects or
  /// accessibility), put back to how a new one starts then, and shown again at the next opening: it never leaves the
  /// window, so it never joins it again.
  private var parked = false
  private var startsOver = false
  private var parkGeneration = 0
  /// How long a closed sheet waits, not drawn (its card at opacity 0), before its hosting view is hidden and the sheet put
  /// back to how a new one starts: past the close's frames, so that work never lands on them.
  static let hideDelay: Duration = .milliseconds(600)

  override var isFlipped: Bool { true }

  func hold(_ sheet: KeptCheatSheet, parked: Bool = false) {
    self.sheet = sheet
    self.parked = parked
    sheet.host.isHidden = parked
    sheet.host.setAccessibilityHidden(parked)
    autoresizesSubviews = !parked
    if !parked { sheet.model.shown(env: sheet.commands.env) }
    sheet.host.frame = bounds
    addSubview(sheet.host)
  }

  /// Kept closed, it takes no clicks or scrolls over the page under its place (not left to SwiftUI's hit testing).
  override func hitTest(_ point: NSPoint) -> NSView? {
    parked ? nil : super.hitTest(point)
  }

  /// The card closed (`true`, the sheet kept here) or opened again (`false`).
  func park(_ now: Bool) {
    guard now != parked, let sheet else { return }
    parked = now
    parkGeneration &+= 1
    if now {
      // A hidden field keeps no keyboard (its field editor is inside the hosting view while it edits).
      if let window, let responder = window.firstResponder as? NSView, responder.isDescendant(of: sheet.host) {
        window.makeFirstResponder(nil)
      }
      startsOver = true
      let generation = parkGeneration
      // Out of VoiceOver's reach right after the close's first frame (not in its turn), not only once hidden.
      _ = ScheduledWork.afterCommit { [weak self] in
        guard let self, self.parkGeneration == generation, self.parked, let sheet = self.sheet else { return }
        sheet.host.setAccessibilityHidden(true)
      }
      Task { @MainActor [weak self] in
        try? await Task.sleep(for: Self.hideDelay)
        guard let self, self.parkGeneration == generation, self.parked, let sheet = self.sheet else { return }
        sheet.host.isHidden = true
        // Not resized with its card while hidden (a window resize): placed again as it opens.
        self.autoresizesSubviews = false
        // As a new sheet starts, unseen.
        self.startsOver = false
        sheet.model.reset()
      }
    } else {
      sheet.host.frame = bounds
      autoresizesSubviews = true
      sheet.host.isHidden = false
      sheet.host.setAccessibilityHidden(false)
      if startsOver {
        startsOver = false
        sheet.model.reset()
      }
      sheet.model.shown(env: sheet.commands.env)
    }
  }

  override func layout() {
    super.layout()
    // Hidden while kept closed: not laid out at every step of a window resize (placed again as it opens).
    guard let host = sheet?.host, !host.isHidden else { return }
    host.frame = bounds
  }

  /// The sheet goes back to the window, put back to how a new one starts.
  func release() {
    guard let sheet else { return }
    self.sheet = nil
    parkGeneration &+= 1
    guard sheet.host.superview === self else { return }
    autoresizesSubviews = true
    sheet.host.removeFromSuperview()
    sheet.host.isHidden = false
    sheet.host.setAccessibilityHidden(false)
    sheet.model.reset()
  }
}
