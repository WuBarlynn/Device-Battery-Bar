#!/usr/bin/env python3
import hid, time, os

VID, PID = 0x19F5, 0x2620

def open_vendor():
    for d in hid.enumerate(VID, PID):
        if d.get("interface_number") == 3 and d.get("usage") == 0:
            h = hid.device(); h.open_path(d["path"]); h.set_nonblocking(True); return h
    raise SystemExit("no iface")

def checksum(buf):
    return sum(buf[4:64]) & 0xFF

def xsend(h, pkt, wait=0.5):
    try:
        h.write(pkt)
    except Exception:
        h.write(b"\x00"+pkt)
    end=time.time()+wait; outs=[]
    while time.time()<end:
        try:
            data=h.read(64)
        except OSError:
            break
        if data: outs.append(bytes(data))
        else: time.sleep(0.01)
    return outs

h=open_vendor()
rand=os.urandom(56)
pkt=bytearray(64); pkt[0]=0x55; pkt[1]=0xEE; pkt[8:]=rand; pkt[3]=checksum(pkt)
res=xsend(h, bytes(pkt), 0.6)
key=0xAA
for r in res:
    if r[:2]==b'\xaa\xee':
        key=r[4] or key
        print('session key', hex(key), 'raw', r[:12].hex())

def build(cmd, key, length=0, addr=0, handle=0, payload=b''):
    r=bytearray(64); r[0]=0x55; r[1]=cmd; r[2]=0
    r[4]=length^key; r[5]=(addr&0xff)^key; r[6]=((addr>>8)&0xff)^key; r[7]=handle^key
    for i,b in enumerate(payload[:56]): r[8+i]=b^key
    r[3]=checksum(r); return bytes(r)

def decode(r, key):
    length=r[4]^key
    payload=bytes(b^key for b in r[8:8+min(56, max(length,0))])
    return length, payload

# try D5 with various lengths/addrs
for length, addr in [(17,0),(32,0),(8,0),(16,0),(17,9),(64,0),(1,0)]:
    res=xsend(h, build(0xD5,key,length=length,addr=addr), 0.4)
    for r in res:
        if r[0]==0xAA:
            ln,pl=decode(r,key)
            print(f'D5 L={length} A={addr} -> len={ln} payload={pl[:20].hex()} full_head={r[:8].hex()}')

# try cmd set that nuphyctl mentions: d5 sub 0x11 apply, and raw reads
for cmd in [0xC0,0xC1,0xC8,0xC9,0xCA,0xCB,0xD0,0xD1,0xD3,0xD4,0xD7,0xD8,0xD9,0xDA,0xDB,0xDC,0xDD,0xDE,0xDF,0xE0,0xE1,0xE8,0xE9,0xEA,0xEB]:
    res=xsend(h, build(cmd,key,length=16,addr=0), 0.2)
    for r in res:
        if r[0]==0xAA and r[1]==cmd:
            ln,pl=decode(r,key)
            if any(pl) or ln:
                print(f'cmd {cmd:02x} len={ln} pl={pl[:24].hex()}')

h.close()
print('done')
