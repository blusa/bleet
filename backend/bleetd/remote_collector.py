"""Standalone read-only Python 3 helper, sent verbatim to allowlisted SSH hosts."""
import datetime
import json
import os
import platform
import re
import subprocess
import time
from pathlib import Path


def read(path):
    try:
        return Path(path).read_text()
    except (OSError, UnicodeError):
        return ""


def run(argv):
    try:
        result = subprocess.run(argv, capture_output=True, text=True, timeout=3, check=False)
        return result.stdout[:1_000_000] if result.returncode == 0 else ""
    except (OSError, subprocess.TimeoutExpired):
        return ""


def integer(argv):
    value = run(argv).strip()
    return int(value) if value.isdigit() else None


def collect_linux(proc_root=Path("/proc"), sys_cpu_root=Path("/sys/devices/system/cpu"), include_nvidia=True):
    result = {"platform": "linux"}
    result["before"] = read(proc_root / "stat")
    start = time.monotonic()
    time.sleep(0.5)
    result["after"] = read(proc_root / "stat")
    result["sample_window_ms"] = round((time.monotonic() - start) * 1000)
    result["meminfo"] = read(proc_root / "meminfo")
    cpu = read(proc_root / "cpuinfo")
    match = re.search(r"^(?:model name|Hardware)\s*:\s*(.+)$", cpu, re.M)
    result["cpu_name"] = match.group(1).strip() if match else platform.machine()
    result["topology"] = {}
    for path in sys_cpu_root.glob("cpu[0-9]*"):
        index = path.name[3:]
        if index.isdigit():
            result["topology"][index] = [read(path / "topology/physical_package_id").strip(), read(path / "topology/core_id").strip()]
    result["nvidia"] = run(["nvidia-smi", "--query-gpu=uuid,index,name,utilization.gpu,memory.total,memory.used,temperature.gpu,power.draw", "--format=csv,noheader,nounits"]) if include_nvidia else ""
    result["gpu_error"] = None if result["nvidia"] else "NVIDIA metrics unavailable or no NVIDIA GPU"
    return result


T3_RUNNING = """
SELECT r.thread_id, r.provider, r.requested_at, r.payload_json, t.title, p.title
FROM orchestration_v2_projection_runs r
JOIN orchestration_v2_projection_threads t ON t.thread_id = r.thread_id
LEFT JOIN projection_projects p ON p.project_id = t.project_id
WHERE r.status = 'running' AND t.deleted_at IS NULL
ORDER BY r.requested_at DESC LIMIT 50
"""
T3_WAITING = """
SELECT q.thread_id, q.kind, q.created_at, t.title, p.title
FROM orchestration_v2_projection_runtime_requests q
JOIN orchestration_v2_projection_threads t ON t.thread_id = q.thread_id
LEFT JOIN projection_projects p ON p.project_id = t.project_id
WHERE q.resolved_at IS NULL AND q.status NOT IN ('resolved', 'cancelled', 'canceled', 'expired', 'failed', 'rejected')
  AND t.deleted_at IS NULL
ORDER BY q.created_at DESC LIMIT 50
"""


def collect_t3(home=None):
    """Running T3 threads and unanswered requests: titles and timing only, read-only.

    Never reads message contents. An unknown schema is reported, not shown as idle.
    """
    database = Path(home or Path.home()) / ".t3/userdata/statev2.sqlite"
    if not database.is_file():
        return {"installed": False}
    result = {"installed": True, "threads": [], "running": None, "waiting": None, "error": None}
    try:
        import sqlite3
        connection = sqlite3.connect(f"file:{database}?mode=ro", uri=True, timeout=2)
        try:
            running = connection.execute(T3_RUNNING).fetchall()
            waiting = connection.execute(T3_WAITING).fetchall()
        finally:
            connection.close()
    except Exception:
        result["error"] = "T3 state unavailable or in an unrecognized format"
        return result
    threads = {}
    for thread_id, provider, started, payload, title, project in running:
        try:
            model = (json.loads(payload or "{}").get("modelSelection") or {}).get("model")
        except (ValueError, AttributeError):
            model = None
        threads.setdefault(thread_id, {"title": (title or "")[:200], "project": (project or "")[:120] or None, "provider": provider, "model": model if isinstance(model, str) else None, "started_at": started, "delegated": str(thread_id).startswith("thread:delegated-task"), "running": True, "waiting": False})
    for thread_id, kind, created, title, project in waiting:
        thread = threads.setdefault(thread_id, {"title": (title or "")[:200], "project": (project or "")[:120] or None, "provider": None, "model": None, "started_at": created, "delegated": str(thread_id).startswith("thread:delegated-task"), "running": False, "waiting": False})
        thread["waiting"] = True
        thread["waiting_kind"] = kind
    result["threads"] = list(threads.values())
    result["running"] = sum(1 for thread in threads.values() if thread["running"])
    result["waiting"] = sum(1 for thread in threads.values() if thread["waiting"])
    return result


def collect():
    result = {"platform": platform.system().lower()}
    if result["platform"] == "linux":
        result = collect_linux()
    elif result["platform"] == "darwin":
        result["cpu_name"] = run(["sysctl", "-n", "machdep.cpu.brand_string"]).strip() or platform.machine()
        result["logical_cores"] = integer(["sysctl", "-n", "hw.logicalcpu"])
        result["physical_cores"] = integer(["sysctl", "-n", "hw.physicalcpu"])
        result["total_bytes"] = integer(["sysctl", "-n", "hw.memsize"])
        result["unified"] = "Apple" in result["cpu_name"]
        vm = run(["vm_stat"])
        page_match = re.search(r"page size of (\d+) bytes", vm)
        pages = dict((key.strip(), int(value)) for key, value in re.findall(r"^([^:\n]+):\s*(\d+)", vm, re.M))
        keys = ["Pages active", "Pages wired down", "Pages occupied by compressor"]
        result["used_bytes"] = sum(pages[key] for key in keys) * int(page_match.group(1)) if page_match and all(key in pages for key in keys) else None
        top = run(["top", "-l", "2", "-n", "0", "-s", "1"])
        samples = re.findall(r"CPU usage:.*?([\d.]+)% idle", top)
        result["cpu_usage"] = round(100 - float(samples[-1]), 2) if samples else None
        result["sample_window_ms"] = 1000
    else:
        raise RuntimeError("unsupported platform")
    try:
        result["t3"] = collect_t3()
    except Exception:
        result["t3"] = {"installed": None, "error": "T3 state unavailable"}
    result["collected_at"] = datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z")
    return result


if __name__ == "__main__":
    print(json.dumps(collect()))
