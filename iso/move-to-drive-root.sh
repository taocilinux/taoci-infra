#!/bin/bash
# Put ISO hosting, ISO builds and Docker data on the external drive (LABEL=mirrors, /srv/mirrors).
# Run: sudo bash ~/iso/move-to-drive-root.sh
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
D=/srv/mirrors
mountpoint -q "$D" || { echo "$D is not mounted" >&2; exit 1; }

# 1. ISO downloads: /srv/iso -> /srv/mirrors/iso (bind mount, survives reboot via fstab)
install -d -o ari -g ari -m 755 "$D/iso" "$D/build"
if ! mountpoint -q /srv/iso; then
  cp -a /srv/iso/. "$D/iso/" 2>/dev/null || true
  grep -q " /srv/iso " /etc/fstab || echo "$D/iso /srv/iso none bind,x-systemd.requires-mounts-for=$D 0 0" >> /etc/fstab
  systemctl daemon-reload
  mount /srv/iso
fi

# 2. Docker images, volumes and build cache -> /srv/mirrors/docker
if [ "$(docker info -f "{{.DockerRootDir}}")" != "$D/docker" ]; then
  if pgrep -f "taoci-builder|build-iso.sh" >/dev/null; then echo "an ISO build is running: run this again after it finishes" >&2; exit 1; fi
  systemctl stop docker docker.socket
  install -d -m 710 "$D/docker"
  rsync -aHAX --info=progress2 /var/lib/docker/ "$D/docker/"
  python3 - "$D/docker" <<PY
import json,sys,os
p="/etc/docker/daemon.json"; c=json.load(open(p)) if os.path.exists(p) else {}
c["data-root"]=sys.argv[1]; json.dump(c,open(p,"w"),indent=2)
PY
  mkdir -p /etc/systemd/system/docker.service.d
  printf "[Unit]\nRequiresMountsFor=%s\n" "$D" > /etc/systemd/system/docker.service.d/drive.conf
  systemctl daemon-reload
  systemctl start docker
  docker info -f "{{.DockerRootDir}}"
  mv /var/lib/docker /var/lib/docker.old
  echo "old data kept at /var/lib/docker.old: delete it once builds work (rm -rf /var/lib/docker.old)"
fi
df -h "$D" /srv/iso
