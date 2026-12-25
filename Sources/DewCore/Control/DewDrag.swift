import Foundation

/// `dew drag <from> <to>`: presses on one place in a page, moves the pointer to another in small steps, and lets go
/// there, as a person dragging a row, a card or a slider does. Each end is a ref (`@3`), a CSS selector, `text=…` or a
/// point (`x,y`, CSS pixels), checked as `dew click` checks its target. What's here is what needs no page: reading the two
/// ends and the path between them.
public enum DewDrag {
  public static let usage = "drag <@n | css | text=… | x,y> <@n | css | text=… | x,y> [--tab <page>] [--in-place] [--settled] [--timeout s]"
  public static let summary = "Drags in a page: presses on the first target, moves the pointer to the second in steps, and lets go there "
    + "(reordering a list, moving a card, a slider). Each end is checked as a click's is: a stale or covered ref is refused, "
    + "with nothing pressed."

  /// Pointer moves between the press and the release: enough for a page that waits for the pointer to travel a few pixels
  /// before it starts a drag, and to see each row it passes.
  public static let steps = 12

  public struct Ends: Equatable, Sendable {
    public var from: String
    public var to: String
  }

  public enum Problem: Error, Equatable, CustomStringConvertible {
    case count(Int)
    case empty
    case unusablePoint(String)
    case notARef(String)

    public var description: String {
      switch self {
      case .count(let n):
        return n < 2 ? "give where to press and where to let go: dew drag <from> <to>"
          : "one place to press and one to let go, not \(n) (put a selector or text= with spaces in quotes)"
      case .empty: return "an end of the drag is empty"
      case .unusablePoint(let text): return "\(text) isn't a usable point"
      case .notARef(let text): return "\(text) isn't a ref: refs are @1, @2… from dew snapshot"
      }
    }
  }

  /// The two ends, from the command's positionals.
  public static func ends(_ positionals: [String]) throws -> Ends {
    guard positionals.count == 2 else { throw Problem.count(positionals.count) }
    let from = positionals[0].trimmingCharacters(in: .whitespaces), to = positionals[1].trimmingCharacters(in: .whitespaces)
    guard !from.isEmpty, !to.isEmpty else { throw Problem.empty }
    for end in [from, to] {
      if DewArguments.coordinates(end) == .unusable { throw Problem.unusablePoint(end) }
      if end.hasPrefix("@"), (Int(end.dropFirst()) ?? 0) <= 0 { throw Problem.notARef(end) }
    }
    return Ends(from: from, to: to)
  }

  /// The points the pointer moves through after the press, the last one `to`: evenly spaced on the line between them.
  public static func path(from: (x: Double, y: Double), to: (x: Double, y: Double), steps: Int = DewDrag.steps) -> [(x: Double, y: Double)] {
    let count = max(1, steps)
    return (1...count).map { i in
      let t = Double(i) / Double(count)
      return (from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t)
    }
  }
}
