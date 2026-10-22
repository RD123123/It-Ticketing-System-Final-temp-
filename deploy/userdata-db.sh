#!/bin/bash
# Paste this file into the database instance User data field. Cloud-init runs
# it once as root on first boot. Output is written to /var/log/cloud-init-output.log.

# Stop on the first failed command, unset variable, or failed command in a pipeline.
set -euo pipefail

# Passwords are injected at launch. They are not stored in this file.
# MYSQL_APP_PASSWORD is the tickets user. MYSQL_ROOT_PASSWORD is MySQL root.
# Use two different values. The web instance must get the same app password.
if [ -z "${MYSQL_APP_PASSWORD:-}" ]; then
  echo "MYSQL_APP_PASSWORD is required (tickets user password)" >&2
  exit 1
fi
if [ -z "${MYSQL_ROOT_PASSWORD:-}" ]; then
  echo "MYSQL_ROOT_PASSWORD is required (MySQL root password)" >&2
  exit 1
fi
if [ "$MYSQL_APP_PASSWORD" = "$MYSQL_ROOT_PASSWORD" ]; then
  echo "MYSQL_ROOT_PASSWORD must be different from MYSQL_APP_PASSWORD" >&2
  exit 1
fi

# MySQL 8 is not in the Amazon Linux 2023 default repos.
rpm --import https://repo.mysql.com/RPM-GPG-KEY-mysql-2023
rpm --import https://repo.mysql.com/RPM-GPG-KEY-mysql-2025 || true
yum install -y https://dev.mysql.com/get/mysql80-community-release-el9-1.noarch.rpm
yum install -y mysql-community-server

# Listen on the private network interface. The security group allows port 3306
# only from the web instance.
mkdir -p /etc/my.cnf.d
cat > /etc/my.cnf.d/tickets.cnf <<'EOF'
[mysqld]
bind-address = 0.0.0.0
mysqlx = 0
EOF

systemctl stop mysqld || true
rm -rf /var/lib/mysql
mkdir -p /var/lib/mysql
chown mysql:mysql /var/lib/mysql
chmod 750 /var/lib/mysql
mysqld --initialize-insecure --user=mysql
systemctl enable --now mysqld

for _ in $(seq 1 30); do
  if mysqladmin --user=root ping --silent; then
    break
  fi
  sleep 2
done
mysqladmin --user=root ping --silent

# '%' matches the web instance. Its private IP is not a fixed MySQL account host.
# Escape single quotes so the password is a SQL string, not SQL of its own.
root_sql_password=$(printf '%s' "$MYSQL_ROOT_PASSWORD" | sed "s/'/''/g")
app_sql_password=$(printf '%s' "$MYSQL_APP_PASSWORD" | sed "s/'/''/g")
mysql --user=root <<SQL
ALTER USER 'root'@'localhost' IDENTIFIED BY '${root_sql_password}';
CREATE DATABASE IF NOT EXISTS tickets CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER IF NOT EXISTS 'tickets'@'%' IDENTIFIED BY '${app_sql_password}';
GRANT ALL PRIVILEGES ON tickets.* TO 'tickets'@'%';
GRANT CREATE ON *.* TO 'tickets'@'%';
FLUSH PRIVILEGES;
SQL
