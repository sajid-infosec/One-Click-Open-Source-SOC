# Enrolling agents

Nine running services with no agents is a screenshot. One agent producing
real telemetry is a SOC you can learn from. Start with one.

`<SOC_HOST>` below is the address you gave the installer — check `.env` if
you have forgotten it.

## Before you start

The manager listens on:

- **1514/tcp** — agent events
- **1515/tcp** — enrolment

Both must be reachable from the endpoint. On a Linux host running the stack:

```bash
sudo ufw allow 1514/tcp
sudo ufw allow 1515/tcp
```

Check from the endpoint before installing anything:

```bash
nc -zv <SOC_HOST> 1515
```

---

## Linux (deb)

```bash
curl -sO https://packages.wazuh.com/4.x/apt/pool/main/w/wazuh-agent/wazuh-agent_4.14.7-1_amd64.deb
sudo WAZUH_MANAGER='<SOC_HOST>' WAZUH_AGENT_GROUP='default' \
  dpkg -i ./wazuh-agent_4.14.7-1_amd64.deb
sudo systemctl daemon-reload
sudo systemctl enable --now wazuh-agent
```

## Linux (rpm)

```bash
curl -sO https://packages.wazuh.com/4.x/yum/wazuh-agent-4.14.7-1.x86_64.rpm
sudo WAZUH_MANAGER='<SOC_HOST>' rpm -ihv wazuh-agent-4.14.7-1.x86_64.rpm
sudo systemctl enable --now wazuh-agent
```

## macOS

```bash
curl -so wazuh-agent.pkg https://packages.wazuh.com/4.x/macos/wazuh-agent-4.14.7-1.intel64.pkg
echo "WAZUH_MANAGER='<SOC_HOST>'" > /tmp/wazuh_envs
sudo installer -pkg ./wazuh-agent.pkg -target /
sudo /Library/Ossec/bin/wazuh-control start
```

Apple Silicon: swap `intel64` for `arm64` in the URL.

## Windows

```powershell
Invoke-WebRequest -Uri https://packages.wazuh.com/4.x/windows/wazuh-agent-4.14.7-1.msi `
  -OutFile $env:TEMP\wazuh-agent.msi

msiexec.exe /i $env:TEMP\wazuh-agent.msi /q `
  WAZUH_MANAGER='<SOC_HOST>' WAZUH_REGISTRATION_SERVER='<SOC_HOST>'

NET START Wazuh
```

## Docker host

To watch containers on another machine:

```bash
docker run -d --name wazuh-agent --restart always \
  -e WAZUH_MANAGER='<SOC_HOST>' \
  -v /var/run/docker.sock:/var/run/docker.sock:ro \
  -v /:/hostfs:ro \
  wazuh/wazuh-agent:4.14.7
```

---

## Confirm it worked

Wazuh dashboard → **Agents**. New agents show `Active` within a minute or two.

From the manager:

```bash
# container mode
docker exec soc-wazuh-manager /var/ossec/bin/agent_control -l
# native mode
sudo /var/ossec/bin/agent_control -l
```

Nothing showing up? On the endpoint:

```bash
sudo tail -50 /var/ossec/logs/ossec.log
```

`Unable to connect to enrollment service` means 1515 is blocked or
`WAZUH_MANAGER` is wrong.

---

## Syslog sources (pfSense, switches, appliances)

Anything that speaks syslog can point at **514/udp** without an agent.

On pfSense: **Status → System Logs → Settings → Remote Logging**, remote
server `<SOC_HOST>:514`, and select which logs to ship.

Then tell the manager to accept it — add to `ossec.conf` inside a
`<ossec_config>` block:

```xml
<remote>
  <connection>syslog</connection>
  <port>514</port>
  <protocol>udp</protocol>
  <allowed-ips>192.168.1.0/24</allowed-ips>
</remote>
```

`allowed-ips` is not optional in spirit. An open syslog listener will happily
index anything anyone sends it.

Restart the manager afterwards.

---

## A word on scale

Adding firewall and DNS logs multiplies index size fast — considerably more
than endpoint agents do. That is the wall most home labs hit first, and it is
a storage and sharding problem, not a detection problem.

Size storage *before* onboarding a chatty source, not after the indexer
starts dropping events. Three well-understood sources beat thirty you cannot
afford to keep.
