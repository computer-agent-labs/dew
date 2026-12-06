import AppKit
@testable import DewCore
import XCTest

/// Text size's sizes (`DewType`): Default leaves every size as asked (half points too), other stops round to whole
/// points and never go under 11 (or under a size already smaller), and a tracked label follows a change.
@MainActor
final class TextSizeTests: XCTestCase {
  override func tearDown() {
    DewType.apply(.default)
    super.tearDown()
  }

  func testSizesAtEachStop() {
    // (stop, asked, expected)
    let table: [(TextSize, CGFloat, CGFloat)] = [
      (.default, 13, 13), (.default, 13.5, 13.5), (.default, 8.5, 8.5), (.default, 20, 20),
      (.largest, 13, 17), (.largest, 12, 16), (.largest, 20, 26),
      (.large, 13, 14), (.larger, 13, 15),
      (.smaller, 13, 12), (.smaller, 12, 11),
      (.smaller, 11, 11),  // 10.15 would be off the ladder
      (.smaller, 8.5, 8.5),  // a badge already under 11 keeps its size
    ]
    for (stop, asked, expected) in table {
      DewType.apply(stop)
      XCTAssertEqual(DewType.size(asked), expected, "\(asked) pt at \(stop)")
    }
  }

  func testATrackedLabelFollowsTheSize() {
    let label = NSTextField(labelWithString: "Text size")
    DewType.track(label, 13, weight: .semibold)
    let code = NSTextField(labelWithString: "dew settings")
    DewType.track(code, 12, design: .monospaced)
    XCTAssertEqual(label.font?.pointSize, 13)
    DewType.apply(.largest)
    XCTAssertEqual(label.font?.pointSize, 17)
    XCTAssertEqual(code.font?.pointSize, 16)
    XCTAssertTrue(code.font?.isFixedPitch == true, "keeps its design")
    DewType.apply(.default)
    XCTAssertEqual(label.font?.pointSize, 13)
  }

  /// Italic at Default is the face each view drew before Text size: the upright weight's descriptor with the italic trait
  /// (a quote's 15 medium stays Medium Italic), and a page row's plain 13 as `NSFontManager` made it.
  func testItalicAtDefaultIsTheFaceDrawnBefore() {
    func described(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
      let upright = NSFont.systemFont(ofSize: size, weight: weight)
      return NSFont(descriptor: upright.fontDescriptor.withSymbolicTraits(.italic), size: size) ?? upright
    }
    for (size, weight) in [(15, NSFont.Weight.medium), (13, .regular), (11, .regular)] as [(CGFloat, NSFont.Weight)] {
      let made = DewType.font(size, weight: weight, italic: true)
      XCTAssertEqual(made.fontName, described(size, weight).fontName, "\(size) \(weight.rawValue)")
      XCTAssertEqual(made.pointSize, size)
      XCTAssertTrue(made.fontDescriptor.symbolicTraits.contains(.italic))
    }
    let managed = NSFontManager.shared.convert(.systemFont(ofSize: 13), toHaveTrait: .italicFontMask)
    XCTAssertEqual(DewType.font(13, italic: true).fontName, managed.fontName, "a page row's italic title")
  }

  /// Rows and icons beside text: unchanged at Default and Smaller (today's rows and hit targets), growing above it.
  func testRowsAndIconsGrowOnlyAboveDefault() {
    for stop in [TextSize.default, .smaller] {
      DewType.apply(stop)
      XCTAssertEqual(DewType.height(36), 36, "\(stop)")
      XCTAssertEqual(DewType.icon(15), 15, "\(stop)")
    }
    DewType.apply(.largest)
    let one = DewType.height(36)
    XCTAssertGreaterThan(one, 36)
    XCTAssertEqual(DewType.height(36, lines: 2) - 36, 2 * (one - 36), "each line grows")
    XCTAssertEqual(one, one.rounded(), "whole points")
    XCTAssertEqual(DewType.icon(15), 17)
    XCTAssertEqual(DewType.icon(16), 18)
  }

  /// A view that draws its own text redoes it on a change, after the tracked labels, only while it lives.
  func testObserversRedoUntilTheirOwnerGoes() {
    var owner: NSObject? = NSObject()
    let label = NSTextField(labelWithString: "Inbox")
    DewType.track(label, 13)
    var seen: [CGFloat] = []
    DewType.observe(owner!) { seen.append(label.font?.pointSize ?? 0) }
    DewType.apply(.larger)
    XCTAssertEqual(seen, [15], "ran once, after the label took the size")
    owner = nil
    DewType.apply(.largest)
    XCTAssertEqual(seen, [15], "gone with its owner")
  }
}
