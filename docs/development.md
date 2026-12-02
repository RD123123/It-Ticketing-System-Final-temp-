# Development

## Setup

From the repo root (Python 3.12 or newer):

```bash
python3 -m venv .venv          # create a private Python environment in .venv/
source .venv/bin/activate      # use it in this terminal (run again in each new terminal)
pip install -r requirements.txt
pip install -e .               # install this project as the "tickets" package; -e picks up code edits without reinstalling
```

## Create the database

Install PostgreSQL 15 and start it. On macOS with Homebrew:

```bash
brew install postgresql@15
brew services start postgresql@15
```

Create the app user. The app connects over TCP to `127.0.0.1`. The role needs `CREATEDB` so the app can create the database on first use, and it needs to connect to the `postgres` maintenance database to do that.

Set `POSTGRES_PASSWORD` in a `.env` file at the repo root. Do not commit that file. Use a password with no spaces or quotes. The other lines are optional; these are the defaults the app uses when they are omitted:

```
POSTGRES_HOST=127.0.0.1
POSTGRES_PORT=5432
POSTGRES_USER=tickets
POSTGRES_PASSWORD=your-password
POSTGRES_DATABASE=tickets
```

`your-password` above is a placeholder. Put the password you chose in `.env`, not in this doc. Then create the PostgreSQL role with that same value. From the repo root:

```bash
bash scripts/create_tickets_role.sh
```

The script connects through the local socket as your macOS user, the Homebrew superuser. It creates the `tickets` role with `LOGIN` and `CREATEDB`, or updates the password and `CREATEDB` when the role is already there, and grants that role connect rights on the `postgres` database. It looks for `psql` on `PATH`, then under Homebrew's `postgresql@15` prefix. Running it again is safe. It does not print the password.

If a database named `tickets` already exists and some other role owns it, the script stops and prints that owner's name. PostgreSQL 15 only lets the database owner create tables in `public`. On a clean machine the database does not exist yet; `scripts/init_db.py` creates it as `tickets`.

The server must accept password logins from `127.0.0.1`. Homebrew's `pg_hba.conf` often already does. If a connection is rejected, set the host rules for `127.0.0.1/32` and `::1/128` to `scram-sha-256` and reload PostgreSQL (`brew services restart postgresql@15`).

The app and `scripts/init_db.py` load `.env` on their own. A `POSTGRES_PASSWORD` that is already set in the environment wins over the file, so you do not need to export it again. psycopg loads the `libpq` library that comes with this PostgreSQL install. Homebrew keeps that library inside the formula prefix. If importing psycopg reports that `libpq` was not found, point the dynamic linker at it for the shell you use to run the app and the tests:

```bash
export DYLD_LIBRARY_PATH="/opt/homebrew/opt/postgresql@15/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
```

Then:

```bash
python scripts/init_db.py
```

This creates the `tickets` database if needed, creates the `tickets` and `notes` tables, and loads the sample tickets from `data/sample_data.json`. Running it again is safe: it never removes tickets that are already saved.

The app also does this on startup, so this step is optional locally. On EC2, the instance runs it against PostgreSQL on `127.0.0.1` during setup.

### Reset the data

To throw away every saved ticket and go back to just the sample data, stop the server (Ctrl+C) and run:

```bash
python scripts/init_db.py --reset
```

`--reset` drops the `notes` and `tickets` tables and builds them again from the sample data.

## Run the server

```bash
python -m tickets.app
```

Open http://127.0.0.1:5000. Set `PORT` to use a different port, for example `PORT=5001 python -m tickets.app`.

On macOS, AirPlay Receiver also listens on port 5000 and answers with "403 Access denied". If you see that page, either turn off AirPlay Receiver (System Settings → General → AirDrop & Handoff) or use `PORT=5001`.

On your own machine, tickets are stored in a local PostgreSQL server. `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_USER`, `POSTGRES_PASSWORD`, and `POSTGRES_DATABASE` set that server (defaults `127.0.0.1`, `5432`, user `tickets`, database `tickets`). Set `POSTGRES_PASSWORD` in `.env`. There is no default password. On startup the app creates the tables if needed and, when the database is empty, seeds it from `TICKETS_DATA_FILE` (default `data/sample_data.json`). A restart keeps saved tickets. `/health` checks that the database can be queried.

In production, `POSTGRES_HOST` is `127.0.0.1` on the same EC2 instance as gunicorn. See [Deploy on EC2](deploy.md).

Set `TICKETS_SHOW_ADS=0` to hide the just-for-fun ad slot.

To serve it with one gunicorn worker, the same process model as the web instance:

```bash
gunicorn --workers 1 --bind 0.0.0.0:8000 "tickets.app:launch()"
```

`gunicorn` is the production web server. `--workers 1` runs a single process, `--bind 0.0.0.0:8000` listens on port 8000 on every network address, and `"tickets.app:launch()"` tells it to call `launch()` in `src/tickets/app.py` to build the Flask app. Open http://127.0.0.1:8000.

## Run the tests

Tests use the same PostgreSQL server and `POSTGRES_*` settings as the app. Each test creates its own database and drops it when the test ends. The role needs `CREATEDB` for that.

```bash
pytest
```

To also see how much of the code the tests cover (the same check GitHub Actions runs on every push):

```bash
pytest --cov=tickets --cov=db --cov-report=term-missing --cov-fail-under=90
```

`--cov-report=term-missing` lists the line numbers no test runs, and `--cov-fail-under=90` fails if coverage is below 90%.

## Layout

- `src/tickets/app.py`: Flask routes. Page routes (`/`, `/submit`, `/queue`, `/ticket?id=`) render templates; API routes (`/tickets`, `/tickets/<id>`, `/tickets/<id>/notes`, `/health`) return JSON matching `it-ticket-system-specs/openapi.yaml`.
- `src/tickets/tickets.py`: `TicketApp`, all ticket rules and validation.
- `src/tickets/templates/`: Jinja pages. Each extends `base.html`.
- `src/tickets/static/`: `styles.css` and `app.js` (shared fetch and formatting helpers).
- `src/db.py`: PostgreSQL schema, connection, and queries.
- `scripts/create_tickets_role.sh`: creates or updates the local `tickets` PostgreSQL role from `.env`.
- `scripts/init_db.py`: creates the tables and loads the sample data (`--reset` starts over).

## API quick check

```bash
curl 127.0.0.1:5000/tickets
curl "127.0.0.1:5000/tickets?status=Open&priority=High"
curl 127.0.0.1:5000/tickets/HD-1042
curl -X POST 127.0.0.1:5000/tickets -H "Content-Type: application/json" \
  -d '{"requesterName":"Sam","requesterEmail":"sam@college.edu","category":"Other","title":"Test","description":"Testing"}'
curl -X PATCH 127.0.0.1:5000/tickets/HD-1042 -H "Content-Type: application/json" -d '{"status":"In progress"}'
curl -X POST 127.0.0.1:5000/tickets/HD-1042/notes -H "Content-Type: application/json" -d '{"body":"Checked the access point."}'
```
