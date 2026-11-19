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
  }

  func testTheWaysListLabelsTheKindsDewKnows() {
    let state = PasskeyState(step: .mechanismSelection, rpID: "github.com",
                             mechanisms: [.init(kind: .icloud, name: "iCloud Keychain"), .init(kind: .hybrid, name: "Use a phone"),
                                          .init(kind: .usb, name: "USB security key")])
    guard case .mechanisms(let rows) = PasskeyCard.card(for: state).content else { return XCTFail("a list") }
    XCTAssertEqual(rows.map(\.title), ["Passwords", "iPhone, iPad or Android", "Security key"])
    XCTAssertEqual(rows.map(\.action), [.mechanism(0), .mechanism(1), .mechanism(2)])
  }

  func testTheSecurityKeyCardOffersThePhoneWhenThereIsOne() {
    var state = PasskeyState(step: .usbInsertAndActivate, rpID: "github.com", mechanisms: [.init(kind: .usb), .init(kind: .hybrid)])
    XCTAssertEqual(PasskeyCard.card(for: state).buttons.map(\.action), [.mechanism(1), .cancel])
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
