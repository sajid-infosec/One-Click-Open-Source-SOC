#!/usr/bin/env bash
# ===========================================================================
# One Click Open Source SOC - Linux installer
#
#   sudo ./install.sh                 interactive, native where native exists
#   sudo ./install.sh -y              take every default, no questions
#   sudo ./install.sh --mode docker   run the whole stack in containers
#   sudo ./install.sh --profile core  skip Shuffle, Grafana, Keycloak, Suricata
#
# Two modes:
#
#   native  Wazuh, Suricata, Grafana and Keycloak are installed as host
#           packages and services, the way you would build a real sensor.
#           DFIR-IRIS, IntelOwl, MISP and Shuffle run in containers, because
#           that is the only deployment method their maintainers support.
#           Debian and Ubuntu only.
#
#   docker  Everything in containers. Works on any distro, easiest to tear
#           down, and identical to what the macOS and Windows scripts run.
# ===========================================================================

set -o pipefail

SOC_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SOC_ROOT

# shellcheck source=lib/common.sh
. "$SOC_ROOT/lib/common.sh"
# shellcheck source=lib/preflight.sh
. "$SOC_ROOT/lib/preflight.sh"
# shellcheck source=lib/configure.sh
. "$SOC_ROOT/lib/configure.sh"
# shellcheck source=lib/docker-stack.sh
. "$SOC_ROOT/lib/docker-stack.sh"

usage() {
  cat <<'EOT'
One Click Open Source SOC - Linux installer

Usage: sudo ./install.sh [options]

  -y, --yes, --defaults   Accept every default. No prompts. Passwords are
                          generated and written to credentials.txt.
      --mode MODE         native | docker   (default: native on Debian and
                          Ubuntu, docker everywhere else)
      --profile PROFILE   full | core       (default: full, or core when the
                          machine has under 16 GB RAM)
      --timeout SECONDS   Seconds to wait on each prompt before taking the
                          default (default: 60)
      --env-file PATH     Use a different .env
      --reset             Ignore existing answers and start the interview over
      --no-pull           Do not pull container images (use what is cached)
  -h, --help              This text

Examples
  sudo ./install.sh                       first run, guided
  sudo ./install.sh -y --profile core     unattended, lighter stack
  sudo ./install.sh --mode docker         containers only
EOT
}

# --- args -------------------------------------------------------------------

SOC_MODE=""
_args=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --mode) shift; SOC_MODE="${1:-}" ;;
    *) _args+=("$1") ;;
  esac
  shift
done
[ "${#_args[@]}" -gt 0 ] && soc_parse_args "${_args[@]}"
[ "${SOC_SHOW_HELP:-0}" = "1" ] && { usage; exit 0; }

# --- go ---------------------------------------------------------------------

main() {
  log_banner
  : >"$LOG_FILE" 2>/dev/null || true
  log_info "Log: $LOG_FILE"

  [ "$(uname -s)" = "Linux" ] || die "This is the Linux installer. On macOS run ./install-macos.sh, on Windows run windows\\install-windows.ps1."
  preflight_root

  log_step "Preflight"
  preflight_os
  preflight_resources
  preflight_vm_max_map_count

  # Pick a mode if the operator did not.
  if [ -z "$SOC_MODE" ]; then
    case "${SOC_DISTRO:-}:${SOC_DISTRO_FAMILY:-}" in
      ubuntu:*|debian:*|*:*debian*|*:*ubuntu*) SOC_MODE="native" ;;
      *)
        SOC_MODE="docker"
        log_info "Native packages are only maintained here for Debian and Ubuntu."
        log_info "Falling back to --mode docker, which works on any distro."
        ;;
    esac
  fi

  case "$SOC_MODE" in
    native|docker) ;;
    *) die "Unknown mode '$SOC_MODE'. Use --mode native or --mode docker." ;;
  esac
  SOC_INSTALL_MODE="$SOC_MODE"
  export SOC_INSTALL_MODE
  log_ok "Install mode: $SOC_MODE"

  # Docker is needed in both modes - four of the nine components have no
  # maintained native packaging anywhere.
  if ! preflight_docker; then
    if [ "$SOC_MODE" = "docker" ]; then
      die "Docker is required for --mode docker."
    fi
    log_warn "Docker is unavailable. IRIS, IntelOwl, MISP and Shuffle all need it."
    ask_yesno SOC_INSTALL_DOCKER "Install Docker Engine now" "yes"
    if is_yes "$SOC_INSTALL_DOCKER"; then
      soc_install_docker || die "Docker installation failed."
      preflight_docker || die "Docker still not usable after install."
    else
      die "Cannot continue without Docker."
    fi
  fi

  soc_interview

  # Re-export everything the compose file and stage scripts read.
  load_env "$ENV_FILE"

  if [ "$SOC_MODE" = "docker" ]; then
    preflight_ports "$WAZUH_DASHBOARD_PORT" "$WAZUH_INDEXER_PORT" "$IRIS_PORT" \
                    "$INTELOWL_PORT" "$MISP_HTTPS_PORT" "$GRAFANA_PORT" "$KEYCLOAK_PORT" || true
    soc_generate_certs        || die "Certificate generation failed."
    soc_render_internal_users || die "Could not prepare indexer users."
    soc_generate_iris_cert    || die "IRIS certificate generation failed."
    soc_render_keycloak_realm
    soc_pull_images
    soc_stack_up              || die "Stack failed to start."
    soc_intelowl_up           || log_warn "IntelOwl did not come up cleanly; the rest of the stack is unaffected."
    soc_wait_for_stack
  else
    # shellcheck source=linux/native-install.sh
    . "$SOC_ROOT/linux/native-install.sh"
    soc_native_install
  fi

  soc_write_credentials
  soc_print_summary
  log_ok "Done. Full log in $LOG_FILE"
}

# Docker Engine via the official convenience script, which is the method
# Docker themselves publish for exactly this situation.
soc_install_docker() {
  log_step "Installing Docker Engine"
  local tmp; tmp="$(mktemp)"
  if ! curl -fsSL https://get.docker.com -o "$tmp"; then
    log_error "Could not download the Docker install script."
    rm -f "$tmp"; return 1
  fi
  sh "$tmp" || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  systemctl enable --now docker >/dev/null 2>&1 || true
  # Let the invoking user run docker without sudo next time.
  if [ -n "${SUDO_USER:-}" ]; then
    usermod -aG docker "$SUDO_USER" 2>/dev/null \
      && log_info "Added $SUDO_USER to the docker group (log out and back in to use it)."
  fi
  log_ok "Docker installed"
}

main "$@"
