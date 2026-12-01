import XCTest
@testable import DewCore

/// A card's split button's ⌄ list (`DewMenuItem.splitList`): its own answer first, ticked, then a line, then the others.
@MainActor
final class DewMenuItemSplitListTests: XCTestCase {
  private static let nothing: @MainActor () -> Void = {}

  private func names(_ items: [DewMenuItem]) -> [String] {
    items.map { item in
      if case .divider = item.kind { return "--" }
      return item.checked ? "✓ \(item.title)" : item.title
    }
  }

  /// The ticked row runs the button's answer; a list already led by a ticked row keeps its own; none without others.
  func testASplitButtonsListLeadsWithItsAnswerTicked() {
    var ran = ""
    let list = DewMenuItem.splitList(answer: "Allow for this chat", action: { ran = "main" },
                                     more: [.button("Allow once", action: Self.nothing)])
    XCTAssertEqual(names(list), ["✓ Allow for this chat", "--", "Allow once"])
    if case .action(let run) = list[0].kind { run() }
    XCTAssertEqual(ran, "main")

    let led: [DewMenuItem] = [.button("Allow once", checked: true, action: Self.nothing), .divider,
                              .button("Always allow", action: Self.nothing)]
    XCTAssertEqual(names(DewMenuItem.splitList(answer: "Allow once", action: Self.nothing, more: led)),
                   ["✓ Allow once", "--", "Always allow"], "already led by its answer")
    XCTAssertTrue(DewMenuItem.splitList(answer: "Allow", action: Self.nothing, more: []).isEmpty)
  }
}
