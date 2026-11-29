# Komodo control plane

This directory is not a Komodo-managed stack. It describes the existing
`komodo` project on Synology and the `komodo-periphery` project on Debian.
The baseline matches the running Komodo **2.2.0** release and the NAS database
images. Keep the existing database volumes, keys, bind mounts, and port 9120.
The NAS's `/volume1/docker/komodo/compose.env` remains on the host; neither this
repo nor GitHub Actions needs the database credentials.

## Release flow

Renovate groups Core and Periphery into one PR. CI rejects mismatched releases
or unpinned images. Have Pullfrog review the PR before merging it; Renovate
does not automerge this group, so a review cannot be skipped by branch
automerge. Review upstream notes before major upgrades. Database upgrades
are separate maintenance and are not part of this workflow.

Once enabled, a merge that updates the pins starts **Upgrade Komodo**. The
workflow uses tailnet SSH independently of Core, checks both hosts and pulls
both sets of images before making changes. When the Core image changes,
it looks for the newest scheduled backup with readable Stack and Server dumps
less than 36 hours old and logs the exact restore folder. It stops before
applying if no backup passes.
Periphery-only upgrades skip this check. The workflow only applies Core and
local Periphery on Synology. It waits for Core and `Local` to
report the target version before upgrading Debian. Both agents must report
the target release and `Ok` before the workflow succeeds.

Keep Komodo's [scheduled database backup](https://komo.do/docs/setup/backup#scheduled-backup)
enabled. If the check fails, run the backup procedure before retrying. Take
a fresh backup before merging a major Core upgrade or a release that documents
a database migration.

## One-time Debian cutover

During initial rollout, use a trusted checkout of the **2.2.0 baseline** on
Debian in an approved maintenance window. Confirm Core and the native agent
are still at the baseline before pulling or stopping the agent. Read the
[Debian host runbook](../hosts/debian-dev/README.md) first. Preserve
`/etc/komodo` and the existing container data; the new agent uses the same
identity, config, outbound Tailscale connection, and Docker daemon. It does
not publish an inbound port.

Provision the existing Executor backup path if absent. Test the image can read
the agent configuration, use the shared Infisical hook's JSON support, and
reach Docker **without starting a second agent**:

```bash
compose=(sudo docker compose -p komodo-periphery --project-directory /etc/komodo \
  -f "$PWD/komodo/compose.debian.yaml")
sudo test -d /srv/executor-v2
sudo test -d /srv/backups/executor || sudo install -d -m 0700 /srv/backups/executor
"${compose[@]}" pull periphery
"${compose[@]}" run --rm --no-deps --entrypoint bash periphery -ec \
  'test -r /etc/komodo/keys/periphery.key; test -r /etc/komodo/keys/core.pub; perl -MJSON::PP -e 1; docker version >/dev/null'
```

Then stop the native service, start Compose, and confirm `debian-dev` shows
`Ok` and version `2.2.0` in Komodo. Check that Executor's existing container is
still healthy. Only then disable the native unit, keeping its files for
rollback. On failure, stop the container before restarting the native unit;
the two agents must never run concurrently.

```bash
sudo systemctl stop periphery.service
"${compose[@]}" up -d --no-deps --pull never periphery
# After verification:
sudo systemctl disable periphery.service
```

## Enable GitHub deployments

1. Configure the GitHub environment `komodo-production` to accept **only
   `main`**. Set `KOMODO_SYNOLOGY_SSH` and `KOMODO_DEBIAN_SSH` to tailnet
   `user@host` destinations. Use dedicated SSH access limited to the tailnet,
   with passwordless `sudo -n /bin/bash -s` for the deploy accounts. This is
   root-equivalent access, so scope the key to this environment and restrict
   which identities can reach those accounts.
2. Configure [Tailscale workload identity federation](https://tailscale.com/kb/1581/workload-identity-federation)
   for this repository and the `komodo-production` GitHub environment only.
   Set `KOMODO_TAILSCALE_CLIENT_ID` and `KOMODO_TAILSCALE_AUDIENCE` in the
   environment. Allow ephemeral nodes tagged `tag:komodo-ci` to reach only the
   two hosts' SSH ports. No reusable Tailscale auth key is used.
3. Set environment secrets `KOMODO_UPGRADE_SSH_KEY` and
   `KOMODO_UPGRADE_KNOWN_HOSTS`. Verify the host keys through a trusted channel
   before adding them. The final health check uses the repository's existing
   `KOMODO_URL`, `KOMODO_API_KEY`, and `KOMODO_API_SECRET`.
4. On Synology, verify that untrusted local accounts cannot read or modify
   `compose.env`, or replace it via its parent directory. Check the backup
   directory's access controls too; backups contain credentials.
5. Dispatch **Upgrade Komodo** on `main` in `prepare` mode. That validates
   Compose against the live hosts and only pulls images. During the initial
   maintenance window, dispatch `apply` for the pinned baseline. After it
   succeeds, set repository variable `KOMODO_UPGRADES_ENABLED=true`. Without
   this opt-in, future merges will not deploy automatically.

## Failure and recovery

Disable the repository opt-in if a rollout fails repeatedly. A failure after
Core is recreated is not automatically rolled back: an older Core may not
read a newer database schema. Preserve the dated backup identified by the
rollout log and review the [Komodo restore instructions](https://komo.do/docs/setup/backup#restore).
If restoring, pass the logged `--restore-folder /backups/<timestamp>` explicitly
to `km database restore` inside Core; the newest folder on disk may not be the
one that passed the check. Do not delete or recreate the database volumes.

For direct host recovery, use Compose with manifests from a trusted known-good
commit, preserving `-p komodo` and `--env-file /volume1/docker/komodo/compose.env`
on the NAS, and `-p komodo-periphery` on Debian. Apply only `core periphery`
on Synology and only `periphery` on Debian with `--no-deps`. The original NAS
manifest is pre-adoption history, not a pinned rollback manifest.
Each host keeps the most recently attempted manifest at
`/var/lib/komodo-upgrade/compose.yaml` for inspection; it may not be the last
known-good release.
