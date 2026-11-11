#!/usr/bin/env python3
"""NuPhy Node75 LP status.

Priority (all read-only, never vendor HID writes):
1. CoreBluetooth Battery Service 0x180F via local helper ``bt_bas_read``
2. system_profiler JSON ``device_batteryLevelMain`` (often missing)
3. ioreg ``BatteryPercent`` (empty on this Mac for Node)
4. If BLE Node is connected but % unknown → report bt_connected, not USB
5. USB enum only when not on BT (dongle / wired / upgrader)
"""
from __future__ import annotations

import json
import re
import subprocess
from pathlib import Path
from typing import Any

import hid

VID = 0x19F5
PID_NORMAL = 0x2620
PID_UPGRADER = 0x1020
PID_WIRED = 0x1030
BT_NAME_HINTS = ("Node 75", "Node75", "NuPhy")
HELPER = Path(__file__).resolve().parent / "bt_bas_read"


def _parse_percent(raw: Any) -> int | None:
    if raw is None:
        return None
    if isinstance(raw, (int, float)):
        v = int(raw)
        return v if 0 <= v <= 100 else None
    m = re.search(r"(\d+)\s*%?", str(raw))
    if not m:
        return None
    v = int(m.group(1))
    return v if 0 <= v <= 100 else None


def _battery_from_bas_helper() -> dict | None:
    if not HELPER.is_file():
        return None
    try:
        out = subprocess.check_output(
            [str(HELPER)],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=10,
        )
        data = json.loads(out.strip().splitlines()[-1])
    except (subprocess.SubprocessError, json.JSONDecodeError, OSError):
        return None
    pct = _parse_percent(data.get("percent"))
    if pct is None:
        return None
    return {
        "name": data.get("name") or "NuPhy Node75 LP",
        "ok": True,
        "percent": pct,
        "detail": "bt_bas_2A19",
        "source": "corebluetooth_bas",
    }


def _profiler_bluetooth() -> tuple[dict | None, bool]:
    """Return (battery_hit_or_None, node_bt_connected)."""
    try:
        out = subprocess.check_output(
            ["system_profiler", "SPBluetoothDataType", "-json"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=20,
        )
        data = json.loads(out)
    except (subprocess.SubprocessError, json.JSONDecodeError, OSError):
        return None, False

    connected = False
    hit = None
    for sp in data.get("SPBluetoothDataType") or []:
        for item in sp.get("device_connected") or []:
            if not isinstance(item, dict):
                continue
            for name, info in item.items():
                if not isinstance(info, dict):
                    continue
                if not any(h.lower() in name.lower() for h in BT_NAME_HINTS):
                    continue
                connected = True
                pct = _parse_percent(
                    info.get("device_batteryLevelMain")
                    or info.get("device_batteryLevel")
                )
                if pct is not None and hit is None:
                    hit = {
                        "name": name,
                        "ok": True,
                        "percent": pct,
                        "detail": f"bt_connected;addr={info.get('device_address')}",
                        "source": "system_profiler",
                    }
    return hit, connected


def _battery_from_ioreg() -> dict | None:
    try:
        out = subprocess.check_output(
            ["ioreg", "-r", "-l", "-k", "BatteryPercent"],
            text=True,
            stderr=subprocess.DEVNULL,
            timeout=15,
        )
    except (subprocess.SubprocessError, OSError):
        return None
    for block in re.split(r"\+-o\s+", out):
        if "BatteryPercent" not in block:
            continue
        if not any(h in block for h in ("Node", "NuPhy")):
            continue
        m = re.search(r'"BatteryPercent"\s*=\s*(\d+)', block)
        if not m:
            continue
        prod = re.search(r'"Product"\s*=\s*"([^"]+)"', block)
        return {
            "name": prod.group(1) if prod else "NuPhy Node75 LP",
            "ok": True,
            "percent": int(m.group(1)),
            "detail": "bt_ioreg_BatteryPercent",
            "source": "ioreg",
        }
    return None


def _usb_presence() -> dict:
    if hid.enumerate(VID, PID_UPGRADER):
        return {
            "name": "NuPhy Node75 LP",
            "ok": False,
            "percent": None,
            "detail": "dongle_in_upgrader_mode_19f5:1020",
            "source": "usb-enum",
        }
    if hid.enumerate(VID, PID_WIRED):
        return {
            "name": "NuPhy Node75 LP",
            "ok": True,
            "percent": None,
            "detail": "usb_wired_present; battery_unknown_no_hid_write",
            "source": "usb-enum",
        }
    if hid.enumerate(VID, PID_NORMAL):
        return {
            "name": "NuPhy Node75 LP",
            "ok": True,
            "percent": None,
            "detail": "2.4g_dongle_present; battery_cmd_unknown_no_hid_write",
            "source": "usb-enum",
        }
    return {
        "name": "NuPhy Node75 LP",
        "ok": False,
        "percent": None,
        "detail": "not_found_usb_or_bt_battery",
        "source": "usb-enum",
    }


def probe() -> dict:
    bas = _battery_from_bas_helper()
    if bas:
        return bas

    prof, bt_connected = _profiler_bluetooth()
    if prof:
        return prof

    ioreg = _battery_from_ioreg()
    if ioreg:
        return ioreg

    if bt_connected:
        return {
            "name": "NuPhy Node75 LP",
            "ok": True,
            "percent": None,
            "detail": "bt_connected_but_percent_unavailable; try bt_bas_read helper",
            "source": "system_profiler",
        }

    return _usb_presence()


if __name__ == "__main__":
    print(json.dumps(probe(), ensure_ascii=False, indent=2))
