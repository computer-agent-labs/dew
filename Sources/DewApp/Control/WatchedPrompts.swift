import DewCore
import Foundation

/// A page's permission or camera / microphone question as Dew shows it (`AppEffects.present`), with its answer kept:
/// `dew dialog ask` waits for the person's.
@MainActor
protocol WatchedPrompt: AnyObject {
  /// What it asks for, as the person reads it ("your camera").
  var wants: String { get }
  var outcome: DewPermissionPrompts.Outcome? { get }
  /// Called once, with the answer (now, when it's already in).
  func whenAnswered(_ handler: @escaping @MainActor (DewPermissionPrompts.Outcome) -> Void)
}

/// A question's answer once it's in, and who waits for it.
@MainActor
final class PromptAnswer {
  private(set) var outcome: DewPermissionPrompts.Outcome?
  private var handlers: [@MainActor (DewPermissionPrompts.Outcome) -> Void] = []

  func whenAnswered(_ handler: @escaping @MainActor (DewPermissionPrompts.Outcome) -> Void) {
    if let outcome { handler(outcome) } else { handlers.append(handler) }
  }

  func answered(_ outcome: DewPermissionPrompts.Outcome) {
    self.outcome = outcome
    let waiting = handlers
    handlers = []
    waiting.forEach { $0(outcome) }
  }
}

@MainActor
final class WatchedPermissionRequest: PermissionRequest, WatchedPrompt {
  let base: any PermissionRequest
  private let answer = PromptAnswer()

  init(_ base: any PermissionRequest) { self.base = base }

  var origin: URL? { base.origin }
  var kinds: Set<PermissionKind> { base.kinds }
  var canAllowOnce: Bool { base.canAllowOnce }
  var wants: String { DewPermissionPrompts.wants(kinds) }
  var outcome: DewPermissionPrompts.Outcome? { answer.outcome }

  func respond(_ decision: PermissionDecision, remember: Bool) {
    guard outcome == nil else { return }
    base.respond(decision, remember: remember)
    answer.answered(decision == .allow ? .allowed : decision == .deny ? .denied : .closed)
  }

  func dismissUnseen() {
    guard outcome == nil else { return }
    base.dismissUnseen()
    answer.answered(.closed)
  }

  func whenAnswered(_ handler: @escaping @MainActor (DewPermissionPrompts.Outcome) -> Void) { answer.whenAnswered(handler) }
}

@MainActor
final class WatchedMediaCaptureRequest: MediaCaptureRequest, WatchedPrompt {
  let base: any MediaCaptureRequest
  private let answer = PromptAnswer()

  init(_ base: any MediaCaptureRequest) { self.base = base }

  var origin: URL? { base.origin }
  var kinds: Set<MediaCaptureKind> { base.kinds }
  var site: URL? { base.site }
  var macOSTurnedOff: Set<MediaCaptureKind> { base.macOSTurnedOff }
  var canAllowOnce: Bool { base.canAllowOnce }
  var wants: String { DewPermissionPrompts.wants(kinds) }
  var outcome: DewPermissionPrompts.Outcome? { answer.outcome }

  func respond(allowed: Set<MediaCaptureKind>, remember: Bool) {
    guard outcome == nil else { return }
    base.respond(allowed: allowed, remember: remember)
    // Don't allow and a click beside it are the same answer here.
    answer.answered(allowed.isEmpty ? .denied : .allowed)
  }

  func whenAnswered(_ handler: @escaping @MainActor (DewPermissionPrompts.Outcome) -> Void) { answer.whenAnswered(handler) }
}

/// A request to open another app, watched while a running job's unseen page holds it (`NeedsYou.hold`): its worker
/// hears the person's answer.
@MainActor
final class WatchedExternalProtocolRequest: ExternalProtocolRequest, WatchedPrompt {
  let base: any ExternalProtocolRequest
  private let answer = PromptAnswer()

  init(_ base: any ExternalProtocolRequest) { self.base = base }

  var url: URL { base.url }
  var origin: URL? { base.origin }
  var userGesture: Bool { base.userGesture }
  var wants: String { "to open another app" }
  var outcome: DewPermissionPrompts.Outcome? { answer.outcome }

  func respond(open: Bool, remember: Bool) {
    guard outcome == nil else { return }
    base.respond(open: open, remember: remember)
    answer.answered(open ? .allowed : .denied)
  }

  func whenAnswered(_ handler: @escaping @MainActor (DewPermissionPrompts.Outcome) -> Void) { answer.whenAnswered(handler) }
}

/// A site's question about files, watched while a running job's unseen page holds it (`NeedsYou.hold`).
@MainActor
final class WatchedFileAccessQuestion: FileAccessQuestion, WatchedPrompt {
  let base: any FileAccessQuestion
  private let answer = PromptAnswer()

  init(_ base: any FileAccessQuestion) {
    self.base = base
    // The engine's close (the page went to another site) reaches whoever shows this one now.
    base.onClose = { [weak self] in
      self?.answer.answered(.closed)
      self?.onClose?()
    }
  }

  var kind: FileAccessQuestionKind { base.kind }
  var origin: URL? { base.origin }
  var files: [FileAccessFile] { base.files }
  var isDirectory: Bool { base.isDirectory }
  var onClose: (@MainActor () -> Void)?
  var wants: String { DewPermissionPrompts.wants(fileAccess: base) }
  var outcome: DewPermissionPrompts.Outcome? { answer.outcome }

  func respond(_ decision: FileAccessAnswer) {
    guard outcome == nil else { return }
    base.respond(decision)
    answer.answered(decision == .deny ? .denied : decision == .dismiss ? .closed : .allowed)
  }

  func whenAnswered(_ handler: @escaping @MainActor (DewPermissionPrompts.Outcome) -> Void) { answer.whenAnswered(handler) }
}

extension ModalPresenter.Modal {
  /// A page's permission or camera / microphone question (and a held request to open an app or for files).
  var watchedPrompt: (any WatchedPrompt)? {
    switch self {
    case .permission(let r, _): return r as? any WatchedPrompt
    case .mediaCapture(let r, _, _): return r as? any WatchedPrompt
    case .externalProtocol(let r): return r as? any WatchedPrompt
    case .fileAccess(let r): return r as? any WatchedPrompt
    default: return nil
    }
  }

  /// A site's device chooser and its questions about files count as permissions too: what they give (a device, the
  /// person's files) is the person's to give.
  var isPermissionPrompt: Bool {
    switch self {
    case .permission, .mediaCapture, .deviceChooser, .fileAccess, .passkey: return true
    default: return false
    }
  }

  /// What a permission question asks for ("your camera"); nil for other questions.
  var promptWants: String? {
    switch self {
    case .permission(let r, _): return DewPermissionPrompts.wants(r.kinds)
    case .mediaCapture(let r, _, _): return DewPermissionPrompts.wants(r.kinds)
    case .deviceChooser: return "to connect to a device (USB, HID, serial or Bluetooth)"
    case .fileAccess(let r): return DewPermissionPrompts.wants(fileAccess: r)
    case .passkey(let r): return r.state.isCreate ? "to create a passkey" : "to sign in with a passkey"
    default: return nil
    }
  }
}
