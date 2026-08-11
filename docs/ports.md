# Ports

All published ports are set in `.env` and can be changed there. After a
change, `./scripts/start.sh`.

## Published to the host

| Service | Host port | Container port | Variable | Protocol |
|---|---|---|---|---|
| Wazuh dashboard | 8443 | 5601 | `WAZUH_DASHBOARD_PORT` | HTTPS |
| Wazuh indexer | 9200 | 9200 | `WAZUH_INDEXER_PORT` | HTTPS |
| Wazuh API | 55000 | 55000 | `WAZUH_API_PORT` | HTTPS |
| Wazuh agent events | 1514 | 1514 | `WAZUH_AGENT_PORT` | TCP |
| Wazuh enrolment | 1515 | 1515 | `WAZUH_ENROLL_PORT` | TCP |
| Syslog | 514 | 514 | `WAZUH_SYSLOG_PORT` | UDP |
| TheHive | 9000 | 9000 | `THEHIVE_PORT` | HTTP |
| Cortex | 9001 | 9001 | `CORTEX_PORT` | HTTP |
| MISP | 8444 | 443 | `MISP_HTTPS_PORT` | HTTPS |
| MISP | 8081 | 80 | `MISP_HTTP_PORT` | HTTP |
| Shuffle | 3001 | 80 | `SHUFFLE_HTTP_PORT` | HTTP |
| Shuffle | 3443 | 443 | `SHUFFLE_HTTPS_PORT` | HTTPS |
| Grafana | 3000 | 3000 | `GRAFANA_PORT` | HTTP |
| Keycloak | 8082 | 8080 | `KEYCLOAK_PORT` | HTTP |

## Deliberately not published

These are reachable only on the internal Docker network:

| Service | Why |
|---|---|
| Elasticsearch (TheHive/Cortex) | runs with security disabled — publishing it would expose an unauthenticated index |
| Cassandra | no authentication configured |
| Shuffle's OpenSearch | security plugin disabled |
| MariaDB (MISP) | database, nothing outside needs it |
| PostgreSQL (Keycloak) | same |

If you need to reach one for debugging, tunnel rather than publish:

```bash
docker exec -it soc-elasticsearch curl -s localhost:9200/_cat/indices
```

## Common collisions

| Port | Usual culprit |
|---|---|
| 514/udp | `rsyslog` or `systemd-journald` on the host |
| 3000 | another Grafana, or a Node dev server |
| 9200 | an existing Elasticsearch |
| 8080/8443 | Tomcat, Jenkins, another web console |

Find the owner:

```bash
sudo ss -ltnp | grep -E ':(8443|9200|9000|9001|8444|3000|3001|8082)'
sudo lsof -nP -iUDP:514
```

`443` and `80` are avoided on purpose — a lab that takes the host's web
ports is a lab you will resent.

## Firewall

Only two ports need to be open to anything other than your own browser:

```bash
sudo ufw allow 1514/tcp     # agent events
sudo ufw allow 1515/tcp     # agent enrolment
sudo ufw allow 514/udp      # syslog sources, if you have any
```

The web consoles should stay on localhost or behind a VPN. Nothing in this
lab is hardened for internet exposure — see
[production-notes.md](production-notes.md).
