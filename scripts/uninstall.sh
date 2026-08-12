#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Tear the lab down.
#
#   ./scripts/uninstall.sh              containers and volumes (Docker mode)
#   sudo ./scripts/uninstall.sh --all    also remove host packages (native)
#   ./scripts/uninstall.sh --keep-data   remove containers, keep volumes
#
# Always asks before deleting data, unless -y is passed.
# ---------------------------------------------------------------------------
set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SOC_ROOT
# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"
# shellcheck source=lib/preflight.sh
. "$SOC_ROOT/lib/preflight.sh"
# shellcheck source=lib/docker-stack.sh
. "$SOC_ROOT/lib/docker-stack.sh"

REMOVE_NATIVE=0
KEEP_DATA=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --all)       REMOVE_NATIVE=1 ;;
    --keep-data) KEEP_DATA=1 ;;
    -y|--yes)    ASSUME_DEFAULTS=1 ;;
    -h|--help)   sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) log_warn "Unknown option: $1" ;;
  esac
  shift
done

[ -f "$ENV_FILE" ] || die "No .env found - nothing to uninstall from this directory."
load_env "$ENV_FILE"

printf '\n%s\n' "${C_BOLD}${C_YELLOW}This removes the One Click SOC lab.${C_RESET}"
if [ "$KEEP_DATA" = "0" ]; then
  printf '%s\n' "Containers ${C_BOLD}and all data volumes${C_RESET} will be deleted."
  printf '%s\n' "Cases in IRIS, events in MISP and every indexed alert go with them."
else
  printf '%s\n' "Containers will be removed. Data volumes will be kept."
fi
[ "$REMOVE_NATIVE" = "1" ] && printf '%s\n' "Host packages (Wazuh, Suricata, Grafana, Keycloak) will be purged."
printf '\n'

ask_yesno CONFIRM_UNINSTALL "Continue" "no"
is_yes "$CONFIRM_UNINSTALL" || { log_info "Nothing changed."; exit 0; }

# --- containers -------------------------------------------------------------

if have_cmd docker && docker info >/dev/null 2>&1; then
  log_step "Removing containers"
  # Two Compose projects: ours, and IntelOwl's own.
  if [ "$KEEP_DATA" = "1" ]; then
    soc_intelowl_compose down --remove-orphans >/dev/null 2>&1 || true
    # shellcheck disable=SC2046
    soc_compose $(soc_compose_profile_args) down --remove-orphans
  else
    soc_intelowl_compose down --volumes --remove-orphans >/dev/null 2>&1 || true
    # shellcheck disable=SC2046
    soc_compose $(soc_compose_profile_args) down --volumes --remove-orphans
  fi
  log_ok "Containers removed"
else
  log_warn "Docker is not reachable; skipping the container stack."
fi

# --- host packages ----------------------------------------------------------

if [ "$REMOVE_NATIVE" = "1" ]; then
  [ "$(id -u)" -eq 0 ] || die "--all needs root. Re-run with sudo."

  log_step "Stopping host services"
  for unit in keycloak grafana-server suricata \
              wazuh-dashboard wazuh-manager wazuh-indexer; do
    systemctl disable --now "$unit" >/dev/null 2>&1 || true
  done

  log_step "Purging packages"
  DEBIAN_FRONTEND=noninteractive apt-get purge -y \
    wazuh-manager wazuh-indexer wazuh-dashboard filebeat \
    suricata grafana >>"$LOG_FILE" 2>&1 || true
  DEBIAN_FRONTEND=noninteractive apt-get autoremove -y >>"$LOG_FILE" 2>&1 || true

  log_step "Removing leftover files"
  rm -rf /var/ossec /etc/suricata /var/log/suricata \
         /etc/grafana /var/lib/grafana \
         /opt/keycloak /etc/systemd/system/keycloak.service \
         /etc/systemd/system/grafana-server.service.d/soc.conf \
         2>/dev/null || true

  rm -f /etc/apt/sources.list.d/{wazuh,grafana}.list 2>/dev/null || true
  systemctl daemon-reload >/dev/null 2>&1 || true
  log_ok "Host packages removed"
fi

# --- local artefacts --------------------------------------------------------

log_step "Local files"
ask_yesno REMOVE_SECRETS "Delete .env, credentials.txt and the generated certificates" "no"
if is_yes "$REMOVE_SECRETS"; then
  rm -f "$ENV_FILE" "$CRED_FILE" "$SOC_ROOT/install.log"
  rm -rf "$SOC_ROOT/docker/config/wazuh_indexer_ssl_certs"
  rm -f "$SOC_ROOT/docker/config/wazuh_indexer/internal_users.yml"
  rm -f "$SOC_ROOT/docker/config/keycloak/soc-realm.json"
  rm -rf "$SOC_ROOT/docker/config/iris/certificates/web_certificates" \
         "$SOC_ROOT/docker/config/iris/certificates/rootCA"
  rm -rf "$SOC_ROOT/vendor"
  log_ok "Removed local secrets, generated config and vendor/intelowl"
else
  log_info "Kept .env and credentials.txt - re-running an installer will reuse them."
fi

printf '\n%s\n\n' "${C_GREEN}Uninstalled.${C_RESET}"
