#!/usr/bin/env bash
# Blood test repository - server setup (phase 5). Safe to run again.
# Run from the implementation folder copy on the VM:   sudo bash deploy/setup_server.sh
# Settings (optional, as environment variables):
#   PUBLIC_ORIGIN  address users open in the browser   (default https://localhost:8443)
#   SSH_FROM       the only address allowed to use SSH   (default 10.0.2.2, the VirtualBox NAT host)
#   BUCKET_PREFIX  group prefix of the bucket names      (default a2g13)
#   AWS_REGION     region of the buckets                 (default il-central-1)
set -euo pipefail

PUBLIC_ORIGIN="${PUBLIC_ORIGIN:-https://localhost:8443}"
SSH_FROM="${SSH_FROM:-10.0.2.2}"
BUCKET_PREFIX="${BUCKET_PREFIX:-a2g13}"
AWS_REGION="${AWS_REGION:-il-central-1}"
WAITING_ROOM="${BUCKET_PREFIX}-bloodtest-waiting-room"
UPLOAD_ORIGIN="https://${WAITING_ROOM}.s3.${AWS_REGION}.amazonaws.com"

[ "$(id -u)" -eq 0 ] || { echo "run with sudo"; exit 1; }
ADMIN_USER="${SUDO_USER:?run with sudo from your normal user}"
ADMIN_HOME="$(getent passwd "$ADMIN_USER" | cut -d: -f6)"
SRC="$(cd "$(dirname "$0")/.." && pwd)"
step() { echo; echo "== $*"; }

step "1/9 packages"
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -y -qq nginx gunicorn python3-flask python3-boto3 ufw openssl >/dev/null

step "2/9 users: webapp (site), s3backend (credentials)"
id webapp    >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin webapp
id s3backend >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin s3backend
getent group issuer-clients >/dev/null || groupadd --system issuer-clients
usermod -aG issuer-clients webapp

step "3/9 code -> /opt/bloodtest (owned by root, read-only for services)"
install -d -o root -g root -m 755 /opt/bloodtest /opt/bloodtest/backend /opt/bloodtest/web
install -o root -g root -m 644 "$SRC"/backend/*.py /opt/bloodtest/backend/
install -o root -g root -m 644 "$SRC"/web/index.html "$SRC"/web/app.js /opt/bloodtest/web/

step "4/9 secrets -> /etc/bloodtest, readable only by s3backend"
install -d -o root -g root -m 755 /etc/bloodtest
install -d -o s3backend -g s3backend -m 700 /etc/bloodtest/aws
for f in credentials config; do
  if [ ! -f "/etc/bloodtest/aws/$f" ]; then
    [ -f "$ADMIN_HOME/.aws/$f" ] || { echo "missing $ADMIN_HOME/.aws/$f (run aws configure first)"; exit 1; }
    cp "$ADMIN_HOME/.aws/$f" "/etc/bloodtest/aws/$f"
  fi
done
chown s3backend:s3backend /etc/bloodtest/aws/*; chmod 600 /etc/bloodtest/aws/*
if [ -f /etc/bloodtest/notifier.ini ]; then
  chown s3backend:s3backend /etc/bloodtest/notifier.ini; chmod 600 /etc/bloodtest/notifier.ini
else
  echo "WARNING: /etc/bloodtest/notifier.ini is missing; emails will not be sent"
fi
if [ ! -f /etc/bloodtest/webapp.env ]; then
  echo "WEBAPP_SECRET=$(openssl rand -hex 32)" > /etc/bloodtest/webapp.env
fi
chown root:root /etc/bloodtest/webapp.env; chmod 600 /etc/bloodtest/webapp.env
install -d -o s3backend -g s3backend -m 750 /var/lib/bloodtest /var/log/bloodtest

step "5/9 TLS certificate (/etc/bloodtest/tls/cert.pem + key.pem)"
install -d -o root -g root -m 755 /etc/bloodtest/tls
if [ ! -f /etc/bloodtest/tls/cert.pem ] || [ ! -f /etc/bloodtest/tls/key.pem ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj "/CN=localhost" \
    -addext "subjectAltName=DNS:localhost,IP:127.0.0.1" \
    -keyout /etc/bloodtest/tls/key.pem -out /etc/bloodtest/tls/cert.pem 2>/dev/null
  echo "created a temporary self-signed certificate (replace the two files with a real one)"
else
  echo "existing certificate kept"
fi
chmod 600 /etc/bloodtest/tls/key.pem; chmod 644 /etc/bloodtest/tls/cert.pem

step "6/9 services"
install -o root -g root -m 644 "$SRC"/deploy/bloodtest-issuer.service "$SRC"/deploy/bloodtest-webapp.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable -q bloodtest-issuer bloodtest-webapp
systemctl restart bloodtest-issuer bloodtest-webapp

step "7/9 nginx and cron"
sed -e "s#__PUBLIC_ORIGIN__#${PUBLIC_ORIGIN}#g" -e "s#__UPLOAD_ORIGIN__#${UPLOAD_ORIGIN}#g" \
  "$SRC"/deploy/nginx.conf > /etc/nginx/sites-available/bloodtest
ln -sf /etc/nginx/sites-available/bloodtest /etc/nginx/sites-enabled/bloodtest
rm -f /etc/nginx/sites-enabled/default
nginx -t -q
systemctl enable -q nginx; systemctl restart nginx
install -o root -g root -m 644 "$SRC"/deploy/bloodtest.cron /etc/cron.d/bloodtest

step "8/9 CORS on the waiting room: POST only from ${PUBLIC_ORIGIN}"
CORS_FILE="$(mktemp /tmp/bloodtest-cors.XXXXXX.json)"
cat > "$CORS_FILE" <<JSON
{"CORSRules":[{"AllowedOrigins":["${PUBLIC_ORIGIN}"],"AllowedMethods":["POST"],"AllowedHeaders":["*"],"ExposeHeaders":["ETag"],"MaxAgeSeconds":3000}]}
JSON
chmod 644 "$CORS_FILE"
sudo -u "$ADMIN_USER" -H aws s3api put-bucket-cors --bucket "$WAITING_ROOM" \
  --cors-configuration "file://$CORS_FILE" --profile s3course
rm -f "$CORS_FILE"
echo "CORS applied to $WAITING_ROOM"

step "9/9 firewall: 80 and 443 open, SSH only from ${SSH_FROM}"
ufw allow from "$SSH_FROM" to any port 22 proto tcp >/dev/null
ufw allow 80/tcp >/dev/null
ufw allow 443/tcp >/dev/null
ufw default deny incoming >/dev/null
ufw default allow outgoing >/dev/null
ufw --force enable >/dev/null
ufw status | sed -n '1,12p'

echo
echo "== done. services:"
systemctl is-active bloodtest-issuer bloodtest-webapp nginx
echo "open ${PUBLIC_ORIGIN} in the browser"
