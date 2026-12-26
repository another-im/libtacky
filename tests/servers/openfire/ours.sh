# ours.sh -- sourced by with_openfire.sh when OPENFIRE_IMAGE names an
# anotherim-server Openfire image (its `make image SERVER=openfire`): what
# that image wants in place of the plain rig's build. The image is run as it
# is, nothing of it built, tagged or changed.
#
# Its settings are its own openfire.properties, as a deployment has them (an
# offline store, the archive's patches, the proof of work, guests), with the
# rig's few lines put after them (ours_props); its Setup.java writes them
# into the database before the start. It keeps everything in PostgreSQL,
# which runs beside it on a tmpfs, and Openfire joins that container's
# network namespace, where the ports are published. Its two containers and
# their volumes go with the rig.

OURS_POSTGRES="${OPENFIRE_POSTGRES_IMAGE:-docker.io/library/postgres@sha256:97fb53376be3e4fb1a8a61421daa69dcc3bf2fa39bda3259f5245f9a455af1a9}"

# The image's settings, the rig's on top: the last line of a name wins, and
# [muc], the file's last part, stays last.
ours_props() {
  local out="$1"
  "$CTR" run --rm --entrypoint cat "$OPENFIRE_IMAGE" /opt/setup/openfire.properties > "$out.image"
  sed '/^\[muc\]/,$d' "$out.image" > "$out"
  cat >> "$out" <<PROPS

#### The rig's (tests/servers/openfire/ours.sh)
# federation as the image has it, unless a peer rig is named
$([ -z "${XMPP_S2S_PEERS-}" ] || echo "$S2S_PROPS")
# any component domain, with _lib.sh's secret
xmpp.component.permission = blacklist
xmpp.component.defaultSecret = ${XMPP_COMPONENT_SECRET}
# the server's admins (XEP-0157), as on the other rigs
admin.authorizedJIDs = admin@${DOMAIN},romeo@${DOMAIN},stka@${DOMAIN}
# 100 MiB in the image; the suites' over-the-limit files are 11 MiB
plugin.httpfileupload.maxFileSize = 10485760
# only the admin makes nodes at pubsub.<domain> in the image: here anybody,
# as on the other rigs (communities, the stickers' catalogue)
xmpp.pubsub.create.anyone = true
log.debug.enabled = ${OPENFIRE_DEBUG:-false}
PROPS
  if [ -n "${XMPP_OFFLINE-}" ]; then
    printf 'xmpp.offline.type = %s\nxmpp.offline.quota = %s\n' "$OFFLINE_TYPE" "$OFFLINE_QUOTA" >> "$out"
  fi
  echo >> "$out"
  sed -n '/^\[muc\]/,$p' "$out.image" >> "$out"
  chmod 644 "$out"
}

ours_cleanup() {
  "$CTR" rm -f -v "$CONTAINER_NAME" >/dev/null 2>&1 || true
  lib_cleanup "${CONTAINER_NAME}-db" "$TEST_DIR" "$DISPLAY_NAME"
}

ours_start() {
  local conf="${TEST_DIR}/conf"
  ours_props "$conf/openfire.properties"
  cat "${TEST_DIR}/certs/${DOMAIN}.crt" "${TEST_DIR}/certs/ca.crt" "${TEST_DIR}/certs/${DOMAIN}.key" > "$conf/server.pem"
  # with_bot.sh and the accounts below call it as the plain image's.
  printf '#!/bin/sh\nexec openfirectl register "$1" "$3"\n' > "$conf/of-register"
  chmod 644 "$conf/server.pem"; chmod 755 "$conf/of-register"

  "$CTR" run -d --name "${CONTAINER_NAME}-db" \
    ${S2S_NET[@]+"${S2S_NET[@]}"} ${S2S_PUBLISH[@]+"${S2S_PUBLISH[@]}"} \
    -p "127.0.0.1:${PORT_HOST}:5222" \
    -p "127.0.0.1:${HTTP_PORT_HOST}:5445" \
    -p "127.0.0.1:${UPLOAD_PORT_HOST}:5443" \
    -p "127.0.0.1:${COMPONENT_PORT_HOST}:5347" \
    -p "127.0.0.1:${ADMIN_PORT_HOST}:9091" \
    --tmpfs /var/lib/postgresql/data --memory 600m \
    -e POSTGRES_USER=openfire -e POSTGRES_DB=openfire -e POSTGRES_PASSWORD=rig \
    "$OURS_POSTGRES" -c fsync=off -c listen_addresses=127.0.0.1 >/dev/null

  # Secrets of a throwaway server. The proof of work is one digit, as on the
  # ejabberd rig; every account of the suites comes from one address.
  "$CTR" run -d --name "$CONTAINER_NAME" --network "container:${CONTAINER_NAME}-db" --memory 1400m \
    -v "$conf/server.pem:/certs/server.pem:ro" \
    -v "$conf/openfire.properties:/rig/openfire.properties:ro" \
    -v "$conf/of-register:/usr/local/bin/of-register:ro" \
    -e JAVA_TOOL_OPTIONS=-Dsetup.properties=/rig/openfire.properties \
    -e XMPP_DOMAIN="$DOMAIN" -e TURN_IP=127.0.0.1 \
    -e POW_DIFFICULTY=1 -e REGISTRATION_TIMEOUT=infinity -e ANONYMOUS_POW="$XMPP_ANON_POW" \
    -e UPLOAD_URL="https://127.0.0.1:${UPLOAD_PORT_HOST}/httpfileupload/" \
    -e SQL_HOST=127.0.0.1 -e SQL_PORT=5432 -e SQL_DATABASE=openfire -e SQL_USER=openfire \
    -e SQL_PASSWORD=rig -e SQL_POOL=10 -e SQL_SSL=0 -e HEAP=512m \
    -e MUX=1 -e TACKYGRAM=0 -e DELTAGRAM=0 \
    -e ADMIN_PASSWORD=rigadmin -e API_SECRET="$RESTAPI_SECRET" -e PROPERTY_KEY=rigpropertykey \
    -e TURN_SECRET=rigturn -e PUSH_SECRET="$XMPP_COMPONENT_SECRET" -e MUX_SECRET="$XMPP_COMPONENT_SECRET" \
    "$OPENFIRE_IMAGE" >/dev/null
  # The image keeps its admin port on the container's loopback, where a
  # published port does not reach: 9091 passes on to it, for this rig alone.
  "$CTR" exec -d "$CONTAINER_NAME" perl -MIO::Socket::INET -e '
    $SIG{CHLD} = "IGNORE";
    my $l = IO::Socket::INET->new(LocalPort => 9091, Listen => 16, ReuseAddr => 1) or die;
    while (1) {
      my $c = $l->accept or next;
      next if fork;
      my $s = IO::Socket::INET->new(PeerAddr => "127.0.0.1:9090") or exit;
      my ($from, $to) = fork ? ($c, $s) : ($s, $c);
      while (sysread($from, my $b, 65536)) { syswrite($to, $b) }
      shutdown($to, 1); exit;
    }'
}
