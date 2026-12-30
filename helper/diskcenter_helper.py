#!/usr/bin/env python3
"""Disk Center plugin helper.

Short-lived JSON commands for the Disk Center settings tab:
- disks: collect information from /sys, UDisks2 (busctl) or smartctl
- benchmark: safe file-based CrystalDiskMark-style benchmark in a mount
- cancel-benchmark: ask a running benchmark to stop

The helper writes only to the plugin data/run/cache directories and to the
single temporary benchmark file in the selected test directory.
"""

import argparse
import glob
import json
import math
import mmap
import os
import random
import re
import shutil
import signal
import statistics
import subprocess
import sys
import threading
import time
from datetime import datetime, timezone

APP_NAME = "DiskCenter"
UDISKS_BUS = "org.freedesktop.UDisks2"
UDISKS_PATH = "/org/freedesktop/UDisks2"
BENCH_TMP_NAME = ".diskcenter-bench.tmp"
BENCH_TESTS = [
    {"id": "seq1m_q8t1", "label": "SEQ1M Q8T1", "block": 1024 * 1024, "workers": 8, "random": False},
    {"id": "seq1m_q1t1", "label": "SEQ1M Q1T1", "block": 1024 * 1024, "workers": 1, "random": False},
    {"id": "rnd4k_q32t16", "label": "RND4K Q32T16", "block": 4096, "workers": 32, "random": True},
    {"id": "rnd4k_q1t1", "label": "RND4K Q1T1", "block": 4096, "workers": 1, "random": True},
]


class HelperError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code
        self.message = message


class Paths:
    def __init__(self, data_dir, run_dir, cache_dir):
        self.data_dir = os.path.abspath(data_dir)
        self.run_dir = os.path.abspath(run_dir)
        self.cache_dir = os.path.abspath(cache_dir)
        for folder in (self.data_dir, self.run_dir, self.cache_dir):
            try:
                os.makedirs(folder, exist_ok=True)
                os.chmod(folder, 0o700)
            except OSError:
                pass
        self.bench_state = os.path.join(self.run_dir, "bench.json")
        self.bench_cancel = os.path.join(self.run_dir, "bench.cancel")
        self.last_bench = os.path.join(self.data_dir, "last_bench.json")


def now_iso():
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat()


def read_text(path, default=""):
    try:
        with open(path, "r", encoding="utf-8", errors="replace") as handle:
            return handle.read().strip()
    except Exception:
        return default


def read_int(path, default=0):
    try:
        return int(read_text(path, str(default)).strip() or default)
    except Exception:
        return default


def write_json_inplace(path, obj, mode=0o600):
    try:
        data = json.dumps(obj, ensure_ascii=False, separators=(",", ":")) + "\n"
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(data)
            handle.flush()
        try:
            os.chmod(path, mode)
        except OSError:
            pass
        return True
    except Exception:
        return False


def atomic_write_json(path, obj, mode=0o600):
    directory = os.path.dirname(os.path.abspath(path))
    try:
        os.makedirs(directory, exist_ok=True)
    except OSError:
        pass
    tmp = "%s.tmp.%d" % (path, os.getpid())
    try:
        data = json.dumps(obj, ensure_ascii=False, indent=2) + "\n"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as handle:
            handle.write(data)
            handle.flush()
            os.fsync(handle.fileno())
        os.chmod(tmp, mode)
        os.replace(tmp, path)
    except Exception:
        try:
            if os.path.exists(tmp):
                os.unlink(tmp)
        except OSError:
            pass


def read_json(path, default=None):
    try:
        with open(path, "r", encoding="utf-8") as handle:
            return json.load(handle)
    except Exception:
        return default


def run_cmd(argv, timeout=10):
    try:
        proc = subprocess.run(
            argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=timeout,
            env=dict(os.environ, LC_ALL="C", LANG="C"),
        )
        return proc.returncode, proc.stdout or "", proc.stderr or ""
    except Exception as exc:
        return 127, "", str(exc)


def unescape_mount(value):
    return re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), str(value or ""))


def read_mounts():
    entries = []
    try:
        with open("/proc/mounts", "r", encoding="utf-8", errors="replace") as handle:
            lines = handle.read().splitlines()
    except Exception:
        lines = []
    for line in lines:
        parts = line.split()
        if len(parts) < 3:
            continue
        source = unescape_mount(parts[0])
        mountpoint = unescape_mount(parts[1])
        fstype = parts[2]
        if not source.startswith("/dev/"):
            continue
        if fstype in ("autofs", "squashfs", "iso9660"):
            continue
        real = os.path.realpath(source)
        entries.append({
            "source": source,
            "real_source": real,
            "basename": os.path.basename(real),
            "mountpoint": mountpoint,
            "fstype": fstype,
        })
    return entries


def stat_usage(mountpoint):
    try:
        st = os.statvfs(mountpoint)
        total = int(st.f_blocks) * int(st.f_frsize)
        free = int(st.f_bavail) * int(st.f_frsize)
        return {
            "total_bytes": total,
            "free_bytes": free,
            "used_bytes": max(0, total - free),
        }
    except Exception:
        return {"total_bytes": 0, "free_bytes": 0, "used_bytes": 0}


def home_cache_dir():
    home = os.path.expanduser("~")
    cache = os.environ.get("XDG_CACHE_HOME") or os.path.join(home, ".cache")
    return os.path.join(cache, "disk-center-bench")


def bench_dir_for_mount(mountpoint):
    home = os.path.expanduser("~")
    try:
        mnt_dev = os.stat(mountpoint).st_dev
    except Exception:
        return "", False
    try:
        if os.path.isdir(mountpoint) and os.access(mountpoint, os.W_OK):
            return mountpoint, True
    except Exception:
        pass
    try:
        if os.stat(home).st_dev == mnt_dev and os.access(home, os.W_OK):
            return home_cache_dir(), True
    except Exception:
        pass
    return "", False


