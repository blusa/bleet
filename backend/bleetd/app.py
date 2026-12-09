"""Bleet API v1 and MCP sharing one authenticated service layer."""
import asyncio
import ipaddress
import re
import time
from pathlib import Path
from urllib.parse import urlsplit
from collections import defaultdict, deque
from contextlib import asynccontextmanager
from typing import Literal

from fastapi import FastAPI, HTTPException, Request, WebSocket
from pydantic import BaseModel, Field
from starlette.responses import FileResponse, JSONResponse

from .config import Config
from .discovery import whois
from .mcp_server import build_mcp, caller
from .repositories import Repositories
from .services import VERSION, Gateway
from .state import State
from .terminal import terminal


class Enroll(BaseModel):
    code: str = Field(min_length=1, max_length=512)
    device_name: str = Field(min_length=1, max_length=128)


class Pair(BaseModel):
    host_id: str = Field(min_length=1, max_length=128)
    output: Literal["link", "qr", "both"] = "both"


class Hidden(BaseModel):
    hidden: bool


WEB = Path(__file__).with_name("web")
WEB_FILES = {"/": ("index.html", "text/html"), "/web/app.js": ("app.js", "text/javascript"), "/web/style.css": ("style.css", "text/css")}
# Exact routes the web dashboard may reach with a Tailscale identity instead of a bearer token.
WEB_ROUTES = {("GET", "/v1/snapshot"), ("POST", "/v1/t3/pair"), ("GET", "/v1/web/identity")}
WEB_HIDE = re.compile(r"/v1/hosts/[^/]+/hidden\Z")


def web_route(scope):
    method, path = scope.get("method"), scope["path"]
    return (method, path) in WEB_ROUTES or (method == "PUT" and bool(WEB_HIDE.fullmatch(path)))
WEB_SCOPES = ["hosts:manage", "read", "t3:pair"]


class WebIdentity:
    """Admit allowlisted Tailscale users/tags/nodes, resolved through tailscaled `whois`.

    The real client is the last X-Forwarded-For hop, trusted only from configured proxies
    (Caddy overwrites the header for untrusted clients). Requests must carry the
    `X-Bleet-Web` header (forces a CORS preflight, which is never granted), the public
    Host, and a matching Origin when one is sent, so other sites cannot ride on it.
    """

    def __init__(self, config):
        self.config, self.access = config, config.web
        self.proxies = [ipaddress.ip_network(net, strict=False) for net in self.access.trusted_proxies]
        self.public = urlsplit(config.public_origin)
        self.cache = {}

    def client_ip(self, scope, headers):
        peer = (scope.get("client") or ("",))[0]
        try:
            trusted = any(ipaddress.ip_address(peer) in net for net in self.proxies)
        except ValueError:
            return None
        forwarded = headers.get(b"x-forwarded-for", b"").decode("latin1")
        if trusted and forwarded:
            return forwarded.split(",")[-1].strip()
        return peer

    async def principal(self, scope, headers):
        socket = self.config.discovery.tailscale_socket
        if not (self.access.enabled and socket) or headers.get(b"x-bleet-web") != b"1":
            return None
        if headers.get(b"host", b"").decode("latin1").lower() != self.public.netloc.lower():
            return None
        origin = headers.get(b"origin")
        if origin is not None and origin.decode("latin1").rstrip("/") != f"{self.public.scheme}://{self.public.netloc}":
            return None
        ip = self.client_ip(scope, headers)
        if not ip:
            return None
        cached = self.cache.get(ip)
        if cached and cached[0] > time.monotonic():
            identity = cached[1]
        else:
            identity = await whois(socket, ip)
            if len(self.cache) > 256:
                self.cache.clear()
            self.cache[ip] = (time.monotonic() + 30, identity)
        if identity is None:
            return None
        allowed = (identity["login"] and identity["login"] in self.access.users) or any(tag in self.access.tags for tag in identity["tags"]) or identity["node"] in [node.lower() for node in self.access.nodes]
        if not allowed:
            return None
        return {"name": "web:" + (identity["login"] or identity["node"]), "scopes": WEB_SCOPES, "web": True, "identity": {"login": identity["login"], "node": identity["node"], "tags": identity["tags"]}}


class Authentication:
    def __init__(self, app, state, web=None):
        self.app, self.state, self.web = app, state, web

    async def __call__(self, scope, receive, send):
        if scope["type"] not in ("http", "websocket"):
            return await self.app(scope, receive, send)
        path = scope["path"]
        private = path.startswith("/v1/") and path != "/v1/enroll" or path == "/mcp" or path.startswith("/mcp/")
        principal = None
        if private:
            headers = dict(scope["headers"])
            authorization = headers.get(b"authorization", b"").decode("latin1")
            token = authorization[7:] if authorization.startswith("Bearer ") else ""
            principal = self.state.authenticate(token) if token else None
            if principal is None and not token and self.web and scope["type"] == "http" and web_route(scope):
                principal = await self.web.principal(scope, headers)
            if principal is None:
                if scope["type"] == "websocket":
                    await send({"type": "websocket.close", "code": 1008})
                    return
                return await JSONResponse({"detail": "authentication required"}, status_code=401, headers={"WWW-Authenticate": "Bearer", "Cache-Control": "no-store"})(scope, receive, send)
        scope.setdefault("state", {})["principal"] = principal
        marker = caller.set(principal)
        async def no_store(message):
            if message["type"] == "http.response.start" and path != "/health":
                message["headers"] = [(key, value) for key, value in message.get("headers", []) if key.lower() != b"cache-control"] + [(b"cache-control", b"no-store"), (b"x-content-type-options", b"nosniff")]
            await send(message)
        try:
            await self.app(scope, receive, no_store)
        finally:
            caller.reset(marker)


