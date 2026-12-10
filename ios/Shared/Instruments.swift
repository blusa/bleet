#if os(iOS)
import SwiftUI

enum BleetStyle {
    static let mint = Color(red: 0.549, green: 0.871, blue: 0.761)         // #8cdec2
    static let mintLow = Color(red: 0.133, green: 0.188, blue: 0.173)      // #22302c
    static let background = Color(red: 0.055, green: 0.067, blue: 0.075)   // #0e1113
    static let panel = Color(red: 0.090, green: 0.106, blue: 0.114)        // #171b1d
    static let surface2 = Color(red: 0.122, green: 0.141, blue: 0.153)     // #1f2427
    static let track = Color(red: 0.149, green: 0.173, blue: 0.184)        // #262c2f
    static let hairline = Color.white.opacity(0.08)
    static let baseline = Color(red: 0.227, green: 0.259, blue: 0.271)     // #3a4245
    static let good = Color(red: 0.325, green: 0.773, blue: 0.337)         // #53c556
    static let warning = Color(red: 0.984, green: 0.702, blue: 0.082)      // #fbb315
    static let neutral = Color(red: 0.541, green: 0.576, blue: 0.569)      // #8a9391

    /// Sequential mint ramp matching the web dashboard: near zero recedes toward the surface.
    static func heat(_ load: Double?) -> Color {
        guard let load else { return .clear }
        let t = pow(min(1, max(0, load / 100)), 0.8)
        let r = 0.133 + (0.549 - 0.133) * t
        let g = 0.188 + (0.871 - 0.188) * t
        let b = 0.173 + (0.761 - 0.173) * t
        return Color(red: r, green: g, blue: b)
    }
}

