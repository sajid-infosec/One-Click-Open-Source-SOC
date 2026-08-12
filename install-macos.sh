#!/usr/bin/env bash
# ===========================================================================
# One Click Open Source SOC - macOS installer
#
#   ./install-macos.sh                interactive
#   ./install-macos.sh -y             take every default, no questions
#   ./install-macos.sh --profile core lighter stack for a 16 GB laptop
#
# macOS runs the whole stack in Docker Desktop. There is no native path
# here and that is not a shortcut: Wazuh's indexer, DFIR-IRIS, IntelOwl and
# MISP have no supported macOS packages, so a "native" macOS install would
# be a pile of Homebrew formulae nobody upstream tests.
#
# No sudo required. Everything lives in Docker Desktop's VM.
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
One Click Open Source SOC - macOS installer

Usage: ./install-macos.sh [options]

  -y, --yes, --defaults   Accept every default. No prompts.
      --profile PROFILE   full | core  (default: full, or core under 16 GB)
      --timeout SECONDS   Prompt timeout before the default is taken (60)
      --env-file PATH     Use a different .env
      --reset             Start the interview over
      --no-pull           Do not pull images, use what is cached
  -h, --help              This text

Before you start
  1. Install Docker Desktop:  https://docs.docker.com/desktop/install/mac-install/
  2. Docker Desktop > Settings > Resources
       Memory  16 GB or more for --profile full (24 GB is comfortable)
       Disk    60 GB or more
  3. Apple Silicon: most images here are multi-arch. If one is not, enable
     Settings > General > "Use Rosetta for x86_64/amd64 emulation".
EOT
}

soc_parse_args "$@"
[ "${SOC_SHOW_HELP:-0}" = "1" ] && { usage; exit 0; }

main() {
  log_banner
  : >"$LOG_FILE" 2>/dev/null || true
  log_info "Log: $LOG_FILE"

  [ "$(uname -s)" = "Darwin" ] || die "This is the macOS installer. On Linux run ./install.sh."

  if [ "$(id -u)" -eq 0 ]; then
    die "Do not run this with sudo. Docker Desktop runs as your user, and root-owned files here will break the next run."
  fi

  log_step "Preflight"
  preflight_os
  preflight_resources

  if ! preflight_docker; then
    cat <<'EOT'

  Docker Desktop is required. Install it, start it, wait for the whale in
  the menu bar to stop animating, then run this script again.

      https://docs.docker.com/desktop/install/mac-install/

  Or with Homebrew:

      brew install --cask docker && open -a Docker

EOT
    exit 1
  fi

  # Docker Desktop's memory slider is the number that actually matters on a
  # Mac, not the machine's physical RAM.
  local dmem
  dmem="$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
  dmem=$(( dmem / 1024 / 1024 / 1024 ))
  if [ "$dmem" -gt 0 ] && [ "$dmem" -lt 16 ]; then
    log_warn "Docker Desktop is limited to ${dmem} GB."
    log_warn "The full profile will be OOM-killed. Raise it in"
    log_warn "Docker Desktop > Settings > Resources > Memory, or use --profile core."
    ask_yesno SOC_CONTINUE_LOW_MEM "Continue anyway" "no"
    is_yes "$SOC_CONTINUE_LOW_MEM" || exit 1
  fi

  soc_interview
  load_env "$ENV_FILE"

  SOC_INSTALL_MODE=docker
  export SOC_INSTALL_MODE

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

  soc_write_credentials
  soc_print_summary

  cat <<'EOT'
  One macOS-specific note: the Suricata container sees Docker's virtual
  network, not your Wi-Fi. It is there so you can replay PCAPs and watch
  the alert pipeline end to end. For real network visibility you want a
  Linux sensor - docker/config/suricata/README.md explains why.

EOT

  log_ok "Done. Full log in $LOG_FILE"
}

main "$@"
