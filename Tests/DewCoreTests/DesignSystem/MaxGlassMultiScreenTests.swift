#if DEW_MAX_GLASS
import AppKit
import Metal
import QuartzCore
import SwiftUI
import XCTest
@testable import DewCore

/// The wallpaper glass with more than one display, on fixture screens (the test Macs have one display: these paths are
/// proven here only): each other display's showing desktop is glazed ahead, and a window lying across two
/// displays with "Displays have separate Spaces" off lays each display's own picture under its part. Also the
/// glass views' free-path cut, drawn. Runs with `make test GLASS=max`.
final class MaxGlassMultiScreenTests: XCTestCase {
  // MARK: Other displays glazed ahead

  func testEachScreensShowingDesktopIsGlazedAheadOnlyWithTwoOrMore() {
    let one = MaxGlassWallpaper.screenPlan(attached: [1], looks: [false], held: [])
    XCTAssertTrue(one.want.isEmpty, "one display: nothing to glaze ahead (no read, no cost)")
    XCTAssertTrue(one.release.isEmpty)

    let two = MaxGlassWallpaper.screenPlan(attached: [1, 2], looks: [false], held: [])
    XCTAssertEqual(two.want.map { $0.screen }, [1, 2], "one viewer per display")
    XCTAssertEqual(two.want.map { $0.viewer },
                   [MaxGlassWallpaper.screenViewer(1, dark: false), MaxGlassWallpaper.screenViewer(2, dark: false)])
    XCTAssertNotEqual(MaxGlassWallpaper.screenViewer(1, dark: false), MaxGlassWallpaper.screenViewer(2, dark: false))
    XCTAssertTrue(two.release.isEmpty)
  }

  func testAScreenThatGoesLetsItsViewerGo() {
    let held: Set<AnyHashable> = [MaxGlassWallpaper.screenViewer(1, dark: false), MaxGlassWallpaper.screenViewer(2, dark: false),
                                  MaxGlassWallpaper.screenViewer(3, dark: false)]
    let swapped = MaxGlassWallpaper.screenPlan(attached: [1, 3, 4], looks: [false], held: held)
    XCTAssertEqual(swapped.want.map { $0.screen }, [1, 3, 4])
    XCTAssertEqual(swapped.release, [MaxGlassWallpaper.screenViewer(2, dark: false)],
                   "display 2 unplugged: its picture's viewer goes")

    let down = MaxGlassWallpaper.screenPlan(attached: [1], looks: [false], held: held)
    XCTAssertTrue(down.want.isEmpty)
    XCTAssertEqual(Set(down.release), held, "down to one display: every one goes")
  }

  /// Windows in two looks (a Light and a Dark one, or an incognito window) each have their own viewer per
  /// display, so neither moves the other's want; a look no window has any more lets its viewers go.
  func testEachLookInUseHasItsOwnViewerPerDisplay() {
    let both = MaxGlassWallpaper.screenPlan(attached: [1, 2], looks: [true, false], held: [])
    XCTAssertEqual(both.want.map { "\($0.screen) \($0.dark)" }, ["1 false", "2 false", "1 true", "2 true"])
    XCTAssertEqual(Set(both.want.map { $0.viewer }).count, 4, "one viewer per display and look")
    XCTAssertNotEqual(MaxGlassWallpaper.screenViewer(1, dark: false), MaxGlassWallpaper.screenViewer(1, dark: true))

    let darkGone = MaxGlassWallpaper.screenPlan(attached: [1, 2], looks: [false], held: Set(both.want.map { $0.viewer }))
    XCTAssertEqual(darkGone.want.map { $0.viewer },
                   [MaxGlassWallpaper.screenViewer(1, dark: false), MaxGlassWallpaper.screenViewer(2, dark: false)])
    XCTAssertEqual(Set(darkGone.release),
                   [MaxGlassWallpaper.screenViewer(1, dark: true), MaxGlassWallpaper.screenViewer(2, dark: true)],
                   "the dark window left: the dark pictures glazed ahead go, the light ones stay")
  }

