# node_exporter Setup on RHEL (rhel-node1)

Installs Prometheus node_exporter on a RHEL 9 host so Prometheus (on rhel-monitoring) can scrape host metrics (CPU, memory, disk, network) from `:9100/metrics`.

Same build pattern as the manual Prometheus install, minus the config file and console directories. All steps run on **rhel-node1** unless noted.

Version used: **v1.12.1** (check <https://github.com/prometheus/node_exporter/releases> for the current release and adjust the version string).

## 1. Download and extract

```bash
cd /tmp
curl -LO https://github.com/prometheus/node_exporter/releases/download/v1.12.1/node_exporter-1.12.1.linux-amd64.tar.gz
tar xzf node_exporter-1.12.1.linux-amd64.tar.gz
```

## 2. Place the binary — use `cp`, not `mv`

`cp` gives the file the destination's `bin_t` SELinux context. `mv` preserves `/tmp`'s `user_tmp_t`, which systemd refuses to execute (fails with `203/EXEC`). See the troubleshooting note at the end.

```bash
sudo cp node_exporter-1.12.1.linux-amd64/node_exporter /usr/local/bin/
```

## 3. Create a dedicated system user

A no-login service account — no home directory, no shell.

```bash
sudo useradd --no-create-home --shell /sbin/nologin node_exporter
sudo chown node_exporter:node_exporter /usr/local/bin/node_exporter
```

## 4. Write the systemd unit

No `--config.file` flag: node_exporter takes no configuration.

```bash
sudo tee /etc/systemd/system/node_exporter.service > /dev/null <<'EOF'
[Unit]
Description=Node Exporter
After=network-online.target

[Service]
User=node_exporter
Group=node_exporter
Type=simple
ExecStart=/usr/local/bin/node_exporter

[Install]
WantedBy=multi-user.target
EOF
```

## 5. Open the firewall (port 9100)

```bash
sudo firewall-cmd --add-port=9100/tcp --permanent
sudo firewall-cmd --reload
```

## 6. Enable and start

```bash
sudo systemctl daemon-reload
sudo systemctl enable --now node_exporter
sudo systemctl status node_exporter
```

Expect `active (running)`.

## 7. Verify metrics are being served

```bash
curl -s localhost:9100/metrics | head
```

A stream of `node_*` lines confirms it works. This is the endpoint Prometheus scrapes.

## 8. Clean up

```bash
rm -rf /tmp/node_exporter-1.12.1.linux-amd64*
```

## Next step (on rhel-monitoring)

Add node1 as a scrape target in `/etc/prometheus/prometheus.yml`:

```yaml
scrape_configs:
  - job_name: 'node'
    static_configs:
      - targets: ['<NODE1_IP>:9100']
```

Validate and reload:

```bash
promtool check config /etc/prometheus/prometheus.yml
sudo systemctl reload prometheus
```

Then confirm in the Prometheus UI under **Status → Targets** that node1 shows `UP`.

## Troubleshooting — `203/EXEC` on start

Caused by a wrong SELinux context on the binary (usually from using `mv` out of `/tmp`). Fix:

```bash
sudo semanage fcontext -a -t bin_t /usr/local/bin/node_exporter
sudo restorecon -v /usr/local/bin/node_exporter
sudo systemctl restart node_exporter
```

## How it fits together

```
node1 kernel -> node_exporter :9100 -> (Prometheus scrapes) -> Prometheus :9090 -> (Grafana queries) -> Grafana :3000
```

node_exporter only exposes metrics and waits to be scraped — it stores nothing and pushes nowhere. Prometheus initiates the pull on its own schedule, so node1 needs no knowledge of Prometheus; all scrape configuration lives on the Prometheus side.
