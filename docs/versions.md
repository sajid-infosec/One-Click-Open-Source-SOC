# Versions

Every image tag and package version comes from `.env`. Nothing is pinned
inside `docker-compose.yml`, so you can bump one component without touching
the compose file or this repo's history.

## What is pinned

| Component | Variable | Default | Notes |
|---|---|---|---|
| Wazuh | `WAZUH_VERSION` | `4.14.7` | manager, indexer and dashboard move together |
| DFIR-IRIS | `IRIS_VERSION` | `v2.4.29` | app, db and nginx images move together |
| IntelOwl | `INTELOWL_VERSION` | `v6.7.0` | also selects the cloned source tag |
| RabbitMQ | `RABBITMQ_VERSION` | `3-management-alpine` | IRIS worker queue |
| MISP core | `MISP_CORE_VERSION` | `v2.5.44` | `ghcr.io/misp/misp-docker/misp-core` |
| MISP modules | `MISP_MODULES_VERSION` | `v3.0.9` | |
| MariaDB | `MARIADB_VERSION` | `10.11` | MISP's database |
| Valkey | `VALKEY_VERSION` | `7.2` | MISP's Redis role |
| Shuffle | `SHUFFLE_VERSION` | `latest` | upstream publishes no version tags |
| OpenSearch | `SHUFFLE_OPENSEARCH_VERSION` | `3.2.0` | Shuffle's datastore |
| Grafana | `GRAFANA_VERSION` | `13.1.3` | use `grafana/grafana`, not `-oss` |
| Keycloak | `KEYCLOAK_VERSION` | `26.7.1` | |
| PostgreSQL | `POSTGRES_VERSION` | `16` | Keycloak's database |
| Suricata | `SURICATA_IMAGE` | `jasonish/suricata:latest` | no official OISF image |

## Bumping one

```bash
# In .env
WAZUH_VERSION="4.15.0"
```

```bash
cd docker && docker compose --env-file ../.env --profile full pull wazuh.manager wazuh.indexer wazuh.dashboard
cd .. && ./scripts/start.sh
```

One component at a time, and read that project's release notes first. Nine
components means nine upgrade cycles — the operational tax nobody warns you
about when they pitch open source as free.

## Constraints worth knowing before you bump

**IRIS's three images move as a set.** `iriswebapp_app`, `iriswebapp_db` and
`iriswebapp_nginx` all take `IRIS_VERSION`. Mixing them is untested upstream.

**`IRIS_VERSION` matters more than most.** v2.4.29 is a security release —
upstream's note is "fixes a set of security vulnerabilities". Do not pin
backwards to 2.4.27 to match an older tutorial.

**`INTELOWL_VERSION` selects source, not just an image.** It is the git tag
cloned into `vendor/intelowl/`, and IntelOwl's containers bind-mount
configuration from that checkout. Changing the variable without re-running
the installer leaves the checkout stale. `--reset` or delete `vendor/` after
bumping.

**Do not set `ELASTICSEARCH_DSL_ENABLED=True` in IntelOwl.** It is optional
and off deliberately: turning it on pulls an Elastic-licensed image back
into a stack that currently has none. See LICENSING.md.

**Redis 6.2.7 is pinned for a licensing reason, not a technical one.** It is
the last BSD-licensed line before Redis moved to RSALv2/SSPL in 2024.
IntelOwl pins it; leave it alone unless you have decided you do not care.

**Wazuh components move as a set.** Manager, indexer and dashboard must share
a version. Mixing them produces confusing template and API errors rather than
a clean failure.

**Shuffle has no versioned image tags.** Upstream's own compose uses
`:latest`. If you need reproducibility, pin by digest:

```bash
docker pull ghcr.io/shuffle/shuffle-backend:latest
docker inspect --format='{{index .RepoDigests 0}}' ghcr.io/shuffle/shuffle-backend:latest
```

then put the `@sha256:...` form in `.env`.

## If a pinned version disappears

Upstream occasionally yanks a tag. The pull fails, the installer warns, and
the fix is one line in `.env`. Check the project's releases page for the
nearest good version and set it there — you do not need to edit any file
tracked by Git.

## Native package versions (Linux `--mode native`)

Only Wazuh, Suricata, Grafana and Keycloak install natively. DFIR-IRIS,
IntelOwl, MISP and Shuffle are containers on every platform, because none of
them ships maintained native packaging — see `linux/native-install.sh` for
the per-component reasoning.

Wazuh's all-in-one script is fetched from the branch matching
`WAZUH_VERSION` (for example `4.14`). Override with `WAZUH_INSTALL_BRANCH`
in `.env` if you need a different one.
