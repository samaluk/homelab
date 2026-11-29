# Debian Komodo server

`debian-dev` is a second server in the existing Synology-hosted Komodo instance.
It runs Docker Compose workloads through Komodo, alongside K3s for GitHub
Actions runners and PicPeak. Komodo does not manage or list K3s containers.

## Runtime and connectivity

- SSH: `ssh debian-dev`.
- Debian 13, Core i7-8700K, 16 GB RAM.
- Docker Engine 29.9.1 and Compose plugin 5.6.0 were installed from Docker's
  official Debian repository during onboarding.
- The [shared Infisical hook](../../README.md#secrets-infisical) uses `curl`
  and Perl's `JSON::PP` in Periphery. Executor needs no host Infisical CLI.
- Komodo Periphery **v2.2.0**, matching Core, runs as the root systemd service
  `periphery.service`. Root access lets the agent manage Docker and Compose.
- Periphery connects outbound to `ws://100.121.250.33:9120` over Tailscale,
  authenticates with its own X25519 key, and pins Core's public key. Komodo's
  Noise protocol authenticates and encrypts the connection in addition to
  Tailscale. There is no inbound Periphery listener or new published port.
- Komodo's `debian-dev` server is enabled with its address unset (outbound
  mode), system monitoring enabled, and automatic image pruning disabled.

K3s uses `/run/k3s/containerd/containerd.sock`; Docker uses its own containerd.
Do not replace K3s's runtime or migrate its workloads as part of a Compose
deployment. Docker's configuration preserves the host's forwarding policy
with `ip-forward-no-drop`, so K3s and Tailscale forwarding continue to work.
The `local` logging driver rotates new Docker container logs.

## Bootstrap files

For the planned container migration and subsequent agent upgrades, follow the
[Komodo control-plane runbook](../../komodo/README.md). Keep the native unit
and binary available for rollback until the cutover is verified.

These files describe the manually bootstrapped host; the stack redeployment
workflow does not apply them. Review changes through a PR, then apply them
explicitly during authorized host maintenance:

- `docker-daemon.json` → `/etc/docker/daemon.json`.
- `periphery.config.toml` → `/etc/komodo/periphery.config.toml`.
- `periphery.service` → `/etc/systemd/system/periphery.service`.

