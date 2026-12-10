import Foundation

public struct Snapshot: Codable, Sendable {
    public var collectedAt: String?
    public var gateway: GatewayInfo?
    public var sources: [DiscoverySource]?
    public var hosts: [Host]
    public var events: [SourceMessage]?
    public var errors: [SourceMessage]?

    public init(
        collectedAt: String? = nil,
        gateway: GatewayInfo? = nil,
        sources: [DiscoverySource]? = nil,
        hosts: [Host],
        events: [SourceMessage]? = nil,
        errors: [SourceMessage]? = nil
    ) {
        self.collectedAt = collectedAt
        self.gateway = gateway
        self.sources = sources
        self.hosts = hosts
        self.events = events
        self.errors = errors
    }

    public func host(id: String?) -> Host? {
        guard let id else { return hosts.first }
        return hosts.first { $0.id == id }
    }
    public static func decode(_ data: Data) throws -> Snapshot {
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Snapshot.self, from: data)
    }
    public static func date(_ string: String?) -> Date? {
        guard let string else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = formatter.date(from: string) { return value }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: string)
    }
    public static func isStale(_ timestamp: String?, now: Date = Date()) -> Bool {
        guard let date = date(timestamp) else { return true }
        return now.timeIntervalSince(date) > 30
    }
}

public struct GatewayInfo: Codable, Sendable {
    public var id: String?
    public var name: String?
    public var version: String?
}

public struct DiscoverySource: Codable, Identifiable, Sendable {
    public var id: String
    public var status: String?
    public var message: String?
    public var checkedAt: String?
    public var hosts: Int?
    public var displayName: String {
        switch id {
        case "tailscale": "Tailscale"
        case "zerotier": "ZeroTier"
        case "configured": "Configured"
        default: id.capitalized
        }
    }
}

public struct T3Activity: Codable, Sendable {
    public var installed: Bool?
    public var running: Int?
    public var waiting: Int?
    public var threads: [T3Thread]?
    public var error: String?
    public var collectedAt: String?
    public var stale: Bool?

    public init(
        installed: Bool? = nil,
        running: Int? = nil,
        waiting: Int? = nil,
        threads: [T3Thread]? = nil,
        error: String? = nil,
        collectedAt: String? = nil,
        stale: Bool? = nil
    ) {
        self.installed = installed
        self.running = running
        self.waiting = waiting
        self.threads = threads
        self.error = error
        self.collectedAt = collectedAt
        self.stale = stale
    }
}

public struct T3Thread: Codable, Sendable {
    public var title: String?
    public var project: String?
    public var provider: String?
    public var model: String?
    public var startedAt: String?
    public var delegated: Bool?
    public var running: Bool?
    public var waiting: Bool?

    public var providerLabel: String? {
        guard let provider, !provider.isEmpty else { return nil }
        switch provider {
        case "claudeAgent": return "Claude"
        case "codex": return "Codex"
        case "gemini": return "Gemini"
        case "antigravity": return "Antigravity"
        case "opencode": return "OpenCode"
        default: return provider
        }
    }
}

