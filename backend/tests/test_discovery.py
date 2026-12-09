"""Discovery, automatic collection rules, T3 activity and web identity access."""
import asyncio
import json
import sqlite3

import pytest
from fastapi.testclient import TestClient

from bleetd import app as app_module
from bleetd.app import WebIdentity, create_app
from bleetd.config import Config, Discovery, Host, WebAccess
from bleetd.discovery import parse_tailscale, parse_zerotier
from bleetd.remote_collector import collect_t3
from bleetd.services import Gateway
from bleetd.ssh import SSH, RemoteError, classify
from bleetd.state import State

TAILNET = {
    "BackendState": "Running",
    "MagicDNSSuffix": "tail0.ts.net",
    "Self": {"HostName": "ZORAK", "DNSName": "zorak.tail0.ts.net.", "TailscaleIPs": ["100.1.0.1"], "OS": "linux", "Online": False},
    "Peer": {
        "a": {"HostName": "BRAK", "DNSName": "brak.tail0.ts.net.", "TailscaleIPs": ["100.1.0.2", "fd7a::2"], "OS": "linux", "Online": True},
        "b": {"HostName": "MARVIN", "DNSName": "marvin.tail0.ts.net.", "TailscaleIPs": ["100.1.0.3"], "OS": "windows", "Online": True},
        "c": {"HostName": "ren", "DNSName": "ren.tail0.ts.net.", "TailscaleIPs": ["100.1.0.4"], "OS": "linux", "Online": False},
        "d": {"HostName": "exit", "DNSName": "se-sto.mullvad.ts.net.", "TailscaleIPs": ["100.1.0.5"], "OS": "linux", "Online": True},
        "e": {"HostName": "bad; rm -rf", "DNSName": "", "TailscaleIPs": ["100.1.0.6"], "OS": "linux", "Online": True},
    },
}
LINUX = {"platform": "linux", "collected_at": "2026-12-09T00:00:00Z", "before": "cpu 1 0 1 8 0 0 0 0\ncpu0 1 0 1 8\n", "after": "cpu 2 0 2 9 0 0 0 0\ncpu0 2 0 2 9\n", "topology": {}, "meminfo": "MemTotal: 1024 kB\nMemAvailable: 512 kB\n", "nvidia": ""}


def test_tailscale_parse_ids_users_os_and_unsafe_names():
    discovery = Discovery(ssh_users={"ts:zorak": "root"})
    hosts = {host.id: host for host in parse_tailscale(TAILNET, discovery)}
    assert set(hosts) == {"ts:brak", "ts:marvin", "ts:ren", "ts:zorak"}  # Mullvad and unsafe name skipped
    assert hosts["ts:brak"].name == "BRAK"  # display name is Tailscale's HostName
    assert hosts["ts:brak"].ssh_target == "blusa@brak.tail0.ts.net"
    assert hosts["ts:brak"].magic_dns == "brak.tail0.ts.net"
    assert hosts["ts:brak"].is_t3 is None and hosts["ts:brak"].source == "tailscale"
    assert hosts["ts:marvin"].collector == "none"  # Windows: listed, never collected
    assert hosts["ts:ren"].network_online is False
    assert hosts["ts:zorak"].network_online is True and hosts["ts:zorak"].ssh_target == "root@zorak.tail0.ts.net"


def test_zerotier_parse_online_window_names_and_unauthorized():
    network = {"id": "0123456789abcdef", "config": {"name": "OdinEdge"}}
    now = 1_000_000_000_000
    members = [
        {"nodeId": "aaaaaaaaaa", "name": "mama", "lastSeen": now - 60_000, "config": {"authorized": True, "ipAssignments": ["10.147.18.239"]}},
        {"nodeId": "bbbbbbbbbb", "name": "riki", "lastSeen": now - 3_600_000, "config": {"authorized": True, "ipAssignments": ["10.147.18.105"]}},
        {"nodeId": "cccccccccc", "name": "intruder", "lastSeen": now, "config": {"authorized": False, "ipAssignments": ["10.147.18.7"]}},
        {"nodeId": "dddddddddd", "name": "", "lastSeen": now, "config": {"authorized": True, "ipAssignments": []}},
    ]
    hosts = {host.name: host for host in parse_zerotier(network, members, Discovery(ssh_users={"mama": "blusa"}), now_ms=now)}
    assert set(hosts) == {"mama", "riki", "dddddddddd"}  # unnamed member shown by node ID
    assert hosts["mama"].id == "zt:0123456789abcdef:aaaaaaaaaa"
    assert hosts["mama"].network_online is True and hosts["riki"].network_online is False
    assert hosts["mama"].network == "OdinEdge" and hosts["mama"].ssh_target == "blusa@10.147.18.239"
    assert hosts["dddddddddd"].collector == "none"


