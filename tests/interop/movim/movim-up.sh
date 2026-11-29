#!/usr/bin/env bash
# movim-up.sh -- inside the Movim container (Containerfile): PostgreSQL,
# php-fpm and caddy, then Movim's daemon in the foreground.
#   MOVIM_HTTP   the page's port on 127.0.0.1 (default 18088)
#   MOVIM_WS     the daemon's port (default 18080)
#   RIG_CA       the rig's CA certificate, trusted system-wide
#   OUT          logs (movim/, postgres.log, caddy.log)
#   XMPP_DOMAIN  the rig's domain (example.local), put at 127.0.0.1
set -euo pipefail
: "${OUT:?}"
http=${MOVIM_HTTP:-18088}
ws=${MOVIM_WS:-18080}
domain=${XMPP_DOMAIN:-example.local}
mkdir -p "$OUT"
exec 2>>"$OUT/up.log"
set -x
grep -q " $domain" /etc/hosts || echo "127.0.0.1 $domain conference.$domain upload.$domain proxy.$domain" >> /etc/hosts
if [ -n "${RIG_CA-}" ]; then
  cp "$RIG_CA" /etc/ca-certificates/trust-source/anchors/rig.crt
  update-ca-trust
fi
# PostgreSQL in /tmp, on a socket only.
pg=/tmp/pg
mkdir -p "$pg" /run/postgresql && chown postgres:postgres "$pg" /run/postgresql
sudo -u postgres initdb -D "$pg/data" -A trust >/dev/null
sudo -u postgres pg_ctl -D "$pg/data" -o "-c listen_addresses='' -c unix_socket_directories=/run/postgresql" \
  -l "$pg/postgres.log" start >/dev/null
for i in $(seq 50); do sudo -u postgres psql -h /run/postgresql -c 'select 1' >/dev/null 2>&1 && break; sleep 0.2; done
sudo -u postgres psql -h /run/postgresql -c "create user movim password 'movim'" >/dev/null
sudo -u postgres psql -h /run/postgresql -c "create database movim owner movim" >/dev/null

cd /srv/movim
cat > .env <<ENV
DB_DRIVER=pgsql
DB_HOST=/run/postgresql
DB_PORT=5432
DB_DATABASE=movim
DB_USERNAME=movim
DB_PASSWORD=movim
DAEMON_URL=http://localhost:$http/
DAEMON_PORT=$ws
DAEMON_INTERFACE=127.0.0.1
DAEMON_DEBUG=true
DAEMON_VERBOSE=true
ENV
mkdir -p "$OUT/log" && rm -rf log && ln -s "$OUT/log" log
chown -R http:http /srv/movim "$OUT/log"
sudo -u http COMPOSER_HOME=/tmp/composer composer movim:migrate >"$OUT/migrate.log" 2>&1

sed -i -e 's|^listen = .*|listen = /run/php-fpm/php-fpm.sock|' -e 's|^;listen.owner = .*|listen.owner = http|' \
  -e 's|^;listen.mode = .*|listen.mode = 0666|' /etc/php/php-fpm.d/www.conf
mkdir -p /run/php-fpm
php-fpm --daemonize --fpm-config /etc/php/php-fpm.conf
cat > /tmp/Caddyfile <<CADDY
{
	admin off
	auto_https off
}
http://localhost:$http {
	root * /srv/movim/public
	handle /ws/* {
		reverse_proxy 127.0.0.1:$ws
	}
	handle {
		php_fastcgi unix//run/php-fpm/php-fpm.sock
		file_server
	}
}
CADDY
caddy run --config /tmp/Caddyfile --adapter caddyfile >"$OUT/caddy.log" 2>&1 &
exec sudo -u http php daemon.php start >"$OUT/daemon.log" 2>&1
