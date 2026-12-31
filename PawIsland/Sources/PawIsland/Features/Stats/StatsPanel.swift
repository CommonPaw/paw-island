import SwiftUI

/// The line of a sparkline, optionally closed down to the baseline.
private struct SparkShape: Shape {
    let values: [Double]
    let top: Double
    var closed = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1 else { return path }
        for (i, v) in values.enumerated() {
            let point = CGPoint(x: rect.width * CGFloat(i) / CGFloat(values.count - 1),
                                y: rect.height - CGFloat(min(1, v / top)) * (rect.height - 2) - 1)
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        if closed {
            path.addLine(to: CGPoint(x: rect.width, y: rect.height))
            path.addLine(to: CGPoint(x: 0, y: rect.height))
            path.closeSubpath()
        }
        return path
    }
}

/// Filled line drawn once per sample. Plain shapes: `Canvas` keeps tens of megabytes of GPU buffers.
struct Sparkline: View {
    let values: [Double]
    var scaleMax: Double?

    var body: some View {
        let top = max(scaleMax ?? (values.max() ?? 1), 0.000_001)
        ZStack {
            SparkShape(values: values, top: top, closed: true).fill(.white.opacity(0.17))
            SparkShape(values: values, top: top).stroke(.white.opacity(0.85), lineWidth: 1.2)
        }
        .accessibilityHidden(true)
    }
}

struct StatsPanel: View {
    let model: AppModel

    var body: some View {
        let stats = model.stats
        let s = stats.sample
        HStack(spacing: 7) {
            card("cpu", "CPU", "\(Int((s.cpu * 100).rounded()))", "%",
                 "\(Int((s.user * 100).rounded()))% apps · \(Int((s.system * 100).rounded()))% system", cores: s.cores) {
                Sparkline(values: stats.cpuHistory, scaleMax: max(0.4, stats.cpuHistory.max() ?? 0) * 1.1)
            }
            card("memorychip", "Memory", String(format: "%.1f", Double(s.memoryUsed) / 1_073_741_824), "GB",
                 "of \(Int((Double(s.memoryTotal) / 1_073_741_824).rounded())) GB · \(s.pressure)") {
                Sparkline(values: stats.memoryHistory, scaleMax: 1)
            }
            card("arrow.up.arrow.down", "Network", rate(max(s.down, s.up)).0, rate(max(s.down, s.up)).1,
                 "↓ \(Format.bytes(Int64(s.down)))/s · ↑ \(Format.bytes(Int64(s.up)))/s") {
                Sparkline(values: stats.networkHistory, scaleMax: max(10_000, stats.networkHistory.max() ?? 0) * 1.05)
            }
            card("cube", "GPU", s.gpu.map { "\(Int(($0 * 100).rounded()))" } ?? "—", s.gpu == nil ? "" : "%",
                 s.gpu == nil ? "Not available" : "Peak \(Int((s.gpuPeak * 100).rounded()))%") {
                Sparkline(values: stats.gpuHistory, scaleMax: max(0.4, stats.gpuHistory.max() ?? 0) * 1.1)
            }
            card("internaldrive", "Disk", "\(s.diskFree / 1_000_000_000)", "GB", "free of \(s.diskTotal / 1_000_000_000) GB", chart: false) {
                let used = s.diskTotal > 0 ? 1 - Double(s.diskFree) / Double(s.diskTotal) : 0
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(Int((used * 100).rounded()))% used").font(.system(size: 10)).foregroundStyle(Color.dim)
                    LevelBar(fraction: used)
                }
                .padding(.horizontal, 9).padding(.bottom, 9)
            }
        }
        .padding(.horizontal, 17).padding(.top, 6).padding(.bottom, 13)
    }

    private func rate(_ bytes: Double) -> (String, String) {
        if bytes >= 1_000_000 { return (String(format: "%.1f", bytes / 1_000_000), "MB/s") }
        return (String(format: "%.0f", bytes / 1_000), "KB/s")
    }

    private func card<Bottom: View>(_ symbol: String, _ title: String, _ value: String, _ unit: String, _ detail: String,
                                    cores: [Double] = [], chart: Bool = true, @ViewBuilder bottom: () -> Bottom) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: symbol).font(.system(size: 10))
                    Text(title).font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.65))
                HStack(alignment: .lastTextBaseline, spacing: 1) {
                    Text(value).font(.system(size: 19, weight: .semibold, design: .rounded).monospacedDigit())
                    Text(unit).font(.system(size: 10, weight: .medium)).foregroundStyle(Color.dim)
                    if !cores.isEmpty {
                        HStack(alignment: .bottom, spacing: 2) {
                            ForEach(Array(cores.enumerated()), id: \.offset) { _, load in
                                RoundedRectangle(cornerRadius: 1).fill(.white.opacity(0.75))
                                    .frame(width: cores.count > 10 ? 2.5 : 4, height: max(2, 16 * load))
                            }
                        }
                        .frame(height: 16, alignment: .bottom).padding(.leading, 6)
                        .accessibilityHidden(true)
                    }
                }
                Text(detail).font(.system(size: 9.5)).foregroundStyle(Color.dim).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 9).padding(.top, 8)
            Spacer(minLength: 4)
            if chart { bottom().frame(height: 42) } else { bottom() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.card)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }
}
