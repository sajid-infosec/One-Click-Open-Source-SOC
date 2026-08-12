# Suricata configuration

Files dropped in this directory are mounted read-only into the Suricata
container at `/etc/suricata/custom/`.

## What this container can and cannot see

On **Linux**, the native installer (`install.sh`) puts Suricata on the host
with AF_PACKET on a real interface. Point a mirror/SPAN port at it and it
sees your LAN.

On **Docker Desktop** (macOS, Windows), the container sees the Docker VM's
virtual network. It will not see your laptop's Wi-Fi traffic, and it will
not see your LAN. That is a hypervisor boundary, not a configuration
mistake. Use it to:

- replay PCAPs (`docker exec soc-suricata suricata -r /var/log/suricata/sample.pcap`)
- watch alerts flow through Wazuh, DFIR-IRIS and Shuffle end to end
- develop and test rules

...and use a Linux sensor when you need real traffic.

## The TLS problem

Worth stating plainly, because the tutorials rarely do: most of your traffic
is encrypted, and Suricata on a mirror port cannot read it. Without TLS
interception or JA3/JA4 fingerprinting, network IDS gives you far less than
the marketing suggests. In this lab, endpoint telemetry from Wazuh carries
more weight than network telemetry. Plan accordingly.

## Custom rules

Put `.rules` files here and reference them from your own `suricata.yaml`,
or bind-mount over `/etc/suricata/suricata.yaml` in `docker-compose.yml` if
you want full control.

Rule sources worth enabling once the default noise is under control:

- Emerging Threats Open (`suricata-update enable-source et/open`)
- Abuse.ch SSL blacklist (`suricata-update enable-source sslbl/ssl-fp-blacklist`)

Update rules with:

```sh
docker exec soc-suricata suricata-update
docker restart soc-suricata
```
