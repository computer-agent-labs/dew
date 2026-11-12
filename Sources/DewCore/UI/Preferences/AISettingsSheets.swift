import Foundation

/// Settings › AI's rows: what they share with `dew settings`.
public enum AISettingsSheets {
  /// How Tidy sorts: the person's instructions for Tidy.
  public enum Tidy {
    /// The instructions are at most this long: the field stops there, `dew settings` refuses longer.
    public static let maximumLength = 500

    /// Instructions as kept: line breaks as "\n" (blank lines between paragraphs one), tabs as spaces, other control
    /// characters, every invisible format character (bidi overrides and isolates, zero-width space, tag characters, which
    /// hide text the person can't see) and the supplementary variation selectors dropped, each line and the whole
    /// trimmed. The joiners U+200C and U+200D stay (👩‍💻 and Persian need them), and so does U+FE0F. Not cut.
    public static func clean(_ text: String) -> String {
      let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
      let scalars = unified.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
        if scalar == "\n" { return scalar }
        if scalar == "\t" { return " " }
        if CharacterSet.newlines.contains(scalar) { return "\n" }
        if scalar == "\u{200C}" || scalar == "\u{200D}" { return scalar }
        if dropped.contains(scalar.value) { return nil }
        switch scalar.properties.generalCategory {
        case .control, .format: return nil
        default: return scalar
        }
      }
      var lines: [String] = []
      for line in String(String.UnicodeScalarView(scalars)).components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty, lines.last?.isEmpty ?? true { continue }
        lines.append(trimmed)
      }
      while lines.last?.isEmpty == true { lines.removeLast() }
      return lines.joined(separator: "\n")
    }

    /// The supplementary variation selectors (U+E0100–E01EF): invisible, and not format characters.
    private static let dropped: ClosedRange<UInt32> = 0xE0100...0xE01EF
  }
}
