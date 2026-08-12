# Architecture

<div align="center">
  <img src="soc-architecture.png" alt="SOC architecture diagram" width="640">
</div>

## The path an event takes

1. **Collection.** A Wazuh agent on an endpoint, Suricata on a mirror port,
   or a firewall shipping syslog.
2. **Detection.** The Wazuh manager decodes, applies rules, maps to MITRE
   ATT&CK, and writes to the indexer.
3. **Routing.** Shuffle picks the alert up and decides what happens next.
4. **Enrichment.** IntelOwl runs analyzers against the observables. MISP
   answers "have we seen this indicator before".
5. **Case.** DFIR-IRIS turns the alert into a case with IOCs attached, so
   analysts work tasks rather than a raw queue.
6. **Response.** A firewall block, an endpoint isolation, or — most often,
   and correctly — a documented decision to do nothing.

Keycloak and Grafana sit across all of it: one identity for every console,
and one place to see whether the SOC is alive.

## Why each component

| Component | Why it, specifically |
|---|---|
| **Wazuh** | Agent, log analysis, FIM and correlation in one project. The alternative is assembling four tools and owning the seams. |
| **Suricata** | The reference open network IDS. Honest about its limits (see below). |
| **DFIR-IRIS** | Case management is what turns alerts into work. Without it you have a dashboard, not a SOC. LGPL-3.0, no tiers, no licence key — which is why it is here and TheHive is not. |
| **IntelOwl** | Analyzer orchestration with a clean API, on PostgreSQL and Redis. Cortex would also have worked and is still AGPL, but it hard-requires Elasticsearch. |
| **MISP** | The intel format everyone else already speaks. |
| **Shuffle** | SOAR that runs on a laptop. The glue between "alert exists" and "something happened". |
| **Grafana** | Not a hunting tool. A "the SOC is alive" tool for people who ask for a number. |
| **Keycloak** | One identity, MFA, RBAC. Deployed first because retrofitting it is misery. |

## Deployment shapes

**Linux native** — Wazuh, Suricata, Grafana and Keycloak on the host.
DFIR-IRIS, IntelOwl, MISP and Shuffle in containers, because that is the
only method their maintainers support. This is the shape closest to a real
deployment: agents enrol against a real manager, Suricata watches a real
interface.

**Containers** — everything in Docker. Same on Linux, macOS and Windows.
Easiest to tear down and rebuild, which for a lab matters more than fidelity.

## Data stores, and who owns which

| Store | Used by | Notes |
|---|---|---|
| Wazuh indexer (OpenSearch) | Wazuh | alerts, agent state, FIM |
| PostgreSQL | DFIR-IRIS | cases, alerts, IOCs |
| RabbitMQ | DFIR-IRIS | app-to-worker queue |
| PostgreSQL | IntelOwl | jobs, plugin config |
| Redis | IntelOwl | Celery broker and websockets |
| MariaDB | MISP | events, attributes, correlations |
| Valkey | MISP | cache and background jobs |
| OpenSearch | Shuffle | workflows and executions |
| PostgreSQL | Keycloak | realm, users, sessions |

Nine data stores for nine components. That is not accidental complexity on
this project's part — it is what the stack genuinely is, and it is a
significant part of the operational cost people underestimate when they
compare it against a single commercial SIEM.

The upside of the current shape: three of those are the same PostgreSQL
image, and there is no longer a Cassandra or an Elasticsearch in the stack.
Swapping TheHive and Cortex out removed two JVM-heavy stores and about 5 GB
of resident memory.

## Deliberate trade-offs

**No Elasticsearch anywhere.** This is a licensing decision as much as a
technical one. Elasticsearch has been SSPL / Elastic License 2.0 since 7.11,
and Cortex 4.x hard-requires it. Choosing IntelOwl, which runs on PostgreSQL
and Redis, is what lets every component in the default stack be
OSI-approved. See [LICENSING.md](../LICENSING.md).

**IntelOwl runs as a second Compose project.** Its containers bind-mount
configuration from its own source tree, so the installer clones it at a
pinned tag into `vendor/intelowl/` and runs upstream's compose files with
one override of ours (network + published port). Vendoring copies of their
config would work until the first version bump and then rot silently.

**Alerts, not cases, arrive from Wazuh.** The forwarder creates IRIS
*alerts*; an analyst promotes what matters. Auto-creating a case per Wazuh
alert is how you get four hundred open cases and a team that has stopped
reading them.

**Suricata is optional and honestly documented.** In containers it sees the
Docker network, not your LAN. On a mirror port it still cannot read TLS.
Endpoint telemetry carries more weight here than network telemetry, and the
docs say so rather than implying otherwise.

**Detections live in Git.** `docker/config/wazuh/rules/` is mounted into the
manager. Everything else in this repo could be swapped out; this is the piece
worth keeping.
