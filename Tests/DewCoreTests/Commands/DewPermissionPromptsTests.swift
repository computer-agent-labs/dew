import XCTest
@testable import DewCore

/// A page's permission questions from `dew`: turned down or put to the person, never allowed.
final class DewPermissionPromptsTests: XCTestCase {
  func testNoVerbAllowsAPermission() {
    for verb in ["accept", "allow", "ok", "yes", "button", "ALLOW", "Accept"] {
      XCTAssertEqual(DewPermissionPrompts.ruling(for: verb), .personOnly, verb)
    }
    for title in ["Allow", "Always allow", "OK", ""] {
      XCTAssertEqual(DewPermissionPrompts.ruling(for: "button", button: title), .personOnly, title)
    }
  }

  func testTheQuestionsOwnTurnDownButtonDenies() {
    for title in ["Don't allow", "Don’t allow", "not now", "Not Now "] {
      XCTAssertEqual(DewPermissionPrompts.ruling(for: "button", button: title), .deny, title)
    }
  }

  func testTheAdviceNamesTheAskingPage() {
    XCTAssertEqual(DewPermissionPrompts.note(wants: "your camera", tab: "1a2b3c4d"),
                   "the page wants your camera: dew dialog ask --tab 1a2b3c4d puts it to the person, dew dialog deny --tab 1a2b3c4d turns it down")
    XCTAssertTrue(DewPermissionPrompts.personOnlyMessage(wants: "your camera", tab: "1a2b3c4d").contains("dew dialog ask --tab 1a2b3c4d puts it to them"))
    XCTAssertTrue(DewPermissionPrompts.questionOpenMessage(wants: "your camera", tab: "1a2b3c4d").contains("dew dialog deny --tab 1a2b3c4d"))
  }

  func testTurningDownAndAskingAreTheAgentsAnswers() {
    for verb in ["dismiss", "deny", "cancel", "no", "Deny"] {
      XCTAssertEqual(DewPermissionPrompts.ruling(for: verb), .deny, verb)
    }
    XCTAssertEqual(DewPermissionPrompts.ruling(for: "ask"), .ask)
    XCTAssertEqual(DewPermissionPrompts.ruling(for: "ask-human"), .ask)
    XCTAssertEqual(DewPermissionPrompts.ruling(for: nil), .show)
    // Anything else isn't taken for an answer.
    XCTAssertEqual(DewPermissionPrompts.ruling(for: "grant"), .unknown)
  }

  func testTheRefusalHasItsOwnExitStatusAndSaysWhatToDo() {
    XCTAssertEqual(DewPermissionPrompts.personOnlyCode, 15)
    let message = DewPermissionPrompts.personOnlyMessage(wants: "your camera")
    XCTAssertTrue(message.hasPrefix("only the person can allow this, in Dew (the page wants your camera)"), message)
    XCTAssertTrue(message.contains("dew dialog ask") && message.contains("dew dialog deny"), message)
  }

  func testWhatAPageWantsReadsAsThePersonWouldSayIt() {
    XCTAssertEqual(DewPermissionPrompts.wants(Set<MediaCaptureKind>([.camera])), "your camera")
    XCTAssertEqual(DewPermissionPrompts.wants(Set<MediaCaptureKind>([.microphone, .camera])), "your camera and microphone")
    XCTAssertEqual(DewPermissionPrompts.wants(Set<MediaCaptureKind>([.screenVideo, .screenAudio])), "to share your screen and its sound")
    XCTAssertEqual(DewPermissionPrompts.wants(Set<PermissionKind>([.notifications])), "to send notifications")
    XCTAssertEqual(DewPermissionPrompts.wants(Set<PermissionKind>([.geolocation])), "your location")
    XCTAssertEqual(DewPermissionPrompts.wants(Set<PermissionKind>([.notifications, .geolocation])), "your location and to send notifications")
    XCTAssertEqual(DewPermissionPrompts.wants(Set<PermissionKind>([.camera, .microphone, .geolocation])), "your camera, microphone and location")
    XCTAssertEqual(DewPermissionPrompts.wants(Set<PermissionKind>()), "a permission")
    XCTAssertEqual(DewPermissionPrompts.question(wants: "your camera"), "This page wants your camera")
  }

  func testThePersonsAnswerDecidesTheExitStatus() {
    XCTAssertEqual(DewPermissionPrompts.report(.allowed, wants: "your camera").code, 0)
    XCTAssertEqual(DewPermissionPrompts.report(.allowed, wants: "your camera").text, "the person allowed it (the page wanted your camera)")
    XCTAssertEqual(DewPermissionPrompts.report(.denied, wants: "your camera").code, 11)
    XCTAssertEqual(DewPermissionPrompts.report(.denied, wants: "your camera").text, "the person didn't allow it (the page wanted your camera)")
    XCTAssertEqual(DewPermissionPrompts.report(.closed, wants: "your camera").code, 11)
  }

  func testTheNoteSaysBothWaysOn() {
    let note = DewPermissionPrompts.note(wants: "to send notifications")
    XCTAssertEqual(note, "the page wants to send notifications: dew dialog ask puts it to the person, dew dialog deny turns it down")
  }
}
