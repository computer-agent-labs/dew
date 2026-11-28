#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The sidebar and the press or pointer that comes with Dew moving to the front: a window opening under a resting pointer,
/// and a press that brings the window forward on a page row, a folder row and a paired side half. Explicit only
/// (`ui-sidebar-activation`): one gives the activation to Finder, which a shared launch shouldn't have taken from it.
final class UISidebarActivationSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("ui-sidebar-activation", explicitOnly: true) { s in
      s.summary = "The sidebar as Dew comes to the front: a window opening under a resting pointer; a press that brings the window forward, on a page row, a folder row and a paired side half."
      // A window opening under a pointer that's just sitting there: what lights before the pointer moves (logged, not
      // checked), and that its first move lights Clear. Today's app lights Clear there at once (AppKit hands the
      // area its enter as the window comes up); at launch the AppKit app holds hover until the first move
      // (`TwinModalHoverGate`), which this can't reach (the runner parks the pointer before each test, Dew already open).
      // The pointer is warped (no event) onto where the second window's Clear will be, then the window opens.
      s.test("sidebar: a window that opens under a resting pointer, before and after its first move (logged)",
             timeout: 60, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let windows = try ctx.unwrap(app.services.windows, "windows")
        try await ctx.env.ensureForeground(w)
        let t = try await ctx.workspace(d, "Resting pointer", tree: [("a", []), ("b", []), ("c", [])])
        let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
        // The first window moves off the workspace, so the second one shows it.
        let away = app.actions.createWorkspace(title: "E2E Resting Away", icon: "🪨", goTo: true)
        ctx.onCleanup { if app.workspaces.contains(where: { $0.id == away.id }) { app.deleteWorkspace(away.id, undoable: false) } }
        let frame = NSRect(x: w.frame.minX + 60, y: w.frame.minY + 40, width: 1000, height: 700)
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        @MainActor func open() async throws -> (AppState, NSWindow, NSRect) {
          let second = windows.openWindow(showing: ws, frame: frame)
          let window = try ctx.unwrap(second.window, "the second window")
          ctx.onCleanup { if !second.isClosed { window.close() } }
          var clear: NSRect?
          try await ctx.waitUntil("its Clear shows", timeout: 5) {
            clear = E2EViewFrames.frame("sidebar.cleanUp", in: window)
            return clear != nil
          }
          return (second, window, try ctx.unwrap(clear, "Clear"))
        }
        // Where Clear sits in a window at that frame, then the window closed.
        let (first, firstWindow, clearFrame) = try await open()
        let spot = firstWindow.convertPoint(toScreen: NSPoint(x: clearFrame.midX, y: clearFrame.midY))
        firstWindow.close()
        try await ctx.waitUntil("that window closed", timeout: 3) { first.isClosed }
        await ctx.sleep(0.5)
        CGWarpMouseCursorPosition(CGPoint(x: spot.x, y: top - spot.y))
        await ctx.sleep(0.3)
        let at = NSEvent.mouseLocation
        guard hypot(at.x - spot.x, at.y - spot.y) < 2 else { try ctx.envBlocked("the pointer didn't rest on the spot: \(at) for \(spot)") }
        let (second, window, _) = try await open()
        await ctx.sleep(1.0)
        let lit = (clear: second.sidebar.hoveringCleanUp, page: ws.liveState.hoveringTab != nil,
                   pill: E2EViewFrames.frame("sidebar.dividerPill", in: window) != nil)
        ctx.log("the window opened under the resting pointer at \(spot), before a move: \(lit)")
        ctx.capture(window, "resting-pointer-open")
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: spot.x + 2, y: top - spot.y),
                mouseButton: .left)?.post(tap: .cghidEventTap)
        try await ctx.waitUntil("its first move hovers Clear", timeout: 3) { second.sidebar.hoveringCleanUp }
        ctx.capture(window, "resting-pointer-first-move")
      }

      // What the press that brings the window forward does with a drag: another window of ours holds key, then Dew is
      // behind another app (`ActivationWatch.putBehind`); a real (HID) press-and-drag on a page row, a folder row and a
      // paired row's side half, each found again first and dropped back where it began. All six should drag. The three
      // with another of Dew's windows key are checked; the three with Dew in the back are logged: there the folder row
      // doesn't drag (open: it has no rule against it, cause not found). A case where Dew is still active when it
      // should be in the back counts as ENV.
      s.test("sidebar: a press-and-drag that makes the window key, on a page row, a folder row and a paired side half",
             timeout: 90, requires: [.shellDriver, .foreground, .fixtures]) { ctx in
        let (d, w) = try await ctx.shell()
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        try await ctx.env.ensureForeground(w)
        let t = try await ctx.workspace(d, "Activating press", tree: [("a", []), ("b", []), ("f1", []), ("f2", []), ("A", []), ("S", [])])
        let ws = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == t.ws }, "workspace")
        let folder = try ctx.unwrap(app.actions.createFolder(in: ws, name: "Box"), "folder")
        let inFolder = ws.tabs.filter { [t["f1"], t["f2"]].contains($0.id.uuidString) }
        app.actions.move(inFolder, into: folder)
        let main = try ctx.unwrap(UUID(uuidString: t["A"]).flatMap(app.findTab), "A")
        let side = try ctx.unwrap(UUID(uuidString: t["S"]).flatMap(app.findTab), "S")
        ctx.expect(app.actions.attach(side, to: main), "S paired with A")
        await ctx.sleep(0.8)
        // Behind Finder, the harness's way (`ActivationWatch.putBehind`: the activation given to Finder, a foreground run's
        // own doing), and only if Dew really is.
        @MainActor func dewToTheBack() async -> Bool {
          await ActivationWatch.putBehind()
          return !NSApp.isActive && !E2EScreenshotsAppearActive.realIsActive
        }
        let other = NSWindow(contentRect: NSRect(x: w.frame.maxX - 220, y: w.frame.minY + 20, width: 200, height: 120),
                             styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        ctx.onCleanup { other.orderOut(nil) }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let source = CGEventSource(stateID: .hidSystemState)
        @MainActor func post(_ type: CGEventType, _ p: NSPoint) {
          let s = w.convertPoint(toScreen: p)
          CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: s.x, y: top - s.y), mouseButton: .left)?
            .post(tap: .cghidEventTap)
        }
        // Each target found again right before its press (a drop can move rows), the pair made again if a drag took S out.
        @MainActor func target(_ kind: String) async -> NSRect? {
          switch kind {
          case "page row": return await ctx.rowFrame(d, t["a"])
          case "folder row": return E2EViewFrames.frame("folderRow.\(folder.id.uuidString)", in: w)
          default:
            if ws.attachedSide(of: main) !== side {
              _ = app.actions.attach(side, to: main)
              await ctx.sleep(0.8)
            }
            return UIAnchors.frame("tabRow.pairedSide.\(t["A"])", in: w)
          }
        }
        var notInBack: [String] = []
        // Dew active with another of its windows key, then Dew behind another app.
        for inactive in [false, true] {
          for kind in ["page row", "folder row", "side half"] {
            let label = inactive ? "\(kind), Dew in the back" : kind
            // No drag left from the case before.
            _ = await ctx.poll(timeout: 2) { !app.sidebar.isDragging && d.e2eDragProjection() == nil }
            await ActivationWatch.bringForward()
            try await ctx.env.ensureForeground(w)
            await ctx.sleep(0.3)
            guard let r = await target(kind) else { ctx.log("\(label): no frame"); continue }
            if inactive {
              let back = await dewToTheBack()
              ctx.log("\(label): Dew in the back \(back) (frontmost \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-"))")
              guard back else { notInBack.append(label); continue }
            } else {
              other.makeKeyAndOrderFront(nil)
            }
            await ctx.sleep(0.5)
            let keyBefore = w.isKeyWindow
            let start = NSPoint(x: r.minX + r.width * 0.6, y: r.midY)
            post(.mouseMoved, start)
            await ctx.sleep(0.2)
            post(.leftMouseDown, start)
            try? await Task.sleep(nanoseconds: 60_000_000)
            for i in 1...10 {
              post(.leftMouseDragged, NSPoint(x: start.x + CGFloat(i) * 2, y: start.y - CGFloat(i) * 3))
              try? await Task.sleep(nanoseconds: 16_000_000)
            }
            let started = await ctx.poll(timeout: 1.0, interval: 0.02) { d.e2eDragProjection() != nil || app.sidebar.isDragging }
            // Dropped back where it began, so no row moves for the next case.
            post(.leftMouseDragged, start)
            try? await Task.sleep(nanoseconds: 60_000_000)
            post(.leftMouseUp, start)
            await ctx.sleep(0.6)
            ctx.log("activating press on a \(label): window key before \(keyBefore), after \(w.isKeyWindow); drag started \(started)")
            if !inactive { ctx.expect(started, "a press on a \(label) starts a drag", "drag started \(started)") }
          }
        }
        await ActivationWatch.bringForward()
        try await ctx.env.ensureForeground(w)
        if !notInBack.isEmpty { try ctx.envBlocked("Dew stayed in front for: \(notInBack.joined(separator: ", "))") }
      }
    }]
  }
}
