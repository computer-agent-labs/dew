#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import SwiftUI

// The hover guard test's popover content as SwiftUI (UIPopoverHoverTests.swift): kept apart so the AppKit twin
// runs the tests with its own (UIPopoverHoverTests+Twin.swift).

extension HoverGuardTest {
  @MainActor static func makeController() -> NSViewController { NSHostingController(rootView: HoverGuardTestPopover()) }
}

/// E2E only: an AppKit popover's content with a search field that takes the keyboard and rows that light on hover.
private struct HoverGuardTestPopover: View {
  @State private var query = ""
  @State private var lit: Int?
  @FocusState private var fieldFocused: Bool

  var body: some View {
    VStack(spacing: 2) {
      TextField("Search", text: $query)
        .textFieldStyle(.roundedBorder)
        .focused($fieldFocused)
      ForEach(0..<HoverGuardTest.rows, id: \.self) { row in
        Text("Row \(row)")
          .frame(maxWidth: .infinity, minHeight: 32)
          .background(lit == row ? Color.primary.opacity(0.1) : .clear)
          .contentShape(Rectangle())
          // Pointer action: none — test-only hover look
          .onHover { inside in if inside { lit = row } else if lit == row { lit = nil } }
          .e2eFrame("hoverGuardTest.row.\(row)")
          .background { if lit == row { Color.clear.e2eFrame("hoverGuardTest.lit.\(row)") } }
      }
    }
    .padding(8)
    .frame(width: 260)
    .onAppear { DispatchQueue.main.async { fieldFocused = true } }
  }
}