class FakeSSH:
    def __init__(self, raw=None, fail=None):
        self.calls, self.raw, self.fail = [], raw or LINUX, fail

    async def run(self, host, command, **kwargs):
        self.calls.append(host.id)
        if self.fail:
            raise self.fail
        return json.dumps(self.raw)


def gateway_with(tmp_path, ssh, monkeypatch, configured=(), cache=0):
    async def status(discovery):
        return TAILNET
    monkeypatch.setattr("bleetd.services.tailscale_status", status)
    config = Config(state_dir=tmp_path, hosts=list(configured), cache_seconds=cache, discovery=Discovery(tailscale_socket="/nonexistent", ssh_users={"ts:zorak": "root"}))
    return Gateway(config, State(tmp_path / "s.db"), ssh=ssh)


async def test_discovered_hosts_collect_only_when_online_and_supported(tmp_path, monkeypatch):
    raw = dict(LINUX, t3={"installed": True, "running": 2, "waiting": 1, "threads": [{"title": "Train model", "project": "drk", "provider": "codex", "model": "m", "started_at": "2026-12-09T00:00:00Z", "delegated": False, "running": True, "waiting": True}], "error": None})
    ssh = FakeSSH(raw)
    configured = [Host(id="ts:zorak", name="ZORAK", address="zorak", ssh_target="root@zorak", collector="ssh", is_t3=False)]
    gateway = gateway_with(tmp_path, ssh, monkeypatch, configured)
    snapshot = await gateway.snapshot()
    hosts = {host["id"]: host for host in snapshot["hosts"]}
    assert sorted(ssh.calls) == ["ts:brak", "ts:zorak"]  # not offline Ren, not Windows Marvin
    assert hosts["ts:ren"]["status"] == "offline" and hosts["ts:ren"]["metrics"] is None
    assert hosts["ts:marvin"]["status"] == "online" and hosts["ts:marvin"]["metrics"] is None
    assert "unsupported" in hosts["ts:marvin"]["metrics_error"]
    brak = hosts["ts:brak"]
    assert brak["is_t3"] is True and "t3" in brak["capabilities"]  # detected from T3 state
    assert brak["t3"]["running"] == 2 and brak["t3"]["waiting"] == 1
    assert brak["t3"]["threads"][0]["title"] == "Train model"
    # Configured settings win over discovery, discovery adds network facts.
    assert hosts["ts:zorak"]["is_t3"] is False and hosts["ts:zorak"]["source"] == "tailscale"
    assert {source["id"] for source in snapshot["sources"]} == {"tailscale", "configured"}
    assert gateway.resolve("ts:brak").ssh_target == "blusa@brak.tail0.ts.net"
    with pytest.raises(ValueError):
        gateway.resolve("ts:marvin")  # no SSH operations on hosts without a collector


async def test_failed_hosts_back_off_and_report_fixed_reason(tmp_path, monkeypatch):
    ssh = FakeSSH(fail=RemoteError("auth"))
    gateway = gateway_with(tmp_path, ssh, monkeypatch)
    first = {host["id"]: host for host in (await gateway.snapshot())["hosts"]}
    assert "not authorized" in first["ts:brak"]["metrics_error"]
    assert first["ts:brak"]["status"] == "online"  # network says up; only metrics are missing
    calls = len(ssh.calls)
    await gateway.snapshot()
    assert len(ssh.calls) == calls  # backing off, no retry every cycle
    gateway.set_hidden("ts:brak", True)
    await gateway.snapshot()
    gateway.set_hidden("ts:brak", False)
    shown = {host["id"]: host for host in (await gateway.snapshot())["hosts"]}
    assert "not authorized" in shown["ts:brak"]["metrics_error"]  # the real reason, not "hidden"


