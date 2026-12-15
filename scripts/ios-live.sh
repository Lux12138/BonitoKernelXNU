#!/bin/bash
# ios-live.sh — one-shot: boot hosted iOS and mirror its framebuffer onto the panel.
# Panels is 1600x2560 @120Hz; both the guest frame export and the mirror refresh at 8 ms.
# Run on the device (as a normal user; uses sudo for module/KMS/display actions).
set -u
cd /home/nabu/xh-deploy

echo "== 0) clean stale holders of fki/adrenod and any old mirror"
sudo pkill -f fbkms 2>/dev/null || true
sudo pkill -f adrenod 2>/dev/null || true
sleep 1
sudo rmmod xnu 2>/dev/null || true
sudo rmmod fki  2>/dev/null || true
echo "   modules left: $(grep -cE '^fki|^xnu' /proc/modules)"

echo "== 1) drop the Linux desktop so the panel is free (reversible)"
sudo systemctl isolate multi-user.target
sleep 3
echo "   graphical=$(systemctl is-active graphical.target) multi-user=$(systemctl is-active multi-user.target)"

echo "== 1.5) start the input forwarder (touch + keys -> guest)"
rm -f /home/nabu/xh-deploy/input.bin
: > /home/nabu/xh-deploy/input.bin
sudo pkill -f 'xh-deploy/evdev-inject.py' 2>/dev/null || true
sleep 1
sudo setsid nohup python3 /home/nabu/xh-deploy/evdev-inject.py /home/nabu/xh-deploy/input.bin \
  /dev/input/event3 /dev/input/event0 /dev/input/event1 /dev/input/event2 \
  > /tmp/evdev-inject.log 2>&1 < /dev/null &
sleep 1
cat /tmp/evdev-inject.log
# nabu: set default panel brightness through fki (param nbl, percent)
sleep 4
sudo sh -c "echo 80 > /sys/module/fki/parameters/nbl" 2>/dev/null || true

echo "== 2) run hosted XNU with 1600x2560 fb, exported at 120 Hz, input bridge on"
rm -f /home/nabu/xh-deploy/ios.fb
XCPUS=${XCPUS:-8} INPUT_IN=/home/nabu/xh-deploy/input.bin FB_W=1600 FB_H=2560 FB_DUMP=/dev/shm/ios.fb FB_DUMP_MS=33 STOP_AFTER=0 \
  setsid nohup bash w3b3/run-w3b3-board.sh > /tmp/e19.log 2>&1 < /dev/null &
echo "   dispatched, waiting for the guest to produce frames..."
sleep 25
stat -c '   ios.fb %s bytes  mtime=%y' /dev/shm/ios.fb 2>&1

echo "== 3) mirror to the panel at 120 Hz"
sudo sh -c 'setsid nohup /home/nabu/xh-deploy/fbkms /dev/shm/ios.fb 0 33 > /tmp/fbkms.log 2>&1 < /dev/null &'
sleep 3
pgrep -af fbkms | grep -v pgrep | head -1
tail -5 /tmp/fbkms.log 2>/dev/null
echo "== done: iOS should be on the panel now (fullscreen, 1600x2560 @120Hz)"
