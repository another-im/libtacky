# Openfire for libtacky's integration rig (tests/servers/with_openfire.sh).
#
# Openfire 5.1.2 from its release tarball (Ignite Realtime publish no
# server image of their own), on Temurin 21, with the plugins the suites
# need: monitoring (XEP-0313 MAM, one-to-one and rooms), httpfileupload
# (XEP-0363), pushnotification (XEP-0357) and restAPI (accounts, headless).
# Every download is pinned by its SHA-256.
#
# The first start's setup runs here, once, by Openfire's own autosetup
# (openfire.xml's <autosetup>: domain, embedded database, admin): the image
# holds a configured server with its plugins unpacked and their tables
# made, and a rig's container starts as an ordinary restart of it.
# of-entrypoint writes the rig's own properties (ports, secrets) into the
# database first (OfProps).

FROM docker.io/library/eclipse-temurin:21-jdk@sha256:0b84a658e0d745af944a4e4d40454bac2b2fba5252cf0f2990573a8aa0cb83e1 AS build

ARG OF_VERSION=5.1.2
ARG OF_SHA256=0f45006e319fb36bf869ef9ca3a3bef930a1bd683a792883b0b0b4c9a3974680
WORKDIR /opt
RUN curl -fsSL -o of.tar.gz \
      "https://github.com/igniterealtime/Openfire/releases/download/v${OF_VERSION}/openfire_$(echo ${OF_VERSION} | tr . _).tar.gz" \
 && echo "${OF_SHA256}  of.tar.gz" | sha256sum -c - \
 && tar xzf of.tar.gz && rm of.tar.gz

WORKDIR /opt/openfire/plugins
RUN set -e; \
    fetch() { curl -fsSL -o "$1" "$2"; echo "$3  $1" | sha256sum -c -; }; \
    fetch monitoring.jar https://github.com/igniterealtime/openfire-monitoring-plugin/releases/download/v2.8.0/monitoring.jar \
      ed7d17743df7e034da3304e769164a0dd8b4c89f0a44b76d0008d6bac2c94ab1; \
    fetch httpfileupload.jar https://github.com/igniterealtime/openfire-httpFileUpload-plugin/releases/download/v1.5.0/httpfileupload.jar \
      07ff01a5480c32caca6a51d1c1501c56921b7c52c446f201c603ce79499ae1d8; \
    fetch pushnotification.jar https://github.com/igniterealtime/openfire-pushnotification-plugin/releases/download/v1.1.1/pushnotification.jar \
      4581ce24bbaa76eeaad7b19aed670be28e56ef1f296d01807f498919476ff02a; \
    fetch restAPI.jar https://github.com/igniterealtime/openfire-restAPI-plugin/releases/download/v1.12.0/restAPI.jar \
      a1cd5b71437e5d6cd0bbf6a298537baa78f19a50f2104f4c1bb94595a350ccf6

COPY OfProps.java /opt/ofprops/
RUN javac -d /opt/ofprops /opt/ofprops/OfProps.java

# The setup: autosetup on the first start, then a clean stop once every
# plugin is loaded (their database tables are made as they load).
WORKDIR /opt/openfire
RUN cat > conf/openfire.xml <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<jive>
  <adminConsole>
    <port>9090</port>
    <securePort>-1</securePort>
  </adminConsole>
  <locale>en</locale>
  <connectionProvider>
    <className>org.jivesoftware.database.EmbeddedConnectionProvider</className>
  </connectionProvider>
  <autosetup>
    <run>true</run>
    <locale>en</locale>
    <xmpp>
      <domain>example.local</domain>
      <fqdn>example.local</fqdn>
      <auth><anonymous>false</anonymous></auth>
      <socket><ssl><active>false</active></ssl></socket>
    </xmpp>
    <database><mode>embedded</mode></database>
    <admin>
      <email>admin@example.local</email>
      <password>tacky-rig-admin</password>
    </admin>
  </autosetup>
</jive>
XML
RUN set -e; \
    sh bin/openfire.sh > /tmp/setup.log 2>&1 & pid=$!; \
    i=0; until grep -q 'Finished processing all plugins' logs/openfire.log 2>/dev/null; do \
      i=$((i + 1)); \
      if [ "$i" -ge 180 ] || ! kill -0 "$pid" 2>/dev/null; then \
        cat /tmp/setup.log logs/openfire.log 2>/dev/null; exit 1; fi; \
      sleep 1; \
    done; \
    sleep 5; kill -TERM "$pid"; wait "$pid" || true; \
    ls plugins; grep -E 'ERROR|WARN' logs/openfire.log | head -40 || true; \
    rm -rf logs/*

FROM docker.io/library/eclipse-temurin:21-jre@sha256:6e994f194cdbcb1372486c2210c7e6381a9b2ad7a813ba96cd7f2c9abec799e9
COPY --from=build /opt/openfire /opt/openfire
COPY --from=build /opt/ofprops /opt/ofprops
COPY of-entrypoint of-register /usr/local/bin/
EXPOSE 5222
ENTRYPOINT ["/usr/local/bin/of-entrypoint"]
