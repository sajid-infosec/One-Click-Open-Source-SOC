#!/usr/bin/env bash
# Follow logs for one service, or all of them.
#
#   ./scripts/logs.sh                 everything, last 100 lines, follow
#   ./scripts/logs.sh iris-app        one service
#   ./scripts/logs.sh wazuh.manager    dotted names work too
#   ./scripts/logs.sh intelowl         all of IntelOwl (separate project)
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
preflight_docker >/dev/null 2>&1 || die "Docker is not reachable."

SERVICE="${1:-}"
TAIL="${TAIL:-100}"

# On a native install, some services are systemd units rather than containers.
if [ "${SOC_INSTALL_MODE:-docker}" = "native" ] && [ -n "$SERVICE" ]; then
  case "$SERVICE" in
    wazuh*|suricata|grafana*|keycloak)
      unit="$SERVICE"
      [ "$SERVICE" = "grafana" ] && unit="grafana-server"
      if systemctl list-unit-files "${unit}.service" >/dev/null 2>&1; then
        exec journalctl -u "$unit" -n "$TAIL" -f
      fi
      ;;
  esac
fi

# IntelOwl is a separate Compose project. These are shell functions, so they
# are called and exited rather than exec'd.
case "$SERVICE" in
  intelowl)
    soc_intelowl_compose logs --tail "$TAIL" -f
    exit $?
    ;;
  intelowl-*|intelowl_*)
    soc_intelowl_compose logs --tail "$TAIL" -f "${SERVICE#intelowl?}"
    exit $?
    ;;
esac

if [ -n "$SERVICE" ]; then
  # shellcheck disable=SC2046
  exec_args=(logs --tail "$TAIL" -f "$SERVICE")
else
  exec_args=(logs --tail "$TAIL" -f)
fi
# shellcheck disable=SC2046
soc_compose $(soc_compose_profile_args) "${exec_args[@]}"
