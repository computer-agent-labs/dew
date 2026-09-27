import CoreGraphics
import Foundation

/// Find-in-page copy.
public enum FindInPageCopy {
  /// Counting stops at 1000; past it the label says "More than 1000 matches".
  public static let maxMatches = 1000

  /// Match label next to the field: "N of M matches" / "No matches" / "More than 1000 matches";
  /// `nil` before the first result (no label, no ‹ › buttons).
  public static func matchLabel(for result: FindResult?) -> String? {
    guard let result else { return nil }
    if result.matchCount > maxMatches { return "More than \(maxMatches) matches" }
    if result.matchCount <= 0 { return "No matches" }
    let ordinal = min(max(result.activeMatchOrdinal, 1), result.matchCount)
    return "\(ordinal) of \(result.matchCount) matches"
  }

  /// ‹ › are disabled with no match.
  public static func canStep(_ result: FindResult?) -> Bool {
    (result?.matchCount ?? 0) > 0
  }
}

/// Depth layout of the toast stack.
///
/// Toasts are listed oldest first; `position` counts from the newest (0 = front card). At rest older cards
/// shrink by 5 % per step, peek `amount · scale` points above the next one and fade out beyond the third;
/// hovering fans them out with 10 pt gaps at full size.
public enum ToastStackLayout {
  /// `PresentedViewModel.APP_MARGIN`.
  public static let margin: CGFloat = 8
  public static let hoveredSpacing: CGFloat = 10

  public static func position(index: Int, count: Int) -> Int { count - 1 - index }

  public static func scale(position: Int, hovered: Bool) -> CGFloat {
    hovered ? 1 : 1 - 0.05 * CGFloat(position)
  }

  public static func opacity(position: Int, hovered: Bool) -> Double {
    if hovered { return 1 }
    return position > 2 ? 0 : Double(scale(position: position, hovered: false))
  }

  /// Visible strip of an older card above the next one (before scaling).
  public static func peekAmount(position: Int) -> CGFloat {
    position == 0 ? margin : max(-5, margin - margin * 0.5 * CGFloat(position - 1))
  }

  /// Bottom padding of the card at `index` (negative = the next card overlaps it); `height` is its unscaled height.
  public static func bottomPadding(index: Int, count: Int, hovered: Bool, height: CGFloat) -> CGFloat {
    guard index != count - 1 else { return 0 }
    if hovered { return hoveredSpacing }
    let position = position(index: index, count: count)
    return peekAmount(position: position) * scale(position: position, hovered: false) - height
  }
}

/// The new-page wallpaper: one of the macOS desktop pictures installed on the machine, picked by day of year.
public enum DailyWallpaper {
  public static let systemDirectory = URL(fileURLWithPath: "/System/Library/Desktop Pictures", isDirectory: true)
  public static let imageExtensions: Set<String> = ["heic", "jpg", "jpeg", "png"]

  /// Full-size images directly inside `directory` (no sub-folders: thumbnails and solid colours are skipped),
  /// sorted by file name so the daily pick is stable.
  public static func candidates(in directory: URL = systemDirectory, fileManager: FileManager = .default) -> [URL] {
    let urls = (try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants])) ?? []
    return urls
      .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
      .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
      .sorted { $0.lastPathComponent < $1.lastPathComponent }
  }

  /// Today's wallpaper: `candidates[(dayOfYear − 1) mod count]`.
  public static func pick(from candidates: [URL], on date: Date, calendar: Calendar = .current) -> URL? {
    guard !candidates.isEmpty else { return nil }
    return candidates[(dayOfYear(date, calendar: calendar) - 1) % candidates.count]
  }

  public static func dayOfYear(_ date: Date, calendar: Calendar = .current) -> Int {
    calendar.ordinality(of: .day, in: .year, for: date) ?? 1
  }

  /// Longest edge (pixels) to decode an `image`-sized wallpaper at so that `scaledToFill` in a window no larger than any
  /// of `screens` (pixel sizes) is never upscaled: filling w×h with a landscape image of aspect a shows its long edge at
  /// max(w, h·a) (portrait: max(h, w·a)). Never more than the image itself or `cap`; `fallback` when there are no screens.
  public static func decodeLongEdge(image: CGSize, screens: [CGSize], fallback: CGFloat = 3840, cap: CGFloat = .infinity) -> Int {
    let imageLong = max(image.width, image.height), imageShort = min(image.width, image.height)
    guard imageShort > 0 else { return 0 }
    let aspect = imageLong / imageShort
    let landscape = image.width >= image.height
    let needed = screens.map { s in landscape ? max(s.width, s.height * aspect) : max(s.height, s.width * aspect) }.max() ?? fallback
    return Int(min(imageLong, needed, cap).rounded(.up))
  }
}

/// Relative time of download rows.
public enum RelativeTimeCopy {
  public static func string(for date: Date, now: Date = Date(), locale: Locale = .current) -> String {
    if abs(date.timeIntervalSince(now)) < 60 { return "a few seconds ago" }
    let formatter = RelativeDateTimeFormatter()
    formatter.unitsStyle = .short
    formatter.locale = locale
    return formatter.localizedString(for: date, relativeTo: now.addingTimeInterval(1))
  }
}
