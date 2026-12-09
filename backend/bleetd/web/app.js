// Bleet web dashboard. Plain DOM, no dependencies. Every string from the gateway is
// rendered with textContent (T3 titles and host names are untrusted). Pairing links
// live only in memory for the copy/QR they were requested for.
"use strict";

const POLL_MS = 5000;
const HEADERS = { "X-Bleet-Web": "1", "Accept": "application/json" };
const PREFS = "bleet.web.view";
const saved = (() => { try { return JSON.parse(localStorage.getItem(PREFS)) || {}; } catch { return {}; } })();
const ui = { filter: saved.filter || "all", group: saved.group || "state", sort: saved.sort || "name", showHidden: Boolean(saved.showHidden), search: "", expanded: new Set(), busy: new Set() };
function savePrefs() {
  try { localStorage.setItem(PREFS, JSON.stringify({ filter: ui.filter, group: ui.group, sort: ui.sort, showHidden: ui.showHidden })); } catch { /* private mode */ }
}
let snapshot = null;
let timer = null;

const $ = (id) => document.getElementById(id);

function h(tag, attrs, ...children) {
  const el = document.createElement(tag);
  for (const [key, value] of Object.entries(attrs || {})) {
    if (value === null || value === undefined || value === false) continue;
    if (key === "class") el.className = value;
    else if (key.startsWith("on")) el.addEventListener(key.slice(2), value);
    else if (key === "data") Object.assign(el.dataset, value);
    else el.setAttribute(key, value === true ? "" : value);
  }
  for (const child of children.flat()) {
    if (child === null || child === undefined || child === false) continue;
    el.append(child instanceof Node ? child : document.createTextNode(String(child)));
  }
  return el;
}

// ---------------------------------------------------------------- formatting

const GiB = 1024 ** 3;
function gib(bytes) {
  if (bytes === null || bytes === undefined) return "—";
  const value = bytes / GiB;
  return value >= 100 ? value.toFixed(0) : value.toFixed(1);
}
function pct(value) { return value === null || value === undefined ? "—" : `${Math.round(value)} %`; }
function ago(iso) {
  if (!iso) return null;
  const seconds = Math.max(0, (Date.now() - Date.parse(iso)) / 1000);
  if (seconds < 60) return `hace ${Math.round(seconds)} s`;
  if (seconds < 3600) return `hace ${Math.round(seconds / 60)} min`;
  if (seconds < 86400) return `hace ${Math.round(seconds / 3600)} h`;
  return `hace ${Math.round(seconds / 86400)} d`;
}
function since(iso) {
  const text = ago(iso);
  return text ? text.replace("hace", "desde hace") : "";
}
const PROVIDERS = { claudeAgent: "Claude", codex: "Codex", gemini: "Gemini", antigravity: "Antigravity", opencode: "OpenCode" };
const STATUS = { online: "En línea", offline: "Apagada", degraded: "Sin datos nuevos", unknown: "Sin confirmar" };
// The gateway's fixed English reasons, shown in Spanish.
const REASONS = [
  ["SSH key not authorized", "Falta la clave de bleetd en esta máquina (perfil de la flota)"],
  ["SSH host key changed", "Cambió la huella SSH: medición frenada hasta verificarla"],
  ["SSH unreachable", "No responde por SSH"],
  ["python3 is not installed", "No tiene python3 para medir"],
  ["collection paused", "Medición en pausa tras varios fallos"],
  ["hardware collection unavailable", "No se pudo medir (SSH, Python 3 o huella)"],
  ["host proc/sys mounts unavailable", "No se pudieron leer los contadores del host"],
  ["remote command failed", "Falló la medición remota"],
];
function reason(text) {
  const match = REASONS.find(([prefix]) => (text || "").startsWith(prefix));
  return match ? match[1] : text;
}
const SOURCES = { tailscale: "Tailscale", zerotier: "ZeroTier", configured: "Configuradas" };

