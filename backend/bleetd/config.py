"""Validated administrative configuration. Never accept SSH targets from clients."""
import json
import re
from pathlib import Path
from typing import Literal

from pydantic import BaseModel, Field, field_validator, model_validator

SCOPES = {"read", "terminal:connect", "t3:pair", "hosts:manage"}
TARGET = re.compile(r"(?:[a-zA-Z0-9_][a-zA-Z0-9_.-]*@)?[a-zA-Z0-9_][a-zA-Z0-9_.:-]*\Z")
DNS = re.compile(r"[a-zA-Z0-9][a-zA-Z0-9.-]*\Z")


class Host(BaseModel):
    id: str = Field(min_length=1, max_length=128)
    name: str = Field(min_length=1, max_length=128)
    address: str = Field(min_length=1, max_length=253)
    ssh_target: str
    source: str = "configured"
    port: int = Field(default=22, ge=1, le=65535)
    # True/False: configured capability. None: detected (T3 state found by the collector).
    is_t3: bool | None = True
    enabled: bool = True
    magic_dns: str | None = None
    collector: Literal["ssh", "mounted_linux", "none"] = "ssh"
    # Filled by discovery, never by clients.
    os: str | None = None
    network_online: bool | None = None
    network: str | None = None

    @field_validator("ssh_target")
    @classmethod
    def validate_target(cls, value):
        if not TARGET.fullmatch(value):
            raise ValueError("invalid configured SSH target")
        return value

    @field_validator("magic_dns")
    @classmethod
    def validate_dns(cls, value):
        if value is not None and not DNS.fullmatch(value):
            raise ValueError("invalid configured MagicDNS name")
        return value


class Discovery(BaseModel):
    """Automatic inventory. Configured `hosts` with the same ID override discovered fields."""
    tailscale_socket: str | None = None
    tailscale_binary: str | None = None
    zerotier_token_file: str | None = None
    zerotier_networks: list[str] | None = None
    zerotier_online_seconds: int = Field(default=300, ge=30, le=86400)
    zerotier_refresh_seconds: float = Field(default=60, ge=5, le=3600)
    default_ssh_user: str = Field(default="blusa", pattern=r"^[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}$")
    # Host ID or lowercase name -> SSH user, e.g. {"ts:zorak": "root", "devbox": "dior"}.
    ssh_users: dict[str, str] = Field(default_factory=dict)

    @field_validator("ssh_users")
    @classmethod
    def validate_users(cls, value):
        for user in value.values():
            if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,31}", user):
                raise ValueError("invalid SSH user")
        return value

    @property
    def enabled(self):
        return bool(self.tailscale_socket or self.tailscale_binary or self.zerotier_token_file)


class WebAccess(BaseModel):
    """Who may open the web dashboard without a bearer token, by Tailscale identity."""
    users: list[str] = Field(default_factory=list)
    tags: list[str] = Field(default_factory=list)
    nodes: list[str] = Field(default_factory=list)
    # Direct peers whose last X-Forwarded-For hop is trusted (the reverse proxy).
    trusted_proxies: list[str] = Field(default_factory=lambda: ["127.0.0.1/32", "::1/128"])

    @field_validator("trusted_proxies")
    @classmethod
    def validate_proxies(cls, value):
        import ipaddress
        for network in value:
            ipaddress.ip_network(network, strict=False)
        return value

    @property
    def enabled(self):
        return bool(self.users or self.tags or self.nodes)


class Config(BaseModel):
    state_dir: Path = Path("/var/lib/bleetd")
    gateway_name: str = "ZORAK"
    hosts: list[Host] = Field(default_factory=list)
    repositories: dict[str, str] = Field(default_factory=dict)
    known_hosts: str = "/etc/bleetd/known_hosts"
    identity_file: str | None = None
    ssh_config: str | None = None
    cache_seconds: float = Field(default=5, ge=0, le=300)
    collection_timeout: float = Field(default=15, ge=1, le=120)
    pairing_timeout: float = Field(default=90, ge=1, le=180)
    max_parallel_collectors: int = Field(default=4, ge=1, le=32)
    public_origin: str = "https://bleet.zorak.blusa.cloud"
    history_samples_per_host: int = Field(default=720, ge=1, le=10000)
    max_terminal_sessions: int = Field(default=8, ge=1, le=64)
    discovery: Discovery = Field(default_factory=Discovery)
    web: WebAccess = Field(default_factory=WebAccess)
    # Accept an unknown SSH host key once (over the VPN) and pin it in state_dir/known_hosts.
    # The administrator's known_hosts still applies; a changed key always fails closed.
    trust_on_first_use: bool = False

    @model_validator(mode="after")
    def unique_hosts(self):
        if len({h.id for h in self.hosts}) != len(self.hosts):
            raise ValueError("duplicate host ID")
        if sum(host.collector == "mounted_linux" for host in self.hosts) > 1:
            raise ValueError("only one host can use the local host proc/sys mounts")
        if self.trust_on_first_use and any(c.isspace() for c in str(self.state_dir) + self.known_hosts):
            raise ValueError("known_hosts and state_dir paths cannot contain whitespace")
        return self

    @classmethod
    def load(cls, path):
        return cls.model_validate(json.loads(Path(path).read_text()))