def detect_nvme_controller(disk_name):
    match = re.match(r"^(nvme\d+)n\d+$", disk_name)
    if match:
        ctrl = match.group(1)
        if os.path.isdir(os.path.join("/sys/class/nvme", ctrl)):
            return ctrl
    try:
        real = os.path.realpath(os.path.join("/sys/block", disk_name, "device"))
    except Exception:
        real = ""
    match = re.search(r"/nvme/(nvme\d+)(?:/|$)", real)
    if match and os.path.isdir(os.path.join("/sys/class/nvme", match.group(1))):
        return match.group(1)
    return ""


def read_temperatures(disk_name, nvme_ctrl):
    temps = []
    roots = []
    if nvme_ctrl:
        roots.extend(glob.glob(os.path.join("/sys/class/nvme", nvme_ctrl, "hwmon*")))
    roots.extend(glob.glob(os.path.join("/sys/block", disk_name, "device", "hwmon*")))
    seen = set()
    for root in roots:
        real_root = os.path.realpath(root)
        if real_root in seen:
            continue
        seen.add(real_root)
        for path in sorted(glob.glob(os.path.join(root, "temp*_input"))):
            base = path[:-6]
            try:
                raw = float(read_text(path, ""))
                value = raw / 1000.0 if raw > 1000 else raw
                if value < -50 or value > 200:
                    continue
                label = read_text(base + "_label", "")
                if not label:
                    label = os.path.basename(base).replace("temp", "Sensor ")
                entry = {"label": label, "value_c": round(value, 1)}
                max_raw = read_text(base + "_max", "")
                crit_raw = read_text(base + "_crit", "")
                try:
                    if max_raw:
                        mv = float(max_raw) / 1000.0
                        if -50 <= mv <= 200:
                            entry["max_c"] = round(mv, 1)
                except Exception:
                    pass
                try:
                    if crit_raw:
                        cv = float(crit_raw) / 1000.0
                        if -50 <= cv <= 200:
                            entry["crit_c"] = round(cv, 1)
                except Exception:
                    pass
                temps.append(entry)
            except Exception:
                continue
    return temps


def list_partitions(disk_name, mounts):
    result = []
    base = os.path.join("/sys/block", disk_name)
    try:
        children = sorted(os.listdir(base))
    except Exception:
        children = []
    by_basename = {}
    for mount in mounts:
        by_basename.setdefault(mount["basename"], mount)
    for child in children:
        child_path = os.path.join(base, child)
        if not os.path.isdir(child_path):
            continue
        if not os.path.isfile(os.path.join(child_path, "partition")):
            continue
        size_bytes = read_int(os.path.join(child_path, "size"), 0) * 512
        if size_bytes <= 0:
            continue
        mount = by_basename.get(child)
        item = {
            "name": child,
            "path": "/dev/" + child,
            "size_bytes": size_bytes,
            "fstype": mount["fstype"] if mount else "",
            "mountpoint": mount["mountpoint"] if mount else "",
            "total_bytes": 0,
            "free_bytes": 0,
            "used_bytes": 0,
        }
        if mount:
            usage = stat_usage(mount["mountpoint"])
            item.update(usage)
        result.append(item)
    return result


def busctl_json(args, timeout=8):
    code, out, err = run_cmd(["busctl", "--json=short"] + list(args), timeout=timeout)
    if code != 0:
        raise RuntimeError((err or out).strip()[:300])
    return json.loads(out)


def variant_value(node):
    if isinstance(node, dict) and "type" in node and "data" in node:
        return node["data"]
    return node


def variant_dict(node):
    if not isinstance(node, dict) or "data" not in node:
        return {}
    data = node.get("data")
    if isinstance(data, list) and data and isinstance(data[0], dict):
        return data[0]
    if isinstance(data, dict):
        return data
    return {}


def udisks_getall(path, interface):
    raw = busctl_json([
        "call", UDISKS_BUS, path, "org.freedesktop.DBus.Properties", "GetAll",
        "s", interface,
    ])
    props = variant_dict(raw)
    return {key: variant_value(val) for key, val in props.items() if isinstance(val, dict) and "data" in val}


def udisks_drive_path(block_name):
    block_path = "%s/block_devices/%s" % (UDISKS_PATH, block_name)
    try:
        raw = busctl_json([
            "get-property", UDISKS_BUS, block_path,
            "org.freedesktop.UDisks2.Block", "Drive",
        ])
        path = raw.get("data") if isinstance(raw, dict) else ""
        if isinstance(path, str) and path.startswith(UDISKS_PATH + "/drives/"):
            return path
    except Exception:
        pass
    return ""


def parse_udisks_ata_attrs(raw):
    attrs = []

    def walk(node):
        if isinstance(node, dict):
            if "data" in node:
                walk(node["data"])
            return
        if not isinstance(node, list):
            return
        if len(node) >= 8 and isinstance(node[0], int) and isinstance(node[1], str):
            attr_id, name, flags, value, worst, threshold, pretty, pretty_unit = node[:8]
            attrs.append({
                "id": attr_id,
                "name": name,
                "flags": flags,
                "value": value,
                "worst": worst,
                "threshold": threshold,
                "raw": str(pretty) if pretty is not None else "",
                "pretty": pretty,
                "pretty_unit": pretty_unit,
            })
            return
        for item in node:
            walk(item)

    walk(raw)
    return attrs


