"""Automatic inventory from Tailscale (LocalAPI) and ZeroTier Central.

Mirrors the macOS/Omarchy discovery (`omarchy/blussh.py`): same stable IDs
(`ts:<name>`, `zt:<nwid>:<node>`), MagicDNS for Tailscale hosts, Mullvad exit
nodes skipped and ZeroTier members online when Central saw them recently.
Every value that later reaches an SSH command line is validated here.
"""
import asyncio
import ipaddress
import json
import re
import time
import urllib.error
import urllib.request
from urllib.parse import quote
from pathlib import Path

from .config import DNS, TARGET, Host

NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,62}\Z")
HEX = re.compile(r"[0-9a-f]{10,16}\Z")
NO_METRICS_OS = {"windows", "ios", "android", "tvos"}
LOCALAPI_LIMIT = 8_000_000


class SourceError(Exception):
    """A discovery source failed; the message is fixed text, safe to show."""


async def localapi(socket_path, path, timeout=5):
    """GET a tailscaled LocalAPI path over its Unix socket; returns parsed JSON."""
    try:
        reader, writer = await asyncio.wait_for(asyncio.open_unix_connection(socket_path), timeout)
    except (OSError, asyncio.TimeoutError):
        raise SourceError("tailscaled socket unavailable") from None
    try:
        writer.write(f"GET {path} HTTP/1.0\r\nHost: local-tailscaled.sock\r\nConnection: close\r\n\r\n".encode())
        await writer.drain()
        raw = await asyncio.wait_for(reader.read(LOCALAPI_LIMIT + 1), timeout)
        while len(raw) <= LOCALAPI_LIMIT:
            chunk = await asyncio.wait_for(reader.read(LOCALAPI_LIMIT + 1 - len(raw)), timeout)
            if not chunk:
                break
            raw += chunk
    except (OSError, asyncio.TimeoutError):
        raise SourceError("tailscaled LocalAPI timed out") from None
    finally:
        writer.close()
    if len(raw) > LOCALAPI_LIMIT:
        raise SourceError("tailscaled response too large")
    head, _, body = raw.partition(b"\r\n\r\n")
    status = head.split(b" ", 2)[1:2]
    if status != [b"200"]:
        raise SourceError("tailscaled LocalAPI refused the request")
    try:
        return json.loads(body)
    except ValueError:
        raise SourceError("unexpected tailscaled response") from None


async def tailscale_status(discovery):
    if discovery.tailscale_socket:
        root = await localapi(discovery.tailscale_socket, "/localapi/v0/status")
    elif discovery.tailscale_binary:
        from .ssh import bounded_process
        try:
            root = json.loads(await bounded_process([discovery.tailscale_binary, "status", "--json"], timeout=15, limit=LOCALAPI_LIMIT))
        except Exception:
            raise SourceError("tailscale status failed") from None
    else:
        raise SourceError("Tailscale discovery is not configured")
    state = root.get("BackendState")
    if state and state != "Running":
        raise SourceError("Tailscale is not running on the gateway")
    return root


def ssh_user(discovery, host_id, name):
    users = discovery.ssh_users
    return users.get(host_id) or users.get(host_id.rsplit(":", 1)[-1]) or users.get(name.lower()) or discovery.default_ssh_user


def _host(discovery, host_id, name, address, source, network_online, os_name=None, magic_dns=None):
    """A discovered Host, or None without a safe ID. The display name is only ever text."""
    key = host_id.rsplit(":", 1)[-1]
    name = " ".join(str(name or key).split())[:128] or key
    if not NAME.fullmatch(key) or not address:
        return None
    os_name = (os_name or "").lower() or None
    target = f"{ssh_user(discovery, host_id, name)}@{address}"
    collector = "none" if os_name in NO_METRICS_OS else "ssh"
    if not TARGET.fullmatch(target):
        # Never used: collector "none" skips SSH and resolve_ssh() refuses the host.
        target, collector = "invalid@invalid", "none"
    try:
        return Host(id=host_id, name=name, address=address, ssh_target=target, source=source, is_t3=None, magic_dns=magic_dns, collector=collector, os=os_name, network_online=network_online)
    except ValueError:
        return None


