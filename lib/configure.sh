#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# One Click Open Source SOC - the interview
#
# Asks the handful of questions that actually matter, generates everything
# else, and writes .env. Shared by install.sh (Linux) and install-macos.sh.
#
# Every question has a default. Press Enter, walk away, or pipe from /dev/null
# and you still get a working lab.
# ---------------------------------------------------------------------------

[ -n "${_SOC_CONFIGURE_SOURCED:-}" ] && return 0
_SOC_CONFIGURE_SOURCED=1

# shellcheck source=lib/common.sh
. "${SOC_ROOT:?SOC_ROOT must be set}/lib/common.sh"

soc_interview() {
  log_step "Configuration"

  if [ -f "$ENV_FILE" ] && [ "${SOC_RESET:-0}" != "1" ]; then
    load_env "$ENV_FILE"
    log_info "Existing configuration found. Questions you already answered are skipped."
    log_info "Start over with: --reset"
  fi

  # --- reachability ---------------------------------------------------------

  cat <<'EOT'

  The address below is what agents connect back to and what gets baked into
  every web console URL. Use the host's LAN IP if you want to enrol agents
  from other machines; localhost is fine for a single-box lab.

EOT

  ask SOC_HOST "Address for this SOC (IP or hostname)" "$(detect_ip)" valid_host
  ask SOC_TIMEZONE "Timezone" "${TZ:-UTC}"

  # --- scope ----------------------------------------------------------------

  local ram; ram="$(detect_ram_gb)"
  local default_profile="full"
  if [ "$ram" -gt 0 ] && [ "$ram" -lt 16 ]; then
    default_profile="core"
    log_warn "Only ${ram} GB RAM detected - defaulting to the core profile."
  fi

  cat <<'EOT'

  Profiles:
    full   all nine components (Wazuh, Suricata, DFIR-IRIS, IntelOwl, MISP,
           Shuffle, Grafana, Keycloak) - about 24 GB RAM to be comfortable
    core   Wazuh + DFIR-IRIS + IntelOwl + MISP only - about 12 GB

EOT

  ask SOC_PROFILE "Profile (full/core)" "$default_profile"
  case "$SOC_PROFILE" in
    full|core) ;;
    *) log_warn "Unknown profile '$SOC_PROFILE' - using full."; SOC_PROFILE="full" ;;
  esac

  # --- network sensor -------------------------------------------------------

  if [ "$SOC_PROFILE" = "full" ]; then
    ask SURICATA_INTERFACE "Network interface for Suricata to watch" "$(detect_iface)"
  else
    SURICATA_INTERFACE="${SURICATA_INTERFACE:-$(detect_iface)}"
  fi

  # --- credentials ----------------------------------------------------------

  cat <<'EOT'

  Credentials. The default for every one of these is a freshly generated
  24-character random password, written to credentials.txt (mode 600).
  No password is hardcoded in this project - there is nothing to look up on
  GitHub and try against your lab.

