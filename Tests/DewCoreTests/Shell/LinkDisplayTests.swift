import CoreGraphics
import XCTest
@testable import DewCore

/// `LinkDisplay`: the display a link from another app opens its mini-window on. Two displays side by side, Dew's main
/// window on the first (`a`), in AppKit's coordinates.
final class LinkDisplayTests: XCTestCase {
  private let a = CGRect(x: 0, y: 0, width: 1512, height: 982)
  private let b = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
  private let slack: Int32 = 501
  private let mail: Int32 = 502
  private var onA: CGPoint { CGPoint(x: 700, y: 500) }
  private var onB: CGPoint { CGPoint(x: 2800, y: 700) }
  private var onBsMenuBar: CGPoint { CGPoint(x: 3900, y: 1430) }
  private var slackOnB: LinkDisplay.Window { .init(pid: slack, frame: CGRect(x: 2000, y: 200, width: 1200, height: 900)) }
  private var mailOnA: LinkDisplay.Window { .init(pid: mail, frame: CGRect(x: 100, y: 100, width: 900, height: 700)) }

  func testDisplayChoice() {
    struct Row {
      let label: String
      var keyScreen: Int? = nil
      var activeFor: TimeInterval? = nil
      let input: LinkDisplay.Input
      var source: Int32? = nil
      let windows: [LinkDisplay.Window]
      let pointer: CGPoint
      let expected: Int?
    }
    let across = LinkDisplay.Window(pid: slack, frame: CGRect(x: 1000, y: 100, width: 1400, height: 700))  // 512 on a, 888 on b
    let rows = [
      // macOS makes Dew active for the link before it arrives, its key window the main one on `a`.
      Row(label: "clicked on `b`, Dew made active for it: `b`", keyScreen: 0, activeFor: 0.05, input: .click, source: slack,
          windows: [slackOnB, mailOnA], pointer: onB, expected: 1),
      Row(label: "clicked on `b`, Dew behind: `b`", input: .click, source: slack, windows: [slackOnB], pointer: onB, expected: 1),
      // A menu bar item's menu (a calendar's Join) clicked on `b`'s menu bar, another app in front with its window on `a`.
      Row(label: "a menu bar item's menu clicked on `b`, the app in front on `a`: `b`", input: .click, source: mail,
          windows: [mailOnA], pointer: onBsMenuBar, expected: 1),
      Row(label: "a notification clicked on `b`, Dew made active for it: `b`", keyScreen: 0, activeFor: 0.1, input: .click,
          source: mail, windows: [mailOnA], pointer: onBsMenuBar, expected: 1),
      Row(label: "opened with the keyboard in a window on `b`, the pointer left on `a`: `b`", keyScreen: 0, activeFor: 0.05,
          input: .keys, source: slack, windows: [slackOnB, mailOnA], pointer: onA, expected: 1),
      Row(label: "opened with the keyboard, Dew behind, the app's window on `a`, the pointer on `b`: `a`", input: .keys,
          source: mail, windows: [mailOnA, slackOnB], pointer: onB, expected: 0),
      Row(label: "opened with the keyboard in a window across both displays: the display most of it is on", input: .keys,
          source: slack, windows: [across], pointer: CGPoint(x: 1200, y: 400), expected: 1),
      Row(label: "opened with the keyboard from an app with no window: the pointer's, not another app's window",
          input: .keys, source: slack, windows: [mailOnA], pointer: onB, expected: 1),
      Row(label: "opened with the keyboard, the app unknown: the front window of any other app", keyScreen: 0,
          activeFor: 0.3, input: .keys, windows: [slackOnB, mailOnA], pointer: onA, expected: 1),
      Row(label: "no press lately (a script): the pointer's", input: .unknown, source: mail, windows: [mailOnA],
          pointer: onB, expected: 1),
      // Dew in use (`open` from a terminal inside Dew, a link from an app that doesn't come forward): unchanged.
      Row(label: "Dew in use: its key window's display", keyScreen: 0, activeFor: 30, input: .click, source: slack,
          windows: [slackOnB], pointer: onB, expected: 0),
      Row(label: "Dew in use with no key window: the pointer's", activeFor: 30, input: .keys, source: slack,
          windows: [mailOnA], pointer: onB, expected: 1),
      Row(label: "nothing to go by: none (the main display)", input: .click, source: slack, windows: [],
          pointer: CGPoint(x: -500, y: -500), expected: nil),
    ]
    for row in rows {
      XCTAssertEqual(LinkDisplay.display(screens: [a, b], keyScreen: row.keyScreen, activeFor: row.activeFor, input: row.input,
                                         source: row.source, windows: row.windows, pointer: row.pointer), row.expected, row.label)
    }
  }

  func testHowTheLinkWasOpened() {
    let rows: [(String, TimeInterval, TimeInterval, LinkDisplay.Input)] = [
      ("a click after the last key", 0.2, 40, .click),
      ("a key after the last click (Return on a link, `open` in a terminal)", 6, 0.1, .keys),
      ("a click and a key at once: the click", 0.5, 0.5, .click),
      ("only an old click and an old key (a script)", 30, 3600, .unknown),
    ]
    for (label, sinceClick, sinceKey, expected) in rows {
      XCTAssertEqual(LinkDisplay.lastInput(sinceClick: sinceClick, sinceKey: sinceKey), expected, label)
    }
  }
}
