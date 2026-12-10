#!/usr/bin/env bash
# ============================================================
# One-time (and re-runnable) setup for the CS 348 app on a
# Google Compute Engine VM (Debian 12 or Ubuntu).
#
# Run on the VM:
#   curl -fsSL https://raw.githubusercontent.com/tranlengocvo/cs348-project/main/deploy/setup.sh | sudo bash
#
# What it does:
#   1. Installs Python, nginx, git.
#   2. Creates a locked-down system user "cs348" that runs the app.
#   3. Clones (or updates) the code into /opt/cs348.
#   4. Keeps the SQLite database in /var/lib/cs348 (outside the code
#      folder) so updating the code never deletes the data.
#   5. Runs the app with gunicorn on 127.0.0.1:8000 (not reachable
#      from the internet) and puts nginx in front of it on port 80.
# ============================================================
set -euo pipefail

REPO_URL="${REPO_URL:-https://github.com/tranlengocvo/cs348-project.git}"
APP_DIR=/opt/cs348
DATA_DIR=/var/lib/cs348
ENV_FILE=/etc/cs348.env

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run with sudo." >&2
  exit 1
fi

echo "==> Installing packages"
apt-get update -y
# sqlite3 = command-line tool, handy for showing the cloud database in the demo
apt-get install -y python3 python3-venv git nginx sqlite3

echo "==> Creating system user 'cs348' (no login shell)"
id cs348 >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin cs348

echo "==> Getting the code"
if [ -d "$APP_DIR/.git" ]; then
  git -C "$APP_DIR" pull --ff-only
else
  git clone "$REPO_URL" "$APP_DIR"
fi

echo "==> Python virtual environment + dependencies"
python3 -m venv "$APP_DIR/.venv"
"$APP_DIR/.venv/bin/pip" install --upgrade pip -q
"$APP_DIR/.venv/bin/pip" install -r "$APP_DIR/requirements.txt" -q

echo "==> Data directory (only the cs348 user can read/write it)"
mkdir -p "$DATA_DIR"
chown cs348:cs348 "$DATA_DIR"
chmod 700 "$DATA_DIR"

echo "==> Secret settings in $ENV_FILE (created once, readable by root only)"
if [ ! -f "$ENV_FILE" ]; then
  SECRET=$(python3 -c 'import secrets; print(secrets.token_hex(32))')
  printf 'SECRET_KEY=%s\nDATABASE_PATH=%s/assets.db\n' "$SECRET" "$DATA_DIR" > "$ENV_FILE"
  chmod 600 "$ENV_FILE"
fi

echo "==> Creating the database (only if it does not exist yet)"
if [ ! -f "$DATA_DIR/assets.db" ]; then
  (cd "$APP_DIR" && sudo -u cs348 env DATABASE_PATH="$DATA_DIR/assets.db" \
    "$APP_DIR/.venv/bin/flask" --app app init-db)
fi

echo "==> systemd service (starts the app on boot, restarts it if it crashes)"
cp "$APP_DIR/deploy/cs348.service" /etc/systemd/system/cs348.service
systemctl daemon-reload
systemctl enable cs348
systemctl restart cs348

echo "==> nginx reverse proxy on port 80"
cp "$APP_DIR/deploy/nginx-cs348.conf" /etc/nginx/sites-available/cs348
ln -sf /etc/nginx/sites-available/cs348 /etc/nginx/sites-enabled/cs348
rm -f /etc/nginx/sites-enabled/default
nginx -t
systemctl restart nginx

EXTERNAL_IP=$(curl -fs -H "Metadata-Flavor: Google" \
  http://metadata.google.internal/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip || echo "<your VM external IP>")
echo
echo "Done. Open:  http://$EXTERNAL_IP"
