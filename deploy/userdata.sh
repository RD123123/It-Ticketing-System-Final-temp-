#!/bin/bash
# Paste this file into the instance User data field. Cloud-init runs it
# once as root on first boot. Output is written to /var/log/cloud-init-output.log.
#
# Keep this shebang as the first line. In the AWS console, insert the next
# line immediately after it, before any other command. Do not put it above
# the shebang, and do not commit the password into this file:
#   export POSTGRES_PASSWORD='the-app-password-you-chose'
#
# PostgreSQL and gunicorn run on this instance.

# Stop on the first failed command, unset variable, or failed command in a pipeline.
set -euo pipefail

# Injected at launch. This script writes it to a mode-600 .env. It is not stored in git.
if [ -z "${POSTGRES_PASSWORD:-}" ]; then
  echo "POSTGRES_PASSWORD is required (tickets user password)" >&2
  exit 1
fi

# This testing repo. Push before launch; the instance clones whatever is on GitHub.
REPO_URL="https://github.com/RD123123/It-Ticketing-System-Final-temp-.git"

APP_DIR=/home/ec2-user/it-ticket-system-monolith
PG_DATA=/var/lib/pgsql/data

# Amazon Linux 2023. python3.12 is the version this app requires.
# python3.12-pip supplies ensurepip, which `python3.12 -m venv` needs.
# postgresql15-server provides the database. postgresql15 provides psql and libpq,
# which psycopg loads from the system.
# Do not install the curl package. Amazon Linux already has curl-minimal,
# and the full curl package conflicts with it. curl-minimal provides curl.
yum install -y python3.12 python3.12-pip git postgresql15 postgresql15-server

# The data directory and config files are created here. They do not exist before this.
postgresql-setup --initdb

# Bind to loopback only. listen_addresses is read when the server starts.
if grep -Eq '^#?listen_addresses' "$PG_DATA/postgresql.conf"; then
  sed -i -E "s/^#?listen_addresses.*/listen_addresses = 'localhost'/" "$PG_DATA/postgresql.conf"
else
  echo "listen_addresses = 'localhost'" >> "$PG_DATA/postgresql.conf"
fi
if grep -Eq '^#?password_encryption' "$PG_DATA/postgresql.conf"; then
  sed -i -E "s/^#?password_encryption.*/password_encryption = 'scram-sha-256'/" "$PG_DATA/postgresql.conf"
else
  echo "password_encryption = 'scram-sha-256'" >> "$PG_DATA/postgresql.conf"
fi

# Local socket: the postgres OS user administers the cluster with peer auth.
# TCP from this machine uses a password. Other addresses have no allow rule.
cat > "$PG_DATA/pg_hba.conf" <<'EOF'
local   all             all                                     peer
host    all             all             127.0.0.1/32            scram-sha-256
host    all             all             ::1/128                 scram-sha-256
EOF
chown postgres:postgres "$PG_DATA/pg_hba.conf"
chmod 600 "$PG_DATA/pg_hba.conf"

# AL2023's own packages use postgresql.service. Some installs use postgresql-15.
if systemctl cat postgresql.service >/dev/null 2>&1; then
  PG_UNIT=postgresql
elif systemctl cat postgresql-15.service >/dev/null 2>&1; then
  PG_UNIT=postgresql-15
else
  echo "PostgreSQL service unit was not installed" >&2
  exit 1
fi
systemctl enable --now "$PG_UNIT"

for _ in $(seq 1 30); do
  if sudo -u postgres pg_isready --quiet; then
    break
  fi
  sleep 2
done
sudo -u postgres pg_isready --quiet

# Escape single quotes so the password is a SQL string.
app_sql_password=$(printf '%s' "$POSTGRES_PASSWORD" | sed "s/'/''/g")
sudo -u postgres psql --dbname=postgres <<SQL
CREATE ROLE tickets LOGIN PASSWORD '${app_sql_password}' CREATEDB;
CREATE DATABASE tickets OWNER tickets;
GRANT CONNECT ON DATABASE postgres TO tickets;
SQL

git clone "$REPO_URL" "$APP_DIR"
cd "$APP_DIR"

# Install into a virtualenv so the app does not use the system Python.
python3.12 -m venv .venv
.venv/bin/pip install --upgrade pip
.venv/bin/pip install -r requirements.txt
.venv/bin/pip install -e .

# gunicorn and init_db run as ec2-user, so that user must own the app tree.
chown -R ec2-user:ec2-user "$APP_DIR"

# git ignores .env. systemd reads this file; the unit itself has no password.
umask 077
printf '%s\n' \
  'POSTGRES_HOST=127.0.0.1' \
  'POSTGRES_PORT=5432' \
  'POSTGRES_USER=tickets' \
  "POSTGRES_PASSWORD=${POSTGRES_PASSWORD}" \
  'POSTGRES_DATABASE=tickets' \
  > "$APP_DIR/.env"
chown ec2-user:ec2-user "$APP_DIR/.env"
chmod 600 "$APP_DIR/.env"
umask 022

# PostgreSQL is started above. Retry in case it is still accepting its first connections.
ok=0
for _ in $(seq 1 30); do
  if sudo -u ec2-user env \
    POSTGRES_HOST=127.0.0.1 \
    POSTGRES_PORT=5432 \
    POSTGRES_USER=tickets \
    POSTGRES_PASSWORD="${POSTGRES_PASSWORD}" \
    POSTGRES_DATABASE=tickets \
    "$APP_DIR/.venv/bin/python" "$APP_DIR/scripts/init_db.py"
  then
    ok=1
    break
  fi
  sleep 2
done
if [ "$ok" != 1 ]; then
  echo "PostgreSQL on 127.0.0.1 did not become ready" >&2
  exit 1
fi

# Ports below 1024 normally require root. gunicorn runs as ec2-user.
# This lets that user bind port 80. The file keeps the setting across reboots.
sysctl -w net.ipv4.ip_unprivileged_port_start=80
printf '%s\n' 'net.ipv4.ip_unprivileged_port_start=80' > /etc/sysctl.d/50-unprivileged-port.conf

# Install the unit from this script. The cloned repo can be an older copy.
cat > /etc/systemd/system/it-ticket-system.service <<EOF
[Unit]
Description=IT ticket system (gunicorn)
After=network-online.target ${PG_UNIT}.service
Wants=network-online.target ${PG_UNIT}.service

[Service]
Type=simple
User=ec2-user
Group=ec2-user
WorkingDirectory=${APP_DIR}
EnvironmentFile=${APP_DIR}/.env
ExecStart=${APP_DIR}/.venv/bin/gunicorn --workers 1 --bind 0.0.0.0:80 "tickets.app:launch()"
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now it-ticket-system.service

health_ok=0
for _ in $(seq 1 30); do
  if curl -sf http://127.0.0.1/health >/dev/null; then
    health_ok=1
    break
  fi
  sleep 2
done
if [ "$health_ok" != 1 ]; then
  echo "gunicorn did not answer on port 80" >&2
  systemctl status it-ticket-system --no-pager || true
  journalctl -u it-ticket-system --no-pager -n 50 || true
  exit 1
fi
