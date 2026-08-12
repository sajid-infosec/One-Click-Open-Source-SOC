#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# One Click Open Source SOC - Docker stack bring-up
#
# Shared by install-macos.sh and by install.sh --mode docker. Handles the
# three things that have to happen before `compose up` will succeed:
#
#   1. Wazuh needs a small PKI. We generate it with Wazuh's own tool.
#   2. The indexer wants bcrypt hashes, not plaintext passwords, in
#      internal_users.yml. We compute them with the hash tool inside the
#      indexer image, so no extra dependency on the host.
#   3. Keycloak's realm file needs the host address substituted in.
#
# All three are idempotent: re-running the installer does not regenerate a
# working PKI and invalidate a live cluster.
# ---------------------------------------------------------------------------

[ -n "${_SOC_DOCKER_STACK_SOURCED:-}" ] && return 0
_SOC_DOCKER_STACK_SOURCED=1

# shellcheck source=lib/common.sh
. "${SOC_ROOT:?SOC_ROOT must be set}/lib/common.sh"
# shellcheck source=lib/intelowl.sh
. "$SOC_ROOT/lib/intelowl.sh"

DOCKER_DIR="$SOC_ROOT/docker"
IRIS_CERT_DIR="$DOCKER_DIR/config/iris/certificates"
CERT_DIR="$DOCKER_DIR/config/wazuh_indexer_ssl_certs"

soc_compose() {
  # shellcheck disable=SC2086
  ( cd "$DOCKER_DIR" && ${SOC_COMPOSE:-docker compose} --env-file "$ENV_FILE" "$@" )
}

soc_compose_profile_args() {
  if [ "${SOC_PROFILE:-full}" = "full" ]; then printf -- '--profile full'; fi
}

# --- 1. Wazuh PKI -----------------------------------------------------------