public struct Host: Codable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var address: String?
    public var source: String?
    public var network: String?
    public var os: String?
    public var collector: String?
    public var enabled: Bool?
    public var hidden: Bool?
    public var magicDns: String?
    public var status: String?
    public var sshOnline: Bool?
    public var networkOnline: Bool?
    public var isT3: Bool?
    public var t3Url: String?
    public var lastSeen: String?
    public var metricsError: String?
    public var capabilities: [String]?
    public var metrics: Metrics?
    public var t3: T3Activity?

    public init(
        id: String,
        name: String,
        address: String? = nil,
        source: String? = nil,
        network: String? = nil,
        os: String? = nil,
        collector: String? = nil,
        enabled: Bool? = nil,
        hidden: Bool? = nil,
        magicDns: String? = nil,
        status: String? = nil,
        sshOnline: Bool? = nil,
        networkOnline: Bool? = nil,
        isT3: Bool? = nil,
        t3Url: String? = nil,
        lastSeen: String? = nil,
        metricsError: String? = nil,
        capabilities: [String]? = nil,
        metrics: Metrics? = nil,
        t3: T3Activity? = nil
    ) {
        self.id = id
        self.name = name
        self.address = address
        self.source = source
        self.network = network
        self.os = os
        self.collector = collector
        self.enabled = enabled
        self.hidden = hidden
        self.magicDns = magicDns
        self.status = status
        self.sshOnline = sshOnline
        self.networkOnline = networkOnline
        self.isT3 = isT3
        self.t3Url = t3Url
        self.lastSeen = lastSeen
        self.metricsError = metricsError
        self.capabilities = capabilities
        self.metrics = metrics
        self.t3 = t3
    }

    public func gpu(id: String?) -> GPU? {
        guard let id else { return metrics?.gpus?.first }
        return metrics?.gpus?.first { $0.id == id }
    }

    /// Fresh hardware readings only: a stale sample gives way to its error and last measurement time.
    public var liveMetrics: Metrics? {
        guard hidden != true, status == "online", let metrics, metrics.stale != true else { return nil }
        return metrics
    }
    public var isOnlineOrDegraded: Bool { status == "online" || status == "degraded" }
    public var isT3Capable: Bool { isT3 == true || capabilities?.contains("t3") == true }
    public var canConnectTerminal: Bool { status != "offline" && enabled != false && collector != "none" }
    public var canPairT3: Bool { canConnectTerminal && isT3Capable }
    public var isWorkingT3: Bool {
        guard status != "offline", let t3, t3.stale != true, t3.error == nil else { return false }
        return (t3.running ?? 0) > 0
    }
    public var isWaitingT3: Bool {
        guard status != "offline", let t3, t3.stale != true, t3.error == nil else { return false }
        return (t3.waiting ?? 0) > 0
    }
    public var hasActiveT3Threads: Bool { isWorkingT3 || isWaitingT3 }
    public var trainingGPUs: [GPU] { (liveMetrics?.gpus ?? []).filter(\.isTraining) }
    public var hasDedicatedGPU: Bool { (metrics?.gpus ?? []).contains(where: \.isDedicated) }

    public var fleetState: HostState {
        if status == "offline" { return .off }
        if isWorkingT3 || isWaitingT3 || !trainingGPUs.isEmpty { return .running }
        return .idle
    }

    public var cpuLoad: Double? { liveMetrics?.cpu?.usagePercent }
    public var gpuLoad: Double? {
        let values = (liveMetrics?.gpus ?? []).compactMap(\.usagePercent)
        return values.max()
    }
    public var ramLoad: Double? {
        guard let memory = liveMetrics?.memory,
              let used = memory.usedBytes,
              let total = memory.totalBytes,
              total > 0 else { return nil }
        return (used / total) * 100
    }

    public var networkLabel: String {
        switch source {
        case "tailscale": return "Tailscale"
        case "zerotier": return "ZeroTier · \(network ?? "network")"
        case "configured": return "Configured"
        case let value?: return value.capitalized
        case nil: return "Private network"
        }
    }

    public var metaSummary: String {
        [os ?? metrics?.platform, networkLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    public var statusLabel: String {
        switch status {
        case "online": "Online"
        case "offline": "Offline"
        case "degraded": "Stale"
        default: "Unconfirmed"
        }
    }

    public var hasMetricsWarning: Bool {
        liveMetrics == nil && metricsError != nil && status != "offline" && collector != "none" && hidden != true
    }

    public func statusNote(now: Date = Date()) -> String {
        if hidden == true { return "Hidden in all apps" }
        if hasMetricsWarning, let raw = metricsError {
            let text = Self.friendlyReason(raw)
            if let measured = MetricFormat.relativeTime(metrics?.collectedAt, now: now) {
                return "\(text) · last \(measured)"
            }
            return text
        }
        if status == "offline" {
            if let seen = MetricFormat.relativeTime(lastSeen, now: now) { return "Last seen \(seen)" }
            return "Offline"
        }
        if collector == "none" {
            return os.map { "No metrics (\($0))" } ?? "No metrics"
        }
        if let measured = MetricFormat.relativeTime(metrics?.collectedAt, now: now) {
            return "Last measured \(measured)"
        }
        return "No readings yet"
    }

    public static func friendlyReason(_ raw: String) -> String {
        let mappings: [(String, String)] = [
            ("SSH key not authorized", "Missing bleetd SSH key (fleet profile)"),
            ("SSH host key changed", "SSH host key changed; collection paused"),
            ("SSH unreachable", "SSH unreachable"),
            ("python3 is not installed", "python3 not installed"),
            ("collection paused", "Collection paused after repeated errors"),
            ("hardware collection unavailable", "Hardware collection unavailable"),
            ("host proc/sys mounts unavailable", "Host counters unavailable"),
            ("remote command failed", "Remote measurement failed"),
        ]
        for (prefix, friendly) in mappings where raw.hasPrefix(prefix) {
            return friendly
        }
        return raw
    }
}

public struct Metrics: Codable, Sendable {
    public var collectedAt: String?
    public var platform: String?
    public var stale: Bool?
    public var gpuError: String?
    public var metricsSource: String?
    public var cpu: CPU?
    public var memory: Memory?
    public var gpus: [GPU]?

    public init(
        collectedAt: String? = nil,
        platform: String? = nil,
        stale: Bool? = nil,
        gpuError: String? = nil,
        metricsSource: String? = nil,
        cpu: CPU? = nil,
        memory: Memory? = nil,
        gpus: [GPU]? = nil
    ) {
        self.collectedAt = collectedAt
        self.platform = platform
        self.stale = stale
        self.gpuError = gpuError
        self.metricsSource = metricsSource
        self.cpu = cpu
        self.memory = memory
        self.gpus = gpus
    }
}

public struct CPU: Codable, Sendable {
    public var name: String?
    public var physicalCores: Int?
    public var logicalCores: Int?
    public var usagePercent: Double?
    public var cores: [Core]?
    public var topologyLabel: String { physicalCores == nil ? "logical cores" : "physical cores" }
    public var hasPerCoreLoad: Bool { (cores ?? []).contains { $0.usagePercent != nil } }

    public init(
        name: String? = nil,
        physicalCores: Int? = nil,
        logicalCores: Int? = nil,
        usagePercent: Double? = nil,
        cores: [Core]? = nil
    ) {
        self.name = name
        self.physicalCores = physicalCores
        self.logicalCores = logicalCores
        self.usagePercent = usagePercent
        self.cores = cores
    }
}

public struct Core: Codable, Identifiable, Sendable {
    public var id: String
    public var index: Int?
    public var usagePercent: Double?
    public var logicalIds: [Int]?
    public var state: String?
}

public struct Memory: Codable, Sendable {
    public var totalBytes: Double?
    public var usedBytes: Double?
    public var kind: String?

    public init(totalBytes: Double? = nil, usedBytes: Double? = nil, kind: String? = nil) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.kind = kind
    }
}