def smart_from_udisks(block_name):
    drive_path = udisks_drive_path(block_name)
    if not drive_path:
        return None
    try:
        drive = udisks_getall(drive_path, "org.freedesktop.UDisks2.Drive")
    except Exception:
        drive = {}
    # NVMe controller
    try:
        controller = udisks_getall(drive_path, "org.freedesktop.UDisks2.NVMe.Controller")
    except Exception:
        controller = {}
    if controller:
        warnings = controller.get("SmartCriticalWarning") or []
        if not isinstance(warnings, list):
            warnings = []
        try:
            attr_raw = busctl_json([
                "call", UDISKS_BUS, drive_path, "org.freedesktop.UDisks2.NVMe.Controller",
                "SmartGetAttributes", "a{sv}", "0",
            ])
            attrs_raw = variant_dict(attr_raw)
            attrs = {key: variant_value(val) for key, val in attrs_raw.items() if isinstance(val, dict) and "data" in val}
        except Exception:
            attrs = {}
        temp_k = controller.get("SmartTemperature")
        temp_c = round(float(temp_k) - 273.15, 1) if isinstance(temp_k, (int, float)) and temp_k else None
        sensors = []
        for item in attrs.get("temp_sensors") or []:
            try:
                if isinstance(item, dict):
                    item = variant_value(item)
                if isinstance(item, (int, float)) and item > 0:
                    sensors.append(round(float(item) - 273.15, 1))
            except Exception:
                continue
        wctemp = attrs.get("wctemp")
        cctemp = attrs.get("cctemp")
        smart = {
            "available": True,
            "source": "udisks2",
            "interface": "NVMe",
            "passed": len(warnings) == 0,
            "critical_warning": [str(x) for x in warnings],
            "temperature_c": temp_c,
            "power_on_hours": controller.get("SmartPowerOnHours"),
            "power_cycles": attrs.get("power_cycles"),
            "percentage_used": attrs.get("percent_used"),
            "available_spare": attrs.get("avail_spare"),
            "spare_threshold": attrs.get("spare_thresh"),
            "data_read_bytes": attrs.get("total_data_read"),
            "data_written_bytes": attrs.get("total_data_written"),
            "controller_busy_minutes": attrs.get("ctrl_busy_time"),
            "unsafe_shutdowns": attrs.get("unsafe_shutdowns"),
            "media_errors": attrs.get("media_errors"),
            "error_log_entries": attrs.get("num_err_log_entries"),
            "temperature_sensors_c": sensors,
            "warning_temp_c": round(float(wctemp) - 273.15, 1) if isinstance(wctemp, (int, float)) and wctemp else None,
            "critical_temp_c": round(float(cctemp) - 273.15, 1) if isinstance(cctemp, (int, float)) and cctemp else None,
            "warning_temp_minutes": attrs.get("warning_temp_time"),
            "critical_temp_minutes": attrs.get("critical_temp_time"),
            "self_test": controller.get("SmartSelftestStatus", ""),
            "nvme_revision": controller.get("NVMeRevision", ""),
            "updated_at": controller.get("SmartUpdated", 0),
            "attributes": [],
        }
        if smart["temperature_c"] is None and sensors:
            smart["temperature_c"] = sensors[0]
        return smart
    # ATA / SATA
    try:
        ata = udisks_getall(drive_path, "org.freedesktop.UDisks2.Drive.Ata")
    except Exception:
        ata = {}
    if ata and ata.get("SmartSupported") is True:
        attrs = []
        try:
            raw = busctl_json([
                "call", UDISKS_BUS, drive_path, "org.freedesktop.UDisks2.Drive.Ata",
                "SmartGetAttributes", "a{sv}", "0",
            ])
            attrs = parse_udisks_ata_attrs(raw)
        except Exception:
            attrs = []
        failing = int(ata.get("SmartNumAttributesFailing") or 0)
        failed_past = int(ata.get("SmartNumAttributesFailedInThePast") or 0)
        bad_sectors = int(ata.get("SmartNumBadSectors") or 0)
        temp_k = ata.get("SmartTemperature")
        temp_c = round(float(temp_k) - 273.15, 1) if isinstance(temp_k, (int, float)) and temp_k else None
        passed = not bool(ata.get("SmartFailing", False))
        if failing > 0:
            passed = False
        return {
            "available": True,
            "source": "udisks2",
            "interface": "ATA",
            "passed": passed,
            "critical_warning": [],
            "temperature_c": temp_c,
            "power_on_hours": int((ata.get("SmartPowerOnSeconds") or 0) // 3600) if ata.get("SmartPowerOnSeconds") else None,
            "power_cycles": None,
            "percentage_used": None,
            "available_spare": None,
            "spare_threshold": None,
            "data_read_bytes": None,
            "data_written_bytes": None,
            "controller_busy_minutes": None,
            "unsafe_shutdowns": None,
            "media_errors": bad_sectors if bad_sectors > 0 else 0,
            "error_log_entries": None,
            "temperature_sensors_c": [],
            "warning_temp_c": None,
            "critical_temp_c": None,
            "warning_temp_minutes": None,
            "critical_temp_minutes": None,
            "self_test": ata.get("SmartSelftestStatus", ""),
            "nvme_revision": "",
            "updated_at": ata.get("SmartUpdated", 0),
            "failed_attributes": failed_past,
            "bad_sectors": bad_sectors,
            "attributes": attrs,
        }
    return None


def parse_smartctl_json(data):
    smart_status = data.get("smart_status") if isinstance(data.get("smart_status"), dict) else {}
    passed = smart_status.get("passed") if isinstance(smart_status.get("passed"), bool) else None
    temp_obj = data.get("temperature") if isinstance(data.get("temperature"), dict) else {}
    temp_c = temp_obj.get("current") if isinstance(temp_obj.get("current"), (int, float)) else None
    power = data.get("power_on_time") if isinstance(data.get("power_on_time"), dict) else {}
    hours = power.get("hours") if isinstance(power.get("hours"), (int, float)) else None
    cycles = data.get("power_cycle_count") if isinstance(data.get("power_cycle_count"), (int, float)) else None
    nvme = data.get("nvme_smart_health_information_log") if isinstance(data.get("nvme_smart_health_information_log"), dict) else None
    ata = data.get("ata_smart_attributes") if isinstance(data.get("ata_smart_attributes"), dict) else None
    if nvme is not None:
        crit = int(nvme.get("critical_warning") or 0)
        warnings = []
        for bit, name in ((0, "spare"), (1, "temperature"), (2, "degraded"), (3, "readonly"), (4, "volatile_mem"), (5, "pmr_readonly")):
            if crit & (1 << bit):
                warnings.append(name)
        sensors = []
        for value in nvme.get("temperature_sensors") or []:
            try:
                if value and value > 0:
                    temp = float(value)
                    if temp > 200:
                        temp -= 273.15
                    sensors.append(round(temp, 1))
            except Exception:
                continue
        return {
            "available": True,
            "source": "smartctl",
            "interface": "NVMe",
            "passed": passed if passed is not None else (len(warnings) == 0),
            "critical_warning": warnings,
            "temperature_c": round(float(nvme.get("temperature")), 1) if isinstance(nvme.get("temperature"), (int, float)) else temp_c,
            "power_on_hours": nvme.get("power_on_hours", hours),
            "power_cycles": nvme.get("power_cycles", cycles),
            "percentage_used": nvme.get("percentage_used"),
            "available_spare": nvme.get("available_spare"),
            "spare_threshold": nvme.get("available_spare_threshold"),
            "data_read_bytes": int(nvme.get("data_units_read") or 0) * 512000 if nvme.get("data_units_read") is not None else None,
            "data_written_bytes": int(nvme.get("data_units_written") or 0) * 512000 if nvme.get("data_units_written") is not None else None,
            "controller_busy_minutes": nvme.get("controller_busy_time"),
            "unsafe_shutdowns": nvme.get("unsafe_shutdowns"),
            "media_errors": nvme.get("media_errors"),
            "error_log_entries": nvme.get("num_err_log_entries"),
            "temperature_sensors_c": sensors,
            "warning_temp_c": None,
            "critical_temp_c": None,
            "warning_temp_minutes": nvme.get("warning_temp_time"),
            "critical_temp_minutes": nvme.get("critical_comp_time"),
            "self_test": "",
            "nvme_revision": data.get("nvme_version", {}).get("string", "") if isinstance(data.get("nvme_version"), dict) else "",
            "updated_at": 0,
            "attributes": [],
        }
    attributes = []
    if ata and isinstance(ata.get("table"), list):
        for row in ata.get("table") or []:
            if not isinstance(row, dict):
                continue
            raw = row.get("raw") if isinstance(row.get("raw"), dict) else {}
            attributes.append({
                "id": row.get("id", 0),
                "name": str(row.get("name", "")),
                "flags": row.get("flags", 0),
                "value": row.get("value", -1),
                "worst": row.get("worst", -1),
                "threshold": row.get("thresh", -1),
                "raw": str(raw.get("string", raw.get("value", ""))),
                "pretty": raw.get("value", 0),
                "pretty_unit": 0,
            })
    fail_now = sum(1 for item in attributes if item.get("value", 1) > 0 and item.get("threshold", 0) > 0 and item["value"] <= item["threshold"])
    return {
        "available": True,
        "source": "smartctl",
        "interface": "ATA" if ata is not None else "Unknown",
        "passed": passed if passed is not None else (fail_now == 0),
        "critical_warning": [],
        "temperature_c": temp_c,
        "power_on_hours": hours,
        "power_cycles": cycles,
        "percentage_used": None,
        "available_spare": None,
        "spare_threshold": None,
        "data_read_bytes": None,
        "data_written_bytes": None,
        "controller_busy_minutes": None,
        "unsafe_shutdowns": None,
        "media_errors": None,
        "error_log_entries": None,
        "temperature_sensors_c": [],
        "warning_temp_c": None,
        "critical_temp_c": None,
        "warning_temp_minutes": None,
        "critical_temp_minutes": None,
        "self_test": "",
        "nvme_revision": "",
        "updated_at": 0,
        "failed_attributes": fail_now,
        "attributes": attributes,
    }


def smart_from_smartctl(block_name):
    binary = shutil.which("smartctl")
    if not binary:
        return {"available": False, "reason": "missing_tool", "source": "smartctl", "message": "smartctl is not installed"}
    device = "/dev/" + block_name
    code, out, err = run_cmd([binary, "-j", "-a", device], timeout=12)
    try:
        data = json.loads(out) if out.strip() else None
    except Exception:
        data = None
    if isinstance(data, dict):
        messages = ((data.get("smartctl") or {}).get("messages") or []) if isinstance(data.get("smartctl"), dict) else []
        errors = [m.get("string", "") for m in messages if isinstance(m, dict) and m.get("severity") == "error"]
        if data.get("smart_status") or data.get("nvme_smart_health_information_log") or data.get("ata_smart_attributes"):
            return parse_smartctl_json(data)
        lowered = " ".join(errors + [err]).lower()
        if "permission denied" in lowered or "operation not permitted" in lowered:
            return {"available": False, "reason": "permission", "source": "smartctl", "message": (errors[0] if errors else "Permission denied")[:240]}
        if "unknown usb bridge" in lowered or "unsupported" in lowered:
            return {"available": False, "reason": "unsupported", "source": "smartctl", "message": (errors[0] if errors else "Unsupported device")[:240]}
        if errors:
            return {"available": False, "reason": "error", "source": "smartctl", "message": errors[0][:240]}
    lowered = (err or "").lower()
    if "permission" in lowered:
        return {"available": False, "reason": "permission", "source": "smartctl", "message": err.strip()[:240]}
    return {"available": False, "reason": "error", "source": "smartctl", "message": (err or "smartctl failed").strip()[:240]}


def drive_health_info(smart):
    if not isinstance(smart, dict) or not smart.get("available"):
        return "unknown"
    if smart.get("passed") is False:
        return "bad"
    if smart.get("critical_warning"):
        return "caution"
    if isinstance(smart.get("media_errors"), (int, float)) and smart.get("media_errors") > 0:
        return "caution"
    if isinstance(smart.get("failed_attributes"), (int, float)) and smart.get("failed_attributes") > 0:
        return "caution"
    if isinstance(smart.get("percentage_used"), (int, float)) and smart.get("percentage_used") >= 90:
        return "caution"
    return "good"


def read_disk_info(disk_name, mounts):
    base = os.path.join("/sys/block", disk_name)
    size_bytes = read_int(os.path.join(base, "size"), 0) * 512
    if size_bytes <= 0:
        return None
    nvme_ctrl = detect_nvme_controller(disk_name)
    device_real = os.path.realpath(os.path.join(base, "device"))
    transport = "nvme" if nvme_ctrl else ""
    if not transport:
        if "/usb" in device_real:
            transport = "usb"
        elif "/ata" in device_real or "/scsi" in device_real or "/host" in device_real:
            transport = "sata"
    if transport not in ("nvme", "usb", "sata"):
        transport = "block"
    model = read_text(os.path.join(base, "device", "model"), "")
    vendor = read_text(os.path.join(base, "device", "vendor"), "")
    serial = read_text(os.path.join(base, "device", "serial"), "")
    firmware = read_text(os.path.join(base, "device", "rev"), "")
    if nvme_ctrl:
        ctrl_base = os.path.join("/sys/class/nvme", nvme_ctrl)
        model = read_text(os.path.join(ctrl_base, "model"), model)
        serial = read_text(os.path.join(ctrl_base, "serial"), serial)
        firmware = read_text(os.path.join(ctrl_base, "firmware_rev"), firmware)
    rotational = read_int(os.path.join(base, "queue", "rotational"), 0) == 1
    removable = read_int(os.path.join(base, "removable"), 0) == 1
    logical_block = read_int(os.path.join(base, "queue", "logical_block_size"), 512)
    physical_block = read_int(os.path.join(base, "queue", "physical_block_size"), logical_block)
    temps = read_temperatures(disk_name, nvme_ctrl)
    temp_c = temps[0]["value_c"] if temps else None

    # UDisks2 enriches serial/model and provides unprivileged SMART.
    drive = {}
    drive_path = udisks_drive_path(disk_name)
    if drive_path:
        try:
            drive = udisks_getall(drive_path, "org.freedesktop.UDisks2.Drive")
        except Exception:
            drive = {}
    if drive:
        model = str(drive.get("Model") or model).strip()
        vendor = str(drive.get("Vendor") or vendor).strip()
        serial = str(drive.get("Serial") or serial).strip()
        firmware = str(drive.get("Revision") or firmware).strip()
        if drive.get("RotationRate") == 0:
            rotational = False
        if drive.get("Removable") is True:
            removable = True

    smart = None
    try:
        smart = smart_from_udisks(disk_name)
    except Exception:
        smart = None
    if smart is None:
        smart = smart_from_smartctl(disk_name)
    if not smart:
        smart = {"available": False, "reason": "unsupported", "message": "SMART data is not available"}
    if smart.get("source") == "smartctl" and smart.get("available") is False:
        # If udisks2 is installed but had no interface, keep the smartctl reason.
        pass
    if smart.get("available") and smart.get("temperature_c") is None and temp_c is not None:
        smart["temperature_c"] = temp_c
    if temp_c is None and smart.get("temperature_c") is not None:
        temp_c = smart.get("temperature_c")

    partitions = list_partitions(disk_name, mounts)
    health = drive_health_info(smart)
    if not model:
        model = disk_name
    kind = "nvme" if nvme_ctrl else ("usb" if transport == "usb" or removable else ("hdd" if rotational else "ssd"))
    bench_targets = []
    for part in partitions:
        if not part.get("mountpoint"):
            continue
        bench_dir, writable = bench_dir_for_mount(part["mountpoint"])
        bench_targets.append({
            "id": "%s:%s" % (disk_name, part["mountpoint"]),
            "disk": disk_name,
            "device": part["path"],
            "mountpoint": part["mountpoint"],
            "fstype": part["fstype"],
            "bench_dir": bench_dir,
            "writable": writable,
            "total_bytes": part.get("total_bytes", 0),
            "free_bytes": part.get("free_bytes", 0),
        })
    info = {
        "name": disk_name,
        "path": "/dev/" + disk_name,
        "model": model,
        "vendor": vendor,
        "serial": serial,
        "firmware": firmware,
        "size_bytes": size_bytes,
        "logical_block_size": logical_block,
        "physical_block_size": physical_block,
        "rotational": rotational,
        "removable": removable,
        "transport": transport,
        "kind": kind,
        "nvme_controller": nvme_ctrl,
        "partitions": partitions,
        "mounts": [p["mountpoint"] for p in partitions if p.get("mountpoint")],
        "bench_targets": bench_targets,
        "temperatures": temps,
        "temperature_c": temp_c,
        "smart": smart,
        "health": health,
        "udisks": bool(drive),
    }
    return info


TERMINAL_CANDIDATES = [
    ("xdg-terminal-exec", ["--"]),
    ("kitty", []),
    ("foot", []),
    ("ghostty", ["-e"]),
    ("alacritty", ["-e"]),
    ("wezterm", ["start", "--"]),
    ("konsole", ["-e"]),
    ("gnome-terminal", ["--"]),
    ("kgx", ["--"]),
    ("xterm", ["-e"]),
]


def detect_terminal():
    for binary, prefix in TERMINAL_CANDIDATES:
        if shutil.which(binary):
            return binary, prefix
    return None


def terminal_command_argv(terminal, command):
    if not terminal:
        raise HelperError("no_terminal", "Run in a terminal: %s" % command)
    binary, prefix = terminal
    script = (
        str(command)
        + '; rc=$?; printf "\\nExit code: %s\\n" "$rc"; '
        + 'printf "Press Enter to close... "; read -r _'
    )
    return [binary] + prefix + ["sh", "-c", script]


def launch_terminal_command(command):
    terminal = detect_terminal()
    if terminal is None:
        raise HelperError("no_terminal", "Run in a terminal: %s" % command)
    argv = terminal_command_argv(terminal, command)
    try:
        subprocess.Popen(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
            close_fds=True,
        )
    except Exception as exc:
        raise HelperError("terminal_failed", "Could not open terminal: %s" % exc)
    return terminal[0]


def udisks_available():
    if not shutil.which("busctl"):
        return False
    code, out, err = run_cmd([
        "busctl", "--json=short", "call", "org.freedesktop.UDisks2",
        "/org/freedesktop/UDisks2/Manager", "org.freedesktop.DBus.Peer", "Ping",
    ], timeout=2)
    return code == 0


def dependency_status():
    udisks = udisks_available()
    smartctl = shutil.which("smartctl") is not None
    return {"udisks2": udisks, "smartctl": smartctl, "available": udisks or smartctl}


def dependency_install_plan():
    managers = [
        ("pacman", ["sudo", "pacman", "-S", "--needed", "udisks2", "smartmontools"]),
        ("apt", ["sudo", "apt", "install", "udisks2", "smartmontools"]),
        ("dnf", ["sudo", "dnf", "install", "udisks2", "smartmontools"]),
        ("zypper", ["sudo", "zypper", "install", "udisks2", "smartmontools"]),
        ("apk", ["sudo", "apk", "add", "udisks2", "smartmontools"]),
    ]
    chosen = None
    for binary, argv in managers:
        if shutil.which(binary):
            chosen = (binary, argv)
            break
    if chosen is None:
        raise HelperError("install_unsupported", "No supported package manager was found")
    terminal = detect_terminal()
    command = " ".join(chosen[1])
    return {
        "manager": chosen[0],
        "command": command,
        "terminal": terminal[0] if terminal else "",
        "can_open_terminal": bool(terminal),
    }


def cmd_dependency_plan():
    if dependency_status()["available"]:
        return {"ok": True, "already": True}
    return {"ok": True, "already": False, **dependency_install_plan()}


def cmd_install_dependency():
    if dependency_status()["available"]:
        return {"ok": True, "already": True}
    plan = dependency_install_plan()
    terminal = launch_terminal_command(plan["command"])
    return {
        "ok": True,
        "already": False,
        "started": True,
        "manager": plan["manager"],
        "terminal": terminal,
        "command": plan["command"],
    }


def cmd_disks(paths):
    mounts = read_mounts()
    disks = []
    try:
        names = sorted(os.listdir("/sys/block"))
    except Exception:
        names = []
    for name in names:
        if name.startswith(("loop", "ram", "zram", "dm-", "md", "sr")):
            continue
        if not os.path.isdir(os.path.join("/sys/block", name)):
            continue
        try:
            info = read_disk_info(name, mounts)
        except Exception:
            info = None
        if info:
            disks.append(info)
    targets = []
    for disk in disks:
        targets.extend(disk.get("bench_targets") or [])
    last = read_json(paths.last_bench, None)
    return {
        "ok": True,
        "updated_at": now_iso(),
        "disks": disks,
        "targets": targets,
        "last_bench": last if isinstance(last, dict) else None,
        "dependencies": dependency_status(),
    }


def cmd_cancel_benchmark(paths):
    try:
        os.makedirs(paths.run_dir, exist_ok=True)
        with open(paths.bench_cancel, "w", encoding="utf-8") as handle:
            handle.write("1\n")
    except OSError as exc:
        raise HelperError("internal_error", "Could not cancel benchmark: %s" % exc)
    return {"ok": True}


def safe_speed_mbps(bytes_count, elapsed):
    if elapsed <= 0:
        return 0.0
    return round(bytes_count / 1048576.0 / elapsed, 1)


def benchmark_write_progress(paths, state):
    write_json_inplace(paths.bench_state, state, 0o600)


def open_direct_file(path, size):
    flags = os.O_RDWR | os.O_CREAT | os.O_TRUNC | getattr(os, "O_NOFOLLOW", 0)
    direct_flag = getattr(os, "O_DIRECT", 0)
    direct = False
    fd = None
    if direct_flag:
        try:
            fd = os.open(path, flags | direct_flag, 0o600)
            direct = True
        except OSError:
            fd = None
    if fd is None:
        fd = os.open(path, flags, 0o600)
    os.ftruncate(fd, size)
    return fd, direct


def prepare_benchmark_file(fd, size, direct):
    buf = mmap.mmap(-1, min(1024 * 1024, size))
    offset = 0
    length = len(buf)
    while offset < size:
        chunk = min(length, size - offset)
        view = memoryview(buf)[:chunk]
        try:
            written = os.pwrite(fd, view, offset)
        finally:
            view.release()
        if written != chunk:
            raise OSError("short write while preparing benchmark file")
        offset += chunk
    if direct:
        os.fsync(fd)
    else:
        try:
            os.fsync(fd)
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        except Exception:
            pass
    buf.close()


def run_bench_io(fd, total_bytes, block, workers, random_io, is_write, cancel_event, paths, base_state, step_frac_base, step_frac_span, direct):
    operations = max(1, total_bytes // block)
    per_worker = [operations // workers] * workers
    for i in range(operations % workers):
        per_worker[i] += 1
    start_indices = []
    acc = 0
    for count in per_worker:
        start_indices.append(acc)
        acc += count
    done_ops = [0]
    lock = threading.Lock()
    errors = []
    buffers = []
    for _ in range(workers):
        buffers.append(mmap.mmap(-1, block))
    seed = random.randrange(1, 1 << 30)

    def worker(index, count, start):
        buf = buffers[index]
        view = memoryview(buf)[:block]
        rng = random.Random(seed + index * 9973)
        local_done = 0
        try:
            for i in range(count):
                if cancel_event.is_set():
                    break
                if random_io:
                    offset = rng.randrange(operations) * block
                else:
                    offset = (start + i) * block
                if is_write:
                    n = os.pwrite(fd, view, offset)
                else:
                    n = os.preadv(fd, [view], offset)
                if n != block:
                    raise OSError("short I/O: %d of %d" % (n, block))
                local_done += 1
                if local_done >= 16:
                    with lock:
                        done_ops[0] += local_done
                    local_done = 0
        except Exception as exc:
            errors.append(str(exc))
            cancel_event.set()
        finally:
            if local_done:
                with lock:
                    done_ops[0] += local_done
            try:
                view.release()
            except Exception:
                pass
            try:
                buf.close()
            except Exception:
                pass

    # Force read-ahead to be dropped for buffered fallback reads.
    if not direct and not is_write:
        try:
            os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        except Exception:
            pass

    threads = []
    started = time.monotonic()
    for index, count in enumerate(per_worker):
        thread = threading.Thread(target=worker, args=(index, count, start_indices[index]), daemon=True)
        threads.append(thread)
        thread.start()
    last_write = 0.0
    while any(thread.is_alive() for thread in threads):
        time.sleep(0.05)
        try:
            if os.path.exists(paths.bench_cancel):
                cancel_event.set()
        except Exception:
            pass
        now = time.monotonic()
        if now - last_write >= 0.15:
            last_write = now
            with lock:
                done = done_ops[0]
            done_bytes = min(total_bytes, done * block)
            fraction = done_bytes / float(total_bytes) if total_bytes > 0 else 0.0
            elapsed = max(0.001, now - started)
            live_state = dict(base_state)
            live_state.update({
                "progress": round(step_frac_base + step_frac_span * fraction, 4),
                "overall_progress": round(step_frac_base + step_frac_span * fraction, 4),
                "done_bytes": done_bytes,
                "total_bytes": total_bytes,
                "speed_mbps": safe_speed_mbps(done_bytes, elapsed),
            })
            benchmark_write_progress(paths, live_state)
    for thread in threads:
        thread.join()
    elapsed = max(0.001, time.monotonic() - started)
    if errors:
        raise OSError(errors[0])
    if cancel_event.is_set():
        return 0.0, 0.0, None, True
    with lock:
        done = done_ops[0]
    done_bytes = min(total_bytes, done * block)
    speed = safe_speed_mbps(done_bytes, elapsed)
    iops = round(done / elapsed, 1) if elapsed > 0 else 0.0
    return speed, iops, elapsed, False


def cmd_benchmark(paths, args):
    size_mib = max(16, min(4096, int(args.size_mib)))
    passes = max(1, min(10, int(args.passes)))
    target_dir = os.path.abspath(args.dir)
    total_bytes = size_mib * 1024 * 1024
    cache_base = os.path.realpath(home_cache_dir())
    target_real = os.path.realpath(target_dir)
    if not os.path.isdir(target_dir) and (target_real == cache_base or target_real.startswith(cache_base + os.sep)):
        try:
            os.makedirs(target_dir, exist_ok=True)
            os.chmod(target_dir, 0o700)
        except OSError:
            pass
    if not os.path.isdir(target_dir):
        raise HelperError("invalid_target", "The benchmark directory does not exist")
    if not os.access(target_dir, os.W_OK):
        raise HelperError("permission_denied", "The benchmark directory is not writable")
    usage = stat_usage(target_dir)
    if usage.get("free_bytes", 0) < total_bytes + 64 * 1024 * 1024:
        raise HelperError("not_enough_space", "Not enough free space for the benchmark file")

    try:
        if os.path.exists(paths.bench_cancel):
            os.unlink(paths.bench_cancel)
    except OSError:
        pass
    temp_path = os.path.join(target_dir, BENCH_TMP_NAME)
    try:
        if os.path.lexists(temp_path):
            os.unlink(temp_path)
    except OSError:
        pass

    cancel_event = threading.Event()

    def handle_signal(signum, frame):
        cancel_event.set()

    old_handlers = {}
    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        try:
            old_handlers[sig] = signal.getsignal(sig)
            signal.signal(sig, handle_signal)
        except Exception:
            pass

    fd = None
    direct = False
    base_state = {
        "running": True,
        "phase": "prepare",
        "target_id": str(args.target_id or ""),
        "dir": target_dir,
        "size_mib": size_mib,
        "passes": passes,
        "pass": 0,
        "test_id": "",
        "test_label": "",
        "direction": "",
        "progress": 0.0,
        "overall_progress": 0.0,
        "done_bytes": 0,
        "total_bytes": total_bytes,
        "speed_mbps": 0.0,
        "direct": False,
        "started_at": now_iso(),
        "results": {},
        "error": "",
        "code": "",
    }
    benchmark_write_progress(paths, base_state)
    started_ts = time.time()
    try:
        fd, direct = open_direct_file(temp_path, total_bytes)
        base_state["direct"] = direct
        benchmark_write_progress(paths, base_state)
        prepare_benchmark_file(fd, total_bytes, direct)
        if direct:
            try:
                os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
            except Exception:
                pass
        samples = {test["id"]: {"read": [], "write": []} for test in BENCH_TESTS}
        steps = passes * len(BENCH_TESTS) * 2
        step = 0
        for pass_index in range(1, passes + 1):
            for test in BENCH_TESTS:
                for direction in ("read", "write"):
                    if cancel_event.is_set() or os.path.exists(paths.bench_cancel):
                        cancel_event.set()
                        raise _BenchCancelled()
                    state = dict(base_state)
                    state.update({
                        "phase": "running",
                        "pass": pass_index,
                        "test_id": test["id"],
                        "test_label": test["label"],
                        "direction": direction,
                        "progress": round(step / float(steps), 4),
                        "overall_progress": round(step / float(steps), 4),
                        "speed_mbps": 0.0,
                    })
                    benchmark_write_progress(paths, state)
                    speed, iops, elapsed, cancelled = run_bench_io(
                        fd, total_bytes, test["block"], test["workers"], test["random"],
                        direction == "write", cancel_event, paths, state,
                        step / float(steps), 1.0 / float(steps), direct,
                    )
                    if cancelled:
                        raise _BenchCancelled()
                    samples[test["id"]][direction].append(speed)
                    step += 1
                    state = dict(base_state)
                    state.update({
                        "phase": "running",
                        "pass": pass_index,
                        "test_id": test["id"],
                        "test_label": test["label"],
                        "direction": direction,
                        "progress": round(step / float(steps), 4),
                        "overall_progress": round(step / float(steps), 4),
                        "done_bytes": total_bytes,
                        "total_bytes": total_bytes,
                        "speed_mbps": speed,
                    })
                    benchmark_write_progress(paths, state)
        results = {}
        for test in BENCH_TESTS:
            read_values = samples[test["id"]]["read"]
            write_values = samples[test["id"]]["write"]
            read_median = round(statistics.median(read_values), 1) if read_values else 0.0
            write_median = round(statistics.median(write_values), 1) if write_values else 0.0
            results[test["id"]] = {
                "label": test["label"],
                "read_mbps": read_median,
                "write_mbps": write_median,
                "read_samples": read_values,
                "write_samples": write_values,
            }
        elapsed_ms = int((time.time() - started_ts) * 1000)
        result = {
            "ok": True,
            "cancelled": False,
            "target_id": str(args.target_id or ""),
            "dir": target_dir,
            "size_mib": size_mib,
            "passes": passes,
            "direct": direct,
            "started_at": base_state["started_at"],
            "finished_at": now_iso(),
            "elapsed_ms": elapsed_ms,
            "results": results,
        }
        atomic_write_json(paths.last_bench, result, 0o600)
        final_state = dict(base_state)
        final_state.update({
            "running": False,
            "phase": "done",
            "pass": passes,
            "test_id": "",
            "test_label": "",
            "direction": "",
            "progress": 1.0,
            "overall_progress": 1.0,
            "done_bytes": total_bytes,
            "speed_mbps": 0.0,
            "finished_at": result["finished_at"],
            "elapsed_ms": elapsed_ms,
            "results": results,
        })
        benchmark_write_progress(paths, final_state)
        return result
    except _BenchCancelled:
        final_state = dict(base_state)
        final_state.update({
            "running": False,
            "phase": "cancelled",
            "progress": 0.0,
            "speed_mbps": 0.0,
            "finished_at": now_iso(),
            "error": "",
            "code": "cancelled",
        })
        benchmark_write_progress(paths, final_state)
        return {"ok": True, "cancelled": True}
    except Exception as exc:
        final_state = dict(base_state)
        final_state.update({
            "running": False,
            "phase": "error",
            "finished_at": now_iso(),
            "error": str(exc)[:300],
            "code": getattr(exc, "code", "benchmark_failed"),
        })
        benchmark_write_progress(paths, final_state)
        if isinstance(exc, HelperError):
            raise
        raise HelperError("benchmark_failed", str(exc)[:300])
    finally:
        if fd is not None:
            try:
                os.close(fd)
            except Exception:
                pass
        try:
            if os.path.lexists(temp_path):
                os.unlink(temp_path)
        except Exception:
            pass
        try:
            if os.path.exists(paths.bench_cancel):
                os.unlink(paths.bench_cancel)
        except Exception:
            pass
        for sig, handler in old_handlers.items():
            try:
                signal.signal(sig, handler)
            except Exception:
                pass


class _BenchCancelled(Exception):
    pass


def print_json(obj):
    sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
    sys.stdout.flush()


def error_json(exc):
    return {"ok": False, "code": getattr(exc, "code", "error"), "error": str(getattr(exc, "message", exc))}


def parse_args(argv):
    parser = argparse.ArgumentParser(description="Disk Center plugin helper")
    parser.add_argument("--data-dir", required=True)
    parser.add_argument("--run-dir", required=True)
    parser.add_argument("--cache-dir", required=True)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("disks")
    sub.add_parser("cancel-benchmark")
    sub.add_parser("dependency-plan")
    sub.add_parser("install-dependency")
    p = sub.add_parser("benchmark")
    p.add_argument("--dir", required=True)
    p.add_argument("--target-id", default="")
    p.add_argument("--size-mib", type=int, default=256)
    p.add_argument("--passes", type=int, default=3)
    return parser.parse_args(argv)


def main(argv=None):
    args = parse_args(argv if argv is not None else sys.argv[1:])
    paths = Paths(args.data_dir, args.run_dir, args.cache_dir)
    try:
        if args.command == "disks":
            print_json(cmd_disks(paths))
        elif args.command == "cancel-benchmark":
            print_json(cmd_cancel_benchmark(paths))
        elif args.command == "dependency-plan":
            print_json(cmd_dependency_plan())
        elif args.command == "install-dependency":
            print_json(cmd_install_dependency())
        elif args.command == "benchmark":
            print_json(cmd_benchmark(paths, args))
        else:
            raise HelperError("unknown_command", "Unknown command")
        return 0
    except HelperError as exc:
        print_json(error_json(exc))
        return 1
    except Exception as exc:
        print_json({"ok": False, "code": "internal_error", "error": str(exc)[:500]})
        return 1


if __name__ == "__main__":
    sys.exit(main())
