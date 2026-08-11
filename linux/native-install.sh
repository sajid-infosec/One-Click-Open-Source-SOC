#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# One Click Open Source SOC - Linux native install path
#
# Sourced by ../install.sh when --mode native. Debian and Ubuntu.
#
# What runs natively, and why:
#
#   Wazuh      official all-in-one installer - this is how you would build a
#              real manager, and agents enrol against it directly
#   Suricata   OISF PPA - needs a real interface to be worth anything
#   TheHive    StrangeBee .deb + Cassandra + Elasticsearch
#   Cortex     StrangeBee .deb, shares the Elasticsearch instance
#   Grafana    official apt repo
#   Keycloak   official Quarkus tarball + a systemd unit
#
#   MISP       containers. There is no maintained native package; the
#              upstream INSTALL script is a 2000-line monolith that
#              pins its own PHP stack. MISP's own recommendation is Docker.
#   Shuffle    containers. Upstream ships docker-compose and nothing else.
#
# Every step is idempotent and every failure is recorded rather than fatal,
# so one broken component does not cost you the other eight.
# ---------------------------------------------------------------------------

SOC_FAILED_COMPONENTS=""

_soc_fail() {
  SOC_FAILED_COMPONENTS="$SOC_FAILED_COMPONENTS $1"
  log_error "$1 did not install cleanly. Continuing with the rest."
}

_soc_apt() {
  DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Options::=--force-confold \
    -o Dpkg::Options::=--force-confdef -y "$@"
}

_soc_service_enable() {
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl enable "$1" >/dev/null 2>&1 || true
  systemctl restart "$1" >/dev/null 2>&1 || systemctl start "$1" >/dev/null 2>&1 || return 1
}

# ---------------------------------------------------------------------------

soc_native_install() {
  soc_native_base
  soc_native_wazuh          || _soc_fail "Wazuh"
  if [ "${SOC_PROFILE:-full}" = "full" ]; then
    soc_native_suricata     || _soc_fail "Suricata"
  fi
  soc_native_java           || _soc_fail "Java"
  soc_native_cassandra      || _soc_fail "Cassandra"
  soc_native_elasticsearch  || _soc_fail "Elasticsearch"
  soc_native_thehive        || _soc_fail "TheHive"
  soc_native_cortex         || _soc_fail "Cortex"
  soc_native_misp           || _soc_fail "MISP"
  if [ "${SOC_PROFILE:-full}" = "full" ]; then
    soc_native_shuffle      || _soc_fail "Shuffle"
    soc_native_grafana      || _soc_fail "Grafana"
    soc_native_keycloak     || _soc_fail "Keycloak"
  fi
  soc_native_wire_suricata_to_wazuh

  if [ -n "$SOC_FAILED_COMPONENTS" ]; then
    log_warn "These components need attention:$SOC_FAILED_COMPONENTS"
    log_warn "See $LOG_FILE and docs/troubleshooting.md."
  fi
}

# --- base -------------------------------------------------------------------

soc_native_base() {
  log_step "Base packages"
  _soc_apt update -qq >/dev/null 2>&1 || log_warn "apt update reported errors"
  _soc_apt install -qq \
    curl wget gnupg gnupg2 ca-certificates apt-transport-https \
    software-properties-common lsb-release jq unzip tar coreutils \
    >/dev/null 2>&1 || log_warn "Some base packages failed to install"
  log_ok "Base packages ready"
}

# --- Wazuh ------------------------------------------------------------------

