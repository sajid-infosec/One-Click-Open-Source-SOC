#!/usr/bin/env bash
# Stop everything. Data volumes are left alone - this is a pause, not a wipe.
# To remove data as well, use ./scripts/uninstall.sh.
set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SOC_ROOT
# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"
# shellcheck source=lib/preflight.sh
. "$SOC_ROOT/lib/preflight.sh"
# shellcheck source=lib/docker-stack.sh
. "$SOC_ROOT/lib/docker-stack.sh"

[ -f "$ENV_FILE" ] || die "No .env found."
load_env "$ENV_FILE"
preflight_docker || log_warn "Docker not reachable; skipping containers."

if have_cmd docker && docker info >/dev/null 2>&1; then
  log_step "Stopping containers"
  soc_intelowl_compose stop >/dev/null 2>&1 || true
  # shellcheck disable=SC2046
  soc_compose $(soc_compose_profile_args) stop
  log_ok "Containers stopped"
fi

if [ "${SOC_INSTALL_MODE:-docker}" = "native" ] && [ "$(id -u)" -eq 0 ]; then
  log_step "Stopping host services"
  for unit in keycloak grafana-server suricata wazuh-dashboard wazuh-manager wazuh-indexer; do
    systemctl list-unit-files "${unit}.service" >/dev/null 2>&1 || continue
    systemctl stop "$unit" >/dev/null 2>&1 && log_ok "$unit stopped"
  done
elif [ "${SOC_INSTALL_MODE:-docker}" = "native" ]; then
  log_warn "Re-run with sudo to stop the host services too."
fi

log_ok "Stopped. Data is intact - ./scripts/start.sh brings it back."
