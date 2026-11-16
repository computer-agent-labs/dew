#if DEW_MAX_GLASS
import Foundation
import XCTest
@testable import DewCore

/// The desktop-picture glass on desktops macOS draws itself, such as a Mac's default desktop, the Golden Gate Aerial:
/// an Aerial is its video's first frame, a dynamic or light/dark picture the image macOS shows now, and a rotating
/// desktop stays live glass. Also the ⌃⌥⌘G toast's words
/// and what a window does when its Space's desktop changes. Runs with `make test GLASS=max`.
final class MaxGlassAerialTests: XCTestCase {
  private let display = "37D8832A-2D66-02CA-B9F7-8F30A301B230"
  private let space = "015891A8-EC9D-4A5D-9C2F-000000000001"
  private let stock = URL(fileURLWithPath: MaxGlassDesktop.stockPicture)
  private let userVideos = MaxGlassDesktop.aerialFolders[0]
  private let systemVideos = MaxGlassDesktop.aerialFolders[1]

  // macOS 27's list (entries.json, as on the test Macs): Golden Gate Sunset, and the "macOS" dynamic pair.
  private let sunset = MaxGlassDesktop.Aerial(id: "4207734D-74FE-4F92-B5E1-6EC8DEE24A15", name: "Golden Gate Sunset",
                                              group: "Golden Gate Sunset|A33A55D9-EDEA-4596-A850-6C10B54FBBB5")
  private let light = MaxGlassDesktop.Aerial(id: "4DFE24ED-71CC-42D4-9FE8-3B8959B6CC19", name: "macOS", appearance: "light",
                                             orientation: "landscape", group: "macOS|dynamic-aerials")
  private let dark = MaxGlassDesktop.Aerial(id: "C6AECFD2-A365-4504-9E2C-F86343F9421F", name: "macOS", appearance: "dark",
                                            orientation: "landscape", group: "macOS|dynamic-aerials")

