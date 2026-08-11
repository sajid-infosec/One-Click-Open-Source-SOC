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
4. **Enrichment.** Cortex runs analyzers against the observables. MISP
   answers "have we seen this indicator before".
5. **Case.** TheHive turns the alert into a case with observables attached,
   so analysts work tasks rather than a raw queue.
6. **Response.** A firewall block, an endpoint isolation, or — most often,
   and correctly — a documented decision to do nothing.

Keycloak and Grafana sit across all of it: one identity for every console,
and one place to see whether the SOC is alive.

## Why each component

| Component | Why it, specifically |
|---|---|
| **Wazuh** | Agent, log analysis, FIM and correlation in one project. The alternative is assembling four tools and owning the seams. |
| **Suricata** | The reference open network IDS. Honest about its limits (see below). |
| **TheHive** | Case management is what turns alerts into work. Without it you have a dashboard, not a SOC. |
| **Cortex** | Analyzer execution with a clean API, and it is what TheHive expects. |
| **MISP** | The intel format everyone else already speaks. |
| **Shuffle** | SOAR that runs on a laptop. The glue between "alert exists" and "something happened". |
| **Grafana** | Not a hunting tool. A "the SOC is alive" tool for people who ask for a number. |
| **Keycloak** | One identity, MFA, RBAC. Deployed first because retrofitting it is misery. |

## Deployment shapes

**Linux native** — Wazuh, Suricata, TheHive, Cortex, Grafana and Keycloak on
the host. MISP and Shuffle in containers, because that is the only method
their maintainers support. This is the shape closest to a real deployment:
agents enrol against a real manager, Suricata watches a real interface.

**Containers** — everything in Docker. Same on Linux, macOS and Windows.
Easiest to tear down and rebuild, which for a lab matters more than fidelity.

## Data stores, and who owns which

| Store | Used by | Notes |
|---|---|---|
| Wazuh indexer (OpenSearch) | Wazuh | alerts, agent state, FIM |
| Cassandra | TheHive | the case graph |
| Elasticsearch 8 | TheHive, Cortex | full-text index, separate indices, shared instance |
| MariaDB | MISP | events, attributes, correlations |
| Valkey | MISP | cache and background jobs |
| OpenSearch | Shuffle | workflows and executions |
| PostgreSQL | Keycloak | realm, users, sessions |

Seven data stores for nine components. That is not accidental complexity on
this project's part — it is what the stack genuinely is, and it is a
significant part of the operational cost people underestimate when they
compare it against a single commercial SIEM.

## Deliberate trade-offs

**One Elasticsearch for TheHive and Cortex.** Separate indices, shared
instance. Saves several GB of heap. StrangeBee recommend separate instances
in production.

**Elasticsearch rather than OpenSearch.** Cortex 4.x requires ES 8 and has no
OpenSearch support. TheHive would happily use OpenSearch; Cortex is the
constraint. This is the one place the stack pulls in a source-available
rather than OSI-approved licence.

**Suricata is optional and honestly documented.** In containers it sees the
Docker network, not your LAN. On a mirror port it still cannot read TLS.
Endpoint telemetry carries more weight here than network telemetry, and the
docs say so rather than implying otherwise.

**Detections live in Git.** `docker/config/wazuh/rules/` is mounted into the
manager. Everything else in this repo could be swapped out; this is the piece
worth keeping.
