#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of UIPopoverGlassTests (UIPopoverGlassTests.swift): the agents panel's popover as `AgentStatusItem` makes
// it and the stand-in spot's three popovers; kept apart so the AppKit twin runs the same tests with
// its own (UIPopoverGlassTests+Twin.swift).

extension PopoverGlassProbe {
  /// The agents panel's popover as `AgentStatusItem` makes it; optional, as the tests that show it ask for it.
  static var agentsPopover: (@MainActor () -> DewPopover)? = {
    let popover = DewPopover()
    popover.behavior = .transient
    popover.contentViewController = DewPopoverHostingController(rootView: AgentsPanel().dewPopoverFallbackFill())
    return popover
  }

  /// The stand-in spot over the page: shows `state.kind`'s popover with its own content and the call its site makes.
  static func standInSpot(state: PopoverGlassStandIn, host: String, commands: CommandSystem, app: AppState) -> NSView {
    NSHostingView(rootView: PopoverGlassStandInView(state: state, host: host, commands: commands)
      .environment(app).environment(app.palette))
  }

  /// None here: today's app's popover isn't read this way.
  static func tipCheck(_ popover: NSWindow) -> PopoverTipCheck? { nil }

  /// None here: today's app paints each popover's colour with SwiftUI's `popoverFill`.
  static func fillRuleMismatches() -> [String]? { nil }
}

/// A spot that shows one of three popovers with their own content and the call their sites make (`.dewPopover` there).
struct PopoverGlassStandInView: View {
  let state: PopoverGlassStandIn
  let host: String
  let commands: CommandSystem
  @Environment(Palette.self) private var palette

  var body: some View {
    Color.clear
      .dewPopover(isPresented: shows(.shelfIcon), arrowEdge: .bottom) { FolderIconPicker(selected: nil) { _ in } }
      .background {
        Color.clear.dewPopover(isPresented: shows(.passwordGenerator), arrowEdge: .trailing) {
          PasswordGeneratorView(showing: shows(.passwordGenerator), password: .constant(""))
        }
      }
      .overlay {
        Color.clear.dewPopover(isPresented: shows(.siteSettings), arrowEdge: .bottom) {
          commands.sitePreferencesPopover(host: host).environment(palette)
        }
      }
  }

  private func shows(_ kind: PopoverGlassStandIn.Kind) -> Binding<Bool> {
    Binding(get: { state.kind == kind }, set: { if !$0, state.kind == kind { state.kind = nil } })
  }
}
