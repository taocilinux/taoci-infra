#!/bin/sh
# Keep the home-hosted names pointing at this connection's public IP (Telstra IPs change):
# iso.taocilinux.org (ISO downloads) and au.repo.taocilinux.org (secondary APT mirror). DNS only, never proxied.
# A missing record is created. Token in ~/.cf-token: Cloudflare "Edit zone DNS", taocilinux.org.
set -eu
# shellcheck disable=SC1091
. "$HOME/.cf-token"
NAMES=${DDNS_NAMES:-"iso.taocilinux.org au.repo.taocilinux.org"}
API=https://api.cloudflare.com/client/v4
auth="Authorization: Bearer $CF_API_TOKEN"
ip=$(curl -fsS -4 -m 10 https://api.ipify.org)
case "$ip" in *[!0-9.]*|"") echo "ddns: bad IP \"$ip\"" >&2; exit 1;; esac
zone=$(curl -fsS -m 10 -H "$auth" "$API/zones?name=taocilinux.org" | python3 -c "import json,sys;print(json.load(sys.stdin)[\"result\"][0][\"id\"])")
for name in $NAMES; do
  rec=$(curl -fsS -m 10 -H "$auth" "$API/zones/$zone/dns_records?type=A&name=$name" |
    python3 -c "import json,sys;r=json.load(sys.stdin)[\"result\"];print(\" \".join([r[0][\"id\"],r[0][\"content\"]]) if r else \"\")")
  # shellcheck disable=SC2086
  set -- $rec
  if [ $# -eq 0 ]; then
    curl -fsS -m 10 -X POST -H "$auth" -H "Content-Type: application/json" "$API/zones/$zone/dns_records" \
      --data "{\"type\":\"A\",\"name\":\"$name\",\"content\":\"$ip\",\"ttl\":300,\"proxied\":false}" >/dev/null
    echo "$(date -Is) ddns: created $name -> $ip"; continue
  fi
  [ "$2" = "$ip" ] && continue
  curl -fsS -m 10 -X PATCH -H "$auth" -H "Content-Type: application/json" "$API/zones/$zone/dns_records/$1" --data "{\"content\":\"$ip\"}" >/dev/null
  echo "$(date -Is) ddns: $name $2 -> $ip"
done
