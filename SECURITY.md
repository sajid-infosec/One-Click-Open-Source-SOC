# Security

## Reporting a vulnerability

Open a private security advisory through GitHub (**Security → Report a
vulnerability**) rather than a public issue. If that is not available, open an
issue titled "security contact request" without technical detail and a
maintainer will follow up.

Please report issues in *this installer* here. Vulnerabilities in Wazuh,
Suricata, DFIR-IRIS, IntelOwl, MISP, Shuffle, Grafana or Keycloak belong
with those projects.

## What this project does with your secrets

- Fifteen credentials are generated per install, 24 characters, from
  `openssl rand` or `/dev/urandom` (on Windows,
  `RandomNumberGenerator`). Nothing is hardcoded — there is no shared default
  password in this repository to try against your lab.
- They are written to `.env` and `credentials.txt` with mode 600 on
  Unix, and with an owner-only ACL on Windows.
- Both files are in `.gitignore`, along with the generated PKI, the rendered
  `internal_users.yml` and the rendered Keycloak realm.
- Wazuh indexer password hashes are computed by the bcrypt tool *inside the
  indexer image*, so plaintext passwords are never written into a config
  file that stays on disk.

If you fork this repo, check `git status` before your first commit.

## Known-accepted risks in the lab posture

These are deliberate, documented trade-offs for a lab. Read
[docs/production-notes.md](docs/production-notes.md) before deploying
anything resembling this for real.

**Docker socket access.** Shuffle mounts `/var/run/docker.sock` to run
workflow steps as containers, and it does not work without it. Access to the
Docker socket is equivalent to root on the host — treat that container as
trusted as the host itself. Mitigations: a socket proxy with a restricted
API surface, a dedicated Docker host, or rootless Docker.

Worth noting as an improvement: this used to apply to Cortex as well, which
ran every analyzer as a container. IntelOwl runs its default analyzers
in-process, so the socket grant is down from two containers to one.

**Unauthenticated internal services.** IRIS's PostgreSQL and RabbitMQ,
IntelOwl's PostgreSQL and Redis, MISP's MariaDB and Shuffle's OpenSearch all
run without meaningful authentication and are deliberately **not** published
to the host. They are reachable only on the internal Docker network.
Publishing any of those ports would expose an unauthenticated datastore.

**The IRIS administrator password appears in its log.** DFIR-IRIS prints it
at first boot whether or not you supplied one. `./scripts/logs.sh iris-app |
grep create_safe_admin` will show it. Rotate it in the UI if that matters to
you, and be careful about sharing container logs.

**Self-signed certificates.** Wazuh's tier uses Wazuh's own certificate
tool; IRIS gets a CA and server certificate the installer generates, because
the one upstream ships expired in December 2022. Browsers will warn about
both. Replace them with certificates from a CA you trust before this is
anything but a lab.

**Keycloak in development mode** on the native Linux path (`start-dev`, H2
database). The container path uses PostgreSQL but still runs `start-dev`.

**Suricata capabilities.** `NET_ADMIN`, `NET_RAW`, `SYS_NICE` — required for
packet capture.

## Do not expose this to the internet

Not one component. Bind the consoles to localhost or put the whole thing
behind a VPN. The only ports that should be reachable from your network are
the Wazuh agent ports (1514/tcp, 1515/tcp) and, if you use it, syslog
(514/udp) restricted to known source ranges.

## Supply chain

Every image tag and package version is pinned in `.env` and can be audited
before you run anything. Nothing is fetched from a URL that is not either an
official project domain or a pinned container image.

The installers download and execute two upstream scripts on the native Linux
path: Wazuh's `wazuh-install.sh` from `packages.wazuh.com`, and — only if you
say yes to the prompt — Docker's `get.docker.com`. Both are the installation
methods those projects publish. If you would rather not, install Docker
yourself first and use `--mode docker`.