  /// A picture glazed ahead in one look wakes only the windows of that look on that desktop (either key look),
  /// so two windows in different looks don't wake each other in turn.
  func testAGlazeWakesOnlyWindowsOfItsLook() {
    let base = MaxGlassWallpaper.Base(screen: 1, source: "file /a.heic fill", file: nil, size: CGSize(width: 1512, height: 982),
                                      scale: 2, space: "sRGB")
    let other = MaxGlassWallpaper.Base(screen: 2, source: "file /a.heic fill", file: nil, size: CGSize(width: 1512, height: 982),
                                       scale: 2, space: "sRGB")
    XCTAssertTrue(MaxGlassWallpaper.concerns(landed: base, landedDark: true, wanted: base, wantedDark: true))
    XCTAssertFalse(MaxGlassWallpaper.concerns(landed: base, landedDark: true, wanted: base, wantedDark: false),
                   "the dark pair glazed ahead for a dark window wakes no light window on that desktop")
    XCTAssertFalse(MaxGlassWallpaper.concerns(landed: other, landedDark: true, wanted: base, wantedDark: true))
    XCTAssertTrue(MaxGlassWallpaper.concerns(landed: nil, landedDark: nil, wanted: base, wantedDark: false), "no base: every window")
    XCTAssertTrue(MaxGlassWallpaper.concerns(landed: base, wanted: base), "no look named: any look, as before")
  }

  /// A window whose own desktop falls back to live glass (a shuffle or sun-following desktop) still has the other
  /// displays' pictures glazed ahead once it's on screen; only its first show and the measurement switch hold it.
  func testOtherDisplaysAreGlazedAheadEvenWhenItsOwnDesktopFallsBack() {
    XCTAssertTrue(MaxGlassWallpaper.glazesScreensAhead(firstShow: false, ownDrawable: false, noPrewarm: false),
                  "its own display unreadable, the display it may be dragged to readable: glazed ahead")
    XCTAssertTrue(MaxGlassWallpaper.glazesScreensAhead(firstShow: false, ownDrawable: true, noPrewarm: false))
    XCTAssertFalse(MaxGlassWallpaper.glazesScreensAhead(firstShow: true, ownDrawable: false, noPrewarm: false),
                   "not queued ahead of its own first picture")
    XCTAssertFalse(MaxGlassWallpaper.glazesScreensAhead(firstShow: false, ownDrawable: true, noPrewarm: true))
  }

