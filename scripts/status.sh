#!/usr/bin/env bash
# What is running, and where. Works for both install modes.
set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SOC_ROOT
# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"

load_env "$ENV_FILE"
HOST="${SOC_HOST:-localhost}"

probe() {
  # probe LABEL URL
  local label="$1" url="$2" code
  code="$(curl -ks -o /dev/null -w '%{http_code}' --max-time 4 "$url" 2>/dev/null)"
  if [ -n "$code" ] && [ "$code" != "000" ]; then
    printf '  %s %-18s %-40s %s\n' "${C_GREEN}up  ${C_RESET}" "$label" "$url" "${C_DIM}HTTP $code${C_RESET}"
  else
    printf '  %s %-18s %-40s %s\n' "${C_RED}down${C_RESET}" "$label" "$url" ""
  fi
}

printf '\n%s\n' "${C_BOLD}Services${C_RESET}"
probe "Wazuh dashboard" "https://${HOST}:${WAZUH_DASHBOARD_PORT:-8443}"
probe "Wazuh indexer"   "https://${HOST}:${WAZUH_INDEXER_PORT:-9200}"
probe "DFIR-IRIS"       "https://${HOST}:${IRIS_PORT:-8445}"
probe "IntelOwl"        "http://${HOST}:${INTELOWL_PORT:-8001}"
probe "MISP"            "https://${HOST}:${MISP_HTTPS_PORT:-8444}"
if [ "${SOC_PROFILE:-full}" = "full" ]; then
  probe "Shuffle"       "http://${HOST}:${SHUFFLE_HTTP_PORT:-3001}"
  probe "Grafana"       "http://${HOST}:${GRAFANA_PORT:-3000}"
  probe "Keycloak"      "http://${HOST}:${KEYCLOAK_PORT:-8082}"
fi

if [ "${SOC_INSTALL_MODE:-docker}" = "native" ]; then
  printf '\n%s\n' "${C_BOLD}Host services${C_RESET}"
  for unit in wazuh-manager wazuh-indexer wazuh-dashboard suricata grafana-server keycloak; do
    if systemctl list-unit-files "${unit}.service" >/dev/null 2>&1 && \
       systemctl cat "${unit}.service" >/dev/null 2>&1; then
      if systemctl is-active --quiet "$unit"; then
        printf '  %s %s\n' "${C_GREEN}active  ${C_RESET}" "$unit"
      else
        printf '  %s %s\n' "${C_RED}inactive${C_RESET}" "$unit"
      fi
    fi
  done
fi

printf '\n%s\n' "${C_BOLD}Containers${C_RESET}"
if have_cmd docker && docker info >/dev/null 2>&1; then
  # IntelOwl runs as its own Compose project, so match both.
  docker ps \
    --filter "label=com.docker.compose.project=${COMPOSE_PROJECT_NAME:-soc}" \
    --filter "label=com.docker.compose.project=${INTELOWL_PROJECT:-intelowl}" \
    --format 'table  {{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null \
    || docker ps --format 'table  {{.Names}}\t{{.Status}}'
else
  printf '  %s\n' "${C_DIM}Docker is not reachable.${C_RESET}"
fi

printf '\n%s\n' "${C_BOLD}Disk${C_RESET}"
if have_cmd docker && docker info >/dev/null 2>&1; then
  docker system df 2>/dev/null | sed 's/^/  /'
fi
printf '\n'
