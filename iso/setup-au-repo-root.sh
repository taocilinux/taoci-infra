#!/bin/bash
# Root setup for https://au.repo.taocilinux.org, the secondary APT mirror on ari-mirror.
# Run once after ddns.sh has created the DNS record: sudo bash ~/iso/setup-au-repo-root.sh
# Serves /srv/mirrors/au-repo (owned by ari, filled by push-signed.sh and sync-apt.sh) over HTTPS,
# with the hardening of iso.taocilinux.org (00-hardening.conf, the 00-deny default site).
set -euo pipefail
HOST=au.repo.taocilinux.org
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
getent hosts "$HOST" >/dev/null || { echo "$HOST has no DNS yet (ddns.sh creates it within 5 minutes)" >&2; exit 1; }
[ -f /etc/nginx/conf.d/00-hardening.conf ] || { echo "run setup-iso-root.sh first (nginx hardening)" >&2; exit 1; }

echo "== /srv/mirrors/au-repo"
install -d -o ari -g ari -m 755 /srv/mirrors/au-repo

echo "== nginx"
# apt fetches many packages back to back on one connection: a looser rate than the ISO site.
# shellcheck disable=SC2016  # nginx variable, written literally
echo 'limit_req_zone $binary_remote_addr zone=aptreqs:10m rate=50r/s;' > /etc/nginx/conf.d/01-au-repo.conf
cat > /etc/nginx/sites-available/au-repo <<CONF
server {
    listen 80;
    server_name $HOST;
    root /srv/mirrors/au-repo;
    charset utf-8;
    autoindex on;
    autoindex_exact_size off;
    sendfile on;
    tcp_nopush on;
    access_log /var/log/nginx/au-repo.access.log;
    error_log  /var/log/nginx/error.log warn;

    if (\$request_method !~ ^(GET|HEAD)\$) { return 405; }
    limit_req  zone=aptreqs burst=300 nodelay;
    limit_conn perip 8;

    # add_header in a location replaces these, so each location includes them again.
    set \$hsts "max-age=31536000";
    add_header X-Content-Type-Options "nosniff" always;
    add_header Strict-Transport-Security \$hsts always;

    location ~ /\. { return 404; }
    # Indexes change; packages never do.
    location ~ /dists/ {
        add_header X-Content-Type-Options "nosniff" always;
        add_header Strict-Transport-Security \$hsts always;
        add_header Cache-Control "no-cache" always;
        try_files \$uri \$uri/ =404;
    }
    location ~ \.deb\$ {
        add_header X-Content-Type-Options "nosniff" always;
        add_header Strict-Transport-Security \$hsts always;
        add_header Cache-Control "public, max-age=31536000, immutable" always;
        try_files \$uri =404;
    }
    location / { try_files \$uri \$uri/ =404; }
}
CONF
ln -sfn ../sites-available/au-repo /etc/nginx/sites-enabled/au-repo
nginx -t
systemctl reload nginx

echo "== TLS"
certbot --nginx -d "$HOST" --redirect --non-interactive --agree-tos --register-unsafely-without-email --keep-until-expiring
nginx -t
systemctl reload nginx

echo "== fail2ban: watch this log too"
if [ -f /etc/fail2ban/jail.d/taoci-nginx.conf ] && ! grep -q au-repo.access.log /etc/fail2ban/jail.d/taoci-nginx.conf; then
    sed -i 's|^logpath  = /var/log/nginx/iso.access.log$|logpath  = /var/log/nginx/iso.access.log\n           /var/log/nginx/au-repo.access.log|' /etc/fail2ban/jail.d/taoci-nginx.conf
    systemctl reload fail2ban || systemctl restart fail2ban
fi

echo
echo "done: https://$HOST (filled by push-signed.sh and sync-apt.sh on their next runs)"