Install the Docker configuration **before first starting Docker**. Follow
[Docker's Debian installation instructions](https://docs.docker.com/engine/install/debian/)
for its signed package repository and install `docker-ce`, `docker-ce-cli`,
`containerd.io`, `docker-buildx-plugin`, and `docker-compose-plugin`. Review
APT's proposed changes first; it must not remove the existing K3s runtime.
Do not install Debian's `docker.io` alongside Docker CE.

For Periphery, download the pinned
[`periphery-x86_64` v2.2.0 release](https://github.com/moghtech/komodo/releases/tag/v2.2.0),
verify its SHA-256, and install it as `/usr/local/bin/periphery` with mode 0755:

```text
ace9007805dbfe75ad73c75c36bb26852fa909d825577f31f5d13eecd3c52660
```

Create `/etc/komodo/keys` as root with mode 0700. On a fresh host, generate
`periphery.key` with `openssl genpkey -algorithm X25519` and restrict it to
mode 0600. Preserve an existing key; replacing it requires updating Komodo's
expected server public key. Obtain the public key for registration with:

```bash
sudo openssl pkey -in /etc/komodo/keys/periphery.key -pubout -outform DER | base64 -w0
```

Create the `debian-dev` server in Komodo using that public key and the settings
above. Copy Core's verified public key from Komodo into
`/etc/komodo/keys/core.pub`, as a PEM public key or base64 DER **without a
trailing newline**. Keep private keys, API credentials, and onboarding keys
off Git and out of logs. No shared passkey or onboarding key is needed.

Install the agent configuration as root with mode 0600 and the systemd unit
with mode 0644. Run `systemd-analyze verify` on the unit, then
`systemctl daemon-reload` and `systemctl enable --now periphery`.

## Adding a Compose stack

Add the service's Compose file and runbook to this repository as usual. Create
its Komodo stack with server **`debian-dev`**, repository `samaluk/homelab`,
branch `main`, and the service's run directory. Keep credentials in the matching
Infisical folder or Komodo variables. Merge source changes through a PR so
the normal workflow deploys them to the selected server.

Use Debian paths for persistent data, such as `/srv/<stack>`; `/volume1` is a
Synology path. Keep SQLite and other database files on local disk. Route
services through an explicit backend if using the NAS's Traefik: its Docker
discovery and `homelab-proxy` network are local to the NAS.

## Verification and recovery

Use the repository's Komodo client, with credentials injected through
Infisical and Varlock, to confirm `debian-dev` appears under `servers` and that
`containers debian-dev` succeeds. An empty list is expected before the first
Docker workload. In Komodo, the server should show **OK**, version **2.2.0**,
and live host statistics.

For host checks over SSH:

```bash
sudo systemctl status periphery docker
sudo journalctl -u periphery --since '10 minutes ago'
sudo dockerd --validate --config-file=/etc/docker/daemon.json
sudo iptables -S FORWARD
sudo ss -lnt 'sport = :8120'
sudo k3s kubectl get nodes
sudo k3s kubectl get pods -A
curl -I --max-time 10 http://192.168.1.66:3900/
```

The forwarding policy should remain `ACCEPT`; port 8120 should have no listener.
K3s should remain Ready with its existing pods healthy, and PicPeak should
respond on port 3900 (a login redirect is normal). Onboarding was verified with
unchanged pod restart counts and successful cluster-IP and LAN HTTP responses.

If Debian disconnects, inspect Periphery's journal and Tailscale reachability
first. Preserve `/etc/komodo/keys`, stack files under `/etc/komodo`, and
application data under `/srv`. A Periphery restart does not restart application
containers. Coordinate Docker restarts separately because they may interrupt
Compose workloads. Review agent upgrades alongside the installed Core version
and verify the new release checksum before replacing the binary.

## Synology memory capture

The [capture files](synology-memory-capture/) run on Debian as a user systemd
timer, using the existing `synology` SSH alias in batch mode. The remote Python
sampler reads kernel counters and memory cgroups without sudo. Debian records a
sample every minute for seven days. A failed SSH attempt is recorded as a gap
instead of a zero. The collector does not require a running Docker daemon.

Install from this directory on Debian:

```bash
install -d -m 0700 ~/.local/lib/synology-memory-capture
install -m 0600 synology-memory-capture/{capture,sample}.py ~/.local/lib/synology-memory-capture/
install -d ~/.config/systemd/user
install -m 0644 synology-memory-capture/synology-memory-capture.{service,timer} ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now synology-memory-capture.timer
systemctl --user start synology-memory-capture.service
```

The timer uses the persistent user manager, which requires lingering when the
operator signs out. Samples and the start timestamp are in
`~/.local/state/synology-memory-capture/`. Use a fresh state directory for a
new measurement campaign so reports do not mix capture periods.

Print a summary of the first day or week on Debian:

```bash
/usr/bin/python3 ~/.local/lib/synology-memory-capture/capture.py report --hours 24
/usr/bin/python3 ~/.local/lib/synology-memory-capture/capture.py report --hours 168
```

The report uses `dm-0` for the current data volume. Use `--device` to select
another device from the samples. Compare sustained paging and reclaim with
volume latency and Docker process changes. Use service logs, DSM task history,
and Komodo updates to confirm what ran at the same times. On older DSM kernels
that omit `MemAvailable`, `MemFree` is reported separately from cached memory
and should not be treated as total headroom.

Container samples use Docker IDs. To label the reports, save a JSON object of
full container IDs to names as `container-names.json` in the state directory.
Get the pairs from Komodo's `ListDockerContainers` for `Local` and retain
previous IDs when refreshing the map after a redeploy. After the seven-day
capture, disable the timer with
`systemctl --user disable --now synology-memory-capture.timer`. The samples
remain on Debian.
