# Immich machine learning

Komodo runs the CPU worker on [debian-dev](../hosts/debian-dev/README.md).
It receives inference requests from the Synology Immich server. Only model
and plotting caches live on Debian. They can be downloaded again. Keep the
worker and server on the same Immich release.

## Provisioning

The worker has no authentication. Reserve TCP 3003 for it. Before publishing,
install the dedicated nftables table on Debian. Set `NAS_IP` to the NAS LAN
IPv4 address and `LAN_INTERFACE` to Debian's receiving interface. The rules
filter connections before Docker translates addresses and also block direct
routing to the worker bridge. They leave Docker and K3s rules intact.

Run from the repository root with those two variables set.

```sh
sudo install -d -m 0750 -o 1026 -g 100 /srv/immich-ml/cache /srv/immich-ml/matplotlib
sudo install -d /etc/immich-ml
printf 'NAS_IP=%s\nLAN_INTERFACE=%s\n' "${NAS_IP:?}" "${LAN_INTERFACE:?}" |
  sudo tee /etc/immich-ml/network.env >/dev/null
sudo install -m 0644 hosts/debian-dev/immich-ml/immich-ml.nft /etc/immich-ml/
sudo install -m 0644 hosts/debian-dev/immich-ml/immich-ml-firewall.service /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now immich-ml-firewall.service
sudo nft list table inet immich_ml
```

The unit loads before Docker and creates the required runtime bind source
only after nftables succeeds. Restart the unit after changing the rules or
NAS address. Check the live table after any host firewall changes. Removing
the table while the worker runs removes access control.

Set `IMMICH_ML_BIND_IP` in Infisical `prod/immich-ml` to Debian's LAN IPv4
address. Create stack `immich-ml` from `env_template` on `debian-dev` with
the `immich-ml` run directory, `compose.yaml` and empty Environment. Enable
shell mode for the multiline Infisical pre-deploy command. Keep it
off Traefik and Tailscale Serve. Do not forward the port on the router.

## Verification and recovery

From the NAS server container, verify `http://<Debian LAN IP>:3003/ping`
returns `pong`. POST a multipart request to `/predict` with `text=red square`
and `entries={"clip":{"textual":{"modelName":"ViT-B-32__openai"}}}`.
Expect a nonempty embedding. The first inference downloads the model.
Verify a second LAN client cannot reach the port before switching Immich.
Check counters with `sudo nft list chain inet immich_ml nas_only`.

If access is broader than intended, stop this stack in Komodo until the
filter is restored. For a failed update, roll back to the release matching
the server and repeat the inference checks. Do not remove the NAS caches.
