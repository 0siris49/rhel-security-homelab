# RHEL Security Homelab

A self-built security and observability lab running on RHEL 9 VMs under VMware Workstation. I use it to get hands-on practice for a move into detection engineering / security engineering: writing and testing SIEM detections, automating response, and running local LLM inference against security data.

Everything here — configs, scripts, setup notes — is from my own build. IPs, keys and credentials are placeholders or private lab ranges.

## What's in here

| Area | Status | Highlights |
|---|---|---|
| Wazuh SIEM | Live | Custom detection rule 100100, validated live against a Kali/hydra attack |
| Monitoring | Live | Prometheus scraping node_exporter on a RHEL host, visualised in Grafana |
| Local LLM | Live | Ollama on the host GPU, wired into VS Code via Continue |
| Detection-as-code | Planned | GitLab CI to validate and auto-deploy Wazuh rules |

## Topology

```mermaid
flowchart TB
    subgraph Host["Windows host — RTX 5070 12GB, 32GB RAM"]
        OLL[Ollama :11434<br/>qwen3.5:9b + qwen2.5-coder:1.5b]
    end
    subgraph NAT["VMware NAT network — RHEL 9 VMs"]
        WZ[rhel-wazuh<br/>Wazuh 4.14 all-in-one]
        N1[rhel-node1 .131<br/>Wazuh agent + node_exporter :9100]
        MON[rhel-monitoring .130<br/>Prometheus :9090 + Grafana :3000]
        GL[rhel-gitlab<br/>Detection-as-code CI — planned]
    end
    N1 -- agent events --> WZ
    MON -- scrapes :9100 --> N1
    GL -. validates + deploys rules .-> WZ
    WZ -. alerts for triage .-> OLL
```

| VM | Role | Status |
|---|---|---|
| rhel-wazuh | Wazuh 4.14 manager, indexer, dashboard | Running |
| rhel-node1 (192.168.97.131) | Wazuh agent; node_exporter host metrics | Running |
| rhel-monitoring (192.168.97.130) | Prometheus (binary install), Grafana (RPM) | Running |
| rhel-gitlab | GitLab CE — detection-as-code pipeline | Planned |
| rhel-node2 | Spare RHEL host for additional telemetry | Planned |

> Kubernetes/CKA work lives in a separate platform lab to keep this one focused on security detection.

## Repo layout

```
wazuh/        Custom detection rule, setup script, detailed writeup
monitoring/   Prometheus config + hand-written systemd unit
grafana/      Grafana install notes
ollama/       Local LLM + VS Code (Continue) setup
docs/         Setup guides, install references, and screenshots
```

---

## Featured: custom Wazuh detection rule (100100)

**The detection.** Wazuh's built-in rules already flag an SSH brute force (rule 5712). The more dangerous event is when one of those attempts *succeeds* — a likely compromise. Rule 100100 fires when a successful SSH login comes from an IP that tripped the brute-force rule within the last 120 seconds.

```xml
<group name="local,sshd,">
  <rule id="100100" level="14" timeframe="120">
    <if_sid>5715</if_sid>                 <!-- successful sshd login -->
    <if_matched_sid>5712</if_matched_sid> <!-- ...after brute force... -->
    <same_source_ip />                    <!-- ...from the same IP -->
    <description>sshd: successful login from $(srcip) after brute-force attempts</description>
    <mitre><id>T1110</id></mitre>
  </rule>
</group>
```

**Why level 14.** An attempt is noise (level 10); a success after an attempt is "respond now." Level 14 is above the manager's email-alert threshold, so this one would page.

**How I tested it.**
1. Offline, with `wazuh-logtest`: confirmed it fires on the attack sequence (positive test) and stays silent on a normal login from a clean IP (negative test).
2. Live: ran a `hydra` SSH brute force from a Kali VM against node1, then logged in successfully from the same host. The alert fired end-to-end and appeared in the dashboard at level 14 with the attacker IP.

![Rule 100100 firing in the Wazuh dashboard](docs/images/100100-custom-rule-alert.webp)

**Known limitation (next iteration).** The rule chains to 5712, which counts failures against *invalid* usernames. A brute force against a *valid* username follows a different rule chain (5716 → 5720), so that path currently slips past. Closing this gap is the planned next change.

**What I took from it:**
<!-- 2–3 lines in your own words: what you learned about correlation rules / frequency+timeframe / false-positive tuning / how this maps to real detection-engineering work -->

See `wazuh/` for the full writeup and setup script.

---

## Monitoring stack

**Prometheus** was installed manually from the binary tarball (no official RPM), with a dedicated service user, proper directory layout, and a hand-written systemd unit (`monitoring/prometheus.service`). **Grafana** was installed from the official RPM repo.

**node_exporter** runs on rhel-node1 and exposes host metrics on `:9100`; Prometheus scrapes it via the `node` job (`monitoring/prometheus.yml`). Host metrics are visualised in Grafana using the community **Node Exporter Full** dashboard (ID 1860).

![node1 host metrics in Grafana](docs/images/rhel-node1_Grafana_Dashboard.png)

**Troubleshooting note worth keeping:** Prometheus first failed to start with `203/EXEC`. Root cause was an SELinux context problem — I'd used `mv` to move the binary out of `/tmp`, which preserved the `user_tmp_t` context systemd won't execute. Fixed with `semanage fcontext` + `restorecon` to apply `bin_t`. Lesson: `cp` inherits the destination context, `mv` preserves the source — use `cp` for binaries coming out of `/tmp`. The same trap applies to node_exporter; the install guide in `docs/` notes it.

Setup references: `docs/node-exporter-setup.md`, `docs/prometheus_install_rhel.pdf`, `grafana/grafana_install_rhel.pdf`.

---

## Local LLM inference

Ollama runs on the host GPU (RTX 5070, 12GB VRAM) serving `qwen3.5:9b` for chat and `qwen2.5-coder:1.5b` for autocomplete, integrated into VS Code through the Continue extension. The RHEL VMs can reach it over the network, which sets up a planned Wazuh-alert triage workflow: feeding alerts to a local model for summarise → assess → recommend, with no data leaving the lab. See `ollama/ollama-continue-setup.md`.

---

## Roadmap

- [x] Wazuh SIEM with SSH brute-force detection validated
- [x] Custom detection rule 100100, tested offline and against a live attack
- [x] Prometheus + Grafana, with node1 host metrics via node_exporter
- [x] Local LLM inference reachable from the VMs
- [ ] Close the valid-user gap in rule 100100 (5716 → 5720 chain)
- [ ] Wazuh active response: auto-firewall an attacker IP off rule 100100
- [ ] Suricata for network-layer detection
- [ ] Detection-as-code: CI-validate Wazuh rules on commit and auto-deploy to the manager
- [ ] Migrate management plane from NAT to an isolated host-only network

## Stack

RHEL 9 · SELinux · firewalld · systemd · VMware Workstation · Wazuh 4.14 · Prometheus · Grafana · node_exporter · Ollama · Continue · GitLab CE (planned) · Suricata (planned)