EOT

  ask_yesno SOC_AUTO_PASSWORDS "Generate all passwords automatically" "yes"

  if is_yes "$SOC_AUTO_PASSWORDS"; then
    : "${WAZUH_INDEXER_PASSWORD:=$(gen_password 24)}"
    : "${WAZUH_API_PASSWORD:=$(gen_password 24)}"
    : "${WAZUH_DASHBOARD_PASSWORD:=$(gen_password 24)}"
    : "${IRIS_ADM_PASSWORD:=$(gen_password_policy 24)}"
    : "${IRIS_POSTGRES_PASSWORD:=$(gen_password 24)}"
    : "${IRIS_POSTGRES_ADMIN_PASSWORD:=$(gen_password 24)}"
    : "${INTELOWL_ADMIN_PASSWORD:=$(gen_password_policy 24)}"
    : "${INTELOWL_DB_PASSWORD:=$(gen_password 24)}"
    : "${MISP_ADMIN_PASSWORD:=$(gen_password 24)}"
    : "${MISP_DB_PASSWORD:=$(gen_password 24)}"
    : "${MISP_DB_ROOT_PASSWORD:=$(gen_password 24)}"
    : "${SHUFFLE_ADMIN_PASSWORD:=$(gen_password 24)}"
    : "${GRAFANA_ADMIN_PASSWORD:=$(gen_password 24)}"
    : "${KEYCLOAK_ADMIN_PASSWORD:=$(gen_password 24)}"
    : "${KEYCLOAK_DB_PASSWORD:=$(gen_password 24)}"
    log_ok "Generated 15 unique passwords"
  else
    ask_secret WAZUH_INDEXER_PASSWORD   "Wazuh indexer admin password"
    ask_secret WAZUH_API_PASSWORD       "Wazuh API password (user wazuh-wui)"
    ask_secret WAZUH_DASHBOARD_PASSWORD "Wazuh dashboard service password"
    ask_secret IRIS_ADM_PASSWORD        "DFIR-IRIS administrator password"
    ask_secret IRIS_POSTGRES_PASSWORD   "IRIS database password"
    ask_secret IRIS_POSTGRES_ADMIN_PASSWORD "IRIS database admin password"
    ask_secret INTELOWL_ADMIN_PASSWORD  "IntelOwl admin password"
    ask_secret INTELOWL_DB_PASSWORD     "IntelOwl database password"
    ask_secret MISP_ADMIN_PASSWORD      "MISP admin password"
    ask_secret MISP_DB_PASSWORD         "MISP database password"
    ask_secret MISP_DB_ROOT_PASSWORD    "MISP database root password"
    ask_secret SHUFFLE_ADMIN_PASSWORD   "Shuffle admin password"
    ask_secret GRAFANA_ADMIN_PASSWORD   "Grafana admin password"
    ask_secret KEYCLOAK_ADMIN_PASSWORD  "Keycloak admin password"
    ask_secret KEYCLOAK_DB_PASSWORD     "Keycloak database password"
  fi

  # Wazuh's indexer security plugin rejects short passwords outright, and a
  # weak one here is the whole SIEM.
  if [ "${#WAZUH_INDEXER_PASSWORD}" -lt 8 ]; then
    log_warn "Wazuh indexer password is under 8 characters; regenerating."
    WAZUH_INDEXER_PASSWORD="$(gen_password 24)"
  fi

  # DFIR-IRIS builds its database URI by naive string formatting, so a
  # password containing + / # or @ breaks the connection string. gen_password
  # is alphanumeric, but a hand-entered one might not be - check and warn.
  case "${IRIS_POSTGRES_PASSWORD}${IRIS_POSTGRES_ADMIN_PASSWORD}" in
    *[+/#@]*)
      log_warn "An IRIS database password contains one of + / # @"
      log_warn "IRIS builds its connection URI by string interpolation and will fail."
      log_warn "Regenerating both as alphanumeric."
      IRIS_POSTGRES_PASSWORD="$(gen_password 24)"
      IRIS_POSTGRES_ADMIN_PASSWORD="$(gen_password 24)"
      ;;
  esac

  # Identities and API keys nobody should have to think about.
  : "${IRIS_ADM_USERNAME:=administrator}"
  : "${IRIS_ADM_EMAIL:=administrator@soc.local}"
  : "${IRIS_ADM_API_KEY:=$(gen_password 64)}"
  : "${IRIS_SECRET_KEY:=$(gen_password 60)}"
  : "${IRIS_SECURITY_PASSWORD_SALT:=$(gen_password 60)}"
  : "${IRIS_AUTHENTICATION_TYPE:=local}"
  : "${INTELOWL_ADMIN_USER:=admin}"
  : "${INTELOWL_ADMIN_EMAIL:=admin@soc.local}"
  : "${INTELOWL_DJANGO_SECRET:=$(gen_lower_alnum 50)}"
  : "${MISP_ADMIN_EMAIL:=admin@soc.local}"
  : "${MISP_ORG_NAME:=OneClickSOC}"
  : "${MISP_ADMIN_KEY:=$(gen_password 40)}"          # MISP auth keys are 40 chars
  : "${SHUFFLE_ADMIN_USER:=admin@shuffler.io}"
  : "${SHUFFLE_API_KEY:=$(gen_password 40)}"
  : "${SHUFFLE_OPENSEARCH_PASSWORD:=$(gen_password 24)}"
  : "${GRAFANA_ADMIN_USER:=admin}"
  : "${KEYCLOAK_ADMIN_USER:=admin}"

  if ! is_yes "$SOC_AUTO_PASSWORDS"; then
    ask MISP_ADMIN_EMAIL "MISP admin email" "$MISP_ADMIN_EMAIL"
    ask MISP_ORG_NAME    "MISP organisation name" "$MISP_ORG_NAME"
  fi

  # --- ports ----------------------------------------------------------------

  : "${WAZUH_DASHBOARD_PORT:=8443}"
  : "${WAZUH_INDEXER_PORT:=9200}"
  : "${WAZUH_API_PORT:=55000}"
  : "${WAZUH_AGENT_PORT:=1514}"
  : "${WAZUH_ENROLL_PORT:=1515}"
  : "${WAZUH_SYSLOG_PORT:=514}"
  : "${IRIS_PORT:=8445}"
  : "${INTELOWL_PORT:=8001}"
  : "${MISP_HTTP_PORT:=8081}"
  : "${MISP_HTTPS_PORT:=8444}"
  : "${SHUFFLE_HTTP_PORT:=3001}"
  : "${SHUFFLE_HTTPS_PORT:=3443}"
  : "${GRAFANA_PORT:=3000}"
  : "${KEYCLOAK_PORT:=8082}"

  ask_yesno SOC_CUSTOM_PORTS "Customise host ports (defaults avoid the usual clashes)" "no"
  if is_yes "$SOC_CUSTOM_PORTS"; then
    ask WAZUH_DASHBOARD_PORT "Wazuh dashboard port" "$WAZUH_DASHBOARD_PORT" valid_port
    ask WAZUH_INDEXER_PORT   "Wazuh indexer port"   "$WAZUH_INDEXER_PORT"   valid_port
    ask IRIS_PORT            "DFIR-IRIS port"       "$IRIS_PORT"            valid_port
    ask INTELOWL_PORT        "IntelOwl port"        "$INTELOWL_PORT"        valid_port
    ask MISP_HTTPS_PORT      "MISP HTTPS port"      "$MISP_HTTPS_PORT"      valid_port
    ask SHUFFLE_HTTP_PORT    "Shuffle port"         "$SHUFFLE_HTTP_PORT"    valid_port
    ask GRAFANA_PORT         "Grafana port"         "$GRAFANA_PORT"         valid_port
    ask KEYCLOAK_PORT        "Keycloak port"        "$KEYCLOAK_PORT"        valid_port
  fi

  MISP_BASE_URL="${MISP_BASE_URL:-https://${SOC_HOST}:${MISP_HTTPS_PORT}}"
  GRAFANA_ROOT_URL="${GRAFANA_ROOT_URL:-http://${SOC_HOST}:${GRAFANA_PORT}}"

  soc_size_heaps
  soc_write_env
}

