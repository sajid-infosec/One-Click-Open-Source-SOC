# Troubleshooting

Start here: `install.log` in the repo root has the full transcript, and
`./scripts/status.sh` shows what is actually up.

---

## The big three

### Containers exit immediately, or the indexer restarts in a loop

Almost always memory. Two JVMs plus five databases is still heavy, even
after dropping Cassandra and Elasticsearch.

```bash
docker stats --no-stream
docker inspect soc-wazuh-indexer --format '{{.State.OOMKilled}}'
```

`true` means it was OOM-killed. Fix, in order of preference:

1. Raise Docker's memory limit (Docker Desktop → Settings → Resources).
   On WSL2, `%UserProfile%\.wslconfig` → `[wsl2]` / `memory=24GB`, then
   `wsl --shutdown`.
2. Re-run with `--profile core`.
3. Shrink the heaps in `.env` — `WAZUH_INDEXER_HEAP` and
   `SHUFFLE_OPENSEARCH_HEAP` — then `./scripts/start.sh`.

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

### DFIR-IRIS: browser refuses to connect / certificate error

Two different problems that look alike.

If the browser says the certificate is **expired**, you are somehow using
the one upstream ships — it expired on 9 December 2022. Regenerate:

```bash
rm -rf docker/config/iris/certificates/web_certificates
SOC_RESET=1 ./install-macos.sh -y      # or: sudo ./install.sh -y
```

If it says **untrusted** or **self-signed**, that is expected. Accept it, or
import `docker/config/iris/certificates/rootCA/irisRootCACert.pem` into your
trust store.

### DFIR-IRIS: app container restarts, or 500 on every page

Check the database first — the app cannot start without it:

```bash
./scripts/logs.sh iris-db
./scripts/logs.sh iris-app
```

`could not translate host name` or an authentication failure means the
Postgres password is the problem. IRIS builds its connection URI by plain
string interpolation, so a password containing `+ / # @` breaks it. The
installer regenerates such passwords automatically; if you edited `.env` by
hand, use alphanumerics only.

If you changed a Postgres password after the first run, the database still
has the old one. Either set it back, or wipe and start over:

```bash
cd docker && docker compose down
docker volume rm soc_iris_db
cd .. && sudo ./install.sh -y
```

That deletes every case and alert.

### DFIR-IRIS: I do not know the admin password

It is in `credentials.txt`, and IRIS also logs it at first boot:

```bash
./scripts/logs.sh iris-app | grep create_safe_admin
```

Note that `IRIS_ADM_PASSWORD` in `.env` is read **only** when the account is
first created. Changing it later does nothing — rotate the password in the
UI instead.

### IntelOwl: 500 errors right after install

Expected for the first few minutes. The uwsgi entrypoint runs a long chain
of Django migrations before serving; upstream sets the healthcheck start
period to 300 seconds for exactly this reason.

```bash
docker inspect intelowl_uwsgi --format '{{.State.Health.Status}}'
./scripts/logs.sh intelowl
```

Wait for `healthy`, then reload.

### IntelOwl: cannot log in / no admin account

The installer creates the superuser after migrations finish. If that timed
out, create it yourself:

```bash
docker exec -ti intelowl_uwsgi python3 manage.py createsuperuser
```

### IntelOwl: analyzers all fail

Most likely they need API keys you have not set. Check the job's report —
IntelOwl names the missing secret. Configure keys under **Plugins → Plugin
config**, or disable the analyzers you cannot feed.

The other common cause is no outbound internet from the container.

### IntelOwl: containers missing entirely

IntelOwl is a **separate Compose project**, cloned into `vendor/intelowl/`.
If that directory is missing, nothing will start:

```bash
ls vendor/intelowl/docker/default.yml
./scripts/start.sh
```

To re-fetch it, delete `vendor/` and re-run the installer.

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
sudo ss -ltnp | grep -E ':(8443|9200|8445|8001|8444|3000|3001|8082)'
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
- whether the problem is in the main stack or the IntelOwl project
- the last 50 lines of `install.log`
- `./scripts/status.sh` output
- `docker compose --profile full ps` from the `docker/` directory

Please redact `credentials.txt` and any password out of `.env` before
pasting.
