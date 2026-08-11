#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Pull IP indicators from MISP into a Wazuh CDB list.
#
#   ./scripts/sync-misp-to-wazuh.sh
#   ./scripts/sync-misp-to-wazuh.sh --max-age 7
#   ./scripts/sync-misp-to-wazuh.sh --tag 'tlp:white'
#
# Design note, and it is the whole point of this script:
#
#   Only indicators that are published, IDS-flagged and not expired make it
#   into the list. Rule 100020 then fires at level 10 - enrichment, not an
#   automatic block. Wiring a raw feed straight into an active response is
#   how a SOC teaches itself to distrust its own alerts.
#
# Run it on a schedule once you trust the output:
#   0 * * * * /path/to/scripts/sync-misp-to-wazuh.sh >> /var/log/misp-sync.log 2>&1
# ---------------------------------------------------------------------------
set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SOC_ROOT
# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"

MAX_AGE_DAYS="${MAX_AGE_DAYS:-30}"
MISP_TAG="${MISP_TAG:-}"
while [ "$#" -gt 0 ]; do
  case "$1" in
    --max-age) shift; MAX_AGE_DAYS="${1:-30}" ;;
    --tag)     shift; MISP_TAG="${1:-}" ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

[ -f "$ENV_FILE" ] || die "No .env found. Run the installer first."
load_env "$ENV_FILE"
require_cmd curl
require_cmd jq "On Debian/Ubuntu: sudo apt-get install jq"

MISP_URL="${MISP_BASE_URL:-https://${SOC_HOST}:${MISP_HTTPS_PORT:-8444}}"
[ -n "${MISP_ADMIN_KEY:-}" ] || die "MISP_ADMIN_KEY is not set in .env."

LIST_NAME="misp-ioc-ip"
TMP="$(mktemp)"
trap 'rm -f "$TMP"' EXIT

log_step "Fetching indicators from MISP"
log_info "$MISP_URL (published, to_ids, last ${MAX_AGE_DAYS}d${MISP_TAG:+, tag $MISP_TAG})"

# restSearch is the supported bulk export endpoint.
QUERY="$(jq -nc --arg age "${MAX_AGE_DAYS}d" --arg tag "$MISP_TAG" '
  {
    returnFormat: "json",
    type: ["ip-src","ip-dst"],
    to_ids: true,
    published: true,
    enforceWarninglist: true,
    includeEventTags: true,
    last: $age,
    limit: 10000
  }
  | if $tag != "" then .tags = [$tag] else . end
')"

if ! curl -ksS --max-time 120 \
    -H "Authorization: ${MISP_ADMIN_KEY}" \
    -H "Accept: application/json" \
    -H "Content-Type: application/json" \
    -X POST "${MISP_URL}/attributes/restSearch" \
    -d "$QUERY" -o "$TMP"; then
  die "Could not reach MISP. Check the URL and the API key in .env."
fi

if ! jq -e '.response.Attribute' "$TMP" >/dev/null 2>&1; then
  log_error "MISP returned an unexpected payload:"
  head -c 400 "$TMP" >&2; printf '\n'
  die "Aborting rather than writing a broken list."
fi

# enforceWarninglist above already drops the obvious own-goals (RFC1918,
# CDN ranges, root DNS). This second pass drops anything still private.
#
# A read loop rather than mapfile, because macOS still ships bash 3.2.
IOCS=()
while IFS= read -r line; do
  [ -n "$line" ] && IOCS+=("$line")
done < <(
  jq -r '.response.Attribute[] | .value' "$TMP" \
  | grep -Ev '^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|0\.|255\.)' \
  | sort -u
)

COUNT="${#IOCS[@]}"
if [ "$COUNT" -eq 0 ]; then
  log_warn "No indicators matched. Nothing written."
  log_warn "A brand new MISP has no events - add a feed and publish it first."
  exit 0
fi
log_ok "$COUNT unique indicators after filtering"

# --- write the CDB list -----------------------------------------------------

LIST_BODY="$(printf '%s:\n' "${IOCS[@]}")"

install_list_native() {
  local dir=/var/ossec/etc/lists
  [ -d "$dir" ] || return 1
  [ -w "$dir" ] || { log_error "Need root to write $dir. Re-run with sudo."; return 1; }
  printf '%s' "$LIST_BODY" >"$dir/$LIST_NAME"
  chown wazuh:wazuh "$dir/$LIST_NAME" 2>/dev/null || true

  # Register the list in ossec.conf if it is not there yet.
  local conf=/var/ossec/etc/ossec.conf
  if ! grep -q "etc/lists/$LIST_NAME" "$conf" 2>/dev/null; then
    cp "$conf" "${conf}.bak.$(date +%s)"
    python3 - "$conf" "$LIST_NAME" <<'PY'
import re, sys
conf, name = sys.argv[1], sys.argv[2]
s = open(conf).read()
entry = f"    <list>etc/lists/{name}</list>\n"
m = re.search(r"(<ruleset>)(.*?)(</ruleset>)", s, re.S)
if m:
    s = s[:m.end(2)] + entry + s[m.end(2):]
    open(conf, "w").write(s)
PY
    log_ok "Registered the list in ossec.conf"
  fi

  local maker
  for maker in /var/ossec/bin/wazuh-makelists /var/ossec/bin/ossec-makelists; do
    [ -x "$maker" ] && { "$maker" >/dev/null 2>&1 && break; }
  done
  systemctl restart wazuh-manager >/dev/null 2>&1 || /var/ossec/bin/wazuh-control restart >/dev/null 2>&1 || true
}

install_list_docker() {
  local container="${WAZUH_MANAGER_CONTAINER:-soc-wazuh-manager}"
  docker inspect "$container" >/dev/null 2>&1 || { log_error "Container $container not found."; return 1; }

  printf '%s' "$LIST_BODY" | docker exec -i "$container" \
    sh -c "cat > /var/ossec/etc/lists/$LIST_NAME && chown wazuh:wazuh /var/ossec/etc/lists/$LIST_NAME" || return 1

  if ! docker exec "$container" grep -q "etc/lists/$LIST_NAME" /var/ossec/etc/ossec.conf 2>/dev/null; then
    docker exec "$container" sh -c \
      "sed -i 's|</ruleset>|  <list>etc/lists/$LIST_NAME</list>\n  </ruleset>|' /var/ossec/etc/ossec.conf" \
      && log_ok "Registered the list in ossec.conf"
  fi

  docker exec "$container" sh -c \
    '/var/ossec/bin/wazuh-makelists >/dev/null 2>&1 || /var/ossec/bin/ossec-makelists >/dev/null 2>&1 || true'
  docker exec "$container" /var/ossec/bin/wazuh-control restart >/dev/null 2>&1 || true
}

log_step "Installing the CDB list"
if [ "${SOC_INSTALL_MODE:-docker}" = "native" ] && [ -d /var/ossec/etc/lists ]; then
  install_list_native || die "Could not install the list on the host."
else
  install_list_docker || die "Could not install the list in the container."
fi

cat <<EOT

  ${C_GREEN}Done.${C_RESET} $COUNT indicators are now in etc/lists/$LIST_NAME.

  Rule 100001 in docker/config/wazuh/rules/local_rules.xml matches against
  it at ${C_BOLD}level 10${C_RESET} - it raises a case, it does not block. Promote an
  indicator to an active response only once you have watched it behave.

EOT