# Size the JVM heaps to the machine instead of shipping one set of numbers
# that is wrong on every machine. Four separate JVMs plus Cassandra is the
# real memory cost of this stack.
soc_size_heaps() {
  local ram; ram="$(detect_ram_gb)"
  [ "$ram" -gt 0 ] || ram=16

  # Only two JVMs left in this stack: the Wazuh indexer and Shuffle's
  # OpenSearch. Dropping TheHive, Cortex, Cassandra and Elasticsearch took
  # four more with them, which is most of why the core profile now fits
  # comfortably where it used to struggle.
  if   [ "$ram" -ge 32 ]; then
    : "${WAZUH_INDEXER_HEAP:=4g}"; : "${SHUFFLE_OPENSEARCH_HEAP:=2g}"
  elif [ "$ram" -ge 24 ]; then
    : "${WAZUH_INDEXER_HEAP:=3g}"; : "${SHUFFLE_OPENSEARCH_HEAP:=1g}"
  elif [ "$ram" -ge 16 ]; then
    : "${WAZUH_INDEXER_HEAP:=2g}"; : "${SHUFFLE_OPENSEARCH_HEAP:=1g}"
  else
    : "${WAZUH_INDEXER_HEAP:=1g}"; : "${SHUFFLE_OPENSEARCH_HEAP:=512m}"
  fi
  log_info "JVM heaps sized for ${ram} GB RAM (Wazuh indexer ${WAZUH_INDEXER_HEAP})"
}