  private func entry(_ provider: String, config: [String: Any]? = nil, options: [String: Any]? = nil, files: [Any] = [],
                     shuffle: Any = "$null", choices: Int = 1) -> [String: Any] {
    func data(_ d: [String: Any]?) -> Any { d.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) } as Any }
    var choice: [String: Any] = ["Provider": provider, "Files": files]
    if let config { choice["Configuration"] = data(config) }
    var content: [String: Any] = ["Choices": Array(repeating: choice, count: choices), "Shuffle": shuffle]
    if let options { content["EncodedOptionValues"] = data(options) }
    return ["Desktop": ["Content": content], "Idle": [:], "Type": "individual"]
  }

  private func mac(existing: Set<String> = [], images: Int = 1, dynamic: MaxGlassDesktop.Dynamic? = nil, dark isDark: Bool = false,
                   at time: String = "12:00") -> MaxGlassDesktop.Mac {
    let parts = time.split(separator: ":").compactMap { Int($0) }
    let now = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: 0, of: Date(timeIntervalSince1970: 1_794_800_000))!
    let list = [sunset, light, dark]
    return MaxGlassDesktop.Mac(fileExists: { existing.contains($0) }, imageCount: { _ in images }, dynamic: { _ in dynamic },
                               aerials: { list }, dark: isDark, now: now)
  }

  private func resolve(_ desktop: [String: Any], workspace: URL? = nil, mac: MaxGlassDesktop.Mac) -> MaxGlassDesktop.Source {
    MaxGlassDesktop.resolve(store: ["Displays": [display: desktop]], display: display, space: nil,
                            workspaceURL: workspace ?? stock, mac: mac)
  }

  // MARK: Aerials

  /// A real Mac: the settings' "default" entry names the system wallpaper, a downloaded Aerial video.
  func testTheDefaultAerialIsItsVideosFirstFrame() {
    let video = "\(systemVideos)/\(sunset.id).mov"
    let desktop = entry("default", config: ["SystemWallpaperURL": URL(fileURLWithPath: video).absoluteString])
    XCTAssertEqual(resolve(desktop, mac: mac(existing: [video])), .aerial(URL(fileURLWithPath: video), name: "Golden Gate Sunset"))
    XCTAssertEqual(resolve(desktop, mac: mac()), .unreadable("aerial not downloaded Golden Gate Sunset"), "never a frame it can't read")
    // The Aerials' own provider, naming its video the same way.
    let aerials = entry("com.apple.wallpaper.choice.aerials", config: ["SystemWallpaperURL": URL(fileURLWithPath: video).absoluteString])
    XCTAssertEqual(resolve(aerials, mac: mac(existing: [video])), .aerial(URL(fileURLWithPath: video), name: "Golden Gate Sunset"))
  }

  /// An Aerial picked in System Settings: its asset id, its video in the user's downloads.
  func testAChosenAerialIsFoundByItsAssetID() {
    let video = "\(userVideos)/\(sunset.id).mov"
    let desktop = entry("com.apple.wallpaper.choice.aerials", config: ["assetID": sunset.id])
    XCTAssertEqual(resolve(desktop, mac: mac(existing: [video])), .aerial(URL(fileURLWithPath: video), name: "Golden Gate Sunset"))
    XCTAssertEqual(resolve(desktop, mac: mac()), .unreadable("aerial not downloaded Golden Gate Sunset"))
  }

  /// The "macOS" light/dark Aerial pair: picked by asset id, which of the two macOS draws isn't proven, so live glass;
  /// named by its video file (the one the system draws now), that file.
  func testTheLightDarkAerialPairStaysLiveUnlessItsVideoIsNamed() {
    let lightVideo = "\(userVideos)/\(light.id).mov", darkVideo = "\(userVideos)/\(dark.id).mov"
    let both: Set<String> = [lightVideo, darkVideo]
    XCTAssertEqual(resolve(entry("com.apple.wallpaper.choice.aerials", config: ["assetID": light.id]), mac: mac(existing: both, dark: true)),
                   .unreadable("aerial follows light and dark macOS"))
    let named = entry("default", config: ["SystemWallpaperURL": URL(fileURLWithPath: darkVideo).absoluteString])
    XCTAssertEqual(resolve(named, mac: mac(existing: both)), .aerial(URL(fileURLWithPath: darkVideo), name: "Golden Gate"))
  }

  /// A bare "default" entry (the test Mac's, 2026-11-16): macOS 27's own default Aerial, Golden Gate, when the stock
  /// picture points at its still; on another macOS, never a guess.
  func testABareDefaultIsTheSystemsGoldenGate() {
    let video = MaxGlassDesktop.defaultAerialVideo
    var m = mac(existing: [video])
    m.stockTarget = "/System/Library/Wallpapers/.default/DefaultAerial.heic"
    XCTAssertEqual(resolve(entry("default"), mac: m), .aerial(URL(fileURLWithPath: video), name: "Golden Gate"))
    m.stockTarget = "/System/Library/Desktop Pictures/Sequoia.heic"
    XCTAssertEqual(resolve(entry("default"), mac: m), .unreadable("default"))
    var missing = mac()
    missing.stockTarget = "/System/Library/Wallpapers/.default/DefaultAerial.heic"
    XCTAssertEqual(resolve(entry("default"), mac: missing), .unreadable("default"))
  }

  func testAnAerialEntryNamingNothingFallsBack() {
    XCTAssertEqual(resolve(entry("com.apple.wallpaper.choice.aerials"), mac: mac()), .unreadable("com.apple.wallpaper.choice.aerials"))
    XCTAssertEqual(resolve(entry("default"), mac: mac()), .unreadable("default"))
  }

  /// Shuffled or several Aerials rotate by themselves: live glass.
  func testShuffledAerialsStayLive() {
    let video = "\(userVideos)/\(sunset.id).mov"
    XCTAssertEqual(resolve(entry("com.apple.wallpaper.choice.aerials", config: ["assetID": sunset.id], shuffle: ["type": "everyDay"]),
                           mac: mac(existing: [video])), .unreadable("shuffle"))
    XCTAssertEqual(resolve(entry("com.apple.wallpaper.choice.aerials", config: ["assetID": sunset.id], choices: 2),
                           mac: mac(existing: [video])), .unreadable("several choices"))
  }

  /// A real picture named by the system wins over an Aerial in the settings (they're behind).
  func testTheSystemsStillPictureBeatsAnAerial() {
    let video = "\(userVideos)/\(sunset.id).mov"
    let picture = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Mac Purple.heic")
    XCTAssertEqual(resolve(entry("com.apple.wallpaper.choice.aerials", config: ["assetID": sunset.id]), workspace: picture,
                           mac: mac(existing: [video])), .file(picture))
  }

  func testTheAerialListIsReadFromEntriesJSON() throws {
    let json = """
    {"assets": [{"id": "4DFE24ED-71CC-42D4-9FE8-3B8959B6CC19", "accessibilityLabel": "macOS", "categories": ["dynamic-aerials"],
                 "variant": {"appearance": "light", "orientation": "landscape"}},
                {"id": "4207734D-74FE-4F92-B5E1-6EC8DEE24A15", "accessibilityLabel": "Golden Gate Sunset",
                 "categories": ["A33A55D9-EDEA-4596-A850-6C10B54FBBB5"]}]}
    """
    let list = MaxGlassDesktop.aerials(json: Data(json.utf8))
    XCTAssertEqual(list, [light, sunset])
  }

  // MARK: Dynamic and light/dark pictures

  private let sonoma = URL(fileURLWithPath: "/System/Library/Desktop Pictures/Sonoma.heic")
  private func picture(options: [String: Any]? = nil) -> [String: Any] {
    entry("com.apple.wallpaper.choice.image", config: ["type": "imageFile", "url": ["relative": sonoma.absoluteString]], options: options)
  }

  /// No look set (the test Mac, 2026-11-16: Sonoma.heic in Dark showed image 0): the file's primary image.
  func testALightDarkPictureWithNoLookSetShowsItsPrimaryImage() {
    let info = MaxGlassDesktop.Dynamic(light: 0, dark: 1)
    XCTAssertEqual(resolve(picture(), mac: mac(images: 2, dynamic: info, dark: true)), .image(sonoma, index: 0, look: "as set"))
    XCTAssertEqual(resolve(picture(), mac: mac(images: 1)), .file(sonoma), "a still picture stays a file")
    // A time-of-day picture with no look set: not proven, live glass.
    XCTAssertEqual(resolve(picture(), mac: mac(images: 16, dynamic: .init(times: [0.25], timeImages: [2]))),
                   .unreadable("dynamic picture Sonoma.heic"))
  }

  func testALightDarkPictureSetToAutomaticShowsTheMacsLook() {
    let info = MaxGlassDesktop.Dynamic(light: 0, dark: 1)
    let auto = picture(options: ["values": ["appearance": "automatic"]])
    XCTAssertEqual(resolve(auto, mac: mac(images: 2, dynamic: info)), .image(sonoma, index: 0, look: "light"))
    XCTAssertEqual(resolve(auto, mac: mac(images: 2, dynamic: info, dark: true)), .image(sonoma, index: 1, look: "dark"))
    // Set to one look in System Settings: that one, whatever the Mac's.
    XCTAssertEqual(resolve(picture(options: ["values": ["appearance": "light"]]), mac: mac(images: 2, dynamic: info, dark: true)),
                   .image(sonoma, index: 0, look: "light"))
    // No metadata to say which: never a guess.
    XCTAssertEqual(resolve(auto, mac: mac(images: 2)), .unreadable("dynamic picture Sonoma.heic"))
    // An index past the file's images: unreadable.
    XCTAssertEqual(resolve(auto, mac: mac(images: 2, dynamic: .init(light: 5, dark: 1))), .unreadable("dynamic picture Sonoma.heic"))
  }

  func testATimeOfDayPictureShowsTheImageForNow() {
    // From 06:00 image 2, from 18:00 image 7 (and before 06:00, the day's last).
    let info = MaxGlassDesktop.Dynamic(times: [0.25, 0.75], timeImages: [2, 7])
    let dynamic: [String: Any] = ["values": ["appearance": "dynamic"]]
    XCTAssertEqual(resolve(picture(options: dynamic), mac: mac(images: 16, dynamic: info, at: "12:00")),
                   .image(sonoma, index: 2, look: "from 06:00"))
    XCTAssertEqual(resolve(picture(options: dynamic), mac: mac(images: 16, dynamic: info, at: "19:30")),
                   .image(sonoma, index: 7, look: "from 18:00"))
    XCTAssertEqual(resolve(picture(options: dynamic), mac: mac(images: 16, dynamic: info, at: "03:00")),
                   .image(sonoma, index: 7, look: "from 18:00"))
  }

  /// A picture that follows the sun needs the Mac's place: live glass, unless it's set to follow light and dark.
  func testASunPictureFallsBackUnlessItFollowsTheLook() {
    let info = MaxGlassDesktop.Dynamic(light: 3, dark: 9, solar: true)
    XCTAssertEqual(resolve(picture(options: ["values": ["appearance": "dynamic"]]), mac: mac(images: 16, dynamic: info)),
                   .unreadable("dynamic picture Sonoma.heic follows the sun"))
    XCTAssertEqual(resolve(picture(options: ["values": ["appearance": "automatic"]]), mac: mac(images: 16, dynamic: info, dark: true)),
                   .image(sonoma, index: 9, look: "dark"))
  }

  func testTheMetadataIsRead() {
    let info = MaxGlassDesktop.dynamic(apr: nil, h24: ["ti": [["t": 0.25, "i": 2], ["t": 0.75, "i": 7]], "ap": ["l": 2, "d": 7]],
                                       solar: nil)
    XCTAssertEqual(info, MaxGlassDesktop.Dynamic(light: 2, dark: 7, times: [0.25, 0.75], timeImages: [2, 7]))
    XCTAssertEqual(MaxGlassDesktop.dynamic(apr: ["l": 0, "d": 1], h24: nil, solar: nil), MaxGlassDesktop.Dynamic(light: 0, dark: 1))
    XCTAssertEqual(MaxGlassDesktop.dynamic(apr: nil, h24: nil, solar: ["si": [], "ap": ["l": 0, "d": 1]])?.solar, true)
    XCTAssertNil(MaxGlassDesktop.dynamic(apr: nil, h24: nil, solar: nil))
  }

  func testATimeOfDayPictureKnowsWhenItChangesNext() {
    let info = MaxGlassDesktop.Dynamic(times: [0.25, 0.75], timeImages: [2, 7])
    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_794_800_000))!
    let next = MaxGlassDesktop.nextChange(.image(sonoma, index: 2, look: "from 06:00"), after: noon, dynamic: { _ in info })
    XCTAssertEqual(next.map { Calendar.current.component(.hour, from: $0) }, 18)
    XCTAssertNil(MaxGlassDesktop.nextChange(.image(sonoma, index: 1, look: "dark"), after: noon, dynamic: { _ in info }))
    XCTAssertNil(MaxGlassDesktop.nextChange(.file(sonoma), after: noon, dynamic: { _ in info }))
  }

  // MARK: Spaces

  /// Each Space keeps its own desktop: the Golden Gate Aerial on one, a colour on another.
  func testEachSpaceReadsItsOwnDesktop() {
    let other = "015891A8-EC9D-4A5D-9C2F-000000000002"
    let video = "\(userVideos)/\(sunset.id).mov", swatch = "\(MaxGlassDesktop.solidColours)/Electric Blue.png"
    let store: [String: Any] = [
      "Spaces": [space: ["Default": entry("com.apple.wallpaper.choice.aerials", config: ["assetID": sunset.id])],
                 other: ["Default": entry("com.apple.wallpaper.choice.color", config: ["type": "systemColor", "systemColor": ["electricBlue": [:]]])]],
    ]
    let m = mac(existing: [video, swatch])
    XCTAssertEqual(MaxGlassDesktop.resolve(store: store, display: display, space: space, workspaceURL: nil, mac: m),
                   .aerial(URL(fileURLWithPath: video), name: "Golden Gate Sunset"))
    XCTAssertEqual(MaxGlassDesktop.resolve(store: store, display: display, space: other, workspaceURL: nil, mac: m),
                   .swatch(URL(fileURLWithPath: swatch)))
  }

  /// A window whose desktop changed (moved to another Space) never keeps the old Space's picture up, and on screen waits
  /// for the new one instead of showing live glass or a plain frame; a new look of the same desktop keeps the old one up.
  @MainActor func testADesktopChangeNeverShowsTheOldSpacesPicture() {
    let moved = MaxGlassWallpaper.DesktopChange(drawnBefore: true, inLayer: "aerial A", wanted: "colour Electric Blue",
                                                sameScreen: true, onScreen: true, firstShow: false)
    XCTAssertEqual(moved, .init(keepsOld: false, waitsHere: true))
    let hidden = MaxGlassWallpaper.DesktopChange(drawnBefore: true, inLayer: "aerial A", wanted: "colour Electric Blue",
                                                 sameScreen: true, onScreen: false, firstShow: false)
    XCTAssertEqual(hidden, .init(keepsOld: false, waitsHere: false))
    let look = MaxGlassWallpaper.DesktopChange(drawnBefore: true, inLayer: "aerial A", wanted: "aerial A",
                                               sameScreen: true, onScreen: true, firstShow: false)
    XCTAssertEqual(look, .init(keepsOld: true, waitsHere: false))
    // From live glass (nothing in the layer) to a desktop that draws: waited for, no plain frame in between.
    let fromLive = MaxGlassWallpaper.DesktopChange(drawnBefore: true, inLayer: nil, wanted: "aerial A",
                                                   sameScreen: true, onScreen: true, firstShow: false)
    XCTAssertEqual(fromLive, .init(keepsOld: false, waitsHere: true))
    let otherScreen = MaxGlassWallpaper.DesktopChange(drawnBefore: true, inLayer: "aerial A", wanted: "aerial A",
                                                      sameScreen: false, onScreen: true, firstShow: false)
    XCTAssertFalse(otherScreen.keepsOld)
  }

  // MARK: The toast

  func testTheToastSaysWhatItShowsInPlainWords() {
    let picture = MaxGlassToast.text(shows: "wallpaper", asked: .wallpaper, brief: "Mac Purple")
    XCTAssertEqual(picture.title, "Glass: desktop picture (fastest)")
    XCTAssertEqual(picture.detail, "Drawn from Mac Purple · Speedometer 48.2 (Apple's 46.4)")
    let aerial = MaxGlassToast.text(shows: "wallpaper", asked: .wallpaper,
                                    brief: MaxGlassDesktop.Source.aerial(URL(fileURLWithPath: "/x.mov"), name: "Golden Gate").brief)
    XCTAssertEqual(aerial.detail, "Drawn from the Golden Gate Aerial · Speedometer 48.2 (Apple's 46.4)")
    let live = MaxGlassToast.text(shows: "live", asked: .live, brief: "")
    XCTAssertEqual(live.title, "Glass: live")
    XCTAssertEqual(live.detail, "Shows windows behind · Speedometer 47.2 (Apple's 46.4)")
    let apple = MaxGlassToast.text(shows: "apple", asked: .apple, brief: "")
    XCTAssertEqual(apple.title, "Glass: Apple's")
    XCTAssertEqual(apple.detail, "As in the release · Speedometer 46.4")
    let solid = MaxGlassToast.text(shows: "solid", asked: .wallpaper, brief: "Reduce Transparency is on")
    XCTAssertEqual(solid.title, "Glass: solid")
    XCTAssertEqual(solid.detail, "Because Reduce Transparency is on")
    for (title, detail) in [picture, live, apple, solid] {
      XCTAssertFalse((title + detail).contains("not measured"), "no 'speed not measured yet'")
    }
  }

  func testAFallbackToastSaysItFellBackAndWhy() {
    func fallback(_ why: String) -> (title: String, detail: String) {
      MaxGlassToast.text(shows: "live", asked: .wallpaper, brief: MaxGlassDesktop.Source.unreadable(why).brief)
    }
    XCTAssertEqual(fallback("default").title, "Glass: live, not the desktop picture")
    XCTAssertEqual(fallback("default").detail, "Because your desktop is a moving Aerial that can't be drawn as a picture")
    XCTAssertEqual(fallback("shuffle").detail, "Because your desktop changes by itself (shuffle)")
    XCTAssertEqual(fallback("several choices").detail, "Because your desktop changes by itself (shuffle)")
    XCTAssertEqual(fallback("aerial follows light and dark macOS").detail,
                   "Because your desktop is an Aerial that changes with light and dark")
    XCTAssertEqual(fallback("aerial not downloaded Golden Gate").detail,
                   "Because your desktop is an Aerial macOS hasn't downloaded yet")
    XCTAssertEqual(fallback("dynamic picture Sonoma.heic follows the sun").detail, "Because your desktop picture follows the sun")
    XCTAssertEqual(fallback("dynamic picture Sonoma.heic").detail, "Because your desktop picture changes by itself")
    XCTAssertEqual(fallback("com.apple.wallpaper.choice.sequoia").detail, "Because your desktop is one macOS draws itself")
    XCTAssertEqual(fallback("unreadable file: picture /x.heic").detail, "Because Dew couldn't read your desktop picture")
  }
}
#endif
