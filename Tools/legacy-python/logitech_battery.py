#!/usr/bin/env python3
"""Read Logitech Bolt battery via OpenLogi.

Prefer `openlogi api devices` when available; OpenLogi 0.8.9 only has `list`.
Do not open a second HID++ channel while the Agent holds the receiver.
"""
from __future__ import annotations
import os, re, subprocess, json

OPENLOGI = "/Applications/OpenLogi.app/Contents/MacOS/openlogi"


def read_via_api_devices():
    """Newer OpenLogi: `openlogi api devices` JSON. Returns [] if unsupported."""
    if not os.path.exists(OPENLOGI):
        return []
    try:
        out = subprocess.check_output([OPENLOGI, "api", "devices"], text=True, stderr=subprocess.STDOUT)
    except (subprocess.CalledProcessError, FileNotFoundError):
        return []
    if "error:" in out.splitlines()[0] if out.strip() else False:
        return []
    try:
        data = json.loads(out)
    except json.JSONDecodeError:
        return []
    devices = []
    items = data if isinstance(data, list) else data.get("devices") or data.get("items") or []
    for it in items:
        bat = it.get("battery") or {}
        if not isinstance(bat, dict) or bat.get("percentage") is None:
            continue
        devices.append({
            "name": it.get("name") or it.get("product") or "Logitech",
            "kind": it.get("kind") or it.get("type") or "",
            "wpid": str(it.get("wpid") or it.get("wireless_pid") or "").lower(),
            "percent": int(bat["percentage"]),
            "status": str(bat.get("status") or bat.get("level") or ""),
            "source": "openlogi-api",
        })
    return devices

def read_logitech():
    api = read_via_api_devices()
    if api:
        return api
    return read_via_openlogi()

def read_via_openlogi() -> list[dict]:
    if not os.path.exists(OPENLOGI):
        return []
    try:
        out = subprocess.check_output([OPENLOGI, "list"], text=True, stderr=subprocess.STDOUT)
    except subprocess.CalledProcessError as e:
        return [{"error": e.output}]
    devices = []
    # slot 1 ○ MX Anywhere 3 (mouse, wpid=b037, battery=25% low (discharging))
    pat = re.compile(
        r"slot\s+(\d+)\s+\S+\s+(.+?)\s+\(([^,]+),\s*wpid=([0-9a-fA-F]+),\s*battery=(\d+)%\s*(.*)\)\s*$"
    )
    for line in out.splitlines():
        m = pat.search(line.strip())
        if not m:
            continue
        slot, name, kind, wpid, pct, rest = m.groups()
        devices.append({
            "slot": int(slot),
            "name": name.strip(),
            "kind": kind.strip(),
            "wpid": wpid.lower(),
            "percent": int(pct),
            "status": rest.strip().rstrip(")").strip(),
            "source": "openlogi",
        })
    # dedupe same wpid keep lowest slot / first
    seen = {}
    for d in devices:
        seen.setdefault(d["wpid"], d)
    return list(seen.values())

if __name__ == "__main__":
    print(json.dumps(read_logitech(), ensure_ascii=False, indent=2))