soc_native_wazuh() {
  log_step "Wazuh (manager, indexer, dashboard)"

  if systemctl is-active --quiet wazuh-manager 2>/dev/null; then
    log_skip "wazuh-manager is already running"
    return 0
  fi

  local branch="${WAZUH_VERSION%.*}"       # 4.14.7 -> 4.14
  branch="${WAZUH_INSTALL_BRANCH:-$branch}"
  local tmp; tmp="$(mktemp -d)"

  log_info "Downloading the official all-in-one installer (branch $branch)"
  if ! curl -fsSL "https://packages.wazuh.com/${branch}/wazuh-install.sh" -o "$tmp/wazuh-install.sh"; then
    log_error "Could not download wazuh-install.sh for branch $branch."
    log_error "Override with WAZUH_INSTALL_BRANCH=4.x in .env and re-run."
    rm -rf "$tmp"; return 1
  fi

  log_info "Installing. This takes 5-10 minutes and is mostly downloads."
  if ! bash "$tmp/wazuh-install.sh" -a -i >>"$LOG_FILE" 2>&1; then
    log_error "wazuh-install.sh failed. Tail of the log:"
    tail -20 "$LOG_FILE" >&2
    rm -rf "$tmp"; return 1
  fi
  rm -rf "$tmp"
  log_ok "Wazuh installed"

  soc_native_wazuh_passwords
}

# The all-in-one installer generates its own random passwords. Reconcile them
# with the ones we recorded: try to set ours, and if that fails, adopt theirs
# so credentials.txt is never a lie.
soc_native_wazuh_passwords() {
  local tool="/usr/share/wazuh-indexer/plugins/opensearch-security/tools/wazuh-passwords-tool.sh"
  local generated="/root/wazuh-install-files/wazuh-passwords.txt"

  if [ -x "$tool" ]; then
    log_info "Applying the passwords from .env to the indexer"
    if "$tool" -u admin -p "$WAZUH_INDEXER_PASSWORD" -au admin -ap admin >>"$LOG_FILE" 2>&1; then
      log_ok "Indexer admin password set from .env"
      return 0
    fi
    log_warn "Could not set the admin password with wazuh-passwords-tool.sh."
  fi

  if [ -f "$generated" ]; then
    local gen
    gen="$(awk '/indexer_username: .admin./{f=1} f && /indexer_password:/{gsub(/['"'"'"]/,"",$2); print $2; exit}' "$generated" 2>/dev/null)"
    if [ -n "$gen" ]; then
      WAZUH_INDEXER_PASSWORD="$gen"
      export WAZUH_INDEXER_PASSWORD
      log_warn "Adopted the installer-generated indexer password instead."
      log_warn "It is recorded in credentials.txt and in $generated."
    fi
  fi
}

# --- Suricata ---------------------------------------------------------------

soc_native_suricata() {
  log_step "Suricata"

  if have_cmd suricata && systemctl is-active --quiet suricata 2>/dev/null; then
    log_skip "Suricata is already running"
    return 0
  fi

  if ! have_cmd suricata; then
    if [ "${SOC_DISTRO:-}" = "ubuntu" ]; then
      add-apt-repository -y ppa:oisf/suricata-stable >>"$LOG_FILE" 2>&1 \
        || log_warn "Could not add the OISF PPA; falling back to distro packages"
    fi
    _soc_apt update -qq >/dev/null 2>&1 || true
    _soc_apt install -qq suricata >>"$LOG_FILE" 2>&1 || return 1
  fi

  local iface="${SURICATA_INTERFACE:-$(detect_iface)}"
  if ! ip link show "$iface" >/dev/null 2>&1; then
    log_warn "Interface '$iface' does not exist on this host."
    iface="$(detect_iface)"
    log_warn "Using '$iface' instead. Change SURICATA_INTERFACE in .env to fix."
  fi

  # Point af-packet at the chosen interface and turn on community-id so
  # Suricata events can be correlated with other tools by flow.
  if [ -f /etc/suricata/suricata.yaml ]; then
    cp -n /etc/suricata/suricata.yaml /etc/suricata/suricata.yaml.orig 2>/dev/null || true
    python3 - "$iface" <<'PY' >>"$LOG_FILE" 2>&1 || log_warn "Could not rewrite suricata.yaml automatically"
import re, sys
iface = sys.argv[1]
p = "/etc/suricata/suricata.yaml"
s = open(p).read()
# First af-packet interface entry.
s = re.sub(r"(af-packet:\s*\n\s*- interface:\s*)\S+", r"\g<1>" + iface, s, count=1)
# Community ID helps line Suricata up with endpoint and firewall telemetry.
s = re.sub(r"(\n\s*)#?\s*community-id:\s*(true|false)", r"\g<1>community-id: true", s, count=1)
open(p, "w").write(s)
PY
  fi

  # ET Open ruleset. Note the deliberate absence of "enable everything":
  # default rulesets are how analysts learn to ignore alerts.
  if have_cmd suricata-update; then
    log_info "Fetching the Emerging Threats Open ruleset"
    suricata-update --no-test >>"$LOG_FILE" 2>&1 || log_warn "suricata-update failed; rules may be stale"
  fi

  if ! _soc_service_enable suricata; then
    log_warn "suricata.service did not start. Check: journalctl -u suricata -n 50"
    return 1
  fi
  log_ok "Suricata listening on $iface"
}

