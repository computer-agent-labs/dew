import Metal
import XCTest
@testable import DewCore

final class MetalDeviceTests: XCTestCase {
  /// The low-power GPU wherever it is in the list, without asking for the default (which would switch a two-GPU Mac
  /// to its discrete GPU); the default only when there is none.
  func testTheLowPowerDeviceComesFirst() {
    var asked = 0
    let fallback: () -> String? = { asked += 1; return "default" }
    let lowPower: (String) -> Bool = { $0.hasPrefix("low") }
    XCTAssertEqual(MetalDevice.choose(["discrete", "low-power"], isLowPower: lowPower, fallback: fallback), "low-power")
    XCTAssertEqual(asked, 0)
    XCTAssertEqual(MetalDevice.choose(["discrete"], isLowPower: lowPower, fallback: fallback), "default")
    XCTAssertEqual(MetalDevice.choose([], isLowPower: lowPower, fallback: fallback), "default")
    XCTAssertEqual(asked, 2)
  }

  /// Apple silicon (no GPU marked low-power): the same device as `MTLCreateSystemDefaultDevice()`, as before.
  func testWithoutALowPowerGPUItIsTheDefaultDevice() throws {
    try XCTSkipIf(MTLCopyAllDevices().contains { $0.isLowPower }, "this Mac has a low-power GPU")
    XCTAssertEqual(MetalDevice.preferred?.registryID, MTLCreateSystemDefaultDevice()?.registryID)
  }
}
