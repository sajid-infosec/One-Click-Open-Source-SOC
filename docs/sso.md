# Single sign-on with Keycloak

Keycloak is deployed on day one on purpose. Retrofitting SSO across nine
tools once they all have their own user tables, API keys and sessions is the
most miserable job in this whole build.

The installer provisions a `soc` realm with roles, groups and one OIDC
client per tool. What it cannot do is paste each client secret into each
tool — those secrets do not exist until Keycloak has started.

---

## What is already there

Realm `soc` at `http://<SOC_HOST>:8082/realms/soc`.

**Roles**

| Role | Intended for |
|---|---|
| `soc-analyst` | works the queue: reads cases, runs analyzers, closes alerts |
| `soc-engineer` | writes detections and automation |
| `soc-admin` | administers the platform |
| `soc-readonly` | management and audit, dashboards only |

**Groups** — `analysts`, `engineers`, `admins`, `observers`. New users land
in `observers` by default, which is the right direction to fail.

**Clients** — `thehive`, `cortex`, `misp`, `grafana`, `shuffle` (OIDC) and
`wazuh-dashboard` (SAML), with redirect URIs already pointing at your
`SOC_HOST`.

**Policy** — brute-force protection on, 12-character minimum with mixed
case and digits, TOTP configured as the OTP type.

---

## Turn on MFA first

Before wiring any tool in: **Authentication → Required actions → Configure
OTP → Set as default action**.

If you only do one thing from this page, do that one. SSO without MFA moves
your risk, it does not reduce it.

---

## Wiring each tool

The pattern is the same everywhere: copy the client secret from
**Clients → *client* → Credentials**, then paste it into the tool.

### Grafana

Easiest one, and a good first test.

```ini
# docker/config/grafana/grafana.ini, or as GF_ environment variables
[auth.generic_oauth]
enabled = true
name = Keycloak
allow_sign_up = true
client_id = grafana
client_secret = <from Keycloak>
scopes = openid profile email
auth_url = http://<SOC_HOST>:8082/realms/soc/protocol/openid-connect/auth
token_url = http://<SOC_HOST>:8082/realms/soc/protocol/openid-connect/token
api_url = http://<SOC_HOST>:8082/realms/soc/protocol/openid-connect/userinfo
role_attribute_path = contains(roles[*], 'soc-admin') && 'Admin' || contains(roles[*], 'soc-engineer') && 'Editor' || 'Viewer'
```

The `role_attribute_path` line is what maps realm roles onto Grafana's own
permission model. Without it everyone lands as Viewer.

### TheHive

Uncomment the `auth` block in
`docker/config/thehive/application.conf.example`, fill in the secret, copy
it to `application.conf`, and follow the mounting instructions at the top of
that file.

### Cortex

Add `oauth2` to the `auth.provider` list in
`docker/config/cortex/application.conf` and configure the endpoints the same
way. Note that Cortex API keys keep working alongside SSO — that is what the
TheHive service account uses.

### MISP

MISP needs its OIDC plugin enabled: **Administration → Server Settings →
Plugin → OIDC**. Set the provider URL, client ID `misp`, and the secret.

### Shuffle

**Admin → Organisation → SSO**. Shuffle supports OpenID Connect and SAML;
OIDC against the `shuffle` client is the simpler path.

### Wazuh dashboard

The only SAML one. Wazuh's OpenSearch security plugin needs
`config.yml` edited to add a SAML auth domain pointing at the realm's SAML
descriptor:

```
http://<SOC_HOST>:8082/realms/soc/protocol/saml/descriptor
```

Wazuh's own documentation covers this in more detail than is worth
reproducing here, and it is the fiddliest of the six. Leave it for last.

---

## Order of work

1. MFA as a required action
2. Grafana — quick, and proves the realm works
3. TheHive and Cortex — the tools analysts live in
4. MISP
5. Shuffle
6. Wazuh dashboard (SAML)

After each one, log in as a test user in each group and confirm the role
mapping actually restricts what you expect. An SSO integration that
authenticates everyone as an admin is worse than no SSO at all.

---

## Production

The realm ships in `start-dev` mode on the native path and behind plain HTTP
in the container path. Before this is real: PostgreSQL, `kc.sh start`, a
proper `KC_HOSTNAME`, and TLS. See
[production-notes.md](production-notes.md).
