#!/usr/bin/env bash
#
# ============================================================================
#  Wazuh 4.14 All-in-One SIEM Lab Setup  (RHEL 9 / RHEL-based)
# ============================================================================
#  Author : Linus (homelab)
#  Purpose: Stand up a single-node Wazuh server (indexer + server + dashboard)
#           and enroll one Linux agent, for detection-engineering practice.
#
#  This is an ANNOTATED REFERENCE, not a hands-off installer. Some steps are
#  interactive by nature (OS install, dashboard-driven agent enrollment).
#  Run the sections deliberately, validating each before moving on.
#
#  Topology assumed:
#    rhel-wazuh   -> Wazuh manager/indexer/dashboard   (the SIEM)
#    rhel-node1   -> monitored Linux endpoint          (the agent / target)
# ============================================================================

set -euo pipefail

# ----------------------------------------------------------------------------
# 0. PRE-FLIGHT (do this in VMware BEFORE booting the OS)
# ----------------------------------------------------------------------------
#   VM spec for rhel-wazuh:
#     - 4 vCPU, 8 GB RAM (installer sets indexer JVM heap to 4 GB; <8GB is unstable)
#     - ~50 GB disk (the indexer stores alerts; 20 GB fills fast)
#     - Network: NAT is fine AND required during install (needs internet for repos).
#       Do NOT switch to host-only until AFTER everything is installed.
#   OS: minimal or "server (no GUI)". Headless is correct — the dashboard is a
#       web app you view from your host browser, not from the VM.

# ============================================================================
#  PART A — ON THE MANAGER (rhel-wazuh)
# ============================================================================

# ----------------------------------------------------------------------------
# A1. Set a real hostname (avoids the manager showing as localhost.localdomain)
# ----------------------------------------------------------------------------
sudo hostnamectl set-hostname rhel-wazuh

# ----------------------------------------------------------------------------
# A2. Minimal installs often lack curl/tar — install them first
# ----------------------------------------------------------------------------
sudo dnf install -y curl tar

# ----------------------------------------------------------------------------
# A3. Download the Wazuh all-in-one installer
#     NOTE: the flag is  -O  (capital letter O = "save to file"),
#           NOT  -0 (zero) and NOT lowercase -o without a filename.
#           Getting this wrong makes curl dump the script to the screen.
# ----------------------------------------------------------------------------
curl -sO https://packages.wazuh.com/4.14/wazuh-install.sh
# Unambiguous alternative (explicit output filename):
#   curl -so wazuh-install.sh https://packages.wazuh.com/4.14/wazuh-install.sh

ls -l wazuh-install.sh   # confirm it saved (tens of KB), not printed to stdout

# ----------------------------------------------------------------------------
# A4. Run the all-in-one install (-a = indexer + server + dashboard on one host)
#     Takes ~10-15 min. CAPTURE the admin password it prints at the end.
# ----------------------------------------------------------------------------
sudo bash ./wazuh-install.sh -a

# Recover the admin password later if you missed it:
#   sudo tar -O -xvf wazuh-install-files.tar wazuh-install-files/wazuh-passwords.txt

# ----------------------------------------------------------------------------
# A5. Firewall — open the THREE ports the manager must listen on.
#     443/tcp  -> dashboard (browser access)
#     1515/tcp -> agent ENROLLMENT (agent registers, gets its key)  <-- easy to forget
#     1514/tcp -> agent DATA channel (ongoing telemetry)
#     9200 (indexer API) stays bound to localhost — DO NOT expose it.
# ----------------------------------------------------------------------------
sudo firewall-cmd --permanent --add-service=https      # 443
sudo firewall-cmd --permanent --add-port=1515/tcp      # enrollment
sudo firewall-cmd --permanent --add-port=1514/tcp      # data
sudo firewall-cmd --reload
sudo firewall-cmd --list-ports                         # verify BOTH 1514 + 1515 present

