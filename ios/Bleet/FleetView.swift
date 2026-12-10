import SwiftUI

private enum FleetLayout {
    static let machineMinWidth: CGFloat = 142
    static let activityWidth: CGFloat = 122
    static let cpuWidth: CGFloat = 128
    static let ramWidth: CGFloat = 112
    static let gpuWidth: CGFloat = 178
    static let chevronWidth: CGFloat = 10
    static let columnSpacing: CGFloat = 10
    static let rowPadding: CGFloat = 12
    static let pagePadding: CGFloat = 20
    /// Derived from column widths, spacing, and padding so unfolded iPhone Duo (~833pt safe width)
    /// and portrait/landscape iPad (834pt+) render the aligned table without clipping.
    static let wideBreakpoint: CGFloat =
        machineMinWidth + activityWidth + cpuWidth + ramWidth + gpuWidth + chevronWidth
        + columnSpacing * 5 + rowPadding * 2 + pagePadding * 2 + 4 // 810pt
}

struct FleetListView: View {
    @Bindable var store: AppStore
    @State private var hardwareHost: Host?

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= FleetLayout.wideBreakpoint
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    metaHeader
                    if store.demo {
                        banner("DEMO · Bundled example fleet", symbol: "square.grid.2x2", tint: BleetStyle.mint)
                    }
                    if let error = store.error {
                        banner(error, symbol: "wifi.exclamationmark", tint: BleetStyle.warning)
                    }
                    if !store.demo, let collectedAt = store.snapshot?.collectedAt, Snapshot.isStale(collectedAt) {
                        banner("Saved snapshot · last updated \(MetricFormat.relativeTime(collectedAt) ?? "earlier")", symbol: "clock", tint: BleetStyle.warning)
                    }
                    sourceNotices