async def test_hidden_hosts_are_excluded_everywhere_and_not_collected(tmp_path, monkeypatch):
    ssh = FakeSSH()
    gateway = gateway_with(tmp_path, ssh, monkeypatch)
    await gateway.snapshot()
    gateway.set_hidden("ts:brak", True)
    ssh.calls.clear()
    snapshot = await gateway.snapshot()
    assert "ts:brak" not in {host["id"] for host in snapshot["hosts"]}
    assert "ts:brak" not in ssh.calls
    everything = await gateway.snapshot(include_hidden=True)
    assert next(host for host in everything["hosts"] if host["id"] == "ts:brak")["hidden"] is True
    with pytest.raises(ValueError):
        gateway.set_hidden("ts:nope", True)


async def test_source_failure_keeps_last_known_hosts(tmp_path, monkeypatch):
    gateway = gateway_with(tmp_path, FakeSSH(), monkeypatch)
    await gateway.snapshot()

    async def broken(discovery):
        from bleetd.discovery import SourceError
        raise SourceError("tailscaled socket unavailable")
    monkeypatch.setattr("bleetd.services.tailscale_status", broken)
    snapshot = await gateway.snapshot()
    assert "ts:brak" in {host["id"] for host in snapshot["hosts"]}
    source = next(source for source in snapshot["sources"] if source["id"] == "tailscale")
    assert source["status"] == "stale" and source["message"] == "tailscaled socket unavailable"


def make_t3(home, schema=True):
    database = home / ".t3/userdata/statev2.sqlite"
    database.parent.mkdir(parents=True)
    db = sqlite3.connect(database)
    if schema:
        db.executescript("""
        CREATE TABLE projection_projects (project_id TEXT, title TEXT);
        CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT, project_id TEXT, title TEXT, deleted_at TEXT);
        CREATE TABLE orchestration_v2_projection_runs (thread_id TEXT, provider TEXT, status TEXT, requested_at TEXT, payload_json TEXT);
        CREATE TABLE orchestration_v2_projection_runtime_requests (thread_id TEXT, kind TEXT, status TEXT, created_at TEXT, resolved_at TEXT);
        INSERT INTO projection_projects VALUES ('p', 'drk-fall-sim');
        INSERT INTO orchestration_v2_projection_threads VALUES ('t1', 'p', 'Gap analysis', NULL), ('t2', 'p', 'Old', NULL), ('thread:delegated-task:x', 'p', 'Child', NULL), ('t4', 'p', 'Deleted', '2026');
        INSERT INTO orchestration_v2_projection_runs VALUES ('t1', 'claudeAgent', 'running', '2026-12-09T12:00:00Z', '{"modelSelection":{"model":"claude-fable-5-2"}}'),
          ('t2', 'codex', 'completed', '2026-12-08T00:00:00Z', '{}'), ('thread:delegated-task:x', 'codex', 'running', '2026-12-09T12:01:00Z', 'not json'),
          ('t4', 'codex', 'running', '2026-12-09T12:02:00Z', '{}');
        INSERT INTO orchestration_v2_projection_runtime_requests VALUES ('t1', 'user_input', 'pending', '2026-12-09T12:03:00Z', NULL), ('t2', 'user_input', 'resolved', '2026-12-08T00:00:00Z', '2026-12-08T00:01:00Z');
        """)
    else:
        db.execute("CREATE TABLE something_else (x)")
    db.commit()
    db.close()


def test_t3_collector_reads_titles_running_and_waiting_only(tmp_path):
    assert collect_t3(tmp_path) == {"installed": False}
    make_t3(tmp_path)
    result = collect_t3(tmp_path)
    assert result["running"] == 2 and result["waiting"] == 1 and result["error"] is None
    threads = {thread["title"]: thread for thread in result["threads"]}
    assert set(threads) == {"Gap analysis", "Child"}
    assert threads["Gap analysis"]["model"] == "claude-fable-5-2" and threads["Gap analysis"]["waiting"] is True
    assert threads["Child"]["delegated"] is True and threads["Child"]["model"] is None
    assert threads["Gap analysis"]["project"] == "drk-fall-sim"


