#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension UISuites {
  func addStripOfferOwnershipAndPinTests(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    for placement in [SidebarPlacement.top, .bottom] {
      for choice in [StripPageDropChoice.folder, .subpage] {
        for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
          let theme = dark ? "dark" : "light"
          let label = choice == .folder ? "folder" : "subpage"
          s.test("sidebar at the top and bottom, review 11 title to \(label) at \(placement) (\(theme))",
                 timeout: 60, requires: requires) { ctx in
            let names = ["source"] + (1...8).map { "main \($0)" } + ["side"]
            let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
            let r = StripMouseReview(t: t, ctx: ctx)
            let (app, w) = (t.app, t.w)
            app.actions.removeFolder(t.folder)
            let source = try t.page("source"), side = try t.page("side")
            let candidates = try names.dropFirst().dropLast().map { try t.page($0) }
            let (width, showing) = (app.rightPanel.savedWidth, app.rightPanel.isShowingOrOpening)
            ctx.onCleanup {
              app.rightPanel.width = width
              app.rightPanel.showing = showing
            }
            app.actions.toggleTabInSideView(side)
            if !app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
            app.actions.goToTab(source)
            try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
            app.rightPanel.width = app.rightPanel.maxWidth
            await ctx.sleep(0.35)
            let title = try r.frame("topbar.title.\(source.id)")
            let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
            let before = StripProofState(t)
            let mouse = await StripProofMouse.press(at: r.at(title), in: w)
            defer { mouse.release() }
            let start = r.at(title)
            mouse.move(to: CGPoint(x: start.x, y: start.y - 18))
            try await self.carryTitleToStrip(from: start, mouse: mouse, review: r)
            try await ctx.waitUntil("the actual title lifts the source", timeout: 3) {
              app.sidebar.addressDragTabID == source.id && drag.isExternal
            }
            await ctx.sleep(0.25)
            let content = try ctx.unwrap(w.contentView, "window content")
            let target = try ctx.unwrap(candidates.reversed().first { page in
              guard let frame = drag.stripFrames[page.id] else { return false }
              return drag.pillsRect.insetBy(dx: 35, dy: 0).contains(r.at(frame))
            }, "a visible loose Main pill near Side")
            let button = try await self.holdStripChoice(label, over: target, mouse: mouse, review: r)
            if placement == .bottom && choice == .subpage {
              let point = r.at(button)
              try ctx.require(app.sidebar.dropFrames.sideCard?.contains(CGPoint(x: point.x, y: content.bounds.height - point.y)) == true,
                              "the Subpage button covers the open Side card", "button \(button), side \(String(describing: app.sidebar.dropFrames.sideCard))")
            }
            // Exercise both a direct release and movement through the approach.
            if choice == .subpage {
              let pill = try r.pill(target.id)
              mouse.move(to: CGPoint(x: button.midX, y: (button.midY + pill.midY) / 2))
              await ctx.sleep(0.08)
              mouse.move(to: r.at(button))
              await ctx.sleep(0.15)
              ctx.expect(drag.pageDropOffer?.selected == choice, "the title drag lights Subpage")
            }
            if PixelScreen.wantsTwoX { ctx.capture(w, "a14-title-\(label)-\(placement)-\(theme)") }
            mouse.release(at: r.at(button))
            try await self.finishStripProof(t, ctx: ctx)
            self.expectStripChoice(choice, source: source, target: target, before: before, in: t, ctx: ctx)
          }
        }
      }

      let pinRoutes = ["drawer", "All Pages", "Side", "shallow pill"].map { ($0, false, false) }
        + [("drawer", true, false), ("All Pages", true, false), ("Side", true, false)]
        + (PixelScreen.wantsTwoX ? [("drawer", false, true)] : [])
      for (origin, toBox, dark) in pinRoutes {
        let theme = dark ? "dark" : "light"
        let destination = toBox ? "Pin box" : "Pinned line"
        s.test("sidebar at the top and bottom, review 11 direct \(origin) pickup to \(destination) at \(placement) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let t = try await self.topStrip(ctx, tree: [("pin", []), ("source", []), ("stay", []), ("favorite", [])],
                                          folder: origin == "drawer" ? ["source", "stay"] : [])
          let r = StripMouseReview(t: t, ctx: ctx)
          let (app, w) = (t.app, t.w)
          let (pin, source, favorite) = (try t.page("pin"), try t.page("source"), try t.page("favorite"))
          if origin != "drawer" { app.actions.removeFolder(t.folder) }
          try ctx.require(app.actions.makeFavorite(favorite), "the favorite well stays put when pickup adds targets")
          ctx.onCleanup { if favorite.isFavorite { app.actions.unfavorite(favorite, into: t.workspace) } }
          if !toBox { app.actions.togglePin(pin, notify: false) }
          if origin == "Side" { app.actions.toggleTabInSideView(source) }
          try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
          let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
          let space = try ctx.unwrap(drag.space, "strip space")
          @MainActor func sourcePoint() async throws -> NSPoint {
            if origin == "drawer" { app.sidebar.stripDropDown = t.folder.id }
            if origin == "All Pages" { app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID }
            let listRowID = "strip.allPages.row.\(source.id)"
            try await ctx.waitUntil("the pickup surface is laid out", timeout: 3) {
              switch origin {
              case "drawer": return drag.drawerRect != nil
              case "All Pages": return E2EViewFrames.visibleFrame(listRowID, in: w) != nil
              default: return E2EViewFrames.visibleFrame("strip.pill.\(source.id)", in: w) != nil
              }
            }
            await ctx.sleep(0.35)
            switch origin {
            case "drawer":
              let panel = try r.frame("strip.drawer")
              let row = try ctx.unwrap(E2EViewFrames.frames("strip.pill.\(source.id)", in: w).first { panel.contains(r.at($0)) },
                                       "source inside the folder drawer")
              return r.at(row, 0.35)
            case "All Pages": return r.at(try r.frame(listRowID), 0.35)
            case "shallow pill":
              let pill = try r.pill(source.id)
              return CGPoint(x: pill.minX + 6, y: placement == .bottom ? pill.maxY - 4 : pill.minY + 4)
            default: return r.at(try r.pill(source.id))
            }
          }
          @MainActor func pinFrame() -> CGRect? { toBox ? (origin == "Side" ? drag.pinCellTarget : drag.pinTarget) : drag.pinnedRuleHit }
          let firstPress = try await sourcePoint()
          // Read the destination's carried layout once. The box only exists after pickup, and the line shifts with the
          // leading slot. The gesture under test starts fresh and posts no sample between its press and the destination.
          let probe = await StripProofMouse.press(at: firstPress, in: w)
          defer { probe.release() }
          probe.move(to: CGPoint(x: firstPress.x + 12, y: firstPress.y))
          try await ctx.waitUntil("the carried layout shows Pin", timeout: 3) { drag.liftedPage === source && pinFrame() != nil }
          await ctx.sleep(0.18)
          let measured = try ctx.unwrap(pinFrame(), "Pin in the carried layout")
          probe.release(at: firstPress)
          try await self.finishStripProof(t, ctx: ctx)
          let start = try await sourcePoint()
          let end = space.convert(r.at(measured), to: nil)
          let before = StripProofState(t)
          let mouse = await StripProofMouse.press(at: start, in: w)
          defer { mouse.release() }
          if origin == "shallow pill" {
            let strip = space.convert(drag.stripRect, to: nil)
            let outside = CGPoint(x: start.x, y: placement == .bottom ? strip.maxY + 4 : strip.minY - 4)
            try ctx.require(abs(start.x - end.x) <= StripDrag.homeTravel, "Pin is still in the pill's horizontal pickup band")
            mouse.move(to: outside)
            try await ctx.waitUntil("one shallow move lifts the pill", timeout: 3) { drag.liftedPage === source }
            try ctx.require(!drag.handedOff, "the shallow lift stays with the strip")
          }
          mouse.move(to: end)
          let localEnd = space.convert(end, from: nil)
          try await ctx.waitUntil("one event brings the pointer onto the visible Pin target", timeout: 3) {
            drag.liftedPage === source && hypot(drag.pointer.x - localEnd.x, drag.pointer.y - localEnd.y) < 2
              && pinFrame()?.contains(drag.pointer) == true
          }
          ctx.expect(drag.overPin, "Pin lights without a corrective move", "hit \(end), target \(StripPillDragProbe.target)")
          if PixelScreen.wantsTwoX && origin == "drawer" && !toBox { ctx.capture(w, "a14-drawer-to-pin-\(placement)-\(theme)") }
          mouse.release()
          try await self.finishStripProof(t, ctx: ctx)
          ctx.expect(source.parent == nil && source.folderID == nil && source.pinned && t.workspace.section(of: source) == .main,
                     "the release moves the chosen page into Pinned as a root")
          let pins = toBox ? [] : [pin.id]
          let order = before.main.filter { $0 != source.id && !pins.contains($0) }
          ctx.expectEqual(t.workspace.primaryTabs.map(\.id), pins + [source.id] + order,
                          "the page goes to the end of Pinned, before the loose roots")
          ctx.expectEqual(t.workspace.allSideTabs.map(\.id), before.side.filter { $0 != source.id }, "Side's other pages stay in order")
          before.undo(in: t, ctx: ctx)
        }
      }
    }

    for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
      let theme = dark ? "dark" : "light"
      s.test("sidebar at the top and bottom, review 11 chooser above a scrolling bottom drawer (\(theme))",
             timeout: 60, requires: requires) { ctx in
        let members = (1...22).map { "member \($0)" }
        let t = try await self.topStrip(ctx, tree: (["source"] + members + ["target", "keep"]).map { ($0, []) },
                                        folder: [], inPlace: true, folderAt: Array(1...members.count))
        let r = StripMouseReview(t: t, ctx: ctx)
        let (app, w) = (t.app, t.w)
        let (source, target) = (try t.page("source"), try t.page("target"))
        try await self.prepareStripProof(t, placement: .bottom, dark: dark, ctx: ctx)
        app.sidebar.stripDropDown = t.folder.id
        let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
        try await ctx.waitUntil("the bottom drawer can scroll down", timeout: 3) {
          drag.drawerViewport != nil && drag.drawerScrollEdges.after
        }
        await ctx.sleep(0.35)
        let before = StripProofState(t)
        let mouse = await StripProofMouse.press(at: r.at(try r.pill(source.id)), in: w)
        defer { mouse.release() }
        let start = r.at(try r.pill(source.id))
        mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
        try await ctx.waitUntil("the source pill is lifted", timeout: 3) { drag.liftedPage === source }
        await ctx.sleep(0.25)
        let button = try await self.holdStripChoice("subpage", over: target, mouse: mouse, review: r)
        let space = try ctx.unwrap(drag.space, "strip space")
        let viewport = space.convert(try ctx.unwrap(drag.drawerViewport, "the visible drawer rows"), to: nil)
        let overlap = button.intersection(viewport)
        let point = CGPoint(x: overlap.midX, y: viewport.minY + 15)
        try ctx.require(overlap.contains(point), "the choice overlaps the drawer's bottom scroll zone",
                        "button \(button), drawer rows \(viewport)")
        let scrolled = StripFeedbackProbe.edgeScrolled
        mouse.move(to: point)
        try await ctx.waitUntil("Subpage lights over the drawer", timeout: 2) { drag.chosenSubpageParent === target }
        await ctx.sleep(0.68)
        if PixelScreen.wantsTwoX { ctx.capture(w, "a14-drawer-under-choice-\(theme)") }
        ctx.expect(drag.chosenSubpageParent === target && StripFeedbackProbe.edgeScrolled == scrolled,
                   "the drawer cannot scroll out from under a selected choice", "scrolled \(StripFeedbackProbe.edgeScrolled - scrolled) pt, pick \(StripPillDragProbe.target)")
        mouse.release()
        try await self.finishStripProof(t, ctx: ctx)
        self.expectStripChoice(.subpage, source: source, target: target, before: before, in: t, ctx: ctx)
      }

      for direct in [true, false] {
        let route = direct ? "direct release" : "move then release"
        s.test("sidebar at the top and bottom, review 11 choice over faded All Pages source (\(route), \(theme))",
               timeout: 90, requires: requires) { ctx in
          let names = (1...11).map { "loose page \($0)" } + ["source"]
          let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
          let r = StripMouseReview(t: t, ctx: ctx)
          let (app, w) = (t.app, t.w)
          let source = try t.page("source")
          let candidates = try names.dropLast().map { try t.page($0) }
          app.actions.removeFolder(t.folder)
          try await self.prepareStripProof(t, placement: .bottom, dark: dark, ctx: ctx)
          let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
          for returnHome in [false, true] where direct || !returnHome {
            app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
            let rowID = "strip.allPages.row.\(source.id)"
            try await ctx.waitUntil("the bottom row in All Pages is visible", timeout: 3) {
              E2EViewFrames.visibleFrame(rowID, in: w).map { $0.height > 20 } == true
            }
            await ctx.sleep(0.35)
            let start = r.at(try r.frame(rowID), 0.35)
            let before = StripProofState(t)
            let mouse = await StripProofMouse.press(at: start, in: w)
            defer { mouse.release() }
            mouse.move(to: CGPoint(x: start.x, y: start.y + 14))
            try await ctx.waitUntil("All Pages lifts the source row", timeout: 3) { drag.liftedPage === source }
            mouse.move(to: CGPoint(x: start.x, y: start.y + 44))
            try await ctx.waitUntil("All Pages fades but the source home remains armed", timeout: 3) {
              drag.allPagesHome?.armed == true && drag.allPagesHome?.returned == false
            }
            let space = try ctx.unwrap(drag.space, "strip space")
            // Reclaim at an actual gap before aiming at the held pill.
            let early = try ctx.unwrap(drag.stripFrames[candidates[2].id], "an earlier visible pill")
            mouse.move(to: space.convert(CGPoint(x: early.minX - 1, y: early.midY), to: nil))
            try await ctx.waitUntil("the strip takes the drag back and lays out a slot", timeout: 3) {
              !drag.handedOff && drag.stripSlot != nil
            }
            await ctx.sleep(0.18)
            let home = space.convert(try ctx.unwrap(drag.allPagesHome?.rowRect, "the source home in the faded list"), to: nil)
            let target = try ctx.unwrap(candidates.reversed().first { page in
              guard let frame = drag.stripFrames[page.id], drag.pillsRect.insetBy(dx: 30, dy: 0).contains(r.at(frame)) else { return false }
              return space.convert(r.at(frame), to: nil).x < home.maxX - 24
            }, "an eligible pill next to the All Pages list")
            let button = try await self.holdStripChoice("subpage", over: target, mouse: mouse, review: r)
            let overlap = button.intersection(home)
            try ctx.require(overlap.width >= 6 && overlap.height >= 6, "Subpage overlaps the armed All Pages row",
                            "choice \(button), home \(home)")
            let point = r.at(overlap)
            if returnHome {
              let offer = try ctx.unwrap(drag.pageDropOffer, "the two choices")
              let outsideX = min(home.maxX - 5, space.convert(offer.bounds, to: nil).maxX + 8)
              let outside = CGPoint(x: outsideX, y: point.y)
              if space.convert(offer.bounds, to: nil).contains(outside) {
                mouse.move(to: CGPoint(x: home.minX + 5, y: point.y))
              } else {
                mouse.move(to: outside)
              }
              try await ctx.waitUntil("the deliberate source return brings the list back", timeout: 2) {
                drag.allPagesHome?.returned == true && drag.pageDropOffer == nil
              }
              mouse.release()
              try await self.finishStripProof(t, ctx: ctx)
              before.expectRestored(in: t, ctx: ctx)
              ctx.expectEqual(t.app.undoChangeCount, before.undoCount, "returning to the row adds no Undo")
            } else {
              if !direct {
                mouse.move(to: point)
                await ctx.sleep(0.22)
                ctx.expect(drag.chosenSubpageParent === target && drag.allPagesHome?.returned == false,
                           "Subpage stays lit and All Pages stays faded at the overlap")
              }
              if PixelScreen.wantsTwoX { ctx.capture(w, "a14-all-pages-\(direct ? "direct" : "move")-\(theme)") }
              mouse.release(at: point)
              try await self.finishStripProof(t, ctx: ctx)
              self.expectStripChoice(.subpage, source: source, target: target, before: before, in: t, ctx: ctx)
            }
          }
        }
      }
    }
    addStripEdgeOwnershipTests(s, requires: requires)
    addStripOwnerChoiceTests(s, requires: requires)
    addStripRimRetargetTests(s, requires: requires)
    addStripChooserExitTests(s, requires: requires)
    addStripSteadyChooserTests(s, requires: requires)
  }

  @MainActor
  private func addStripRimRetargetTests(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    for placement in [SidebarPlacement.top, .bottom] {
      for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
        let theme = dark ? "dark" : "light"
        s.test("sidebar at the top and bottom, review 13 bare pill edge scroll at \(placement) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let names = ["source"] + (1...65).map { "page \($0)" }
          let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
          let r = StripMouseReview(t: t, ctx: ctx)
          let (source, early, held, neighbor, landing) = (try t.page("source"), try t.page("page 3"), try t.page("page 48"),
                                                         try t.page("page 49"), try t.page("page 51"))
          t.app.actions.removeFolder(t.folder)
          try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
          let drag = try ctx.unwrap(t.app.dragController.strip?.row.drag, "strip drag")
          let space = try ctx.unwrap(drag.space, "strip space")
          let pills = try ctx.unwrap(t.app.dragController.strip?.row.pills, "strip pills")
          let pill = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(source.id)", in: t.w), "the source pill view")
          let scroll = try ctx.unwrap(pill.enclosingScrollView, "the pills' scroll view")
          let clip = scroll.contentView
          let document = try ctx.unwrap(scroll.documentView, "the pills' document view")
          let before = StripProofState(t)
          let start = r.at(try r.pill(source.id))
          let mouse = await StripProofMouse.press(at: start, in: t.w)
          defer { mouse.release() }
          mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
          try await ctx.waitUntil("the source pill lifts", timeout: 3) { drag.liftedPage === source }
          await ctx.sleep(0.35)
          let earlyFrame = try ctx.unwrap(drag.stripFrames[early.id], "an early pill away from the edge")
          mouse.move(to: space.convert(CGPoint(x: earlyFrame.maxX + 1, y: earlyFrame.midY), to: nil))
          try await ctx.waitUntil("a slot opens before the scroll edge", timeout: 2) { drag.stripSlot != nil }
          let neighborFrame = try ctx.unwrap(pills.laidFrame(for: neighbor.id), "the bare pill frame")
          let nextX = space.convert(CGPoint(x: neighborFrame.midX, y: neighborFrame.midY), from: document).x
          clip.scroll(to: CGPoint(x: clip.bounds.minX + nextX - drag.pillsRect.maxX + 10, y: clip.bounds.minY))
          scroll.reflectScrolledClipView(clip)
          let heldFrame = try ctx.unwrap(drag.stripFrames[held.id], "a visible pill before the edge zone")
          mouse.move(to: space.convert(r.at(heldFrame, 0.9), to: nil))
          try await ctx.waitUntil("the pill beside the edge opens a chooser", timeout: 2) { drag.pageDropOffer?.pageID == held.id }
          let bare = try ctx.unwrap(drag.stripFrames[neighbor.id], "the neighboring bare pill")
          let edge = CGPoint(x: drag.pillsRect.maxX - 10, y: bare.midY + (placement == .top ? 2 : -2))
          try ctx.require(bare.contains(edge) && drag.stripScrollEdges.after,
                          "the neighbor lies under the real right edge zone", "bare \(bare), edge \(edge)")
          let scrolled = StripFeedbackProbe.edgeScrolled
          mouse.move(to: space.convert(edge, to: nil))
          let advanced = await ctx.poll(timeout: 2) {
            guard let frame = drag.stripFrames[landing.id] else { return false }
            return StripFeedbackProbe.edgeScrolled > scrolled && frame.maxX < drag.pillsRect.maxX - 55
          }
          if PixelScreen.wantsTwoX { ctx.capture(t.w, "a16-edge-\(placement)-\(theme)") }
          try ctx.require(advanced, "the bare pill lets the edge scroll reveal a new drop point", "scrolled \(StripFeedbackProbe.edgeScrolled - scrolled) pt")
          let frame = try ctx.unwrap(drag.stripFrames[landing.id], "the newly revealed pill")
          mouse.move(to: space.convert(CGPoint(x: frame.minX - 1, y: frame.midY), to: nil))
          try await ctx.waitUntil("the slot opens just before the newly revealed pill", timeout: 2) { drag.slotBefore == landing.id }
          mouse.release()
          try await self.finishStripProof(t, ctx: ctx)
          let expected = before.main.filter { $0 != source.id }.flatMap { $0 == landing.id ? [source.id, $0] : [$0] }
          ctx.expectEqual(t.workspace.primaryTabs.map(\.id), expected, "release uses the newly revealed gap")
          before.undo(in: t, ctx: ctx)
        }
      }
      for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
        let theme = dark ? "dark" : "light"
        for toGap in [false, true] {
          let destination = toGap ? "gap" : "leading half"
          s.test("sidebar at the top and bottom, review 13 rim hold to \(destination) at \(placement) (\(theme))",
                 timeout: 60, requires: requires) { ctx in
            let names = ["a", "p", "b", "c", "source"] + (toGap ? (1...45).map { "more \($0)" } : [])
            let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
            let r = StripMouseReview(t: t, ctx: ctx)
            let (a, p, b, c, source) = (try t.page("a"), try t.page("p"), try t.page("b"), try t.page("c"), try t.page("source"))
            t.app.actions.removeFolder(t.folder)
            try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
            let drag = try ctx.unwrap(t.app.dragController.strip?.row.drag, "strip drag")
            let space = try ctx.unwrap(drag.space, "strip space")
            let before = StripProofState(t)
            let start = r.at(try r.pill(source.id))
            let mouse = await StripProofMouse.press(at: start, in: t.w)
            defer { mouse.release() }
            mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
            try await ctx.waitUntil("the source pill lifts", timeout: 3) { drag.liftedPage === source }
            await ctx.sleep(0.35)
            let next = try ctx.unwrap(drag.stripFrames[c.id], "the pill beyond B")
            mouse.move(to: space.convert(CGPoint(x: next.maxX + 1, y: next.midY), to: nil))
            try await ctx.waitUntil("the starting slot is beyond B", timeout: 2) {
              guard let slot = drag.stripSlot, let frame = drag.stripFrames[b.id] else { return false }
              return slot.minX >= frame.maxX
            }
            let rim = r.at(try ctx.unwrap(drag.stripFrames[b.id], "B before the hold"), 0.9)
            mouse.move(to: space.convert(rim, to: nil))
            try await ctx.waitUntil("B's trailing rim opens the choices", timeout: 2) { drag.pageDropOffer?.pageID == b.id }
            let target = try ctx.unwrap(drag.stripFrames[b.id], "B after the hold")
            let end: CGPoint
            if toGap {
              let previous = try ctx.unwrap(drag.stripFrames[p.id], "the pill before B")
              let left = try ctx.unwrap(drag.stripFrames[a.id], "the pill before the gap")
              try ctx.require(left.maxX < previous.minX, "there is a real gap beside P")
              end = CGPoint(x: (left.maxX + previous.minX) / 2, y: target.midY + (placement == .top ? 2 : -2))
              let bounds = try ctx.unwrap(drag.pageDropOffer?.bounds, "the open chooser's bounds")
              try ctx.require((bounds.minX...bounds.maxX).contains(end.x), "the chooser's width reaches across P to the gap",
                              "chooser \(bounds), gap point \(end)")
            } else {
              end = r.at(target, 0.1)
            }
            mouse.move(to: space.convert(end, to: nil))
            try await ctx.waitUntil("the sideways drag reaches the drop point", timeout: 2) {
              hypot(drag.pointer.x - end.x, drag.pointer.y - end.y) < 1
            }
            if PixelScreen.wantsTwoX {
              await ctx.sleep(0.1)
              ctx.capture(t.w, "a16-rim-\(toGap ? "gap" : "half")-\(placement)-\(theme)")
            }
            mouse.release()
            try await self.finishStripProof(t, ctx: ctx)
            let first = (toGap ? [a, source, p, b, c] : [a, p, source, b, c]).map(\.id)
            ctx.expectEqual(t.workspace.primaryTabs.map(\.id), first + before.main.dropFirst(5), "release uses the new positional gap")
            ctx.expect(source.parent == nil && source.folderID == nil, "sideways travel keeps the source a loose root")
            before.undo(in: t, ctx: ctx)
          }
        }

        s.test("sidebar at the top and bottom, review 14 compressed drawer hold at \(placement) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let names = ["a", "b", "c", "source", "stay"]
          let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: ["source", "stay"])
          let r = StripMouseReview(t: t, ctx: ctx)
          let (a, b, c, source) = (try t.page("a"), try t.page("b"), try t.page("c"), try t.page("source"))
          try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
          let w = t.w, savedFrame = w.frame
          ctx.onCleanup { w.setFrame(savedFrame, display: true) }
          let drag = try ctx.unwrap(t.app.dragController.strip?.row.drag, "strip drag")
          let space = try ctx.unwrap(drag.space, "strip space")
          for _ in 0..<4 where abs(drag.pillsRect.width - 600) > 2 {
            var frame = w.frame
            frame.size.width = max(Metrics.windowMinSize.width, frame.width + 600 - drag.pillsRect.width)
            w.setFrame(frame, display: true)
            await ctx.sleep(0.25)
          }
          try ctx.require(abs(drag.pillsRect.width - 600) <= 2, "the four pills share 600 pt", "width \(drag.pillsRect.width)")
          let before = StripProofState(t)
          let start = try await self.stripListPress(source, fromDrawer: true, review: r)
          let mouse = await StripProofMouse.press(at: start, in: w)
          defer { mouse.release() }
          mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
          try await ctx.waitUntil("the drawer lifts the page", timeout: 3) { drag.liftedPage === source }
          await ctx.sleep(0.35)
          let first = try ctx.unwrap(drag.stripFrames[a.id], "the first pill")
          let original = try ctx.unwrap(drag.stripFrames[b.id], "B before the slot")
          let next = try ctx.unwrap(drag.stripFrames[c.id], "C before the slot")
          let aim = CGPoint(x: first.minX + 292, y: original.midY)
          try ctx.require(original.contains(aim), "the original pointer is on B's trailing rim", "aim \(aim), B \(original)")
          let realClock = drag.clock
          var now = realClock()
          drag.clock = { now }
          defer { drag.clock = realClock }
          mouse.move(to: space.convert(aim, to: nil))
          try await ctx.waitUntil("the pointer starts the hold on B", timeout: 2) {
            hypot(drag.pointer.x - aim.x, drag.pointer.y - aim.y) < 1 && StripPillDragProbe.waitingOnPage
          }
          await ctx.sleep(0.08)
          // Repeat the 12 pt move before the chooser appears. A hold must never slide C under this x (2026-12-08).
          let moved = CGPoint(x: aim.x, y: aim.y + (placement == .top ? -12 : 12))
          now += 0.12
          mouse.move(to: space.convert(moved, to: nil))
          try await ctx.waitUntil("the pointer moves 12 pt toward the window edge", timeout: 2) {
            hypot(drag.pointer.x - moved.x, drag.pointer.y - moved.y) < 1
          }
          ctx.expect(drag.stripFrames[b.id] == original && drag.stripFrames[c.id] == next && drag.stripSlot == nil,
                     "the pending hold leaves B and C at their original frames without opening a slot")
          now += 0.1
          drag.retrack(scrolled: false)
          ctx.expect(drag.pageDropOffer == nil, "the 12 pt move restarts the dwell")
          now += TabDragSession.attachDwell
          drag.retrack(scrolled: false)
          try await ctx.waitUntil("the stationary hold opens a chooser", timeout: 2) {
            drag.pageDropOffer != nil && E2EViewFrames.visibleFrame("strip.dropChoice.subpage", in: w) != nil
          }
          ctx.expectEqual(drag.pageDropOffer?.pageID, b.id, "the offer belongs to the originally held page")
          ctx.expect(drag.stripFrames[b.id] == original && drag.stripFrames[c.id] == next && drag.stripSlot == nil,
                     "the open chooser leaves both pills in place")
          let button = try r.frame("strip.dropChoice.subpage")
          mouse.move(to: r.at(button))
          try await ctx.waitUntil("Subpage lights", timeout: 2) { drag.chosenSubpageParent != nil }
          if PixelScreen.wantsTwoX { ctx.capture(w, "a17-compressed-\(placement)-\(theme)") }
          mouse.release()
          try await self.finishStripProof(t, ctx: ctx)
          self.expectStripChoice(.subpage, source: source, target: b, before: before, in: t, ctx: ctx)
        }
      }
    }
  }

  @MainActor
  private func addStripChooserExitTests(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    for placement in [SidebarPlacement.top, .bottom] {
      for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
        let theme = dark ? "dark" : "light"
        s.test("sidebar at the top and bottom, review 14 direct neighbor release at \(placement) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let names = ["b", "c", "source", "stay", "keep"] + (1...45).map { "more \($0)" }
          let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: ["source", "stay"], inPlace: true)
          let r = StripMouseReview(t: t, ctx: ctx)
          let (b, c, source) = (try t.page("b"), try t.page("c"), try t.page("source"))
          t.app.actions.goToTab(try t.page("keep"))
          try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
          let drag = try ctx.unwrap(t.app.dragController.strip?.row.drag, "strip drag")
          let space = try ctx.unwrap(drag.space, "strip space")
          let pill = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(b.id)", in: t.w), "the first pill")
          let scroll = try ctx.unwrap(pill.enclosingScrollView, "the strip scroll view")
          scroll.contentView.scroll(to: .zero)
          scroll.reflectScrolledClipView(scroll.contentView)
          let before = StripProofState(t)
          let start = try await self.stripListPress(source, fromDrawer: true, review: r)
          let mouse = await StripProofMouse.press(at: start, in: t.w)
          defer { mouse.release() }
          mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
          try await ctx.waitUntil("the drawer lifts X", timeout: 3) { drag.liftedPage === source }
          await ctx.sleep(0.25)
          let second = try ctx.unwrap(drag.stripFrames[c.id], "C")
          mouse.move(to: space.convert(CGPoint(x: second.maxX + 1, y: second.midY), to: nil))
          try await ctx.waitUntil("the slot opens immediately after C", timeout: 2) {
            guard let slot = drag.stripSlot, let frame = drag.stripFrames[c.id] else { return false }
            return abs(slot.minX - frame.maxX - 4) < 1
          }
          let left = try ctx.unwrap(drag.stripFrames[b.id], "B with the slot beyond C")
          let right = try ctx.unwrap(drag.stripFrames[c.id], "C with the slot beyond C")
          try ctx.require(left.width == 36 && right.width == 36 && right.minX - left.minX == 40
                          && !drag.stripScrollEdges.before && before.side.isEmpty && !t.workspace.tabs.contains(where: \.pinned),
                          "B and C are the first two 36 pt pills with empty Pinned and Side", "B \(left), C \(right)")
          let startY = placement == .top ? left.minY : left.maxY
          let inward: CGFloat = placement == .top ? 1 : -1
          let aim = CGPoint(x: left.minX + 24, y: startY + inward)
          let release = CGPoint(x: left.minX + 67, y: startY + 14 * inward)
          try ctx.require(right.contains(release), "the release is on C's trailing half")
          mouse.move(to: space.convert(aim, to: nil))
          try await ctx.waitUntil("holding at (24, 1) opens both buttons on B", timeout: 2) {
            drag.pageDropOffer?.pageID == b.id && drag.pageDropOffer?.choices.count == 2
          }
          mouse.release(at: space.convert(release, to: nil))
          try await self.finishStripProof(t, ctx: ctx)
          // lint: spelling-ok an E2E capture or suite name, which baselines and briefs look up
          if PixelScreen.wantsTwoX { ctx.capture(t.w, "a17-neighbour-\(placement)-\(theme)") }
          let expected = before.main.filter { $0 != source.id }.flatMap { $0 == c.id ? [$0, source.id] : [$0] }
          ctx.expectEqual(t.workspace.primaryTabs.map(\.id), expected, "the direct release at (67, 14) puts X after C")
          ctx.expect(source.parent == nil && source.folderID == nil && !source.pinned && t.workspace.section(of: source) == .main,
                     "X becomes a loose Main root")
          ctx.expectEqual(t.workspace.allSideTabs.map(\.id), before.side, "Side remains empty")
          before.undo(in: t, ctx: ctx)
        }

        s.test("sidebar at the top and bottom, review 14 diagonal to Subpage at \(placement) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let fromDrawer = placement == .top
          let names = ["source", "first", "keep", "b", "side"] + (fromDrawer ? ["stay"] : [])
          let t = try await self.topStrip(ctx, tree: names.map { ($0, []) },
                                          folder: fromDrawer ? ["source", "stay"] : [], inPlace: fromDrawer)
          let r = StripMouseReview(t: t, ctx: ctx)
          let (app, w) = (t.app, t.w)
          let (source, b, side) = (try t.page("source"), try t.page("b"), try t.page("side"))
          if !fromDrawer { app.actions.removeFolder(t.folder) }
          let (width, showing) = (app.rightPanel.savedWidth, app.rightPanel.isShowingOrOpening)
          ctx.onCleanup { app.rightPanel.width = width; app.rightPanel.showing = showing }
          app.actions.toggleTabInSideView(side)
          if !app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
          try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
          app.rightPanel.width = app.rightPanel.maxWidth
          if placement == .top {
            let (focus, showTopBar) = (app.focus.focusMode, app.layout.showTopBar)
            let frame = w.frame
            ctx.onCleanup {
              app.setFocusMode(focus)
              app.setTopBarShowing(showTopBar)
              w.setFrame(frame, display: true)
            }
            // Hide the title bar so the top strip's chooser crosses the Side card too.
            app.setFocusMode(true)
            app.setLeftPanel(showing: true, floating: false)
            app.setTopBarShowing(false)
            // Leave room above the docked strip for the menu bar and the test display's hot edge.
            let screen = try ctx.unwrap(w.screen, "the top strip's screen")
            var belowMenu = frame
            belowMenu.size.height = min(frame.height, screen.visibleFrame.height - 64)
            belowMenu.origin.y = screen.visibleFrame.maxY - belowMenu.height - 32
            w.setFrame(belowMenu, display: true)
          }
          app.actions.setSecondary(side, in: t.workspace)
          app.rightPanel.showing = true
          await ctx.sleep(0.35)
          let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
          let space = try ctx.unwrap(drag.space, "strip space")
          let content = try ctx.unwrap(w.contentView, "window content")
          let before = StripProofState(t)
          let start = fromDrawer ? try await self.stripListPress(source, fromDrawer: true, review: r) : r.at(try r.pill(source.id))
          let mouse = await StripProofMouse.press(at: start, in: w)
          defer { mouse.release() }
          mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
          try await ctx.waitUntil("the source row lifts X", timeout: 3) { drag.liftedPage === source }
          await ctx.sleep(0.35)
          let frame = try ctx.unwrap(drag.stripFrames[b.id], "wide pill B")
          let startY = placement == .top ? frame.minY : frame.maxY
          let inward: CGFloat = placement == .top ? 1 : -1
          let aim = CGPoint(x: frame.midX, y: startY + 28 * inward)
          let backedUp = CGPoint(x: frame.midX, y: startY + 10 * inward)
          let diagonal = CGPoint(x: frame.midX + 6, y: startY + 16 * inward)
          let realClock = drag.clock
          var now = realClock()
          drag.clock = { now }
          defer { drag.clock = realClock }
          mouse.move(to: space.convert(aim, to: nil))
          try await ctx.waitUntil("the hold begins 28 pt in", timeout: 2) {
            hypot(drag.pointer.x - aim.x, drag.pointer.y - aim.y) < 1 && StripPillDragProbe.waitingOnPage
          }
          now += 0.06
          mouse.move(to: space.convert(backedUp, to: nil))
          let movedBack = await ctx.poll(timeout: 1) { hypot(drag.pointer.x - backedUp.x, drag.pointer.y - backedUp.y) < 1 }
          try ctx.require(movedBack && drag.pageDropOffer == nil, "the pointer moves back to 10 pt while waiting",
                          "pointer \(drag.pointer), aimed \(backedUp), mouse \(NSEvent.mouseLocation), window \(w.frame), "
                            + "handoff \(drag.handedOff), strip \(drag.stripRect)")
          now += TabDragSession.attachDwell + 0.01
          drag.retrack(scrolled: false)
          try await ctx.waitUntil("the chooser opens on B", timeout: 2) { drag.pageDropOffer?.pageID == b.id }
          let offer = try ctx.unwrap(drag.pageDropOffer, "the open chooser")
          let button = try ctx.unwrap(offer.frame(for: .subpage), "Subpage")
          let end = space.convert(r.at(button), to: nil)
          try ctx.require(app.sidebar.dropFrames.sideCard?.contains(CGPoint(x: end.x, y: content.bounds.height - end.y)) == true,
                          "Subpage's center is over the open Side card", "button \(end), Side \(String(describing: app.sidebar.dropFrames.sideCard))")
          try ctx.require(offer.anchor.contains(diagonal), "the (6, 16) diagonal sample is still inside B")
          mouse.move(to: space.convert(diagonal, to: nil))
          try await ctx.waitUntil("the drag samples 6 pt right and 16 pt in", timeout: 2) {
            hypot(drag.pointer.x - diagonal.x, drag.pointer.y - diagonal.y) < 1
          }
          ctx.expect(drag.pageDropOffer?.pageID == b.id, "the chooser stays open across B")
          let edge = placement == .top ? offer.anchor.maxY : offer.anchor.minY
          let buttonEdge = placement == .top ? button.minY : button.maxY
          let y = (edge + buttonEdge) / 2
          let x = diagonal.x + (button.midX - diagonal.x) * (y - diagonal.y) / (button.midY - diagonal.y)
          mouse.move(to: space.convert(CGPoint(x: x, y: y), to: nil))
          await ctx.sleep(0.04)
          mouse.move(to: end)
          await ctx.sleep(0.04)
          if PixelScreen.wantsTwoX { ctx.capture(w, "a17-diagonal-\(placement)-\(theme)") }
          mouse.release(at: end)
          try await self.finishStripProof(t, ctx: ctx)
          self.expectStripChoice(.subpage, source: source, target: b, before: before, in: t, ctx: ctx)
        }
      }
    }
  }

  @MainActor
  private func addStripSteadyChooserTests(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    for placement in [SidebarPlacement.top, .bottom] {
      for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
        let theme = dark ? "dark" : "light"
        s.test("sidebar at the top and bottom, review 14 owner 5 steady chooser at \(placement) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let t = try await self.topStrip(ctx, tree: ["leading", "source", "b", "trailing"].map { ($0, []) }, folder: [])
          let r = StripMouseReview(t: t, ctx: ctx)
          let (source, b) = (try t.page("source"), try t.page("b"))
          t.app.actions.removeFolder(t.folder)
          t.app.actions.goToTab(source)
          try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
          let drag = try ctx.unwrap(t.app.dragController.strip?.row.drag, "strip drag")
          let space = try ctx.unwrap(drag.space, "strip space")
          let realClock = drag.clock
          var now = realClock()
          drag.clock = { now }
          defer { drag.clock = realClock }
          let before = StripProofState(t)
          let start = r.at(try r.pill(source.id))
          let mouse = await StripProofMouse.press(at: start, in: t.w)
          defer { mouse.release() }
          mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
          try await ctx.waitUntil("lifting X shows its own pickup slot before B", timeout: 3) {
            drag.liftedPage === source && drag.slotBefore == b.id && drag.stripSlot != nil
          }
          await ctx.sleep(0.25)
          let slot = try ctx.unwrap(E2EViewFrames.taggedView("strip.dropSlot", in: t.w)?.superview as? StripDropSlot,
                                    "the dashed pickup slot")
          let slotFrame = slot.convert(slot.bounds, to: nil)
          let pillFrames = drag.stripFrames
          try ctx.require(!slot.isHidden && slot.alphaValue > 0.95 && slot.lit, "the pickup outline is visible")
          let bFrame = try ctx.unwrap(pillFrames[b.id], "B beside the pickup slot")
          let aim = r.at(bFrame, 0.42)
          now += DragController.pickUpHold + 0.01
          mouse.move(to: space.convert(aim, to: nil))
          try await ctx.waitUntil("B starts a pending hold beside the pickup slot", timeout: 2) {
            hypot(drag.pointer.x - aim.x, drag.pointer.y - aim.y) < 1 && StripPillDragProbe.waitingOnPage
          }
          ctx.expect(drag.stripFrames == pillFrames && slot.convert(slot.bounds, to: nil) == slotFrame
                     && !slot.isHidden && slot.alphaValue > 0.95 && slot.lit, "a pending hold keeps every pill and the pickup outline")
          now += TabDragSession.attachDwell + 0.01
          drag.retrack(scrolled: false)
          try await ctx.waitUntil("Folder and Subpage are visible on B", timeout: 2) {
            drag.pageDropOffer?.pageID == b.id
              && E2EViewFrames.visibleFrame("strip.dropChoice.folder", in: t.w) != nil
              && E2EViewFrames.visibleFrame("strip.dropChoice.subpage", in: t.w) != nil
          }
          let offer = try ctx.unwrap(drag.pageDropOffer, "B's chooser")
          let folder = try ctx.unwrap(offer.frame(for: .folder), "Folder")
          let subpage = try ctx.unwrap(offer.frame(for: .subpage), "Subpage")
          let seamX = (folder.maxX + subpage.minX) / 2
          let folderSeam = CGPoint(x: seamX - 1, y: folder.midY)
          let subpageSeam = CGPoint(x: seamX + 1, y: subpage.midY)
          let (pillEdge, buttonEdge) = placement == .top ? (offer.anchor.maxY, folder.minY) : (offer.anchor.minY, folder.maxY)
          let crossingY = (pillEdge + buttonEdge) / 2
          let folderCrossing = CGPoint(x: folderSeam.x, y: crossingY)
          let subpageCrossing = CGPoint(x: subpageSeam.x, y: crossingY)
          let held = CGPoint(x: seamX, y: bFrame.midY)
          let releaseChoice: StripPageDropChoice = dark ? .folder : .subpage
          let release = dark ? folderSeam : subpageSeam
          let samples: [(String, CGPoint, StripPageDropChoice?)] = [
            ("corridor near Folder", folderCrossing, .folder), ("Folder", r.at(folder), .folder),
            ("seam near Folder", folderSeam, .folder), ("seam near Subpage", subpageSeam, .subpage),
            ("Subpage", r.at(subpage), .subpage), ("seam back to Subpage", subpageSeam, .subpage),
            ("seam back to Folder", folderSeam, .folder), ("Folder again", r.at(folder), .folder),
            ("corridor toward the pill", folderCrossing, .folder), ("held pill", held, nil),
            ("corridor back to the buttons", subpageCrossing, .subpage), ("seam release", release, releaseChoice)
          ]
          for (label, point, choice) in samples {
            mouse.move(to: space.convert(point, to: nil))
            let reached = await ctx.poll(timeout: 0.2) {
              hypot(drag.pointer.x - point.x, drag.pointer.y - point.y) < 1
            }
            await ctx.sleep(0.07)
            if PixelScreen.wantsTwoX && label == "seam release" { ctx.capture(t.w, "a17-no-flicker-\(placement)-\(theme)") }
            let current = drag.pageDropOffer
            ctx.expect(reached && current?.pageID == b.id && current?.selected == choice, "\(label) lights the choice on that side")
            ctx.expect(drag.stripFrames == pillFrames && slot.convert(slot.bounds, to: nil) == slotFrame
                       && slot.alphaValue == 0, "\(label) keeps every pill still and the pickup outline hidden",
                       "slot \(slot.convert(slot.bounds, to: nil)), expected \(slotFrame), alpha \(slot.alphaValue)")
            ctx.expect(current?.bounds == offer.bounds && current?.frame(for: .folder) == folder
                       && current?.frame(for: .subpage) == subpage, "\(label) leaves both chooser frames still")
          }
          mouse.release()
          try await self.finishStripProof(t, ctx: ctx)
          self.expectStripChoice(releaseChoice, source: source, target: b, before: before, in: t, ctx: ctx)
        }
      }
    }
  }

  @MainActor
  private func addStripEdgeOwnershipTests(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    for dark in [false, true] where !dark || PixelScreen.wantsTwoX {
      let theme = dark ? "dark" : "light"
      for fromTitle in [false, true] {
        let origin = fromTitle ? "title" : "pill"
        s.test("sidebar at the top and bottom, review 12 horizontal chooser from \(origin) (\(theme))",
               timeout: 60, requires: requires) { ctx in
          let names = ["source"] + (1...45).map { "page \($0)" } + ["side"]
          let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
          let r = StripMouseReview(t: t, ctx: ctx)
          let (app, w) = (t.app, t.w)
          let (source, side) = (try t.page("source"), try t.page("side"))
          let candidates = try names.dropFirst().dropLast().map { try t.page($0) }
          app.actions.removeFolder(t.folder)
          let (width, showing) = (app.rightPanel.savedWidth, app.rightPanel.isShowingOrOpening)
          ctx.onCleanup { app.rightPanel.width = width; app.rightPanel.showing = showing }
          app.actions.toggleTabInSideView(side)
          if !app.rightPanel.isShowingOrOpening { app.toggleSplitScreen() }
          app.actions.goToTab(source)
          try await self.prepareStripProof(t, placement: .bottom, dark: dark, ctx: ctx)
          app.setLeftPanel(showing: true, floating: true)
          app.rightPanel.width = app.rightPanel.maxWidth
          try await ctx.waitUntil("the floating bottom strip has pills beyond its right edge", timeout: 3) {
            app.dragController.strip?.row.drag.stripScrollEdges.after == true
          }
          await ctx.sleep(0.35)
          let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
          let space = try ctx.unwrap(drag.space, "strip space")
          let content = try ctx.unwrap(w.contentView, "window content")
          let startFrame = fromTitle ? try r.frame("topbar.titleWords.\(source.id)") : try r.pill(source.id)
          let start = r.at(startFrame)
          let before = StripProofState(t)
          let mouse = await StripProofMouse.press(at: start, in: w)
          defer { mouse.release() }
          mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
          if fromTitle { try await self.carryTitleToStrip(from: start, mouse: mouse, review: r) }
          try await ctx.waitUntil("the \(origin) lifts the source", timeout: 3) {
            drag.liftedPage === source && drag.isExternal == fromTitle
          }
          await ctx.sleep(0.25)
          let endX = drag.pillsRect.maxX
          let target = try ctx.unwrap(candidates.reversed().first { page in
            guard let frame = drag.stripFrames[page.id] else { return false }
            return (32...78).contains(endX - r.at(frame, 0.42).x)
          }, "an eligible pill just before the right scroll zone")
          _ = try await self.holdStripChoice("subpage", over: target, mouse: mouse, review: r)
          let offer = try ctx.unwrap(drag.pageDropOffer, "the edge chooser")
          let button = try ctx.unwrap(offer.frame(for: .subpage), "the edge Subpage button")
          let local = CGPoint(x: drag.pillsRect.maxX - 10, y: max(button.minY + 1, drag.stripRect.minY - 6))
          let point = space.convert(local, to: nil)
          let sidePoint = CGPoint(x: point.x, y: content.bounds.height - point.y)
          try ctx.require(button.contains(local) && drag.stripRect.insetBy(dx: 0, dy: -8).contains(local)
                          && drag.stripScrollEdges.after && app.sidebar.dropFrames.sideCard?.contains(sidePoint) == true,
                          "Subpage overlaps the right scroll zone and the open Side card",
                          "button \(button), pointer \(local), strip \(drag.stripRect), side \(String(describing: app.sidebar.dropFrames.sideCard))")
          let scrolled = StripFeedbackProbe.edgeScrolled
          mouse.move(to: point)
          try await ctx.waitUntil("Subpage lights at the right edge", timeout: 2) { drag.chosenSubpageParent === target }
          await ctx.sleep(0.55)
          if PixelScreen.wantsTwoX { ctx.capture(w, "a15-horizontal-\(origin)-\(theme)") }
          ctx.expect(drag.chosenSubpageParent === target && StripFeedbackProbe.edgeScrolled == scrolled,
                     "the lit choice keeps its place beyond the edge-scroll wait",
                     "scrolled \(StripFeedbackProbe.edgeScrolled - scrolled) pt, pick \(StripPillDragProbe.target)")
          if drag.chosenSubpageParent === target {
            let approach = CGPoint(x: local.x, y: (offer.bounds.maxY + offer.anchor.minY) / 2)
            try ctx.require(offer.tracksChoices(approach) && !offer.anchor.contains(approach)
                            && drag.stripRect.insetBy(dx: 0, dy: -8).contains(approach),
                            "the approach also crosses the right scroll zone")
            mouse.move(to: space.convert(approach, to: nil))
            await ctx.sleep(0.55)
            ctx.expect(drag.pageDropOffer?.pageID == target.id && StripFeedbackProbe.edgeScrolled == scrolled,
                       "the approach keeps the chooser open and the strip still")
            mouse.move(to: point)
            try await ctx.waitUntil("Subpage lights after the approach", timeout: 2) { drag.chosenSubpageParent === target }
          }
          mouse.release()
          try await self.finishStripProof(t, ctx: ctx)
          self.expectStripChoice(.subpage, source: source, target: target, before: before, in: t, ctx: ctx)
        }
      }

      for placement in [SidebarPlacement.top, .bottom] {
        for fromDrawer in [true, false] {
          let origin = fromDrawer ? "drawer" : "All Pages"
          let capture = fromDrawer ? "drawer" : "all-pages"
          s.test("sidebar at the top and bottom, review 12 first-hit sticky Pin from \(origin) at \(placement) (\(theme))",
                 timeout: 60, requires: requires) { ctx in
            let names = ["pin", "source", "stay"] + (1...42).map { "page \($0)" } + ["favorite"]
            let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
            let r = StripMouseReview(t: t, ctx: ctx)
            let (app, w) = (t.app, t.w)
            let (pin, source, stay, favorite) = (try t.page("pin"), try t.page("source"), try t.page("stay"), try t.page("favorite"))
            if fromDrawer { app.actions.move([source, stay], into: t.folder) } else { app.actions.removeFolder(t.folder) }
            try ctx.require(app.actions.makeFavorite(favorite), "the favorite well stays put when pickup adds targets")
            ctx.onCleanup { if favorite.isFavorite { app.actions.unfavorite(favorite, into: t.workspace) } }
            app.actions.togglePin(pin, notify: false)
            try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
            let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
            let space = try ctx.unwrap(drag.space, "strip space")
            let page = try t.page("page 8")
            let pill = try ctx.unwrap(E2EViewFrames.taggedView("strip.pill.\(page.id)", in: w), "a loose Main pill view")
            let scroll = try ctx.unwrap(pill.enclosingScrollView, "the strip scroll view")
            let clip = scroll.contentView
            let document = try ctx.unwrap(scroll.documentView, "the strip scroll document")
            let most = max(0, document.bounds.width - clip.bounds.width)
            try ctx.require(most > 90, "there is enough scroll room to hide the Pinned line")
            clip.scroll(to: CGPoint(x: fromDrawer ? most : 90, y: 0))
            scroll.reflectScrolledClipView(clip)
            try await ctx.waitUntil("the Pinned line has scrolled off left", timeout: 2) {
              drag.pinnedRuleHit == nil && drag.stripScrollEdges.before
            }
            let before = StripProofState(t)
            let first = try await self.stripListPress(source, fromDrawer: fromDrawer, review: r)
            // Measure the sticky box during a pickup away from it, then start the gesture under test from a fresh press.
            let probe = await StripProofMouse.press(at: first, in: w)
            defer { probe.release() }
            probe.move(to: CGPoint(x: first.x + 12, y: first.y))
            try await ctx.waitUntil("a pickup away from the box shows sticky Pin", timeout: 3) {
              drag.liftedPage === source && drag.pinLabel != nil
            }
            let box = try ctx.unwrap(drag.pinLabel, "sticky Pin's hit frame")
            probe.release(at: first)
            try await self.finishStripProof(t, ctx: ctx)
            before.expectRestored(in: t, ctx: ctx)
            ctx.expectEqual(app.undoChangeCount, before.undoCount, "the measuring pickup adds no Undo")
            let start = try await self.stripListPress(source, fromDrawer: fromDrawer, review: r)
            try ctx.require(!drag.stripRect.contains(space.convert(start, from: nil)), "the original press is outside the strip")
            let end = space.convert(r.at(box), to: nil)
            let mouse = await StripProofMouse.press(at: start, in: w)
            defer { mouse.release() }
            mouse.move(to: end)
            try await ctx.waitUntil("the first drag event arrives on the measured box", timeout: 2) {
              drag.liftedPage === source && hypot(drag.pointer.x - box.midX, drag.pointer.y - box.midY) < 2
            }
            let lit = await ctx.poll(timeout: 0.5) { drag.pinLabel?.contains(drag.pointer) == true && drag.overPin }
            if PixelScreen.wantsTwoX { ctx.capture(w, "a15-sticky-\(capture)-\(placement)-\(theme)") }
            ctx.expect(lit, "sticky Pin appears and lights under the first drag event", "hit \(String(describing: drag.pinLabel)), pick \(StripPillDragProbe.target)")
            mouse.release()
            try await self.finishStripProof(t, ctx: ctx)
            ctx.expect(source.parent == nil && source.folderID == nil && source.pinned && t.workspace.section(of: source) == .main,
                       "the first-hit drop pins the source as a Main root")
            let expected = [pin.id, source.id] + before.main.filter { $0 != pin.id && $0 != source.id }
            ctx.expectEqual(t.workspace.primaryTabs.map(\.id), expected, "the source joins the end of Pinned and loose Main keeps its order")
            ctx.expectEqual(t.workspace.allSideTabs.map(\.id), before.side, "Side keeps its order")
            before.undo(in: t, ctx: ctx)
          }
        }
      }
    }
  }

  @MainActor
  private func stripListPress(_ page: BrowserTab, fromDrawer: Bool, review r: StripMouseReview) async throws -> NSPoint {
    let (t, ctx) = (r.t, r.ctx)
    t.app.sidebar.stripDropDown = fromDrawer ? t.folder.id : SidebarUIState.stripAllPagesID
    let id = fromDrawer ? "strip.pill.\(page.id)" : "strip.allPages.row.\(page.id)"
    try await ctx.waitUntil("the source row is on screen", timeout: 3) { E2EViewFrames.visibleFrame(id, in: t.w) != nil }
    await ctx.sleep(0.35)
    return r.at(try ctx.unwrap(E2EViewFrames.visibleFrame(id, in: t.w), "the source row"), 0.35)
  }

  /// With two pages shown a title takes its card first (`PageSlide`): on to the strip, where the page is the strip's to drag.
  @MainActor
  private func carryTitleToStrip(from start: CGPoint, mouse: StripProofMouse, review r: StripMouseReview) async throws {
    let root = try r.ctx.unwrap(r.t.w.contentView.flatMap { Self.rootView(in: $0) }, "the root view")
    try await r.ctx.waitUntil("the title takes its card", timeout: 3) { root.pageSlide.active }
    let strip = try r.ctx.unwrap(E2EViewFrames.frame("sidebar", in: r.t.w, pastLeftEdge: true), "the strip")
    mouse.move(to: CGPoint(x: start.x, y: strip.midY))
  }

  @MainActor
  private func addStripOwnerChoiceTests(_ s: E2ESuite, requires: Set<E2ERequirement>) {
    for placement in [SidebarPlacement.top, .bottom] {
      let holds = [("pill", "left quarter"), ("title", "title"), ("drawer", "favicon"), ("drawer", "center"), ("All Pages", "right end")]
      for (origin, hold) in holds {
        let checksPlate = placement == .top && hold == "center"
        for dark in [false, true] where !dark || (PixelScreen.wantsTwoX && (checksPlate || hold == "left quarter")) {
          let theme = dark ? "dark" : "light"
          s.test("sidebar at the top and bottom, copy 24 chooser from \(origin) at \(hold) at \(placement) (\(theme))",
                 timeout: 60, requires: requires) { ctx in
            let fromDrawer = origin == "drawer"
            let names = ["source", "first", "target", "last", "stay"]
            let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: fromDrawer ? ["source", "stay"] : [])
            let r = StripMouseReview(t: t, ctx: ctx)
            let (app, w) = (t.app, t.w)
            let (source, target) = (try t.page("source"), try t.page("target"))
            if !fromDrawer { app.actions.removeFolder(t.folder) }
            try await self.prepareStripProof(t, placement: placement, dark: dark, ctx: ctx)
            let drag = try ctx.unwrap(app.dragController.strip?.row.drag, "strip drag")
            let space = try ctx.unwrap(drag.space, "strip space")
            let before = StripProofState(t)
            let start: CGPoint
            switch origin {
            case "pill": start = r.at(try r.pill(source.id))
            case "title": start = r.at(try r.frame("topbar.titleWords.\(source.id)"))
            default: start = try await self.stripListPress(source, fromDrawer: fromDrawer, review: r)
            }
            let mouse = await StripProofMouse.press(at: start, in: w)
            defer { mouse.release() }
            mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
            try await ctx.waitUntil("the \(origin) lifts the source", timeout: 3) { drag.liftedPage === source }
            await ctx.sleep(0.35)
            let pillID = "strip.pill.\(target.id)"
            let frame = try ctx.unwrap(drag.stripFrames[target.id], "the target pill in the carried layout")
            let point: CGPoint
            switch hold {
            case "title":
              let pill = try ctx.unwrap(E2EViewFrames.taggedView(pillID, in: w)?.superview, "the target pill view")
              let label = try ctx.unwrap(pill.subviews.compactMap { $0 as? NSTextField }.first {
                !$0.isHidden && $0.stringValue == target.titleForTabRow
              }, "the target title label")
              let text = min(label.bounds.width, label.fittingSize.width)
              point = space.convert(CGPoint(x: label.bounds.minX + text / 2, y: label.bounds.midY), from: label)
            case "favicon":
              let pill = try ctx.unwrap(E2EViewFrames.taggedView(pillID, in: w)?.superview, "the target pill view")
              let favicon = try ctx.unwrap(pill.subviews.compactMap { $0 as? Favicon }.first { !$0.isHidden }, "the target favicon")
              point = space.convert(r.at(favicon.bounds), from: favicon)
            case "left quarter": point = r.at(frame, 0.25)
            case "right end": point = r.at(frame, 0.94)
            default: point = r.at(frame)
            }
            try ctx.require(frame.contains(point), "the pointer is over the target's \(hold)")
            mouse.move(to: space.convert(point, to: nil))
            let offered = await ctx.poll(timeout: 0.65) {
              drag.pageDropOffer?.pageID == target.id && E2EViewFrames.visibleFrame("strip.dropChoice.subpage", in: w) != nil
            }
            if PixelScreen.wantsTwoX, hold == "left quarter" { ctx.capture(w, "a15-chooser-quarter-\(placement)-\(theme)") }
            try ctx.require(offered, "one stationary hold at the \(hold) opens the chooser on the same pill",
                            "pointer \(point), pill \(frame), aimed \(StripPillDragProbe.trace.suffix(4))")
            let button = try r.frame("strip.dropChoice.subpage")
            mouse.move(to: r.at(button))
            try await ctx.waitUntil("Subpage lights under the pointer", timeout: 2) { drag.chosenSubpageParent === target }
            if checksPlate {
              let choice = E2EViewFrames.taggedView("strip.dropChoice.subpage", in: w)
              let chooser = try ctx.unwrap(choice?.superview?.superview as? StripPillDropChoices, "the two buttons' common view")
              if PixelScreen.wantsTwoX { ctx.capture(w, "a15-chooser-plate-\(theme)") }
              ctx.expect((chooser.layer?.backgroundColor?.alpha ?? 0) == 0, "the buttons have no common plate behind them")
            }
            mouse.release()
            try await self.finishStripProof(t, ctx: ctx)
            self.expectStripChoice(.subpage, source: source, target: target, before: before, in: t, ctx: ctx)
          }
        }
      }

      s.test("sidebar at the top and bottom, copy 24 fast pass keeps reordering at \(placement)",
             timeout: 60, requires: requires) { ctx in
        let names = ["source", "a", "b", "c", "keep"]
        let t = try await self.topStrip(ctx, tree: names.map { ($0, []) }, folder: [])
        let r = StripMouseReview(t: t, ctx: ctx)
        t.app.actions.removeFolder(t.folder)
        try await self.prepareStripProof(t, placement: placement, dark: false, ctx: ctx)
        let pages = try names.map { try t.page($0) }
        let drag = try ctx.unwrap(t.app.dragController.strip?.row.drag, "strip drag")
        let space = try ctx.unwrap(drag.space, "strip space")
        let before = StripProofState(t)
        let start = r.at(try r.pill(pages[0].id))
        let mouse = await StripProofMouse.press(at: start, in: t.w)
        defer { mouse.release() }
        mouse.move(to: CGPoint(x: start.x + 12, y: start.y))
        try await ctx.waitUntil("the source pill lifts", timeout: 3) { drag.liftedPage === pages[0] }
        await ctx.sleep(0.3)
        for page in pages[1...3] {
          let frame = try ctx.unwrap(drag.stripFrames[page.id], "the next pill in the drag's layout")
          mouse.move(to: space.convert(r.at(frame, 0.75), to: nil))
          await ctx.sleep(0.035)
          ctx.expect(drag.pageDropOffer == nil, "passing across the pill shows no chooser")
        }
        let last = try ctx.unwrap(drag.stripFrames[pages[3].id], "the third passed pill")
        let end = CGPoint(x: last.maxX + 1, y: last.midY)
        mouse.move(to: space.convert(end, to: nil))
        try await ctx.waitUntil("the moving slot follows the pointer past the third pill", timeout: 2) {
          drag.slotBefore == pages[4].id && drag.pageDropOffer == nil
        }
        mouse.release()
        try await self.finishStripProof(t, ctx: ctx)
        ctx.expectEqual(t.workspace.primaryTabs.map(\.id), [pages[1], pages[2], pages[3], pages[0], pages[4]].map(\.id),
                        "release in the gap puts the source after the three pills")
        before.undo(in: t, ctx: ctx)
      }
    }
  }

  @MainActor
  private func prepareStripProof(_ t: TopStripSetup, placement: SidebarPlacement, dark: Bool, ctx: E2EContext) async throws {
    let (app, w) = (t.app, t.w)
    let scheme = app.colorScheme, frame = w.frame
    ctx.onCleanup {
      app.colorScheme = scheme
      if PixelScreen.wantsTwoX { w.setFrame(frame, display: true) }
    }
    app.sidebarPlacement = placement
    app.colorScheme = dark ? .dark : .light
    try await PixelScreen.moveToTwoX(w, ctx)
    try await ctx.env.ensureForeground(w)
    await ctx.sleep(0.45)
  }

  @MainActor
  private func holdStripChoice(_ choice: String, over page: BrowserTab, mouse: StripProofMouse,
                               review r: StripMouseReview) async throws -> CGRect {
    let drag = try r.ctx.unwrap(r.t.app.dragController.strip?.row.drag, "strip drag")
    let space = try r.ctx.unwrap(drag.space, "strip space")
    let button = "strip.dropChoice.\(choice)"
    for _ in 0..<3 {
      let frame = try r.ctx.unwrap(drag.stripFrames[page.id], "the eligible pill in the drag's layout")
      mouse.move(to: space.convert(r.at(frame, 0.42), to: nil))
      if await r.ctx.poll(timeout: 0.42, { drag.pageDropOffer?.pageID == page.id
        && E2EViewFrames.visibleFrame(button, in: r.t.w) != nil }) { return try r.frame(button) }
    }
    r.ctx.log("offer attempt: active \(drag.isDragging), viewport \(drag.pillsRect), pointer \(drag.pointer), pill \(String(describing: drag.stripFrames[page.id])), trace \(StripPillDragProbe.trace.suffix(5))")
    try r.ctx.require(drag.pageDropOffer?.pageID == page.id, "the chooser belongs to the held pill")
    return try r.frame(button)
  }

  @MainActor
  private func finishStripProof(_ t: TopStripSetup, ctx: E2EContext) async throws {
    try await ctx.waitUntil("the mouse-up finishes the drag", timeout: 3) {
      t.app.dragController.strip?.row.drag.lifted == nil && !t.app.sidebar.isDragging
    }
  }

  @MainActor
  private func expectStripChoice(_ choice: StripPageDropChoice, source: BrowserTab, target: BrowserTab,
                                 before: StripProofState, in t: TopStripSetup, ctx: E2EContext) {
    let madeFolder = choice == .folder ? FolderLayout.folder(of: target) : nil
    if choice == .folder {
      ctx.expect(madeFolder != nil && source.folderID == madeFolder?.id && source.parent == nil,
                 "Folder puts both pages in the new folder as roots")
      ctx.expectEqual(madeFolder.map { FolderLayout.pages(in: $0).map(\.id) }, [target.id, source.id], "the folder keeps the target first")
    } else {
      ctx.expect(source.parent === target && source.folderID == nil, "Subpage puts the source under the chosen loose target")
    }
    ctx.expect(t.workspace.section(of: source) == .main && !source.pinned, "the source lands in loose Main")
    let expected = before.main.filter { $0 != source.id }.flatMap { $0 == target.id ? [$0, source.id] : [$0] }
    ctx.expectEqual(t.workspace.primaryTabs.map(\.id), expected, "the source follows the target in Main")
    ctx.expectEqual(t.workspace.allSideTabs.map(\.id), before.side, "Side's pages and order stay the same")
    t.app.sidebar.renamingFolderItemID = nil
    before.undo(in: t, ctx: ctx)
  }
}

