# Versions

Every image tag and package version comes from `.env`. Nothing is pinned
inside `docker-compose.yml`, so you can bump one component without touching
the compose file or this repo's history.

## What is pinned

| Component | Variable | Default | Notes |
|---|---|---|---|
| Wazuh | `WAZUH_VERSION` | `4.14.7` | manager, indexer and dashboard move together |
| TheHive | `THEHIVE_VERSION` | `5.7.3` | StrangeBee's own CI-tested pin |
| Cortex | `CORTEX_VERSION` | `4.0.1` | image is still `thehiveproject/cortex` |
| Cassandra | `CASSANDRA_VERSION` | `4.1.11` | TheHive supports 4.0.x–4.1.x |
| Elasticsearch | `ELASTICSEARCH_VERSION` | `8.19.15` | Cortex 4.x requires ES 8 |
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

**Cortex and Elasticsearch are coupled.** Cortex 4.x dropped Elasticsearch 7
entirely and requires ES 8. Cortex 3.2.1 and earlier require ES 7. There is
no version of Cortex that supports OpenSearch, which is why this stack pulls
in an Elastic-licensed image at all.

**TheHive and Cortex share one Elasticsearch here.** Separate indices,
shared instance — a lab trade-off that saves several GB of heap. If you bump
one past the other's supported ES range, split them into two services first.

**TheHive is on Java 11.** Keycloak 26 needs Java 17+. The native Linux path
installs both deliberately; do not "tidy up" by removing one.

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

TheHive and Cortex are no longer distributed through APT. StrangeBee retired
their repositories in favour of direct downloads, so `linux/native-install.sh`
resolves the current `.deb` URL from `manifest.json` at install time and only
falls back to a constructed URL if that lookup fails. A patch release upstream
therefore does not break the installer.

Wazuh's all-in-one script is fetched from the branch matching
`WAZUH_VERSION` (for example `4.14`). Override with `WAZUH_INSTALL_BRANCH`
in `.env` if you need a different one.
