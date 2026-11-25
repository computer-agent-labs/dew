import Foundation
import Observation

/// App-level undo stack for destructive sidebar actions (mark as done, archive/delete workspace,
/// move to workspace).
///
/// Semantics:
/// - LIFO, at most `maxLength` (100) actions; the oldest fall off.
/// - When an action becomes older than the most recent `liveLength` (5), its `cleanup` runs once
///   (e.g. to release "limbo" tabs). It stays undoable until it falls off.
/// - `stackUndo` chains undo: undoing a stacked action also undoes the one below it, so a batch pushed as
///   `[first (stackUndo: false), second (stackUndo: true), …]` is restored by a single undo.
///
/// The toast is not presented here: the caller posts the "Marked as done" toast with an Undo action and
/// dismisses it when `undo()` runs.
@MainActor
@Observable
public final class UndoStack {
  public static let maxLength = 100
  /// Number of most recent actions whose `cleanup` has not run yet.
  public static let liveLength = 5

  public struct Action: Identifiable {
    public let id: UUID
    /// Returned by `undo()` (e.g. for the toast); e.g. "Marked as done".
    public let title: String
    /// What Edit ▸ Undo names it, after "Undo" ("Mark as Done"): a verb, where `title` is the toast's past tense. Nil:
    /// plain "Undo".
    public let menuName: String?
    /// Identifying properties (e.g. `["action": "Archive workspace", "workspaceId": …]`),
    /// used with `removeAll(where:)` to drop actions that no longer apply.
    public let properties: [String: String]
    /// Undoing this action also undoes the one below it.
    public let stackUndo: Bool
    public let undo: @MainActor () -> Void
    public let cleanup: @MainActor () -> Void
  }

  /// Oldest first; `last` is undone next.
  public private(set) var actions: [Action] = []
  /// Goes up with every push and every undo, and never down (it keeps counting when the oldest actions fall off). A
  /// batch stacks a step only when the count moved since the batch began: its first step that registers anything starts
  /// it, whichever page of the batch that is. By position ("not the first page") a batch whose first page did nothing (a
  /// locked page spared, a subpage that moves with its parent) stacked onto the action before it, and one Undo undid
  /// that too. An undo counts as well, so "nothing happened since my last step" (Lazy Search's ✕) isn't true after one.
  @ObservationIgnored public private(set) var changeCount = 0

  public init() {}

  public var canUndo: Bool {
    !actions.isEmpty
  }

  /// Edit ▸ Undo's title for the step `undo()` takes back: "Undo Mark as Done", or "Undo" when it has no name; nil when
  /// there is nothing to undo.
  public var menuTitle: String? {
    guard let top = actions.last else { return nil }
    return top.menuName.map { "Undo \($0)" } ?? "Undo"
  }

  /// Pushes an undoable action.
  public func push(
    title: String,
    menuName: String? = nil,
    properties: [String: String] = [:],
    stackUndo: Bool = false,
    undo: @escaping @MainActor () -> Void,
    cleanup: @escaping @MainActor () -> Void = {}
  ) {
    let action = Action(id: UUID(), title: title, menuName: menuName, properties: properties, stackUndo: stackUndo, undo: undo, cleanup: cleanup)
    actions.append(action)
    changeCount += 1

    // `undoStack.dropLast(UNDO_STACK_PURE_MAX_LENGTH).last?.cleanup()`: the action that just left the
    // live window gets its cleanup.
    if actions.count > Self.liveLength {
      actions[actions.count - 1 - Self.liveLength].cleanup()
    }
    if actions.count > Self.maxLength {
      actions.removeFirst(actions.count - Self.maxLength)
    }
  }

  /// Undoes the most recent action, following `stackUndo` chains. Returns the undone (top) action's
  /// title, or `nil` if the stack is empty.
  @discardableResult
  public func undo() -> String? {
    guard var action = actions.popLast() else { return nil }
    changeCount += 1
    let title = action.title
    action.undo()
    while action.stackUndo, let next = actions.popLast() {
      next.undo()
      action = next
    }
    return title
  }

  /// Undoes the most recent action `matches` picks, wherever it is in the stack, and the steps stacked under it (its
  /// batch: a selection marked as done comes back whole). The actions pushed since stay, to be undone as before.
  /// Returns its title, `nil` when none matches.
  @discardableResult
  public func undoLast(where matches: (Action) -> Bool) -> String? {
    guard var index = actions.lastIndex(where: matches) else { return nil }
    changeCount += 1
    var action = actions.remove(at: index)
    let title = action.title
    action.undo()
    while action.stackUndo, index > 0 {
      index -= 1
      action = actions.remove(at: index)
      action.undo()
    }
    return title
  }

  /// Takes the most recent step off (the top action and those stacked under it, as `undo` would run) without running
  /// their undo or cleanup (a move that put everything back where its step started: `BrowserActions.keyboardMove`,
  /// `undoableDrop`, `sendPagesAcross`). Counts as a change.
  public func removeLast() {
    guard var action = actions.popLast() else { return }
    while action.stackUndo, let next = actions.popLast() { action = next }
    changeCount += 1
  }

  /// Drops matching actions without running their undo or cleanup,
  /// e.g. an "Archive workspace" action after the workspace was unarchived manually.
  public func removeAll(where shouldRemove: (Action) -> Bool) {
    actions.removeAll(where: shouldRemove)
  }
}