public struct GPU: Codable, Identifiable, Sendable {
    public static let busyGPUPercent: Double = 30
    public static let busyVRAMPercent: Double = 10

    public var id: String
    public var index: Int?
    public var name: String?
    public var usagePercent: Double?
    public var memoryTotalBytes: Double?
    public var memoryUsedBytes: Double?
    public var temperatureC: Double?
    public var powerW: Double?
    public var memoryKind: String?

    public init(
        id: String,
        index: Int? = nil,
        name: String? = nil,
        usagePercent: Double? = nil,
        memoryTotalBytes: Double? = nil,
        memoryUsedBytes: Double? = nil,
        temperatureC: Double? = nil,
        powerW: Double? = nil,
        memoryKind: String? = nil
    ) {
        self.id = id
        self.index = index
        self.name = name
        self.usagePercent = usagePercent
        self.memoryTotalBytes = memoryTotalBytes
        self.memoryUsedBytes = memoryUsedBytes
        self.temperatureC = temperatureC
        self.powerW = powerW
        self.memoryKind = memoryKind
    }

    public var label: String { index.map { "GPU \($0)" } ?? "GPU" }
    public var shortLabel: String { index.map { "G\($0)" } ?? "GPU" }
    public var usesUnifiedMemory: Bool { memoryKind == "unified" }
    public var isDedicated: Bool { memoryKind == "dedicated" }
    public var dedicatedMemoryFraction: Double? { usesUnifiedMemory ? nil : MetricFormat.fraction(used: memoryUsedBytes, total: memoryTotalBytes) }
    public var isTraining: Bool {
        guard let usage = usagePercent, usage >= Self.busyGPUPercent,
              let used = memoryUsedBytes, let total = memoryTotalBytes, total > 0 else { return false }
        return (used / total) * 100 >= Self.busyVRAMPercent
    }
}