def parse_tailscale(root, discovery):
    """Peers plus the gateway itself (`Self`) as discovered hosts."""
    suffix = (root.get("MagicDNSSuffix") or "").strip(".").lower()
    hosts = []

    def node(peer, is_self=False):
        dns_name = (peer.get("DNSName") or "").strip(".").lower() or None
        if dns_name and dns_name.endswith(".mullvad.ts.net"):
            return None
        if dns_name and not DNS.fullmatch(dns_name):
            dns_name = None
        ips = [ip for ip in peer.get("TailscaleIPs") or [] if ":" not in ip]
        short = dns_name.split(".")[0] if dns_name else (peer.get("HostName") or "")
        address = dns_name or (ips[0] if ips else None)
        magic = dns_name if dns_name and suffix and dns_name.endswith("." + suffix) else None
        online = True if is_self else bool(peer.get("Online"))
        display = peer.get("HostName") if peer.get("HostName") not in (None, "", "localhost") else short
        return _host(discovery, f"ts:{short.lower()}", display, address, "tailscale", online, peer.get("OS"), magic)

    for peer in (root.get("Peer") or {}).values():
        host = node(peer)
        if host:
            hosts.append(host)
    if root.get("Self"):
        host = node(root["Self"], is_self=True)
        if host:
            hosts.append(host)
    unique = {}
    for host in hosts:
        unique.setdefault(host.id, host)
    return sorted(unique.values(), key=lambda h: h.name.lower())


async def whois(socket_path, ip):
    """Tailscale identity of a tailnet address: (login, node short name, tags) or None."""
    try:
        address = ipaddress.ip_address(ip)
    except ValueError:
        return None
    endpoint = f"[{address}]:1" if address.version == 6 else f"{address}:1"
    try:
        info = await localapi(socket_path, f"/localapi/v0/whois?addr={quote(endpoint)}", timeout=3)
    except SourceError:
        return None
    node = info.get("Node") or {}
    profile = info.get("UserProfile") or {}
    name = (node.get("Name") or "").strip(".").split(".")[0].lower()
    tags = [tag for tag in node.get("Tags") or [] if isinstance(tag, str)]
    login = profile.get("LoginName") if not tags else None
    return {"login": login, "node": name, "tags": tags}


def _central(path, token):
    """Central accepts `token <t>` for classic API tokens and `Bearer <t>` for newer ones."""
    last = None
    for scheme in ("token", "Bearer"):
        request = urllib.request.Request(f"https://api.zerotier.com/api/v1{path}", headers={"Authorization": f"{scheme} {token}", "User-Agent": "bleetd"})
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                return json.loads(response.read(8_000_000))
        except urllib.error.HTTPError as error:
            last = SourceError("ZeroTier Central rejected the token" if error.code in (401, 403) else f"ZeroTier Central HTTP {error.code}")
        except (urllib.error.URLError, OSError, ValueError):
            last = SourceError("ZeroTier Central unreachable")
    raise last


def parse_zerotier(network, members, discovery, now_ms=None):
    now_ms = time.time() * 1000 if now_ms is None else now_ms
    nwid = network.get("id", "")
    hosts = []
    if not HEX.fullmatch(nwid):
        return hosts
    for member in members:
        node = member.get("nodeId") or ""
        config = member.get("config") or {}
        if not HEX.fullmatch(node) or member.get("hidden") or config.get("authorized") is False:
            continue
        name = member.get("name") or node
        ips = [ip for ip in config.get("ipAssignments") or [] if ":" not in ip]
        last_seen = member.get("lastSeen") or member.get("lastOnline") or 0
        online = bool(last_seen) and now_ms - last_seen < discovery.zerotier_online_seconds * 1000
        host = _host(discovery, f"zt:{nwid}:{node}", name, ips[0] if ips else None, "zerotier", online)
        if host is None:
            # No IP assigned yet: still list it, never collect.
            host = Host(id=f"zt:{nwid}:{node}", name=" ".join(name.split())[:128] or node, address=node, ssh_target="invalid@invalid", source="zerotier", is_t3=None, collector="none", network_online=online)
        if host:
            hosts.append(host.model_copy(update={"network": (network.get("config") or {}).get("name") or nwid}))
    return sorted(hosts, key=lambda h: h.name.lower())


def zerotier_hosts(discovery):
    path = discovery.zerotier_token_file
    if not path:
        raise SourceError("ZeroTier discovery is not configured")
    try:
        token = Path(path).read_text().strip()
    except OSError:
        raise SourceError("ZeroTier Central token unavailable") from None
    if not token:
        raise SourceError("ZeroTier Central token unavailable")
    networks = _central("/network", token)
    if not isinstance(networks, list):
        raise SourceError("unexpected ZeroTier network list")
    wanted = set(discovery.zerotier_networks or [])
    hosts = []
    for network in networks:
        if wanted and network.get("id") not in wanted:
            continue
        members = _central(f"/network/{network.get('id')}/member", token) if HEX.fullmatch(network.get("id", "")) else []
        if isinstance(members, list):
            hosts.extend(parse_zerotier(network, members, discovery))
    return hosts