soc_write_env() {
  env_begin
  env_comment "# One Click Open Source SOC"
  env_comment "# Generated $(date '+%Y-%m-%d %H:%M:%S %Z') - do not commit this file."
  env_comment "# Re-run the installer to change values, or edit here and restart."
  env_comment ""
  env_comment "# --- deployment ---"
  env_put COMPOSE_PROJECT_NAME "${COMPOSE_PROJECT_NAME:-soc}"
  env_put SOC_NETWORK          "${SOC_NETWORK:-soc-net}"
  env_put SOC_HOST             "$SOC_HOST"
  env_put SOC_TIMEZONE         "$SOC_TIMEZONE"
  env_put SOC_PROFILE          "$SOC_PROFILE"
  env_put SOC_INSTALL_MODE     "${SOC_INSTALL_MODE:-docker}"

  env_comment ""
  env_comment "# --- component versions (bump one at a time, see docs/versions.md) ---"
  env_put WAZUH_VERSION               "${WAZUH_VERSION:-4.14.7}"
  env_put IRIS_VERSION                "${IRIS_VERSION:-v2.4.29}"
  env_put INTELOWL_VERSION            "${INTELOWL_VERSION:-v6.7.0}"
  env_put RABBITMQ_VERSION            "${RABBITMQ_VERSION:-3-management-alpine}"
  env_put MISP_CORE_VERSION           "${MISP_CORE_VERSION:-v2.5.44}"
  env_put MISP_MODULES_VERSION        "${MISP_MODULES_VERSION:-v3.0.9}"
  env_put MARIADB_VERSION             "${MARIADB_VERSION:-10.11}"
  env_put VALKEY_VERSION              "${VALKEY_VERSION:-7.2}"
  env_put SHUFFLE_VERSION             "${SHUFFLE_VERSION:-latest}"
  env_put SHUFFLE_OPENSEARCH_VERSION  "${SHUFFLE_OPENSEARCH_VERSION:-3.2.0}"
  env_put GRAFANA_VERSION             "${GRAFANA_VERSION:-13.1.3}"
  env_put KEYCLOAK_VERSION            "${KEYCLOAK_VERSION:-26.7.1}"
  env_put POSTGRES_VERSION            "${POSTGRES_VERSION:-16}"
  env_put SURICATA_IMAGE              "${SURICATA_IMAGE:-jasonish/suricata:latest}"

  env_comment ""
  env_comment "# --- host ports ---"
  env_put WAZUH_DASHBOARD_PORT "$WAZUH_DASHBOARD_PORT"
  env_put WAZUH_INDEXER_PORT   "$WAZUH_INDEXER_PORT"
  env_put WAZUH_API_PORT       "$WAZUH_API_PORT"
  env_put WAZUH_AGENT_PORT     "$WAZUH_AGENT_PORT"
  env_put WAZUH_ENROLL_PORT    "$WAZUH_ENROLL_PORT"
  env_put WAZUH_SYSLOG_PORT    "$WAZUH_SYSLOG_PORT"
  env_put IRIS_PORT            "$IRIS_PORT"
  env_put INTELOWL_PORT        "$INTELOWL_PORT"
  env_put MISP_HTTP_PORT       "$MISP_HTTP_PORT"
  env_put MISP_HTTPS_PORT      "$MISP_HTTPS_PORT"
  env_put SHUFFLE_HTTP_PORT    "$SHUFFLE_HTTP_PORT"
  env_put SHUFFLE_HTTPS_PORT   "$SHUFFLE_HTTPS_PORT"
  env_put GRAFANA_PORT         "$GRAFANA_PORT"
  env_put KEYCLOAK_PORT        "$KEYCLOAK_PORT"

  env_comment ""
  env_comment "# --- resource sizing ---"
  env_put WAZUH_INDEXER_HEAP      "$WAZUH_INDEXER_HEAP"
  env_put SHUFFLE_OPENSEARCH_HEAP "$SHUFFLE_OPENSEARCH_HEAP"

  env_comment ""
  env_comment "# --- Wazuh ---"
  env_put WAZUH_INDEXER_PASSWORD   "$WAZUH_INDEXER_PASSWORD"
  env_put WAZUH_API_PASSWORD       "$WAZUH_API_PASSWORD"
  env_put WAZUH_DASHBOARD_PASSWORD "$WAZUH_DASHBOARD_PASSWORD"

  env_comment ""
  env_comment "# --- Suricata ---"
  env_put SURICATA_INTERFACE "$SURICATA_INTERFACE"

  env_comment ""
  env_comment "# --- DFIR-IRIS (case management) ---"
  env_comment "# Database passwords must stay free of + / # @ - IRIS builds its"
  env_comment "# connection URI by string interpolation and will not escape them."
  env_put IRIS_POSTGRES_USER           "${IRIS_POSTGRES_USER:-postgres}"
  env_put IRIS_POSTGRES_PASSWORD       "$IRIS_POSTGRES_PASSWORD"
  env_put IRIS_POSTGRES_ADMIN_USER     "${IRIS_POSTGRES_ADMIN_USER:-raptor}"
  env_put IRIS_POSTGRES_ADMIN_PASSWORD "$IRIS_POSTGRES_ADMIN_PASSWORD"
  env_put IRIS_POSTGRES_DB             "${IRIS_POSTGRES_DB:-iris_db}"
  env_put IRIS_SECRET_KEY              "$IRIS_SECRET_KEY"
  env_put IRIS_SECURITY_PASSWORD_SALT  "$IRIS_SECURITY_PASSWORD_SALT"
  env_comment "# Read only when the admin account is first created. Later changes"
  env_comment "# are ignored - IRIS never re-reads it once the user row exists."
  env_put IRIS_ADM_USERNAME            "$IRIS_ADM_USERNAME"
  env_put IRIS_ADM_EMAIL               "$IRIS_ADM_EMAIL"
  env_put IRIS_ADM_PASSWORD            "$IRIS_ADM_PASSWORD"
  env_put IRIS_ADM_API_KEY             "$IRIS_ADM_API_KEY"
  env_put IRIS_AUTHENTICATION_TYPE     "$IRIS_AUTHENTICATION_TYPE"

  env_comment ""
  env_comment "# --- IntelOwl (enrichment) ---"
  env_comment "# Deployed as a separate Compose project from vendor/intelowl."
  env_put INTELOWL_ADMIN_USER     "$INTELOWL_ADMIN_USER"
  env_put INTELOWL_ADMIN_EMAIL    "$INTELOWL_ADMIN_EMAIL"
  env_put INTELOWL_ADMIN_PASSWORD "$INTELOWL_ADMIN_PASSWORD"
  env_put INTELOWL_DB_USER        "${INTELOWL_DB_USER:-intelowl}"
  env_put INTELOWL_DB_PASSWORD    "$INTELOWL_DB_PASSWORD"
  env_put INTELOWL_DB_NAME        "${INTELOWL_DB_NAME:-intel_owl_db}"
  env_put INTELOWL_DJANGO_SECRET  "$INTELOWL_DJANGO_SECRET"

  env_comment ""
  env_comment "# --- MISP ---"
  env_put MISP_BASE_URL        "$MISP_BASE_URL"
  env_put MISP_ADMIN_EMAIL     "$MISP_ADMIN_EMAIL"
  env_put MISP_ADMIN_PASSWORD  "$MISP_ADMIN_PASSWORD"
  env_put MISP_ADMIN_KEY       "$MISP_ADMIN_KEY"
  env_put MISP_ORG_NAME        "$MISP_ORG_NAME"
  env_put MISP_DB_NAME         "${MISP_DB_NAME:-misp}"
  env_put MISP_DB_USER         "${MISP_DB_USER:-misp}"
  env_put MISP_DB_PASSWORD     "$MISP_DB_PASSWORD"
  env_put MISP_DB_ROOT_PASSWORD "$MISP_DB_ROOT_PASSWORD"
  env_comment "# 0 = do not pull every feed on a cron. Enable per-feed instead."
  env_put MISP_CRON_PULLALL    "${MISP_CRON_PULLALL:-0}"

  env_comment ""
  env_comment "# --- Shuffle ---"
  env_put SHUFFLE_ADMIN_USER          "$SHUFFLE_ADMIN_USER"
  env_put SHUFFLE_ADMIN_PASSWORD      "$SHUFFLE_ADMIN_PASSWORD"
  env_put SHUFFLE_API_KEY             "$SHUFFLE_API_KEY"
  env_put SHUFFLE_OPENSEARCH_PASSWORD "$SHUFFLE_OPENSEARCH_PASSWORD"

  env_comment ""
  env_comment "# --- Grafana ---"
  env_put GRAFANA_ADMIN_USER     "$GRAFANA_ADMIN_USER"
  env_put GRAFANA_ADMIN_PASSWORD "$GRAFANA_ADMIN_PASSWORD"
  env_put GRAFANA_ROOT_URL       "$GRAFANA_ROOT_URL"

  env_comment ""
  env_comment "# --- Keycloak ---"
  env_put KEYCLOAK_ADMIN_USER     "$KEYCLOAK_ADMIN_USER"
  env_put KEYCLOAK_ADMIN_PASSWORD "$KEYCLOAK_ADMIN_PASSWORD"
  env_put KEYCLOAK_DB_PASSWORD    "$KEYCLOAK_DB_PASSWORD"

  env_commit "$ENV_FILE"
}

