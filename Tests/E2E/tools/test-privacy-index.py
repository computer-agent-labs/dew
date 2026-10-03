#!/usr/bin/env python3
"""Compile the real privacy scrubber and compare indexed versus original redaction."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[3]
source = (root / 'Sources/DewApp/Testing/Core/E2EPrivacy.swift').read_text()
start = source.index('  static let redacted')
end = source.index('  /// Strings to remove', start)
code = 'import Foundation\n@MainActor enum E2EPrivacy {\n' + source[start:end]
code += source[source.index('  /// Hex runs'):source.index('  static func scrub(_ run:')] + '}\n'
code += '@MainActor func runChecks() {\nlet secrets = (0..<4000).map { "https://fixture-\\($0).example/path/\\($0)" } + ["résumé secret", "short", "fixture person", "example.com", "redacted"]\nlet sorted = secrets.sorted { $0.count > $1.count }\nvar indexed = E2EPrivacy.IndexedScrubber(sorted)\nvar samples = ["plain fixture assertion", "https://fixture-37.example/path/37 trailing", "short inside shortly; short", "résumé secret", "re\\u{301}sume\\u{301} secret", "prefix example.com suffix", "redacted fixture person", "a01234bc-1234-abcd"]\nfor i in 0..<300 { samples.append("entry \\(i): https://fixture-\\(i).example/path/\\(i); fixture person; shortlist") }\nfor text in samples {\n let baseline = E2EPrivacy.scrub(text, sorted)\n precondition(indexed.scrub(text) == baseline, "redaction parity failed")\n}\nlet start = Date()\nfor _ in 0..<4 { for text in samples { _ = indexed.scrub(text) } }\nprint("PASS: \\(samples.count) indexed/baseline privacy cases, repeated cached scans in \\(Date().timeIntervalSince(start))s")\n'
code += '\n}\nawait runChecks()\n'
with tempfile.TemporaryDirectory(prefix='dew-privacy-index-') as directory:
    test = Path(directory) / 'check.swift'
    test.write_text(code)
    subprocess.run(['swift', '-module-cache-path', '/tmp/dew-audit-module-cache', str(test)], check=True)
