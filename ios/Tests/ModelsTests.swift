import XCTest
#if SWIFT_PACKAGE
@testable import BleetModels
#else
@testable import Bleet
#endif

final class ModelsTests: XCTestCase {
    var fixtureBundle: Bundle {
#if SWIFT_PACKAGE
        Bundle.module
#else
        Bundle(for: Self.self)
#endif
    }
    func fixture() throws -> Snapshot {
        try Snapshot.decode(Data(contentsOf: fixtureBundle.url(forResource: "snapshot.example", withExtension: "json")!))
    }
    func testContractDecodingPreservesZeroAndGPUIdentity() throws {
        let host = try XCTUnwrap(fixture().hosts.first)
        XCTAssertEqual(host.metrics?.cpu?.cores?.first?.usagePercent, 0)
        XCTAssertEqual(host.metrics?.gpus?.last?.id, "GPU-demo-1")
        XCTAssertEqual(host.metrics?.memory?.totalBytes, 137438953472)
    }
    func testUnknownValuesAreNotRenderedAsZero() {
        XCTAssertEqual(MetricFormat.percent(nil), "—")
        XCTAssertNil(MetricFormat.fraction(used: 0, total: 0))
        XCTAssertEqual(MetricFormat.fraction(used: 0, total: 100), 0)
    }
    func testFractionalAndWholeDatesAndStaleMeasurement() {
        XCTAssertNotNil(Snapshot.date("2026-11-15T02:00:00.123Z"))
        XCTAssertNotNil(Snapshot.date("2026-11-15T02:00:00Z"))
        XCTAssertTrue(Snapshot.isStale("2026-11-15T02:00:00Z", now: Date(timeIntervalSince1970: 1794708120)))
        XCTAssertTrue(Snapshot.isStale(nil))
    }
    func testSelectionSurvivesGPUReorderingAndMissingHost() throws {
        var snapshot = try fixture()
        snapshot.hosts[0].metrics?.gpus?.reverse()
        var selection = Selection(hostID: "ts:brak", gpuID: "GPU-demo-1", coreID: "0:5")
        selection.reconcile(snapshot)
        XCTAssertEqual(selection.gpuID, "GPU-demo-1")
        XCTAssertEqual(selection.coreID, "0:5")
        selection.reconcile(Snapshot(collectedAt: nil, hosts: [], events: nil, errors: nil))
        XCTAssertEqual(selection.hostID, "ts:brak")
    }
    func testExplicitResourceSelectionNeverSubstitutesAnotherMachineOrGPU() throws {
        var snapshot = try fixture()
        var dexter = snapshot.hosts[0]
        dexter.id = "ts:dexter"; dexter.name = "DEXTER"
        dexter.metrics?.gpus?[0].id = "GPU-dexter"
        snapshot.hosts.append(dexter)
        let brak = try XCTUnwrap(snapshot.host(id: "ts:brak"))
        XCTAssertNil(brak.gpu(id: "GPU-dexter"))
        XCTAssertNil(brak.gpu(id: "removed-gpu"))
        XCTAssertEqual(brak.gpu(id: nil)?.id, "GPU-demo-0")
        XCTAssertEqual(snapshot.host(id: "ts:dexter")?.gpu(id: "GPU-dexter")?.id, "GPU-dexter")
        XCTAssertNil(snapshot.host(id: "missing-host"))
        XCTAssertEqual(snapshot.host(id: nil)?.id, "ts:brak")
    }
    func testUnifiedMemoryIsNotCountedAsDedicatedVRAM() throws {
        let data = Data(#"{"collected_at":null,"hosts":[{"id":"m","name":"Mac","status":"online","metrics":{"memory":{"total_bytes":100,"used_bytes":50,"kind":"unified"},"gpus":[{"id":"apple","index":0,"memory_kind":"unified","memory_total_bytes":100,"memory_used_bytes":50}]}}]}"#.utf8)
        let host = try XCTUnwrap(Snapshot.decode(data).hosts.first)
        XCTAssertTrue(host.metrics?.gpus?.first?.usesUnifiedMemory == true)
        XCTAssertNil(host.metrics?.gpus?.first?.dedicatedMemoryFraction)
    }
    func testTerminalFramesKeepANSIAndResizeProtocol() throws {
        let frame = try JSONDecoder().decode(TerminalFrame.self, from: Data(#"{"type":"output","data":"\u001b[32mhello"}"#.utf8))
        XCTAssertEqual(frame.data, "\u{1b}[32mhello")
        let resize = try JSONSerialization.jsonObject(with: JSONEncoder().encode(TerminalFrame(type: "resize", cols: 100, rows: 30))) as! [String: Any]
        XCTAssertEqual(resize["cols"] as? Int, 100)
        XCTAssertNil(resize["data"])
    }
    func testV02SnapshotDecodesSourcesT3AndStaleMetrics() throws {
        let json = """
        {
          "collected_at": "2026-12-10T12:00:00Z",
          "gateway": {"id": "bleetd", "name": "ZORAK", "version": "0.2.0"},
          "sources": [{"id": "tailscale", "status": "ok", "message": null, "hosts": 2}],
          "hosts": [{
            "id": "ts:brak", "name": "BRAK", "source": "tailscale", "os": "linux",
            "collector": "ssh", "hidden": false, "status": "online", "is_t3": true,
            "t3": {
              "installed": true, "running": 2, "waiting": 1, "stale": false,
              "threads": [{"title": "Train", "project": "noctua", "provider": "claudeAgent", "model": "opus", "running": true, "waiting": true}]
            },
            "metrics": {"collected_at": "2026-12-10T11:50:00Z", "stale": true, "cpu": {"usage_percent": 90}}
          }]
        }
        """
        let snapshot = try Snapshot.decode(Data(json.utf8))
        XCTAssertEqual(snapshot.gateway?.name, "ZORAK")
        XCTAssertEqual(snapshot.sources?.first?.displayName, "Tailscale")
        let host = try XCTUnwrap(snapshot.hosts.first)
        XCTAssertEqual(host.os, "linux")
        XCTAssertNil(host.liveMetrics, "Stale metrics must not be exposed as live")
        XCTAssertEqual(host.t3?.threads?.first?.providerLabel, "Claude")
        XCTAssertTrue(host.isWorkingT3)
        XCTAssertTrue(host.isWaitingT3)
        XCTAssertEqual(host.fleetState, .running)
    }
    func testFleetStateGroupingFilteringAndSorting() {
        let training = Host(
            id: "ts:brak", name: "BRAK", source: "tailscale", os: "linux", status: "online", isT3: false,
            metrics: Metrics(stale: false, cpu: CPU(usagePercent: 40), memory: Memory(totalBytes: 100, usedBytes: 80, kind: "ram"),
                             gpus: [GPU(id: "g0", index: 0, usagePercent: 70, memoryTotalBytes: 100, memoryUsedBytes: 50, memoryKind: "dedicated")])
        )
        let desktopGPU = Host(
            id: "ts:dexter", name: "DEXTER", source: "tailscale", os: "linux", status: "online", isT3: true,
            metrics: Metrics(stale: false, cpu: CPU(usagePercent: 85), memory: Memory(totalBytes: 100, usedBytes: 20, kind: "ram"),
                             gpus: [GPU(id: "g1", index: 0, usagePercent: 36, memoryTotalBytes: 100, memoryUsedBytes: 3, memoryKind: "dedicated")]),
            t3: T3Activity(installed: true, running: 0, waiting: 0, stale: false)
        )
        let unknownHost = Host(id: "zt:1:abc", name: "alpha", source: "zerotier", network: "spinlock", status: "unknown")
        let offlineHost = Host(id: "ts:mac", name: "MacBook", source: "tailscale", os: "macos", status: "offline")
        let hiddenHost = Host(id: "ts:secret", name: "Hidden", source: "tailscale", hidden: true, status: "online")
        let all = [training, desktopGPU, unknownHost, offlineHost, hiddenHost]

        XCTAssertEqual(training.fleetState, .running)
        XCTAssertEqual(desktopGPU.fleetState, .idle, "Desktop GPU below 10% VRAM must stay idle")
        XCTAssertEqual(unknownHost.fleetState, .idle)
        XCTAssertEqual(offlineHost.fleetState, .off)

        let byState = FleetQuery.sections(hosts: all, grouping: .state, sort: .name)
        XCTAssertEqual(byState.map(\.state), [.running, .idle, .off])
        XCTAssertEqual(byState[0].hosts.map(\.id), ["ts:brak"])
        XCTAssertEqual(byState[1].hosts.map(\.id), ["zt:1:abc", "ts:dexter"])
        XCTAssertEqual(byState[2].hosts.map(\.id), ["ts:mac"])

        // Online filter excludes unknown & offline (matches web PR #11 S3 fix).
        let onlineOnly = FleetQuery.sections(hosts: all, filter: .online, grouping: .none, sort: .cpu)
        XCTAssertEqual(onlineOnly.first?.hosts.map(\.id), ["ts:dexter", "ts:brak"])

        // Sorting by CPU puts nil readings last, never treated as 0.
        let byCPU = FleetQuery.sections(hosts: all, grouping: .none, sort: .cpu).first?.hosts ?? []
        XCTAssertEqual(byCPU.map(\.id), ["ts:dexter", "ts:brak", "zt:1:abc", "ts:mac"])

        // Network grouping + search.
        let byNet = FleetQuery.sections(hosts: all, search: "spinlock", grouping: .network)
        XCTAssertEqual(byNet.map(\.title), ["ZeroTier · spinlock"])
        XCTAssertEqual(byNet.first?.hosts.map(\.id), ["zt:1:abc"])

        let summary = FleetQuery.summary(hosts: all)
        XCTAssertEqual(summary.total, 4)
        XCTAssertEqual(summary.online, 2)
        XCTAssertEqual(summary.runningHosts, 1)
        XCTAssertEqual(summary.trainingGPUs, 1)
        XCTAssertEqual(summary.measuredGPUs, 2)

        // Eligibility mirrors bleetd Gateway.resolve: disabled and collector=none hosts are excluded.
        let phone = Host(id: "ts:iphone", name: "iPhone", collector: "none", status: "online", isT3: true)
        let disabled = Host(id: "ts:old", name: "Old", collector: "ssh", enabled: false, status: "online", isT3: true)
        XCTAssertFalse(phone.canConnectTerminal)
        XCTAssertFalse(phone.canPairT3)
        XCTAssertFalse(disabled.canConnectTerminal)
        XCTAssertFalse(disabled.canPairT3)
        XCTAssertTrue(desktopGPU.canConnectTerminal)
        XCTAssertTrue(desktopGPU.canPairT3)
        XCTAssertFalse(desktopGPU.hasActiveT3Threads)
    }
}
