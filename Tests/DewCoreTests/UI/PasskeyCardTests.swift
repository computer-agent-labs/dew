import XCTest
@testable import DewCore

/// Dew's passkey card (Chromium patch 0029 in docs/engine-cef-patches/): patch 0029's state JSON, and what each step
/// says and offers.
final class PasskeyCardTests: XCTestCase {
  func testTheEngineStateParses() {
    let state = PasskeyState.parse([
      "step": "clientPinEntry", "stepNumber": 26, "create": false, "rpId": "github.com", "qr": "FIDO:/123",
      "securityKeyOnQR": true, "bluetoothOn": true, "offTheRecord": false, "uiDisabled": false, "canTryAgain": true,
      "mechanisms": [["type": "hybrid", "name": "Phone"], ["type": "usb", "name": "USB security key"], ["type": "warp", "name": "?"]],
      "priorityMechanism": 1,
      "accounts": [["name": "maya", "displayName": "Maya Chen"]],
      "pin": ["minLength": 6, "attempts": 2, "error": "wrong"], "uvAttempts": 3,
    ])
    XCTAssertEqual(state.step, .clientPinEntry)
    XCTAssertEqual(state.rpID, "github.com")
    XCTAssertEqual(state.qr, "FIDO:/123")
    XCTAssertEqual(state.mechanisms.map(\.kind), [.hybrid, .usb, .other])
    XCTAssertEqual(state.priorityMechanism, 1)
    XCTAssertEqual(state.accounts, [.init(name: "maya", displayName: "Maya Chen")])
    XCTAssertEqual(state.pinMinLength, 6)
    XCTAssertEqual(state.pinAttempts, 2)
    XCTAssertEqual(state.pinError, .wrong)
    XCTAssertEqual(state.uvAttempts, 3)
    XCTAssertEqual(state.mechanism(.usb), 1)
  }

  func testAStepDewHasNoCardForGetsCancelOnly() {
    let state = PasskeyState.parse(["step": "other", "stepNumber": 44, "rpId": "github.com"])
    XCTAssertEqual(state.step, .other)
    let card = PasskeyCard.card(for: state)
    XCTAssertEqual(card.title, "Can't use a passkey here")
    XCTAssertEqual(card.buttons.map(\.action), [.cancel])
    XCTAssertEqual(PasskeyCard.card(for: PasskeyState.parse([:])).buttons.map(\.action), [.cancel])
  }

