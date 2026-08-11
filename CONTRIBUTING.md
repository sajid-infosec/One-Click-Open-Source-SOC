# Contributing

Fixes for distro quirks, version bumps and documentation corrections are all
welcome. So are honest reports of "this did not work on my machine" — that is
the whole point of an installer.

## Before you open a PR

```bash
make lint        # shellcheck, warning level, on every shell script
make validate    # the compose file renders with the full profile
```

PowerShell:

```powershell
$null = [System.Management.Automation.Language.Parser]::ParseFile(
  './install-windows.ps1', [ref]$null, [ref]$errors)
```

CI runs all three.

## Ground rules

**Every prompt needs a default.** The promise of this project is that you can
press Enter through the entire install, or pipe from `/dev/null`, and still
get a working lab. A question with no default breaks that. Use `ask`,
`ask_secret` or `ask_yesno` from `lib/common.sh` — they handle the default,
the timeout and the non-interactive case for you.

**No hardcoded credentials.** Ever, including in examples and docs. Generate
them.

**Everything must be idempotent.** Re-running an installer must not
regenerate a working PKI, re-ask an answered question, or invalidate a live
cluster. Check for the artefact before creating it.

**Pin versions in `.env`, never in `docker-compose.yml`.** The point is that
someone can bump one component without editing a tracked file.

**Keep the three installers behaviourally identical.** Same questions, same
defaults, same `.env` keys, same output. If you add a question to
`lib/configure.sh`, add it to `install-windows.ps1` in the same PR.

**Say what does not work.** This project's documentation is deliberately
honest about Suricata in Docker, TLS blindness, ruleset noise and the
operational tax of nine components. Please keep that tone — a limitation
documented is worth more than a limitation discovered at 2am.

## Adding a component

1. Add the service to `docker/docker-compose.yml` with a profile
2. Add its version, ports and credentials to `lib/configure.sh` **and**
   `install-windows.ps1`
3. Add native install steps to `linux/native-install.sh` only if upstream
   actually maintains a package — if they ship Docker only, say so in a
   comment and use containers
4. Update `docs/ports.md`, `docs/versions.md` and the README table
5. Add it to `scripts/status.sh` and `scripts/status.ps1`

## Style

Shell: `bash`, `shellcheck`-clean at warning level, functions prefixed
`soc_` when they are part of the shared library. Prefer explicit over
clever — this code runs as root on other people's machines.

PowerShell: `Verb-Noun` function names, `Set-StrictMode -Version 2.0`,
no aliases.

Comments should explain *why*, not restate the code. The compose file and
the rule files carry a fair amount of reasoning on purpose; that is
documentation people actually read.

## Testing

There is no automated end-to-end test — spinning up nine components in CI is
not practical. So please say in the PR what you actually ran:

- OS and version
- install mode and profile
- whether the stack came up, and which services you reached

A PR that says "tested on Debian 12, `--mode native --profile core`, all four
services reachable" is far more useful than one that says "should work".
