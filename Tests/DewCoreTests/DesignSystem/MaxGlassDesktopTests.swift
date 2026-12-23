import Foundation
import XCTest
import DewCore

/// Max glass's reading of the desktop (`MaxGlassDesktop.resolve`): only a solid color or one still picture
/// becomes wallpaper glass, and everything else falls back to live glass, never to a wrong picture (a solid
/// Electric Blue desktop once showed as macOS's stock coast photo). Runs with `make test` (and the lab's `make test GLASS=lab`).
final class MaxGlassDesktopTests: XCTestCase {
  private let display = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
  private let space = "015891A8-EC9D-4A5D-9C2F-000000000001"
  private let stock = URL(fileURLWithPath: MaxGlassDesktop.stockPicture)

  private func entry(_ provider: String, config: [String: Any]? = nil, options: [String: Any]? = nil, files: [Any] = [],
                     shuffle: Any = "$null", choices: Int = 1, set: Date? = nil, linked: Bool = false) -> [String: Any] {
    func data(_ d: [String: Any]?) -> Any { d.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) } as Any }
    var choice: [String: Any] = ["Provider": provider, "Files": files]
    if let config { choice["Configuration"] = data(config) }
    var content: [String: Any] = ["Choices": Array(repeating: choice, count: choices), "Shuffle": shuffle]
    if let options { content["EncodedOptionValues"] = data(options) }
    var part: [String: Any] = ["Content": content]
    if let set { part["LastSet"] = set }
    return linked ? ["Linked": part, "Type": "linked"] : ["Desktop": part, "Idle": [:], "Type": "individual"]
  }

  private func color(_ name: String, set: Date? = nil) -> [String: Any] {
    entry("com.apple.wallpaper.choice.color", config: ["type": "systemColor", "systemColor": [name: [:]]], set: set)
  }
  private func swatch(_ title: String) -> String { "\(MaxGlassDesktop.solidColors)/\(title).png" }

  private func resolve(_ store: [String: Any]?, space: String? = nil, workspace: URL? = nil, images: Int = 1,
                       existing: Set<String> = []) -> MaxGlassDesktop.Source {
    MaxGlassDesktop.resolve(store: store, display: display, space: space, workspaceURL: workspace ?? stock,
                            fileExists: { existing.contains($0) }, imageCount: { _ in images })
  }

  func testNamedColorIsItsSwatchNotTheStockPicture() {
    let swatch = "\(MaxGlassDesktop.solidColors)/Electric Blue.png"
    let store: [String: Any] = ["AllSpacesAndDisplays": "$null",
                                "Displays": [display: entry("com.apple.wallpaper.choice.color",
                                                            config: ["type": "systemColor", "systemColor": ["electricBlue": [:]]])]]
    XCTAssertEqual(resolve(store, existing: [swatch]), .swatch(URL(fileURLWithPath: swatch)))
  }

  func testNamedColorWithoutASwatchFallsBack() {
    let store: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.color",
                                                            config: ["type": "systemColor", "systemColor": ["gold2": [:]]])]]
    XCTAssertEqual(resolve(store), .unreadable("color gold2"))
  }

  func testCustomColorIsFlat() {
    let options: [String: Any] = ["values": ["customColor": ["color": ["_0": ["color": ["components": [0.18, 0.71, 0.98, 1.0]]]]]]]
    let store: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.color", config: ["type": "customColor"], options: options)]]
    XCTAssertEqual(resolve(store), .color(red: 0.18, green: 0.71, blue: 0.98))
  }

  func testStillPictureIsItsFileAndADynamicOneFallsBack() {
    let file = "file:///Users/me/Pictures/coast.jpg"
    let store: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]])]]
    // NSWorkspace names a picture's real file.
    XCTAssertEqual(resolve(store, workspace: URL(string: file)!), .file(URL(string: file)!))
    XCTAssertEqual(resolve(store, workspace: URL(string: file)!, images: 16), .unreadable("dynamic picture coast.jpg"))
  }

  /// A real still picture the system names is what the desktop shows, whatever the settings file holds; a dynamic one
  /// (several images) still goes by the file.
  func testTheSystemsStillPictureWins() {
    let file = "file:///Users/me/Pictures/coast.jpg"
    let picture: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]])]]
    let other = URL(fileURLWithPath: "/Users/me/Pictures/forest.jpg")
    XCTAssertEqual(resolve(picture, workspace: other), .file(other))
    XCTAssertEqual(resolve(picture), .file(URL(string: file)!), "the stock stand-in names nothing")
    let blue: [String: Any] = ["Displays": [display: color("electricBlue")]]
    XCTAssertEqual(resolve(blue, workspace: other, existing: [swatch("Electric Blue")]), .file(other))
    XCTAssertEqual(resolve(blue, workspace: URL(fileURLWithPath: swatch("Electric Blue")), existing: [swatch("Electric Blue")]),
                   .swatch(URL(fileURLWithPath: swatch("Electric Blue"))))
  }

  /// Seen on a test machine: Mac Blue set through NSWorkspace, while the newest entry for this Space and screen
  /// still says "default". The picture the system names wins.
  func testADefaultEntryDoesntHideTheSystemsPicture() {
    let mac = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Mac Blue.heic")
    let newer = Date(timeIntervalSince1970: 1_794_560_000), older = Date(timeIntervalSince1970: 1_794_550_000)
    let store: [String: Any] = ["Spaces": [space: ["Displays": [display: entry("default", set: newer)],
                                                   "Default": entry("default", set: older)]],
                                "Displays": [display: entry("com.apple.wallpaper.choice.image",
                                                            config: ["type": "imageFile", "url": ["relative": mac.absoluteString]],
                                                            set: older)]]
    XCTAssertEqual(resolve(store, space: space, workspace: mac), .file(mac))
    XCTAssertEqual(resolve(store, space: space), .unreadable("default"), "without the system naming it: never a guess")
  }

  func testMalformedEntriesAreUnreadable() {
    let blue = color("electricBlue")
    XCTAssertEqual(resolve(["AllSpacesAndDisplays": ["Desktop": "malformed", "Idle": [:]], "SystemDefault": blue],
                           existing: [swatch("Electric Blue")]), .unreadable("unknown entry String"))
    XCTAssertEqual(resolve(["AllSpacesAndDisplays": 7, "SystemDefault": blue], existing: [swatch("Electric Blue")]),
                   .unreadable("unknown entry Int"))
  }

  /// The dates as the settings file stores them: through a real property list, not built in the test.
  func testDatesSurviveAPropertyList() throws {
    let old = Date(timeIntervalSince1970: 1_731_933_812), newer = Date(timeIntervalSince1970: 1_755_763_998)
    let store: [String: Any] = ["Spaces": [space: ["Default": color("yellow", set: old)]],
                                "AllSpacesAndDisplays": color("electricBlue", set: newer)]
    let data = try PropertyListSerialization.data(fromPropertyList: store, format: .binary, options: 0)
    let read = try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    XCTAssertEqual(resolve(read, space: space, existing: [swatch("Electric Blue"), swatch("Yellow")]),
                   .swatch(URL(fileURLWithPath: swatch("Electric Blue"))))
    // The Space's own two settings: the newer one, though the other is more specific.
    let own: [String: Any] = ["Spaces": [space: ["Default": color("yellow", set: newer),
                                                 "Displays": [display: color("electricBlue", set: old)]]]]
    let ownData = try PropertyListSerialization.data(fromPropertyList: own, format: .binary, options: 0)
    let ownRead = try XCTUnwrap(PropertyListSerialization.propertyList(from: ownData, format: nil) as? [String: Any])
    XCTAssertEqual(resolve(ownRead, space: space, existing: [swatch("Electric Blue"), swatch("Yellow")]),
                   .swatch(URL(fileURLWithPath: swatch("Yellow"))))
  }

  func testSystemDrawnWallpapersFallBack() {
    for provider in ["com.apple.wallpaper.choice.sequoia", "com.apple.wallpaper.choice.aerials", "com.apple.wallpaper.choice.dynamic"] {
      let store: [String: Any] = ["Displays": [display: entry(provider)]]
      XCTAssertEqual(resolve(store), .unreadable(provider), provider)
    }
  }

  func testEqualDatesGoToTheMostSpecificSetting() {
    let blue = swatch("Electric Blue"), yellow = swatch("Yellow")
    var store: [String: Any] = ["Displays": [display: color("electricBlue")],
                                "Spaces": [space: ["Displays": [display: color("yellow")]]],
                                "SystemDefault": entry("com.apple.wallpaper.choice.sequoia")]
    XCTAssertEqual(resolve(store, space: space, existing: [blue, yellow]), .swatch(URL(fileURLWithPath: yellow)))
    XCTAssertEqual(resolve(store, space: nil, existing: [blue, yellow]), .swatch(URL(fileURLWithPath: blue)))
    store["AllSpacesAndDisplays"] = entry("com.apple.wallpaper.choice.aerials")
    XCTAssertEqual(resolve(store, space: space, existing: [blue, yellow]), .unreadable("com.apple.wallpaper.choice.aerials"))
  }

  /// A color per Space, each set before the screen's: every Space shows its own, and one with no setting of its own
  /// shows the screen's.
  func testASpacesOwnColorWinsOverANewerScreenColor() {
    let old = Date(timeIntervalSince1970: 1_700_000_000), newer = Date(timeIntervalSince1970: 1_750_000_000)
    let red: [String: Any] = ["values": ["customColor": ["color": ["_0": ["color": ["components": [1.0, 0.0, 0.0, 1.0]]]]]]]
    let own = entry("com.apple.wallpaper.choice.color", config: ["type": "customColor"], options: red, set: old)
    let yellow = color("yellow", set: old), blue = color("electricBlue", set: newer)
    let existing: Set<String> = [swatch("Electric Blue"), swatch("Yellow")]
    let store: [String: Any] = ["AllSpacesAndDisplays": "$null",
                                "Spaces": [space: ["Default": own, "Displays": [display: own]],
                                           "default only": ["Default": yellow],
                                           "this screen only": ["Displays": [display: yellow]]],
                                "Displays": [display: blue], "SystemDefault": blue]
    let electric = MaxGlassDesktop.Source.swatch(URL(fileURLWithPath: swatch("Electric Blue")))
    let yellowSwatch = MaxGlassDesktop.Source.swatch(URL(fileURLWithPath: swatch("Yellow")))
    XCTAssertEqual(resolve(store, space: space, existing: existing), .color(red: 1, green: 0, blue: 0))
    XCTAssertEqual(resolve(store, space: "default only", existing: existing), yellowSwatch)
    XCTAssertEqual(resolve(store, space: "this screen only", existing: existing), yellowSwatch)
    XCTAssertEqual(resolve(store, space: "none of its own", existing: existing), electric)
  }

  /// A desktop set with the screen saver ("linked"): a guess at the test Mac's shape until its file is read.
  func testALinkedSettingIsTheDesktops() {
    let file = "file:///System/Library/Desktop%20Pictures/Mac%20Blue.heic"
    let store: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]],
                                                            linked: true)]]
    XCTAssertEqual(resolve(store, workspace: URL(string: file)!), .file(URL(string: file)!))
  }

  /// The second test Mac (2026-11-12): Mac Blue set through System Events. Every screen and Space has only a screen
  /// saver setting, and the picture's file is in the choice's configuration, its file list empty.
  func testTheTestMacsStockPicture() {
    let file = "file:///System/Library/Desktop%20Pictures/Mac%20Blue.heic"
    let set = Date(timeIntervalSince1970: 1_794_516_829)
    var picture = entry("com.apple.wallpaper.choice.image", config: ["type": "imageFile", "url": ["relative": file]], set: set)
    picture["Idle"] = ["Content": ["Choices": [["Provider": "default", "Files": []]]]]
    let store: [String: Any] = ["AllSpacesAndDisplays": ["Idle": ["Content": [:]], "Type": "idle"],
                                "SystemDefault": picture, "Displays": [display: picture],
                                "Spaces": [space: ["Default": picture, "Displays": [display: picture]]]]
    let mac = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Mac Blue.heic")
    XCTAssertEqual(resolve(store, space: space, workspace: mac), .file(URL(string: file)!))
    XCTAssertEqual(resolve(store, space: space), .file(URL(string: file)!), "without NSWorkspace naming it too")
  }

  /// The system's default counts only when nothing else applies: a macOS update may give it a new date.
  func testANewerSystemDefaultDoesntBeatTheScreensOwnSetting() {
    let file = "file:///System/Library/Desktop%20Pictures/Sequoia.heic"
    let store: [String: Any] = ["Displays": [display: color("electricBlue", set: Date(timeIntervalSince1970: 1_700_000_000))],
                                "SystemDefault": entry("com.apple.wallpaper.choice.image", files: [["relative": file]],
                                                       set: Date(timeIntervalSince1970: 1_790_000_000))]
    XCTAssertEqual(resolve(store, existing: [swatch("Electric Blue")]), .swatch(URL(fileURLWithPath: swatch("Electric Blue"))))
    let alone: [String: Any] = ["SystemDefault": color("electricBlue", set: Date(timeIntervalSince1970: 1_790_000_000))]
    XCTAssertEqual(resolve(alone, existing: [swatch("Electric Blue")]), .swatch(URL(fileURLWithPath: swatch("Electric Blue"))))
  }

  /// Dates on some settings and not others: no basis to pick, so unreadable, never a silent "most specific".
  func testDatesOnSomeSettingsOnlyAreUnreadable() {
    let store: [String: Any] = ["Spaces": [space: ["Default": color("yellow")]],
                                "AllSpacesAndDisplays": color("electricBlue", set: Date(timeIntervalSince1970: 1_755_763_998))]
    XCTAssertEqual(resolve(store, space: space, existing: [swatch("Electric Blue"), swatch("Yellow")]),
                   .unreadable("setting dates missing"))
  }

  func testAScreenSaverOnlySettingDoesntCount() {
    let store: [String: Any] = ["AllSpacesAndDisplays": ["Idle": [:], "Type": "individual"],
                                "Displays": [display: color("electricBlue")]]
    XCTAssertEqual(resolve(store, existing: [swatch("Electric Blue")]), .swatch(URL(fileURLWithPath: swatch("Electric Blue"))))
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

  /// A shuffle shows one still picture at a time, and the system names it: that picture is right only until the next
  /// change, which nothing tells Dew about. So a shuffled or rotating entry is live glass even while the system names a
  /// still picture, as the docs and the toast say.
  func testAShuffleStaysLiveWhileTheSystemNamesItsCurrentPicture() {
    let file = "file:///System/Library/Desktop%20Pictures/Solid%20Colors/Stone.png"
    let named = URL(string: file)!
    let shuffled: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]],
                                                               shuffle: ["type": "everyHour"])]]
    XCTAssertEqual(resolve(shuffled, workspace: named), .unreadable("shuffle"))
    let several: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image",
                                                              files: [["relative": file], ["relative": file]])]]
    XCTAssertEqual(resolve(several, workspace: named), .unreadable("several pictures"))
    // A still picture with no shuffle is still the system's named one.
    let still: [String: Any] = ["Displays": [display: entry("com.apple.wallpaper.choice.image", files: [["relative": file]])]]
    XCTAssertEqual(resolve(still, workspace: named), .swatch(named))
  }

  /// Two displays, each with its own desktop: each screen's window reads its own display's entry (the Mac route has no
  /// second display).
  func testEachDisplayReadsItsOwnDesktop() {
    let second = "9A1B2C3D-0000-4000-8000-00000000D15B"
    let file = "file:///Users/me/Pictures/coast.jpg"
    let store: [String: Any] = ["Displays": [display: color("electricBlue"),
                                             second: entry("com.apple.wallpaper.choice.image", files: [["relative": file]])]]
    let blue = swatch("Electric Blue")
    XCTAssertEqual(MaxGlassDesktop.resolve(store: store, display: display, space: nil, workspaceURL: stock,
                                           fileExists: { $0 == blue }, imageCount: { _ in 1 }),
                   .swatch(URL(fileURLWithPath: blue)))
    // The system names only the stock picture here, so the second display's own entry decides (not the named fast path).
    XCTAssertEqual(MaxGlassDesktop.resolve(store: store, display: second, space: nil, workspaceURL: stock,
                                           fileExists: { $0 == blue }, imageCount: { _ in 1 }),
                   .file(URL(string: file)!))
    // A display with no entry of its own and no screen-wide one: no guess from the other display.
    XCTAssertEqual(MaxGlassDesktop.resolve(store: ["Displays": [display: color("electricBlue")]], display: second, space: nil,
                                           workspaceURL: stock, fileExists: { $0 == blue }, imageCount: { _ in 1 }),
                   .unreadable("no desktop choice"))
  }

  func testAnEntryItCantReadNeverFallsThroughToAnOlderOne() {
    let swatch = "\(MaxGlassDesktop.solidColors)/Electric Blue.png"
    let store: [String: Any] = ["Displays": [display: ["Type": "linked"]],
                                "SystemDefault": entry("com.apple.wallpaper.choice.color",
                                                       config: ["type": "systemColor", "systemColor": ["electricBlue": [:]]])]
    XCTAssertEqual(resolve(store, existing: [swatch]), .unreadable("unknown entry Type"))
  }

  func testNoSettingsFileTrustsOnlyARealStillPicture() {
    XCTAssertEqual(resolve(nil), .unreadable("no wallpaper settings"))
    let real = URL(fileURLWithPath: "/Users/me/Pictures/coast.jpg")
    XCTAssertEqual(resolve(nil, workspace: real), .file(real))
    XCTAssertEqual(resolve(nil, workspace: real, images: 3), .unreadable("no wallpaper settings"))
  }

  func testColorNamesBecomeSwatchFileNames() {
    XCTAssertEqual(MaxGlassDesktop.title("electricBlue"), "Electric Blue")
    XCTAssertEqual(MaxGlassDesktop.title("turquoiseGreen"), "Turquoise Green")
    XCTAssertEqual(MaxGlassDesktop.title("yellow"), "Yellow")
  }
}
