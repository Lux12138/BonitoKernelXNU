#!/usr/bin/env python3
# evdev-inject.py — forward Linux input devices into the hosted XNU input bridge,
# rescaling digitizer coordinates from the physical panel domain to the guest's
# touch domain (SWEET_PANEL_W x SWEET_PANEL_H = 1080 x 2160 hardcoded in SweetHID.cpp).
import os, sys, struct, selectors

OUT = sys.argv[1]
DEVS = [a for a in sys.argv[2:] if not a.startswith('-')] or ["/dev/input/event3", "/dev/input/event0", "/dev/input/event1", "/dev/input/event2"]
args = sys.argv[2:]
def opt(name, default):
    for i,a in enumerate(args):
        if a.startswith(name):
            return args[i+1]
    return default
PHY_W = int(opt('--phy-w', '1600'))
PHY_H = int(opt('--phy-h', '2560'))
GST_W = int(opt('--gst-w', '1080'))
GST_H = int(opt('--gst-h', '2160'))
SX = GST_W / PHY_W
SY = GST_H / PHY_H

EVFMT = "llHHi"
RECFMT = "<HHi"
EV_ABS = 3
ABS_MT_POSITION_X = 0x35
ABS_MT_POSITION_Y = 0x36

sel = selectors.DefaultSelector()
for d in DEVS:
    try:
        fd = os.open(d, os.O_RDONLY)
        sel.register(fd, selectors.EVENT_READ, d)
        print("listen %s" % d, flush=True)
    except Exception as e:
        print("skip %s: %s" % (d, e), flush=True)

out = os.open(OUT, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o666)
print("forwarding to %s  scale x=%.4f y=%.4f (%dx%d -> %dx%d)" % (OUT, SX, SY, PHY_W, PHY_H, GST_W, GST_H), flush=True)

while True:
    for key, _ in sel.select():
        data = os.read(key.fd, 4096)
        recs = []
        while len(data) >= 24:
            _, _, t, c, v = struct.unpack(EVFMT, data[:24])
            if t == EV_ABS and c == ABS_MT_POSITION_X:
                v = int(v * SX)
            elif t == EV_ABS and c == ABS_MT_POSITION_Y:
                v = int(v * SY)
            recs.append(struct.pack(RECFMT, t, c, v))
            data = data[24:]
        if recs:
            os.write(out, b"".join(recs))