# ----------------------------------------------------------------------------
# A6. Confirm the services are actually listening (splits "firewall" vs "service")
# ----------------------------------------------------------------------------
sudo ss -tlnp | grep -E '443|1514|1515'
#   1515 -> wazuh-authd (enrollment)   1514 -> wazuh-remoted (data)
#   If 1515 has no listener, restart the manager:
#     sudo systemctl restart wazuh-manager

# ----------------------------------------------------------------------------
# A7. Timezone — align it so alerts don't land 8 hours off in the dashboard
# ----------------------------------------------------------------------------
sudo timedatectl set-timezone Asia/Singapore   # or keep everything on UTC — just be CONSISTENT
sudo timedatectl set-ntp true
timedatectl

echo ">> Manager ready. Browse to https://<rhel-wazuh-ip> (self-signed cert warning is expected)."

# ============================================================================
#  PART B — ON THE ENDPOINT (rhel-node1)
# ============================================================================

# ----------------------------------------------------------------------------
# B1. Give the endpoint a real hostname BEFORE enrolling the agent.
#     Wazuh REJECTS enrollment if the agent name is 'localhost.localdomain'.
# ----------------------------------------------------------------------------
sudo hostnamectl set-hostname rhel-node1
# (log out/in so the shell prompt reflects it)

# ----------------------------------------------------------------------------
# B2. Match the timezone to the manager
# ----------------------------------------------------------------------------
sudo timedatectl set-timezone Asia/Singapore
sudo timedatectl set-ntp true

# ----------------------------------------------------------------------------
# B3. Install + enroll the agent.
#     Use the dashboard wizard (Agents -> Deploy new agent) to generate the
#     command below. WAZUH_MANAGER MUST be the MANAGER's IP (rhel-wazuh),
#     not the node's. This is the exact form the wizard produced for RHEL/x86_64:
# ----------------------------------------------------------------------------
curl -o wazuh-agent-4.14.6-1.x86_64.rpm \
  https://packages.wazuh.com/4.x/yum/wazuh-agent-4.14.6-1.x86_64.rpm \
  && sudo WAZUH_MANAGER='<wazuh-manager-ip>' rpm -ihv wazuh-agent-4.14.6-1.x86_64.rpm
#   NOTE: bake WAZUH_MANAGER into the install command (as above), OR set the
#   hostname first (B1) so the agent doesn't try to enroll as localhost.localdomain.

# ----------------------------------------------------------------------------
# B4. Enable + start the agent persistently
# ----------------------------------------------------------------------------
sudo systemctl daemon-reload
sudo systemctl enable wazuh-agent
sudo systemctl start wazuh-agent

# ----------------------------------------------------------------------------
# B5. Watch it connect. Want to see: "Valid key received" then "Connected to the server".
# ----------------------------------------------------------------------------
sudo tail -f /var/ossec/logs/ossec.log
# If it's stuck on 1515 -> open 1515 on the MANAGER (A5).
# If "Invalid agent name: localhost.localdomain" -> you skipped B1; set hostname, restart agent.

echo ">> In the dashboard (Agents view), rhel-node1 should show ACTIVE (green)."

# ============================================================================
#  PART C — VALIDATION: generate a brute-force and confirm detection
# ============================================================================
#
#  TARGET DISCIPLINE: attack rhel-node1's IP FROM ANOTHER box, and check
#  rhel-node1's logs. All three must be the same endpoint.
#
#  From a different machine:
#    for u in root admin oracle test postgres; do ssh $u@<rhel-node1-ip>; done
#
#  Verify each link of the pipeline:
#    1) OS logged it        (on rhel-node1):  sudo tail -20 /var/log/secure
#    2) Manager alerted it  (on rhel-wazuh):  sudo grep -E 'sshd|5710|5712' /var/ossec/logs/alerts/alerts.log | tail
#    3) Dashboard shows it:  Threat Hunting -> Events, filter agent=rhel-node1,
#                            TIME RANGE = Last 24h (watch for timezone offset!)
#
#  Rules of interest:  5710 (invalid user)  5712 (brute force, level 10)
# ============================================================================

echo ">> Setup + validation reference complete."
