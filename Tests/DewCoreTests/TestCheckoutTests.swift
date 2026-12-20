import XCTest

/// Where the unit tests look for their checkout (TestCheckout): the variable when it's set, and only if it's a checkout;
/// else the checkout around the test bundle or the working folder; else the scheme's project folder, if it's a checkout;
/// else a failure saying what to set.
final class TestCheckoutTests: XCTestCase {
  private var temp: URL!

  override func setUpWithError() throws {
    temp = FileManager.default.temporaryDirectory.appendingPathComponent("test-checkout-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: temp)
  }

  private func makeCheckout(_ name: String) throws -> URL {
    let root = temp.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Tests/DewCoreTests"), withIntermediateDirectories: true)
    try Data().write(to: root.appendingPathComponent("project.yml"))
    return root.standardizedFileURL
  }

  func testTheVariableWinsAndMustBeACheckout() throws {
    let set = try makeCheckout("set")
    let built = try makeCheckout("built")
    let bundle = built.appendingPathComponent("build/DerivedData/Build/Products/Debug/DewCoreTests.xctest")
    XCTAssertEqual(try TestCheckout.resolve(environment: ["DEW_TEST_CHECKOUT": set.path], bundle: bundle, workingFolder: "/").get().path, set.path)

    let notOne = temp.appendingPathComponent("moved-away")
    guard case let .failure(why) = TestCheckout.resolve(environment: ["DEW_TEST_CHECKOUT": notOne.path], bundle: bundle, workingFolder: "/")
    else { return XCTFail("a variable naming no checkout falls back to another") }
    XCTAssertTrue(why.message.contains(notOne.path), why.message)
  }

  func testWithoutTheVariableTheBundlesCheckoutThenTheWorkingFolders() throws {
    let built = try makeCheckout("built")
    let cwd = try makeCheckout("cwd")
    let bundle = built.appendingPathComponent("build/DerivedData/Build/Products/Debug/DewCoreTests.xctest")
    XCTAssertEqual(try TestCheckout.resolve(environment: [:], bundle: bundle, workingFolder: cwd.path).get().path, built.path)
    let elsewhere = temp.appendingPathComponent("DerivedData/Build/Products/Debug/DewCoreTests.xctest")
    XCTAssertEqual(try TestCheckout.resolve(environment: [:], bundle: elsewhere, workingFolder: cwd.appendingPathComponent("Tests").path).get().path, cwd.path)

    guard case let .failure(why) = TestCheckout.resolve(environment: [:], bundle: elsewhere, workingFolder: temp.path)
    else { return XCTFail("no checkout anywhere still found one") }
    XCTAssertTrue(why.message.contains("TEST_RUNNER_DEW_TEST_CHECKOUT"), why.message)
  }

  /// Xcode's test button with DerivedData outside the checkout: only the scheme's project folder is left. It comes after
  /// the bundle's checkout (a moved tree's saved .xctestrun still names where it was built), and a folder that isn't a
  /// checkout any more is no answer.
  func testTheSchemesFolderIsTheLastWay() throws {
    let scheme = try makeCheckout("scheme")
    let built = try makeCheckout("built")
    let elsewhere = temp.appendingPathComponent("DerivedData/Build/Products/Debug/DewCoreTests.xctest")
    XCTAssertEqual(try TestCheckout.resolve(environment: ["DEW_TEST_SCHEME_CHECKOUT": scheme.path], bundle: elsewhere,
                                            workingFolder: temp.path).get().path, scheme.path)
    let inBuilt = built.appendingPathComponent("build/DerivedData/Build/Products/Debug/DewCoreTests.xctest")
    XCTAssertEqual(try TestCheckout.resolve(environment: ["DEW_TEST_SCHEME_CHECKOUT": scheme.path], bundle: inBuilt,
                                            workingFolder: temp.path).get().path, built.path)

    let gone = temp.appendingPathComponent("moved-away")
    guard case let .failure(why) = TestCheckout.resolve(environment: ["DEW_TEST_SCHEME_CHECKOUT": gone.path], bundle: elsewhere,
                                                        workingFolder: temp.path)
    else { return XCTFail("a scheme folder that isn't a checkout was taken") }
    XCTAssertTrue(why.message.contains(gone.path), why.message)
  }
}
