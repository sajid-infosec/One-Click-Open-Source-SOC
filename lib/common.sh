#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# One Click Open Source SOC - shared shell library
#
# Provides the prompt-with-default engine, logging, password generation and
# the .env contract that every installer (Linux native, macOS Docker) shares.
#
# Design rule: NOTHING here may block forever. Every prompt has a default and
# a timeout, so `bash install.sh` completes unattended on a CI runner or when
# the operator walks away mid-run.
# ---------------------------------------------------------------------------

# Guard against double-sourcing.
[ -n "${_SOC_COMMON_SOURCED:-}" ] && return 0
_SOC_COMMON_SOURCED=1

# --- paths -----------------------------------------------------------------

# Resolve the repo root from this file's location, following symlinks.
_soc_self="${BASH_SOURCE[0]}"
while [ -L "$_soc_self" ]; do
  _soc_link="$(readlink "$_soc_self")"
  case "$_soc_link" in
    /*) _soc_self="$_soc_link" ;;
    *)  _soc_self="$(dirname "$_soc_self")/$_soc_link" ;;
  esac
done
SOC_ROOT="${SOC_ROOT:-$(cd "$(dirname "$_soc_self")/.." && pwd)}"
unset _soc_self _soc_link

export SOC_ROOT
ENV_FILE="${ENV_FILE:-$SOC_ROOT/.env}"
CRED_FILE="${CRED_FILE:-$SOC_ROOT/credentials.txt}"
LOG_FILE="${LOG_FILE:-$SOC_ROOT/install.log}"

# --- behaviour flags -------------------------------------------------------

# ASSUME_DEFAULTS=1  -> never prompt, take every default (same as --defaults/-y)
# PROMPT_TIMEOUT=N   -> seconds to wait on each prompt before taking the default
ASSUME_DEFAULTS="${ASSUME_DEFAULTS:-0}"
PROMPT_TIMEOUT="${PROMPT_TIMEOUT:-60}"

# --- colours ---------------------------------------------------------------

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && command -v tput >/dev/null 2>&1 && [ "$(tput colors 2>/dev/null || echo 0)" -ge 8 ]; then
  C_RESET="$(tput sgr0)"; C_BOLD="$(tput bold)"; C_DIM="$(tput dim)"
  C_RED="$(tput setaf 1)"; C_GREEN="$(tput setaf 2)"; C_YELLOW="$(tput setaf 3)"
  C_BLUE="$(tput setaf 4)"; C_CYAN="$(tput setaf 6)"
else
  C_RESET=""; C_BOLD=""; C_DIM=""; C_RED=""; C_GREEN=""; C_YELLOW=""; C_BLUE=""; C_CYAN=""
fi

# --- logging ---------------------------------------------------------------

_log_raw() {
  # Append to the install log without colour codes.
  [ -n "${LOG_FILE:-}" ] || return 0
  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || return 0
  printf '%s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$*" >>"$LOG_FILE" 2>/dev/null || true
}

log_info()  { printf '%s\n' "${C_BLUE}  ->${C_RESET} $*";                 _log_raw "INFO  $*"; }
log_ok()    { printf '%s\n' "${C_GREEN}  ok${C_RESET} $*";                _log_raw "OK    $*"; }
log_warn()  { printf '%s\n' "${C_YELLOW}warn${C_RESET} $*" >&2;           _log_raw "WARN  $*"; }
log_error() { printf '%s\n' "${C_RED} err${C_RESET} $*" >&2;              _log_raw "ERROR $*"; }
log_skip()  { printf '%s\n' "${C_DIM}skip  $*${C_RESET}";                 _log_raw "SKIP  $*"; }

log_step() {
  printf '\n%s\n' "${C_BOLD}${C_CYAN}==> $*${C_RESET}"
  _log_raw "STEP  $*"
}

log_banner() {
  printf '\n%s\n' "${C_BOLD}${C_CYAN}"
  cat <<'BANNER'
   ___             ___ _ _   _       ___  ___   ___
  / _ \ _ _  ___  / __| (_)_| |_    / __|/ _ \ / __|
 | (_) | ' \/ -_)| (__| | / _| / /  \__ \ (_) | (__
  \___/|_||_\___| \___|_|_\__|_\_\  |___/\___/ \___|
BANNER
  printf '%s\n' "${C_RESET}${C_DIM}  One Click Open Source SOC - Wazuh . Suricata . TheHive . Cortex"
  printf '%s\n\n' "  MISP . Shuffle . Grafana . Keycloak${C_RESET}"
}

die() { log_error "$*"; exit 1; }

# --- small utilities -------------------------------------------------------

have_cmd() { command -v "$1" >/dev/null 2>&1; }

require_cmd() {
  have_cmd "$1" || die "Required command '$1' not found. ${2:-Install it and re-run.}"
}

is_tty() { [ -t 0 ] && [ -t 1 ]; }

# Portable in-place sed (GNU vs BSD).
sed_i() {
  if sed --version >/dev/null 2>&1; then sed -i "$@"; else sed -i '' "$@"; fi
}

# Generate an alphanumeric password. Alphanumeric on purpose: these values land
# in YAML, JDBC URLs, .env files and JVM args, and shell-special characters in
# any one of those is a support ticket waiting to happen.
gen_password() {
  local len="${1:-24}"
  if have_cmd openssl; then
    openssl rand -base64 $((len * 2)) | tr -dc 'A-Za-z0-9' | head -c "$len"
  elif [ -r /dev/urandom ]; then
    LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c "$len"
  else
    # Last resort. Deliberately noisy - we do not want this silently used.
    log_warn "No openssl and no /dev/urandom; falling back to a weak password source."
    printf 'soc%s' "$(date +%s%N | tail -c $((len - 2)))"
  fi
  printf '\n'
}

# Like gen_password, but guaranteed to satisfy a mixed-case-plus-digit policy.
# DFIR-IRIS seeds its default policy at 12 characters with at least one upper,
# one lower and one digit; a random alphanumeric string almost always passes,
# and "almost always" is not good enough for an unattended installer.
gen_password_policy() {
  local len="${1:-24}" pw tries=0
  while [ "$tries" -lt 20 ]; do
    tries=$((tries + 1))
    pw="$(gen_password "$len")"
    printf '%s' "$pw" | grep -q '[A-Z]' || continue
    printf '%s' "$pw" | grep -q '[a-z]' || continue
    printf '%s' "$pw" | grep -q '[0-9]' || continue
    printf '%s\n' "$pw"
    return 0
  done
  # Deterministic fallback so we can never loop forever.
  printf 'Soc%sA1\n' "$(gen_password $((len - 5)))"
}

# Lowercase alphanumeric only. IntelOwl validates DJANGO_SECRET against
# ^[a-z0-9!@#$%^&*(-_=+)]{50,}$ and regenerates it if the check fails, which
# would silently invalidate every session on restart. Sticking to the
# lowercase-alphanumeric subset satisfies the check and survives being
# written into .env, YAML and a shell environment without quoting games.
gen_lower_alnum() {
  local len="${1:-50}"
  if have_cmd openssl; then
    openssl rand -hex "$len" | cut -c1-"$len"
  elif [ -r /dev/urandom ]; then
    LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c "$len"
    printf '\n'
  else
    log_warn "No openssl and no /dev/urandom; using a weak secret source."
    printf 'soc%s\n' "$(date +%s%N)"
  fi
}

# Best-effort primary IPv4 of this host, used as the default listen address.
detect_ip() {
  local ip=""
  case "$(uname -s)" in
    Linux)
      if have_cmd ip; then
        ip="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="src"){print $(i+1); exit}}')"
      fi
      [ -z "$ip" ] && have_cmd hostname && ip="$(hostname -I 2>/dev/null | awk '{print $1}')"
      ;;
    Darwin)
      local iface
      iface="$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')"
      [ -n "$iface" ] && ip="$(ipconfig getifaddr "$iface" 2>/dev/null)"
      [ -z "$ip" ] && ip="$(ipconfig getifaddr en0 2>/dev/null)"
      [ -z "$ip" ] && ip="$(ipconfig getifaddr en1 2>/dev/null)"
      ;;
  esac
  printf '%s\n' "${ip:-127.0.0.1}"
}

# Default network interface, used for Suricata's capture interface.
detect_iface() {
  local iface=""
  case "$(uname -s)" in
    Linux)  have_cmd ip && iface="$(ip -4 route show default 2>/dev/null | awk '/default/{print $5; exit}')" ;;
    Darwin) iface="$(route -n get default 2>/dev/null | awk '/interface:/{print $2; exit}')" ;;
  esac
  printf '%s\n' "${iface:-eth0}"
}

# Total RAM in whole gigabytes.
detect_ram_gb() {
  local kb=0 bytes=0
  case "$(uname -s)" in
    Linux)  kb="$(awk '/MemTotal/{print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
            printf '%s\n' $(( kb / 1024 / 1024 )) ;;
    Darwin) bytes="$(sysctl -n hw.memsize 2>/dev/null || echo 0)"
            printf '%s\n' $(( bytes / 1024 / 1024 / 1024 )) ;;
    *)      printf '0\n' ;;
  esac
}

detect_cpus() {
  if have_cmd nproc; then nproc
  elif have_cmd sysctl; then sysctl -n hw.ncpu 2>/dev/null || echo 2
  else echo 2
  fi
}

# --- validation ------------------------------------------------------------

valid_ipv4() {
  local ip="$1" o
  case "$ip" in
    *[!0-9.]*|"") return 1 ;;
  esac
  [ "$(printf '%s' "$ip" | tr -cd '.' | wc -c)" -eq 3 ] || return 1
  local IFS=.
  # shellcheck disable=SC2086
  set -- $ip
  for o in "$@"; do
    [ -n "$o" ] || return 1
    [ "$o" -ge 0 ] 2>/dev/null && [ "$o" -le 255 ] 2>/dev/null || return 1
  done
  return 0
}

valid_host() {
  # Accept an IPv4 address or a plausible DNS name.
  valid_ipv4 "$1" && return 0
  printf '%s' "$1" | grep -Eq '^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$'
}

valid_port() {
  case "$1" in
    ""|*[!0-9]*) return 1 ;;
  esac
  [ "$1" -ge 1 ] && [ "$1" -le 65535 ]
}

# --- the prompt engine -----------------------------------------------------
#
#   ask VARNAME "Question" "default" [validator]
#
# Resolution order:
#   1. Value already exported (from .env or the operator's environment) wins.
#   2. --defaults / non-interactive shell -> the default, no prompt.
#   3. Interactive prompt, Enter or a PROMPT_TIMEOUT-second silence -> default.
#
# `validator` is an optional function name; on failure the operator is
# re-prompted (up to 3 times) and then the default is used.

ask() {
  local var="$1" question="$2" default="$3" validator="${4:-}"
  local current reply tries=0

  eval "current=\${$var:-}"
  if [ -n "$current" ]; then
    log_skip "$question -> using existing value from environment"
    return 0
  fi

  if [ "$ASSUME_DEFAULTS" = "1" ] || ! is_tty; then
    printf -v "$var" '%s' "$default"
    export "${var?}"
    printf '%s %s\n' "${C_DIM}  $question${C_RESET}" "${C_DIM}[$default]${C_RESET}"
    return 0
  fi

  while [ "$tries" -lt 3 ]; do
    tries=$((tries + 1))
    reply=""
    if ! read -r -t "$PROMPT_TIMEOUT" -p "$(printf '%s' "${C_BOLD}?${C_RESET} $question ${C_DIM}[$default]${C_RESET}: ")" reply; then
      printf '\n'
      log_info "No input after ${PROMPT_TIMEOUT}s - using default."
      reply=""
    fi
    [ -z "$reply" ] && reply="$default"
    if [ -z "$validator" ] || "$validator" "$reply"; then
      printf -v "$var" '%s' "$reply"
      export "${var?}"
      return 0
    fi
    log_warn "'$reply' is not valid here. Try again, or press Enter for the default."
  done

  log_warn "Too many invalid entries - falling back to the default ($default)."
  printf -v "$var" '%s' "$default"
  export "${var?}"
}

# ask_secret VARNAME "Question" [default]
# With no default, a fresh 24-character random password is generated. That is
# the "default value" for every credential in this project: strong and unique
# per install, never a shipped constant.
ask_secret() {
  local var="$1" question="$2" default="${3:-}"
  local current reply

  eval "current=\${$var:-}"
  if [ -n "$current" ]; then
    log_skip "$question -> using existing value from environment"
    return 0
  fi

  [ -z "$default" ] && default="$(gen_password 24)"

  if [ "$ASSUME_DEFAULTS" = "1" ] || ! is_tty; then
    printf -v "$var" '%s' "$default"
    export "${var?}"
    printf '%s %s\n' "${C_DIM}  $question${C_RESET}" "${C_DIM}[auto-generated]${C_RESET}"
    return 0
  fi

  if ! read -r -s -t "$PROMPT_TIMEOUT" \
      -p "$(printf '%s' "${C_BOLD}?${C_RESET} $question ${C_DIM}[Enter = auto-generate]${C_RESET}: ")" reply; then
    reply=""
  fi
  printf '\n'
  [ -z "$reply" ] && { reply="$default"; log_info "Auto-generated. It will be written to credentials.txt."; }
  printf -v "$var" '%s' "$reply"
  export "${var?}"
}

# ask_yesno VARNAME "Question" "yes"|"no"  -> sets VARNAME to yes|no
ask_yesno() {
  local var="$1" question="$2" default="${3:-yes}" reply current

  eval "current=\${$var:-}"
  if [ -n "$current" ]; then
    log_skip "$question -> using existing value ($current)"
    return 0
  fi

  if [ "$ASSUME_DEFAULTS" = "1" ] || ! is_tty; then
    printf -v "$var" '%s' "$default"
    export "${var?}"
    printf '%s %s\n' "${C_DIM}  $question${C_RESET}" "${C_DIM}[$default]${C_RESET}"
    return 0
  fi

  local hint="[Y/n]"; [ "$default" = "no" ] && hint="[y/N]"
  if ! read -r -t "$PROMPT_TIMEOUT" -p "$(printf '%s' "${C_BOLD}?${C_RESET} $question ${C_DIM}$hint${C_RESET}: ")" reply; then
    printf '\n'; reply=""
  fi
  case "$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]')" in
    y|yes) reply="yes" ;;
    n|no)  reply="no" ;;
    *)     reply="$default" ;;
  esac
  printf -v "$var" '%s' "$reply"
  export "${var?}"
}

is_yes() { [ "${1:-no}" = "yes" ]; }

# --- .env handling ---------------------------------------------------------

# Load an existing .env so re-running an installer is idempotent and never
# re-asks a question the operator already answered.
load_env() {
  local file="${1:-$ENV_FILE}"
  [ -f "$file" ] || return 0
  log_info "Reading previous answers from $(basename "$file")"
  local line key value
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in ''|'#'*) continue ;; esac
    key="${line%%=*}"
    value="${line#*=}"
    case "$key" in *[!A-Za-z0-9_]*|'') continue ;; esac
    # Strip one layer of surrounding quotes.
    value="${value%\"}"; value="${value#\"}"
    eval "export $key=\"\$value\""
  done <"$file"
}

env_put() {
  # env_put KEY VALUE - append a quoted assignment to the staged env buffer
  printf '%s="%s"\n' "$1" "$2" >>"$_SOC_ENV_BUF"
}

env_begin() { _SOC_ENV_BUF="$(mktemp)"; }

env_comment() { printf '%s\n' "$*" >>"$_SOC_ENV_BUF"; }

env_commit() {
  local file="${1:-$ENV_FILE}"
  mv "$_SOC_ENV_BUF" "$file"
  chmod 600 "$file"
  log_ok "Wrote $file (mode 600)"
}

# --- readiness helpers -----------------------------------------------------

# wait_for_http URL TIMEOUT_SECONDS [LABEL]
wait_for_http() {
  local url="$1" timeout="${2:-180}" label="${3:-$1}"
  local waited=0 interval=5
  printf '%s' "${C_DIM}  waiting for $label ${C_RESET}"
  while [ "$waited" -lt "$timeout" ]; do
    if curl -ksS -o /dev/null --max-time 5 "$url" 2>/dev/null; then
      printf '%s\n' "${C_GREEN} up${C_RESET}"
      return 0
    fi
    printf '.'
    sleep "$interval"
    waited=$((waited + interval))
  done
  printf '%s\n' "${C_YELLOW} still starting${C_RESET}"
  return 1
}

# wait_for_port HOST PORT TIMEOUT [LABEL]
wait_for_port() {
  local host="$1" port="$2" timeout="${3:-120}" label="${4:-$1:$2}"
  local waited=0
  printf '%s' "${C_DIM}  waiting for $label ${C_RESET}"
  while [ "$waited" -lt "$timeout" ]; do
    if (exec 3<>"/dev/tcp/$host/$port") 2>/dev/null; then
      exec 3>&- 2>/dev/null || true
      printf '%s\n' "${C_GREEN} up${C_RESET}"
      return 0
    fi
    printf '.'
    sleep 3
    waited=$((waited + 3))
  done
  printf '%s\n' "${C_YELLOW} still starting${C_RESET}"
  return 1
}

port_in_use() {
  local port="$1"
  if have_cmd ss; then ss -ltn 2>/dev/null | awk '{print $4}' | grep -Eq "[:.]${port}\$"
  elif have_cmd lsof; then lsof -iTCP:"$port" -sTCP:LISTEN -n -P >/dev/null 2>&1
  elif have_cmd netstat; then netstat -an 2>/dev/null | grep -Eq "[:.]${port}[[:space:]].*LISTEN"
  else return 1
  fi
}

# --- credentials file ------------------------------------------------------

cred_begin() {
  : >"$CRED_FILE"
  chmod 600 "$CRED_FILE"
  {
    echo "One Click Open Source SOC - credentials"
    echo "Generated: $(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "Host:      ${SOC_HOST:-unknown}"
    echo
    echo "Keep this file out of version control. It is already in .gitignore."
    echo "-------------------------------------------------------------------"
    echo
  } >>"$CRED_FILE"
}

cred_add() {
  # cred_add "Service" "URL" "user" "password"
  {
    printf '%s\n' "$1"
    printf '  url:      %s\n' "$2"
    printf '  username: %s\n' "$3"
    printf '  password: %s\n\n' "$4"
  } >>"$CRED_FILE"
}

cred_note() { printf '%s\n' "$*" >>"$CRED_FILE"; }

# --- arg parsing shared by both shell installers ---------------------------

soc_parse_args() {
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -y|--yes|--defaults)  ASSUME_DEFAULTS=1 ;;
      --timeout)            shift; PROMPT_TIMEOUT="${1:-60}" ;;
      --profile)            shift; SOC_PROFILE="${1:-full}" ;;
      --env-file)           shift; ENV_FILE="${1:-$ENV_FILE}" ;;
      --reset)              SOC_RESET=1 ;;
      --no-pull)            SOC_NO_PULL=1 ;;
      -h|--help)            SOC_SHOW_HELP=1 ;;
      *) log_warn "Unknown option: $1" ;;
    esac
    shift
  done
  # Exported so the stage scripts, compose and the interview all see them.
  export ASSUME_DEFAULTS PROMPT_TIMEOUT ENV_FILE
  export SOC_PROFILE="${SOC_PROFILE:-}"
  export SOC_RESET="${SOC_RESET:-0}"
  export SOC_NO_PULL="${SOC_NO_PULL:-0}"
  export SOC_SHOW_HELP="${SOC_SHOW_HELP:-0}"
}
