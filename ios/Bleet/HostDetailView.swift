import SwiftUI

struct HostDetailView: View {
    @Bindable var store: AppStore
    let hostID: String
    @State private var hardwarePresented = false
    @State private var scrolledSection: String?
    @State private var upperSection: String?
    @State private var lowerSection: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    private var host: Host? { store.snapshot?.hosts.first { $0.id == hostID } }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 700
            let tabletop = store.hingePose == .partiallyOpen && geometry.size.width > geometry.size.height
            if let host {
                Group {
                    if tabletop {
                        tabletopLayout(host, width: geometry.size.width)
                    } else {
                        standardLayout(host, wide: wide)
                    }
                }
                .onChange(of: wide) { _, isWide in
                    if isWide && scrolledSection == "memory" { scrolledSection = "cpu" }
                    if isWide && upperSection == "memory" { upperSection = "cpu" }
                }
                .onChange(of: tabletop) { _, isTabletop in
                    if isTabletop {
                        let current = scrolledSection
                        if current == "actions" || current == "t3" || current == "hardware" {
                            lowerSection = current
                        } else if let current {
                            upperSection = (wide && current == "memory") ? "cpu" : current
                        }
                    }
                }
            } else {
                ScrollView {
                    ContentUnavailableView(
                        "Machine not found",
                        systemImage: "server.rack",
                        description: Text("This machine is not in the current snapshot.")
                    )
                    .padding(.top, 40)
                }
                .background(BleetStyle.background)
            }
        }
        .background(BleetStyle.background)
        .navigationTitle(host?.name ?? "Machine")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $hardwarePresented) { HardwareView(host: host) }
        .onAppear {
            if let host, store.selection.hostID != host.id {
                store.select(host)
            }
        }
    }

    private func standardLayout(_ host: Host, wide: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                banners(host)
                header(host).id("header")
                statusNotices(host)
                actions(host).id("actions")
                if let t3 = host.t3, t3.installed == true, host.status != "offline" {
                    t3Section(t3).id("t3")
                }
                if let metrics = host.liveMetrics {
                    metricsBlocks(metrics, wide: wide)
                }
                hardwareButton.id("hardware")
            }
            .scrollTargetLayout()
            .padding(wide ? 20 : 16)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $scrolledSection)
        .refreshable { await store.refresh() }
    }

    /// iPhone Duo half-open tabletop layout: live instruments on the angled upper display,
    /// controls and T3 threads on the lower display resting flat on the desk.
    private func tabletopLayout(_ host: Host, width: CGFloat) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    banners(host)
                    header(host).id("header")
                    statusNotices(host)
                    if let metrics = host.liveMetrics {
                        metricsBlocks(metrics, wide: width >= 700)
                    }
                }
                .scrollTargetLayout()
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition(id: $upperSection)
            .onChange(of: upperSection) { old, section in
                if let section, !(width >= 700 && old == "memory" && section == "cpu" && scrolledSection != "memory") {
                    scrolledSection = section
                }
            }
            .refreshable { await store.refresh() }
            .frame(maxHeight: .infinity)

            Rectangle()
                .fill(BleetStyle.hairline)
                .frame(height: 1)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    actions(host).id("actions")
                    if let t3 = host.t3, t3.installed == true, host.status != "offline" {
                        t3Section(t3).id("t3")
                    }
                    hardwareButton.id("hardware")
                }
                .scrollTargetLayout()
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollPosition(id: $lowerSection)
            .onChange(of: lowerSection) { _, section in
                if let section { scrolledSection = section }
            }
            .frame(maxHeight: .infinity)
            .background(BleetStyle.panel.opacity(0.35))
        }
    }

    @ViewBuilder
    private func banners(_ host: Host) -> some View {
        if store.demo {
            notice("DEMO · Example hardware and readings", symbol: "square.grid.2x2", tint: BleetStyle.mint)
        } else if let collectedAt = store.snapshot?.collectedAt, Snapshot.isStale(collectedAt) {
            notice("Saved snapshot · last updated \(MetricFormat.relativeTime(collectedAt) ?? "earlier")", symbol: "clock")
        }
    }

    @ViewBuilder
    private func statusNotices(_ host: Host) -> some View {
        if let error = store.error {
            notice(error, symbol: "wifi.exclamationmark")
        }
        if host.hasMetricsWarning {
            notice(host.statusNote(), symbol: "exclamationmark.triangle")
        } else if host.liveMetrics == nil {
            notice(host.statusNote(), symbol: "clock")
        }
    }

    @ViewBuilder
    private func metricsBlocks(_ metrics: Metrics, wide: Bool) -> some View {
        if wide {
            HStack(alignment: .top, spacing: 14) {
                cpuSection(metrics)
                memorySection(metrics)
            }
            .id("cpu")
        } else {
            cpuSection(metrics).id("cpu")
            memorySection(metrics).id("memory")
        }
        if let gpus = metrics.gpus, !gpus.isEmpty {
            gpuSection(gpus).id("gpus")
        } else if let gpuError = metrics.gpuError, !gpuError.isEmpty {
            notice("GPU metrics unavailable: \(gpuError)", symbol: "exclamationmark.triangle").id("gpus")
        }
    }

    private var hardwareButton: some View {
        Button {
            hardwarePresented = true
        } label: {
            HStack {
                Label("Hardware & exact values", systemImage: "info.circle")
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
            }
            .font(.subheadline)
            .foregroundStyle(.primary)
            .card()
        }
        .buttonStyle(.plain)
    }

    private func header(_ host: Host) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                StatusDot(status: host.status, size: 10)
                Text(host.statusLabel)
                    .font(.subheadline.weight(.semibold))
                Text("·")
                    .foregroundStyle(.tertiary)
                Text(host.metaSummary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(host.fleetState.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(host.fleetState == .running ? BleetStyle.mint : .secondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(BleetStyle.surface2, in: Capsule())
            }
            if let address = host.address, !address.isEmpty {
                Text(address)
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
            }
            HStack(spacing: 14) {
                Text("Network: \(reachability(host.networkOnline))")
                Text("SSH: \(reachability(host.sshOnline))")
                if let date = Snapshot.date(host.metrics?.collectedAt) {
                    Spacer()
                    Text("Measured \(date.formatted(date: .omitted, time: .standard))")
                        .monospacedDigit()
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .card()
    }

    private func reachability(_ online: Bool?) -> String {
        online.map { $0 ? "reachable" : "unreachable" } ?? "unknown"
    }

    private func notice(_ text: String, symbol: String, tint: Color = BleetStyle.warning) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(BleetStyle.panel, in: RoundedRectangle(cornerRadius: 11))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2).fill(tint).frame(width: 3).padding(.vertical, 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 11).strokeBorder(BleetStyle.hairline, lineWidth: 1)
            }
    }

    private func actions(_ host: Host) -> some View {
        let canConnect = !store.demo && host.canConnectTerminal
        return VStack(spacing: 10) {
            if host.canConnectTerminal {
                HStack(spacing: 10) {
                    Button {
                        store.openTerminal(host, mode: "monitor")
                    } label: {
                        Label("Monitor", systemImage: "waveform.path.ecg")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
                    .disabled(!canConnect)

                    Button {
                        store.openTerminal(host, mode: "shell")
                    } label: {
                        Label("Terminal", systemImage: "terminal")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canConnect)
                }
            }

            if host.canPairT3 || host.t3Url != nil {
                HStack(spacing: 10) {
                    if host.canPairT3 {
                        Button {
                            Task { await store.pair(hostID: host.id) }
                        } label: {
                            Label(
                                store.pairingBusy && store.pairingHostID == host.id ? "Pairing…" : "Pair T3 Code",
                                systemImage: "qrcode"
                            )
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!canConnect || store.pairingBusy)
                    }
                    if let string = host.t3Url, let url = URL(string: string), url.scheme == "https" {
                        Link(destination: url) {
                            Label("Open T3", systemImage: "arrow.up.right.square")
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.bordered)
                        .disabled(store.demo)
                    }
                }
            }
        }
    }

    private func t3Section(_ t3: T3Activity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("T3 Activity").font(.subheadline.weight(.semibold))
                Spacer()
                if t3.error != nil {
                    Text("Unavailable").font(.caption).foregroundStyle(.secondary)
                } else if t3.stale == true {
                    Text("Stale").font(.caption).foregroundStyle(BleetStyle.warning)
                } else {
                    let running = t3.running ?? 0
                    let waiting = t3.waiting ?? 0
                    Text("\(running) running · \(waiting) waiting")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(waiting > 0 ? BleetStyle.warning : (running > 0 ? BleetStyle.mint : .secondary))
                }
            }
            if t3.error == nil, t3.stale != true {
                InlineThreadsList(threads: t3.threads ?? [])
            }
        }
        .card()
    }

    private func cpuSection(_ metrics: Metrics) -> some View {
        let cpu = metrics.cpu
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("CPU").font(.subheadline.weight(.semibold))
                Spacer()
                Text(MetricFormat.percent(cpu?.usagePercent))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(BleetStyle.mint)
            }
            if let name = cpu?.name {
                Text(name).font(.caption).foregroundStyle(.secondary)
            }
            if cpu?.hasPerCoreLoad == true, let cores = cpu?.cores, !cores.isEmpty {
                CPUHeatmap(cores: cores, selected: store.selection.coreID) {
                    store.selection.coreID = $0
                }
                if let core = cores.first(where: { $0.id == store.selection.coreID }) {
                    HStack {
                        Text("Core \(core.index.map(String.init) ?? core.id)")
                            .fontWeight(.medium)
                        if let ids = core.logicalIds, !ids.isEmpty {
                            Text("· logical \(ids.map(String.init).joined(separator: ", "))")
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(MetricFormat.percent(core.usagePercent))
                            .foregroundStyle(BleetStyle.mint)
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .padding(.top, 2)
                }
                Text("\(cores.count) \(cpu?.topologyLabel ?? "cores")")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            } else {
                CompactMeterBar(
                    label: nil,
                    fraction: cpu?.usagePercent.map { min(1, max(0, $0 / 100)) },
                    valueText: MetricFormat.percent(cpu?.usagePercent)
                )
            }
        }
        .card()
    }

    private func memorySection(_ metrics: Metrics) -> some View {
        let dedicatedGPUs = (metrics.gpus ?? []).filter { !$0.usesUnifiedMemory }
        return VStack(spacing: 14) {
            MemoryBar(
                title: metrics.memory?.kind == "unified" ? "Unified memory" : "RAM",
                used: metrics.memory?.usedBytes,
                total: metrics.memory?.totalBytes
            )
            if metrics.memory?.kind != "unified" {
                ForEach(dedicatedGPUs) { gpu in
                    MemoryBar(
                        title: "VRAM · \(gpu.label)",
                        used: gpu.memoryUsedBytes,
                        total: gpu.memoryTotalBytes
                    )
                }
            }
        }
        .card()
    }

    private func gpuSection(_ gpus: [GPU]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 260 : 165), spacing: 12)],
            alignment: .leading,
            spacing: 12
        ) {
            ForEach(gpus) { gpu in
                Button {
                    store.selection.gpuID = gpu.id
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(gpu.label).font(.subheadline.weight(.semibold))
                            Spacer()
                            if gpu.isTraining {
                                Text("Training")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(BleetStyle.mint)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(BleetStyle.surface2, in: Capsule())
                            } else if gpu.id == store.selection.gpuID {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(BleetStyle.mint)
                                    .font(.caption)
                            }
                        }
                        Text(gpu.name ?? "GPU")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        if gpu.usesUnifiedMemory {
                            Text("Integrated · usage not reported")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .padding(.vertical, 12)
                        } else {
                            GPUGauge(usage: gpu.usagePercent)
                                .frame(maxHeight: 130)
                                .frame(maxWidth: .infinity)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(MetricFormat.memoryRatio(used: gpu.memoryUsedBytes, total: gpu.memoryTotalBytes))
                                    .lineLimit(1)
                                let sensors = [
                                    gpu.temperatureC.map { "\(Int($0.rounded())) °C" },
                                    gpu.powerW.map { "\(Int($0.rounded())) W" },
                                ].compactMap { $0 }.joined(separator: " · ")
                                if !sensors.isEmpty {
                                    Text(sensors)
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                }
                            }
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        }
                    }
                    .card()
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .strokeBorder(gpu.id == store.selection.gpuID ? BleetStyle.mint.opacity(0.45) : .clear, lineWidth: 1)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}