// Mint sequential ramp for core load: near zero recedes toward the surface.
function heat(value) {
  const t = Math.max(0, Math.min(1, value / 100));
  return `color-mix(in oklab, var(--mint-low), var(--mint) ${Math.round(Math.pow(t, 0.8) * 100)}%)`;
}

// ---------------------------------------------------------------- data

async function api(path, options = {}) {
  const response = await fetch(path, { credentials: "same-origin", cache: "no-store", ...options, headers: { ...HEADERS, ...(options.headers || {}) } });
  if (response.status === 401 || response.status === 403) throw Object.assign(new Error("denied"), { denied: true });
  if (!response.ok) {
    let detail = `HTTP ${response.status}`;
    try { detail = (await response.json()).detail || detail; } catch { /* keep status */ }
    throw new Error(detail);
  }
  return response.json();
}

async function refresh() {
  clearTimeout(timer);
  try {
    snapshot = await api(`/v1/snapshot?include_hidden=1`);
    $("notice").hidden = true;
    render();
  } catch (error) {
    showNotice(error.denied
      ? "No autorizado. El dashboard admite solo a los usuarios y equipos de la tailnet permitidos en el gateway."
      : `No se pudo actualizar (${error.message}). Se muestran los últimos datos.`);
  } finally {
    if (document.visibilityState === "visible") timer = setTimeout(refresh, POLL_MS);
  }
}

function showNotice(text) {
  const notice = $("notice");
  notice.replaceChildren(h("strong", {}, "Atención. "), text);
  notice.hidden = false;
}

function toast(text) {
  const el = $("toast");
  el.textContent = text;
  el.hidden = false;
  clearTimeout(toast.timer);
  toast.timer = setTimeout(() => { el.hidden = true; }, 3500);
}

// ---------------------------------------------------------------- view model

const BUSY_GPU = 30;   // % of GPU use that counts as "running" without T3 threads...
const BUSY_VRAM = 10;  // ...with at least this % of its VRAM in use (a desktop alone does not count)
const STATES = [
  ["running", "Running", "Con hilos de T3 o entrenando en GPU"],
  ["idle", "Idle", "Encendidas, sin trabajo a la vista"],
  ["off", "Off", "Apagadas"],
];

function working(host) { return Boolean(host.t3 && !host.t3.stale && (host.t3.running || 0) > 0); }
function waiting(host) { return Boolean(host.t3 && !host.t3.stale && (host.t3.waiting || 0) > 0); }
function live(host) { return host.status === "online" && host.metrics && !host.metrics.stale ? host.metrics : null; }
function gpuLoad(host) {
  const values = ((live(host) || {}).gpus || []).map((gpu) => gpu.usage_percent).filter((v) => v !== null && v !== undefined);
  return values.length ? Math.max(...values) : null;
}
function training(gpu) {
  return gpu.usage_percent >= BUSY_GPU && Boolean(gpu.memory_total_bytes) && gpu.memory_used_bytes / gpu.memory_total_bytes * 100 >= BUSY_VRAM;
}
function trainingGPUs(host) { return ((live(host) || {}).gpus || []).filter(training); }
function cpuLoad(host) { const cpu = (live(host) || {}).cpu; return cpu ? cpu.usage_percent ?? null : null; }
function ramLoad(host) {
  const memory = (live(host) || {}).memory;
  return memory && memory.total_bytes && memory.used_bytes !== null && memory.used_bytes !== undefined ? memory.used_bytes / memory.total_bytes * 100 : null;
}
function hasGPU(host) { return ((host.metrics || {}).gpus || []).some((gpu) => gpu.memory_kind === "dedicated"); }

// Simple on purpose: T3 threads running or waiting, or a GPU busy right now.
function state(host) {
  if (host.status === "offline") return "off";
  if (working(host) || waiting(host) || trainingGPUs(host).length) return "running";
  return "idle";
}

