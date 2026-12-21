#!/usr/bin/env python3
"""Write a read-only 4090 host/GPU/container status snapshot for Yori."""
import json
import concurrent.futures
import fcntl
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

OUT_PATH = os.environ.get("YORI_HOST_STATUS_PATH", "/opt/yori/data/host_status.json")
KEY_SERVICES = [
    ("yori-inbox-1", "Yori 主服务"),
    ("yori-adguardhome-1", "AdGuard Home"),
    ("yori-frps-1", "frps 隧道 (备用机)"),
    ("pbox-app-1", "发给自己 (app)"),
    ("grafana", "Grafana"),
    ("new-api", "API Gateway"),
]


def read_mem():
    info = {}
    with open("/proc/meminfo", encoding="utf-8") as f:
        for line in f:
            parts = line.split(":")
            if len(parts) == 2:
                info[parts[0].strip()] = int(parts[1].strip().split()[0])
    total = info.get("MemTotal", 0) // 1024
    avail = info.get("MemAvailable", info.get("MemFree", 0)) // 1024
    return max(0, total - avail), total


def read_uptime():
    with open("/proc/uptime", encoding="utf-8") as f:
        return int(float(f.read().split()[0]))


def read_disk():
    st = os.statvfs("/")
    total = st.f_blocks * st.f_frsize
    free = st.f_bavail * st.f_frsize
    used = total - (st.f_bfree * st.f_frsize)
    pct = round(used / total * 100, 1) if total > 0 else 0.0
    gb = 1024 ** 3
    return round(used / gb, 1), round(total / gb, 1), round(free / gb, 1), pct


def read_gpus():
    if not shutil.which("nvidia-smi"):
        return []
    try:
        out = subprocess.check_output(
            [
                "nvidia-smi",
                "--query-gpu=index,name,utilization.gpu,memory.used,memory.total,temperature.gpu,power.draw",
                "--format=csv,noheader,nounits",
            ],
            text=True,
            timeout=5,
        )
    except Exception:
        return []
    gpus = []
    for line in out.strip().splitlines():
        parts = [p.strip() for p in line.split(",")]
        if len(parts) < 7:
            continue
        def fnum(s):
            try:
                return float(s)
            except Exception:
                return 0.0
        gpus.append({
            "index": int(fnum(parts[0])),
            "name": parts[1].replace("NVIDIA GeForce ", ""),
            "util_pct": int(round(fnum(parts[2]))),
            "mem_used_mb": int(round(fnum(parts[3]))),
            "mem_total_mb": int(round(fnum(parts[4]))),
            "temp_c": int(round(fnum(parts[5]))),
            "power_w": round(fnum(parts[6]), 1),
        })
    return gpus


def read_containers():
    try:
        out = subprocess.check_output(
            ["docker", "ps", "-a", "--format", "{{.Names}}|{{.State}}|{{.Status}}"],
            text=True,
            timeout=8,
        )
    except Exception:
        return 0, [], []
    by_name = {}
    running_count = 0
    alerts = []
    for line in out.strip().splitlines():
        parts = line.split("|", 2)
        if len(parts) != 3:
            continue
        name, state, status = parts
        by_name[name] = (state, status)
        if state == "running":
            running_count += 1
        if state == "restarting" or "unhealthy" in status.lower():
            alerts.append({"name": name, "state": state, "status": status})
    services = []
    for cname, label in KEY_SERVICES:
        if cname in by_name:
            state, status = by_name[cname]
            services.append({
                "name": cname,
                "label": label,
                "running": state == "running",
                "healthy": "unhealthy" not in status.lower() and state == "running",
                "status": status,
            })
        else:
            services.append({
                "name": cname,
                "label": label,
                "running": False,
                "healthy": False,
                "status": "not found",
            })
    return running_count, services, alerts[:10]


NEW_API_QUOTA_CONTAINERS = [
    ("prod", "new-api-quota-monitor-prod"),
    ("dev", "new-api-quota-monitor-dev"),
    ("feat", "new-api-quota-monitor-feat"),
]
_RE_QUOTA_HEALTHY = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})[^ ]* INFO balance healthy account=(\S+) quota=(\d+)")
_RE_QUOTA_REFILL = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})[^ ]* INFO quota increased account=(\S+) before=(\d+) added=(\d+) target=(\d+)")
_RE_QUOTA_IDLE = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})[^ ]* INFO .*idle:\s*(.+)$")
_RE_QUOTA_ERR = re.compile(r"^(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})[^ ]* ERROR (.+)$")