@MainActor
private final class StripProofMouse {
  private let window: NSWindow
  private var position: CGPoint
  private var down = true

  private init(at point: CGPoint, in window: NSWindow) {
    self.window = window
    position = RealMouse.screen(point, in: window)
  }

  static func press(at point: CGPoint, in window: NSWindow) async -> StripProofMouse {
    let mouse = StripProofMouse(at: point, in: window)
    await RealMouse.move(to: mouse.position)
    RealMouse.press(.leftMouseDown, mouse.position)
    try? await Task.sleep(for: .milliseconds(80))
    return mouse
  }

  func move(to point: CGPoint) {
    position = RealMouse.screen(point, in: window)
    RealMouse.post(.leftMouseDragged, position)
  }

  func release(at point: CGPoint? = nil) {
    guard down else { return }
    down = false
    RealMouse.post(.leftMouseUp, point.map { RealMouse.screen($0, in: window) } ?? position)
  }
}

@MainActor
struct StripProofState {
  let main: [UUID]
  let side: [UUID]
  let undoCount: Int
  private let placement: [UUID: PagePlacement]
  private let folders: [UUID]

  private struct PagePlacement: Equatable {
    let parent: UUID?
    let folder: UUID?
    let pinned: Bool

    @MainActor init(_ tab: BrowserTab) {
      parent = tab.parent?.id
      folder = tab.folderID
      pinned = tab.pinned
    }
  }

  init(_ t: TopStripSetup) {
    main = t.workspace.primaryTabs.map(\.id)
    side = t.workspace.allSideTabs.map(\.id)
    undoCount = t.app.undoChangeCount
    placement = Dictionary(uniqueKeysWithValues: t.workspace.tabs.map { ($0.id, PagePlacement($0)) })
    folders = t.workspace.folders.map(\.id)
  }

  func expectRestored(in t: TopStripSetup, ctx: E2EContext) {
    let current = StripProofState(t)
    ctx.expectEqual(current.main, main, "Main order is restored")
    ctx.expectEqual(current.side, side, "Side order is restored")
    ctx.expect(current.placement == placement && current.folders == folders, "parents, folders and pins are restored")
  }

  func undo(in t: TopStripSetup, ctx: E2EContext) {
    ctx.expectEqual(t.app.undoChangeCount, undoCount + 1, "the drop adds exactly one Undo")
    if t.app.undoChangeCount == undoCount + 1 {
      t.app.undo()
      expectRestored(in: t, ctx: ctx)
    }
  }
}
