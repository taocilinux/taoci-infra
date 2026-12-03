#!/bin/bash
# Root setup for https://iso.taocilinux.org on ari-mirror. Run: sudo bash ~/iso/setup-iso-root.sh
# - retires repo.mandrusia.tech (moved to Cloudflare R2: repo.taocilinux.org)
# - serves /srv/iso (owned by ari, filled by ~/iso/publish.sh) over HTTPS only
# - hardens nginx, adds fail2ban jails, opens only 80/443 in ufw, key-only SSH
set -euo pipefail
HOST=iso.taocilinux.org
[ "$(id -u)" = 0 ] || { echo "run with sudo" >&2; exit 1; }
getent hosts "$HOST" >/dev/null || { echo "$HOST has no DNS yet" >&2; exit 1; }

echo "== retire repo.mandrusia.tech"
rm -f /etc/nginx/sites-enabled/repo /etc/nginx/sites-available/repo /etc/nginx/sites-enabled/default
certbot delete --cert-name repo.mandrusia.tech --non-interactive 2>/dev/null || true
rm -rf /srv/mirrors/repo
rmdir /srv/mirrors 2>/dev/null || true

echo "== /srv/iso"
install -d -o ari -g ari -m 755 /srv/iso

echo "== nginx"
cat > /etc/nginx/conf.d/00-hardening.conf <<'EOF'
server_tokens off;
client_max_body_size 1k;
client_body_timeout 10s;
client_header_timeout 10s;
keepalive_timeout 30s;
send_timeout 30s;
limit_conn_zone $binary_remote_addr zone=perip:10m;
limit_req_zone  $binary_remote_addr zone=reqs:10m rate=10r/s;
EOF

# Anything that is not a known host name: drop it (no default site, no cert leak).
cat > /etc/nginx/sites-available/00-deny <<'EOF'
server {
    listen 80 default_server;
    server_name _;
    return 444;
}
server {
    listen 443 ssl default_server;
    server_name _;
    ssl_reject_handshake on;
}
EOF

cat > /etc/nginx/snippets/iso-common.conf <<'EOF'
root /srv/iso;
charset utf-8;
autoindex on;
autoindex_exact_size off;
autoindex_localtime off;
sendfile on;
tcp_nopush on;
access_log /var/log/nginx/iso.access.log;
error_log  /var/log/nginx/error.log warn;

if ($request_method !~ ^(GET|HEAD)$) { return 405; }
limit_req  zone=reqs burst=40 nodelay;
limit_conn perip 6;

add_header X-Content-Type-Options "nosniff" always;
add_header X-Frame-Options "DENY" always;
add_header Referrer-Policy "no-referrer" always;
add_header Content-Security-Policy "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'" always;
add_header Strict-Transport-Security "max-age=31536000" always;

location ~ /\. { return 404; }
location ~ /SHA256SUMS$ { default_type text/plain; }
location / { try_files $uri $uri/ =404; }
EOF

cat > /etc/nginx/sites-available/iso <<EOF
server {
    listen 80;
    server_name $HOST;
    include snippets/iso-common.conf;
}
EOF
ln -sfn ../sites-available/00-deny /etc/nginx/sites-enabled/00-deny
ln -sfn ../sites-available/iso /etc/nginx/sites-enabled/iso
nginx -t
systemctl reload nginx

echo "== TLS"
certbot --nginx -d "$HOST" --redirect --non-interactive --agree-tos --register-unsafely-without-email --keep-until-expiring
nginx -t
systemctl reload nginx

echo "== fail2ban"
cat > /etc/fail2ban/jail.d/taoci-nginx.conf <<'EOF'
[nginx-limit-req]
enabled  = true
port     = http,https
logpath  = /var/log/nginx/error.log
maxretry = 10
findtime = 1m
bantime  = 1h

[nginx-botsearch]
enabled  = true
port     = http,https
logpath  = /var/log/nginx/iso.access.log
maxretry = 5
bantime  = 1d
EOF
systemctl reload fail2ban || systemctl restart fail2ban

echo "== ufw"
ufw allow 80/tcp >/dev/null
ufw allow 443/tcp >/dev/null
ufw status verbose | head -30

echo "== ssh: keys only"
if [ -s /home/ari/.ssh/authorized_keys ]; then
    cat > /etc/ssh/sshd_config.d/10-taoci-hardening.conf <<'EOF'
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
    sshd -t && systemctl reload ssh
else
    echo "no authorized_keys for ari: left SSH password login as it was"
fi

echo
echo "done: https://$HOST  (publish with: ~/iso/publish.sh path/to.iso)"