def read_new_api_quota(env_name, cname):
    try:
        out = subprocess.check_output(
            ["docker", "logs", "--tail", "100", cname],
            stderr=subprocess.STDOUT,
            text=True,
            timeout=5,
        )
    except Exception:
        return {"env": env_name, "account": "", "quota": 0, "quota_usd": 0.0, "status": "unavailable", "updated_at": "", "message": "日志不可用"}
    item = None
    for line in reversed(out.strip().splitlines()):
        line = line.strip()
        if m := _RE_QUOTA_HEALTHY.match(line):
            q = int(m.group(3))
            item = {"env": env_name, "account": m.group(2), "quota": q, "quota_usd": round(q / 500000.0, 2), "status": "healthy", "updated_at": m.group(1), "message": "余额正常"}
            break
        if m := _RE_QUOTA_REFILL.match(line):
            q = int(m.group(5))
            item = {"env": env_name, "account": m.group(2), "quota": q, "quota_usd": round(q / 500000.0, 2), "status": "refilled", "updated_at": m.group(1), "message": f"已自动补足 +{m.group(4)}"}
            break
        if m := _RE_QUOTA_IDLE.match(line):
            item = {"env": env_name, "account": "", "quota": 0, "quota_usd": 0.0, "status": "idle", "updated_at": m.group(1), "message": "未配置监控账号"}
            break
        if m := _RE_QUOTA_ERR.match(line):
            item = {"env": env_name, "account": "", "quota": 0, "quota_usd": 0.0, "status": "error", "updated_at": m.group(1), "message": m.group(2)[:80]}
            break
    if item is None:
        item = {"env": env_name, "account": "", "quota": 0, "quota_usd": 0.0, "status": "unknown", "updated_at": "", "message": "暂无配额日志"}
    return item


def read_new_api_quotas():
    with concurrent.futures.ThreadPoolExecutor(max_workers=len(NEW_API_QUOTA_CONTAINERS)) as executor:
        futures = [executor.submit(read_new_api_quota, env_name, cname) for env_name, cname in NEW_API_QUOTA_CONTAINERS]
        return [future.result() for future in futures]


def collect():
    load1, load5, load15 = os.getloadavg()
    mem_used, mem_total = read_mem()
    disk_used, disk_total, disk_free, disk_pct = read_disk()
    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as executor:
        gpu_future = executor.submit(read_gpus)
        container_future = executor.submit(read_containers)
        quota_future = executor.submit(read_new_api_quotas)
        gpus = gpu_future.result()
        running_count, services, alerts = container_future.result()
        quotas = quota_future.result()
    snap = {
        "updated_at": int(time.time()),
        "hostname": socket.gethostname(),
        "uptime_sec": read_uptime(),
        "cpu_count": os.cpu_count() or 0,
        "load_1": round(load1, 2),
        "load_5": round(load5, 2),
        "load_15": round(load15, 2),
        "mem_used_mb": mem_used,
        "mem_total_mb": mem_total,
        "disk_used_gb": disk_used,
        "disk_total_gb": disk_total,
        "disk_free_gb": disk_free,
        "disk_pct": disk_pct,
        "gpus": gpus,
        "containers_running": running_count,
        "services": services,
        "alerts": alerts,
        "new_api_quotas": quotas,
    }
    output_dir = os.path.dirname(OUT_PATH) or "."
    os.makedirs(output_dir, exist_ok=True)
    with tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", dir=output_dir, prefix=".host_status.", delete=False
    ) as f:
        tmp_path = f.name
        json.dump(snap, f, ensure_ascii=False)
        f.write("\n")
        f.flush()
        os.fsync(f.fileno())
    os.chmod(tmp_path, 0o644)
    os.replace(tmp_path, OUT_PATH)
    directory_fd = os.open(output_dir, os.O_DIRECTORY)
    try:
        os.fsync(directory_fd)
    finally:
        os.close(directory_fd)


def main():
    lock_path = OUT_PATH + ".lock"
    output_dir = os.path.dirname(OUT_PATH) or "."
    os.makedirs(output_dir, exist_ok=True)
    with open(lock_path, "w", encoding="utf-8") as lock_file:
        try:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        collect()
        if "--loop-once" in sys.argv:
            time.sleep(28)
            collect()


if __name__ == "__main__":
    main()
