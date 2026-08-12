#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Forward Wazuh alerts into DFIR-IRIS.
#
#   ./scripts/connect-wazuh-iris.sh
#   ./scripts/connect-wazuh-iris.sh --level 10     only level 10 and above
#
# Installs docker/config/wazuh/integrations/custom-wazuh_iris.py into the
# manager, registers it in ossec.conf, and restarts the manager.
#
# On the level threshold: the default is 7, which is already chatty on a
# fresh install with untuned rules. Raise it before you widen your log
# sources, not after the queue is unusable.
# ---------------------------------------------------------------------------
set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SOC_ROOT
# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"

ALERT_LEVEL=7
while [ "$#" -gt 0 ]; do
  case "$1" in
    --level) shift; ALERT_LEVEL="${1:-7}" ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

[ -f "$ENV_FILE" ] || die "No .env found. Run the installer first."
load_env "$ENV_FILE"

SCRIPT_SRC="$SOC_ROOT/docker/config/wazuh/integrations/custom-wazuh_iris.py"
[ -f "$SCRIPT_SRC" ] || die "Missing $SCRIPT_SRC"

[ -n "${IRIS_ADM_API_KEY:-}" ] || die "IRIS_ADM_API_KEY is not set in .env."

# IRIS is reachable from the manager container over the SOC network by
# service name, and from a native manager over the published port.
if [ "${SOC_INSTALL_MODE:-docker}" = "native" ]; then
  HOOK_URL="https://${SOC_HOST}:${IRIS_PORT:-8445}/alerts/add"
else
  HOOK_URL="https://iris-nginx:${IRIS_PORT:-8445}/alerts/add"
fi

log_step "Checking IRIS is up"
if ! curl -ksS -o /dev/null --max-time 10 "https://${SOC_HOST}:${IRIS_PORT:-8445}"; then
  die "Cannot reach IRIS at https://${SOC_HOST}:${IRIS_PORT:-8445}. Start it first."
fi
log_ok "IRIS responding"

install_native() {
  [ -d /var/ossec/integrations ] || return 1
  [ "$(id -u)" -eq 0 ] || { log_error "Need root to write /var/ossec. Re-run with sudo."; return 1; }

  install -m 750 -o root -g wazuh "$SCRIPT_SRC" /var/ossec/integrations/custom-wazuh_iris.py

  # Wazuh's bundled Python needs requests.
  if [ -x /var/ossec/framework/python/bin/pip3 ]; then
    /var/ossec/framework/python/bin/pip3 install --quiet requests >>"$LOG_FILE" 2>&1 \
      || log_warn "Could not install 'requests' into Wazuh's Python; the integration may fail."
  fi

  soc_register_integration /var/ossec/etc/ossec.conf
  systemctl restart wazuh-manager >/dev/null 2>&1 || /var/ossec/bin/wazuh-control restart >/dev/null 2>&1
}

install_docker() {
  local c="${WAZUH_MANAGER_CONTAINER:-soc-wazuh-manager}"
  docker inspect "$c" >/dev/null 2>&1 || { log_error "Container $c not found."; return 1; }

  docker cp "$SCRIPT_SRC" "$c:/var/ossec/integrations/custom-wazuh_iris.py" >/dev/null || return 1
  docker exec "$c" chmod 750 /var/ossec/integrations/custom-wazuh_iris.py
  docker exec "$c" chown root:wazuh /var/ossec/integrations/custom-wazuh_iris.py

  docker exec "$c" sh -c \
    '[ -x /var/ossec/framework/python/bin/pip3 ] && /var/ossec/framework/python/bin/pip3 install --quiet requests' \
    >>"$LOG_FILE" 2>&1 || log_warn "Could not install 'requests' into Wazuh's Python; the integration may fail."

  # Edit ossec.conf inside the container.
  local tmp; tmp="$(mktemp)"
  docker exec "$c" cat /var/ossec/etc/ossec.conf >"$tmp" || return 1
  soc_register_integration "$tmp" || { rm -f "$tmp"; return 1; }
  docker cp "$tmp" "$c:/var/ossec/etc/ossec.conf" >/dev/null
  rm -f "$tmp"

  docker exec "$c" /var/ossec/bin/wazuh-control restart >/dev/null 2>&1 || true
}

# Add the <integration> block to an ossec.conf, replacing any previous one.
soc_register_integration() {
  local conf="$1"
  python3 - "$conf" "$HOOK_URL" "$IRIS_ADM_API_KEY" "$ALERT_LEVEL" <<'PY'
import re, sys
conf, hook, key, level = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
s = open(conf).read()

block = f"""
  <integration>
    <name>custom-wazuh_iris.py</name>
    <hook_url>{hook}</hook_url>
    <level>{level}</level>
    <api_key>{key}</api_key>
    <alert_format>json</alert_format>
  </integration>
"""

# Drop any existing custom-wazuh_iris integration so re-running is safe.
s = re.sub(
    r"\n?\s*<integration>\s*<name>custom-wazuh_iris\.py</name>.*?</integration>\n?",
    "\n",
    s,
    flags=re.S,
)

i = s.rfind("</ossec_config>")
if i == -1:
    sys.exit("ossec.conf has no </ossec_config> - refusing to edit it")
open(conf, "w").write(s[:i] + block + s[i:])
PY
}

log_step "Installing the integration"
if [ "${SOC_INSTALL_MODE:-docker}" = "native" ] && [ -d /var/ossec/integrations ]; then
  install_native || die "Could not install the integration on the host."
else
  install_docker || die "Could not install the integration in the container."
fi

cat <<EOT

  ${C_GREEN}Connected.${C_RESET} Wazuh alerts at level ${C_BOLD}${ALERT_LEVEL}${C_RESET} and above now open
  alerts in IRIS at https://${SOC_HOST}:${IRIS_PORT:-8445}/alerts

  They arrive as ${C_BOLD}alerts${C_RESET}, not cases. An analyst promotes what matters.
  Auto-creating a case per Wazuh alert is how you end up with four hundred
  open cases nobody reads.

  Watch it work:
    ./scripts/logs.sh wazuh.manager
    docker exec soc-wazuh-manager tail -f /var/ossec/logs/integrations.log

  Nothing arriving? The usual causes, in order:
    1. no alerts at level ${ALERT_LEVEL}+ yet - enrol an agent (docs/enroll-agents.md)
    2. 'requests' missing from Wazuh's bundled Python
    3. the API key in .env no longer matches the one in IRIS

EOT
