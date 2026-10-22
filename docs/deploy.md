# Deploy on EC2

The Flask app and MySQL 8 run on **two EC2 instances** in the same VPC. The web instance runs gunicorn. The database instance runs MySQL and accepts connections on its private IP. Port 3306 is open only to the web instance.

`deploy/userdata-db.sh` sets up MySQL. `deploy/userdata-web.sh` sets up the app. `deploy/it-ticket-system.service` keeps gunicorn running on the web instance.


## Before you launch

`deploy/userdata-web.sh` clones this repository:

```
REPO_URL="https://github.com/cs390f26/it-ticket-system-monolith.git"
```

That URL is already this repo. Change it only if the web instance should clone a fork, then commit and push before you launch. The instance clones whatever is on GitHub at boot, so unpushed commits are not deployed.

Confirm the remote if a push fails:

```bash
git remote -v
```

Launch both instances in the **same VPC** (the learner lab default VPC). The web instance reaches MySQL at the database instance's **private** IP, not its public IP.


## What userdata-db.sh does

Cloud-init runs the script once, as root, on first boot of the database instance. The steps are:

1. Install MySQL 8 from the MySQL community repo.
2. Bind MySQL to `0.0.0.0` so the private network interface accepts connections. The security group is what blocks the internet.
3. Read `MYSQL_APP_PASSWORD` and `MYSQL_ROOT_PASSWORD` from the environment. They must both be set, and they must be different. The script does not contain either password.
4. Create the `tickets` database, set the root password, and create the `tickets`@`%` user with the app password.

The database instance does not run the Flask app.

`set -euo pipefail` at the top stops the script at the first failed command. A later step does not run after an earlier one fails.


## What userdata-web.sh does

Cloud-init runs the script once, as root, on first boot of the web instance. The steps are:

1. Read `DB_HOST`, the database instance's private IP.
2. Install `python3.12` and `git` with `yum`.
3. Clone `REPO_URL` into `/home/ec2-user/it-ticket-system-monolith`.
4. Create a virtualenv and install `requirements.txt` plus this project (`pip install -e .`).
5. Give the whole app directory to `ec2-user`.
6. Write `/home/ec2-user/it-ticket-system-monolith/.env` with mode 600, owned by `ec2-user`. That file holds the MySQL settings, including `MYSQL_PASSWORD` taken from `MYSQL_APP_PASSWORD`. It is not in git.
7. Retry `scripts/init_db.py` as `ec2-user` with `MYSQL_HOST` set to `DB_HOST` and `MYSQL_PASSWORD` set from `MYSQL_APP_PASSWORD`. MySQL may still be starting. The script creates the tables and loads `data/sample_data.json` when the database is empty.
8. Start `deploy/it-ticket-system.service`. gunicorn listens on port 80 with one worker and calls `tickets.app:launch()`. The unit reads the env file and does not contain the password.


## Launch in the AWS console

Use an AWS Academy Learner Lab session that is started, with the console open in that session. Launch the **database instance first**.

### Database instance

* Name the instance `IT ticket system database`.
* AMI: **Amazon Linux 2023**.
* Instance type: `t3.micro`.
* Key pair: `vockey`, so you can SSH if something fails.
* Network settings: the same VPC as the web instance. Allow **SSH (port 22)** from anywhere 
* Then click 'Edit' next to network, scroll down, then click 'Add security group rule'
* The type is MySQL/aurora, port: 3306, only from the web instance's security group. Do not open 3306 to `0.0.0.0/0`.
* Storage: keep the default volume.
* Advanced details, at the bottom: paste `deploy/userdata-db.sh` into **User data**. Above the script, set two different passwords. Do not commit them, and do not put them in the script in git:

```bash
export MYSQL_ROOT_PASSWORD='the-root-password-you-chose'
export MYSQL_APP_PASSWORD='the-app-password-you-chose'
```

`MYSQL_APP_PASSWORD` is the `tickets` user. `MYSQL_ROOT_PASSWORD` is MySQL root. The web instance must use the same app password.
* Make sure to get the private IP for the Web Instance's 'User data'

Launch it. On the instance details page, copy the **private** IPv4 address.

### Web instance

* Name the instance `IT ticket system web`.
* AMI: **Amazon Linux 2023**. The script uses `yum`, `python3.12`, and the `ec2-user` account from that image.
* Instance type: `t3.micro`.
* Key pair: `vockey`.
* Network settings: the same VPC. Allow **SSH (port 22)** and **HTTP (port 80)**. The app listens on port 80. Leave HTTPS off unless you add a certificate.
* Storage: keep the default volume.
* Advanced details: paste `deploy/userdata-web.sh` into **User data**. Above the script, set the database private IP and the same app password you used on the database instance:

```bash
export DB_HOST="10.0.1.25"
export MYSQL_APP_PASSWORD='the-app-password-you-chose'
```

`10.0.1.25` is an example private IP. Use the address you copied. The script writes that password into a mode-600 `.env` on the instance. Do not commit the password.

Boot finishes before the scripts do. Wait a few minutes, then open `http://WEB_PUBLIC_IP/` in a browser. You should see the help desk without using SSH. `http://WEB_PUBLIC_IP/health` returns `{"status":"ok"}` when the app can query the database.

The public IP is on the web instance details page. It changes if you stop and start the instance. The private IP of the database instance can change too. If it does, update `MYSQL_HOST` in `/home/ec2-user/it-ticket-system-monolith/.env` and restart gunicorn.


## If it does not come up

SSH in with `vockey` and read the script output on the instance that failed:

```bash
sudo cat /var/log/cloud-init-output.log
```

Checks on the **web** instance:

* `systemctl status it-ticket-system` — gunicorn status
* `curl -s http://localhost/health` — the app and the database
* `sudo journalctl -u it-ticket-system -f` — gunicorn logs
* `sudo systemctl restart it-ticket-system` — restart after a code or config change

On the **database** instance, `systemctl status mysqld` shows whether MySQL is running.
