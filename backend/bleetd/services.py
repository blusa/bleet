"""Shared inventory, metric, and T3 operations used by both API and MCP."""
import asyncio
import base64
import copy
import io
import json
import re
import shlex
import time
from collections import defaultdict
from datetime import datetime, timedelta, timezone
from urllib.parse import urlsplit, urlunsplit

import qrcode

from .collector import collect_mounted_linux, collector_command, parse_linux, parse_macos
from .discovery import SourceError, parse_tailscale, tailscale_status, zerotier_hosts
from .ssh import SSH, RemoteError
from .state import utcnow

# Reuses the fixed discovery/fallback behavior from omarchy/blussh.py:t3_pair_script.
# No clipboard integration, supplied label, or user-provided remote command.
T3_SCRIPT = '''label='Bleet private gateway'
ttl=1h
t3=
if command -v t3 >/dev/null 2>&1; then
  t3=t3
elif [ -x "$HOME/.local/bin/t3" ]; then
  t3="$HOME/.local/bin/t3"
else
  v=$(grep -o '"activeVersion"[^,}]*' "$HOME/.t3/runtime/service-state.json" 2>/dev/null | cut -d'"' -f4)
  if [ -n "$v" ] && [ -x "$HOME/.t3/runtime/versions/$v/t3" ]; then
    t3="$HOME/.t3/runtime/versions/$v/t3"
  fi
fi
pair() {
  if [ -n "$t3" ]; then
    "$t3" pair "$@" </dev/null
  elif command -v npx >/dev/null 2>&1; then
    npx -y t3 pair "$@" </dev/null
  else
    echo 't3 unavailable' >&2
    return 127
  fi
}
pair --tailscale --ttl "$ttl" --label "$label"
rc=$?
if [ $rc -ne 0 ] && [ $rc -ne 127 ]; then
  pair --ttl "$ttl" --label "$label"
  rc=$?
fi
exit $rc
'''
VERSION = "0.2.0"


def parse_t3(raw, collected_at):
    """Validated T3 activity from the collector; unknown stays None, never 0."""
    if not isinstance(raw, dict) or raw.get("installed") is None:
        return {"installed": None, "running": None, "waiting": None, "threads": [], "error": "T3 state unavailable", "collected_at": collected_at, "stale": False}
    if not raw.get("installed"):
        return {"installed": False, "running": None, "waiting": None, "threads": [], "error": None, "collected_at": collected_at, "stale": False}
    threads = []
    for thread in (raw.get("threads") or [])[:50]:
        if not isinstance(thread, dict):
            continue
        text = lambda key, limit: str(thread.get(key))[:limit] if isinstance(thread.get(key), str) else None
        threads.append({"title": text("title", 200) or "", "project": text("project", 120), "provider": text("provider", 40), "model": text("model", 80), "started_at": text("started_at", 40), "delegated": bool(thread.get("delegated")), "running": bool(thread.get("running")), "waiting": bool(thread.get("waiting"))})
    # Remote text is never kept: any reported problem becomes one fixed message.
    error = "T3 state unavailable or in an unrecognized format" if raw.get("error") else None
    count = lambda key: raw.get(key) if isinstance(raw.get(key), int) and not error else None
    return {"installed": True, "running": count("running"), "waiting": count("waiting"), "threads": threads, "error": error, "collected_at": collected_at, "stale": False}


ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
PAIRING = re.compile(r"Pairing URL:\s*(https?://\S+)")