soc_generate_certs() {
  log_step "Wazuh certificates"

  if [ -f "$CERT_DIR/root-ca.pem" ] && [ -f "$CERT_DIR/wazuh.indexer.pem" ]; then
    log_skip "Certificates already present in docker/config/wazuh_indexer_ssl_certs"
    return 0
  fi

  mkdir -p "$CERT_DIR"
  log_info "Generating a private CA and node certificates"

  if ! docker run --rm \
      -v "$CERT_DIR:/certificates/" \
      -v "$DOCKER_DIR/config/certs.yml:/config/certs.yml:ro" \
      -e CERTS_DIR=/certificates \
      "wazuh/wazuh-certs-generator:${WAZUH_CERTS_GENERATOR_VERSION:-0.0.2}" >/dev/null 2>&1; then
    log_error "Certificate generation failed."
    log_error "Run it manually to see why:"
    log_error "  docker run --rm -v \"$CERT_DIR:/certificates/\" \\"
    log_error "    -v \"$DOCKER_DIR/config/certs.yml:/config/certs.yml\" \\"
    log_error "    wazuh/wazuh-certs-generator:0.0.2"
    return 1
  fi

  # The generator emits into a nested directory on some versions.
  if [ -d "$CERT_DIR/wazuh_indexer_ssl_certs" ]; then
    mv "$CERT_DIR/wazuh_indexer_ssl_certs/"* "$CERT_DIR/" 2>/dev/null || true
    rmdir "$CERT_DIR/wazuh_indexer_ssl_certs" 2>/dev/null || true
  fi

  # The manager mounts the CA under a distinct name so a future split CA
  # does not require touching the compose file.
  [ -f "$CERT_DIR/root-ca.pem" ] && cp -f "$CERT_DIR/root-ca.pem" "$CERT_DIR/root-ca-manager.pem"

  chmod 640 "$CERT_DIR"/*.pem 2>/dev/null || true
  # The indexer runs as uid 1000 inside the container and must read its key.
  if [ "$(uname -s)" = "Linux" ] && [ "$(id -u)" -eq 0 ]; then
    chown -R 1000:1000 "$CERT_DIR" 2>/dev/null || true
  fi

  local n; n="$(find "$CERT_DIR" -name '*.pem' 2>/dev/null | wc -l | tr -d ' ')"
  log_ok "Generated $n certificate files"
}

# --- 2. Indexer password hashes ---------------------------------------------

soc_hash_password() {
  # Uses the OpenSearch security hash tool bundled in the indexer image, so
  # there is no bcrypt dependency on the host.
  #
  # The password goes in as an environment variable rather than being
  # interpolated into the command string - a custom password containing a
  # quote would otherwise break out of it.
  local plain="$1"
  docker run --rm -e SOC_PW="$plain" "wazuh/wazuh-indexer:${WAZUH_VERSION:-4.14.7}" \
    bash -c 'OPENSEARCH_JAVA_HOME=/usr/share/wazuh-indexer/jdk \
      /usr/share/wazuh-indexer/plugins/opensearch-security/tools/hash.sh -p "$SOC_PW" 2>/dev/null' \
    2>/dev/null | tr -d '\r' | grep -E '^\$2[aby]\$' | tail -n1
}

soc_render_internal_users() {
  log_step "Wazuh indexer users"

  local tpl="$DOCKER_DIR/config/wazuh_indexer/internal_users.yml.template"
  local out="$DOCKER_DIR/config/wazuh_indexer/internal_users.yml"

  if [ -f "$out" ] && [ "${SOC_RESET:-0}" != "1" ]; then
    log_skip "internal_users.yml already rendered"
    return 0
  fi

  log_info "Computing bcrypt hashes (this pulls the indexer image if needed)"
  local admin_hash dash_hash
  admin_hash="$(soc_hash_password "$WAZUH_INDEXER_PASSWORD")"
  dash_hash="$(soc_hash_password "$WAZUH_DASHBOARD_PASSWORD")"

  if [ -z "$admin_hash" ] || [ -z "$dash_hash" ]; then
    log_error "Could not compute password hashes with the indexer image."
    log_error "The stack cannot start with an unhashed internal_users.yml."
    log_error "Check that 'docker run wazuh/wazuh-indexer:${WAZUH_VERSION:-4.14.7}' works, then re-run."
    return 1
  fi

  sed -e "s|__ADMIN_HASH__|$admin_hash|" \
      -e "s|__KIBANASERVER_HASH__|$dash_hash|" \
      "$tpl" >"$out"
  chmod 640 "$out"
  log_ok "Rendered internal_users.yml"
}

# --- 3. Keycloak realm ------------------------------------------------------

soc_render_keycloak_realm() {
  [ "${SOC_PROFILE:-full}" = "full" ] || return 0
  local tpl="$DOCKER_DIR/config/keycloak/soc-realm.json.template"
  local out="$DOCKER_DIR/config/keycloak/soc-realm.json"
  [ -f "$tpl" ] || return 0
  sed "s|__SOC_HOST__|${SOC_HOST:-localhost}|g" "$tpl" >"$out"
  log_ok "Rendered Keycloak realm for host ${SOC_HOST:-localhost}"
}

# --- 4. DFIR-IRIS TLS -------------------------------------------------------
#
# Upstream ships a self-signed certificate that expired on 9 December 2022.
# nginx starts fine with it and every browser then refuses to connect, which
# is a confusing first-run failure. We generate our own CA and server
# certificate instead. The CA cert is also what IRIS mounts at
# /etc/irisRootCACert.pem, so both mounts get a real file rather than the
# empty directory Docker would otherwise create.

soc_generate_iris_cert() {
  log_step "DFIR-IRIS certificate"

  local web="$IRIS_CERT_DIR/web_certificates"
  local ca="$IRIS_CERT_DIR/rootCA"
  mkdir -p "$web" "$ca" "$IRIS_CERT_DIR/ldap"

  if [ -f "$web/iris_cert.pem" ] && [ -f "$web/iris_key.pem" ] && [ "${SOC_RESET:-0}" != "1" ]; then
    log_skip "IRIS certificate already generated"
    return 0
  fi

  local host="${SOC_HOST:-localhost}"
  local san="DNS:${host},DNS:localhost,DNS:iris-nginx,IP:127.0.0.1"
  valid_ipv4 "$host" && san="IP:${host},DNS:localhost,DNS:iris-nginx,IP:127.0.0.1"

  log_info "Generating a CA and server certificate for ${host}"

  if have_cmd openssl; then
    soc_iris_openssl_local "$san" || return 1
  else
    soc_iris_openssl_container "$san" || return 1
  fi

  chmod 644 "$web/iris_cert.pem" "$ca/irisRootCACert.pem" 2>/dev/null || true
  chmod 640 "$web/iris_key.pem" 2>/dev/null || true
  log_ok "IRIS certificate valid for 825 days"
}

soc_iris_openssl_local() {
  local san="$1"
  local web="$IRIS_CERT_DIR/web_certificates" ca="$IRIS_CERT_DIR/rootCA"
  {
    openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes \
      -keyout "$ca/irisRootCAKey.pem" -out "$ca/irisRootCACert.pem" \
      -subj "/C=XX/O=One Click Open Source SOC/CN=One Click SOC Lab CA" &&
    openssl req -newkey rsa:2048 -nodes \
      -keyout "$web/iris_key.pem" -out "$web/iris.csr" \
      -subj "/C=XX/O=One Click Open Source SOC/CN=${SOC_HOST:-localhost}" &&
    openssl x509 -req -in "$web/iris.csr" -days 825 -sha256 \
      -CA "$ca/irisRootCACert.pem" -CAkey "$ca/irisRootCAKey.pem" -CAcreateserial \
      -out "$web/iris_cert.pem" \
      -extfile <(printf 'subjectAltName=%s\nextendedKeyUsage=serverAuth\n' "$san")
  } >>"$LOG_FILE" 2>&1 || { log_error "openssl failed - see $LOG_FILE"; return 1; }
  rm -f "$web/iris.csr" "$ca/irisRootCACert.srl" 2>/dev/null || true
}

# No openssl on the host (common on Windows, possible on a minimal Linux).
# Borrow the one inside an image we are already pulling.
soc_iris_openssl_container() {
  local san="$1"
  log_info "No local openssl - generating inside a container instead"
  docker run --rm -v "$IRIS_CERT_DIR:/certs" \
    -e SAN="$san" -e CN="${SOC_HOST:-localhost}" \
    "${OPENSSL_IMAGE:-alpine/openssl:latest}" \
    sh -c '
      set -e
      openssl req -x509 -newkey rsa:4096 -sha256 -days 3650 -nodes \
        -keyout /certs/rootCA/irisRootCAKey.pem -out /certs/rootCA/irisRootCACert.pem \
        -subj "/C=XX/O=One Click Open Source SOC/CN=One Click SOC Lab CA"
      openssl req -newkey rsa:2048 -nodes \
        -keyout /certs/web_certificates/iris_key.pem -out /tmp/iris.csr \
        -subj "/C=XX/O=One Click Open Source SOC/CN=${CN}"
      printf "subjectAltName=%s\nextendedKeyUsage=serverAuth\n" "$SAN" > /tmp/ext.cnf
      openssl x509 -req -in /tmp/iris.csr -days 825 -sha256 \
        -CA /certs/rootCA/irisRootCACert.pem -CAkey /certs/rootCA/irisRootCAKey.pem \
        -CAcreateserial -out /certs/web_certificates/iris_cert.pem -extfile /tmp/ext.cnf
    ' >>"$LOG_FILE" 2>&1 || {
      log_error "Container openssl failed - see $LOG_FILE"
      return 1
    }
}

# --- bring-up ---------------------------------------------------------------

soc_pull_images() {
  [ "${SOC_NO_PULL:-0}" = "1" ] && { log_skip "Image pull skipped (--no-pull)"; return 0; }
  log_step "Pulling images"
  log_info "First run downloads roughly 8-12 GB. This is the slow part."
  # shellcheck disable=SC2046
  if ! soc_compose $(soc_compose_profile_args) pull --quiet 2>&1 | tail -20; then
    log_warn "Some images failed to pull. The stack may still start with what is cached."
    log_warn "If a version was yanked upstream, override it in .env - see docs/versions.md."
  fi
}

soc_stack_up() {
  log_step "Starting the stack"
  # shellcheck disable=SC2046
  soc_compose $(soc_compose_profile_args) up -d --remove-orphans || {
    log_error "Compose failed to start the stack."
    log_error "Inspect with: cd docker && docker compose logs --tail=50"
    return 1
  }
  log_ok "Containers created"
}

soc_wait_for_stack() {
  log_step "Waiting for services"
  log_info "IRIS migrations and the MISP first boot take a few minutes."

  wait_for_http "https://localhost:${WAZUH_INDEXER_PORT}" 300 "Wazuh indexer" || true
  wait_for_http "https://localhost:${WAZUH_DASHBOARD_PORT}" 300 "Wazuh dashboard" || true
  wait_for_http "https://localhost:${IRIS_PORT}" 420 "DFIR-IRIS" || true
  wait_for_http "http://localhost:${INTELOWL_PORT}" 300 "IntelOwl" || true
  wait_for_http "https://localhost:${MISP_HTTPS_PORT}" 600 "MISP" || true

  if [ "${SOC_PROFILE:-full}" = "full" ]; then
    wait_for_http "http://localhost:${SHUFFLE_HTTP_PORT}" 300 "Shuffle" || true
    wait_for_http "http://localhost:${GRAFANA_PORT}" 180 "Grafana" || true
    wait_for_http "http://localhost:${KEYCLOAK_PORT}" 240 "Keycloak" || true
  fi
}

soc_print_summary() {
  local host="${SOC_HOST:-localhost}"
  printf '\n%s\n' "${C_BOLD}${C_GREEN}The lab is up.${C_RESET}"
  printf '%s\n\n' "${C_DIM}Credentials are in credentials.txt (mode 600).${C_RESET}"

  printf '  %-18s %s\n' "Wazuh dashboard" "https://${host}:${WAZUH_DASHBOARD_PORT}"
  printf '  %-18s %s\n' "DFIR-IRIS"       "https://${host}:${IRIS_PORT}"
  printf '  %-18s %s\n' "IntelOwl"        "http://${host}:${INTELOWL_PORT}"
  printf '  %-18s %s\n' "MISP"            "https://${host}:${MISP_HTTPS_PORT}"
  if [ "${SOC_PROFILE:-full}" = "full" ]; then
    printf '  %-18s %s\n' "Shuffle"       "http://${host}:${SHUFFLE_HTTP_PORT}"
    printf '  %-18s %s\n' "Grafana"       "http://${host}:${GRAFANA_PORT}"
    printf '  %-18s %s\n' "Keycloak"      "http://${host}:${KEYCLOAK_PORT}"
  fi

  cat <<EOT

  ${C_BOLD}Next${C_RESET}
    ./scripts/status.sh              what is running, and on which port
    ./scripts/logs.sh iris-app       follow one service
    ./scripts/link-iris-intelowl.sh  wire IntelOwl into IRIS (5 minutes)
    ./scripts/connect-wazuh-iris.sh  forward Wazuh alerts into IRIS
    docs/first-run.md                the 20-minute guided tour
    docs/enroll-agents.md            get real telemetry in

  ${C_DIM}Browsers will warn about the self-signed certificates. That is
  expected for a lab; docs/troubleshooting.md covers replacing them.${C_RESET}

EOT
}
