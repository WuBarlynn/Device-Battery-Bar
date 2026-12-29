# Device Battery Bar

A native macOS menu-bar app that shows the battery level of two wireless devices at a glance:

- **Inner ring** — Logitech mouse (via [OpenLogi](https://github.com/AprilNEA/OpenLogi) / Logi Bolt)
- **Outer ring** — NuPhy Node75 LP keyboard (via Bluetooth Battery Service)

No Logi Options+ required. This is a from-scratch Swift reimplementation of an earlier Python prototype;
the prototype and the one-off probes that established the data sources are kept under [`Tools/`](Tools/README.md)
for reference only (they are not part of the build).

![macOS 14+](https://img.shields.io/badge/macOS-14%2B-black)
![Swift](https://img.shields.io/badge/Swift-5.9%2B-orange)
![Version](https://img.shields.io/badge/version-1.6.0-blue)

## Features

- Overlapping **gap rings** in the menu bar: inner = mouse, outer = keyboard.
  - Blue = normal (≥ 50%) · Yellow = 21%–49% and not charging · Green = charging / full · Red = ≤ 20% (red wins over charging) · Gray = unknown (empty ring + `?`)
  - Each ring fills clockwise from 12 o'clock, with a gray track underneath the gap.
- Click the icon for a popover with per-device name, battery percentage, and connection type
  (e.g. `OpenLogi / Logi Bolt`, `蓝牙`, `2.4G（仅在线）`, `有线`, `无设备`).
- Local low-battery and full (100%) notifications — debounced and toggleable.
  The keyboard uses a two-stage rule: it must first enter the **21%–29%** observation band, and only then
  notify at **≤ 20%**. A direct drop from 30%+ or a cold start already at ≤ 20% waits for the next
  independent reading to confirm. It re-arms only after recovering to 30%+. The mouse notifies on a
  crossing from above 20% to ≤ 20%; a cold start already low also waits for confirmation.
- If the Logitech read fails, the inner ring clears and the popover shows 「读取失败」 with the
  reason, instead of a stale percentage.
- **Bark** and **Gotify** push notifications for low/full battery events, with per-event toggles.
- Launch at login (`SMAppService`), a Settings window, and version display.
- **Battery history**: each successful poll is stored permanently in a local SQLite database
  (`~/Library/Application Support/Device Battery Bar/battery-history.sqlite`).
  The app never prunes history, uses WAL with transactional writes, and offers a full database
  backup from the history window. Missing readings and a sudden drop all the way to 0%
  (a known gauge glitch; keyboard 0% is never treated as valid) are skipped.
  Open the curve from the popover with **电量历史**.
  - Ranges: 24 hours (hourly), 7 days (every 6 hours), 30 days and 3 months (daily),
    6 months (every 2 days), 1 year (weekly), and all history (automatic).
    Navigate to previous/next periods or select a calendar month.
  - Summary cards show consumption, average drain, estimated remaining time, and charging.
    The redesigned window also contains battery and consumption charts, charging events,
    and a detailed interval table.
  - Each point is the last reading in its bucket. Empty buckets remain gaps.
    Hover to see the percentage, sample time, and consumption.
  - Charging, whether reported by the device or inferred from a sustained rise,
    is shown in green on both charts and identified in hover tips and the interval table.

## Requirements

- macOS 14+
- Xcode 16+ / Swift 5.9+ (or a recent Swift toolchain)

## Data sources (all read-only)

| Device | Source |
|--------|--------|
| Logitech mouse | OpenLogi CLI — `openlogi api devices` (JSON envelope, 0.8.17+) with `openlogi list` as fallback. Each call is hard-capped at 5 s and SIGKILLed, so a wedged helper cannot stall the poll loop. Never opens a second HID++ session against the Bolt receiver. |
| NuPhy Bluetooth | CoreBluetooth Battery Service `0x180F`, characteristic `0x2A19`. |
| NuPhy 2.4G / wired | Read-only IOKit USB enumeration. 2.4G reports "online / unknown" only — the app never writes vendor HID commands. |

## Build & install

```bash
cd DeviceBatteryBar
chmod +x Scripts/build_app.sh
./Scripts/build_app.sh                 # produces build/"Device Battery Bar".app
cp -R "build/Device Battery Bar.app" /Applications/
open "/Applications/Device Battery Bar.app"
```

Or open `Package.swift` in Xcode and run (debug only — launch-at-login needs an installed `.app`).

On first launch, grant **Bluetooth** and **Notification** permissions when prompted.

Run the unit tests with `swift test`.

## Push notifications (Bark / Gotify)

Open Settings and configure:

- **Bark**: enable, server URL (default `https://api.day.app`), device key, optional icon URL.
- **Gotify**: enable, server URL, app token, priority (1–10).
- Device keys and tokens are stored in the Keychain. Existing values in preferences are migrated
  only after a successful write and matching read-back.
- Toggle "low battery" / "full battery" pushes independently, then use **Send test** to verify.

## Building a release

```bash
./Scripts/build_app.sh
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)"
hdiutil create -volname "Device Battery Bar" \
  -srcfolder "build/Device Battery Bar.app" \
  -ov -format UDZO "DeviceBatteryBar-${VERSION}.dmg"
```

The release build is ad-hoc signed and **not notarized**. On first open, right-click the app and choose
**Open** (or remove the quarantine attribute) to bypass Gatekeeper.

## Project structure

Everything lives in one repository. The app target compiles `Sources/DeviceBatteryBar/` plus the `BatteryHistory` library; unit tests live under `Tests/`.

```
menubar-battery/
├── Package.swift                       # Swift Package Manager, macOS 14+
├── Sources/DeviceBatteryBar/
│   ├── App/
│   │   ├── DeviceBatteryBarApp.swift   # @main · MenuBarExtra + Settings
│   │   ├── MenuBarIcon.swift           # gap-ring status icon
│   │   ├── PopoverContentView.swift    # click-through detail panel
│   │   ├── BatteryHistoryView.swift    # history window and statistics
│   │   ├── BatteryHistoryCharts.swift  # battery and consumption charts
│   │   └── SettingsView.swift          # launch-at-login / notifications / push
│   └── Services/
│       ├── NuPhyBatteryService.swift
│       ├── BatteryMonitor.swift        # poll loop, keeps last good reading
│       ├── NotificationService.swift   # local notifications
│       └── PushNotificationService.swift  # Bark + Gotify
├── Sources/DeviceBatteryCore/          # reading policy, alerts, process runner, credentials
├── Sources/BatteryHistory/             # SQLite store, filtering, aggregation, and consumption analysis (library)
├── Tests/BatteryHistoryTests/
├── Tests/DeviceBatteryCoreTests/
├── Resources/                          # Info.plist, AppIcon.icns
├── Scripts/
│   ├── build_app.sh                    # swift build + assemble .app
│   └── generate_icon.swift             # icon generation from the ring drawing
├── Docs/
│   └── 开发文档-交接.md                 # 需求/数据源/禁止事项（中文交接文档）
├── Tools/                              # 不参与构建，仅参考
│   ├── legacy-python/                  # rumps MVP + bt_bas_read
│   └── probes/                         # 早期一次性探测脚本
└── README.md
```

Build artifacts (`build/`, `.build/`, `*.dmg`, `AppIcon.iconset/`) are git-ignored.

## License

See [LICENSE](LICENSE) (to be added).
