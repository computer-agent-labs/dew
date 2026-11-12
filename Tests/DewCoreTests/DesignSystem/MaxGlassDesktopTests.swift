#if DEW_MAX_GLASS
import Foundation
import XCTest
import DewCore

/// Max glass's reading of the desktop (`MaxGlassDesktop.resolve`): only a solid colour or one still picture
/// becomes wallpaper glass, and everything else falls back to live glass, never to a wrong picture (a solid
/// Electric Blue desktop once showed as macOS's stock coast photo). Runs with `make test GLASS=max`.
final class MaxGlassDesktopTests: XCTestCase {
  private let display = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
  private let space = "015891A8-EC9D-4A5D-9C2F-000000000001"
  private let stock = URL(fileURLWithPath: MaxGlassDesktop.stockPicture)

  private func entry(_ provider: String, config: [String: Any]? = nil, options: [String: Any]? = nil, files: [Any] = [],
                     shuffle: Any = "$null", choices: Int = 1) -> [String: Any] {
    func data(_ d: [String: Any]?) -> Any { d.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) } as Any }
    var choice: [String: Any] = ["Provider": provider, "Files": files]
    if let config { choice["Configuration"] = data(config) }
    var content: [String: Any] = ["Choices": Array(repeating: choice, count: choices), "Shuffle": shuffle]
    if let options { content["EncodedOptionValues"] = data(options) }
    return ["Desktop": ["Content": content]]
  }

  private func resolve(_ store: [String: Any]?, space: String? = nil, workspace: URL? = nil, images: Int = 1,
                       existing: Set<String> = []) -> MaxGlassDesktop.Source {
    MaxGlassDesktop.resolve(store: store, display: display, space: space, workspaceURL: workspace ?? stock,
                            fileExists: { existing.contains($0) }, imageCount: { _ in images })
  }

  func testNamedColourIsItsSwatchNotTheStockPicture() {
    let swatch = "\(MaxGlassDesktop.solidColours)/Electric Blue.png"
    let store: [String: Any] = ["AllSpacesAndDisplays": "$null",
                                "Displays": [display: entry("com.apple.wallpaper.choice.color",
                                                            config: ["type": "systemColor", "systemColor": ["electricBlue": [:]]])]]
    XCTAssertEqual(resolve(store, existing: [swatch]), .swatch(URL(fileURLWithPath: swatch)))
  }

  func testNamedColourWithoutASwatchFallsBack() {
    let store: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.color",
                                                            config: ["type": "systemColor", "systemColor": ["gold2": [:]]])]]
    XCTAssertEqual(resolve(store), .unreadable("colour gold2"))
  }

  func testCustomColourIsFlat() {
    let options: [String: Any] = ["values": ["customColor": ["color": ["_0": ["color": ["components": [0.18, 0.71, 0.98, 1.0]]]]]]]
    let store: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.color", config: ["type": "customColor"], options: options)]]
    XCTAssertEqual(resolve(store), .colour(red: 0.18, green: 0.71, blue: 0.98))
  }

  func testStillPictureIsItsFileAndADynamicOneFallsBack() {
    let file = "file:///Users/me/Pictures/coast.jpg"
    let store: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]])]]
    XCTAssertEqual(resolve(store), .file(URL(string: file)!))
    XCTAssertEqual(resolve(store, images: 16), .unreadable("dynamic picture coast.jpg"))
  }

  func testSystemDrawnWallpapersFallBack() {
    for provider in ["com.apple.wallpaper.choice.sequoia", "com.apple.wallpaper.choice.aerials", "com.apple.wallpaper.choice.dynamic"] {
      let store: [String: Any] = ["Displays": [display: entry(provider)]]
      XCTAssertEqual(resolve(store), .unreadable(provider), provider)
    }
  }

  func testTheCurrentSpaceWinsOverTheScreenAndEverySpaceSettingWinsOverAll() {
    let blue = "\(MaxGlassDesktop.solidColours)/Electric Blue.png", yellow = "\(MaxGlassDesktop.solidColours)/Yellow.png"
    func colour(_ name: String) -> [String: Any] {
      entry("com.apple.wallpaper.choice.color", config: ["type": "systemColor", "systemColor": [name: [:]]])
    }
    var store: [String: Any] = ["Displays": [display: colour("electricBlue")],
                                "Spaces": [space: ["Displays": [display: colour("yellow")]]],
                                "SystemDefault": entry("com.apple.wallpaper.choice.sequoia")]
    XCTAssertEqual(resolve(store, space: space, existing: [blue, yellow]), .swatch(URL(fileURLWithPath: yellow)))
    XCTAssertEqual(resolve(store, space: nil, existing: [blue, yellow]), .swatch(URL(fileURLWithPath: blue)))
    store["AllSpacesAndDisplays"] = entry("com.apple.wallpaper.choice.aerials")
    XCTAssertEqual(resolve(store, space: space, existing: [blue, yellow]), .unreadable("com.apple.wallpaper.choice.aerials"))
  }

  func testRotatingWallpapersFallBack() {
    let file = "file:///Users/me/Pictures/coast.jpg"
    let shuffled: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]],
                                                               shuffle: ["type": "everyHour"])]]
    XCTAssertEqual(resolve(shuffled), .unreadable("shuffle"))
    let several: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image",
                                                              files: [["relative": file], ["relative": file]])]]
    XCTAssertEqual(resolve(several), .unreadable("several pictures"))
    let choices: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]], choices: 2)]]
    XCTAssertEqual(resolve(choices), .unreadable("several choices"))
  }

  func testAnEntryItCantReadNeverFallsThroughToAnOlderOne() {
    let swatch = "\(MaxGlassDesktop.solidColours)/Electric Blue.png"
    let store: [String: Any] = ["Displays": [display: ["Type": "linked"]],
                                "SystemDefault": entry("com.apple.wallpaper.choice.color",
                                                       config: ["type": "systemColor", "systemColor": ["electricBlue": [:]]])]
    XCTAssertEqual(resolve(store, existing: [swatch]), .unreadable("unknown entry"))
  }

  func testNoSettingsFileTrustsOnlyARealStillPicture() {
    XCTAssertEqual(resolve(nil), .unreadable("no wallpaper settings"))
    let real = URL(fileURLWithPath: "/Users/me/Pictures/coast.jpg")
    XCTAssertEqual(resolve(nil, workspace: real), .file(real))
    XCTAssertEqual(resolve(nil, workspace: real, images: 3), .unreadable("no wallpaper settings"))
  }

  func testColourNamesBecomeSwatchFileNames() {
    XCTAssertEqual(MaxGlassDesktop.title("electricBlue"), "Electric Blue")
    XCTAssertEqual(MaxGlassDesktop.title("turquoiseGreen"), "Turquoise Green")
    XCTAssertEqual(MaxGlassDesktop.title("yellow"), "Yellow")
  }
}
#endif
