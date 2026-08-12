# What changes when this stops being a lab

This project optimises for *up in one command*. Several of those choices are
wrong for production. Here they are, explicitly, so nobody has to discover
them the hard way.

---

## Security posture

**Self-signed certificates everywhere.** The installer generates a private CA
and node certificates for the Wazuh tier; MISP and the other web consoles use
their own self-signed certs. Replace them with certificates from a CA your
organisation trusts, and put the consoles behind a reverse proxy that
terminates TLS properly.

**Databases and brokers run unauthenticated on the internal network.** IRIS's
PostgreSQL and RabbitMQ, IntelOwl's PostgreSQL and Redis, MISP's MariaDB and
Shuffle's OpenSearch. None is published to the host. In production: real
credentials, TLS between services, and network policy rather than "it is not
published so it is fine".

**Shuffle mounts the Docker socket.** It runs workflow steps as containers
and does not work without it. Access to the Docker socket is equivalent to
root on the host. That is a documented upstream requirement, not something
this project invented. Options: a socket proxy with a restricted API
surface, a dedicated Docker host, or rootless Docker.

**DFIR-IRIS says so itself.** Its README describes the project as "still in
its early stage", advises against running `master`, and recommends network
isolation and no internet exposure. Take that at face value.

**Keycloak runs `start-dev` on the native Linux path.** Embedded H2 database,
development mode, no HTTPS enforcement. The container path already uses
PostgreSQL. For production use `kc.sh start` with a real database, `KC_HOSTNAME`
set, and TLS.

**Passwords live in `.env` in plaintext** (mode 600). Fine for a lab, wrong
for anything shared. Use a secrets manager and inject at runtime.

**Nothing here should face the internet.** Not one component. Put it behind a
VPN.

---

## Capacity

**Ingestion volume is the first wall, not detection quality.** Endpoint agents
are cheap. Firewall and DNS logs are not — adding them multiplies index size
and will make a single-node indexer start dropping events.

Before onboarding a chatty source:

- size storage for peak, not average
- decide a shard strategy and an ISM policy (hot/warm/delete) *first*
- set a retention period you can actually afford

**Single node everywhere.** One indexer, one PostgreSQL per component, no
replicas, no failover. A production deployment needs at least three indexer
nodes and real replication behind each database.

**Heaps are sized to the machine at install time.** Re-check them when data
volume grows; the numbers that worked empty will not work at 500 GB. Only
the Wazuh indexer and Shuffle's OpenSearch still run a JVM — the rest of the
stack is Python, Go and PHP.

---

## Operations

**Nine components means nine upgrade cycles**, nine certificate expiries and
nine sets of breaking changes. Before committing to this stack, budget the
engineering time honestly. Commercial SIEM cost is a line item; open-source
cost is your calendar, and it is easier to underestimate.

**Back up what you cannot rebuild:**

| What | Where |
|---|---|
| IRIS cases and alerts | PostgreSQL `iris_db` + the `iris_*` volumes |
| MISP events | MariaDB `misp` database + `misp_files` volume |
| IntelOwl jobs and plugin config | PostgreSQL `intel_owl_db` |
| Detections | Git — that is the point |
| Keycloak realm | export from the admin console, or the `keycloak_db` volume |

Indexed alerts are usually cheaper to lose than to back up. Cases and intel
are not.

**Rules belong in Git.** Already true here — `docker/config/wazuh/rules/`.
Keep it that way. Rules edited live in a UI are rules nobody can roll back,
review, or explain six months later.

---

## Detection strategy

**Default rulesets are a starting point, not a strategy.** Expect to disable
a large share of the defaults before the queue is workable. Tuning is not a
phase that finishes.

**Start with three log sources and ten well-tuned detections**, not thirty
sources and five hundred default rules. Coverage looks good on a slide;
precision is what keeps the SOC trusted.

**Threat intel enriches, it does not decide.** This project ships
`CRON_PULLALL=0` and a correlation rule at level 10 for exactly that reason.
Add feed scoring and IOC expiry before you let intel drive an automated
action.

**Capture a baseline before you tune.** MTTD and MTTR are meaningless without
a number you recorded first.

---

## The honest summary

For a team with more engineering time than budget, this stack is a real
option. For a team with neither, it is not — and that, rather than a feature
comparison, is the actual decision criterion.

Whatever you build here, be clear about the one thing open source does not
replace: vendor support at 3am during a live incident.
