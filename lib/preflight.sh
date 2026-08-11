#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# One Click Open Source SOC - preflight checks
#
# Everything here is advisory except the hard blockers (no Docker, no root
# where root is required). The philosophy: warn loudly, let the operator
# decide, never silently proceed into a wall.
# ---------------------------------------------------------------------------

[ -n "${_SOC_PREFLIGHT_SOURCED:-}" ] && return 0
_SOC_PREFLIGHT_SOURCED=1

# shellcheck source=lib/common.sh
. "${SOC_ROOT:?SOC_ROOT must be set}/lib/common.sh"

# Minimum resources. The full nine-component stack is genuinely heavy; these
# numbers come from summing the JVM heaps and container floors in
# docker/docker-compose.yml, not from optimism.
SOC_MIN_RAM_GB="${SOC_MIN_RAM_GB:-16}"
SOC_REC_RAM_GB="${SOC_REC_RAM_GB:-24}"
SOC_MIN_DISK_GB="${SOC_MIN_DISK_GB:-50}"
SOC_MIN_CPUS="${SOC_MIN_CPUS:-4}"

preflight_os() {
  SOC_OS="$(uname -s)"
  SOC_ARCH="$(uname -m)"
  export SOC_OS SOC_ARCH
  log_info "Platform: $SOC_OS/$SOC_ARCH"

  if [ "$SOC_OS" = "Linux" ] && [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release
    SOC_DISTRO="${ID:-unknown}"
    SOC_DISTRO_VERSION="${VERSION_ID:-unknown}"
    SOC_DISTRO_FAMILY="${ID_LIKE:-$SOC_DISTRO}"
    export SOC_DISTRO SOC_DISTRO_VERSION SOC_DISTRO_FAMILY
    log_info "Distribution: ${PRETTY_NAME:-$SOC_DISTRO $SOC_DISTRO_VERSION}"
  fi

  case "$SOC_ARCH" in
    x86_64|amd64) ;;
    arm64|aarch64)
      log_warn "arm64 detected. Wazuh and MISP publish arm64 images, but Cortex"
      log_warn "and some Shuffle images are amd64-only and will run under"
      log_warn "emulation (slow) or fail. Apple Silicon: enable Rosetta in"
      log_warn "Docker Desktop > General."
      ;;
    *) log_warn "Unrecognised architecture '$SOC_ARCH'. Proceeding, but untested." ;;
  esac
}

preflight_resources() {
  local ram cpus disk
  ram="$(detect_ram_gb)"
  cpus="$(detect_cpus)"

  if [ "$ram" -gt 0 ]; then
    if [ "$ram" -lt "$SOC_MIN_RAM_GB" ]; then
      log_warn "This machine reports ${ram} GB RAM. The full stack needs about"
      log_warn "${SOC_MIN_RAM_GB} GB minimum and ${SOC_REC_RAM_GB} GB to be comfortable."
      log_warn "Consider: --profile core   (Wazuh + TheHive + Cortex + MISP only)"
      SOC_LOW_RAM=1
    elif [ "$ram" -lt "$SOC_REC_RAM_GB" ]; then
      log_info "RAM: ${ram} GB - workable. ${SOC_REC_RAM_GB} GB is the comfortable number."
    else
      log_ok "RAM: ${ram} GB"
    fi
  fi
  export SOC_LOW_RAM="${SOC_LOW_RAM:-0}"

  if [ "$cpus" -lt "$SOC_MIN_CPUS" ]; then
    log_warn "CPUs: ${cpus}. ${SOC_MIN_CPUS}+ recommended; indexing will be slow."
  else
    log_ok "CPUs: ${cpus}"
  fi

  disk="$(df -Pk "$SOC_ROOT" 2>/dev/null | awk 'NR==2 {print int($4/1024/1024)}')"
  if [ -n "$disk" ] && [ "$disk" -lt "$SOC_MIN_DISK_GB" ]; then
    log_warn "Free disk at $SOC_ROOT: ${disk} GB. ${SOC_MIN_DISK_GB} GB+ recommended."
    log_warn "Log indices grow fast - this is the wall most lab builds hit first."
  elif [ -n "$disk" ]; then
    log_ok "Free disk: ${disk} GB"
  fi
}

