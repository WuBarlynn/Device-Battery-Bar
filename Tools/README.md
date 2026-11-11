# Tools — 早期探测与 Python MVP（参考用，不是产品）

这里的代码**不参与** SwiftPM 构建（`Package.swift` 只编译 `Sources/DeviceBatteryBar`），
保留仅为记录数据源怎么被验证出来的，接手时不用看也能正常工作。

| 目录 | 内容 |
|------|------|
| `legacy-python/` | rumps 菜单栏 MVP：`app.py` + `logitech_battery.py` + `nuphy_battery.py`，以及已验证的蓝牙 BAS 读取 `bt_bas_read.swift`（编译产物 `bt_bas_read` 按 `.gitignore` 不入库） |
| `probes/` | 早期一次性探测脚本（HID++、NuPhy dongle、BAS）。**含对厂商 HID 的写尝试痕迹，不要复用写路径** |

## 运行 legacy-python（可选）

```bash
cd Tools/legacy-python
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
python3 app.py           # 菜单栏 MVP
python3 nuphy_battery.py # 单次打印 NuPhy 电量来源与数值
```

罗技电量依赖已安装的 [OpenLogi](https://github.com/AprilNEA/OpenLogi)：
`/Applications/OpenLogi.app/Contents/MacOS/openlogi list`

重新编译 BAS 读取工具：

```bash
cd Tools/legacy-python && swiftc -O bt_bas_read.swift -o bt_bas_read
```

## 铁律（新旧代码都适用）

- NuPhy 2.4G 接收器只做**只读**枚举；任何 vendor HID 写都可能把接收器打进 Upgrader 模式。
- 罗技电量只走 OpenLogi CLI，**不要**自己另开第二条 HID++ 会话抢 Bolt 接收器。
- NuPhy 电量主路径是蓝牙 BAS（`0x180F` / `0x2A19`）；`system_profiler` 只当补充。
