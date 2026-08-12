# First run — the 20 minute tour

The installer finished. You have nine services and zero telemetry. This walks
you from that to one real alert flowing end to end.

Open `credentials.txt` and keep it beside you.

---

## 1. Wazuh dashboard (2 min)

`https://<your-host>:8443` — user `admin`, password from `credentials.txt`.

Your browser will warn about the certificate. It is self-signed by the CA the
installer generated; accept it.

You should land on the Wazuh overview with zero agents. That is correct — we
add one in step 5.

Worth looking at now: **Server management → Rules**. Several thousand default
rules are enabled. That number is the reason step 6 exists.

---

## 2. DFIR-IRIS (3 min)

`https://<your-host>:8445` — user `administrator`, password from
`credentials.txt`.

The certificate is one the installer generated, signed by a CA it also
generated. Accept the browser warning. (Upstream ships a certificate that
expired in December 2022, which is why we make our own.)

Two things worth doing immediately:

1. **Change the password.** IRIS prints the administrator password to its
   own log at first boot whether or not you set one:
   `./scripts/logs.sh iris-app | grep create_safe_admin`. Rotate it in
   **Profile → Change password** and the log line stops mattering.
2. **Make yourself a user.** `administrator` is the platform account, not
   the one you work cases in. **Advanced → Users → Add**.

Have a look at **Case → Add case** to see the shape of the thing: cases hold
IOCs, assets, tasks, notes and a timeline. Alerts arrive separately, in the
**Alerts** view, and get promoted into cases — that distinction is the whole
point of the tool.

---

## 3. IntelOwl (3 min)

`http://<your-host>:8001` — user `admin`, password from `credentials.txt`.

The installer created that account for you. If it did not, IntelOwl will
show a login you cannot get past:

```bash
docker exec -ti intelowl_uwsgi python3 manage.py createsuperuser
```

First boot runs a long chain of Django migrations. If you get a 500 page,
wait a couple of minutes and reload — that is expected, not broken.

Then go to **Plugins** and look at the analyzer list. Resist enabling
everything. Start with two or three that need no API key — `Classic_DNS`,
`CryptoScamDB_CheckAPI`, `TalosReputation` are reasonable — and add
key-based ones when you have keys. Analyzers that fail on every job fill the
queue with noise and teach analysts to ignore it.

Try one now: **Scan → Observable**, enter `8.8.8.8`, pick your enabled
analyzers, submit. You should get a job with results in a few seconds.

---

## 4. Link them (2 min)

```bash
./scripts/link-iris-intelowl.sh
```

This mints an IntelOwl API token, verifies it, checks the IRIS worker can
reach IntelOwl over the SOC network, and prints two values to paste into
IRIS under **Advanced → Modules** → the IntelOwl module (it ships
preinstalled).

Both values also land in `credentials.txt`, so you are not scrolling back
through terminal output later.

---

## 5. Enrol one agent (5 min)

This is the step that turns the lab from a screenshot into a SOC. Full
instructions in [enroll-agents.md](enroll-agents.md); the short version for a
Linux host:

```bash
curl -sO https://packages.wazuh.com/4.x/apt/pool/main/w/wazuh-agent/wazuh-agent_4.14.7-1_amd64.deb
sudo WAZUH_MANAGER='<your-host>' dpkg -i ./wazuh-agent_4.14.7-1_amd64.deb
sudo systemctl enable --now wazuh-agent
```

Within a minute the agent appears in the Wazuh dashboard under
**Agents**. Give it a few minutes to send its first inventory scan.

---

## 6. Generate a real alert (2 min)

On the machine running the agent:

```bash
# Five failed sudo attempts in a row
for i in $(seq 1 5); do echo 'wrongpassword' | sudo -S -k true 2>/dev/null; done
```

In the Wazuh dashboard, **Threat Hunting** with the time range set to the
last 15 minutes. You should see authentication failure events, and the
correlation rule firing after the repeats.

That is the whole pipeline in miniature: agent → manager → rule → indexer →
dashboard.

Now connect it to case management:

```bash
./scripts/connect-wazuh-iris.sh
```

Re-run the failed-sudo loop and the same alert should appear in IRIS under
**Alerts**. It arrives as an alert, not a case — you promote what matters.
Auto-creating a case per Wazuh alert is how you end up with four hundred
open cases nobody reads.

---

## 7. Add one MISP feed (3 min)

`https://<your-host>:8444` — the email and password are in
`credentials.txt`.

**Sync Actions → Feeds**. MISP ships with a default feed list, all disabled.
Enable exactly one — `CIRCL OSINT Feed` is a reasonable first choice — then
**Fetch and store all feed data** for that one feed.

Once events exist and are published:

```bash
./scripts/sync-misp-to-wazuh.sh
```

This pulls published, IDS-flagged, warninglist-filtered IP indicators into a
Wazuh CDB list. Rule `100020` matches against it at **level 10** — it opens a
case, it does not block. Enabling every feed and wiring it to an auto-block
is the single fastest way to make your SOC untrustworthy.

---

## 8. Record a baseline (1 min)

Before you tune anything, write down:

- alerts per day at level 7+ (Grafana → SOC → SOC Overview)
- distinct rules firing
- how long from event to visible alert

MTTD and MTTR only mean something against a number you recorded first. Put it
in a text file and commit it.

---

## Where to go next

**Tune.** Open Grafana's *Top 10 rules by volume* panel. That list is your
tuning backlog, ordered. Work top-down, and disable in
`docker/config/wazuh/rules/local_rules.xml` so the change is in Git.

**Automate one thing.** In Shuffle (`http://<your-host>:3001`), build the
simplest useful workflow: Wazuh alert in → IntelOwl analysis → if the
verdict is malicious, promote the IRIS alert to a case; if it is a
known-benign source, close it. One workflow you trust beats ten you do not.

**Turn on SSO.** [sso.md](sso.md) — the realm, roles and clients are already
provisioned.

**Read the limits.** [production-notes.md](production-notes.md) is what
changes when this stops being a lab.
