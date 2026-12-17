import AppKit
import AVFoundation
import Foundation
import XCTest
@testable import DewCore

/// The desktop-picture glass on desktops macOS draws itself, such as a Mac's default desktop, the Golden Gate Aerial:
/// an Aerial is its video's first frame, a dynamic or light/dark picture the image macOS shows now, and a rotating
/// desktop stays live glass. Also the ⌃⌥⌘G toast's words
/// and what a window does when its Space's desktop changes. Runs with `make test` (and the lab's `make test GLASS=lab`).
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

  /// The "macOS" light/dark Aerial pair: which of the two macOS draws for a look, and whether it renames the video it
  /// names when the look changes, isn't proven: live glass, by asset id or by either video, in either look.
  func testTheLightDarkAerialPairStaysLive() {
    let lightVideo = "\(userVideos)/\(light.id).mov", darkVideo = "\(userVideos)/\(dark.id).mov"
    let both: Set<String> = [lightVideo, darkVideo]
    XCTAssertEqual(resolve(entry("com.apple.wallpaper.choice.aerials", config: ["assetID": light.id]), mac: mac(existing: both, dark: true)),
                   .unreadable("aerial follows light and dark macOS"))
    let named = entry("default", config: ["SystemWallpaperURL": URL(fileURLWithPath: darkVideo).absoluteString])
    for isDark in [false, true] {
      XCTAssertEqual(resolve(named, mac: mac(existing: both, dark: isDark)), .unreadable("aerial follows light and dark macOS"),
                     "the dark video named on a \(isDark ? "dark" : "light") Mac: never drawn as Golden Gate")
    }
    XCTAssertEqual(MaxGlassDesktop.Source.unreadable("aerial follows light and dark macOS").brief,
                   "your desktop is an Aerial that changes with light and dark")
  }

  /// A video named as a plain path, spaces and all (macOS's own default's folder spells it so), is found.
  func testAVideoNamedByAPlainPathWithSpaces() {
    let video = MaxGlassDesktop.defaultAerialVideo
    XCTAssertTrue(video.contains(" "))
    let desktop = entry("default", config: ["SystemWallpaperURL": video])
    XCTAssertEqual(resolve(desktop, mac: mac(existing: [video])), .aerial(URL(fileURLWithPath: video), name: "Golden Gate"))
    let url = entry("default", config: ["SystemWallpaperURL": URL(fileURLWithPath: video).absoluteString])
    XCTAssertEqual(resolve(url, mac: mac(existing: [video])), .aerial(URL(fileURLWithPath: video), name: "Golden Gate"))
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

  /// macOS 26 has no video beside its stock still: its default is the Tahoe Day Aerial, found by its asset id; never on
  /// another macOS, and live glass while it isn't downloaded.
  func testABareDefaultOnMacOS26IsTahoeDay() {
    let video = "\(userVideos)/\(MaxGlassDesktop.tahoeDefaultAerial).mov"
    var m = mac(existing: [video])
    m.stockTarget = "/System/Library/Wallpapers/.default/DefaultAerial.heic"
    m.system = 26
    XCTAssertEqual(resolve(entry("default"), mac: m), .aerial(URL(fileURLWithPath: video), name: "Tahoe Day"))
    m.system = 27
    XCTAssertEqual(resolve(entry("default"), mac: m), .unreadable("default"), "macOS 27's default is Golden Gate, never Tahoe")
    var missing = mac()
    missing.stockTarget = m.stockTarget
    missing.system = 26
    XCTAssertEqual(resolve(entry("default"), mac: missing), .unreadable("default"))
  }

  /// A downloadable macOS picture chosen but never downloaded (The Cliffs on a macOS 26 Mac, 2026-12-03): the settings
  /// and `NSWorkspace` both name its missing file, and macOS draws its default Aerial instead, so Dew does too. Once it
  /// lands it's the picture; a missing picture of the user's own stays live (what macOS shows then isn't proven).
  func testAPictureNotDownloadedIsMacOSsDefault() {
    let video = "\(userVideos)/\(MaxGlassDesktop.tahoeDefaultAerial).mov"
    let cliffs = URL(fileURLWithPath: "\(MaxGlassDesktop.downloadablePictures)/The Cliffs.heic")
    let desktop = entry("com.apple.wallpaper.choice.image", config: ["type": "imageFile", "url": ["relative": cliffs.absoluteString]],
                        options: ["values": ["color": [:]]])
    var m = mac(existing: [video], images: 0)
    m.stockTarget = "/System/Library/Wallpapers/.default/DefaultAerial.heic"
    m.system = 26
    let tahoe = MaxGlassDesktop.Source.aerial(URL(fileURLWithPath: video), name: "Tahoe Day")
    XCTAssertEqual(resolve(desktop, workspace: cliffs, mac: m), tahoe)
    XCTAssertEqual(resolve(desktop, workspace: nil, mac: m), tahoe, "the settings alone (a Space not showing) agree")
    let mine = URL(fileURLWithPath: "/Users/someone/Pictures/Mine.heic")
    var newer = m
    newer.fileExists = { $0 == video || $0 == mine.path }
    newer.imageCount = { $0.standardizedFileURL.path == mine.path ? 1 : 0 }
    XCTAssertEqual(resolve(entry("com.apple.wallpaper.choice.image", config: ["type": "imageFile", "url": ["relative": mine.absoluteString]]),
                           workspace: cliffs, mac: newer), .unreadable("the system shows The Cliffs.heic"),
                   "settings naming another picture disagree with the default macOS draws")
    var noDefault = mac(images: 0)
    noDefault.stockTarget = m.stockTarget
    noDefault.system = 26
    XCTAssertEqual(resolve(desktop, workspace: cliffs, mac: noDefault), .unreadable("picture not downloaded The Cliffs.heic"))
    XCTAssertEqual(MaxGlassDesktop.Source.unreadable("picture not downloaded The Cliffs.heic").brief,
                   "your desktop picture isn't downloaded, and Dew can't find the default macOS shows instead")
    var landed = mac(existing: [video, cliffs.path], images: 1)
    landed.stockTarget = m.stockTarget
    landed.system = 26
    XCTAssertEqual(resolve(desktop, workspace: cliffs, mac: landed), .file(cliffs))
    let own = URL(fileURLWithPath: "/Users/someone/Pictures/Gone.heic")
    let ownDesktop = entry("com.apple.wallpaper.choice.image", config: ["type": "imageFile", "url": ["relative": own.absoluteString]])
    guard case .unreadable = resolve(ownDesktop, workspace: own, mac: m) else {
      return XCTFail("a missing picture of the user's own is never drawn as the default")
    }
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
    XCTAssertEqual(MaxGlassDesktop.Source.image(sonoma, index: 0, look: "as set").brief, "Sonoma", "plain words in the toast")
    XCTAssertEqual(MaxGlassDesktop.Source.image(sonoma, index: 1, look: "dark").brief, "Sonoma, dark")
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

  /// A look set the way the settings file writes its other choices, a Swift-encoded enum (`{automatic: {}}`, as its
  /// colors' `systemColor: {electricBlue: {}}`), at any depth. Options set but with no look word, or with
  /// two, are never read as "no look set": live glass.
  func testALookWrittenAsAKeyedEnumIsRead() {
    let info = MaxGlassDesktop.Dynamic(light: 0, dark: 1)
    let keyed = picture(options: ["values": ["appearance": ["automatic": [String: Any]()]]])
    XCTAssertEqual(resolve(keyed, mac: mac(images: 2, dynamic: info, dark: true)), .image(sonoma, index: 1, look: "dark"),
                   "Automatic on a dark Mac: the dark image, not the primary one")
    XCTAssertEqual(resolve(keyed, mac: mac(images: 2, dynamic: info)), .image(sonoma, index: 0, look: "light"))
    let wrapped = picture(options: ["values": ["appearance": ["value": ["dark": [String: Any]()]]]])
    XCTAssertEqual(resolve(wrapped, mac: mac(images: 2, dynamic: info)), .image(sonoma, index: 1, look: "dark"))
    for (why, options) in [("no look word", ["values": ["placement": ["fill": [String: Any]()]]]),
                           ("an unknown word", ["values": ["appearance": ["sunrise": [String: Any]()]]]),
                           ("two words", ["values": ["appearance": ["light": [String: Any](), "dark": [String: Any]()]]])] as [(String, [String: Any])] {
      XCTAssertEqual(resolve(picture(options: options), mac: mac(images: 2, dynamic: info, dark: true)),
                     .unreadable("picture look unreadable Sonoma.heic"), why)
    }
    XCTAssertEqual(MaxGlassDesktop.Source.unreadable("picture look unreadable Sonoma.heic").brief,
                   "Dew can't tell which look of your desktop picture macOS shows")
  }

  /// The options System Settings really writes for a picture (a test Mac's own entry, set 2026-11-13, dumped
  /// 2026-11-16): keyed dictionaries, the fill color as `values.color.color._0.color`, and no look. On a light/dark
  /// picture that's no proof of which image shows: live glass, never the primary image.
  func testRealSystemSettingsOptionsWithNoLookStayLive() {
    let info = MaxGlassDesktop.Dynamic(light: 0, dark: 1)
    let real: [String: Any] = ["values": ["color": ["color": ["_0": ["color": [
      "colorSpace": Data(), "components": [0.2549019607843137, 0.4117647058823529, 0.6666666666666666, 1.0]]]]]]]
    XCTAssertEqual(resolve(picture(options: real), mac: mac(images: 2, dynamic: info, dark: true)),
                   .unreadable("picture look unreadable Sonoma.heic"))
    XCTAssertEqual(resolve(picture(options: real), mac: mac(images: 1)), .file(sonoma), "a still picture is unaffected")
  }

  /// Through the day, a picture that also follows the sun follows the sun where Location Services are on: never the
  /// clock's image.
  func testADynamicPictureWithSunAndTimesFallsBack() {
    let info = MaxGlassDesktop.Dynamic(light: 3, dark: 9, times: [0.25, 0.75], timeImages: [2, 7], solar: true)
    XCTAssertEqual(resolve(picture(options: ["values": ["appearance": "dynamic"]]), mac: mac(images: 16, dynamic: info)),
                   .unreadable("dynamic picture Sonoma.heic follows the sun"))
    XCTAssertEqual(resolve(picture(), mac: mac(images: 16, dynamic: info)), .unreadable("dynamic picture Sonoma.heic follows the sun"))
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

  /// Each Space keeps its own desktop: the Golden Gate Aerial on one, a color on another.
  func testEachSpaceReadsItsOwnDesktop() {
    let other = "015891A8-EC9D-4A5D-9C2F-000000000002"
    let video = "\(userVideos)/\(sunset.id).mov", swatch = "\(MaxGlassDesktop.solidColors)/Electric Blue.png"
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

  /// What a window shows while its new picture is made: never another desktop's picture. A new look of the same
  /// desktop keeps the old one up; anything else (a first show, a desktop change, the same file laid out otherwise,
  /// another screen) waits behind the stand-in, the window opaque throughout.
  @MainActor func testADesktopChangeNeverShowsTheOldSpacesPicture() {
    typealias Change = MaxGlassWallpaper.DesktopChange
    let moved = Change(inLayer: "aerial A", wanted: "color Electric Blue", sameScreen: true, firstShow: false, visible: true)
    XCTAssertEqual(moved, .init(meanwhile: .standIn, waits: false), "no stale picture, no live glass, no main-thread wait")
    let look = Change(inLayer: "aerial A", wanted: "aerial A", sameScreen: true, firstShow: false, visible: true)
    XCTAssertEqual(look, .init(meanwhile: .old, waits: false))
    let fromNothing = Change(inLayer: nil, wanted: "aerial A", sameScreen: true, firstShow: false, visible: true)
    XCTAssertEqual(fromNothing, .init(meanwhile: .standIn, waits: false))
    let first = Change(inLayer: nil, wanted: "aerial A", sameScreen: false, firstShow: true, visible: true)
    XCTAssertEqual(first, .init(meanwhile: .standIn, waits: true))
    let otherScreen = Change(inLayer: "aerial A", wanted: "aerial A", sameScreen: false, firstShow: false, visible: true)
    XCTAssertEqual(otherScreen.meanwhile, .standIn, "never another screen's picture")
    // The same file laid out otherwise is another desktop: no stale layout kept up.
    let fit = MaxGlassDesktop.Reading(source: .file(sonoma), placement: MaxGlassDesktop.Placement(
      scaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, clips: false, surround: [0, 0, 0, 1]))
    let fill = MaxGlassDesktop.Reading(source: .file(sonoma), placement: .fill)
    XCTAssertNotEqual(fit.desktop, fill.desktop)
    XCTAssertEqual(Change(inLayer: fit.desktop, wanted: fill.desktop, sameScreen: true, firstShow: false, visible: true).meanwhile,
                   .standIn)
    // An Aerial or a color isn't placed: its desktop doesn't depend on the placement read.
    XCTAssertEqual(MaxGlassDesktop.Reading(source: .color(red: 0, green: 0, blue: 1), placement: nil).desktop,
                   MaxGlassDesktop.Reading(source: .color(red: 0, green: 0, blue: 1), placement: .fill).desktop)
  }

  /// A desktop being drawn is still the desktop-picture backdrop: its line says stand-in, the window stays
  /// opaque (no flip to live glass and back) and a strict measured run isn't voided by it.
  @MainActor func testADesktopBeingDrawnStaysOpaqueAndIsNoStrictVoid() {
    let source = MaxGlassDesktop.Source.aerial(URL(fileURLWithPath: MaxGlassDesktop.defaultAerialVideo), name: "Golden Gate")
    let drawing = MaxGlassWallpaper.line(drawable: true, standsIn: true, source: source, from: " space=main")
    XCTAssertEqual(drawing.shows, "wallpaper")
    XCTAssertTrue(drawing.why.hasPrefix("stand-in until drawn: aerial Golden Gate"), drawing.why)
    XCTAssertEqual(drawing.brief, "the Golden Gate Aerial")
    XCTAssertTrue(MaxGlassWallpaper.backed(shows: drawing.shows), "the window stays opaque")
    XCTAssertFalse(MaxGlassWallpaper.voids(shows: drawing.shows, asked: .wallpaper), "no strict void for a picture being drawn")
    let landed = MaxGlassWallpaper.line(drawable: true, standsIn: false, source: source, from: "")
    XCTAssertEqual(landed.why, "\(source)")
    XCTAssertTrue(MaxGlassWallpaper.backed(shows: landed.shows))
    // Only a desktop that can't be drawn at all goes live (and voids a strict run).
    let undrawable = MaxGlassWallpaper.line(drawable: false, standsIn: false, source: .unreadable("shuffle"), from: "")
    XCTAssertEqual(undrawable.shows, "live")
    XCTAssertFalse(MaxGlassWallpaper.backed(shows: undrawable.shows))
    XCTAssertTrue(MaxGlassWallpaper.voids(shows: undrawable.shows, asked: .wallpaper))
  }

  /// A first show blocks the main thread only on screen, and only for a glaze under way before it asked (the launch's
  /// prewarm): never while hidden (the refresh before the theme's look, in the Mac's), never for a glaze it starts
  /// itself.
  @MainActor func testAFirstShowWaitsOnlyOnScreenForAGlazeAlreadyUnderWay() {
    typealias Change = MaxGlassWallpaper.DesktopChange
    XCTAssertFalse(Change(inLayer: nil, wanted: "aerial A", sameScreen: false, firstShow: true, visible: false).waits,
                   "hidden: no wait")
    XCTAssertTrue(Change(inLayer: nil, wanted: "aerial A", sameScreen: false, firstShow: true, visible: true).waits)
    XCTAssertFalse(Change(inLayer: nil, wanted: "aerial A", sameScreen: false, firstShow: false, visible: true).waits)
    XCTAssertEqual(MaxGlassWallpaper.budget(0.5, underWay: false), 0, "a glaze started now isn't waited for")
    XCTAssertEqual(MaxGlassWallpaper.budget(0.5, underWay: true), 0.5)
    XCTAssertEqual(MaxGlassWallpaper.budget(0.2, underWay: true), 0.2, "only what's left of the first show's budget")
  }

  /// A time-of-day picture's next image is known ahead, so it can be glazed before its time.
  func testATimeOfDayPicturesNextImageIsKnownAhead() {
    let info = MaxGlassDesktop.Dynamic(times: [0.25, 0.75], timeImages: [2, 7])
    let noon = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date(timeIntervalSince1970: 1_794_800_000))!
    XCTAssertEqual(MaxGlassDesktop.nextImage(.image(sonoma, index: 2, look: "from 06:00"), after: noon, dynamic: { _ in info }),
                   .image(sonoma, index: 7, look: "from 18:00"))
    XCTAssertNil(MaxGlassDesktop.nextImage(.image(sonoma, index: 1, look: "dark"), after: noon, dynamic: { _ in info }))
    XCTAssertNil(MaxGlassDesktop.nextImage(.file(sonoma), after: noon, dynamic: { _ in info }))
  }

  /// A Space not showing keeps the desktop seen there while the settings file says the same for it: a build
  /// Mac's stale "default" entry (newer than the Mac Blue that shows) never turns a hidden window to Golden Gate. A Space
  /// never seen gets the file's choice only while the file agreed with the system at the showing Space.
  func testAHiddenSpaceKeepsWhatWasSeenOverAStaleEntry() {
    let macBlue = MaxGlassDesktop.Source.file(URL(fileURLWithPath: "/System/Library/Desktop Pictures/Mac Blue.heic"))
    let goldenGate = MaxGlassDesktop.Source.aerial(URL(fileURLWithPath: MaxGlassDesktop.defaultAerialVideo), name: "Golden Gate")
    let other = "015891A8-EC9D-4A5D-9C2F-000000000002"
    var memo = MaxGlassDesktop.SpaceMemo()
    // Showing: the system names Mac Blue, the file's newest entry says default (Golden Gate).
    memo.showing(display: display, space: space, source: macBlue, storeOnly: goldenGate, placement: .fill)
    // Switched away, then back: Mac Blue all along.
    let away = memo.hidden(display: display, space: space, storeOnly: goldenGate, storePlacement: .fill)
    XCTAssertEqual(away.0, macBlue)
    XCTAssertEqual(away.1, .fill)
    XCTAssertTrue(away.2)
    // Another Space never seen, while the file is known to be behind: live glass, never its entry.
    XCTAssertEqual(memo.hidden(display: display, space: other, storeOnly: goldenGate, storePlacement: nil).0,
                   .unreadable("another Space, not seen yet; the settings were behind"))
    // The hidden Space's own entry changed since: not what was seen any more, and the file can't be trusted.
    let color = MaxGlassDesktop.Source.color(red: 0, green: 0, blue: 1)
    if case .unreadable = memo.hidden(display: display, space: space, storeOnly: color, storePlacement: nil).0 {} else {
      XCTFail("a changed entry on a Mac whose file is behind is never trusted")
    }
    // Where the file agrees with the system, a Space never seen gets its entry.
    memo.showing(display: display, space: space, source: goldenGate, storeOnly: goldenGate, placement: .fill)
    XCTAssertEqual(memo.hidden(display: display, space: other, storeOnly: color, storePlacement: nil).0, color)
    // A Space gone is forgotten.
    memo.keep(display: display, spaces: [other])
    XCTAssertFalse(memo.hidden(display: display, space: space, storeOnly: goldenGate, storePlacement: nil).2)
  }

  /// A solid color set as a picture file (System Events, a script: an image choice naming a Solid Colors file in its
  /// configuration, its file list empty) reads as the same swatch from the settings file alone as with the file the
  /// system names. So the file isn't taken to be behind, and a Space not seen yet shows that color, not live glass.
  func testASolidColorSetAsAPictureFileReadsTheSameEitherWay() {
    let gray = "\(MaxGlassDesktop.solidColors)/Space Gray.png"
    let picture = entry("com.apple.wallpaper.choice.image",
                        config: ["type": "imageFile", "url": ["relative": URL(fileURLWithPath: gray).absoluteString]])
    let store: [String: Any] = ["AllSpacesAndDisplays": picture, "SystemDefault": picture]
    let m = mac(existing: [gray])
    let named = MaxGlassDesktop.resolve(store: store, display: display, space: space,
                                        workspaceURL: URL(fileURLWithPath: gray), mac: m)
    let storeOnly = MaxGlassDesktop.resolve(store: store, display: display, space: space, workspaceURL: nil, mac: m)
    XCTAssertEqual(named, .swatch(URL(fileURLWithPath: gray)))
    XCTAssertEqual(storeOnly, named, "the settings file alone reads the same desktop the system names")
    var memo = MaxGlassDesktop.SpaceMemo()
    memo.showing(display: display, space: space, source: named, storeOnly: storeOnly, placement: .fill)
    let other = "015891A8-EC9D-4A5D-9C2F-000000000002"
    XCTAssertEqual(memo.hidden(display: display, space: other, storeOnly: storeOnly, storePlacement: .fill).0,
                   .swatch(URL(fileURLWithPath: gray)), "a Space not seen yet reads Space Gray")
  }

  /// A hidden Space's entry changed under the same picture (Fit → Fill for the same file, or another entry now naming the
  /// same desktop): what was seen there isn't kept, so the picture is laid out again by the file's placement, or is
  /// live while that's unknown; never the old layout. A re-dated entry alone changes nothing.
  func testAPlacementOnlyChangeOnAHiddenSpaceIsNotTheOldLayout() {
    let file = "/System/Library/Desktop Pictures/Mac Purple.heic"
    func store(options: [String: Any]?, lastSet: Date? = nil, level: String = "Default") -> [String: Any] {
      var desktop = entry("com.apple.wallpaper.choice.image", options: options,
                          files: [["relative": URL(fileURLWithPath: file).absoluteString]])
      if let lastSet, var part = desktop["Desktop"] as? [String: Any] { part["LastSet"] = lastSet; desktop["Desktop"] = part }
      return level == "Default" ? ["Spaces": [space: ["Default": desktop]]] : ["Displays": [display: desktop]]
    }
    let fitOptions: [String: Any] = ["values": ["placement": ["fit": [String: Any]()]]]
    let fitStore = store(options: fitOptions), fillStore = store(options: nil)
    let fitStamp = MaxGlassDesktop.entryStamp(store: fitStore, display: display, space: space)
    let fillStamp = MaxGlassDesktop.entryStamp(store: fillStore, display: display, space: space)
    XCTAssertNotNil(fitStamp)
    XCTAssertNotEqual(fitStamp, fillStamp, "a placement-only change is another entry")
    XCTAssertEqual(MaxGlassDesktop.entryStamp(store: store(options: fitOptions, lastSet: Date(timeIntervalSince1970: 1)),
                                              display: display, space: space),
                   MaxGlassDesktop.entryStamp(store: store(options: fitOptions, lastSet: Date(timeIntervalSince1970: 2)),
                                              display: display, space: space),
                   "re-dated by the wallpaper agent: the same entry")
    XCTAssertNotEqual(MaxGlassDesktop.entryStamp(store: store(options: nil, level: "Displays"), display: display, space: space),
                      fillStamp, "another setting now naming the same desktop")

    let purple = MaxGlassDesktop.Source.file(URL(fileURLWithPath: file))
    let fit = MaxGlassDesktop.Placement(scaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, clips: false,
                                        surround: [0, 0, 0, 1])
    var memo = MaxGlassDesktop.SpaceMemo()
    memo.showing(display: display, space: space, source: purple, storeOnly: purple, placement: fit, entry: fitStamp)
    // Unchanged while hidden: as seen, Fit.
    let same = memo.hidden(display: display, space: space, storeOnly: purple, storePlacement: nil, entry: fitStamp)
    XCTAssertEqual(same.1, fit)
    XCTAssertTrue(same.2)
    // Fill applied to the same picture while the Space is hidden: the file's Fill, not the Fit seen.
    let refilled = memo.hidden(display: display, space: space, storeOnly: purple,
                               storePlacement: MaxGlassDesktop.placementByStore(store: fillStore, display: display, space: space),
                               entry: fillStamp)
    XCTAssertEqual(refilled.0, purple)
    XCTAssertEqual(refilled.1, .fill)
    XCTAssertFalse(refilled.2)
    // Changed to options it can't read (Center, Tile…): placement unknown, so live glass, never the old layout.
    let other = MaxGlassDesktop.entryStamp(store: store(options: ["values": ["placement": ["center": [String: Any]()]]]),
                                           display: display, space: space)
    XCTAssertNotEqual(other, fitStamp)
    XCTAssertNil(memo.hidden(display: display, space: space, storeOnly: purple, storePlacement: nil, entry: other).1)
  }

  /// The color around a Fit or Center picture keeps a Display P3 color sRGB can't hold: extended sRGB,
  /// components past 0…1, not clamped.
  @MainActor func testTheSurroundColorIsNotClampedToSRGB() {
    let p3Green = NSColor(displayP3Red: 0, green: 1, blue: 0, alpha: 1)
    let placement = MaxGlassDesktop.Placement([.imageScaling: NSNumber(value: NSImageScaling.scaleProportionallyUpOrDown.rawValue),
                                               .allowClipping: NSNumber(value: false), .fillColor: p3Green])
    guard let around = placement.surround else { return XCTFail("Fit with no clipping keeps its surround") }
    XCTAssertLessThan(around[0], -0.01, "red past 0: P3 green outside sRGB, kept")
    // As drawn: filled as `layOut` fills a Display P3 screen's canvas, it's P3 green, not the clamped sRGB
    // green (about 117, 251, 75 in P3).
    let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    let pixel = drawn(MaxGlassWallpaper.surroundColor(around, in: p3), in: p3)
    XCTAssertLessThanOrEqual(pixel[0], 2, "red ≈ 0: \(pixel)")
    XCTAssertGreaterThanOrEqual(pixel[1], 253, "green ≈ 1: \(pixel)")
    XCTAssertLessThanOrEqual(pixel[2], 2, "blue ≈ 0: \(pixel)")
    // No surround: black.
    XCTAssertEqual(drawn(MaxGlassWallpaper.surroundColor(nil, in: p3), in: p3), [0, 0, 0, 255])
  }

  /// `color` filled into a 1×1 8-bit canvas in `space`, as `MaxGlassWallpaper.layOut` fills the screen's canvas: RGBA.
  private func drawn(_ color: CGColor, in space: CGColorSpace) -> [UInt8] {
    guard let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
          let image = { ctx.setFillColor(color); ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1)); return ctx.makeImage() }(),
          let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return [] }
    return (0..<4).map { bytes[$0] }
  }

  /// A picture being drawn stands in with the frame's own fill, opaque, in the window's look: the frame's glass
  /// composites that fill (65 % light, 85 % dark) over it, so the window shows exactly its solid frame, never AppKit's
  /// window gray under a colored frame. A gradient frame stands in with its stops' mean.
  @MainActor func testTheStandInIsTheFramesOwnFillOpaque() {
    let lightFrame = NSColor(srgbRed: 0.95, green: 0.80, blue: 0.70, alpha: 1)
    let darkFrame = NSColor(srgbRed: 0.10, green: 0.15, blue: 0.30, alpha: 1)
    let frame = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkFrame : lightFrame }
    let fill = MaxGlassWallpaper.FrameFill(background: frame, gradient: nil)
    func standIn(_ name: NSAppearance.Name, _ fill: MaxGlassWallpaper.FrameFill) -> [CGFloat] {
      var color: CGColor?
      NSAppearance(named: name)!.performAsCurrentDrawingAppearance { color = MaxGlassWallpaper.standInFill(fill) }
      let srgb = CGColorSpace(name: CGColorSpace.extendedSRGB)!
      return color?.converted(to: srgb, intent: .defaultIntent, options: nil)?.components ?? []
    }
    for (name, want, dark) in [(NSAppearance.Name.aqua, lightFrame, false), (.darkAqua, darkFrame, true)] {
      let got = standIn(name, fill)
      XCTAssertEqual(got.count, 4)
      XCTAssertEqual(got[3], 1, "drawn opaque")
      XCTAssertEqual(Double(got[0]), Double(want.redComponent), accuracy: 0.002)
      XCTAssertEqual(Double(got[1]), Double(want.greenComponent), accuracy: 0.002)
      XCTAssertEqual(Double(got[2]), Double(want.blueComponent), accuracy: 0.002)
      // The frame's fill over it, at the glass's opacity for that look: the solid frame color, unchanged.
      let a = Palette.glassFillOpacity(dark: dark)
      XCTAssertEqual(a * Double(want.redComponent) + (1 - a) * Double(got[0]), Double(want.redComponent), accuracy: 0.002)
      let gray = NSColor.windowBackgroundColor
      var grayRed: CGFloat = -1
      NSAppearance(named: name)!.performAsCurrentDrawingAppearance { grayRed = gray.usingColorSpace(.extendedSRGB)?.redComponent ?? -1 }
      XCTAssertNotEqual(Double(got[0]), Double(grayRed), accuracy: 0.01, "not AppKit's window gray")
    }
    // A Custom theme's gradient: the mean of its stops, opaque.
    let top = NSColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 1), bottom = NSColor(srgbRed: 0.6, green: 0.2, blue: 0.0, alpha: 1)
    let gradient = standIn(.aqua, MaxGlassWallpaper.FrameFill(background: frame, gradient: [top, bottom]))
    XCTAssertEqual(Double(gradient[0]), 0.4, accuracy: 0.002)
    XCTAssertEqual(Double(gradient[1]), 0.3, accuracy: 0.002)
    XCTAssertEqual(Double(gradient[2]), 0.3, accuracy: 0.002)
    XCTAssertEqual(gradient[3], 1)
  }

  /// The desktop's other look is glazed ahead in the glass look the window will really show after the Mac flips:
  /// the theme's own when it's fixed (Light, Dark, a page's color in Magic), the Mac's new one only when the theme
  /// follows the Mac.
  func testTheOtherLookIsGlazedInTheThemesLookNotTheMacs() {
    // A fixed Light theme on a light Mac: the window stays light after the Mac goes dark.
    XCTAssertFalse(MaxGlassWallpaper.lookAfterFlip(dark: false, macDark: false, followsMac: false))
    // A fixed Dark theme on a light Mac: stays dark.
    XCTAssertTrue(MaxGlassWallpaper.lookAfterFlip(dark: true, macDark: false, followsMac: false))
    // Following the Mac: the Mac's new look.
    XCTAssertTrue(MaxGlassWallpaper.lookAfterFlip(dark: false, macDark: false, followsMac: true))
    XCTAssertFalse(MaxGlassWallpaper.lookAfterFlip(dark: true, macDark: true, followsMac: true))
    // Not known yet: guessed from the window's look matching the Mac's.
    XCTAssertTrue(MaxGlassWallpaper.lookAfterFlip(dark: false, macDark: false, followsMac: nil))
    XCTAssertTrue(MaxGlassWallpaper.lookAfterFlip(dark: true, macDark: false, followsMac: nil))
  }

  /// The pictures kept scale with the screens: one screen's window can want 12 at once, so two screens'
  /// pictures glazed ahead don't push each other out.
  func testThePictureBookCapScalesWithScreens() {
    XCTAssertEqual(MaxGlassWallpaper.cap(screens: 1), 16)
    XCTAssertEqual(MaxGlassWallpaper.cap(screens: 2), 24)
    XCTAssertEqual(MaxGlassWallpaper.cap(screens: 3), 36)
  }

  /// A Space not showing lays a picture out by its own placement: as seen there, Fill when its entry sets no options
  /// (what the test Mac draws), else unknown, and an unknown placement is never borrowed from the Space showing.
  /// An Aerial or a color doesn't depend on it.
  func testAHiddenSpacesPlacementIsItsOwnOrUnknown() {
    let bare = ["Spaces": [space: ["Default": entry("com.apple.wallpaper.choice.image", config: ["type": "imageFile"])]]] as [String: Any]
    XCTAssertEqual(MaxGlassDesktop.placementByStore(store: bare, display: display, space: space), .fill)
    let set = ["Spaces": [space: ["Default": entry("com.apple.wallpaper.choice.image", config: ["type": "imageFile"],
                                                   options: ["values": ["placement": ["fit": [String: Any]()]]])]]] as [String: Any]
    XCTAssertNil(MaxGlassDesktop.placementByStore(store: set, display: display, space: space))
    XCTAssertTrue(MaxGlassDesktop.Source.file(sonoma).placed)
    XCTAssertFalse(MaxGlassDesktop.Source.aerial(sonoma, name: "x").placed)
    XCTAssertFalse(MaxGlassDesktop.Source.color(red: 0, green: 0, blue: 0).placed)
    // The fill color counts only where the picture may not cover the screen.
    XCTAssertEqual(MaxGlassDesktop.Placement(scaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, clips: true,
                                             surround: [1, 0, 0, 1]), .fill)
    XCTAssertEqual(MaxGlassDesktop.Placement(scaling: NSImageScaling.scaleProportionallyUpOrDown.rawValue, clips: false,
                                             surround: [1, 0, 0, 1]).surround, [1, 0, 0, 1])
    XCTAssertEqual(MaxGlassDesktop.Source.unreadable("placement unknown: picture /x.heic").brief,
                   "Dew can't tell how this Space lays out its picture")
  }

  // MARK: The first frame

  /// An Aerial's still is its video's frame 0, decoded off the main thread, scaled down to what's asked.
  func testTheFirstFrameIsFrameZero() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("first-frame-\(UUID().uuidString).mov")
    defer { try? FileManager.default.removeItem(at: url) }
    try Self.writeVideo(url, colors: [(1, 0, 0), (0, 0, 1)], size: CGSize(width: 256, height: 144))
    let done = expectation(description: "decoded")
    let result = Box()
    DispatchQueue.global(qos: .userInitiated).async {
      result.image = MaxGlassWallpaper.firstFrame(url, maximumSize: CGSize(width: 128, height: 128))
      result.missing = MaxGlassWallpaper.firstFrame(url.appendingPathExtension("gone"), timeout: 2) != nil
      done.fulfill()
    }
    wait(for: [done], timeout: 20)
    let image = try XCTUnwrap(result.image, "frame 0 decoded")
    XCTAssertLessThanOrEqual(max(image.width, image.height), 128, "no bigger than asked")
    let (r, g, b) = try XCTUnwrap(Self.center(image))
    XCTAssertGreaterThan(r, 0.7, "frame 0 is the red one, not frame 1 (blue)")
    XCTAssertLessThan(b, 0.3)
    XCTAssertLessThan(g, 0.3)
    XCTAssertFalse(result.missing, "a missing file fails, it never hangs")
  }

  private final class Box: @unchecked Sendable { var image: CGImage?; var missing = false }

  private static func center(_ image: CGImage) -> (Double, Double, Double)? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let w = CGFloat(image.width), h = CGFloat(image.height)
    ctx.draw(image, in: CGRect(x: -w / 2 + 0.5, y: -h / 2 + 0.5, width: w, height: h))
    guard let p = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    return (Double(p[0]) / 255, Double(p[1]) / 255, Double(p[2]) / 255)
  }

  /// A short H.264 video, one solid color per frame at 10 fps.
  private static func writeVideo(_ url: URL, colors: [(Double, Double, Double)], size: CGSize) throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
      AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height)])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height)])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for (i, (r, g, b)) in colors.enumerated() {
      while !input.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA,
                          [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &buffer)
      let pixels = try XCTUnwrap(buffer)
      CVPixelBufferLockBaseAddress(pixels, [])
      let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
      let row = CVPixelBufferGetBytesPerRow(pixels)
      for y in 0..<Int(size.height) {
        for x in 0..<Int(size.width) {
          let o = y * row + x * 4
          base[o] = UInt8(b * 255); base[o + 1] = UInt8(g * 255); base[o + 2] = UInt8(r * 255); base[o + 3] = 255
        }
      }
      CVPixelBufferUnlockBaseAddress(pixels, [])
      XCTAssertTrue(adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: 10)))
    }
    input.markAsFinished()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    XCTAssertEqual(finished.wait(timeout: .now() + 15), .success)
    XCTAssertEqual(writer.status, .completed, writer.error.map { "\($0)" } ?? "")
  }

  // MARK: The toast (the lab's: GLASS=lab)

  #if DEW_MAX_GLASS_LAB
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
    XCTAssertEqual(fallback("default").detail, "Because your desktop is macOS's default, and Dew can't find its video")
    XCTAssertEqual(fallback("com.apple.wallpaper.choice.aerials").detail, "Because your desktop is an Aerial Dew can't find")
    XCTAssertEqual(fallback("another Space, not seen yet; the settings were behind").detail,
                   "Because Dew hasn't seen this Space's desktop yet")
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
  #endif
}