                    if store.snapshot != nil {
                        SummaryTiles(summary: store.summary, wide: geometry.size.width >= 600)
                        FleetControlsBar(store: store, wide: geometry.size.width >= 600)
                        fleetContent(wide: wide)
                    } else {
                        ContentUnavailableView(
                            "Waiting for your fleet",
                            systemImage: "server.rack",
                            description: Text(store.error ?? "Connect to the private gateway to load your machines.")
                        )
                        .padding(.top, 40)
                    }
                }
                .padding(.horizontal, wide ? FleetLayout.pagePadding : 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
                .frame(maxWidth: 1400, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(BleetStyle.background)
            .refreshable { await store.refresh() }
        }
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { BleetWordmark(compact: true) }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Connection", systemImage: "network") { store.settingsPresented = true }
            }
        }
        .searchable(text: $store.search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search machines")
        .sheet(item: $hardwareHost) { host in HardwareView(host: host) }
    }

    @ViewBuilder
    private var sourceNotices: some View {
        if let sources = store.snapshot?.sources {
            ForEach(sources.filter { ($0.message ?? "").isEmpty == false }) { source in
                let suffix = source.status == "stale" ? " (showing last known list)" : ""
                banner("\(source.displayName): \(source.message ?? "")\(suffix)", symbol: "exclamationmark.triangle", tint: BleetStyle.warning)
            }
        } else if let errors = store.snapshot?.errors, !errors.isEmpty {
            ForEach(Array(errors.enumerated()), id: \.offset) { _, item in
                let label = item.source.map { "\($0.capitalized): \(item.message ?? "source unavailable")" } ?? (item.message ?? "A source is unavailable")
                banner(label, symbol: "exclamationmark.triangle", tint: BleetStyle.warning)
            }
        }
    }

    private var metaHeader: some View {
        HStack(spacing: 8) {
            if let gateway = store.snapshot?.gateway?.name {
                Text("\(gateway) · \(store.summary.total) \(store.summary.total == 1 ? "machine" : "machines")")
            } else if store.snapshot != nil {
                Text("\(store.summary.total) \(store.summary.total == 1 ? "machine" : "machines")")
            }
            Spacer()
            if let date = Snapshot.date(store.snapshot?.collectedAt) {
                Text("Updated \(date.formatted(date: .omitted, time: .shortened))")
                    .monospacedDigit()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func fleetContent(wide: Bool) -> some View {
        let sections = store.sections
        if sections.isEmpty {
            VStack(spacing: 12) {
                ContentUnavailableView(
                    "No matching machines",
                    systemImage: "magnifyingglass",
                    description: Text("No machines match the current search or filter.")
                )
                if store.filter != .all || !store.search.isEmpty {
                    Button("Reset filters") {
                        store.filter = .all
                        store.search = ""
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.top, 20)
        } else {
            if wide {
                wideColumnHeaders
            }
            ForEach(sections) { section in
                FleetSectionView(
                    section: section,
                    wide: wide,
                    store: store,
                    onInspectHardware: { hardwareHost = $0 }
                )
            }
        }
    }

    private var wideColumnHeaders: some View {
        HStack(spacing: FleetLayout.columnSpacing) {
            Text("MACHINE").frame(minWidth: FleetLayout.machineMinWidth, maxWidth: .infinity, alignment: .leading)
            Text("ACTIVITY").frame(width: FleetLayout.activityWidth, alignment: .leading)
            Text("CPU").frame(width: FleetLayout.cpuWidth, alignment: .leading)
            Text("RAM").frame(width: FleetLayout.ramWidth, alignment: .leading)
            Text("GPU · VRAM").frame(width: FleetLayout.gpuWidth, alignment: .leading)
            Spacer().frame(width: FleetLayout.chevronWidth)
        }
        .font(.system(size: 10.5, weight: .semibold))
        .tracking(0.5)
        .foregroundStyle(.tertiary)
        .padding(.horizontal, FleetLayout.rowPadding)
        .padding(.top, 4)
    }

    private func banner(_ text: String, symbol: String, tint: Color) -> some View {
        Label(text, systemImage: symbol)
            .font(.caption)
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(BleetStyle.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(tint)
                    .frame(width: 3)
                    .padding(.vertical, 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(BleetStyle.hairline, lineWidth: 1)
            }
    }
}

private struct SummaryTiles: View {
    let summary: FleetSummary
    let wide: Bool

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: wide ? 4 : 2)
        LazyVGrid(columns: columns, spacing: 10) {
            tile(
                label: "Online",
                value: "\(summary.online)",
                suffix: " / \(summary.total)",
                sub: "\(max(0, summary.total - summary.online)) offline or unconfirmed",
                attention: false
            )
            tile(
                label: "Running",
                value: "\(summary.runningHosts)",
                suffix: summary.runningHosts == 1 ? " machine" : " machines",
                sub: "\(summary.runningThreads) T3 \(summary.runningThreads == 1 ? "thread" : "threads") active",
                attention: false
            )
            tile(
                label: "Waiting",
                value: "\(summary.waitingThreads)",
                suffix: nil,
                sub: summary.waitingHostNames.isEmpty ? "Nothing pending" : summary.waitingHostNames.joined(separator: ", "),
                attention: summary.waitingThreads > 0
            )
            tile(
                label: "GPU training",
                value: "\(summary.trainingGPUs)",
                suffix: " / \(summary.measuredGPUs)",
                sub: "≥ \(Int(GPU.busyGPUPercent))% & VRAM ≥ \(Int(GPU.busyVRAMPercent))%",
                attention: false
            )
        }
    }

    private func tile(label: String, value: String, suffix: String?, sub: String, attention: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text(value)
                    .font(.system(size: 22, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(attention ? BleetStyle.warning : .primary)
                if let suffix {
                    Text(suffix)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Text(sub)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BleetStyle.panel, in: RoundedRectangle(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(attention ? BleetStyle.warning.opacity(0.35) : BleetStyle.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct FleetControlsBar: View {
    @Bindable var store: AppStore
    let wide: Bool

    var body: some View {
        if wide {
            HStack(spacing: 8) {
                filterBar(expanded: false)
                groupMenu(expanded: false)
                sortMenu(expanded: false)
                Spacer(minLength: 0)
            }
        } else {
            VStack(spacing: 8) {
                filterBar(expanded: true)
                HStack(spacing: 8) {
                    groupMenu(expanded: true)
                    sortMenu(expanded: true)
                }
            }
        }
    }

    private func filterBar(expanded: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(FleetFilter.allCases) { item in
                let selected = store.filter == item
                Button {
                    store.filter = item
                } label: {
                    Text(item.title)
                        .font(.caption.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .primary : .secondary)
                        .frame(maxWidth: expanded ? .infinity : nil)
                        .padding(.horizontal, expanded ? 6 : 11)
                        .padding(.vertical, 6)
                        .background(selected ? BleetStyle.surface2 : .clear, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(BleetStyle.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(BleetStyle.hairline, lineWidth: 1) }
    }

    private func groupMenu(expanded: Bool) -> some View {
        Menu {
            Picker("Group", selection: $store.grouping) {
                ForEach(FleetGrouping.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            controlChip(prefix: "Group", value: store.grouping.title, icon: "square.stack.3d.up", expanded: expanded)
        }
    }

    private func sortMenu(expanded: Bool) -> some View {
        Menu {
            Picker("Sort", selection: $store.sort) {
                ForEach(FleetSort.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            controlChip(prefix: "Sort", value: store.sort.title, icon: "arrow.up.arrow.down", expanded: expanded)
        }
    }

    private func controlChip(prefix: String, value: String, icon: String, expanded: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(prefix)
                .foregroundStyle(.tertiary)
            Text(value)
                .foregroundStyle(.primary)
                .fontWeight(.medium)
                .lineLimit(1)
            if expanded { Spacer(minLength: 0) }
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
        }
        .font(.caption)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: expanded ? .infinity : nil)
        .background(BleetStyle.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(BleetStyle.hairline, lineWidth: 1) }
    }
}

private struct FleetSectionView: View {
    let section: FleetSection
    let wide: Bool
    @Bindable var store: AppStore
    let onInspectHardware: (Host) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                if let state = section.state {
                    sectionDot(state)
                }
                Text(section.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("\(section.hosts.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1.5)
                    .background(BleetStyle.surface2, in: Capsule())
                if let subtitle = section.subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4)

            VStack(spacing: 0) {
                ForEach(Array(section.hosts.enumerated()), id: \.element.id) { index, host in
                    if index > 0 {
                        Rectangle()
                            .fill(BleetStyle.hairline)
                            .frame(height: 1)
                    }
                    FleetHostRow(
                        host: host,
                        wide: wide,
                        expanded: store.expandedThreads.contains(host.id),
                        demo: store.demo,
                        pairingBusy: store.pairingBusy && store.pairingHostID == host.id,
                        onSelect: { store.open(host) },
                        onToggleThreads: { store.toggleThreads(for: host.id) },
                        onMonitor: { store.openTerminal(host, mode: "monitor") },
                        onShell: { store.openTerminal(host, mode: "shell") },
                        onPair: { Task { await store.pair(hostID: host.id) } },
                        onHardware: { onInspectHardware(host) }
                    )
                }
            }
            .background(BleetStyle.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(BleetStyle.hairline, lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private func sectionDot(_ state: HostState) -> some View {
        switch state {
        case .running:
            Circle().fill(BleetStyle.mint).frame(width: 8, height: 8)
        case .idle:
            Circle().fill(BleetStyle.good).frame(width: 8, height: 8)
        case .off:
            Circle().strokeBorder(BleetStyle.neutral, lineWidth: 1.5).frame(width: 8, height: 8)
        }
    }
}

private struct FleetHostRow: View {
    let host: Host
    let wide: Bool
    let expanded: Bool
    let demo: Bool
    let pairingBusy: Bool
    let onSelect: () -> Void
    let onToggleThreads: () -> Void
    let onMonitor: () -> Void
    let onShell: () -> Void
    let onPair: () -> Void
    let onHardware: () -> Void

    private var isOff: Bool { host.fleetState == .off }
    private var metrics: Metrics? { host.liveMetrics }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if wide {
                    wideRow
                } else {
                    compactRow
                }
            }
            .padding(.horizontal, FleetLayout.rowPadding)
            .padding(.vertical, isOff ? 9 : 11)
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)

            if expanded, host.hasActiveT3Threads, let t3 = host.t3 {
                InlineThreadsList(threads: t3.threads ?? [])
                    .padding(.leading, 32)
                    .padding(.trailing, 13)
                    .padding(.bottom, 11)
            }
        }
        .opacity(isOff ? 0.58 : 1)
        .overlay(alignment: .leading) {
            if host.isWaitingT3 {
                Rectangle()
                    .fill(BleetStyle.warning)
                    .frame(width: 3)
            }
        }
        .contextMenu {
            Button("Details", systemImage: "info.circle", action: onSelect)
            if !demo && host.canConnectTerminal {
                Button("Monitor (btop)", systemImage: "waveform.path.ecg", action: onMonitor)
                Button("Terminal (SSH)", systemImage: "terminal", action: onShell)
                if host.canPairT3 {
                    Button(pairingBusy ? "Pairing…" : "Pair T3 Code", systemImage: "qrcode", action: onPair)
                        .disabled(pairingBusy)
                }
            }
            Button("Hardware & exact values", systemImage: "cpu", action: onHardware)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(host.name), \(host.statusLabel), \(host.fleetState.title)")
    }

    // MARK: - Compact iPhone layout

    private var compactRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                StatusDot(status: host.status)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(host.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if host.isT3Capable {
                            t3Badge
                        }
                    }
                    Text(host.metaSummary)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 6)
                if isOff {
                    Text(MetricFormat.relativeTime(host.lastSeen) ?? "Offline")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                } else {
                    activityPills
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.quaternary)
            }

            if let metrics {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        CompactCPUStrip(cpu: metrics.cpu, showLabel: true)
                            .frame(maxWidth: .infinity)
                        CompactMeterBar(
                            label: metrics.memory?.kind == "unified" ? "MEM" : "RAM",
                            fraction: MetricFormat.fraction(used: metrics.memory?.usedBytes, total: metrics.memory?.totalBytes),
                            valueText: MetricFormat.memoryRatio(used: metrics.memory?.usedBytes, total: metrics.memory?.totalBytes, unit: "G")
                        )
                        .frame(maxWidth: .infinity)
                    }
                    compactGPULines(metrics.gpus ?? [])
                }
                .padding(.leading, 19)
            } else if !isOff {
                statusNoteView
                    .padding(.leading, 19)
            }
        }
    }

    // MARK: - Wide iPad layout (aligned table columns matching web PR #11)

    private var wideRow: some View {
        HStack(spacing: FleetLayout.columnSpacing) {
            HStack(spacing: 10) {
                StatusDot(status: host.status)
                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 6) {
                        Text(host.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if host.isT3Capable {
                            t3Badge
                        }
                    }
                    Text([host.metaSummary, host.address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: FleetLayout.machineMinWidth, maxWidth: .infinity, alignment: .leading)

            Group {
                if hasActivity {
                    activityPills
                } else {
                    Text(isOff ? "" : "—").font(.caption).foregroundStyle(.tertiary)
                }
            }
            .frame(width: FleetLayout.activityWidth, alignment: .leading)

            if let metrics {
                CompactCPUStrip(cpu: metrics.cpu, showLabel: false)
                    .frame(width: FleetLayout.cpuWidth, alignment: .leading)
                CompactMeterBar(
                    label: nil,
                    fraction: MetricFormat.fraction(used: metrics.memory?.usedBytes, total: metrics.memory?.totalBytes),
                    valueText: MetricFormat.memoryRatio(used: metrics.memory?.usedBytes, total: metrics.memory?.totalBytes, unit: "G")
                )
                .frame(width: FleetLayout.ramWidth, alignment: .leading)
                wideGPULines(metrics.gpus ?? [])
                    .frame(width: FleetLayout.gpuWidth, alignment: .leading)
            } else {
                statusNoteView
                    .frame(width: FleetLayout.cpuWidth + FleetLayout.ramWidth + FleetLayout.gpuWidth + FleetLayout.columnSpacing * 2, alignment: .leading)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.quaternary)
                .frame(width: FleetLayout.chevronWidth)
        }
    }

    // MARK: - Subviews

    private var t3Badge: some View {
        Text("T3")
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(BleetStyle.mint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(BleetStyle.surface2, in: Capsule())
    }

    private var hasActivity: Bool {
        if host.t3?.installed == true && host.status != "offline" { return true }
        return !host.trainingGPUs.isEmpty
    }

    @ViewBuilder
    private var activityPills: some View {
        HStack(spacing: 5) {
            if let t3 = host.t3, t3.installed == true, host.status != "offline" {
                if t3.error != nil {
                    staticPill("T3 unavailable")
                } else if t3.stale == true {
                    staticPill("T3 stale")
                } else {
                    let runningCount = t3.running ?? 0
                    let waitingCount = t3.waiting ?? 0
                    if runningCount > 0 {
                        Button(action: onToggleThreads) {
                            HStack(spacing: 5) {
                                Circle().fill(BleetStyle.mint).frame(width: 6, height: 6)
                                Text("\(runningCount) \(runningCount == 1 ? "thread" : "threads")")
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(BleetStyle.mint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(BleetStyle.surface2, in: RoundedRectangle(cornerRadius: 6))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(expanded ? BleetStyle.mint.opacity(0.5) : .clear, lineWidth: 1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(runningCount) active T3 threads, \(expanded ? "collapse" : "expand")")
                    }
                    if waitingCount > 0 {
                        Button(action: onToggleThreads) {
                            HStack(spacing: 4) {
                                Text("!").fontWeight(.heavy)
                                Text(runningCount > 0 ? "\(waitingCount)" : "Waiting · \(waitingCount)")
                                    .monospacedDigit()
                                    .lineLimit(1)
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(BleetStyle.warning)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(BleetStyle.surface2, in: RoundedRectangle(cornerRadius: 6))
                            .overlay {
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(expanded ? BleetStyle.warning.opacity(0.5) : .clear, lineWidth: 1)
                            }
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(waitingCount) T3 threads waiting for reply, \(expanded ? "collapse" : "expand")")
                    }
                    if (t3.running ?? 0) == 0 && (t3.waiting ?? 0) == 0 {
                        staticPill("T3 idle")
                    }
                }
            }
            let busy = host.trainingGPUs
            if !host.isWorkingT3 && !host.isWaitingT3, let maxUsage = busy.compactMap(\.usagePercent).max() {
                HStack(spacing: 5) {
                    Circle().fill(BleetStyle.mint).frame(width: 6, height: 6)
                    Text("GPU \(Int(maxUsage.rounded()))%").monospacedDigit()
                }
                .font(.caption2.weight(.medium))
                .foregroundStyle(BleetStyle.mint)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(BleetStyle.surface2, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func staticPill(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(BleetStyle.surface2, in: RoundedRectangle(cornerRadius: 6))
            .lineLimit(1)
    }

    @ViewBuilder
    private func compactGPULines(_ gpus: [GPU]) -> some View {
        let dedicated = gpus.filter { !$0.usesUnifiedMemory }
        if !dedicated.isEmpty {
            VStack(spacing: 4) {
                ForEach(dedicated) { gpu in
                    HStack(spacing: 12) {
                        CompactMeterBar(
                            label: gpu.shortLabel,
                            fraction: gpu.usagePercent.map { min(1, max(0, $0 / 100)) },
                            valueText: MetricFormat.percent(gpu.usagePercent)
                        )
                        .frame(maxWidth: .infinity)
                        CompactMeterBar(
                            label: "VRAM",
                            fraction: gpu.dedicatedMemoryFraction,
                            valueText: MetricFormat.memoryRatio(used: gpu.memoryUsedBytes, total: gpu.memoryTotalBytes, unit: "G")
                        )
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func wideGPULines(_ gpus: [GPU]) -> some View {
        if gpus.isEmpty {
            Text("—").font(.caption).foregroundStyle(.tertiary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(gpus) { gpu in
                    if gpu.usesUnifiedMemory {
                        Text("Integrated · usage unavailable")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    } else {
                        HStack(spacing: 8) {
                            CompactMeterBar(
                                label: gpu.shortLabel,
                                fraction: gpu.usagePercent.map { min(1, max(0, $0 / 100)) },
                                valueText: MetricFormat.percent(gpu.usagePercent)
                            )
                            CompactMeterBar(
                                label: nil,
                                fraction: gpu.dedicatedMemoryFraction,
                                valueText: MetricFormat.memoryRatio(used: gpu.memoryUsedBytes, total: gpu.memoryTotalBytes, unit: "")
                                    .trimmingCharacters(in: .whitespaces)
                            )
                        }
                    }
                }
            }
        }
    }

    private var statusNoteView: some View {
        HStack(spacing: 5) {
            if host.hasMetricsWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(BleetStyle.warning)
            }
            Text(host.statusNote())
                .font(.caption2)
                .foregroundStyle(host.hasMetricsWarning ? .secondary : .tertiary)
                .lineLimit(2)
        }
    }
}

struct InlineThreadsList: View {
    let threads: [T3Thread]

    var body: some View {
        if threads.isEmpty {
            Text("No active threads.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(threads.enumerated()), id: \.offset) { _, thread in
                    VStack(alignment: .leading, spacing: 2) {
                        Text((thread.title ?? "").isEmpty ? "(untitled)" : (thread.title ?? ""))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        HStack(spacing: 0) {
                            Text(threadMeta(thread))
                                .foregroundStyle(.tertiary)
                            if thread.waiting == true {
                                Text(" · waiting for reply")
                                    .foregroundStyle(BleetStyle.warning)
                            }
                        }
                        .font(.caption2)
                        .lineLimit(1)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(BleetStyle.surface2, in: RoundedRectangle(cornerRadius: 7))
                }
            }
        }
    }

    private func threadMeta(_ thread: T3Thread) -> String {
        var parts: [String] = []
        if let project = thread.project, !project.isEmpty { parts.append(project) }
        if let provider = thread.providerLabel { parts.append(provider) }
        if let model = thread.model, !model.isEmpty { parts.append(model) }
        if thread.delegated == true { parts.append("subagent") }
        if thread.running == true, let started = MetricFormat.relativeTime(thread.startedAt) {
            parts.append("started \(started)")
        }
        return parts.joined(separator: " · ")
    }
}
