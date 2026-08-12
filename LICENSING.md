# Licensing

This project calls itself "open source". That is a claim, and claims should
be checkable. Here is every component it deploys, its licence, and where to
verify it yourself.

**Verified: August 2026.** Licences change — TheHive's did. If you are
reading this much later, re-check before relying on it.

---

## The stack

| Component | Role | Licence | OSI-approved | Verify |
|---|---|---|---|---|
| Wazuh | SIEM, agents, detection | GPL-2.0 | ✅ | [LICENSE](https://github.com/wazuh/wazuh/blob/master/LICENSE) |
| Wazuh indexer | Alert storage | Apache-2.0 (OpenSearch fork) | ✅ | [repo](https://github.com/wazuh/wazuh-indexer) |
| Wazuh dashboard | Alert UI | Apache-2.0 (OpenSearch Dashboards fork) | ✅ | [repo](https://github.com/wazuh/wazuh-dashboard) |
| Suricata | Network IDS | GPL-2.0 | ✅ | [LICENSE](https://github.com/OISF/suricata/blob/master/LICENSE) |
| **DFIR-IRIS** | **Case management** | **LGPL-3.0** | ✅ | [LICENSE.txt](https://github.com/dfir-iris/iris-web/blob/master/LICENSE.txt) |
| **IntelOwl** | **Enrichment / analyzers** | **AGPL-3.0** | ✅ | [LICENSE](https://github.com/intelowlproject/IntelOwl/blob/master/LICENSE) |
| MISP | Threat intel | AGPL-3.0 | ✅ | [LICENSE](https://github.com/MISP/MISP/blob/2.5/LICENSE) |
| Shuffle | SOAR / automation | AGPL-3.0 (apps and SDK MIT) | ✅ | [LICENSE](https://github.com/Shuffle/Shuffle/blob/main/LICENSE) |
| Grafana | Dashboards | AGPL-3.0 | ✅ | [LICENSE](https://github.com/grafana/grafana/blob/main/LICENSE) |
| Keycloak | SSO / identity | Apache-2.0 | ✅ | [LICENSE](https://github.com/keycloak/keycloak/blob/main/LICENSE.txt) |

### Supporting infrastructure

| Component | Used by | Licence | OSI-approved |
|---|---|---|---|
| PostgreSQL | IRIS, IntelOwl, Keycloak | PostgreSQL Licence | ✅ |
| MariaDB | MISP | GPL-2.0 | ✅ |
| Redis 6.2.7 | IntelOwl | BSD-3-Clause | ✅ |
| Valkey | MISP | BSD-3-Clause | ✅ |
| RabbitMQ | IRIS worker queue | MPL-2.0 | ✅ |
| OpenSearch | Shuffle datastore | Apache-2.0 | ✅ |
| nginx | IRIS, IntelOwl | BSD-2-Clause | ✅ |

**Every component in the default stack is under an OSI-approved licence.**
No source-available tiers, no community editions with user caps, no licence
keys, no feature gates.

> On Redis specifically: 6.2.7 is BSD-3-Clause, before the 2024 move to
> RSALv2/SSPL. That is the version IntelOwl pins, and it is why the pin is
> left alone. If you bump it past 7.4, you reintroduce a non-OSI component.

---

## What was removed, and why

### TheHive

TheHive 4 was AGPL-3.0. **TheHive 5 is not open source.** StrangeBee moved
it to a proprietary EULA with the 5.0 release in 2022; the source is not
public.

The free "Community" tier is real, but it is a product tier, not a licence:

- **2 users, 1 organisation**
- no SSO of any kind — LDAP, AD, OAuth2 and SAML are all excluded
- no clustering, no case reporting, no custom lifecycles, no email intake
- requires a licence key requested through StrangeBee's portal
- **drops to read-only** after the 14-day trial if you have not registered
- the General Terms restrict use to *"initial discovery, testing, training,
  and education purposes"* and prohibit commercial exploitation

Two of those are disqualifying for this project on their own. A SOC lab
where you cannot demonstrate SSO is missing a component this stack
specifically deploys, and a two-user cap is not a team.

TheHive 4 is not a fallback either: the repository was archived in
December 2025, the last release was 4.1.24 in September 2022, and the
documentation has been taken down.

Sources: [Community General Terms
(PDF)](https://strangebee.com/wp-content/uploads/2024/06/TheHive-5-Community-License-General-Terms-latest.pdf)
· [pricing](https://strangebee.com/thehive-pricing-on-prem/) ·
[licence docs](https://docs.strangebee.com/thehive/installation/licenses/about-licenses/)

**Replaced by DFIR-IRIS** (LGPL-3.0), which has no tiers, no key, and
supports OIDC — so Keycloak works.

### Cortex

This one is worth being precise about, because it is easy to get wrong:
**Cortex is still AGPL-3.0.** It was not relicensed when StrangeBee took
over TheHive. We checked the `LICENSE` blob at tags 3.2.1, 4.0.0, 4.1.0 and
`master` — all byte-identical, unmodified AGPLv3 — and StrangeBee state they
have no plans to change it. Cortex 4.1.0 shipped in June 2026 and
Cortex-Analyzers is still actively maintained.

Cortex was removed for a different reason: **it drags Elasticsearch in.**

Cortex 4.x requires Elasticsearch 8 (4.0 dropped ES 7 entirely), OpenSearch
is not supported, and Elasticsearch has been dual-licensed SSPL / Elastic
License 2.0 since 7.11. Neither is OSI-approved. Elastic's 2024 AGPL
announcement does not help: it is a source-code option only, and Elastic
confirm they publish no AGPL binaries or images.

So keeping Cortex meant shipping one Elastic-licensed container and
explaining the asterisk. **Replaced by IntelOwl** (AGPL-3.0, PostgreSQL +
Redis, Elasticsearch strictly optional and switched off here), which removes
the dependency entirely.

If you want Cortex back, it is a legitimate choice and an AGPL one — you are
accepting an Elastic-licensed Elasticsearch alongside it. Nothing in this
repo stops you.

---

## What we gave up

Being straight about the cost of this swap:

**IRIS is not TheHive.** TheHive's one-click "run all analyzers on this
observable" with rendered report templates is genuinely better than IRIS's
module equivalent. IRIS's own README describes the project as "still in its
early stage" and advises against running `master` in production. Its release
cadence is slower and its RBAC is simpler.

**IntelOwl is not Cortex.** No responders — Cortex separates analyzers from
responders, and IntelOwl's pivots and connectors only partly cover that, so
response actions belong in Shuffle. Cortex-Analyzers has nine years of
integrations behind it. IntelOwl also has no OIDC (Google OAuth2, LDAP and
RADIUS only), so putting it behind Keycloak needs oauth2-proxy.

**Neither has an official Wazuh integration.** The Wazuh→IRIS forwarder in
`docker/config/wazuh/integrations/` is ours, written for this project.
Wazuh publish a similar community script but describe it as unofficial.

That is the trade. A stack you can audit, deploy and modify without asking
anyone's permission, against two components that are individually less
polished than what they replace.

---

## This project's own licence

MIT — see [LICENSE](LICENSE). It is an installer and configuration layer; it
bundles no third-party source code.

Copyleft applies to the components, not to your use of them. Running AGPL
software for your own organisation triggers no distribution obligation. If
you *modify* an AGPL component and expose it as a network service to others,
the AGPL's section 13 applies to you. Deploying it unmodified in your own
SOC does not.

None of this is legal advice, and I am not a lawyer. If licensing terms
matter to your organisation, have someone qualified read them.

---

## Checking it yourself

Every image tag is pinned in `.env` and visible before you run anything:

```bash
cd docker && docker compose --env-file ../.env --profile full config | grep 'image:'
```

The only component fetched as source rather than an image is IntelOwl, which
is cloned at a pinned tag into `vendor/intelowl/` — read
`lib/intelowl.sh` for exactly what that does. Nothing is downloaded from a
URL that is not either an official project domain or a pinned image.

Found something wrong here? Open an issue. A licensing claim that turns out
to be false is the most serious bug this project can have.
