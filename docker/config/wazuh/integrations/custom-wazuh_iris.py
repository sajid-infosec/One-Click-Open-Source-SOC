#!/usr/bin/env python3
"""
Wazuh -> DFIR-IRIS alert forwarder.

Wazuh's integrator daemon runs this for every alert at or above the level
configured in ossec.conf, and hands it three positional arguments:

    argv[1]  path to a file containing the alert as JSON
    argv[2]  the value of <api_key>
    argv[3]  the value of <hook_url>

The filename must start with "custom-" or the integrator will not execute it.

Install with scripts/connect-wazuh-iris.sh, which also writes the ossec.conf
block. Doing it by hand:

    cp custom-wazuh_iris.py /var/ossec/integrations/
    chmod 750 /var/ossec/integrations/custom-wazuh_iris.py
    chown root:wazuh /var/ossec/integrations/custom-wazuh_iris.py

Design note. Every alert becomes an IRIS *alert*, not a case. Analysts
promote what matters. Auto-creating a case per Wazuh alert is how you end up
with four hundred open cases and a team that has stopped reading them.

Part of One Click Open Source SOC. MIT licensed.
"""

import json
import logging
import os
import sys
from datetime import datetime, timezone

try:
    import requests
except ImportError:  # pragma: no cover
    sys.stderr.write(
        "custom-wazuh_iris: the 'requests' module is missing.\n"
        "Install it into Wazuh's bundled Python:\n"
        "  /var/ossec/framework/python/bin/pip3 install requests\n"
    )
    sys.exit(1)

LOG_PATH = "/var/ossec/logs/integrations.log"
TIMEOUT = int(os.environ.get("IRIS_TIMEOUT", "15"))
VERIFY_TLS = os.environ.get("IRIS_VERIFY_TLS", "false").lower() == "true"
CUSTOMER_ID = int(os.environ.get("IRIS_CUSTOMER_ID", "1"))

logging.basicConfig(
    filename=LOG_PATH,
    level=logging.INFO,
    format="%(asctime)s %(levelname)s wazuh_iris: %(message)s",
)
log = logging.getLogger(__name__)


def severity_from_level(level):
    """Map Wazuh's 0-15 rule levels onto IRIS severity ids.

    IRIS severities: 1 unspecified, 2 informational, 3 low, 4 medium,
    5 high, 6 critical. The bands below are deliberately conservative -
    a level 12 Wazuh rule is 'high', not 'critical'. Reserve critical for
    something a human decided was critical.
    """
    try:
        level = int(level)
    except (TypeError, ValueError):
        return 1
    if level >= 15:
        return 6
    if level >= 12:
        return 5
    if level >= 9:
        return 4
    if level >= 5:
        return 3
    return 2


def build_payload(alert):
    rule = alert.get("rule", {}) or {}
    agent = alert.get("agent", {}) or {}
    data = alert.get("data", {}) or {}

    tags = ["wazuh"]
    if agent.get("name"):
        tags.append("agent:{}".format(agent["name"]))
    for tactic in (rule.get("mitre", {}) or {}).get("tactic", []) or []:
        tags.append("mitre:{}".format(tactic))
    for group in (rule.get("groups") or [])[:5]:
        tags.append(group)

    context = {
        "agent_id": agent.get("id"),
        "agent_name": agent.get("name"),
        "agent_ip": agent.get("ip"),
        "rule_id": rule.get("id"),
        "rule_level": rule.get("level"),
        "rule_groups": rule.get("groups"),
        "mitre_id": (rule.get("mitre", {}) or {}).get("id"),
        "mitre_technique": (rule.get("mitre", {}) or {}).get("technique"),
        "location": alert.get("location"),
        "full_log": (alert.get("full_log") or "")[:2000],
    }
    # Anything the decoder pulled out that looks like an observable.
    for key in ("srcip", "dstip", "srcuser", "dstuser", "srcport", "dstport", "url"):
        if data.get(key):
            context[key] = data[key]

    return {
        "alert_title": rule.get("description", "Wazuh alert"),
        "alert_description": "Wazuh rule {} fired on {}".format(
            rule.get("id", "?"), agent.get("name", "unknown agent")
        ),
        "alert_source": "Wazuh",
        "alert_source_ref": str(alert.get("id", "")),
        "alert_source_link": alert.get("location", ""),
        "alert_severity_id": severity_from_level(rule.get("level")),
        # 2 = New. Let analysts triage; do not pre-judge in the integration.
        "alert_status_id": 2,
        "alert_source_event_time": alert.get(
            "timestamp", datetime.now(timezone.utc).isoformat()
        ),
        "alert_note": "",
        "alert_tags": ",".join(tags),
        "alert_customer_id": CUSTOMER_ID,
        "alert_source_content": alert,
        "alert_context": context,
    }


def main():
    if len(sys.argv) < 4:
        log.error("expected 3 arguments, got %d", len(sys.argv) - 1)
        sys.exit(1)

    alert_file, api_key, hook_url = sys.argv[1], sys.argv[2], sys.argv[3]

    try:
        with open(alert_file, "r", encoding="utf-8", errors="replace") as fh:
            alert = json.load(fh)
    except (OSError, ValueError) as exc:
        log.error("could not read alert file %s: %s", alert_file, exc)
        sys.exit(1)

    payload = build_payload(alert)

    try:
        response = requests.post(
            hook_url,
            json=payload,
            headers={
                "Authorization": "Bearer {}".format(api_key),
                "Content-Type": "application/json",
            },
            timeout=TIMEOUT,
            verify=VERIFY_TLS,
        )
    except requests.RequestException as exc:
        log.error("could not reach IRIS at %s: %s", hook_url, exc)
        sys.exit(1)

    if response.status_code in (200, 201):
        log.info(
            "forwarded rule %s (level %s) from %s",
            (alert.get("rule") or {}).get("id"),
            (alert.get("rule") or {}).get("level"),
            (alert.get("agent") or {}).get("name"),
        )
    else:
        log.error(
            "IRIS rejected the alert: HTTP %s %s",
            response.status_code,
            response.text[:500],
        )
        sys.exit(1)


if __name__ == "__main__":
    main()
