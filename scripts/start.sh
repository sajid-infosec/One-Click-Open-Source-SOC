#!/usr/bin/env bash
# Bring the lab back up after a stop or a reboot.
set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SOC_ROOT
# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"
# shellcheck source=lib/preflight.sh
. "$SOC_ROOT/lib/preflight.sh"
# shellcheck source=lib/docker-stack.sh
. "$SOC_ROOT/lib/docker-stack.sh"

[ -f "$ENV_FILE" ] || die "No .env found. Run the installer first."
load_env "$ENV_FILE"
preflight_docker || die "Docker is not reachable."

if [ "${SOC_INSTALL_MODE:-docker}" = "native" ]; then
  log_step "Host services"
  for unit in wazuh-indexer wazuh-manager wazuh-dashboard suricata grafana-server keycloak; do
    systemctl list-unit-files "${unit}.service" >/dev/null 2>&1 || continue
    systemctl cat "${unit}.service" >/dev/null 2>&1 || continue
    if systemctl start "$unit" >/dev/null 2>&1; then log_ok "$unit"; else log_warn "$unit did not start"; fi
  done
fi

log_step "Containers"
soc_stack_up
soc_intelowl_compose up -d >/dev/null 2>&1 && log_ok "IntelOwl started" \
  || log_warn "IntelOwl did not start - check vendor/intelowl exists."
log_ok "Run ./scripts/status.sh in a minute or two."
