#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# Wire IntelOwl into DFIR-IRIS.
#
#   ./scripts/link-iris-intelowl.sh
#   ./scripts/link-iris-intelowl.sh --token <intelowl-api-token>
#
# IRIS ships the IntelOwl module inside its app image already; what it needs
# is an IntelOwl API token and the URL. This script mints the token for you
# (IntelOwl has no CLI for it, so we go through Django), checks it works, and
# prints the two fields to paste into the IRIS module screen.
#
# Why the last step is manual: IRIS stores module configuration in its own
# database behind an authenticated UI, and it has no documented API for
# writing module settings. Automating it would mean poking at internals that
# upstream is free to change without warning. Two fields, once.
# ---------------------------------------------------------------------------
set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export SOC_ROOT
# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"

TOKEN=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --token) shift; TOKEN="${1:-}" ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) printf 'Unknown option: %s\n' "$1" >&2; exit 2 ;;
  esac
  shift
done

[ -f "$ENV_FILE" ] || die "No .env found. Run the installer first."
load_env "$ENV_FILE"

HOST="${SOC_HOST:-localhost}"
IO_URL="http://${HOST}:${INTELOWL_PORT:-8001}"

# --- is IntelOwl actually up? ----------------------------------------------

log_step "Checking IntelOwl"
if ! curl -sS -o /dev/null --max-time 10 "$IO_URL"; then
  die "Cannot reach IntelOwl at $IO_URL. Start it with ./scripts/start.sh."
fi
log_ok "IntelOwl responding at $IO_URL"

# --- mint an API token ------------------------------------------------------

if [ -z "$TOKEN" ]; then
  log_step "Creating an API token"
  docker inspect intelowl_uwsgi >/dev/null 2>&1 \
    || die "Container intelowl_uwsgi not found. Is IntelOwl running?"

  # django-rest-durin issues tokens against a named Client. IntelOwl's own
  # API-access client is "PyIntelOwl" with a 10-year TTL; we reuse it rather
  # than inventing a second one.
  TOKEN="$(docker exec -i \
      -e SOC_IO_USER="${INTELOWL_ADMIN_USER:-admin}" \
      intelowl_uwsgi python3 manage.py shell 2>/dev/null <<'PY' | tr -d '\r' | tail -n1
import os
from django.contrib.auth import get_user_model
from durin.models import AuthToken, Client

User = get_user_model()
user = User.objects.filter(username=os.environ["SOC_IO_USER"]).first()
if user is None:
    print("ERR_NO_USER")
else:
    client, _ = Client.objects.get_or_create(name="PyIntelOwl")
    token = AuthToken.objects.filter(user=user, client=client).first()
    if token is None:
        token = AuthToken.objects.create(user=user, client=client)
    print(token.token)
PY
)"

  case "$TOKEN" in
    ""|ERR_NO_USER|*Error*|*Traceback*)
      log_warn "Could not mint a token automatically."
      log_warn "Create one in the IntelOwl UI: your user menu > API Access/Sessions."
      ask TOKEN "IntelOwl API token" "" || true
      ;;
    *) log_ok "Token issued for ${INTELOWL_ADMIN_USER:-admin}" ;;
  esac
fi

[ -n "$TOKEN" ] || die "No API token - nothing to configure."

# --- verify it -------------------------------------------------------------

log_step "Verifying the token"
code="$(curl -sS -o /dev/null -w '%{http_code}' --max-time 15 \
  -H "Authorization: Token ${TOKEN}" "${IO_URL}/api/jobs" 2>/dev/null)"

case "$code" in
  200) log_ok "IntelOwl accepted the token" ;;
  401|403) die "IntelOwl rejected the token (HTTP $code)." ;;
  000) die "Could not reach the IntelOwl API." ;;
  *) log_warn "Unexpected response (HTTP $code) - continuing." ;;
esac

# --- can IRIS reach IntelOwl? ----------------------------------------------

log_step "Checking IRIS can reach IntelOwl"
if docker inspect soc-iris-worker >/dev/null 2>&1; then
  if docker exec soc-iris-worker sh -c \
      'curl -sS -o /dev/null --max-time 8 http://nginx/ 2>/dev/null || curl -sS -o /dev/null --max-time 8 http://intelowl_nginx/ 2>/dev/null'; then
    log_ok "The IRIS worker can reach IntelOwl over the SOC network"
    INTERNAL_URL="http://intelowl_nginx"
  else
    log_warn "The IRIS worker could not reach IntelOwl by container name."
    log_warn "Use the host URL below instead; both are on the same network only"
    log_warn "if IntelOwl was started by this project's installer."
    INTERNAL_URL="$IO_URL"
  fi
else
  INTERNAL_URL="$IO_URL"
fi

# Persist for reference and for scripts/status.sh.
if ! grep -q '^INTELOWL_API_TOKEN=' "$ENV_FILE" 2>/dev/null; then
  printf 'INTELOWL_API_TOKEN="%s"\n' "$TOKEN" >>"$ENV_FILE"
fi
{
  printf '\nIntelOwl API token (for the IRIS module)\n'
  printf '  url:   %s\n' "$INTERNAL_URL"
  printf '  token: %s\n' "$TOKEN"
} >>"$CRED_FILE" 2>/dev/null || true

cat <<EOT

  ${C_BOLD}Last step, in the IRIS UI${C_RESET} - https://${HOST}:${IRIS_PORT:-8445}

    1. Log in as ${IRIS_ADM_USERNAME:-administrator}
    2. Advanced > Modules
    3. The IntelOwl module ships preinstalled. Open its configuration and set:

         IntelOwl URL     ${C_BOLD}${INTERNAL_URL}${C_RESET}
         IntelOwl API key ${C_BOLD}${TOKEN}${C_RESET}

    4. Save, then open any case, add an IOC, and the module appears under
       the IOC's actions.

  Both values are appended to credentials.txt so you are not scrolling back
  through this output later.

  ${C_DIM}Before you enable every analyzer: IntelOwl ships a lot of them, and the
  ones needing API keys you do not have will fail on every job. Turn on two
  or three that work without a key first - a queue full of failures teaches
  analysts to ignore the queue.${C_RESET}

EOT
