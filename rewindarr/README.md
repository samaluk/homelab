# Rewindarr

Friends can open <https://rewindarr.malukzedan.synology.me> and sign in with
the Plex account they use on this server. Rewindarr uses Tautulli to verify
membership and build each viewer's recap from existing Plex watch history.
Anonymous viewing is disabled. Opening a shared recap also requires sign-in.
The dashboard, live activity, and detailed history are available to admins.

## Deployment and recovery

The Komodo stack `rewindarr` runs on `Local` from `rewindarr/compose.yaml`.
Its Pre Deploy command runs the `env_template` hook through a single Bash
invocation because Komodo on the NAS joins the lines of a multiline command.
Preserve the saved command when editing the stack. Set `TRAEFIK_DOMAIN` to
`malukzedan.synology.me` in Infisical `prod /rewindarr` for the Plex sign-in
return URL. Traefik serves HTTPS over `homelab-proxy`. The app does not publish
a NAS port.

The app stores its settings, generated login secret, and history cache in
`/volume1/docker/rewindarr`, owned by `1026:100`. Back up this directory
privately. `settings.json` contains the Tautulli API key and `auth-secret`
keeps sessions valid across restarts.

Restore the config backup before deploying a replacement instance. For a
fresh setup, keep the Traefik route disabled until setup is complete, since
Rewindarr allows unsigned users to change settings during initial setup.
Create the bind directory with mode `0700`, then use a private connection
to finish setup. Select Plex and Tautulli with `http://tautulli:8181` and the
API key from Tautulli's Web Interface settings. Keep Outside Access off,
require sign-in for shared Rewinds, and set the Dashboard, Activity, and
History pages to admin only before enabling the route.

After deployment, verify `/api/health` over HTTPS and confirm an unsigned
request to `/settings/connection` redirects away. Check the history import
in Rewindarr's connection settings while signed in as the Plex admin.