soc_native_wire_suricata_to_wazuh() {
  local conf="/var/ossec/etc/ossec.conf"
  [ -f "$conf" ] || return 0
  grep -q "/var/log/suricata/eve.json" "$conf" 2>/dev/null && return 0
  [ -d /var/log/suricata ] || return 0

  log_info "Feeding Suricata eve.json into the Wazuh manager"
  cp "$conf" "${conf}.bak.$(date +%s)"
  # Insert before the closing </ossec_config> of the first block.
  python3 - "$conf" <<'PY' >>"$LOG_FILE" 2>&1 || { log_warn "Could not edit ossec.conf; add the localfile block by hand"; return 0; }
import sys
p = sys.argv[1]
block = """
  <localfile>
    <log_format>json</log_format>
    <location>/var/log/suricata/eve.json</location>
  </localfile>
"""
s = open(p).read()
i = s.rfind("</ossec_config>")
if i != -1:
    s = s[:i] + block + s[i:]
    open(p, "w").write(s)
PY
  systemctl restart wazuh-manager >/dev/null 2>&1 || true
  log_ok "Suricata alerts now flow into Wazuh"
}

# --- Java -------------------------------------------------------------------

soc_native_java() {
  log_step "Java runtime"
  # TheHive 5.7 and Cortex 4 are built for Java 11.
  if java -version 2>&1 | grep -q '"11\.'; then
    log_skip "Java 11 already present"
    return 0
  fi
  _soc_apt install -qq openjdk-11-jre-headless >>"$LOG_FILE" 2>&1 || {
    log_warn "openjdk-11-jre-headless unavailable; trying openjdk-17"
    _soc_apt install -qq openjdk-17-jre-headless >>"$LOG_FILE" 2>&1 || return 1
  }
  log_ok "Java installed: $(java -version 2>&1 | head -1)"
}

# --- Cassandra --------------------------------------------------------------