  /// Display A shows a static picture, B a time-of-day one: B's next image is when the screens are read again
  /// (the glaze-ahead timer) and when a window lying across both draws again (its own timer, with its spans' desktops).
  func testATimeOfDayDesktopOnAnotherDisplayDecidesWhenToReadAgain() {
    let picture = URL(fileURLWithPath: "/Users/me/Pictures/static.jpg")
    let timed = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Sonoma.heic")
    let info = MaxGlassDesktop.Dynamic(times: [0.25, 0.75], timeImages: [2, 7])
    let dynamic: (URL) -> MaxGlassDesktop.Dynamic? = { $0 == timed ? info : nil }
    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_794_800_000))!
    let a = MaxGlassDesktop.Source.file(picture)
    let b = MaxGlassDesktop.Source.image(timed, index: 2, look: "from 06:00")
    XCTAssertNil(MaxGlassWallpaper.earliestChange([a], after: noon, dynamic: dynamic), "A alone never changes by itself")
    let due = MaxGlassWallpaper.earliestChange([a, b], after: noon, dynamic: dynamic)
    XCTAssertEqual(due, MaxGlassDesktop.nextChange(b, after: noon, dynamic: dynamic), "B's next image, though A is the window's own")
    XCTAssertEqual(due.map { Calendar.current.component(.hour, from: $0) }, 18)
    XCTAssertNil(MaxGlassWallpaper.earliestChange([], after: noon, dynamic: dynamic))
  }

  /// A span's picture of the same desktop stays up while another look is made (an appearance change not cached
  /// yet), as the window's own layer keeps it; a changed desktop shows the stand-in instead.
  @MainActor func testASpanKeepsItsPictureWhileAnotherLookOfTheSameDesktopIsMade() {
    let same = MaxGlassWallpaper.DesktopChange(inLayer: "file /b.heic fill", wanted: "file /b.heic fill", sameScreen: true,
                                               firstShow: false, visible: true)
    XCTAssertEqual(same.meanwhile, .old, "Light to Dark on a straddled display: the old picture until the new one lands")
    let changed = MaxGlassWallpaper.DesktopChange(inLayer: "file /b.heic fill", wanted: "file /c.heic fill", sameScreen: true,
                                                  firstShow: false, visible: true)
    XCTAssertEqual(changed.meanwhile, .standIn, "another desktop: never the old picture")
    let none = MaxGlassWallpaper.DesktopChange(inLayer: nil, wanted: "file /b.heic fill", sameScreen: true, firstShow: false,
                                               visible: true)
    XCTAssertEqual(none.meanwhile, .standIn, "a span that showed a fill: the stand-in")
  }

  // MARK: Span pictures' lifetime

  /// The view and its `deinit` name a span's viewer the same way: one per window and display.
  func testASpanViewerIsOnePerWindowAndDisplay() {
    let one = NSObject(), two = NSObject()
    XCTAssertEqual(MaxGlassWallpaper.spanViewer(ObjectIdentifier(one), 2), MaxGlassWallpaper.spanViewer(ObjectIdentifier(one), 2))
    XCTAssertNotEqual(MaxGlassWallpaper.spanViewer(ObjectIdentifier(one), 2), MaxGlassWallpaper.spanViewer(ObjectIdentifier(one), 3))
    XCTAssertNotEqual(MaxGlassWallpaper.spanViewer(ObjectIdentifier(one), 2), MaxGlassWallpaper.spanViewer(ObjectIdentifier(two), 2))
  }

  /// A window that leaves a display (or its window, or the desktop-picture backdrop) takes that display's layer off and
  /// lets its picture go: no longer pinned in the book, so it can be evicted.
  @MainActor func testDroppedSpansLeaveTheViewAndReleaseTheirPictures() {
    struct Span { let id: UInt32; let layer: CALayer }
    let owner = NSObject(), id = ObjectIdentifier(owner)
    let host = CALayer()
    let spans = [Span(id: 2, layer: CALayer()), Span(id: 3, layer: CALayer())]
    for span in spans { host.addSublayer(span.layer) }
    var b = MaxGlassPictureBook<String, Int>(cap: 16, sibling: { $0.hasSuffix("'") ? String($0.dropLast()) : $0 + "'" },
                                             family: { AnyHashable($0.replacingOccurrences(of: "'", with: "")) })
    for span in spans {
      let key = "screen \(span.id) showing"
      b.want(key, by: MaxGlassWallpaper.spanViewer(id, span.id))
      for look in [key, key + "'"] where b.begin(look) { XCTAssertTrue(b.land(look, 0)) }
    }
    XCTAssertTrue(b.kept.isSuperset(of: ["screen 2 showing", "screen 3 showing"]), "spans' pictures are on screen: pinned")

    var released: [AnyHashable] = []
    let left = MaxGlassWallpaper.dropSpans(spans, keeping: [3], owner: id, id: { $0.id }, layer: { $0.layer }) {
      released.append($0); b.unwant($0)
    }
    XCTAssertEqual(left.map { $0.id }, [3], "moved off display 2")
    XCTAssertNil(spans[0].layer.superlayer, "display 2's layer is taken off")
    XCTAssertTrue(spans[1].layer.superlayer === host)
    XCTAssertEqual(released, [MaxGlassWallpaper.spanViewer(id, 2)])
    XCTAssertFalse(b.kept.contains("screen 2 showing"), "display 2's picture isn't pinned any more")
    XCTAssertTrue(b.kept.contains("screen 3 showing"))

    let gone = MaxGlassWallpaper.dropSpans(left, keeping: [], owner: id, id: { $0.id }, layer: { $0.layer }) {
      released.append($0); b.unwant($0)
    }
    XCTAssertTrue(gone.isEmpty, "out of its window: every span goes")
    XCTAssertNil(spans[1].layer.superlayer)
    XCTAssertEqual(released.last, MaxGlassWallpaper.spanViewer(id, 3))
    XCTAssertTrue(b.kept.isEmpty, "nothing pinned for the window's spans")
  }

  /// Two displays at the cap (`cap(screens: 2)`, 12 a display), windows in one look: a window on each glazes its 12, and each display's
  /// showing desktop glazed ahead is the desktop its window already shows (no new picture). With a window on one display
  /// only, the other's pair fits that display's unused room. Nothing a window shows or glazed ahead is evicted.
  func testGlazingOtherScreensAheadFitsTheCap() {
    let cap = MaxGlassWallpaper.cap(screens: 2)
    XCTAssertEqual(cap, 24)
    var b = MaxGlassPictureBook<String, Int>(cap: cap, sibling: { $0.hasSuffix("'") ? String($0.dropLast()) : $0 + "'" },
                                             family: { AnyHashable($0.replacingOccurrences(of: "'", with: "")) })
    func glaze(_ key: String, by viewer: String, ahead: Bool) {
      b.want(key, by: AnyHashable(viewer), ahead: ahead)
      for look in [key, key + "'"] where b.begin(look) { XCTAssertTrue(b.land(look, 0), look) }
    }
    /// A window's 12 (`prewarmSpaces`): its own pair, 3 other Spaces, its desktop's other look and next image, ×2.
    func window(on screen: String) {
      glaze("\(screen) showing", by: "window \(screen)", ahead: false)
      for other in ["space 1", "space 2", "space 3", "look", "next"] {
        glaze("\(screen) \(other)", by: "window \(screen) \(other)", ahead: true)
      }
    }
    window(on: "A")
    glaze("A showing", by: "screen ahead A", ahead: true)
    glaze("B showing", by: "screen ahead B", ahead: true)
    XCTAssertEqual(b.count, 14, "a window on A (12) and B's showing desktop glazed ahead (2)")
    window(on: "B")
    XCTAssertEqual(b.count, cap, "a window on each display: 12 each, B's glazed-ahead pair is its window's own")
    for screen in ["A", "B"] {
      for picture in ["showing", "space 1", "space 2", "space 3", "look", "next"] {
        XCTAssertTrue(b.contains("\(screen) \(picture)") && b.contains("\(screen) \(picture)'"), "\(screen) \(picture) kept")
      }
    }
  }

  /// Windows in two looks, with each display's showing desktop glazed ahead in both looks, modelled with
  /// the real keys (desktop image and glass look; ' is the other key look). A window's "look" picture
  /// (`prewarmSpaces`) is its desktop's Mac-flipped image in the look it will have then: with a one-image desktop and a
  /// window that follows the Mac, that is its display's showing desktop in the other look, the same pair glazed ahead
  /// there; with a fixed theme it is its own showing pair. Those fit the one-look cap (24). A light/dark desktop's
  /// flipped image is another picture, so two fixed-theme windows in different looks need all 28 of
  /// `cap(screens: 2, looks: 2)`, sharing a display or one each; the one-look cap would evict 4 and glaze them again.
  func testGlazingOtherScreensAheadInTwoLooksFitsTheCap() {
    XCTAssertEqual(MaxGlassWallpaper.cap(screens: 2, looks: 2), 28)
    XCTAssertEqual(MaxGlassWallpaper.cap(screens: 2, looks: 1), 24)
    XCTAssertEqual(MaxGlassWallpaper.cap(screens: 1, looks: 2), 16, "one display: nothing glazed ahead, the floor")
    struct Window { let screen: String; let dark: Bool; let followsMac: Bool }
    /// Every key the windows and the screens glazed ahead want, in a book of `cap`. `lightDark`: each display's desktop
    /// is a light/dark picture (the Mac is light: "showing" is the light image, "other" the dark one).
    func glazeAll(_ windows: [Window], lightDark: Bool, cap: Int) -> (book: MaxGlassPictureBook<String, Int>, keys: Set<String>) {
      var b = MaxGlassPictureBook<String, Int>(cap: cap, sibling: { $0.hasSuffix("'") ? String($0.dropLast()) : $0 + "'" },
                                               family: { AnyHashable($0.replacingOccurrences(of: "'", with: "")) })
      var keys: Set<String> = []
      func glaze(_ key: String, by viewer: AnyHashable, ahead: Bool) {
        keys.formUnion([key, key + "'"])
        b.want(key, by: viewer, ahead: ahead)
        for look in [key, key + "'"] where b.begin(look) { XCTAssertTrue(b.land(look, 0), look) }
      }
      func name(_ dark: Bool) -> String { dark ? "dark" : "light" }
      for (n, w) in windows.enumerated() {
        glaze("\(w.screen) showing \(name(w.dark))", by: "window \(n)", ahead: false)
        for space in ["space 1", "space 2", "space 3"] {
          glaze("\(w.screen) \(space) \(name(w.dark))", by: "window \(n) \(space)", ahead: true)
        }
        let after = MaxGlassWallpaper.lookAfterFlip(dark: w.dark, macDark: false, followsMac: w.followsMac)
        glaze("\(w.screen) \(lightDark ? "other" : "showing") \(name(after))", by: "window \(n) look", ahead: true)
        glaze("\(w.screen) next \(name(w.dark))", by: "window \(n) next", ahead: true)
      }
      let plan = MaxGlassWallpaper.screenPlan(attached: [1, 2], looks: Set(windows.map(\.dark)), held: [])
      for want in plan.want {
        glaze("\(want.screen == 1 ? "A" : "B") showing \(name(want.dark))", by: want.viewer, ahead: true)
      }
      return (b, keys)
    }
    let followsLight = Window(screen: "A", dark: false, followsMac: true)
    for (windows, what) in [([followsLight, Window(screen: "B", dark: true, followsMac: false)], "one each"),
                            ([followsLight, Window(screen: "A", dark: true, followsMac: false)], "both on A"),
                            ([Window(screen: "A", dark: false, followsMac: false), Window(screen: "B", dark: true, followsMac: false)],
                             "fixed themes, one each")] {
      let (b, keys) = glazeAll(windows, lightDark: false, cap: 24)
      XCTAssertEqual(keys.count, 24, "\(what), one-image desktops: the other-look pairs are ones a window holds")
      XCTAssertTrue(keys.allSatisfy { b.contains($0) }, "\(what): all fit the one-look cap")
    }
    for windows in [[Window(screen: "A", dark: false, followsMac: false), Window(screen: "A", dark: true, followsMac: false)],
                    [Window(screen: "A", dark: false, followsMac: false), Window(screen: "B", dark: true, followsMac: false)]] {
      let (b, keys) = glazeAll(windows, lightDark: true, cap: 28)
      XCTAssertEqual(keys.count, 28, "light/dark desktops: each window's flipped image and the other-look screens are new")
      XCTAssertTrue(keys.allSatisfy { b.contains($0) }, "all 28 kept at cap(screens: 2, looks: 2)")
      let (small, _) = glazeAll(windows, lightDark: true, cap: 24)
      XCTAssertEqual(keys.filter { !small.contains($0) }.count, 4, "the one-look cap evicts 4 of them")
    }
  }

  /// One window on display A of two goes Light → Dark → Light (Dew's theme, a Magic page colour, the
  /// Mac's look), nothing else changing. Dark lets the light viewers go and drops the light signature with them, so back
  /// in Light every display, B too, is glazed again in Light (a kept signature would match, and nothing would be).
  /// Drives `prewarmScreens`' steps (`screenPlan`, `signatures(_:keeping:)`, `staleLooks`) on fixture displays.
  func testALookUsedAgainGlazesTheOtherDisplaysAgain() {
    var held: Set<AnyHashable> = []
    var signatures: [Bool: String] = [:]
    let common = "the same screens and desktops"
    /// One pass with the window's look: the viewers glazed.
    func pass(dark: Bool) -> [AnyHashable] {
      let looks: Set<Bool> = [dark]
      let plan = MaxGlassWallpaper.screenPlan(attached: [1, 2], looks: looks, held: held)
      for viewer in plan.release { held.remove(viewer) }
      signatures = MaxGlassWallpaper.signatures(signatures, keeping: looks)
      let stale = MaxGlassWallpaper.staleLooks(plan.want.map(\.dark), signatures: signatures, common: common)
      for look in stale { signatures[look] = MaxGlassWallpaper.screenSignature(look, common: common) }
      let glazed = plan.want.filter { stale.contains($0.dark) }.map(\.viewer)
      held.formUnion(glazed)
      return glazed
    }
    let light = [MaxGlassWallpaper.screenViewer(1, dark: false), MaxGlassWallpaper.screenViewer(2, dark: false)]
    let dark = [MaxGlassWallpaper.screenViewer(1, dark: true), MaxGlassWallpaper.screenViewer(2, dark: true)]
    XCTAssertEqual(pass(dark: false), light)
    XCTAssertEqual(pass(dark: false), [], "nothing changed: nothing read or glazed")
    XCTAssertEqual(pass(dark: true), dark)
    XCTAssertEqual(held, Set(dark), "the light viewers went")
    XCTAssertEqual(Array(signatures.keys), [true], "and the light signature with them")
    XCTAssertEqual(pass(dark: false), light, "back in Light: display B is glazed again in Light")
    XCTAssertTrue(held.contains(MaxGlassWallpaper.screenViewer(2, dark: false)))

    let both = [false: "a", true: "b"]
    XCTAssertEqual(MaxGlassWallpaper.signatures(both, keeping: [false, true]), both, "a look still in use keeps its own")
    XCTAssertEqual(MaxGlassWallpaper.signatures(both, keeping: []), [:], "the last window left")
  }

  // MARK: A window across two displays

  /// A MacBook (1512×982) with a 2560×1440 display to its right, its bottom 200 pt lower.
  private let laptop = (id: UInt32(1), frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
  private let display = (id: UInt32(2), frame: CGRect(x: 1512, y: -200, width: 2560, height: 1440))

  func testAWindowAcrossTwoDisplaysLaysTheOthersPictureOnlyWithSeparateSpacesOff() {
    let across = CGRect(x: 1000, y: 100, width: 1200, height: 700)
    let off = MaxGlassWallpaper.spanned(window: across, own: laptop.id, screens: [laptop, display], separateSpaces: false)
    XCTAssertEqual(off.map { $0.id }, [display.id], "separate Spaces off: the part on the display gets that display's picture")
    XCTAssertEqual(off.first?.frame, display.frame)
    XCTAssertTrue(MaxGlassWallpaper.spanned(window: across, own: laptop.id, screens: [laptop, display], separateSpaces: true)
      .isEmpty, "separate Spaces on (macOS's default): a window shows on one display only")
    // Its own screen the display (most of it there): the laptop's picture for the rest.
    XCTAssertEqual(MaxGlassWallpaper.spanned(window: across, own: display.id, screens: [laptop, display],
                                             separateSpaces: false).map { $0.id }, [laptop.id])
  }

  func testAWindowOnOneDisplayOrTouchingAnEdgeSpansNothing() {
    let inside = CGRect(x: 100, y: 100, width: 800, height: 600)
    XCTAssertTrue(MaxGlassWallpaper.spanned(window: inside, own: laptop.id, screens: [laptop, display], separateSpaces: false)
      .isEmpty)
    let edge = CGRect(x: 712, y: 100, width: 800, height: 600)   // its right edge on the display's left edge
    XCTAssertTrue(MaxGlassWallpaper.spanned(window: edge, own: laptop.id, screens: [laptop, display], separateSpaces: false)
      .isEmpty, "touching an edge only: no picture")
  }

  func testAWindowAcrossThreeDisplaysGetsBothOthers() {
    let above = (id: UInt32(3), frame: CGRect(x: 0, y: 982, width: 1920, height: 1080))
    let corner = CGRect(x: 1300, y: 800, width: 600, height: 400)   // the laptop's top right, the display, the one above
    XCTAssertEqual(MaxGlassWallpaper.spanned(window: corner, own: laptop.id, screens: [laptop, display, above],
                                             separateSpaces: false).map { $0.id }, [display.id, above.id])
  }

  /// Each display's picture lies where that display is, relative to the view (screen coordinates in, view out): the
  /// own screen's as before, the other's beside it.
  func testEachDisplaysPictureLiesWhereThatDisplayIs() {
    let view = CGRect(x: 1000, y: 100, width: 1200, height: 700)
    XCTAssertEqual(MaxGlassWallpaper.layerFrame(screen: laptop.frame, viewOnScreen: view),
                   CGRect(x: -1000, y: -100, width: 1512, height: 982))
    XCTAssertEqual(MaxGlassWallpaper.layerFrame(screen: display.frame, viewOnScreen: view),
                   CGRect(x: 512, y: -300, width: 2560, height: 1440))
    // The two meet at the display's left edge, 512 pt into the view: no seam, no overlap.
    XCTAssertEqual(MaxGlassWallpaper.layerFrame(screen: laptop.frame, viewOnScreen: view).maxX,
                   MaxGlassWallpaper.layerFrame(screen: display.frame, viewOnScreen: view).minX)
  }

  // MARK: The glass views' free-path cut

  /// A flipped or plain layer-backed AppKit view, as the glass's superview (SwiftUI's hosts are flipped).
  private final class Container: NSView {
    let flips: Bool
    init(frame: NSRect, flips: Bool) { self.flips = flips; super.init(frame: frame) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { flips }
  }

  /// A top-only rounded rectangle (rounded top corners, square bottom ones), cut by `MaxGlassView` and by
  /// `MaxGlassMaterialView` under a flipped and a plain superview, drawn by Core Animation: the top corners are cut and
  /// the bottom ones are whole in all four. "Top" is where AppKit puts a view at the top of the window: a marker view
  /// there says which way up the drawing is.
  @MainActor func testATopOnlyRoundedShapeIsCutTheRightWayUpInBothGlassViews() throws {
    let shape = AnyShape(UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 0, bottomTrailingRadius: 0,
                                                topTrailingRadius: 24, style: .circular))
    let makers: [(String, () -> NSView)] = [
      ("MaxGlassView", { let v = MaxGlassView(frame: .zero); v.outline = .path(shape); return v }),
      ("MaxGlassMaterialView", { let v = MaxGlassMaterialView(material: .regular); v.outline = .path(shape); return v }),
    ]
    for (name, make) in makers {
      for flips in [true, false] {
        let label = "\(name) under a \(flips ? "flipped" : "plain") superview"
        let px = try draw(make(), flips: flips, label: label)
        // The glass: 120×60 pt at (10, 10) from the window's top left. Its top corners are cut (24 pt radius), its bottom
        // ones not.
        XCTAssertFalse(px.isRed(12, 12), "\(label): the top left corner is cut")
        XCTAssertFalse(px.isRed(127, 12), "\(label): the top right corner is cut")
        XCTAssertTrue(px.isRed(12, 67), "\(label): the bottom left corner is whole")
        XCTAssertTrue(px.isRed(127, 67), "\(label): the bottom right corner is whole")
        XCTAssertTrue(px.isRed(70, 40), "\(label): the middle is drawn")
        XCTAssertTrue(px.isRed(70, 12), "\(label): the top edge's middle is drawn")
      }
    }
  }

  /// Pixels of a 200×100 pt drawing, top-left based (row 0 at the window's top).
  private struct Drawn {
    let bytes: [UInt8], width: Int, height: Int, topDown: Bool
    /// BGRA.
    func isRed(_ x: Int, _ y: Int) -> Bool {
      let row = topDown ? y : height - 1 - y
      let i = (row * width + x) * 4
      return bytes[i + 2] > 200 && bytes[i + 1] < 60 && bytes[i] < 60 && bytes[i + 3] > 200
    }
  }

  /// `glass` laid out by AppKit in a window (never shown) at 120×60 pt, 10 pt from the top left, under a `Container`,
  /// with a solid red layer over its own (the cut is what shows), and a blue marker view at the window's top right; the
  /// container's layer tree drawn by `CARenderer` (masks and all), one pixel a point.
  @MainActor private func draw(_ glass: NSView, flips: Bool, label: String) throws -> Drawn {
    let size = CGSize(width: 200, height: 100)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let container = Container(frame: CGRect(origin: .zero, size: size), flips: flips)
    container.wantsLayer = true
    window.contentView = container
    // Frames in the container's own coordinates: the same places on screen either way.
    func top(_ y: CGFloat, _ height: CGFloat) -> CGFloat { flips ? y : size.height - y - height }
    let marker = NSView(frame: CGRect(x: 170, y: top(0, 10), width: 30, height: 10))
    marker.wantsLayer = true
    marker.layer?.backgroundColor = CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    container.addSubview(marker)
    glass.frame = CGRect(x: 10, y: top(10, 60), width: 120, height: 60)
    container.addSubview(glass)
    container.layoutSubtreeIfNeeded()
    container.displayIfNeeded()
    let root = try XCTUnwrap(glass.layer, label)
    let red = CALayer()
    red.frame = root.bounds
    red.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    root.addSublayer(red)
    CATransaction.flush()
    let tree = try XCTUnwrap(container.layer, label)
    let facts = "tree \(tree.bounds) in \(tree.superlayer.map { "\(type(of: $0))" } ?? "nothing"), "
      + "\(tree.sublayers?.count ?? 0) sublayers, glass layer \(root.frame) in \(root.superlayer === tree ? "the tree" : "another layer"), "
      + "top-down \(MaxGlassOutline.liesTopDown(root)), flips \(tree.isGeometryFlipped)/\(root.isGeometryFlipped), "
      + "mask \(root.mask.map { "\(type(of: $0))" } ?? "none")"
    // Drawn on its own (the window's frame view may hold it): AppKit has laid it out and cut the glass already; a flip
    // above it would turn the whole drawing over, which the marker shows.
    tree.removeFromSuperlayer()
    let bytes = try render(tree, size: size)
    // Which way up: the marker's blue at the drawing's first rows or its last.
    func blue(_ row: Int) -> Bool {
      let i = (row * Int(size.width) + 185) * 4
      return bytes[i] > 200 && bytes[i + 1] < 60 && bytes[i + 2] < 60
    }
    let first = blue(4), last = blue(Int(size.height) - 5)
    let inked = stride(from: 3, to: bytes.count, by: 4).filter { bytes[$0] > 0 }.count
    XCTAssertNotEqual(first, last, "\(label): the marker is drawn at one end (first rows \(first), last rows \(last); "
                      + "\(inked) pixels drawn; \(facts))")
    return Drawn(bytes: bytes, width: Int(size.width), height: Int(size.height), topDown: first)
  }

  /// `tree` drawn by `CARenderer` into a BGRA texture of `size` (one pixel a point), its bytes row by row.
  @MainActor private func render(_ tree: CALayer, size: CGSize) throws -> [UInt8] {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice(), "no Metal device")
    let queue = try XCTUnwrap(device.makeCommandQueue())
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: Int(size.width),
                                                              height: Int(size.height), mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(device.makeTexture(descriptor: descriptor))
    let renderer = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue as String: queue,
                                                              kCARendererColorSpace as String: CGColorSpace(name: CGColorSpace.sRGB)!])
    renderer.layer = tree
    renderer.bounds = CGRect(origin: .zero, size: size)
    // The tree's move into the renderer's context is committed by a transaction, not by setting `layer`.
    CATransaction.flush()
    var bytes = [UInt8](repeating: 0, count: Int(size.width * size.height) * 4)
    for _ in 0..<2 {   // a second frame, in case the first had nothing committed yet
      renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
      renderer.addUpdate(renderer.bounds)
      renderer.render()
      renderer.endFrame()
      let done = try XCTUnwrap(queue.makeCommandBuffer())
      done.commit()
      done.waitUntilCompleted()
      texture.getBytes(&bytes, bytesPerRow: Int(size.width) * 4,
                       from: MTLRegionMake2D(0, 0, Int(size.width), Int(size.height)), mipmapLevel: 0)
      if bytes.contains(where: { $0 != 0 }) { break }
    }
    return bytes
  }

  /// The drawing itself, on plain layers: a red band at the top of an unflipped tree comes out in the texture, at the
  /// end `draw` reads as the top when its marker is there.
  @MainActor func testTheRendererDrawsAPlainTree() throws {
    let size = CGSize(width: 200, height: 100)
    let tree = CALayer()
    tree.frame = CGRect(origin: .zero, size: size)
    let band = CALayer()
    band.frame = CGRect(x: 0, y: 90, width: 200, height: 10)   // the top, Core Animation's own way (y up)
    band.backgroundColor = CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
    tree.addSublayer(band)
    let bytes = try render(tree, size: size)
    func red(_ row: Int) -> Bool { bytes[(row * 200 + 100) * 4 + 2] > 200 }
    XCTAssertTrue(red(4) != red(95), "the band is at one end (first rows \(red(4)), last rows \(red(95)))")
  }
}
#endif