preflight_docker() {
  if ! have_cmd docker; then
    log_error "Docker is not installed or not on PATH."
    case "$(uname -s)" in
      Darwin) log_error "Install Docker Desktop: https://docs.docker.com/desktop/install/mac-install/" ;;
      Linux)  log_error "Install Docker Engine: https://docs.docker.com/engine/install/" ;;
    esac
    return 1
  fi

  if ! docker info >/dev/null 2>&1; then
    log_error "Docker is installed but the daemon is not reachable."
    log_error "Start Docker Desktop (macOS/Windows) or 'sudo systemctl start docker' (Linux),"
    log_error "then run this script again."
    return 1
  fi

  if docker compose version >/dev/null 2>&1; then
    SOC_COMPOSE="docker compose"
  elif have_cmd docker-compose; then
    SOC_COMPOSE="docker-compose"
    log_warn "Using legacy docker-compose v1. v2 ('docker compose') is recommended."
  else
    log_error "Docker Compose not found. Install the Compose v2 plugin:"
    log_error "https://docs.docker.com/compose/install/"
    return 1
  fi
  export SOC_COMPOSE

  log_ok "Docker $(docker version --format '{{.Server.Version}}' 2>/dev/null || echo 'ok') with ${SOC_COMPOSE}"

  # Docker Desktop memory allocation is the single most common cause of the
  # indexer being OOM-killed twenty minutes into a first run.
  local dmem
  dmem="$(docker info --format '{{.MemTotal}}' 2>/dev/null || echo 0)"
  if [ "$dmem" -gt 0 ] 2>/dev/null; then
    dmem=$(( dmem / 1024 / 1024 / 1024 ))
    if [ "$dmem" -lt "$SOC_MIN_RAM_GB" ]; then
      log_warn "Docker can only use ${dmem} GB. Raise it in Docker Desktop >"
      log_warn "Settings > Resources > Memory to at least ${SOC_MIN_RAM_GB} GB,"
      log_warn "or run with --profile core."
    else
      log_ok "Docker memory allocation: ${dmem} GB"
    fi
  fi
  return 0
}

# Wazuh indexer and Elasticsearch both refuse to start below 262144.
preflight_vm_max_map_count() {
  [ "$(uname -s)" = "Linux" ] || return 0
  local current want=262144
  current="$(sysctl -n vm.max_map_count 2>/dev/null || echo 0)"
  if [ "$current" -lt "$want" ]; then
    log_warn "vm.max_map_count is $current; the search engines need >= $want."
    if [ "$(id -u)" -eq 0 ]; then
      sysctl -w vm.max_map_count="$want" >/dev/null 2>&1 && log_ok "Raised vm.max_map_count to $want (this boot)"
      if [ -d /etc/sysctl.d ]; then
        printf 'vm.max_map_count=%s\n' "$want" >/etc/sysctl.d/99-soc.conf 2>/dev/null \
          && log_ok "Persisted in /etc/sysctl.d/99-soc.conf"
      fi
    else
      log_warn "Run: sudo sysctl -w vm.max_map_count=$want"
    fi
  else
    log_ok "vm.max_map_count: $current"
  fi
}

# On Docker Desktop this is inside the VM, so it is only checked on Linux.
preflight_ports() {
  local busy="" p
  for p in "$@"; do
    [ -n "$p" ] || continue
    if port_in_use "$p"; then busy="$busy $p"; fi
  done
  if [ -n "$busy" ]; then
    log_warn "These ports are already in use:$busy"
    log_warn "Override them in .env (see docs/ports.md) or stop the other service."
    return 1
  fi
  log_ok "All required host ports are free"
  return 0
}

preflight_root() {
  if [ "$(id -u)" -ne 0 ]; then
    die "The Linux installer performs system package installs and must run as root. Try: sudo ./install.sh"
  fi
}
