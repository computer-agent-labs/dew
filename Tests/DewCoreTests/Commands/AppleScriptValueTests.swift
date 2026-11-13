import XCTest
@testable import DewCore

/// A page script's JSON result as AppleScript values (`AppleScriptValue`, `execute … javascript`).
final class AppleScriptValueTests: XCTestCase {
  private func value(_ json: String) throws -> NSAppleEventDescriptor {
    try XCTUnwrap(AppleScriptValue.descriptor(fromJSON: json), json)
  }

  private func type(_ descriptor: NSAppleEventDescriptor) -> String {
    let code = descriptor.descriptorType
    return String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .macOSRoman) ?? "?"
  }

  func testScalars() throws {
    let text = try value(#""Nav A""#)
    XCTAssertEqual(text.stringValue, "Nav A")
    XCTAssertEqual(type(text), "utxt")

    let whole = try value("42")
    XCTAssertEqual(type(whole), "long")
    XCTAssertEqual(whole.int32Value, 42)

    let negative = try value("-7")
    XCTAssertEqual(negative.int32Value, -7)

    let fraction = try value("1.5")
    XCTAssertEqual(type(fraction), "doub")
    XCTAssertEqual(fraction.doubleValue, 1.5)

    // Past 32 bits: a real, not a wrapped integer.
    let big = try value("4294967296")
    XCTAssertEqual(type(big), "doub")
    XCTAssertEqual(big.doubleValue, 4_294_967_296)

    XCTAssertTrue(try value("true").booleanValue)
    XCTAssertFalse(try value("false").booleanValue)
    XCTAssertTrue(["bool", "true"].contains(type(try value("true"))))
    XCTAssertTrue(["bool", "fals"].contains(type(try value("false"))))

    let null = try value("null")
    XCTAssertEqual(type(null), "type")
    XCTAssertEqual(null.typeCodeValue, AppleScriptValue.missingValue)
  }

  func testListsAndRecords() throws {
    let list = try value(#"[1, "two", [3], null]"#)
    XCTAssertEqual(type(list), "list")
    XCTAssertEqual(list.numberOfItems, 4)
    XCTAssertEqual(list.atIndex(1)?.int32Value, 1)
    XCTAssertEqual(list.atIndex(2)?.stringValue, "two")
    XCTAssertEqual(list.atIndex(3)?.atIndex(1)?.int32Value, 3)
    XCTAssertEqual(list.atIndex(4)?.typeCodeValue, AppleScriptValue.missingValue)

    let record = try value(#"{"title": "Nav A", "count": 2, "nested": {"ok": true}}"#)
    XCTAssertEqual(type(record), "reco")
    let fields = try XCTUnwrap(record.forKeyword(AppleScriptValue.userRecordFields))
    // Name, value pairs, by name.
    XCTAssertEqual((1...fields.numberOfItems).compactMap { $0 % 2 == 1 ? fields.atIndex($0)?.stringValue : nil }, ["count", "nested", "title"])
    XCTAssertEqual(fields.atIndex(2)?.int32Value, 2)
    XCTAssertEqual(fields.atIndex(6)?.stringValue, "Nav A")
    XCTAssertEqual(type(try XCTUnwrap(fields.atIndex(4))), "reco")

    XCTAssertEqual(try value("[]").numberOfItems, 0)
    XCTAssertEqual(type(try value("{}")), "reco")
  }

  func testNotJSON() {
    XCTAssertNil(AppleScriptValue.descriptor(fromJSON: "undefined"))
    XCTAssertNil(AppleScriptValue.descriptor(fromJSON: ""))
  }
}
