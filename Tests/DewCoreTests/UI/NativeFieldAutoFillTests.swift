import AppKit
import XCTest
@testable import DewCore

/// Dew's own text inputs take the keyboard with a content type, so macOS's AutoFill never flashes its empty one-time-code
/// card over them (`NativeFieldAutoFill`, Settings' search field included): through the window's own
/// `makeFirstResponder`, as every focus (a click, Tab, a field focusing itself) goes.
@MainActor
final class NativeFieldAutoFillTests: XCTestCase {
  private var window: NSWindow!

  override func setUp() async throws {
    NativeFieldAutoFill.install()
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    window.close()
    window = nil
  }

  private func add<V: NSView>(_ view: V) -> V {
    view.frame = NSRect(x: 10, y: 10, width: 200, height: 24)
    window.contentView?.addSubview(view)
    return view
  }

  func testEveryKindOfFieldTakesTheKeyboardTypedAsNone() {
    let fields: [(String, NSTextField)] = [("plain", NSTextField()), ("secure", NSSecureTextField()), ("search", NSSearchField())]
    for (name, field) in fields {
      _ = add(field)
      XCTAssertNil(field.contentType, name)
      XCTAssertTrue(window.makeFirstResponder(field), "\(name) took the keyboard")
      XCTAssertEqual(field.contentType, NativeFieldAutoFill.untyped, "\(name): no AutoFill card")
      XCTAssertTrue(field.currentEditor() != nil && window.firstResponder === field.currentEditor(), "\(name) is being edited")
    }
  }

  func testAFieldThatSaysWhatItTakesKeepsItsAutoFill() {
    let code = add(NSTextField())
    code.contentType = .oneTimeCode
    XCTAssertTrue(window.makeFirstResponder(code))
    XCTAssertEqual(code.contentType, .oneTimeCode, "the sign-in code keeps macOS's code from Mail or Messages")
    let password = add(NSSecureTextField())
    password.contentType = .password
    XCTAssertTrue(window.makeFirstResponder(password))
    XCTAssertEqual(password.contentType, .password)
  }

  func testOnlyTextFieldsAreTyped() {
    let label = NSTextField(labelWithString: "Label")
    XCTAssertFalse(NativeFieldAutoFill.prepare(label), "a label takes no typing")
    XCTAssertNil(label.contentType)
    // Multi-line text (Dew Agent's input) got no card on macOS 26 or 27, and isn't typed as an address.
    let text = add(NSTextView())
    XCTAssertTrue(window.makeFirstResponder(text))
    XCTAssertNil(text.contentType)
    // A web page's view (Chromium's `RenderWidgetHostViewCocoa`) is neither: its code fields keep "Fill code … From
    // Messages".
    XCTAssertFalse(NativeFieldAutoFill.prepare(NSView()))
    // A field editor follows the field it edits.
    let editor = NSTextView()
    editor.isFieldEditor = true
    XCTAssertFalse(NativeFieldAutoFill.prepare(editor))
    XCTAssertNil(editor.contentType)
  }
}
