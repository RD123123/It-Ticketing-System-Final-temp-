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

# Change this if the instance should clone a fork, and push that change before launch.
REPO_URL="https://github.com/cs390f26/it-ticket-system-monolith.git"

APP_DIR=/home/ec2-user/it-ticket-system-monolith
PG_DATA=/var/lib/pgsql/data

# Amazon Linux 2023. python3.12 is the version this app requires.
# postgresql15-server provides the database. postgresql15 provides psql and libpq,
# which psycopg loads from the system.
yum install -y python3.12 git postgresql15 postgresql15-server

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

systemctl enable --now postgresql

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

cp deploy/it-ticket-system.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now it-ticket-system.service
