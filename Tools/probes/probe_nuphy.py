#!/usr/bin/env python3
"""Probe NuPhy Node75 LP dongle vendor iface (usage 0) with NuPhyIO-like 64-byte protocol."""
import hid, time, os, random

VID, PID = 0x19F5, 0x2620

def open_vendor():
    for d in hid.enumerate(VID, PID):
        if d.get("usage_page") == 0x01 and d.get("usage") == 0 and d.get("interface_number") == 3:
            h = hid.device()
            h.open_path(d["path"])
            h.set_nonblocking(True)
            print("opened", d["path"], "iface", d.get("interface_number"))
            return h
    # fallback any usage 0
    for d in hid.enumerate(VID, PID):
        if d.get("usage") == 0:
            h = hid.device()
            h.open_path(d["path"])
            h.set_nonblocking(True)
            print("opened fallback", d)
            return h
    raise SystemExit("no vendor iface")

def checksum(buf):
    return sum(buf[4:64]) & 0xFF

def build(cmd, key, length=0, addr=0, handle=0, payload=b""):
    r = bytearray(64)
    r[0] = 0x55
    r[1] = cmd
    r[2] = 0x00
    # encode length/addr/handle with key
    r[4] = (length ^ key) & 0xFF
    r[5] = ((addr & 0xFF) ^ key) & 0xFF
    r[6] = (((addr >> 8) & 0xFF) ^ key) & 0xFF
    r[7] = (handle ^ key) & 0xFF
    for i, b in enumerate(payload[:56]):
        r[8 + i] = (b ^ key) & 0xFF
    r[3] = checksum(r)
    return bytes(r)

def read_all(h, timeout=0.8):
    end = time.time() + timeout
    outs = []
    while time.time() < end:
        data = h.read(64)
        if data:
            outs.append(bytes(data))
        else:
            time.sleep(0.01)
    return outs

def send(h, pkt):
    # report id 0: some platforms want leading 0
    try:
        h.write(pkt)
    except Exception:
        h.write(b"\x00" + pkt)
    return read_all(h, 0.6)

h = open_vendor()

# 1) session key 0xEE
rand = os.urandom(56)
key = rand[20] or 0xAA  # offset 28 in full report = index 20 in payload region starts at 8 → 8+20=28
pkt = bytearray(64)
pkt[0] = 0x55
pkt[1] = 0xEE
pkt[2] = 0x00
pkt[8:64] = rand
pkt[3] = checksum(pkt)
print("send EE key candidate", hex(key))
resps = send(h, bytes(pkt))
print("EE responses:", len(resps))
for r in resps:
    print(" ", r[:16].hex(), "...", "cmd", hex(r[1]) if len(r)>1 else None)
    if len(r) > 1 and r[0] == 0xAA and r[1] == 0xEE:
        # key may be in bytes 4..7
        print("  session fields", list(r[4:8]))
        key = r[4] or key

print("using key", hex(key))

# 2) GetLightState 0xD5 length 17 addr 0
pkt = build(0xD5, key, length=17, addr=0, handle=0)
resps = send(h, pkt)
print("D5 responses:")
for r in resps:
    print(" ", r[:24].hex())
    if r[0] == 0xAA:
        # decode payload with key
        length = r[4] ^ key
        payload = bytes((b ^ key) for b in r[8:8+max(length, 32)])
        print("  decoded len", length, "payload", payload.hex())

# 3) try common poll 0xD2
pkt = build(0xD2, key, length=0, addr=0, handle=0)
resps = send(h, pkt)
print("D2 responses:")
for r in resps:
    print(" ", r[:24].hex())
    if r[0] == 0xAA:
        length = r[4] ^ key
        payload = bytes((b ^ key) for b in r[8:8+min(40, max(length, 16))])
        print("  decoded", payload.hex())

# 4) brute a few GET-like cmds for battery-ish replies (values 0-100 in payload)
print("scanning cmds 0xA0-0xF0 for AA replies with pct-like bytes...")
hits = []
for cmd in range(0xA0, 0xF1):
    if cmd in (0xD2, 0xD5, 0xD6, 0xEE):
        continue
    pkt = build(cmd, key, length=8, addr=0, handle=0)
    try:
        h.write(pkt)
    except Exception:
        h.write(b"\x00" + pkt)
    resps = read_all(h, 0.15)
    for r in resps:
        if r and r[0] == 0xAA and r[1] == cmd:
            payload = bytes((b ^ key) for b in r[8:24])
            if any(1 <= b <= 100 for b in payload):
                hits.append((cmd, r[:8].hex(), payload.hex()))
print("hits", len(hits))
for h_ in hits[:30]:
    print(" ", h_)

h.close()
print("done")