def check(principal, scope):
    if not principal or scope not in principal["scopes"]:
        raise HTTPException(403, "required scope is not granted")


def create_app(config: Config):
    state = State(config.state_dir / "state.db")
    gateway = Gateway(config, state)
    ssh_transport = gateway.ssh
    repositories = Repositories(config.repositories)
    mcp = build_mcp(gateway, repositories)
    attempts = defaultdict(deque)
    terminal_slots = asyncio.Semaphore(config.max_terminal_sessions)

    async def poll():
        while True:
            try:
                await gateway.snapshot()
            except asyncio.CancelledError:
                raise
            except Exception:
                # A transient collector/state failure is not evidence that hosts went offline.
                pass
            await asyncio.sleep(max(1, config.cache_seconds))

    @asynccontextmanager
    async def lifespan(app):
        async with mcp.session_manager.run():
            task = asyncio.create_task(poll())
            try:
                yield
            finally:
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)
                await ssh_transport.close(list(gateway.hosts.values()))

    app = FastAPI(title="bleetd", version=VERSION, docs_url=None, redoc_url=None, openapi_url=None, lifespan=lifespan)
    app.state.state = state
    app.state.gateway = gateway
    app.state.mcp = mcp
    app.add_middleware(Authentication, state=state, web=WebIdentity(config))

    @app.get("/health")
    async def health():
        return {"status": "ok", "version": VERSION}

    def web_file(name, media):
        async def serve():
            # Static shell only; every datum it shows comes from authenticated /v1 calls.
            return FileResponse(WEB / name, media_type=media, headers={"Cache-Control": "no-cache", "X-Content-Type-Options": "nosniff", "Referrer-Policy": "no-referrer", "X-Frame-Options": "DENY", "Content-Security-Policy": "default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"})
        return serve

    for route, (name, media) in WEB_FILES.items():
        app.add_api_route(route, web_file(name, media), methods=["GET"], include_in_schema=False)

    @app.get("/v1/web/identity")
    async def identity(request: Request):
        principal = request.state.principal
        return {"name": principal["name"], "scopes": principal["scopes"], "identity": principal.get("identity")}

    @app.post("/v1/enroll")
    async def enroll(body: Enroll, request: Request):
        # High-entropy single-use code plus bounded per-source attempts. The proxy
        # must not replace the source key with a caller-supplied forwarded header.
        now = time.monotonic()
        key = request.client.host if request.client else "unknown"
        while attempts[key] and attempts[key][0] < now - 60:
            attempts[key].popleft()
        if len(attempts[key]) >= 10:
            raise HTTPException(429, "enrollment temporarily rate limited")
        if len(attempts) > 1000:
            for old in list(attempts):
                if not attempts[old] or attempts[old][-1] < now - 60:
                    del attempts[old]
        attempts[key].append(now)
        result = state.redeem(body.code, body.device_name)
        if result is None:
            raise HTTPException(401, "invalid or expired enrollment code")
        return result

    @app.get("/v1/snapshot")
    async def snapshot(request: Request, include_hidden: bool = False):
        check(request.state.principal, "read")
        if include_hidden:
            check(request.state.principal, "hosts:manage")
        return await gateway.snapshot(include_hidden=include_hidden)

    @app.put("/v1/hosts/{host_id}/hidden")
    async def hide(host_id: str, body: Hidden, request: Request):
        check(request.state.principal, "hosts:manage")
        try:
            gateway.set_hidden(host_id, body.hidden)
        except ValueError as error:
            raise HTTPException(404, str(error)) from None
        return {"host_id": host_id, "hidden": body.hidden}

    @app.post("/v1/t3/pair")
    async def pair(body: Pair, request: Request):
        check(request.state.principal, "t3:pair")
        try:
            return await gateway.pair(body.host_id, body.output)
        except ValueError as error:
            raise HTTPException(400, str(error)) from None

    @app.websocket("/v1/terminal")
    async def websocket_terminal(websocket: WebSocket, host_id: str, mode: str = "monitor"):
        principal = websocket.state.principal
        if not principal or "terminal:connect" not in principal["scopes"]:
            await websocket.close(code=1008)
            return
        await terminal(websocket, gateway, host_id, mode, terminal_slots)

    # SDK keeps its exact /mcp path, avoiding POST redirect behavior from a /mcp mount.
    app.mount("/", mcp.streamable_http_app())
    return app