def test_t3_collector_unknown_schema_is_unavailable_not_idle(tmp_path):
    make_t3(tmp_path, schema=False)
    result = collect_t3(tmp_path)
    assert result["installed"] is True and result["running"] is None and result["error"]


def test_trust_on_first_use_pins_into_state_and_classifies_changed_keys(tmp_path):
    ssh = SSH(Config(state_dir=tmp_path, trust_on_first_use=True, known_hosts="/etc/bleetd/known_hosts"))
    try:
        args = ssh.argv(Host(id="h", name="h", address="h", ssh_target="blusa@h"))
        assert "StrictHostKeyChecking=accept-new" in args
        assert f"UserKnownHostsFile={tmp_path}/known_hosts /etc/bleetd/known_hosts" in args
    finally:
        asyncio.run(ssh.close())
    strict = SSH(Config(state_dir=tmp_path))
    try:
        assert "StrictHostKeyChecking=yes" in strict.argv(Host(id="h", name="h", address="h", ssh_target="h"))
    finally:
        asyncio.run(strict.close())
    assert classify(255, b"@@@ WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED! @@@") == "host_key_changed"
    assert classify(255, b"blusa@h: Permission denied (publickey).") == "auth"
    assert classify(1, b"token=secret-value") == "failed"
    assert "secret" not in str(RemoteError(classify(1, b"token=secret-value")))


def web_config(tmp_path, **access):
    return Config(state_dir=tmp_path, public_origin="https://bleet.example", discovery=Discovery(tailscale_socket="/nonexistent"), web=WebAccess(trusted_proxies=["172.16.0.0/12"], **access))


def scope_for(peer, **headers):
    base = {"host": "bleet.example", "x-bleet-web": "1"}
    base.update(headers)
    return {"client": (peer, 1234)}, {key.encode(): value.encode() for key, value in base.items() if value is not None}


@pytest.fixture
def identities(monkeypatch):
    table = {"100.1.0.9": {"login": "owner@example.com", "node": "deedee", "tags": []}, "100.1.0.10": {"login": None, "node": "dexter", "tags": ["tag:workstation"]}, "100.1.0.11": {"login": "guest@example.com", "node": "laptop", "tags": []}}
    seen = []

    async def whois(socket, ip):
        seen.append(ip)
        return table.get(ip)
    monkeypatch.setattr(app_module, "whois", whois)
    return seen


async def test_web_identity_admits_allowlisted_users_and_tags_only(tmp_path, identities):
    web = WebIdentity(web_config(tmp_path, users=["owner@example.com"], tags=["tag:workstation"]))
    owner = await web.principal(*scope_for("172.19.0.1", **{"x-forwarded-for": "6.6.6.6, 100.1.0.9"}))
    assert owner["name"] == "web:owner@example.com" and "terminal:connect" not in owner["scopes"]
    assert (await web.principal(*scope_for("172.19.0.1", **{"x-forwarded-for": "100.1.0.10"})))["identity"]["node"] == "dexter"
    assert await web.principal(*scope_for("172.19.0.1", **{"x-forwarded-for": "100.1.0.11"})) is None  # not allowlisted
    # Forwarded header from an untrusted peer is ignored: the peer itself is checked.
    assert await web.principal(*scope_for("100.1.0.11", **{"x-forwarded-for": "100.1.0.9"})) is None
    # Cross-site protections: custom header, public Host, matching Origin.
    assert await web.principal(*scope_for("172.19.0.1", **{"x-forwarded-for": "100.1.0.9", "x-bleet-web": None})) is None
    assert await web.principal(*scope_for("172.19.0.1", **{"x-forwarded-for": "100.1.0.9", "host": "evil.example"})) is None
    assert await web.principal(*scope_for("172.19.0.1", **{"x-forwarded-for": "100.1.0.9", "origin": "https://evil.example"})) is None
    assert await web.principal(*scope_for("172.19.0.1", **{"x-forwarded-for": "100.1.0.9", "origin": "https://bleet.example"})) is not None


