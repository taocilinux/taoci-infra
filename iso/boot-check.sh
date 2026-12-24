#!/bin/bash
# Boot an ISO in a headless VM and check that the live desktop comes up. nightly.sh runs it before publish.sh.
# Usage: boot-check.sh path/to/taoci.iso [screenshot.png]     exit 0: good to publish
# The ISO is not modified: the check runs as an extra unit handed to systemd through SMBIOS credentials
# (systemd.system-credentials(7)) and answers on the serial port.
set -euo pipefail
iso=${1:?usage: boot-check.sh file.iso [screenshot.png]}
shot=${2:-}
limit=${BOOT_LIMIT:-240}
t=$(mktemp -d "${TMPDIR:-/tmp}/taoci-boot.XXXXXX")
qpid=""
trap '[ -z "$qpid" ] || kill "$qpid" 2>/dev/null || true; rm -rf "$t"' EXIT

cat > "$t/check.sh" <<'CHECK'
exec >/dev/ttyS0 2>&1
export SYSTEMD_COLORS=0 SYSTEMD_PAGER=cat
bad=0
no() { echo "taoci-check: FAIL $*"; bad=1; }
# the session of the live user, still there 15 seconds later. Without 3D or with little memory it is glaze-compositor
# drawing its own shell (core), otherwise a compositor plus glaze-shell (full). Names are cut at 15 characters, hence -f.
comp() { pgrep -x sway >/dev/null || pgrep -f '^glaze-compositor' >/dev/null; }
profile() { sed -n 's/^glaze-session: profile //p' /home/*/.local/state/glaze/session.log /home/*/session.log 2>/dev/null | tail -n 1; }
up() { comp && { [ "$(profile)" = core ] || pgrep -x glaze-shell >/dev/null; }; }
i=0; until up || [ $i -ge 60 ]; do sleep 2; i=$((i+1)); done
sleep 15
comp || no "no compositor is running"
[ "$(profile)" = core ] || pgrep -x glaze-shell >/dev/null || no "glaze-shell is not running"
echo "taoci-check: Glaze profile $(profile)"
f=$(systemctl --failed --plain --no-legend | cut -d' ' -f1 | tr '\n' ' ')
[ -z "$f" ] || no "failed units: $f"
for u in $f; do journalctl -b --no-pager -o cat -n 6 -u "$u" | sed "s/^/taoci-check:   $u: /"; done
. /etc/os-release; [ "$ID" = taoci ] || no "os-release says $ID"
grep -q Taoci /etc/issue && ! grep -q Debian /etc/issue || no "/etc/issue is not Taoci's"
nft list ruleset 2>/dev/null | grep -q "hook input" || no "no firewall rules are loaded"
[ "$(cat /sys/module/apparmor/parameters/enabled 2>/dev/null)" = Y ] || no "AppArmor is off"
[ -d /usr/share/icons/Papirus ] || no "Papirus icons are missing"
systemctl is-enabled -q systemd-timesyncd || no "clock sync is off"
[ -d /usr/share/alsa/ucm2 ] || no "ALSA use-case maps are missing"
command -v calamares >/dev/null || no "the installer is missing"
i=0; until curl -fsS -o /dev/null --max-time 5 https://repo.taocilinux.org/taoci/taoci-archive-keyring.gpg || [ $i -ge 6 ]; do sleep 3; i=$((i+1)); done
[ $i -lt 6 ] || no "no network, or repo.taocilinux.org is unreachable"
echo "taoci-check: kernel $(uname -r), $(awk '/MemTotal/{t=$2} /MemAvailable/{a=$2} END{printf "%d MB used of %d MB", (t-a)/1024, t/1024}' /proc/meminfo)"
[ $bad = 0 ] && echo "taoci-check: PASS" || echo "taoci-check: DONE with failures"
CHECK
unit="[Unit]
Description=Taoci ISO check
After=multi-user.target
[Service]
Type=simple
ExecStart=/bin/sh -c \"echo $(base64 -w0 < "$t/check.sh") | base64 -d | sh\""
cred() { printf 'io.systemd.credential.binary:%s=%s' "$1" "$(printf '%s' "$2" | base64 -w0)" > "$t/$3"; }
cred systemd.extra-unit.taoci-check.service "$unit" c1
cred systemd.unit-dropin.multi-user.target "[Unit]
Wants=taoci-check.service" c2

cp /usr/share/OVMF/OVMF_VARS_4M.fd "$t/vars.fd"
qemu-system-x86_64 -name taoci-boot-check -enable-kvm -machine q35 -cpu host -smp 4 -m "${MEM:-4096}" \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file="$t/vars.fd" \
  -cdrom "$iso" -boot d -nic user,model=virtio-net-pci -device virtio-vga -display none -device usb-ehci -device usb-tablet \
  -smbios type=11,path="$t/c1" -smbios type=11,path="$t/c2" \
  -serial file:"$t/serial" -monitor unix:"$t/mon",server,nowait &
qpid=$!
monitor() {   # one command to the QEMU monitor
  python3 - "$t/mon" "$1" <<'PY' 2>/dev/null || true
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); time.sleep(.3)
s.sendall((sys.argv[2] + "\n").encode()); time.sleep(1)
PY
}
for ((s = 0; s < limit; s += 3)); do
  sleep 3
  # the boot menu waits for a key; Enter does nothing on the splash screen
  if ((s <= 24)); then monitor "sendkey ret"; fi
  kill -0 "$qpid" 2>/dev/null || { echo "boot-check: the VM stopped by itself"; break; }
  if grep -aqE "taoci-check: (PASS|DONE)" "$t/serial" 2>/dev/null; then break; fi
done
if [ -n "$shot" ] && kill -0 "$qpid" 2>/dev/null; then
  monitor "screendump $shot -f png"
fi
grep -a "taoci-check:" "$t/serial" | tr -d '\r' || echo "boot-check: no answer from the live system within $limit s"
grep -aq "taoci-check: PASS" "$t/serial"
