# Deploy on EC2

The Flask app and PostgreSQL 15 run on **one EC2 instance**. gunicorn serves HTTP. PostgreSQL listens on `127.0.0.1` only. Port 5432 is not opened in the security group.

`deploy/userdata-web.sh` installs PostgreSQL, creates the `tickets` role and database, and sets up the app. `deploy/it-ticket-system.service` keeps gunicorn running and starts after `postgresql.service`.


## Before you launch

`deploy/userdata-web.sh` clones this repository:

```
REPO_URL="https://github.com/cs390f26/it-ticket-system-monolith.git"
```

That URL is already this repo. Change it only if the instance should clone a fork, then commit and push before you launch. The instance clones whatever is on GitHub at boot, so unpushed commits are not deployed.

Confirm the remote if a push fails:

```bash
git remote -v
```

Launch the instance in the learner lab default VPC. The app reaches PostgreSQL at `127.0.0.1`, on the same machine.


## What userdata-web.sh does

Cloud-init runs the script once, as root, on first boot. The steps are:

1. Read `POSTGRES_PASSWORD`. It must be set. The script does not contain the password.
2. Install `python3.12`, `git`, and PostgreSQL 15 (`postgresql15` and `postgresql15-server`) with `yum`. The client package supplies `libpq`, which psycopg loads.
3. Initialize the data directory. Set `listen_addresses = 'localhost'` and `password_encryption = 'scram-sha-256'`. `pg_hba.conf` allows the local socket via peer auth, and TCP from `127.0.0.1` with a SCRAM password. Other addresses have no allow rule.
4. Start PostgreSQL.
5. As the `postgres` operating-system user, create the `tickets` role with `CREATEDB` and the launch password, and create the `tickets` database owned by that role. The role can also connect to the `postgres` maintenance database, which the app uses when it needs to create a database.
6. Clone `REPO_URL` into `/home/ec2-user/it-ticket-system-monolith`.
7. Create a virtualenv and install `requirements.txt` plus this project (`pip install -e .`).
8. Give the whole app directory to `ec2-user`.
9. Write `/home/ec2-user/it-ticket-system-monolith/.env` with mode 600, owned by `ec2-user`. That file holds the PostgreSQL settings, including `POSTGRES_HOST=127.0.0.1` and `POSTGRES_PASSWORD`. It is not in git.
10. Retry `scripts/init_db.py` as `ec2-user`. The script creates the tables and loads `data/sample_data.json` when the database is empty.
11. Start `deploy/it-ticket-system.service`. gunicorn listens on port 80 with one worker and calls `tickets.app:launch()`. The unit reads the env file and does not contain the password.

`set -euo pipefail` at the top stops the script at the first failed command. A later step does not run after an earlier one fails.

The instance does not open port 5432. PostgreSQL is not reachable from another machine.


## Launch in the AWS console

Use an AWS Academy Learner Lab session that is started, with the console open in that session.

* Name the instance `IT ticket system`.
* AMI: **Amazon Linux 2023**. The script uses `yum`, `python3.12`, `postgresql15-server`, and the `ec2-user` account from that image.
* Instance type: `t3.micro`.
* Key pair: `vockey`, so you can SSH if something fails.
* Network settings: allow **SSH (port 22)** and **HTTP (port 80)**. The app listens on port 80. Leave HTTPS off unless you add a certificate. Do not open port 5432.
* Storage: keep the default volume.
* Advanced details, at the bottom: paste `deploy/userdata-web.sh` into **User data**. The first line must stay `#!/bin/bash`. Cloud-init runs user data as a shell script only when `#!` is the first line. On the next line, before `set -euo pipefail`, set the app password. Do not commit it, and do not put it in the script in git:

```bash
#!/bin/bash
export POSTGRES_PASSWORD='the-app-password-you-chose'
```

`POSTGRES_PASSWORD` is the `tickets` role. The script writes that password into a mode-600 `.env` on the instance.

Boot finishes before the script does. Wait a few minutes, then open `http://PUBLIC_IP/` in a browser. You should see the help desk without using SSH. `http://PUBLIC_IP/health` returns `{"status":"ok"}` when the app can query the database.

The public IP is on the instance details page. It changes if you stop and start the instance.


## If it does not come up

SSH in with `vockey` and read the script output:

```bash
sudo cat /var/log/cloud-init-output.log
```

Checks on the instance:

* `systemctl status postgresql` — PostgreSQL status
* `systemctl status it-ticket-system` — gunicorn status
* `curl -s http://localhost/health` — the app and the database
* `sudo journalctl -u it-ticket-system -f` — gunicorn logs
* `sudo systemctl restart it-ticket-system` — restart after a code or config change

PostgreSQL and gunicorn are on this instance. `POSTGRES_HOST` in `/home/ec2-user/it-ticket-system-monolith/.env` stays `127.0.0.1`.
