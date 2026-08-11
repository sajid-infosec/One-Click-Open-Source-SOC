# Troubleshooting

Start here: `install.log` in the repo root has the full transcript, and
`./scripts/status.sh` shows what is actually up.

---

## The big three

### Containers exit immediately, or the indexer restarts in a loop

Almost always memory. Four JVMs plus Cassandra plus MariaDB is genuinely
heavy.

```bash
docker stats --no-stream
docker inspect soc-wazuh-indexer --format '{{.State.OOMKilled}}'
```

`true` means it was OOM-killed. Fix, in order of preference:

1. Raise Docker's memory limit (Docker Desktop → Settings → Resources).
   On WSL2, `%UserProfile%\.wslconfig` → `[wsl2]` / `memory=24GB`, then
   `wsl --shutdown`.
2. Re-run with `--profile core`.
3. Shrink the heaps in `.env` — `WAZUH_INDEXER_HEAP`, `ELASTICSEARCH_HEAP`,
   `CASSANDRA_HEAP` — then `./scripts/start.sh`.

### `max virtual memory areas vm.max_map_count [65530] is too low`

The search engines need 262144.

```bash
sudo sysctl -w vm.max_map_count=262144
echo 'vm.max_map_count=262144' | sudo tee /etc/sysctl.d/99-soc.conf
```

The Linux installer does this for you. On Docker Desktop the setting lives
inside the VM and is normally already correct — if you see it there, restart
Docker Desktop.

### MISP sits at "starting" for ages

Normal. First boot initialises the database and generates a GPG keyring;
five to ten minutes is expected on a laptop.

```bash
./scripts/logs.sh misp-core
```

If it is still going after 15 minutes, check `misp-db` is healthy:
`docker inspect soc-misp-db --format '{{.State.Health.Status}}'`.

---

## By component

### Wazuh indexer will not start

**`Authentication finally failed` in the dashboard logs** — the bcrypt hashes
in `internal_users.yml` do not match the passwords in `.env`. This happens if
you edit `.env` by hand after installing. Re-render them:

```bash
rm docker/config/wazuh_indexer/internal_users.yml
SOC_RESET=1 ./install-macos.sh -y     # or: sudo ./install.sh -y
```

**Certificate errors** — the PKI and the indexer's data directory must agree.
If you regenerated certs against an existing cluster:

```bash
cd docker && docker compose --profile full down -v
rm -rf config/wazuh_indexer_ssl_certs
cd .. && sudo ./install.sh -y
```

That deletes indexed data. There is no way around it — the node identity is
baked into the security index.

### Wazuh dashboard: "Wazuh API not reachable"

The dashboard talks to the manager over the API, not the indexer.

```bash
docker exec soc-wazuh-manager /var/ossec/bin/wazuh-control status
./scripts/logs.sh wazuh.manager
```

If `wazuh-apid` is not running, the usual cause is the manager failing to
reach the indexer — fix that first.

### TheHive: "Index not found" or it hangs on startup

TheHive needs both Cassandra and Elasticsearch healthy *before* it starts.
Compose enforces this with healthchecks, but a slow first boot can still
time out.

```bash
docker restart soc-thehive
./scripts/logs.sh thehive
```

If Cassandra never goes healthy, its cluster name probably disagrees with
existing data:

```bash
docker compose down
docker volume rm soc_cassandra_data
docker compose up -d
```

### Cortex: analyzers fail with "Cannot connect to Docker daemon"

Cortex runs each analyzer as a container and needs the Docker socket.

Container mode: the socket is mounted; check it exists on the host.

Native mode: the `cortex` user must be in the `docker` group.

```bash
sudo usermod -aG docker cortex && sudo systemctl restart cortex
```

### Cortex: "no analyzers available"

Cortex fetches its catalogue from the internet on first start. Behind a proxy
or offline, that fails silently. Check
**Organisation → Analyzers** — if the list is empty, `./scripts/logs.sh cortex`
will show the fetch error.

### Shuffle: frontend loads, workflows never execute

Orborus is the piece that actually runs workflows, and it needs the Docker
socket.

```bash
docker logs shuffle-orborus --tail 50
```

`SHUFFLE_SWARM_CONFIG=run` (the default here) means standalone containers
rather than Swarm services. If your host uses Swarm, that is worth revisiting.

### Grafana: "No data" on every panel

Three things in order:

1. Is there anything to see? The dashboard queries `wazuh-alerts-*`. With no
   agents there are no alerts.
2. Is the datasource healthy? **Connections → Data sources → Wazuh Indexer →
   Save & test**.
3. Did the OpenSearch plugin install? It needs internet on first start.
   `docker logs soc-grafana | grep -i plugin`.

### Keycloak: realm did not import

Import only happens on an empty database. If Keycloak started once before the
realm file existed:

```bash
docker compose --profile full down
docker volume rm soc_keycloak_db
docker compose --profile full up -d keycloak-db keycloak
```

Or import by hand from the admin console: **Realms → Create → Browse** →
`docker/config/keycloak/soc-realm.json`.

---

## Ports and addresses

### "port is already allocated"

Something else owns it.

```bash
sudo ss -ltnp | grep -E ':(8443|9200|9000|9001|8444|3000|3001|8082)'
```

Change the number in `.env` and `./scripts/start.sh`. Port 514/udp is a
common collision on hosts already running rsyslog.

### Agents cannot reach the manager

`SOC_HOST` was probably left as `127.0.0.1`. Agents on other machines need a
routable address.

```bash
grep SOC_HOST .env
```

Fix it in `.env`, then `./scripts/start.sh`. Also open 1514/tcp and 1515/tcp
on the host firewall.

---

## Starting over

Nuclear, keeps your answers:

```bash
./scripts/uninstall.sh          # say no to removing .env
sudo ./install.sh -y
```

Nuclear, forgets everything:

```bash
./scripts/uninstall.sh          # say yes to removing .env
make clean
sudo ./install.sh
```

---

## Still stuck

Open an issue with:

- OS and version, `docker version`
- install mode and profile (top of `.env`)
- the last 50 lines of `install.log`
- `./scripts/status.sh` output
- `docker compose --profile full ps` from the `docker/` directory

Please redact `credentials.txt` and any password out of `.env` before
pasting.
