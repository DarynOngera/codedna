#!/usr/bin/env bash
# Idempotent bootstrap for the CODEDNA EC2 instance (Ubuntu 24.04).
#
#   - Installs Nginx, Node.js 22 LTS (NodeSource), and certbot
#   - Creates the non-login `codedna` user and its directories
#   - Installs the Nginx config, API systemd unit, and env template
#   - Serves the site over HTTP at the public IP immediately (no cert needed);
#     issues a Let's Encrypt cert (c0dedna.com + www) through Nginx once
#     DNS points here, then turns on the HTTP->HTTPS upgrade and TLS servers.
#
# Run as root (or via sudo) from the repo. Safe to re-run.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "run as root (sudo)" >&2
  exit 1
fi

DOMAIN="${DOMAIN:-c0dedna.com}"
CERT_EMAIL="${CERT_EMAIL:-admin@${DOMAIN}}"
REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"

export DEBIAN_FRONTEND=noninteractive

# Tiny instances (t3.nano = 0.5 GiB) OOM-kill dpkg while unpacking large
# packages like nodejs. Give apt headroom before it does anything heavy.
if [ ! -f /swapfile ] && ! swapon --show | grep -q swapfile; then
  echo "==> adding 2G swap"
  fallocate -l 2G /swapfile 2>/dev/null || dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi
sysctl -w vm.swappiness=10 >/dev/null 2>&1 || true

# Repair the interrupted dpkg state left behind by a previous OOM'd run.
dpkg --configure -a || true
apt-get -f install -y || true

apt-get update -y
apt-get install -y curl ca-certificates gnupg nginx rsync certbot python3-certbot-nginx

# Node 22 LTS from NodeSource
if ! command -v node >/dev/null 2>&1 || [ "$(node -p 'process.versions.node.split(".")[0]')" -lt 22 ]; then
  curl -fsSL https://deb.nodesource.com/setup_22.x | bash -
  apt-get install -y nodejs
fi

# Service user
if ! id -u codedna >/dev/null 2>&1; then
  useradd --system --no-create-home --shell /usr/sbin/nologin codedna
fi

install -d -o codedna -g codedna -m 0755 /opt/codedna
install -d -o root -g root -m 0755 /var/www/codedna
install -d -o root -g root -m 0750 /etc/codedna

# Create the API env template only once. Re-running provisioning must not erase
# production secrets already stored in this root-owned file.
if [ ! -e /etc/codedna/api.env ]; then
  install -o root -g codedna -m 0600 "$REPO_DIR/server/.env.example" /etc/codedna/api.env
fi

# Nginx config. c0dedna.conf always parses (HTTP only); the TLS server blocks
# and the HTTP->HTTPS upgrade are toggled via fragments below (written by
# write_nginx_fragments), so the site is served over plain HTTP at the public
# IP even before DNS and the LE cert are live.
install -o root -g root -m 0644 "$REPO_DIR/nginx/c0dedna.conf" /etc/nginx/conf.d/c0dedna.conf
if [ -e /etc/nginx/sites-enabled/default ] || [ -L /etc/nginx/sites-enabled/default ]; then
  DEFAULT_BACKUP="/var/backups/codedna-provision-$(date -u +%Y%m%dT%H%M%SZ)"
  install -d -o root -g root -m 0700 "$DEFAULT_BACKUP"
  mv /etc/nginx/sites-enabled/default "$DEFAULT_BACKUP/default-site"
fi
install -d -o root -g root -m 0755 /etc/nginx/codedna

# systemd API unit. Shared hosts use the OS certbot.timer; do not install a
# second project-specific renewal timer.
install -o root -g root -m 0644 "$REPO_DIR/systemd/codedna-api.service" /etc/systemd/system/codedna-api.service
systemctl daemon-reload
systemctl enable codedna-api

# Reload Nginx after a successful renewal without interrupting active requests.
install -d -o root -g root -m 0755 /etc/letsencrypt/renewal-hooks/deploy
install -o root -g root -m 0755 "$REPO_DIR/scripts/certbot-reload-nginx.sh" \
  /etc/letsencrypt/renewal-hooks/deploy/20-codedna-reload-nginx

have_cert() {
  [ -f "/etc/letsencrypt/live/$DOMAIN/fullchain.pem" ]
}

# Regenerate the nginx runtime fragments from the current cert state, so the
# config always parses no matter which state we are in.
write_nginx_fragments() {
  install -d -o root -g root -m 0755 /etc/nginx/codedna
  if have_cert; then
    printf 'return 301 https://%s$request_uri;\n' "$DOMAIN" > /etc/nginx/codedna/upgrade.conf
    install -o root -g root -m 0644 "$REPO_DIR/nginx/tls-server.conf" /etc/nginx/codedna/tls-server.conf
  else
    printf '# TLS upgrade inactive until the LE cert (%s) exists.\n' "$DOMAIN" > /etc/nginx/codedna/upgrade.conf
    : > /etc/nginx/codedna/tls-server.conf
  fi
}

reload_nginx() {
  if nginx -t; then
    systemctl enable nginx >/dev/null 2>&1 || true
    systemctl start nginx
    nginx -s reload
    return 0
  fi
  echo "nginx -t: configuration test failed" >&2
  return 1
}

PUB_IP="$(curl -4 -fsS --max-time 10 https://api.ipify.org 2>/dev/null || true)"

write_nginx_fragments

# Make the HTTP vhost visible to the Nginx ACME authenticator without stopping
# the existing sites that share this listener.
nginx -t
systemctl enable nginx >/dev/null 2>&1 || true
systemctl start nginx
nginx -s reload

if ! have_cert; then
  if [ "${ISSUE_CERT:-false}" = "true" ]; then
    echo "==> issuing Let's Encrypt cert for $DOMAIN + www.$DOMAIN"
    if ! certbot certonly --nginx --non-interactive --agree-tos --keep-until-expiring \
        -m "$CERT_EMAIL" -d "$DOMAIN" -d "www.$DOMAIN"; then
      echo "ERROR: cert issuance failed; keeping the HTTP site up for now." >&2
      ISSUE_FAILED=1
    fi
    write_nginx_fragments
  else
    echo "INFO: certificate issuance deferred. After DNS reaches this host, rerun with ISSUE_CERT=true." >&2
    echo "  Public IP: ${PUB_IP:-unknown} | domain: $DOMAIN" >&2
  fi
fi

RC=0
if ! reload_nginx; then
  echo "ERROR: nginx failed to start/reload after provisioning." >&2
  RC=1
fi
[ -z "${ISSUE_FAILED:-}" ] || RC=1

echo "Provisioning complete."
if have_cert; then
  echo "Site: https://$DOMAIN"
else
  echo "Site (HTTP, TLS pending): ${PUB_IP:-<public ip>}"
fi
exit "$RC"
