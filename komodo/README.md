# Komodo control plane

This directory contains the Compose manifests for the Komodo control plane.
Do not register it as a Komodo-managed stack. Synology runs Core and local
Periphery in Compose project `komodo`. Debian runs Periphery in Compose
project `komodo-periphery`.

Run `bash komodo/check-pins.sh` to see the release pinned in Git. Check Core
and the server list in Komodo to see what's running. Merging new pins does
not install them until the rollout runs.

On Synology, preserve project `komodo`, its database volumes, keys, bind mounts,
and port 9120. If the local rollout has not run, the NAS uses
`/volume1/docker/komodo/ferretdb.compose.yaml`. Always pass
`--env-file /volume1/docker/komodo/compose.env` when running Compose on the NAS.
Do not copy the database credentials into Git or GitHub Actions.

## Release flow

Renovate groups Core and Periphery into one PR. CI rejects mismatched releases
or unpinned images. Have Pullfrog review the PR before merging it; Renovate
does not automerge this group, so a review cannot be skipped by branch
automerge. Review upstream notes before major upgrades. Database upgrades
are separate maintenance and are not part of this workflow.

Once enabled, `komodo-upgrade.timer` on Debian checks `main` every 15 minutes.
It reads only the Core and Periphery image references from GitHub. Each host
renders those pins into a locally installed Compose manifest and runs its
locally installed script. GitHub validates PRs but holds no SSH credentials
and has no network route to deploy the control plane.

The service checks both hosts and pulls both sets of images before making
changes. When the Core image changes,
it looks for the newest scheduled backup with readable Stack and Server dumps
less than 36 hours old and logs the exact restore folder. It stops before
applying if no backup passes.
Periphery-only upgrades skip this check. The service only applies Core and
local Periphery on Synology. It waits for Core and `Local` to
report the target version before upgrading Debian. Both agents must report
the target release and `Ok` before the service records the applied pins.

Keep Komodo's [scheduled database backup](https://komo.do/docs/setup/backup#scheduled-backup)
enabled. If the check fails, run the backup procedure before retrying. Take
a fresh backup before merging a major Core upgrade or a release that documents
a database migration.

## Install the local timer

Install files only from a reviewed checkout. Git updates the image pins; it
does not install script or manifest changes. Install the files as root under
`/usr/local/lib/komodo-upgrade/` on each host and keep that directory writable
only by root:

| Host | Files |
| --- | --- |
| Both | `check-pins.sh`, `apply-pins.sh`, `rollout.sh` |
| NAS | `compose.synology.yaml`, executable `nas-entrypoint.sh` |
| Debian | `compose.debian.yaml`, `hosts/debian-dev/komodo-upgrade/upgrade.sh` |

Both Compose projects must be running. On Debian, use
[the Periphery runbook](../hosts/debian-dev/README.md); the native unit must
remain disabled. On Synology, restrict access to `compose.env` and the backup
directory before enabling unattended upgrades.

On Debian, create the root-only directory `/etc/komodo-upgrade` (mode 0700).
Generate a dedicated Ed25519 SSH key at `/etc/komodo-upgrade/nas_key`. Record
the NAS SSH host key in `known_hosts` after verifying it over a trusted
connection. Configure `controller.conf` with `KOMODO_SYNOLOGY_SSH=user@host`
(use the NAS LAN address) and `KOMODO_URL=https://…`. If SSH uses a non-default
port, set `KOMODO_SYNOLOGY_SSH_PORT` and record the NAS host key with the
`[host]:port` form in `known_hosts`. Put a read-only Komodo
API key and secret in mode-0600 `api.headers` as `X-API-Key: …` and
`X-API-Secret: …`. The key needs read access to `Local` and `debian-dev`.

On the NAS, add that public key to the deploy account with a forced command.
Use Debian's fixed LAN address and replace the example placeholders:

```text
restrict,from="<debian-lan-ip>",command="/usr/bin/sudo -n /usr/local/lib/komodo-upgrade/nas-entrypoint.sh" ssh-ed25519 <public-key>
```

Use `visudo` to grant this account passwordless sudo for
`/usr/local/lib/komodo-upgrade/nas-entrypoint.sh ""` only. The empty argument
list is required. Do not grant a shell or Docker access through this key.

Install the service and timer from `hosts/debian-dev/komodo-upgrade/` into
`/etc/systemd/system/` and run `sudo systemctl daemon-reload`. Start the
service manually in a maintenance window; this applies any pending pins.
Once both servers report the target release, enable the timer.

## Manage upgrades

```bash
sudo systemctl start komodo-upgrade.service
sudo systemctl enable --now komodo-upgrade.timer
systemctl list-timers komodo-upgrade.timer
sudo journalctl -u komodo-upgrade.service
sudo systemctl disable --now komodo-upgrade.timer
```

## Failure and recovery

Disable the timer if a rollout fails repeatedly. A failure after
Core is recreated is not automatically rolled back: an older Core may not
read a newer database schema. Preserve the dated backup identified by the
rollout log and review the [Komodo restore instructions](https://komo.do/docs/setup/backup#restore).
If restoring, pass the logged `--restore-folder /backups/<timestamp>` explicitly
to `km database restore` inside Core; the newest folder on disk may not be the
one that passed the check. Do not delete or recreate the database volumes.

For direct host recovery, use Compose with manifests from a trusted known-good
commit, preserving `-p komodo` and `--env-file /volume1/docker/komodo/compose.env`
on the NAS, and `-p komodo-periphery` on Debian. Apply only `core periphery`
on Synology and only `periphery` on Debian with `--no-deps`.
Each host keeps the most recently attempted manifest at
`/var/lib/komodo-upgrade/compose.yaml` for inspection; it may not be the last
known-good release.
