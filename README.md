<div align="center">

# One Click Open Source SOC

**A complete open-source Security Operations Centre, deployed with one command.**

Wazuh · Suricata · TheHive · Cortex · MISP · Shuffle · Grafana · Keycloak

[![Lint](https://github.com/OWNER/one-click-open-source-soc/actions/workflows/lint.yml/badge.svg)](../../actions/workflows/lint.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

</div>

---

Nine components, one command, no licence key and no per-GB ingestion bill.

Every question the installer asks has a default. Press Enter, walk away, or
pipe from `/dev/null` — you still get a working lab. Passwords are generated
per install and written to `credentials.txt`; nothing is hardcoded, so there
is no shared password on GitHub for someone to try against your box.

```bash
git clone https://github.com/OWNER/one-click-open-source-soc.git
cd one-click-open-source-soc

sudo ./install.sh          # Linux
./install-macos.sh         # macOS
.\install-windows.ps1      # Windows (PowerShell)
```

Add `-y` (or `-Yes` on Windows) to skip every prompt.

---

## See it run

<!--
  Drop a recording in docs/media/ and uncomment the line below.
  docs/media/README.md has the asciinema and screenshot recipes.
-->
<!-- <div align="center"><img src="docs/media/install.gif" alt="The installer running end to end" width="720"></div> -->

> **Recording wanted.** `docs/media/` ships empty on purpose — a demo is
> worth more from someone who has actually run this on their own hardware
> than from a staged capture. If you record one, a PR is welcome.
>
> Wanted: `install.gif`, plus `wazuh-dashboard.png`, `thehive-case.png`,
> `grafana-overview.png` and `shuffle-workflow.png`.
> [docs/media/README.md](docs/media/README.md) has the asciinema recipe, the
> sizing conventions, and the redaction checklist — the installer prints real
> credentials to the terminal, so read that before publishing anything.

---

## Contents

- [What you get](#what-you-get)
- [Requirements](#requirements)
- [Install](#install)
- [What the installer asks](#what-the-installer-asks)
- [Ports](#ports)
- [Day one](#day-one)
- [Operating the lab](#operating-the-lab)
- [Design decisions](#design-decisions)
- [Honest limitations](#honest-limitations)
- [Troubleshooting](#troubleshooting)
- [Uninstall](#uninstall)

---

## What you get

<div align="center">
  <img src="docs/soc-architecture.png" alt="SOC architecture: collection into Wazuh, through Shuffle to Cortex and MISP, into TheHive, out to response actions, with Keycloak and Grafana across everything" width="640">
</div>

| Layer | Component | What it does here |
|---|---|---|
| Collection | **Wazuh agents** | Endpoint and server telemetry, FIM, SCA |
| Collection | **Suricata** | Network IDS on a mirror port (Linux native path) |
| Collection | **syslog** | pfSense, switches, anything that speaks RFC 5424 |
| Detection | **Wazuh manager + indexer** | Log analysis, correlation, MITRE ATT&CK mapping |
| Enrichment | **Cortex** | Runs analyzers against every observable |
| Intel | **MISP** | IOC backbone, feeds Cortex and Wazuh CDB lists |
| Cases | **TheHive** | Alerts become cases with tasks, not a raw queue |
| Automation | **Shuffle** | Alert → enrich → decide → act |
| Visibility | **Grafana** | Coverage, volume, tuning backlog |
| Identity | **Keycloak** | SSO, MFA and RBAC in front of everything |

Two profiles:

- **`full`** — all nine. Roughly 16 GB RAM minimum, 24 GB to be comfortable.
- **`core`** — Wazuh + TheHive + Cortex + MISP. Roughly 10 GB. Runs on a normal laptop.

The installer picks `core` automatically when it sees under 16 GB.

---

## Requirements

| | Minimum | Comfortable |
|---|---|---|
| RAM | 16 GB (`full`) / 8 GB (`core`) | 24 GB |
| CPU | 4 cores | 8 cores |
| Disk | 50 GB free | 100 GB+ |
| OS | Ubuntu 22.04+/Debian 12+, macOS 13+, Windows 10/11 | — |

**Linux** needs Docker for MISP, Shuffle and the Cortex analyzers even in
native mode. The installer offers to install it for you.

**macOS and Windows** need Docker Desktop, and you must raise its memory
limit — the default 8 GB will get the indexer OOM-killed twenty minutes into
the first run. Docker Desktop → Settings → Resources → Memory.

**Apple Silicon** — enable Rosetta in Docker Desktop → General. Cortex has
no arm64 image.

---

## Install

### Linux

```bash
sudo ./install.sh                    # guided, native where native exists
sudo ./install.sh -y                 # every default, no questions
sudo ./install.sh --profile core     # lighter stack
sudo ./install.sh --mode docker      # containers only, any distro
```

Two modes, and the difference is deliberate:

**`native`** (default on Debian/Ubuntu) installs Wazuh, Suricata, TheHive,
Cortex, Grafana and Keycloak as host packages and services — the way you
would build a real sensor. Agents enrol against a real manager, and Suricata
watches a real interface.

MISP and Shuffle still run in containers, because that is the only
deployment method their maintainers support. MISP's native installer is a
2000-line monolith that pins its own PHP stack; Shuffle ships
`docker-compose.yml` and nothing else. Pretending otherwise would be
theatre.

**`docker`** runs everything in containers. Any distro, easiest teardown,
identical to what macOS and Windows run.

### macOS

```bash
./install-macos.sh
./install-macos.sh -y --profile core
```

No `sudo` — Docker Desktop runs as your user, and root-owned files in the
repo will break the next run.

### Windows

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
.\install-windows.ps1
```

WSL2 backend, Linux containers. If Docker is in Windows container mode,
right-click the tray icon → *Switch to Linux containers*.

On WSL2 the memory ceiling lives in `%UserProfile%\.wslconfig`:

```ini
[wsl2]
memory=24GB
```

then `wsl --shutdown`.

---

## What the installer asks

Six questions. Every one has a default, and every prompt times out after 60
seconds and takes that default.

| Question | Default |
|---|---|
| Address for this SOC | auto-detected LAN IP |
| Timezone | system timezone |
| Profile | `full`, or `core` under 16 GB |
| Suricata interface | default route interface |
| Generate all passwords automatically | yes — 24-char random, per install |
| Customise host ports | no |

Answer "no" to the password question and it asks for each of the ten
individually, still defaulting to a generated one if you press Enter.

Everything lands in `.env` (mode 600). Re-running the installer reads it back
and skips questions you have already answered. `--reset` starts over.

Credentials are written to `credentials.txt` (mode 600, gitignored).

### Unattended

```bash
sudo ./install.sh -y --profile core --timeout 5
```

Or drive it entirely from the environment — anything already set is never
asked for:

```bash
SOC_HOST=10.0.0.50 SOC_PROFILE=full \
WAZUH_INDEXER_PASSWORD='...' MISP_ADMIN_PASSWORD='...' \
sudo -E ./install.sh -y
```

---

## Ports

All overridable in `.env`. Defaults avoid the usual clashes.

| Service | Port | Notes |
|---|---|---|
| Wazuh dashboard | 8443 | HTTPS, self-signed |
| Wazuh indexer | 9200 | HTTPS |
| Wazuh API | 55000 | |
| Wazuh agents | 1514/tcp, 1515/tcp | events, enrolment |
| Syslog | 514/udp | pfSense and friends |
| TheHive | 9000 | |
| Cortex | 9001 | |
| MISP | 8444 (https), 8081 (http) | |
| Shuffle | 3001 (http), 3443 (https) | `full` only |
| Grafana | 3000 | `full` only |
| Keycloak | 8082 | `full` only |

Elasticsearch and Shuffle's OpenSearch are deliberately **not** published to
the host. They live on the internal Docker network.

---

## Day one

The lab is up. It is not yet a SOC. In order:

1. **Change TheHive's default login.** It ships `admin@thehive.local` /
   `secret`. Do this before anything else.
2. **Set up Cortex.** It has no default account by design — create the first
   superadmin, an organisation, then a service user with `read, analyze,
   orgadmin`.
3. **Link them:** `./scripts/link-thehive-cortex.sh` — it verifies the API
   key before writing any config.
4. **Enrol one agent.** See [docs/enroll-agents.md](docs/enroll-agents.md).
   One agent producing real telemetry teaches you more than nine idle
   services.
5. **Add one MISP feed.** Not all of them. Publish it, then
   `./scripts/sync-misp-to-wazuh.sh`.
6. **Record a baseline.** MTTD and MTTR only mean something against a number
   you wrote down first.

[docs/first-run.md](docs/first-run.md) is the guided version, about 20
minutes.

---

## Operating the lab

```bash
./scripts/status.sh                  # what is up, and on which port
./scripts/logs.sh thehive            # follow one service
./scripts/stop.sh                    # pause, keep data
./scripts/start.sh                   # resume
./scripts/sync-misp-to-wazuh.sh      # refresh IOC lists
./scripts/uninstall.sh               # tear down
```

Windows: `.\scripts\status.ps1`.

`make help` lists the same things if you prefer make.

### Detection as code

Custom rules and decoders live in Git, not in a web UI:

```
docker/config/wazuh/rules/local_rules.xml
docker/config/wazuh/decoders/local_decoder.xml
```

They are mounted into the manager. Edit, commit, restart. A rule edited live
in a UI is a rule nobody can roll back — this is the one architectural
decision in the whole project that is worth copying even if you use nothing
else here.

Test before you commit:

```bash
docker exec -it soc-wazuh-manager /var/ossec/bin/wazuh-logtest
```

---

## Design decisions

**Passwords are generated, never shipped.** Ten unique 24-character
credentials per install, written to `credentials.txt` with mode 600. The
Wazuh indexer's bcrypt hashes are computed by the hash tool *inside the
indexer image*, so there is no bcrypt dependency on your machine and the
format is guaranteed to match.

**Versions are pinned, and overridable.** Every image tag comes from `.env`.
Bump one component without touching the compose file. See
[docs/versions.md](docs/versions.md).

**Idempotent.** Re-running an installer does not regenerate a working PKI,
does not re-ask answered questions, and does not invalidate a live cluster.

**One Elasticsearch for TheHive and Cortex.** Separate indices, shared
instance. That saves several GB of heap and is a lab-appropriate trade-off;
StrangeBee recommend separate instances in production, and
[docs/production-notes.md](docs/production-notes.md) says what else changes.

**Keycloak on day one.** Retrofitting SSO across nine tools after the fact
is the most miserable job in this build. The realm, roles and clients are
provisioned at install time so it is there when you want it.

**MISP does not auto-pull every feed.** `CRON_PULLALL=0`. Raw IOC feeds
wired straight into auto-block is the fastest way to build a
false-positive generator. The shipped correlation rule fires at level 10 —
it opens a case, it does not block.

---

## Honest limitations

This is a lab. Being straight about what it is not:

**Suricata in Docker cannot see your LAN.** On macOS and Windows the
container sees the Docker VM's virtual network. That is a hypervisor
boundary, not a config mistake. Use it to replay PCAPs and learn the
pipeline; use the Linux native path with a mirror port for real traffic.

**Suricata on a mirror port still cannot read TLS.** Most of your traffic is
encrypted. Without TLS interception or JA3/JA4 fingerprinting, network IDS
gives you far less than the tutorials imply. In practice endpoint telemetry
carries more weight than network telemetry here.

**Default rulesets are noisy on purpose.** They are a starting point, not a
detection strategy. Expect to disable a large share of them. Tuning is not a
phase you finish; it is the job.

**Nine components means nine upgrade cycles.** Nine sets of certificate
renewals, nine sets of breaking changes. Commercial SIEM cost is a line
item; open-source cost is your calendar. This installer removes the *first*
day of that work, not the rest of it.

**Nothing here replaces vendor support at 3am during a live incident.**

**The lab posture is not a production posture.** Self-signed certificates,
Elasticsearch with security disabled on an internal network, Keycloak in
`start-dev` on the native path, and containers with access to the Docker
socket (Cortex and Shuffle need it to run analyzers and workflows — see
[SECURITY.md](SECURITY.md)). Do not expose this to the internet.

---

## Troubleshooting

Start with [docs/troubleshooting.md](docs/troubleshooting.md). The three
things that account for most first-run failures:

**Containers exit immediately / the indexer restarts in a loop** — almost
always memory. Raise Docker's allocation, or use `--profile core`.

**`max virtual memory areas vm.max_map_count [65530] is too low`** — the
search engines need 262144. The Linux installer sets it; on Docker Desktop
it is inside the VM and usually already correct.

**MISP takes forever on first boot** — it is initialising its database and
GPG keyring. Five to ten minutes is normal. `./scripts/logs.sh misp-core`.

Full install log: `install.log` in the repo root.

---

## Uninstall

```bash
./scripts/uninstall.sh               # containers + volumes
./scripts/uninstall.sh --keep-data   # containers only
sudo ./scripts/uninstall.sh --all    # also purge native packages
```

It asks before deleting anything, and asks separately before removing
`.env` and `credentials.txt`.

---

## Contributing

Issues and pull requests welcome — especially distro-specific fixes and
version bumps. See [CONTRIBUTING.md](CONTRIBUTING.md).

CI runs `shellcheck` on every shell script, validates the compose file, and
parse-checks the PowerShell.

## License

MIT — see [LICENSE](LICENSE).

Each bundled component keeps its own licence: Wazuh (GPLv2), Suricata
(GPLv2), TheHive and Cortex (AGPLv3), MISP (AGPLv3), Shuffle (AGPLv3),
Grafana (AGPLv3), Keycloak (Apache 2.0). The Elasticsearch image used by
TheHive and Cortex is Elastic-licensed (SSPL/ELv2), not OSI open source —
noted here because people are usually surprised by it.