# Write credentials.txt from whatever is in the environment right now.
soc_write_credentials() {
  local host="${SOC_HOST:-localhost}"
  cred_begin
  cred_add "Wazuh dashboard"  "https://${host}:${WAZUH_DASHBOARD_PORT}" "admin" "$WAZUH_INDEXER_PASSWORD"
  cred_add "Wazuh API"        "https://${host}:${WAZUH_API_PORT}"       "wazuh-wui" "$WAZUH_API_PASSWORD"
  cred_add "DFIR-IRIS"        "https://${host}:${IRIS_PORT}"           "$IRIS_ADM_USERNAME" "$IRIS_ADM_PASSWORD"
  cred_note "  IRIS API key: $IRIS_ADM_API_KEY"
  cred_note ""
  cred_add "IntelOwl"         "http://${host}:${INTELOWL_PORT}"         "$INTELOWL_ADMIN_USER" "$INTELOWL_ADMIN_PASSWORD"
  cred_add "MISP"             "https://${host}:${MISP_HTTPS_PORT}"      "$MISP_ADMIN_EMAIL" "$MISP_ADMIN_PASSWORD"
  cred_note "  MISP API key: $MISP_ADMIN_KEY"
  cred_note ""
  if [ "${SOC_PROFILE:-full}" = "full" ]; then
    cred_add "Shuffle"        "http://${host}:${SHUFFLE_HTTP_PORT}"     "$SHUFFLE_ADMIN_USER" "$SHUFFLE_ADMIN_PASSWORD"
    cred_note "  Shuffle API key: $SHUFFLE_API_KEY"
    cred_note ""
    cred_add "Grafana"        "http://${host}:${GRAFANA_PORT}"          "$GRAFANA_ADMIN_USER" "$GRAFANA_ADMIN_PASSWORD"
    cred_add "Keycloak admin" "http://${host}:${KEYCLOAK_PORT}"         "$KEYCLOAK_ADMIN_USER" "$KEYCLOAK_ADMIN_PASSWORD"
  fi
  cred_note "-------------------------------------------------------------------"
  cred_note "DFIR-IRIS prints the administrator password to its own log on first"
  cred_note "boot, whether or not you set one. Scrub it once you are in:"
  cred_note "  ./scripts/logs.sh iris-app | grep create_safe_admin"
  cred_note ""
  cred_note "The IRIS admin password above is only applied at FIRST start. If you"
  cred_note "change it in .env later, IRIS will ignore the change - rotate it in"
  cred_note "the UI instead."
  cred_note ""
  cred_note "IntelOwl issues API tokens per user from the GUI under"
  cred_note "API Access/Sessions, or via POST /api/auth/apiaccess."
  log_ok "Wrote $CRED_FILE (mode 600)"
}