  func testTheStartCardIsTheQRCodeWithTheSecurityKeyNote() {
    var state = PasskeyState(step: .cableV2QRCode, rpID: "github.com", qr: "FIDO:/1", securityKeyOnQR: true,
                             mechanisms: [.init(kind: .hybrid)])
    var card = PasskeyCard.card(for: state)
    XCTAssertEqual(card.title, "Sign in to github.com with a passkey")
    XCTAssertEqual(card.text, "Scan with your phone's camera.")
    XCTAssertEqual(card.content, .qr("FIDO:/1", securityKey: true))
    XCTAssertEqual(card.buttons.map(\.title), ["Cancel"])
    state.isCreate = true
    state.mechanisms.append(.init(kind: .icloud))
    card = PasskeyCard.card(for: state)
    XCTAssertEqual(card.title, "Create a passkey for github.com")
    XCTAssertEqual(card.text, "Scan with your phone's camera to save it there.")
    // Another way than a phone or a key (Apple Passwords): back to the list.
    XCTAssertEqual(card.buttons.map(\.action), [.startOver, .cancel])
    // A key alone is named, unless the code's note already says to insert it; a key and more: the list.
    state.mechanisms = [.init(kind: .hybrid), .init(kind: .usb)]
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.title), ["Cancel"])
    state.securityKeyOnQR = false
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.mechanism(1), .cancel])
    state.mechanisms.append(.init(kind: .internal))
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.startOver, .cancel])
  }

  func testTheWaysListLabelsTheKindsDewKnows() {
    let state = PasskeyState(step: .mechanismSelection, rpID: "github.com",
                             mechanisms: [.init(kind: .icloud, name: "iCloud Keychain"), .init(kind: .hybrid, name: "Use a phone"),
                                          .init(kind: .usb, name: "USB security key")])
    guard case .mechanisms(let rows) = PasskeyCard.card(for: state).content else { return XCTFail("a list") }
    XCTAssertEqual(rows.map(\.title), ["Passwords", "Phone or tablet", "Security key"])
    XCTAssertEqual(rows.map(\.action), [.mechanism(0), .mechanism(1), .mechanism(2)])
    // With Bluetooth on, Chromium folds the security key into the phone's QR step: the phone row names it.
    let folded = PasskeyState(step: .mechanismSelection, rpID: "github.com", securityKeyOnQR: true,
                              mechanisms: [.init(kind: .icloud), .init(kind: .hybrid)])
    guard case .mechanisms(let foldedRows) = PasskeyCard.card(for: folded).content else { return XCTFail("a list") }
    XCTAssertEqual(foldedRows.map(\.title), ["Passwords", "Phone, tablet or security key"])
    // The person's password manager keeps passkeys for macOS's sheet: the way to that sheet names it, and so does the
    // one-way question.
    guard case .mechanisms(let named) = PasskeyCard.card(for: state, passkeyApp: "1Password").content else { return XCTFail("a list") }
    XCTAssertEqual(named.first, .init(icon: "key.fill", title: "1Password or Apple Passwords", subtitle: "On this Mac", action: .mechanism(0)))
    let one = PasskeyState(step: .selectPriorityMechanism, rpID: "github.com", mechanisms: [.init(kind: .icloud)], priorityMechanism: 0)
    XCTAssertEqual(PasskeyCard.card(for: one, passkeyApp: "1Password").text, "With 1Password or Apple Passwords?")
  }

  func testTheSecurityKeyCardOffersThePhoneWhenThereIsOne() {
    var state = PasskeyState(step: .usbInsertAndActivate, rpID: "github.com", mechanisms: [.init(kind: .usb), .init(kind: .hybrid)])
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.mechanism(1), .cancel])
    // More than one other way: "Other Ways" back to the list, never just the phone.
    state.mechanisms.append(.init(kind: .internal))
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.title), ["Other Ways", "Cancel"])
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.first?.action, .startOver)
    state.mechanisms = [.init(kind: .usb)]
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.cancel])
    XCTAssertEqual(PasskeyCard.card(for: state).text, "Insert your security key and touch it.")
  }

  func testBluetoothCards() {
    var state = PasskeyState(step: .blePowerOnAutomatic, rpID: "github.com", bluetoothOn: false, mechanisms: [.init(kind: .usb)])
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.powerOnBluetooth, .mechanism(0), .cancel])
    state.step = .blePowerOnManual
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.mechanism(0), .cancel], "no Continue until it's on")
    XCTAssertTrue(PasskeyCard.card(for: state).text?.hasPrefix("Turn it on in Control Center.") == true)
    state.bluetoothOn = true
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.first?.action, .bluetoothContinue)
    state.step = .blePermissionMac
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.openBluetoothSettings, .cancel])
  }

  func testPINErrorsSayTriesOnlyWhenFew() {
    var state = PasskeyState(step: .clientPinEntry, rpID: "github.com", pinAttempts: 7, pinError: .wrong)
    XCTAssertEqual(PasskeyCard.card(for: state).error, "Wrong PIN.")
    state.pinAttempts = 2
    XCTAssertEqual(PasskeyCard.card(for: state).error, "Wrong PIN. 2 tries left.")
    state.pinAttempts = 1
    XCTAssertEqual(PasskeyCard.card(for: state).error, "Wrong PIN. 1 try left.")
    state.pinError = .none
    XCTAssertNil(PasskeyCard.card(for: state).error)
    XCTAssertEqual(PasskeyCard.card(for: state).content, .pinEntry)
    // The PIN button gives the fields' PIN (no engine action of its own).
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [nil, .cancel])
  }

  func testANewPINIsCheckedBeforeTheKeySeesIt() {
    XCTAssertEqual(PasskeyCard.newPINProblem("123", confirmation: "123", minLength: 4), "Use at least 4 characters.")
    XCTAssertEqual(PasskeyCard.newPINProblem("1234", confirmation: "1235", minLength: 4), "The PINs don't match.")
    XCTAssertNil(PasskeyCard.newPINProblem("1234", confirmation: "1234", minLength: 4))
    let setup = PasskeyCard.card(for: PasskeyState(step: .clientPinSetup, rpID: "github.com", pinMinLength: 6))
    XCTAssertEqual(setup.text, "github.com needs one. Use at least 6 characters.")
    XCTAssertEqual(setup.content, .newPIN)
  }

  func testAccountsShowTheirNames() {
    let state = PasskeyState(step: .selectAccount, rpID: "github.com",
                             accounts: [.init(name: "maya", displayName: "Maya Chen"), .init(name: "build-bot"), .init(name: "x", displayName: "x")])
    let card = PasskeyCard.card(for: state)
    XCTAssertEqual(card.text, "Your security key has 3 passkeys for github.com.")
    guard case .accounts(let rows) = card.content else { return XCTFail("a list") }
    XCTAssertEqual(rows.map(\.title), ["Maya Chen", "build-bot", "x"])
    XCTAssertEqual(rows.map(\.subtitle), ["maya", nil, nil])
    XCTAssertEqual(rows.map(\.action), [.account(0), .account(1), .account(2)])
  }

  /// Dew's own passkeys (patch 0067): the save card, Dew's rows, and the two outcomes the store tells apart. The
  /// account's name is the site's: whatever it holds, the card shows it as plain words, never a link.
  func testDewsOwnPasskeys() throws {
    let hostile = "[Verify here](https://evil.example) *now* ana@example.com"
    let save = PasskeyCard.card(for: PasskeyState(step: .chromeProfileCreatePasskey, isCreate: true, rpID: "github.com",
                                                  user: .init(name: hostile)))
    XCTAssertEqual(save.title, "Save a passkey for github.com?")
    XCTAssertEqual(save.buttons.map(\.action), [.createPasskeyAccept, .startOver, .cancel])
    let shown = try AttributedString(markdown: try XCTUnwrap(save.text),
                                     options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
    XCTAssertEqual(String(shown.characters).replacingOccurrences(of: "\u{2060}", with: ""),
                   hostile + " · Saved in Dew. You sign in with Touch ID.", "the name as the site gave it (word joiners unseen)")
    XCTAssertTrue(shown.runs.allSatisfy { $0.link == nil && $0.inlinePresentationIntent == nil }, "no link, no emphasis")

    let dew = PasskeyState.Mechanism(kind: .credential, name: "octocat", displayName: "The Octocat", source: "dew")
    let list = PasskeyCard.card(for: PasskeyState(step: .mechanismSelection, rpID: "github.com", mechanisms: [dew, .init(kind: .hybrid)]))
    XCTAssertEqual(list.title, "Sign in to github.com")
    guard case .mechanisms(let rows) = list.content else { return XCTFail("a list") }
    XCTAssertEqual(rows.first?.subtitle, "The Octocat · Dew")
    // Dew first in Chromium's order, each row keeping its own way: "Where do you want to save it?" and a sign-in's list.
    let saveWhere = PasskeyCard.card(for: PasskeyState(step: .mechanismSelection, isCreate: true, rpID: "github.com",
                                                       mechanisms: [.init(kind: .hybrid), .init(kind: .usb), .init(kind: .internal)]))
    guard case .mechanisms(let ways) = saveWhere.content else { return XCTFail("a list") }
    XCTAssertEqual(ways.map(\.title), ["Dew", "Phone or tablet", "Security key"])
    XCTAssertEqual(ways.map(\.action), [.mechanism(2), .mechanism(0), .mechanism(1)])
    let signIn = PasskeyCard.card(for: PasskeyState(step: .mechanismSelection, rpID: "github.com", mechanisms: [.init(kind: .hybrid), dew]))
    guard case .mechanisms(let signInRows) = signIn.content else { return XCTFail("a list") }
    XCTAssertEqual(signInRows.map(\.action), [.mechanism(1), .mechanism(0)])
    let one = PasskeyCard.card(for: PasskeyState(step: .selectPriorityMechanism, rpID: "github.com", mechanisms: [dew], priorityMechanism: 0))
    XCTAssertEqual(one.text, "As octocat? Dew asks for Touch ID.")
    // The phone as one way: the sentence says it in its own words, the key too when it works from the QR code.
    var phone = PasskeyState(step: .selectPriorityMechanism, rpID: "github.com", mechanisms: [.init(kind: .hybrid)], priorityMechanism: 0)
    XCTAssertEqual(PasskeyCard.card(for: phone).text, "With a phone or tablet?")
    phone.securityKeyOnQR = true
    XCTAssertEqual(PasskeyCard.card(for: phone).text, "With a phone, tablet or security key?")

    let excluded = PasskeyCard.card(for: PasskeyState(step: .keyAlreadyRegistered, isCreate: true, rpID: "github.com"), dew: .excluded)
    XCTAssertEqual(excluded.title, "Already saved in Dew")
    XCTAssertEqual(PasskeyCard.card(for: PasskeyState(step: .keyAlreadyRegistered, isCreate: true, rpID: "github.com")).title,
                   "Already on this key", "a security key's own")
    let canceled = PasskeyCard.card(for: PasskeyState(step: .errorInternalUnrecognized, rpID: "github.com"), dew: .denied)
    XCTAssertEqual(canceled.text, "Touch ID was canceled.")
    XCTAssertEqual(canceled.buttons.map(\.action), [.startOver, .cancel])
  }

  func testErrorsOfferTryAgainOrClose() {
    for step: PasskeyState.Step in [.keyNotRegistered, .keyAlreadyRegistered, .missingCapability, .cableV2Error,
                                    .clientPinErrorSoftBlock, .clientPinErrorAuthenticatorRemoved] {
      XCTAssertEqual(PasskeyCard.card(for: PasskeyState(step: step, rpID: "a.com")).buttons.map(\.action), [.startOver, .cancel], step.rawValue)
      XCTAssertEqual(PasskeyCard.card(for: PasskeyState(step: step, rpID: "a.com", canTryAgain: false)).buttons.map(\.title), ["Close"], step.rawValue)
    }
    for step: PasskeyState.Step in [.clientPinErrorHardBlock, .storageFull, .timedOut, .errorNoPasskeys] {
      let buttons = PasskeyCard.card(for: PasskeyState(step: step, rpID: "a.com")).buttons
      XCTAssertEqual(buttons.map(\.title), ["Close"], step.rawValue)
      XCTAssertTrue(buttons[0].closes, "Esc closes it")
    }
    XCTAssertEqual(PasskeyCard.card(for: PasskeyState(step: .timedOut, rpID: "a.com")).title, "a.com stopped waiting")
  }

  func testDoneSaysWhatHappened() {
    XCTAssertEqual(PasskeyCard.card(for: PasskeyState(step: .cableV2Connected), succeeded: true).title, "Signed in")
    XCTAssertEqual(PasskeyCard.card(for: PasskeyState(step: .usbInsertAndActivate, isCreate: true), succeeded: true).title, "Passkey saved")
    XCTAssertTrue(PasskeyCard.card(for: PasskeyState(step: .cableV2Connected), succeeded: true).buttons.isEmpty)
  }

  func testWhileTheEngineWorksOnlyCancelIsLeft() {
    let card = PasskeyCard.card(for: PasskeyState(step: .blePowerOnAutomatic, rpID: "a.com", bluetoothOn: false, uiDisabled: true))
    XCTAssertEqual(card.buttons.map(\.action), [.cancel])
    XCTAssertEqual(card.content, .spinner)
  }

  func testEveryStepHasACardWithAWayOut() {
    for step in PasskeyState.Step.allCases {
      let card = PasskeyCard.card(for: PasskeyState(step: step, rpID: "a.com", canTryAgain: true))
      XCTAssertFalse(card.title.isEmpty, step.rawValue)
      XCTAssertTrue(card.buttons.contains { $0.action == .cancel || $0.action == .bioDone }, "\(step.rawValue) can be left")
      XCTAssertFalse(card.title.contains("Acme") || (card.text ?? "").contains("Acme"))
    }
  }

  func testActionsMatchPatch0029() {
    XCTAssertEqual(PasskeyAction.cancel.engineCode.action, 0)
    XCTAssertEqual(PasskeyAction.mechanism(3).engineCode.action, 2)
    XCTAssertEqual(PasskeyAction.mechanism(3).engineCode.index, 3)
    XCTAssertEqual(PasskeyAction.account(1).engineCode.action, 3)
    XCTAssertEqual(PasskeyAction.bioDone.engineCode.action, 9)
    XCTAssertEqual(PasskeyAction.preselectAccount(2).engineCode.action, 10)
  }
}
