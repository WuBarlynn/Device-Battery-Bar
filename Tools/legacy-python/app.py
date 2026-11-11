#!/usr/bin/env python3
"""Menubar: Logitech % via OpenLogi; NuPhy % via BT system_profiler (no HID writes)."""
from __future__ import annotations

import rumps
from logitech_battery import read_logitech
from nuphy_battery import probe as nuphy_probe

REFRESH_SEC = 60


class BatteryBar(rumps.App):
    def __init__(self):
        super().__init__("🔋…", quit_button="退出")
        self.menu = [
            rumps.MenuItem("刷新", callback=self.refresh),
            None,
            rumps.MenuItem("Logitech"),
            rumps.MenuItem("NuPhy"),
            None,
            rumps.MenuItem("说明", callback=self.about),
        ]
        self.refresh(None)
        rumps.timer(REFRESH_SEC)(self.refresh)

    def refresh(self, _):
        logi = read_logitech()
        nuphy = nuphy_probe()
        parts = []

        if logi and isinstance(logi[0], dict) and "percent" in logi[0]:
            d = logi[0]
            self.menu["Logitech"].title = (
                f"Logitech — {d.get('name', '?')}: {d['percent']}% ({d.get('status', '')})"
            )
            parts.append(f"L{d['percent']}%")
        else:
            self.menu["Logitech"].title = "Logitech — 未读到（需 OpenLogi Agent）"

        detail = nuphy.get("detail", "")
        if detail.startswith("dongle_in_upgrader"):
            self.menu["NuPhy"].title = "NuPhy — 升级模式！请拔插接收器"
        elif nuphy.get("percent") is not None:
            src = nuphy.get("source", "")
            self.menu["NuPhy"].title = (
                f"NuPhy — {nuphy.get('name', 'Node')}: {nuphy['percent']}% ({src})"
            )
            parts.append(f"N{nuphy['percent']}%")
        elif nuphy.get("ok"):
            self.menu["NuPhy"].title = f"NuPhy — 在线（电量未知；{detail})"
            parts.append("N?")
        else:
            self.menu["NuPhy"].title = f"NuPhy — 离线（{detail}）"

        self.title = " · ".join(parts) if parts else "🔋?"

    def about(self, _):
        rumps.alert(
            title="Device Battery Bar",
            message=(
                "Logitech：OpenLogi（api devices / list），不另开 HID++。\n"
                "NuPhy BT：system_profiler JSON device_batteryLevelMain（只读）。\n"
                "NuPhy 2.4G：只枚举 dongle，不写 vendor HID。\n"
                "Tools/legacy-python/"
            ),
        )


if __name__ == "__main__":
    BatteryBar().run()