class Gateway:
    def __init__(self, config, state, ssh=None):
        self.config, self.state = config, state
        self.ssh = ssh or SSH(config)
        self.configured = {host.id: host for host in config.hosts}
        self.hosts = dict(self.configured)
        self.last = state.cached_hosts()
        for host in self.last.values():
            if host.get("metrics"):
                host["metrics"]["stale"] = True
            host["status"] = "unknown"
        self._snapshot = None
        self._last_poll = 0
        self._lock = asyncio.Lock()
        self._slots = asyncio.Semaphore(config.max_parallel_collectors)
        self._pair_locks = defaultdict(asyncio.Lock)
        self._pair_last = {}
        self._discovered = {}       # source -> last successful host list (kept on failure)
        self._source_status = {}    # source -> {"status", "message", "hosts", "checked_at"}
        self._zerotier_at = -1e9
        self._retry_at = {}         # host id -> monotonic time of the next collection attempt
        self._failures = defaultdict(int)
        self._last_error = {}       # host id -> last collection failure, shown while backing off

    # Inventory -----------------------------------------------------------------

    async def _discover(self):
        discovery = self.config.discovery
        if discovery.tailscale_socket or discovery.tailscale_binary:
            try:
                self._discovered["tailscale"] = parse_tailscale(await tailscale_status(discovery), discovery)
                self._source_ok("tailscale")
            except SourceError as error:
                self._source_failed("tailscale", str(error))
        if discovery.zerotier_token_file and time.monotonic() - self._zerotier_at >= discovery.zerotier_refresh_seconds:
            self._zerotier_at = time.monotonic()
            try:
                self._discovered["zerotier"] = await asyncio.to_thread(zerotier_hosts, discovery)
                self._source_ok("zerotier")
            except SourceError as error:
                self._source_failed("zerotier", str(error))
        merged = {}
        for source in ("tailscale", "zerotier"):
            for host in self._discovered.get(source, []):
                merged.setdefault(host.id, host)
        for host_id, host in self.configured.items():
            found = merged.get(host_id)
            if found is None:
                merged[host_id] = host
                continue
            # Only fields the administrator wrote win; omitted ones (e.g. is_t3) stay discovered.
            merged[host_id] = found.model_copy(update={key: getattr(host, key) for key in host.model_fields_set - {"id", "source"}})
        self.hosts = merged
        for source in ("tailscale", "zerotier"):
            if source in self._source_status:
                self._source_status[source]["hosts"] = len(self._discovered.get(source, []))

    def _source_ok(self, source):
        self._source_status[source] = {"id": source, "status": "ok", "message": None, "checked_at": utcnow()}

    def _source_failed(self, source, message):
        # Keep the last successful list: a provider failure is not every host going offline.
        self._source_status[source] = {"id": source, "status": "error" if source not in self._discovered else "stale", "message": message, "checked_at": utcnow()}

    def sources(self):
        result = list(self._source_status.values())
        if self.configured:
            result.append({"id": "configured", "status": "ok", "message": None, "hosts": len(self.configured)})
        return copy.deepcopy(result)

    def resolve(self, host_id):
        """A known host that the gateway may reach over SSH. Clients only ever pass the ID."""
        host = self.hosts.get(host_id)
        if host is None or not host.enabled or host.collector == "none":
            raise ValueError("host is not known, enabled or reachable over SSH")
        return host

    def known(self, host_id):
        if host_id not in self.hosts:
            raise ValueError("unknown host")
        return self.hosts[host_id]

    def is_t3(self, host):
        if host.is_t3 is not None:
            return host.is_t3
        return bool((self.last.get(host.id, {}).get("t3") or {}).get("installed"))

    # Collection ----------------------------------------------------------------

    def _base(self, host, prior, hidden):
        return {"id": host.id, "name": host.name, "address": host.address, "source": host.source, "network": host.network, "os": host.os, "status": "unknown", "ssh_online": None, "network_online": host.network_online, "is_t3": False, "enabled": host.enabled, "hidden": hidden, "magic_dns": host.magic_dns, "last_seen": prior.get("last_seen"), "metrics": copy.deepcopy(prior.get("metrics")), "metrics_error": None, "t3": copy.deepcopy(prior.get("t3")), "capabilities": [], "collector": host.collector}

    def _finish(self, host, current, prior):
        current["is_t3"] = bool(host.is_t3) if host.is_t3 is not None else bool((current.get("t3") or {}).get("installed"))
        current["capabilities"] = (["ssh"] if host.collector == "ssh" else []) + (["t3"] if current["is_t3"] else [])
        if current["status"] != "online" or current["metrics_error"]:
            for key in ("metrics", "t3"):
                if current[key]:
                    current[key]["stale"] = True
        if prior.get("status") != current["status"] and prior:
            self.state.add_event(host.id, "host_status", f"{host.name}: {current['status']}")
        self.last[host.id] = current
        self.state.save_host(current, self.config.history_samples_per_host)
        return current

    def _network_status(self, host, current):
        if host.network_online is False:
            current["status"] = "offline"
        elif host.network_online:
            current["status"] = "online"
            current["last_seen"] = utcnow()

    async def _collect(self, host, hidden=False):
        prior = self.last.get(host.id, {})
        current = self._base(host, prior, hidden)
        if not host.enabled or hidden or host.collector == "none":
            current["metrics_error"] = "host disabled" if not host.enabled else "hidden" if hidden else f"metrics unsupported on {host.os or 'this host'}"
            self._network_status(host, current)
            return self._finish(host, current, prior)
        if host.network_online is False:
            current["status"] = "offline"
            current["metrics_error"] = "host offline"
            return self._finish(host, current, prior)
        now = time.monotonic()
        if now < self._retry_at.get(host.id, 0):
            # Backing off after failures: keep the last reading, marked stale.
            current["metrics_error"] = self._last_error.get(host.id) or "collection paused after failures"
            current["status"] = "degraded" if current["metrics"] else ("online" if host.network_online else "unknown")
            return self._finish(host, current, prior)
        try:
            async with self._slots:
                if host.collector == "mounted_linux":
                    raw = await asyncio.to_thread(collect_mounted_linux)
                else:
                    output = await self.ssh.run(host, collector_command())
                    raw = json.loads(output)
            if raw.get("platform") not in ("linux", "darwin"):
                raise ValueError("unsupported collector platform")
            metrics = parse_linux(raw) if raw["platform"] == "linux" else parse_macos(raw)
            metrics["metrics_source"] = raw.get("metrics_source", "ssh_helper")
            current.update(metrics=metrics, status="online", ssh_online=True if host.collector == "ssh" else None, last_seen=utcnow())
            current["t3"] = parse_t3(raw.get("t3"), metrics["collected_at"]) if host.collector == "ssh" else None
            self._failures.pop(host.id, None)
            self._retry_at.pop(host.id, None)
        except asyncio.CancelledError:
            raise
        except Exception as error:
            # No remote output, URLs, tokens or infrastructure stderr is persisted.
            if host.collector == "mounted_linux":
                current["metrics_error"] = "host proc/sys mounts unavailable"
            elif isinstance(error, RemoteError):
                current["metrics_error"] = str(error)
            else:
                current["metrics_error"] = "hardware collection unavailable; check SSH, Python 3 and host-key configuration"
            current["status"] = "degraded" if current["metrics"] else ("online" if host.network_online else "unknown")
            current["ssh_online"] = None  # A failed helper does not prove SSH or network is down.
            self._last_error[host.id] = current["metrics_error"]
            if host.network_online is not None:
                # Discovered hosts back off (30 s doubling, max 10 min) instead of every cycle.
                self._failures[host.id] += 1
                self._retry_at[host.id] = time.monotonic() + min(600, 30 * 2 ** (self._failures[host.id] - 1))
        return self._finish(host, current, prior)

    async def snapshot(self, include_hidden=False):
        async with self._lock:
            if self._snapshot is None or time.monotonic() - self._last_poll >= self.config.cache_seconds:
                await self._discover()
                hidden = self.state.hidden_hosts()
                hosts = await asyncio.gather(*(self._collect(host, host.id in hidden) for host in self.hosts.values()))
                hosts.sort(key=lambda h: (h["source"], h["name"].lower()))
                errors = [{"source": "ssh_collector", "host_id": host["id"], "message": host["metrics_error"]} for host in hosts if host.get("metrics_error") and not host["hidden"] and host["collector"] != "none" and host["status"] != "offline"]
                errors += [{"source": source["id"], "host_id": None, "message": source["message"]} for source in self._source_status.values() if source.get("message")]
                self._snapshot = {"schema_version": 1, "collected_at": utcnow(), "gateway": {"id": "bleetd", "name": self.config.gateway_name, "version": VERSION}, "sources": self.sources(), "hosts": hosts, "events": self.state.events(50), "errors": errors}
                self._last_poll = time.monotonic()
            result = copy.deepcopy(self._snapshot)
        # Read preferences now, not at collection time: a hide that lands during an
        # in-flight collection still applies to this and every later response.
        hidden = self.state.hidden_hosts()
        for host in result["hosts"]:
            host["hidden"] = host["id"] in hidden
        if not include_hidden:
            result["hosts"] = [host for host in result["hosts"] if not host["hidden"]]
        return result

    def set_hidden(self, host_id, hidden):
        if host_id not in self.hosts and host_id not in self.last:
            raise ValueError("unknown host")
        self.state.set_hidden(host_id, hidden)
        self._snapshot = None  # next snapshot reflects it for every client

    async def pair(self, host_id, output):
        if output not in ("link", "qr", "both"):
            raise ValueError("output must be link, qr or both")
        host = self.resolve(host_id)
        if not self.is_t3(host):
            raise ValueError("T3 pairing is unavailable for this host")
        async with self._pair_locks[host.id]:
            if time.monotonic() - self._pair_last.get(host.id, -1000) < 5:
                raise ValueError("pairing temporarily rate limited")
            self._pair_last[host.id] = time.monotonic()
            # Start TTL before execution, to avoid overstating expiration after slow SSH.
            expires = datetime.now(timezone.utc) + timedelta(hours=1)
            try:
                text = await self.ssh.run(host, "bash -lc " + shlex.quote(T3_SCRIPT), timeout=self.config.pairing_timeout)
                match = PAIRING.search(ANSI.sub("", text))
                if not match:
                    raise ValueError("no pairing URL")
                url = urlsplit(match.group(1))
                if url.username or url.password or not url.hostname:
                    raise ValueError("invalid pairing URL")
                if host.magic_dns:
                    url = url._replace(scheme="https", netloc=host.magic_dns)
                if url.scheme != "https" or not url.fragment or "token=" not in url.fragment:
                    raise ValueError("invalid pairing URL")
                link = urlunsplit(url)
                png = None
                if output in ("qr", "both"):
                    buffer = io.BytesIO()
                    qrcode.make(link).save(buffer, format="PNG")
                    png = base64.b64encode(buffer.getvalue()).decode()
                return {"host_id": host.id, "pairing_url": link if output in ("link", "both") else None, "expires_at": expires.isoformat().replace("+00:00", "Z"), "qr_png_base64": png}
            except asyncio.CancelledError:
                raise
            except Exception:
                raise ValueError("T3 pairing failed; verify T3 availability and SSH configuration") from None
