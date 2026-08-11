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

## 2. TheHive — change the default login (2 min)

`http://<your-host>:9000`

TheHive ships with `admin@thehive.local` / `secret`. Log in, then
immediately: **Admin → Users → admin → Change password**.

Then create an organisation (**Admin → Organisations → Add**, call it `soc`)
and a user inside it for yourself. The `admin@thehive.local` account is a
platform admin — it is not the account you work cases in.

---

## 3. Cortex — first-run setup (4 min)

`http://<your-host>:9001`

Cortex deliberately ships with no account. On first load it offers to
**Update Database** — do that, then create the superadmin.

Then:

1. **Organisations → Add** → `soc`
2. Inside `soc`, **Users → Add** → a service account, e.g. `thehive-svc`,
   with roles `read`, `analyze`, `orgadmin`
3. On that user, **Create API Key** → copy it

Give it its own identity rather than reusing a human's. When you rotate a
person's credentials later you will be glad.

While you are here, **Organisation → Analyzers**: enable two or three that
need no API key — `Abuse_Finder`, `FileInfo`, `MaxMind_GeoIP`. Resist
enabling everything. Analyzers that fail on missing API keys fill the job
queue with noise and teach you to ignore it.

---

## 4. Link TheHive to Cortex (1 min)

```bash
./scripts/link-thehive-cortex.sh
```

Paste the API key. The script verifies it against the Cortex API before
writing any config, then restarts TheHive.

Check it worked: in TheHive, **Admin → Cortex** should show the server as
connected.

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
simplest useful workflow: Wazuh alert in → Cortex analyzer → if the verdict
is malicious, create a TheHive case; if it is a known-benign source, close
it. One workflow you trust beats ten you do not.

**Turn on SSO.** [sso.md](sso.md) — the realm, roles and clients are already
provisioned.

**Read the limits.** [production-notes.md](production-notes.md) is what
changes when this stops being a lab.