function visible(host) {
  if (host.hidden && !ui.showHidden) return false;
  if (ui.search) {
    const haystack = `${host.name} ${host.address} ${host.os || ""} ${host.network || ""} ${host.source}`.toLowerCase();
    if (!haystack.includes(ui.search)) return false;
  }
  if (ui.filter === "online") return host.status === "online" || host.status === "degraded";
  if (ui.filter === "t3") return host.is_t3;
  if (ui.filter === "gpu") return hasGPU(host);
  return true;
}

function compare(a, b) {
  const byName = a.name.localeCompare(b.name, "es", { sensitivity: "base" });
  const load = { cpu: cpuLoad, gpu: gpuLoad, ram: ramLoad }[ui.sort];
  if (!load) return byName;
  // Highest first; unknown readings last, never treated as zero.
  const x = load(a), y = load(b);
  if (x === null && y === null) return byName;
  if (x === null) return 1;
  if (y === null) return -1;
  return y - x || byName;
}

function networkName(host) {
  return host.source === "zerotier" ? `ZeroTier · ${host.network || "red"}` : SOURCES[host.source] || host.source;
}

function grouped(hosts) {
  if (ui.group === "none") return [["Todas las máquinas", null, hosts]];
  if (ui.group === "network") {
    const groups = new Map();
    for (const host of hosts) {
      const key = networkName(host);
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(host);
    }
    return [...groups].map(([name, list]) => [name, null, list]);
  }
  return STATES.map(([key, name, hint]) => [name, hint, hosts.filter((host) => state(host) === key), key]);
}

// ---------------------------------------------------------------- render

function render() {
  if (!snapshot) return;
  const hosts = snapshot.hosts;
  const shown = hosts.filter((host) => !host.hidden);
  $("gateway").textContent = `${snapshot.gateway.name} · ${shown.length} máquinas`;
  $("updated").textContent = `Actualizado ${new Date(snapshot.collected_at).toLocaleTimeString("es-AR")}`;
  renderTiles(shown);

  const list = hosts.filter(visible).sort(compare);
  const sourceErrors = (snapshot.sources || []).filter((source) => source.message);
  const nodes = sourceErrors.map((source) => h("div", { class: "notice" }, h("strong", {}, `${SOURCES[source.id] || source.id}: `), source.message, source.status === "stale" ? " (se muestra la última lista conocida)" : ""));
  if (!list.length) nodes.push(h("p", { class: "empty" }, "No hay máquinas que coincidan con la búsqueda o el filtro."));
  else {
    nodes.push(h("div", { class: "cols", "aria-hidden": "true" }, h("span", {}, "Máquina"), h("span", {}, "Actividad"), h("span", {}, "CPU"), h("span", {}, "RAM"), h("span", {}, "GPU · VRAM"), h("span", {})));
    for (const [name, hint, members, key] of grouped(list)) {
      if (!members.length && ui.group === "state") continue;
      nodes.push(h("section", { class: `group${key ? ` state-${key}` : ""}`, "aria-label": name },
        h("h2", {}, name, h("span", { class: "count" }, String(members.length)), hint ? h("span", { class: "hint" }, hint) : null),
        h("div", { class: "rows", role: "list" }, members.map(row))));
    }
  }
  $("groups").replaceChildren(...nodes);
}

