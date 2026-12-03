#!/bin/sh
# Keep iso.taocilinux.org pointing at this home connection public IP (Telstra IPs change).
# Token in ~/.cf-token: Cloudflare "Edit zone DNS", taocilinux.org.
set -eu
. "$HOME/.cf-token"
NAME=iso.taocilinux.org
API=https://api.cloudflare.com/client/v4
auth="Authorization: Bearer $CF_API_TOKEN"
ip=$(curl -fsS -4 -m 10 https://api.ipify.org)
case "$ip" in *[!0-9.]*|"") echo "ddns: bad IP \"$ip\"" >&2; exit 1;; esac
zone=$(curl -fsS -m 10 -H "$auth" "$API/zones?name=taocilinux.org" | python3 -c "import json,sys;print(json.load(sys.stdin)[\"result\"][0][\"id\"])")
rec=$(curl -fsS -m 10 -H "$auth" "$API/zones/$zone/dns_records?type=A&name=$NAME" | python3 -c "import json,sys;r=json.load(sys.stdin)[\"result\"][0];print(r[\"id\"],r[\"content\"])")
set -- $rec
[ "$2" = "$ip" ] && exit 0
curl -fsS -m 10 -X PATCH -H "$auth" -H "Content-Type: application/json" "$API/zones/$zone/dns_records/$1" --data "{\"content\":\"$ip\"}" >/dev/null
echo "$(date -Is) ddns: $NAME $2 -> $ip"