struct StatusDot: View {
    let status: String?
    var size: CGFloat = 9
    var body: some View {
        Group {
            switch status {
            case "online":
                Circle().fill(BleetStyle.good)
            case "degraded":
                Circle().fill(BleetStyle.warning)
            case "offline":
                Circle().strokeBorder(BleetStyle.neutral, lineWidth: 1.5)
            default:
                RoundedRectangle(cornerRadius: 2).fill(BleetStyle.neutral)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(accessibilityText)
    }
    private var accessibilityText: String {
        switch status {
        case "online": "Online"
        case "degraded": "Degraded"
        case "offline": "Offline"
        default: "Unconfirmed"
        }
    }
}

struct CompactMeterBar: View {
    var label: String? = nil
    let fraction: Double?
    let valueText: String

    var body: some View {
        HStack(spacing: 6) {
            if let label {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            GeometryReader { geometry in
                Capsule()
                    .fill(BleetStyle.track)
                    .overlay(alignment: .leading) {
                        if let fraction {
                            Capsule()
                                .fill(BleetStyle.mint)
                                .frame(width: max(fraction > 0 ? 2 : 0, geometry.size.width * fraction))
                        }
                    }
                    .overlay {
                        if fraction == nil {
                            Capsule().strokeBorder(BleetStyle.baseline.opacity(0.8), lineWidth: 0.75)
                        }
                    }
            }
            .frame(height: 5)
            .frame(minWidth: 26)
            Text(valueText)
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .combine)
    }
}

struct CompactCPUStrip: View {
    let cpu: CPU?
    var showLabel: Bool = true

    var body: some View {
        let cores = cpu?.cores ?? []
        if cpu?.hasPerCoreLoad == true, !cores.isEmpty {
            HStack(spacing: 6) {
                if showLabel {
                    Text("CPU")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                coreGrid(cores)
                Spacer(minLength: 0)
                Text(MetricFormat.percent(cpu?.usagePercent))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("CPU \(MetricFormat.percent(cpu?.usagePercent)), \(cores.count) cores")
        } else {
            CompactMeterBar(
                label: showLabel ? "CPU" : nil,
                fraction: cpu?.usagePercent.map { min(1, max(0, $0 / 100)) },
                valueText: MetricFormat.percent(cpu?.usagePercent)
            )
        }
    }

    private func coreGrid(_ cores: [Core]) -> some View {
        let count = cores.count
        // Max grid width stays <= 76.5pt (fits 128pt CPU column alongside spacing and 100% label).
        let columnsCount = count <= 8 ? count : (count <= 16 ? 8 : 12)
        let cellSize: CGFloat = count <= 16 ? 7 : 5
        let spacing: CGFloat = count <= 16 ? 2 : 1.5
        let columns = Array(repeating: GridItem(.fixed(cellSize), spacing: spacing), count: max(1, columnsCount))
        return LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
            ForEach(cores.prefix(64)) { core in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(BleetStyle.heat(core.usagePercent))
                    .overlay {
                        if core.usagePercent == nil {
                            RoundedRectangle(cornerRadius: 1.5)
                                .strokeBorder(BleetStyle.baseline, lineWidth: 0.75)
                        }
                    }
                    .frame(width: cellSize, height: cellSize)
            }
        }
        .fixedSize()
    }
}

struct CPUHeatmap: View {
    let cores: [Core]
    var selected: String? = nil
    var select: ((String) -> Void)? = nil
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: cores.count > 24 ? 8 : 4), spacing: 5) {
            ForEach(cores) { core in
                Button { select?(core.id) } label: {
                    RoundedRectangle(cornerRadius: 5)
                        .fill(BleetStyle.heat(core.usagePercent))
                        .overlay {
                            if core.usagePercent == nil {
                                RoundedRectangle(cornerRadius: 5).strokeBorder(BleetStyle.baseline, lineWidth: 1)
                            }
                        }
                        .overlay { if selected == core.id { RoundedRectangle(cornerRadius: 5).stroke(.white, lineWidth: 2) } }
                        .overlay { Text(core.usagePercent.map { String(format: "%.0f", $0) } ?? "—").font(.system(.caption2, design: .monospaced)).foregroundStyle((core.usagePercent ?? 0) >= 55 ? .black : .white) }
                        .aspectRatio(1.1, contentMode: .fit)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Core \(core.index.map(String.init) ?? core.id), \(MetricFormat.percent(core.usagePercent))")
                .accessibilityAddTraits(selected == core.id ? .isSelected : [])
            }
        }
    }
}

struct GPUGauge: View {
    let usage: Double?
    var body: some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(.white.opacity(0.10), style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(135))
            Circle().trim(from: 0, to: (min(100, max(0, usage ?? 0)) / 100) * 0.75).stroke(BleetStyle.mint, style: StrokeStyle(lineWidth: 9, lineCap: .round)).rotationEffect(.degrees(135))
            VStack(spacing: 2) {
                Text(MetricFormat.percent(usage)).font(.system(.title, design: .rounded, weight: .medium)).monospacedDigit().minimumScaleFactor(0.6)
                Text("GPU load").font(.caption2).foregroundStyle(.secondary)
            }
        }.padding(7).aspectRatio(1, contentMode: .fit)
            .accessibilityElement(children: .ignore).accessibilityLabel("GPU load \(MetricFormat.percent(usage))")
    }
}

struct MemoryBar: View {
    let title: String
    let used: Double?
    let total: Double?
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ViewThatFits(in: .horizontal) {
                HStack { Text(title).fontWeight(.medium); Spacer(); values }
                VStack(alignment: .leading, spacing: 4) { Text(title).fontWeight(.medium); values }
            }.font(.subheadline)
            GeometryReader { geometry in
                Capsule().fill(BleetStyle.track).overlay(alignment: .leading) {
                    if let fraction = MetricFormat.fraction(used: used, total: total) { Capsule().fill(BleetStyle.mint).frame(width: geometry.size.width * fraction) }
                }
            }.frame(height: 6)
        }.accessibilityElement(children: .combine)
    }
    var values: some View { Text("\(MetricFormat.bytes(used)) / \(MetricFormat.bytes(total))").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
}
#endif