function renderTiles(hosts) {
  const online = hosts.filter((host) => host.status === "online" || host.status === "degraded").length;
  const running = hosts.filter((host) => state(host) === "running");
  const threads = hosts.filter(working).reduce((sum, host) => sum + host.t3.running, 0);
  const pending = hosts.filter(waiting);
  const gpus = hosts.flatMap((host) => (live(host) || {}).gpus || []).filter((gpu) => gpu.usage_percent !== null && gpu.usage_percent !== undefined);
  const gpusBusy = gpus.filter(training).length;
  const tile = (label, value, sub, attention) => h("div", { class: attention ? "tile attention" : "tile" }, h("div", { class: "label" }, label), h("div", { class: "value" }, ...value), h("div", { class: "sub" }, sub));
  $("tiles").replaceChildren(
    tile("En línea", [String(online), h("small", {}, ` / ${hosts.length}`)], `${hosts.length - online} apagadas o sin confirmar`),
    tile("Running", [String(running.length), h("small", {}, running.length === 1 ? " máquina" : " máquinas")], `${threads} ${threads === 1 ? "hilo" : "hilos"} de T3 corriendo`),
    tile("Esperando tu respuesta", [String(pending.reduce((sum, host) => sum + host.t3.waiting, 0))], pending.length ? pending.map((host) => host.name).join(", ") : "Nada pendiente", pending.length > 0),
    tile("GPU entrenando", [String(gpusBusy), h("small", {}, ` / ${gpus.length}`)], `uso ≥ ${BUSY_GPU} % y VRAM ≥ ${BUSY_VRAM} %`),
  );
}

function meter(label, used, total, valueText, title) {
  const known = used !== null && used !== undefined && total;
  const fraction = known ? Math.max(0, Math.min(1, used / total)) : 0;
  const fill = h("i");
  fill.style.width = `${(fraction * 100).toFixed(1)}%`;
  return h("div", { class: "meter", title: title || null },
    label ? h("span", { class: "m-label" }, label) : null,
    h("div", { class: known ? "bar" : "bar unknown", role: "meter", "aria-label": `${title || label}: ${valueText}`, "aria-valuemin": "0", "aria-valuemax": "100", "aria-valuenow": known ? String(Math.round(fraction * 100)) : null }, known ? fill : null),
    h("span", { class: "val" }, valueText));
}

function cpuCell(metrics) {
  const cpu = metrics.cpu || {};
  const cores = cpu.cores || [];
  const total = cpu.usage_percent;
  if (!cores.some((core) => core.usage_percent !== null && core.usage_percent !== undefined)) {
    // macOS reports only the total: one bar instead of an all-unknown heatmap.
    return meter(null, total, 100, total === null || total === undefined ? "sin dato" : pct(total), cpu.name ? `CPU · ${cpu.name}` : "CPU");
  }
  const grid = h("div", { class: "heat", role: "img", "aria-label": `CPU ${pct(total)}, ${cores.length} núcleos` });
  for (const core of cores) {
    const value = core.usage_percent;
    const known = value !== null && value !== undefined;
    const cell = h("span", { class: known ? "cell" : "cell unknown" });
    if (known) cell.style.background = heat(value);
    cell.dataset.tip = `Núcleo ${core.index}${core.logical_ids && core.logical_ids.length > 1 ? ` (hilos ${core.logical_ids.join(", ")})` : ""}: ${known ? pct(value) : "sin dato"}`;
    grid.append(cell);
  }
  return h("div", { class: "cpu", title: cpu.name || null }, grid, h("span", { class: "val" }, pct(total)));
}

function gpuCell(gpus) {
  if (!gpus.length) return h("span", { class: "none" }, "—");
  return h("div", { class: "gpus" }, gpus.map((gpu) => {
    if (gpu.memory_kind === "unified") return h("span", { class: "none", title: gpu.name }, "Integrada · uso no informado");
    const extra = [gpu.temperature_c !== null && gpu.temperature_c !== undefined ? `${Math.round(gpu.temperature_c)} °C` : null, gpu.power_w !== null && gpu.power_w !== undefined ? `${Math.round(gpu.power_w)} W` : null].filter(Boolean).join(" · ");
    const title = `GPU ${gpu.index} · ${gpu.name}${extra ? ` · ${extra}` : ""}`;
    const vram = gpu.memory_total_bytes ? `${gib(gpu.memory_used_bytes)}/${gib(gpu.memory_total_bytes)}` : "—";
    return h("div", { class: "gpu-line", title },
      meter(`G${gpu.index}`, gpu.usage_percent, 100, pct(gpu.usage_percent), title),
      meter(null, gpu.memory_used_bytes, gpu.memory_total_bytes, vram, `VRAM GPU ${gpu.index}`));
  }));
}