def test_web_identity_reaches_only_dashboard_routes(tmp_path, identities, monkeypatch):
    app = create_app(web_config(tmp_path, users=["owner@example.com"]))
    # TestClient's peer is not an IP address; pin the resolved client instead.
    monkeypatch.setattr(WebIdentity, "client_ip", lambda self, scope, headers: "100.1.0.9")

    async def no_discovery(self):
        return None
    monkeypatch.setattr(Gateway, "_discover", no_discovery)
    web = {"X-Bleet-Web": "1", "Host": "bleet.example"}
    with TestClient(app, base_url="https://bleet.example") as client:
        page = client.get("/")
        assert page.status_code == 200 and "Bleet" in page.text
        assert "script-src 'self'" in page.headers["content-security-policy"]
        assert client.get("/web/app.js").status_code == 200
        assert client.get("/v1/snapshot", headers=web).status_code == 200
        assert client.get("/v1/snapshot?include_hidden=1", headers=web).status_code == 200
        assert client.get("/v1/web/identity", headers=web).json()["identity"]["login"] == "owner@example.com"
        assert client.get("/v1/snapshot").status_code == 401  # no web header, no token
        assert client.post("/mcp", headers=web, json={}).status_code == 401  # MCP needs a token
        with pytest.raises(Exception):
            with client.websocket_connect("/v1/terminal?host_id=x", headers=web):
                pass
    # A read-only bearer cannot list hidden hosts or hide them.
    app = create_app(web_config(tmp_path / "b"))
    token = app.state.state.issue_token("reader", ["read"])
    with TestClient(app) as client:
        bearer = {"Authorization": "Bearer " + token}
        assert client.get("/v1/snapshot?include_hidden=1", headers=bearer).status_code == 403
        assert client.put("/v1/hosts/ts:x/hidden", headers=bearer, json={"hidden": True}).status_code == 403


async def test_whois_brackets_ipv6_tailnet_clients(monkeypatch):
    from bleetd import discovery
    paths = []

    async def localapi(socket, path, timeout=5):
        paths.append(path)
        return {"Node": {"Name": "deedee.tail0.ts.net.", "Tags": []}, "UserProfile": {"LoginName": "owner@example.com"}}
    monkeypatch.setattr(discovery, "localapi", localapi)
    assert (await discovery.whois("/sock", "fd7a:115c:a1e0::1"))["login"] == "owner@example.com"
    assert (await discovery.whois("/sock", "100.1.0.9"))["node"] == "deedee"
    assert paths == ["/localapi/v0/whois?addr=%5Bfd7a%3A115c%3Aa1e0%3A%3A1%5D%3A1", "/localapi/v0/whois?addr=100.1.0.9%3A1"]


async def test_override_changes_only_written_fields_and_remote_t3_errors_are_fixed(tmp_path, monkeypatch):
    raw = dict(LINUX, t3={"installed": False})
    override = Host.model_validate({"id": "ts:brak", "name": "BRAK", "address": "brak.tail0.ts.net", "ssh_target": "admin@brak.tail0.ts.net"})
    gateway = gateway_with(tmp_path, FakeSSH(raw), monkeypatch, [override])
    brak = next(host for host in (await gateway.snapshot())["hosts"] if host["id"] == "ts:brak")
    assert brak["is_t3"] is False  # no T3 install detected; the Host default must not force True
    assert gateway.hosts["ts:brak"].ssh_target == "admin@brak.tail0.ts.net" and gateway.hosts["ts:brak"].network_online is True
    from bleetd.services import parse_t3
    leaked = parse_t3({"installed": True, "error": "token=secret-value at /home/x"}, "2026-12-09T00:00:00Z")
    assert leaked["running"] is None and "secret" not in leaked["error"]


async def test_hide_during_inflight_collection_still_applies(tmp_path, monkeypatch):
    release = asyncio.Event()

    class SlowSSH(FakeSSH):
        async def run(self, host, command, **kwargs):
            await release.wait()
            return await super().run(host, command, **kwargs)
    gateway = gateway_with(tmp_path, SlowSSH(), monkeypatch, cache=60)
    pending = asyncio.create_task(gateway.snapshot())
    await asyncio.sleep(0.01)
    gateway.set_hidden("ts:brak", True)
    release.set()
    await pending
    assert "ts:brak" not in {host["id"] for host in (await gateway.snapshot())["hosts"]}  # served from cache
