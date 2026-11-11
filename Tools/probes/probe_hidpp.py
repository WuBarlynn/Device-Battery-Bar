#!/usr/bin/env python3
"""Probe Logitech Bolt (046d:c548) HID++ battery and NuPhy dongle interfaces."""
import hid
import time
import struct

VID_LOGI = 0x046D
PID_BOLT = 0xC548
VID_NUPHY = 0x19F5
PID_NODE = 0x2620

ROOT = 0x0000  # IRoot
FEATURE_SET = 0x0001
BATTERY_STATUS = 0x1000
UNIFIED_BATTERY = 0x1004
DEVICE_NAME = 0x0005

def find_logi_hidpp():
    # Vendor page 0xFF00 usage 1/2 on interface 2 is HID++
    cands = []
    for d in hid.enumerate(VID_LOGI, PID_BOLT):
        if d.get("usage_page") == 0xFF00:
            cands.append(d)
    return cands

def open_path(path):
    h = hid.device()
    h.open_path(path)
    h.set_nonblocking(True)
    return h

def hidpp_long(dev_idx, feat_idx, func, params=b"", swid=0xA):
    # report id 0x11, 20 bytes payload after report id in write
    data = bytearray(20)
    data[0] = 0x11
    data[1] = dev_idx
    data[2] = feat_idx
    data[3] = ((func & 0x0F) << 4) | (swid & 0x0F)
    for i, b in enumerate(params[:16]):
        data[4 + i] = b
    return bytes(data)

def hidpp_short(dev_idx, sub_id, addr, params=b""):
    data = bytearray(7)
    data[0] = 0x10
    data[1] = dev_idx
    data[2] = sub_id
    data[3] = addr
    for i, b in enumerate(params[:3]):
        data[4 + i] = b
    return bytes(data)

def read_resp(h, timeout=1.0, expect_prefix=None):
    end = time.time() + timeout
    while time.time() < end:
        data = h.read(64)
        if data:
            if expect_prefix is None or (len(data) >= 1 and data[0] in expect_prefix):
                return bytes(data)
        else:
            time.sleep(0.01)
    return None

def get_feature_index(h, device_idx, feature_id):
    # IRoot.getFeature(featureId) at feature index 0, function 0
    feat_hi = (feature_id >> 8) & 0xFF
    feat_lo = feature_id & 0xFF
    pkt = hidpp_long(device_idx, 0x00, 0, bytes([feat_hi, feat_lo]))
    h.write(pkt)
    resp = read_resp(h, 1.5, expect_prefix=(0x11, 0x10))
    if not resp or len(resp) < 5:
        return None, resp
    # response: report, device, feat, func|swid, featureIndex, ...
    return resp[4], resp

def main():
    print("=== Logitech Bolt HID++ interfaces ===")
    cands = find_logi_hidpp()
    for d in cands:
        print(f"  usage={d.get('usage')} iface={d.get('interface_number')} path={d.get('path')}")
    if not cands:
        print("No HID++ vendor interface found")
        return
    # Prefer usage 2 (long reports) if present else first
    cands.sort(key=lambda d: 0 if d.get("usage") == 2 else 1)
    path = cands[0]["path"]
    print(f"Opening {path}")
    try:
        h = open_path(path)
    except Exception as e:
        print(f"OPEN FAILED: {e}")
        print("(Input Monitoring permission or OpenLogi exclusive access?)")
        return

    # Enumerate paired devices via Bolt receiver registers (device index 0xFF)
    # HID++1.0 receiver: get number of paired devices register 0x02?
    print("\n=== Probe device indices 1..6 ===")
    for idx in range(1, 7):
        # ping / get protocol via IRoot.getProtocolVersion feature index 0 fn 1
        pkt = hidpp_long(idx, 0x00, 1, b"")
        h.write(pkt)
        resp = read_resp(h, 0.4, expect_prefix=(0x11, 0x10))
        if resp:
            print(f" device {idx}: {resp.hex()}")
        else:
            print(f" device {idx}: no response")

    # Try battery on devices that answered
    print("\n=== Battery features ===")
    for idx in range(1, 7):
        for feat_id, name in [(UNIFIED_BATTERY, "0x1004"), (BATTERY_STATUS, "0x1000")]:
            fi, raw = get_feature_index(h, idx, feat_id)
            if fi is None:
                continue
            # error responses often have 0x8f / error in short form
            if raw and len(raw) >= 5 and raw[2] == 0x8F:
                continue
            print(f" device {idx} {name} feature_index={fi} raw={raw.hex() if raw else None}")
            if fi == 0 and raw and raw[4] == 0:
                # feature not present
                continue
            # getBatteryInfo / getBatteryLevelStatus function 0
            pkt = hidpp_long(idx, fi, 0, b"")
            h.write(pkt)
            resp = read_resp(h, 1.0, expect_prefix=(0x11, 0x10))
            print(f"   battery resp: {resp.hex() if resp else None}")
            if resp and len(resp) >= 7:
                print(f"   bytes[4:]= {list(resp[4:10])}")

    # Device name
    print("\n=== Device names ===")
    for idx in range(1, 7):
        fi, raw = get_feature_index(h, idx, DEVICE_NAME)
        if not fi or (raw and raw[4] == 0 and feat_check_absent(raw)):
            continue
        if raw and len(raw) > 4 and raw[4] == 0:
            # might be absent
            pass
        if not fi:
            continue
        # getCount fn0, getDeviceName fn1 with index
        pkt = hidpp_long(idx, fi, 0, b"")
        h.write(pkt)
        resp = read_resp(h, 0.5)
        print(f" device {idx} name feature={fi} count_resp={resp.hex() if resp else None}")

    h.close()

    print("\n=== NuPhy interfaces: try open each ===")
    for d in hid.enumerate(VID_NUPHY, PID_NODE):
        print(f"iface={d.get('interface_number')} usage_page={d.get('usage_page'):04x} usage={d.get('usage')} path={d.get('path')}")
        try:
            nh = open_path(d["path"])
            # request any input for 0.3s
            end = time.time() + 0.3
            got = []
            while time.time() < end:
                data = nh.read(64)
                if data:
                    got.append(bytes(data).hex())
                else:
                    time.sleep(0.01)
            print(f"  open OK, passive reads={got[:5]}")
            # try feature report ids 0-16 get
            for rid in list(range(0, 17)) + [0x01, 0x02, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A]:
                try:
                    fr = nh.get_feature_report(rid, 64)
                    if fr and any(fr[1:]):
                        print(f"  feature_report id={rid}: {bytes(fr).hex()}")
                except Exception:
                    pass
            nh.close()
        except Exception as e:
            print(f"  open FAIL: {e}")

def feat_check_absent(raw):
    return True

if __name__ == "__main__":
    main()
