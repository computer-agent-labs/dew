import XCTest
@testable import DewCore

/// A workspace's own colours against the app's theme (`WorkspaceTheme`): which look a window shows, with whose light or
/// dark, and what's saved.
final class WorkspaceThemeTests: XCTestCase {
  private let dusk = CustomTheme.default.taking(CustomTheme.gradientPresets[4])
  private let mandarin = CustomTheme.default

  func testAWorkspacesColoursShowOverEveryAppThemeWithTheAppsLightOrDark() {
    var personalDark = mandarin
    personalDark.appearance = .dark
    let rows: [(ColorSchemeSetting, CustomTheme, CustomTheme.Appearance)] = [
      (.magic, mandarin, .auto), (.system, mandarin, .auto), (.light, mandarin, .light), (.dark, mandarin, .dark),
      (.custom, mandarin, .auto), (.custom, personalDark, .dark),
    ]
    for (setting, appTheme, appearance) in rows {
      let shown = WorkspaceTheme.effective(app: setting, appTheme: appTheme, workspace: dusk)
      XCTAssertEqual(shown.setting, .custom, "\(setting)")
      XCTAssertEqual(shown.customTheme.dots, dusk.dots, "\(setting): the workspace's colours")
      XCTAssertEqual(shown.customTheme.appearance, appearance, "\(setting): the app's light or dark")
    }
  }

  func testWithoutColoursOfItsOwnAWindowShowsExactlyTheAppsTheme() {
    for setting in ColorSchemeSetting.allCases {
      XCTAssertEqual(WorkspaceTheme.effective(app: setting, appTheme: mandarin, workspace: nil),
                     .init(setting: setting, customTheme: mandarin), "\(setting)")
    }
  }

  func testTheRaccoonsNightAndTheAppsOpenPickerWinOverAWorkspacesColours() {
    XCTAssertEqual(WorkspaceTheme.effective(app: .magic, appTheme: mandarin, workspace: dusk, raccoonNight: true),
                   .init(setting: .dark, customTheme: mandarin))
    XCTAssertEqual(WorkspaceTheme.effective(app: .custom, appTheme: mandarin, workspace: dusk, previewsApp: true),
                   .init(setting: .custom, customTheme: mandarin), "the app's picker previews the default")
  }

  func testAStoredLightOrDarkIsShownWithTheAppsAndKeptThroughAnEdit() {
    var later = dusk
    later.appearance = .dark
    XCTAssertEqual(WorkspaceTheme.effective(app: .light, appTheme: mandarin, workspace: later).customTheme.appearance, .light)
    var seedFromDarkPersonal = mandarin
    seedFromDarkPersonal.appearance = .dark
    XCTAssertEqual(WorkspaceTheme.seed(from: seedFromDarkPersonal).appearance, .auto, "the app's light or dark isn't saved")
    XCTAssertEqual(WorkspaceTheme.saved(seedFromDarkPersonal, over: nil).appearance, .auto)
    XCTAssertEqual(WorkspaceTheme.saved(mandarin, over: later).appearance, .dark, "a later build's choice survives an edit here")
  }
}