function threadList(host) {
  const threads = (host.t3 && host.t3.threads) || [];
  if (!threads.length) return h("p", { class: "muted" }, "Sin hilos activos.");
  return h("ul", { class: "threads" }, threads.map((thread) => h("li", {},
    h("div", { class: "t-title", title: thread.title }, thread.title || "(sin título)"),
    h("div", { class: "t-meta" },
      [thread.project, PROVIDERS[thread.provider] || thread.provider, thread.model, thread.delegated ? "subagente" : null, thread.running ? since(thread.started_at) : null].filter(Boolean).join(" · "),
      thread.waiting ? h("span", { class: "t-wait" }, " · esperando tu respuesta") : null))));
}

function activity(host) {
  const pills = [];
  const expanded = ui.expanded.has(host.id);
  const toggle = () => { expanded ? ui.expanded.delete(host.id) : ui.expanded.add(host.id); render(); };
  if (host.t3 && host.t3.installed && host.status !== "offline") {
    if (host.t3.error) pills.push(h("span", { class: "pill" }, "Hilos: no disponible"));
    else if (host.t3.stale) pills.push(h("span", { class: "pill" }, "Hilos: sin datos nuevos"));
    else {
      if (host.t3.running > 0) pills.push(h("button", { type: "button", class: "pill working", "aria-expanded": String(expanded), onclick: toggle }, `${host.t3.running} ${host.t3.running === 1 ? "hilo" : "hilos"}`));
      if (host.t3.waiting > 0) pills.push(h("button", { type: "button", class: "pill waiting", "aria-expanded": String(expanded), onclick: toggle }, `Esperando · ${host.t3.waiting}`));
      if (!host.t3.running && !host.t3.waiting) pills.push(h("span", { class: "pill" }, "T3 libre"));
    }
  }
  const busy = trainingGPUs(host);
  if (!working(host) && !waiting(host) && busy.length) pills.push(h("span", { class: "pill working" }, `GPU ${Math.round(Math.max(...busy.map((gpu) => gpu.usage_percent)))} %`));
  return pills.length ? h("div", { class: "activity" }, pills) : h("span", { class: "none" }, host.status === "offline" ? "" : "—");
}

function row(host) {
  // Only fresh readings: a stale sample gives way to the reason and its measurement time.
  const metrics = host.hidden ? null : live(host);
  const classes = ["row", `state-${state(host)}`, host.hidden ? "hidden-host" : "", waiting(host) ? "waiting" : ""].filter(Boolean).join(" ");
  const meta = [host.os, networkName(host), host.address].filter(Boolean).join(" · ");
  const badges = [];
  if (host.is_t3) badges.push(h("span", { class: "badge t3" }, "T3"));
  if (host.hidden) badges.push(h("span", { class: "badge" }, "Oculta"));

  const cells = [
    h("div", { class: "who" },
      h("span", { class: `dot ${host.status}`, title: STATUS[host.status] || host.status, "aria-label": STATUS[host.status] || host.status }),
      h("div", { class: "who-text" },
        h("div", { class: "name-line" }, h("strong", { title: host.name }, host.name), badges),
        h("div", { class: "meta", title: meta }, meta))),
    activity(host),
  ];
  if (metrics) {
    const memory = metrics.memory || {};
    cells.push(
      cpuCell(metrics),
      meter(null, memory.used_bytes, memory.total_bytes, memory.total_bytes ? `${gib(memory.used_bytes)}/${gib(memory.total_bytes)} GiB` : "sin dato", memory.kind === "unified" ? "Memoria unificada" : "RAM"),
      gpuCell(metrics.gpus || []));
  } else {
    const error = host.metrics_error && host.status !== "offline" && host.collector !== "none" && !host.hidden;
    const last = error && host.metrics ? ` · última medición ${ago(host.metrics.collected_at)}` : "";
    const text = error ? reason(host.metrics_error) + last : noteText(host);
    cells.push(h("div", { class: error ? "note error" : "note", title: text }, text));
  }

  const actions = [];
  if (host.is_t3 && host.status !== "offline") {
    actions.push(h("button", { type: "button", disabled: ui.busy.has(host.id), title: "Copiar un link de vinculación de T3 (vence en 1 h)", onclick: () => pair(host, "link") }, "Link T3"));
    actions.push(h("button", { type: "button", disabled: ui.busy.has(host.id), title: "Mostrar el QR de vinculación de T3", onclick: () => pair(host, "qr") }, "QR"));
  }
  actions.push(h("button", { type: "button", class: "quiet", title: host.hidden ? "Volver a mostrarla en todas las apps" : "Ocultarla en todas las apps", onclick: () => setHidden(host, !host.hidden) }, host.hidden ? "Mostrar" : "Ocultar"));
  cells.push(h("div", { class: "actions" }, actions));

  const expanded = ui.expanded.has(host.id) && host.t3 && host.status !== "offline";
  return h("div", { class: classes, role: "listitem", "aria-label": host.name },
    h("div", { class: metrics ? "line" : "line no-metrics" }, cells),
    expanded ? h("div", { class: "detail" }, threadList(host)) : null);
}

