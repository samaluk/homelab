# Immich

The Immich server receives SwingVault's published clips through a dedicated
read-only external-library bind. It does not receive access to SwingVault's
canonical root, the iCloud archive, or Immich's managed upload tree.

## Remote machine learning

Provision [the Debian worker](../immich-ml/README.md) first. Set
`IMMICH_ML_HOST` in Infisical `prod/immich` to the same LAN IPv4 address as
`IMMICH_ML_BIND_IP` in `prod/immich-ml`. Use the address without a scheme or
port. The server maps both the saved `immich_machine_learning` hostname and
Immich's default `immich-machine-learning` to that address. Keep the existing
ML URL and port 3003 in Immich. No database edits or media mounts are needed.

Before cutover, test inference from `immich_server` against the Debian IP.
After the server is recreated, repeat the test using the saved hostname.
Confirm both names resolve to Debian, check the worker's firewall counters
and verify server health. Only then retire any leftover NAS
`immich_machine_learning` container on Komodo server `Local`. The Debian
container has the same name. Retain `/volume1/docker/immich/cache` and
`/volume1/docker/immich/matplotlib` on the NAS.

For rollback, restore the NAS worker definition at the server's current
release and remove both host mappings through a PR. Reuse the retained
caches and keep the worker on the internal Compose network without publishing
port 3003. Verify local inference before stopping the Debian worker.

## SwingVault published library

Create the host directory before deploying the compose change. Run these
commands on the Synology host as an administrator, and preserve any existing
files:

~~~sh
if [ ! -d /volume1/SMaluk/swingvault/published ]; then
  sudo mkdir -p /volume1/SMaluk/swingvault/published
  sudo chown 1026:100 /volume1/SMaluk/swingvault/published
  sudo chmod 755 /volume1/SMaluk/swingvault/published
else
  ls -ld /volume1/SMaluk/swingvault/published
fi
~~~

The compose file defaults SWINGVAULT_PUBLISHED_PATH to
/volume1/SMaluk/swingvault/published. Set that stack variable in Komodo or
Infisical only when the deployment uses a different, pre-created host path.
For an existing directory, retain its current publisher ownership and ACLs;
do not run chown or chmod unless an ownership change has been reviewed.
Inside the container, SwingVault's published tree is always
/data/swingvault/published; configure that exact path as a read-only Immich
external library.

Before applying the stack change, render the stack with the normal deployment
environment:

~~~sh
docker compose -f immich/compose.yaml --env-file /path/to/immich.env config --quiet
~~~

In Immich, create one external library named SwingVault with import path
/data/swingvault/published. Confirm its owner and scan permissions match the
least-privilege API key used by the Mac worker. The first scan is an operator
action after the SwingVault worker has published a verified clip.

### External library rollback

Stop or roll back the Immich stack through Komodo after the change has been
merged. Restoring the previous immich/compose.yaml removes the bind on the
next deploy; it does not remove /volume1/SMaluk/swingvault/published or any
Immich-managed data. Leave the published directory in place so a later
deployment can reattach the same external library without changing canonical
SwingVault data.