public struct SourceMessage: Codable, Sendable {
    public var source: String?
    public var message: String?
    public var timestamp: String?
    public var hostId: String?
    public var type: String?
}

public enum HostState: String, CaseIterable, Identifiable, Sendable {
    case running, idle, off
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .running: "Running"
        case .idle: "Idle"
        case .off: "Off"
        }
    }
    public var subtitle: String {
        switch self {
        case .running: "T3 threads or GPU training"
        case .idle: "Online, no active work"
        case .off: "Offline"
        }
    }
}

public enum FleetFilter: String, CaseIterable, Identifiable, Sendable {
    case all, online, t3, gpu
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .all: "All"
        case .online: "Online"
        case .t3: "T3"
        case .gpu: "GPU"
        }
    }
}

public enum FleetGrouping: String, CaseIterable, Identifiable, Sendable {
    case state, network, none
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .state: "By state"
        case .network: "By network"
        case .none: "No groups"
        }
    }
}

public enum FleetSort: String, CaseIterable, Identifiable, Sendable {
    case name, cpu, gpu, ram
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .name: "Name"
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .ram: "RAM"
        }
    }
}

public struct FleetSection: Identifiable, Sendable {
    public var id: String
    public var title: String
    public var subtitle: String?
    public var state: HostState?
    public var hosts: [Host]
}

public struct FleetSummary: Sendable {
    public var total: Int
    public var online: Int
    public var runningHosts: Int
    public var runningThreads: Int
    public var waitingThreads: Int
    public var waitingHostNames: [String]
    public var measuredGPUs: Int
    public var trainingGPUs: Int
}

public enum FleetQuery {
    public static func summary(hosts: [Host]) -> FleetSummary {
        let shown = hosts.filter { $0.hidden != true }
        let online = shown.filter(\.isOnlineOrDegraded).count
        let running = shown.filter { $0.fleetState == .running }
        let threads = shown.filter(\.isWorkingT3).reduce(0) { $0 + ($1.t3?.running ?? 0) }
        let waitingHosts = shown.filter(\.isWaitingT3)
        let waitingThreads = waitingHosts.reduce(0) { $0 + ($1.t3?.waiting ?? 0) }
        let gpus = shown.flatMap { $0.liveMetrics?.gpus ?? [] }.filter { $0.usagePercent != nil }
        let training = gpus.filter(\.isTraining).count
        return FleetSummary(
            total: shown.count,
            online: online,
            runningHosts: running.count,
            runningThreads: threads,
            waitingThreads: waitingThreads,
            waitingHostNames: waitingHosts.map(\.name),
            measuredGPUs: gpus.count,
            trainingGPUs: training
        )
    }