function noteText(host) {
  if (host.hidden) return "Oculta en todas las apps";
  if (host.status === "offline") return host.last_seen ? `Vista por última vez ${ago(host.last_seen)}` : "Apagada";
  if (host.collector === "none") return host.os ? `Sin métricas (${host.os})` : "Sin métricas";
  if (host.metrics) return `Última medición ${ago(host.metrics.collected_at)}`;
  return "Sin mediciones todavía";
}

// ---------------------------------------------------------------- actions

async function copyText(text) {
  if (navigator.clipboard && window.isSecureContext) return navigator.clipboard.writeText(text);
  // Plain-http fallback (development): a transient, off-screen textarea.
  const area = h("textarea", { "aria-hidden": "true", readonly: true });
  area.value = text;
  area.className = "offscreen";
  document.body.append(area);
  area.select();
  const ok = document.execCommand("copy");
  area.remove();
  if (!ok) throw new Error("el navegador no permitió copiar");
}

function pairRequest(host, output) {
  return api("/v1/t3/pair", { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ host_id: host.id, output }) });
}

function expiry(result) {
  return new Date(result.expires_at).toLocaleTimeString("es-AR", { hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
}

function pair(host, output) {
  // Minting runs over SSH and can take seconds: by then a browser may no longer allow a
  // clipboard write. So the clipboard write starts inside the click, with a promised value.
  const request = pairRequest(host, output === "qr" ? "both" : "link");
  let copied = null;
  if (output === "link" && window.isSecureContext && navigator.clipboard && window.ClipboardItem) {
    try {
      const text = request.then((result) => new Blob([result.pairing_url], { type: "text/plain" }));
      text.catch(() => {});
      copied = navigator.clipboard.write([new ClipboardItem({ "text/plain": text })]).then(() => true, () => false);
    } catch { copied = null; }
  }
  ui.busy.add(host.id);
  render();
  (async () => {
    try {
      const result = await request;
      if (output === "link") {
        let ok = copied ? await copied : false;
        if (!ok) ok = await copyText(result.pairing_url).then(() => true, () => false);
        if (ok) toast(`Link de T3 de ${host.name} copiado. Vence a las ${expiry(result)}.`);
        else openPairing(host, result);  // could not copy: show it to copy by hand
      } else {
        openPairing(host, result);
      }
    } catch (error) {
      toast(error.denied ? "No autorizado para vincular T3." : `No se pudo vincular T3 en ${host.name}: ${error.message}`);
    } finally {
      ui.busy.delete(host.id);
      render();
    }
  })();
}

function openPairing(host, result) {
  const dialog = $("qr-dialog");
  let link = result.pairing_url;
  $("qr-host").textContent = host.name;
  $("qr-exp").textContent = `a las ${expiry(result)}`;
  const png = result.qr_png_base64;
  $("qr-frame").hidden = !png;
  if (png) $("qr-img").src = `data:image/png;base64,${png}`;
  const field = $("qr-link");
  field.hidden = Boolean(png);
  field.value = png ? "" : link;
  $("qr-copy").onclick = async () => {
    if (!link) return;
    try { await copyText(link); toast("Link copiado."); } catch { field.hidden = false; field.value = link; field.select(); }
  };
  dialog.addEventListener("close", () => {
    // Drop the credential from the page as soon as the dialog closes.
    link = null;
    field.value = "";
    $("qr-img").removeAttribute("src");
    $("qr-copy").onclick = null;
  }, { once: true });
  dialog.showModal();
  if (!png) field.select();
}

async function setHidden(host, hidden) {
  try {
    await api(`/v1/hosts/${encodeURIComponent(host.id)}/hidden`, { method: "PUT", headers: { "Content-Type": "application/json" }, body: JSON.stringify({ hidden }) });
    toast(hidden ? `${host.name} queda oculta en todas las apps.` : `${host.name} vuelve a mostrarse.`);
    refresh();
  } catch (error) {
    toast(`No se pudo cambiar: ${error.message}`);
  }
}

// ---------------------------------------------------------------- wiring

function tooltip(event) {
  const tip = $("tooltip");
  const target = event.target.closest("[data-tip]");
  if (!target) { tip.hidden = true; return; }
  tip.textContent = target.dataset.tip;
  tip.hidden = false;
  const box = target.getBoundingClientRect();
  tip.style.left = `${Math.min(window.innerWidth - tip.offsetWidth - 8, box.left)}px`;
  tip.style.top = `${box.top - tip.offsetHeight - 6}px`;
}

async function identity() {
  try {
    const who = await api("/v1/web/identity");
    const id = who.identity || {};
    $("who").textContent = id.login || (id.node ? `${id.node}${id.tags && id.tags.length ? ` (${id.tags.join(", ")})` : ""}` : who.name);
    $("who").hidden = false;
  } catch { /* refresh() shows the access notice */ }
}

document.addEventListener("DOMContentLoaded", () => {
  const pressFilter = () => { for (const button of document.querySelectorAll("[data-filter]")) button.setAttribute("aria-pressed", String(button.dataset.filter === ui.filter)); };
  $("group-by").value = ui.group;
  $("sort-by").value = ui.sort;
  $("show-hidden").checked = ui.showHidden;
  pressFilter();
  $("search").addEventListener("input", (event) => { ui.search = event.target.value.trim().toLowerCase(); render(); });
  $("show-hidden").addEventListener("change", (event) => { ui.showHidden = event.target.checked; savePrefs(); render(); });
  $("group-by").addEventListener("change", (event) => { ui.group = event.target.value; savePrefs(); render(); });
  $("sort-by").addEventListener("change", (event) => { ui.sort = event.target.value; savePrefs(); render(); });
  for (const button of document.querySelectorAll("[data-filter]")) {
    button.addEventListener("click", () => { ui.filter = button.dataset.filter; pressFilter(); savePrefs(); render(); });
  }
  // "/" jumps to the search box, Esc clears it.
  document.addEventListener("keydown", (event) => {
    const typing = /^(INPUT|SELECT|TEXTAREA)$/.test(document.activeElement.tagName);
    if (event.key === "/" && !typing) { event.preventDefault(); $("search").focus(); }
    if (event.key === "Escape" && document.activeElement === $("search")) { $("search").value = ""; ui.search = ""; render(); }
  });
  document.addEventListener("pointerover", tooltip);
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") refresh(); else clearTimeout(timer); });
  identity();
  refresh();
});
