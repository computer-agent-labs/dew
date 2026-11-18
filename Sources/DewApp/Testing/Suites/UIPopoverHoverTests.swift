import AppKit
import DewCore
import SwiftUI

/// Hover in a window over a browser window while a view in it holds the browser window's first responder. Browser
/// windows take mouse moves (`EdgeReveal`), and AppKit sends them to the first responder in that
/// window's coordinates; a view there read them as its own window's, so hover landed off by the windows' offset.
/// `MainWindow.sendEvent` keeps them from it.
extension UISuites {
  func addPopoverHoverTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .fixtures]

    // The condition on purpose: Dew's popovers don't lend their first responder (DewPopover's panels), but an AppKit
    // popover does, as the mini-window workspace list's still is. It failed without the guard.
    s.test("popover hover: a view in another window holding the browser window's first responder doesn't misplace hover",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      _ = try await ctx.workspace(d, "Hover guard", tree: [("g1", [])])
      await ctx.sleep(0.4)
      let content = try ctx.unwrap(w.contentView, "the window's content")
      await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY), in: w)
      let popover = NSPopover()
      popover.behavior = .applicationDefined
      popover.animates = false
      popover.contentViewController = NSHostingController(rootView: HoverGuardTestPopover())
      // Over the page, away from the window's bottom-left corner, so the popover's window is well off the browser
      // window's origin (the misplaced hover's offset).
      popover.show(relativeTo: NSRect(x: content.bounds.midX, y: content.bounds.midY, width: 1, height: 1), of: content,
                   preferredEdge: .maxX)
      ctx.onCleanup { popover.close() }
      let pw = try ctx.unwrap(popover.contentViewController?.view.window, "the popover's window")
      try await ctx.waitUntil("a view in the popover is the browser window's first responder", timeout: 3) {
        (w.firstResponder as? NSView)?.window === pw
      }
      let lit = { E2EViewFrames.ids(prefix: "hoverGuardTest.lit.", in: pw) }
      for row in 0..<HoverGuardTestPopover.rows {
        let frame = try ctx.unwrap(E2EViewFrames.frame("hoverGuardTest.row.\(row)", in: pw), "row \(row)")
        await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: pw)
        try await ctx.waitUntil("the pointer on row \(row) lights it alone, lit: \(lit())", timeout: 2) {
          lit() == ["hoverGuardTest.lit.\(row)"]
        }
      }
      popover.close()
    }

    s.test("popover hover: the folder icon picker lights the icon under the pointer while its search has the keyboard",
           requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let t = try await ctx.workspace(d, "Hover folder icon", tree: [("f1", [])])
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "the workspace")
      await ctx.sleep(0.4)
      app.commandSystem?.env.run(.newFolder)
      try await ctx.waitUntil("a folder", timeout: 3) { !workspace.folders.isEmpty }
      app.sidebar.renamingFolderItemID = nil
      await ctx.sleep(0.4)
      let folder = try ctx.unwrap(workspace.folders.first, "the folder")
      ctx.onCleanup { app.sidebar.iconPickerItemID = nil }
      // The pointer on the page, away from where the picker opens; its search field takes the keyboard as it shows.
      await E2EInput.hover(to: NSPoint(x: w.frame.width - 60, y: 80), in: w)
      app.sidebar.iconPickerItemID = folder.id
      var found: NSWindow?
      try await ctx.waitUntil("the folder's icon picker shows", timeout: 4) {
        found = NSApp.windows.first { $0 !== w && $0.isVisible && !E2EViewFrames.ids(prefix: "workspaceSettings.iconCell.", in: $0).isEmpty }
        return found != nil
      }
      await ctx.sleep(0.5)
      let pw = try ctx.unwrap(found, "the picker's window")
      let cells = E2EViewFrames.ids(prefix: "workspaceSettings.iconCell.", in: pw)
        .compactMap { id in E2EViewFrames.visibleFrame(id, in: pw).map { (id, $0) } }
        .filter { $0.1.width > 30 && $0.1.height > 30 }
        .sorted { ($0.1.maxY, -$0.1.minX) > ($1.1.maxY, -$1.1.minX) }
      try ctx.require(cells.count >= 12, "the picker shows icon cells", "\(cells.count)")
      let lit = { E2EViewFrames.ids(prefix: "iconCell.hovered.", in: pw).map { String($0.dropFirst("iconCell.hovered.".count)) } }
      // The first cell, one in the middle, the last one shown: that one alone lit.
      for (id, cell) in [cells[0], cells[cells.count / 2], cells[cells.count - 1]] {
        let value = String(id.dropFirst("workspaceSettings.iconCell.".count))
        await E2EInput.hover(to: NSPoint(x: cell.midX, y: cell.midY), in: pw)
        try await ctx.waitUntil("the pointer on \(value) lights it alone, lit: \(lit())", timeout: 2) { lit() == [value] }
      }
      app.sidebar.iconPickerItemID = nil
    }
  }
}

/// E2E only: an AppKit popover's content with a search field that takes the keyboard and rows that light on hover.
private struct HoverGuardTestPopover: View {
  static let rows = 5
  @State private var query = ""
  @State private var lit: Int?
  @FocusState private var fieldFocused: Bool

  var body: some View {
    VStack(spacing: 2) {
      TextField("Search", text: $query)
        .textFieldStyle(.roundedBorder)
        .focused($fieldFocused)
      ForEach(0..<Self.rows, id: \.self) { row in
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
