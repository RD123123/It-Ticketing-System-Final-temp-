#!/bin/bash
# Create or update the local PostgreSQL role the app uses.
# Run from the repo root: bash scripts/create_tickets_role.sh
# Reads POSTGRES_PASSWORD from the repo-root .env. Does not print it.

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
ENV_FILE="$ROOT/.env"

if [ ! -f "$ENV_FILE" ]; then
  echo "Missing ${ENV_FILE}. Set POSTGRES_PASSWORD there." >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a

if [ -z "${POSTGRES_PASSWORD:-}" ]; then
  echo "POSTGRES_PASSWORD is empty in ${ENV_FILE}." >&2
  exit 1
fi

if command -v psql >/dev/null 2>&1; then
  PSQL=psql
elif [ -x /opt/homebrew/opt/postgresql@15/bin/psql ]; then
  PSQL=/opt/homebrew/opt/postgresql@15/bin/psql
elif [ -x /usr/local/opt/postgresql@15/bin/psql ]; then
  PSQL=/usr/local/opt/postgresql@15/bin/psql
else
  echo "psql not found. Install PostgreSQL 15." >&2
  exit 1
fi

# Local socket, as the macOS user (the Homebrew superuser). The tickets role
# cannot create itself.
owner=$("$PSQL" -d postgres -tA -c "SELECT pg_get_userbyid(datdba) FROM pg_database WHERE datname = 'tickets'")
if [ -n "$owner" ] && [ "$owner" != "tickets" ]; then
  echo "Database tickets is owned by ${owner}." >&2
  echo "The tickets role cannot create tables in public until it owns that database." >&2
  exit 1
fi

exists=$("$PSQL" -d postgres -tA -c "SELECT 1 FROM pg_roles WHERE rolname = 'tickets'")
if [ "$exists" = "1" ]; then
  statement="ALTER ROLE tickets WITH LOGIN PASSWORD :'role_password' CREATEDB;"
else
  statement="CREATE ROLE tickets LOGIN PASSWORD :'role_password' CREATEDB;"
fi

"$PSQL" -d postgres -v ON_ERROR_STOP=1 -v role_password="$POSTGRES_PASSWORD" <<SQL
$statement
GRANT CONNECT ON DATABASE postgres TO tickets;
SQL

echo "Role tickets is ready."