    public static func matches(_ host: Host, search: String, filter: FleetFilter) -> Bool {
        if host.hidden == true { return false }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let haystack = [host.name, host.address, host.os, host.network, host.source]
                .compactMap { $0 }
                .joined(separator: " ")
            if !haystack.localizedCaseInsensitiveContains(query) { return false }
        }
        switch filter {
        case .all: return true
        case .online: return host.isOnlineOrDegraded
        case .t3: return host.isT3Capable
        case .gpu: return host.hasDedicatedGPU
        }
    }

    public static func sorted(_ hosts: [Host], by sort: FleetSort) -> [Host] {
        hosts.sorted { a, b in
            let nameOrder: () -> Bool = {
                let cmp = a.name.localizedStandardCompare(b.name)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return a.id < b.id
            }
            let value: (Host) -> Double?
            switch sort {
            case .name: return nameOrder()
            case .cpu: value = \.cpuLoad
            case .gpu: value = \.gpuLoad
            case .ram: value = \.ramLoad
            }
            switch (value(a), value(b)) {
            case (nil, nil): return nameOrder()
            case (nil, _): return false
            case (_, nil): return true
            case let (x?, y?): return x == y ? nameOrder() : x > y
            }
        }
    }

    public static func sections(
        hosts: [Host],
        search: String = "",
        filter: FleetFilter = .all,
        grouping: FleetGrouping = .state,
        sort: FleetSort = .name
    ) -> [FleetSection] {
        let filtered = sorted(hosts.filter { matches($0, search: search, filter: filter) }, by: sort)
        guard !filtered.isEmpty else { return [] }
        switch grouping {
        case .none:
            return [FleetSection(id: "all", title: "All machines", subtitle: nil, state: nil, hosts: filtered)]
        case .network:
            var order: [String] = []
            var buckets: [String: [Host]] = [:]
            for host in filtered {
                let key = host.networkLabel
                if buckets[key] == nil { order.append(key) }
                buckets[key, default: []].append(host)
            }
            return order.map { key in
                FleetSection(id: "net:\(key)", title: key, subtitle: nil, state: nil, hosts: buckets[key] ?? [])
            }
        case .state:
            return HostState.allCases.compactMap { state in
                let members = filtered.filter { $0.fleetState == state }
                guard !members.isEmpty else { return nil }
                return FleetSection(id: "state:\(state.rawValue)", title: state.title, subtitle: state.subtitle, state: state, hosts: members)
            }
        }
    }
}

public struct Selection: Sendable {
    public var hostID: String?
    public var gpuID: String?
    public var coreID: String?
    public init(hostID: String? = nil, gpuID: String? = nil, coreID: String? = nil) { self.hostID = hostID; self.gpuID = gpuID; self.coreID = coreID }
    public mutating func reconcile(_ snapshot: Snapshot) {
        // Keep identities through temporary empty snapshots and window changes.
        if hostID == nil { hostID = snapshot.hosts.first?.id }
        guard let host = snapshot.hosts.first(where: { $0.id == hostID }) else { return }
        if gpuID == nil { gpuID = host.metrics?.gpus?.first?.id }
    }
}

public enum MetricFormat {
    public static func percent(_ value: Double?) -> String { value.map { String(format: "%.0f%%", $0) } ?? "—" }
    public static func fraction(used: Double?, total: Double?) -> Double? {
        guard let used, let total, total > 0, used >= 0 else { return nil }
        return min(1, max(0, used / total))
    }
    public static func bytes(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%.1f GiB", value / 1_073_741_824)
    }
    public static func gibNumber(_ value: Double?) -> String {
        guard let value else { return "—" }
        let gib = value / 1_073_741_824
        return gib >= 100 ? String(format: "%.0f", gib) : String(format: "%.1f", gib)
    }
    public static func memoryRatio(used: Double?, total: Double?, unit: String = "GiB") -> String {
        guard let total, total > 0 else { return "—" }
        return "\(gibNumber(used))/\(gibNumber(total)) \(unit)"
    }
    public static func exactBytes(_ value: Double?) -> String {
        guard let value else { return "Unknown" }
        return value.formatted(.number.precision(.fractionLength(0))) + " bytes"
    }
    public static func relativeTime(_ iso: String?, now: Date = Date()) -> String? {
        guard let date = Snapshot.date(iso) else { return nil }
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return "\(Int(seconds.rounded()))s ago" }
        if seconds < 3600 { return "\(Int((seconds / 60).rounded()))m ago" }
        if seconds < 86400 { return "\(Int((seconds / 3600).rounded()))h ago" }
        return "\(Int((seconds / 86400).rounded()))d ago"
    }
}

public struct TerminalFrame: Codable, Sendable {
    public var type: String
    public var data: String?
    public var cols: Int?
    public var rows: Int?
    public var status: Int?
    public var message: String?
    public init(type: String, data: String? = nil, cols: Int? = nil, rows: Int? = nil) { self.type = type; self.data = data; self.cols = cols; self.rows = rows }
}