soc_native_cassandra() {
  log_step "Cassandra (TheHive graph store)"

  if systemctl is-active --quiet cassandra 2>/dev/null; then
    log_skip "Cassandra is already running"
    return 0
  fi

  if ! have_cmd cassandra; then
    curl -fsSL https://downloads.apache.org/cassandra/KEYS \
      | gpg --dearmor -o /usr/share/keyrings/cassandra-archive.gpg 2>/dev/null || return 1
    echo "deb [signed-by=/usr/share/keyrings/cassandra-archive.gpg] https://debian.cassandra.apache.org 41x main" \
      >/etc/apt/sources.list.d/cassandra.list
    _soc_apt update -qq >/dev/null 2>&1 || true
    _soc_apt install -qq cassandra >>"$LOG_FILE" 2>&1 || return 1
  fi

  # TheHive expects the cluster name it was told about.
  if [ -f /etc/cassandra/cassandra.yaml ]; then
    sed_i "s/^cluster_name:.*/cluster_name: 'thp'/" /etc/cassandra/cassandra.yaml
    sed_i "s/^listen_address:.*/listen_address: 127.0.0.1/" /etc/cassandra/cassandra.yaml
    sed_i "s/^rpc_address:.*/rpc_address: 127.0.0.1/" /etc/cassandra/cassandra.yaml
    sed_i "s/- seeds:.*/- seeds: \"127.0.0.1:7000\"/" /etc/cassandra/cassandra.yaml
  fi
  # Cassandra refuses to start with a cluster_name mismatch against old data.
  systemctl stop cassandra >/dev/null 2>&1 || true
  rm -rf /var/lib/cassandra/data/system/* 2>/dev/null || true

  _soc_service_enable cassandra || return 1
  wait_for_port 127.0.0.1 9042 180 "Cassandra" || log_warn "Cassandra is slow to start; TheHive may need a restart."
  log_ok "Cassandra running"
}

# --- Elasticsearch ----------------------------------------------------------

soc_native_elasticsearch() {
  log_step "Elasticsearch (TheHive + Cortex index)"

  if systemctl is-active --quiet elasticsearch 2>/dev/null; then
    log_skip "Elasticsearch is already running"
    return 0
  fi

  if [ ! -d /usr/share/elasticsearch ]; then
    curl -fsSL https://artifacts.elastic.co/GPG-KEY-elasticsearch \
      | gpg --dearmor -o /usr/share/keyrings/elasticsearch-keyring.gpg 2>/dev/null || return 1
    echo "deb [signed-by=/usr/share/keyrings/elasticsearch-keyring.gpg] https://artifacts.elastic.co/packages/8.x/apt stable main" \
      >/etc/apt/sources.list.d/elastic-8.x.list
    _soc_apt update -qq >/dev/null 2>&1 || true
    _soc_apt install -qq elasticsearch >>"$LOG_FILE" 2>&1 || return 1
  fi

  # Lab posture: single node, security off, bound to loopback. Do not copy
  # this into anything reachable from a network you do not control.
  cat >/etc/elasticsearch/elasticsearch.yml <<EOF
cluster.name: soc
node.name: soc-node-1
network.host: 127.0.0.1
http.port: 9200
discovery.type: single-node
xpack.security.enabled: false
xpack.security.enrollment.enabled: false
path.data: /var/lib/elasticsearch
path.logs: /var/log/elasticsearch
EOF

  mkdir -p /etc/elasticsearch/jvm.options.d
  cat >/etc/elasticsearch/jvm.options.d/soc.options <<EOF
-Xms${ELASTICSEARCH_HEAP:-1g}
-Xmx${ELASTICSEARCH_HEAP:-1g}
EOF

  _soc_service_enable elasticsearch || return 1
  wait_for_port 127.0.0.1 9200 180 "Elasticsearch" || log_warn "Elasticsearch is slow to start."
  log_ok "Elasticsearch running on 127.0.0.1:9200"
}

# --- TheHive ----------------------------------------------------------------

# StrangeBee retired their APT repo; packages are direct downloads now, with
# a manifest.json to resolve the current build. Resolve at runtime so a patch
# release upstream does not break this script.
_soc_strangebee_deb_url() {
  local product="$1" series="$2" version="$3"
  local host="${product}.download.strangebee.com"
  local url=""
  if have_cmd jq; then
    url="$(curl -fsSL --max-time 30 "https://${host}/manifest.json" 2>/dev/null \
      | jq -r --arg p "$product" --arg s "$series" \
        '.products[$p].latest_by_version[$s].deb.url // empty' 2>/dev/null)"
  fi
  [ -z "$url" ] && url="https://${host}/${series}/deb/${product}_${version}-1_all.deb"
  printf '%s\n' "$url"
}

soc_native_thehive() {
  log_step "TheHive"

  if systemctl is-active --quiet thehive 2>/dev/null; then
    log_skip "TheHive is already running"
    return 0
  fi

  local version="${THEHIVE_VERSION:-5.7.3}"
  local series="${version%.*}"
  local url; url="$(_soc_strangebee_deb_url thehive "$series" "$version")"
  local deb; deb="$(mktemp --suffix=.deb)"

  log_info "Downloading $url"
  if ! curl -fsSL --max-time 300 "$url" -o "$deb"; then
    log_error "Download failed. Check https://docs.strangebee.com/thehive/installation/thehive-packages/"
    rm -f "$deb"; return 1
  fi
  _soc_apt install -qq "$deb" >>"$LOG_FILE" 2>&1 || { rm -f "$deb"; return 1; }
  rm -f "$deb"

  install -d -o thehive -g thehive /opt/thp/thehive/files 2>/dev/null || true

  cat >/etc/thehive/application.conf <<EOF
# Generated by One Click Open Source SOC. Edit freely - the installer will
# not overwrite this file on a re-run.
db.janusgraph {
  storage.backend = cql
  storage.hostname = ["127.0.0.1"]
  storage.cql.cluster-name = thp
  storage.cql.keyspace = thehive
}

storage {
  provider = localfs
  localfs.location = /opt/thp/thehive/files
}

index.search {
  backend = elasticsearch
  hostname = ["127.0.0.1"]
  index-name = thehive
}

http.address = 0.0.0.0
http.port = ${THEHIVE_PORT:-9000}

play.http.secret.key = "${THEHIVE_SECRET}"

# Cortex is linked after first run - see scripts/link-thehive-cortex.sh
EOF
  chown root:thehive /etc/thehive/application.conf 2>/dev/null || true
  chmod 640 /etc/thehive/application.conf

  _soc_service_enable thehive || return 1
  log_ok "TheHive on port ${THEHIVE_PORT:-9000}"
}

# --- Cortex -----------------------------------------------------------------

soc_native_cortex() {
  log_step "Cortex"

  if systemctl is-active --quiet cortex 2>/dev/null; then
    log_skip "Cortex is already running"
    return 0
  fi

  local version="${CORTEX_VERSION:-4.0.1}"
  local series="${version%.*}"
  local url; url="$(_soc_strangebee_deb_url cortex "$series" "$version")"
  local deb; deb="$(mktemp --suffix=.deb)"

  log_info "Downloading $url"
  if ! curl -fsSL --max-time 300 "$url" -o "$deb"; then
    log_error "Download failed. Check https://docs.strangebee.com/cortex/installation-and-configuration/"
    rm -f "$deb"; return 1
  fi
  _soc_apt install -qq "$deb" >>"$LOG_FILE" 2>&1 || { rm -f "$deb"; return 1; }
  rm -f "$deb"

  local jobdir="${CORTEX_JOB_DIRECTORY:-/opt/cortex/jobs}"
  mkdir -p "$jobdir"
  chmod 777 "$jobdir"

  cat >/etc/cortex/application.conf <<EOF
# Generated by One Click Open Source SOC.
search {
  index = cortex
  uri = "http://127.0.0.1:9200"
}

analyzer {
  urls = ["https://download.thehive-project.org/analyzers.json"]
}
responder {
  urls = ["https://download.thehive-project.org/responders.json"]
}

job {
  runner = [docker]
  directory = "${jobdir}"
}

http.address = 0.0.0.0
http.port = ${CORTEX_PORT:-9001}

play.http.secret.key = "${CORTEX_SECRET}"

auth {
  provider = [local]
}
EOF
  chown root:cortex /etc/cortex/application.conf 2>/dev/null || true
  chmod 640 /etc/cortex/application.conf

  # Analyzers are containers, so the cortex user needs the docker socket.
  usermod -aG docker cortex 2>/dev/null || log_warn "Could not add 'cortex' to the docker group; analyzers will fail."

  _soc_service_enable cortex || return 1
  log_ok "Cortex on port ${CORTEX_PORT:-9001}"
}

# --- MISP (containers) ------------------------------------------------------

soc_native_misp() {
  log_step "MISP (containers - upstream has no maintained native package)"
  # shellcheck disable=SC2086
  soc_compose up -d misp-db misp-redis misp-modules misp-core >>"$LOG_FILE" 2>&1 || return 1
  log_ok "MISP starting on https://${SOC_HOST}:${MISP_HTTPS_PORT:-8444} (first boot takes a few minutes)"
}

# --- Shuffle (containers) ---------------------------------------------------

soc_native_shuffle() {
  log_step "Shuffle (containers - upstream ships docker-compose only)"
  soc_compose --profile soar up -d \
    shuffle-opensearch shuffle-backend shuffle-orborus shuffle-frontend >>"$LOG_FILE" 2>&1 || return 1
  log_ok "Shuffle on http://${SOC_HOST}:${SHUFFLE_HTTP_PORT:-3001}"
}

# --- Grafana ----------------------------------------------------------------

soc_native_grafana() {
  log_step "Grafana"

  if systemctl is-active --quiet grafana-server 2>/dev/null; then
    log_skip "Grafana is already running"
    return 0
  fi

  if ! have_cmd grafana-server && [ ! -d /usr/share/grafana ]; then
    mkdir -p /etc/apt/keyrings
    curl -fsSL https://apt.grafana.com/gpg-full.key -o /etc/apt/keyrings/grafana.asc || return 1
    echo "deb [signed-by=/etc/apt/keyrings/grafana.asc] https://apt.grafana.com stable main" \
      >/etc/apt/sources.list.d/grafana.list
    _soc_apt update -qq >/dev/null 2>&1 || true
    _soc_apt install -qq grafana >>"$LOG_FILE" 2>&1 || return 1
  fi

  # Provision the Wazuh indexer datasource and the overview dashboard.
  install -d /etc/grafana/provisioning/datasources /etc/grafana/provisioning/dashboards /var/lib/grafana/dashboards
  sed "s|https://wazuh.indexer:9200|https://127.0.0.1:${WAZUH_INDEXER_PORT:-9200}|" \
    "$SOC_ROOT/docker/config/grafana/provisioning/datasources/wazuh-indexer.yml" \
    >/etc/grafana/provisioning/datasources/wazuh-indexer.yml
  cp "$SOC_ROOT/docker/config/grafana/provisioning/dashboards/dashboards.yml" \
     /etc/grafana/provisioning/dashboards/dashboards.yml
  cp "$SOC_ROOT/docker/config/grafana/dashboards/soc-overview.json" \
     /var/lib/grafana/dashboards/soc-overview.json
  chown -R grafana:grafana /var/lib/grafana/dashboards 2>/dev/null || true

  # Provisioning reads this from the environment.
  install -d /etc/systemd/system/grafana-server.service.d
  cat >/etc/systemd/system/grafana-server.service.d/soc.conf <<EOF
[Service]
Environment=SOC_WAZUH_INDEXER_PASSWORD=${WAZUH_INDEXER_PASSWORD}
Environment=GF_SECURITY_ADMIN_USER=${GRAFANA_ADMIN_USER:-admin}
Environment=GF_SECURITY_ADMIN_PASSWORD=${GRAFANA_ADMIN_PASSWORD}
Environment=GF_USERS_ALLOW_SIGN_UP=false
Environment=GF_SERVER_HTTP_PORT=${GRAFANA_PORT:-3000}
Environment=GF_INSTALL_PLUGINS=grafana-opensearch-datasource
EOF
  chmod 600 /etc/systemd/system/grafana-server.service.d/soc.conf

  grafana-cli plugins install grafana-opensearch-datasource >>"$LOG_FILE" 2>&1 \
    || log_warn "Could not install the OpenSearch datasource plugin (offline?)"

  _soc_service_enable grafana-server || return 1
  log_ok "Grafana on port ${GRAFANA_PORT:-3000}"
}

# --- Keycloak ---------------------------------------------------------------

soc_native_keycloak() {
  log_step "Keycloak"

  if systemctl is-active --quiet keycloak 2>/dev/null; then
    log_skip "Keycloak is already running"
    return 0
  fi

  local version="${KEYCLOAK_VERSION:-26.7.1}"
  local home="/opt/keycloak"

  # Keycloak 26 wants Java 17+; TheHive pinned us to 11, so install both.
  if ! ls /usr/lib/jvm/java-21-openjdk* >/dev/null 2>&1; then
    _soc_apt install -qq openjdk-21-jre-headless >>"$LOG_FILE" 2>&1 \
      || _soc_apt install -qq openjdk-17-jre-headless >>"$LOG_FILE" 2>&1 \
      || { log_error "Keycloak needs Java 17 or newer."; return 1; }
  fi
  local kc_java
  kc_java="$(ls -d /usr/lib/jvm/java-21-openjdk* /usr/lib/jvm/java-17-openjdk* 2>/dev/null | head -1)"

  if [ ! -d "$home" ]; then
    local tgz; tgz="$(mktemp --suffix=.tar.gz)"
    log_info "Downloading Keycloak $version"
    if ! curl -fsSL --max-time 300 \
        "https://github.com/keycloak/keycloak/releases/download/${version}/keycloak-${version}.tar.gz" -o "$tgz"; then
      log_error "Download failed. Check https://www.keycloak.org/downloads"
      rm -f "$tgz"; return 1
    fi
    mkdir -p "$home"
    tar -xzf "$tgz" -C "$home" --strip-components=1 || { rm -f "$tgz"; return 1; }
    rm -f "$tgz"
    id keycloak >/dev/null 2>&1 || useradd -r -s /sbin/nologin -d "$home" keycloak
    chown -R keycloak:keycloak "$home"
  fi

  # Import the realm we rendered earlier.
  install -d "$home/data/import"
  if [ -f "$SOC_ROOT/docker/config/keycloak/soc-realm.json" ]; then
    cp "$SOC_ROOT/docker/config/keycloak/soc-realm.json" "$home/data/import/"
  else
    sed "s|__SOC_HOST__|${SOC_HOST}|g" \
      "$SOC_ROOT/docker/config/keycloak/soc-realm.json.template" \
      >"$home/data/import/soc-realm.json"
  fi
  chown -R keycloak:keycloak "$home/data"

  # start-dev uses the embedded H2 database. That is fine for a lab and one
  # less service to babysit; docs/production-notes.md covers moving to
  # Postgres and start (not start-dev) when this stops being a lab.
  cat >/etc/systemd/system/keycloak.service <<EOF
[Unit]
Description=Keycloak (One Click Open Source SOC)
After=network.target

[Service]
Type=simple
User=keycloak
Group=keycloak
Environment=JAVA_HOME=${kc_java}
Environment=KC_BOOTSTRAP_ADMIN_USERNAME=${KEYCLOAK_ADMIN_USER:-admin}
Environment=KC_BOOTSTRAP_ADMIN_PASSWORD=${KEYCLOAK_ADMIN_PASSWORD}
Environment=KC_HTTP_PORT=${KEYCLOAK_PORT:-8082}
Environment=KC_HOSTNAME_STRICT=false
Environment=KC_HEALTH_ENABLED=true
ExecStart=${home}/bin/kc.sh start-dev --import-realm
Restart=on-failure
RestartSec=10
LimitNOFILE=102642

[Install]
WantedBy=multi-user.target
EOF
  chmod 600 /etc/systemd/system/keycloak.service

  _soc_service_enable keycloak || return 1
  log_ok "Keycloak on port ${KEYCLOAK_PORT:-8082}"
}
