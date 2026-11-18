import Charts
import DewCore
import SwiftUI

// SwiftUI's side of ReportBundle.swift: the health chart. Kept apart so the AppKit twin compiles
// the report's model without SwiftUI or Swift Charts.

/// The last two hours of Dew's memory, CPU and energy, small, one chart each.
struct ReportHealthChart: View {
  let samples: [HealthSample]
  @Environment(Palette.self) private var palette

  private var rated: [HealthSample] { samples.filter { $0.interval > 0 } }

  var body: some View {
    HStack(spacing: 14) {
      chart("Memory", value: ByteCountFormatter.string(fromByteCount: Int64(samples.last?.footprint ?? 0), countStyle: .memory),
            points: samples.map { ($0.time, Double($0.footprint) / 1_073_741_824) })
      chart("CPU", value: "\(Int((rated.last?.cpu ?? 0).rounded())) %", points: rated.map { ($0.time, $0.cpu) })
      chart("Energy", value: energyNow, points: rated.map { ($0.time, Double($0.energy) / max(1, $0.interval)) })
    }
    .frame(height: 46)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("report.healthChart")
  }

  /// Energy has no unit yet (the kernel's billed energy): now against the two hours' average.
  private var energyNow: String {
    let rates = rated.map { Double($0.energy) / max(1, $0.interval) }
    guard let last = rates.last, !rates.isEmpty else { return "–" }
    let average = rates.reduce(0, +) / Double(rates.count)
    guard average > 0 else { return "–" }
    return "\(String(format: "%.1f", last / average))× avg"
  }

  private func chart(_ title: String, value: String, points: [(Date, Double)]) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Text(title).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        Text(value).monospacedDigit()
      }
      .font(.caption)
      Chart(points.indices, id: \.self) { i in
        AreaMark(x: .value("Time", points[i].0), y: .value(title, points[i].1))
          .foregroundStyle(palette.accent.opacity(0.18))
        LineMark(x: .value("Time", points[i].0), y: .value(title, points[i].1))
          .foregroundStyle(palette.accent)
          .lineStyle(StrokeStyle(lineWidth: 1.2))
      }
      .chartXAxis(.hidden)
      .chartYAxis(.hidden)
    }
    .frame(maxWidth: .infinity)
  }
}
