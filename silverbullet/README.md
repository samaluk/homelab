# SilverBullet

[SilverBullet](https://silverbullet.md/) listens on NAS loopback through
Docker. Tailscale Serve forwards HTTPS directly to it. The slim image omits
Chromium. Shell execution and the service worker are disabled, so clients
need a connection to read or save pages.

This release has no dedicated switch for the authenticated `/.proxy` route.
The server's HTTP and HTTPS clients use a closed loopback port as their
outbound proxy. This blocks forwarding in the pinned release, but leaves
the route present and does not enforce a network firewall. After upgrades,
verify that an authenticated GET to `/.proxy/127.0.0.1:3000/.instance` fails
instead of returning the instance details.

Keep the Docker binding and Serve target on `127.0.0.2`. In userspace mode,
Tailscale can forward direct tailnet connections to listeners on `127.0.0.1`,
bypassing Serve HTTPS. Verify the backend port refuses direct connections
from both LAN and tailnet clients after network changes.

## Existing deployments

Komodo applies the Docker bind change after merge. Tailscale Serve keeps its
previous target on the NAS. As soon as the new listener responds, rerun the
Serve command on the NAS to restore HTTPS access.

```sh
curl -fsS http://127.0.0.2:8093/.instance && \
  tailscale serve --bg --https=8448 http://127.0.0.2:8093
tailscale serve status
```

Confirm the target is `127.0.0.2:8093` and verify sign-in over HTTPS from
a tailnet client.

## First start

1. On the NAS create `data` and `space` under
   `/volume1/docker/silverbullet`, each owned by `1000:1000` with mode `0700`.
   Start with empty directories. Store the administrator password in Infisical
   under `prod/silverbullet`. The server keeps its password hash in `data`.
2. From this directory on the NAS, run the following once in a private
   terminal before deploying. Enter the saved password at the prompt.
   This provisions an authenticated space at `/` without serving a setup page
   and disables built-in Git management before the first server start.

   ```sh
   docker compose run --rm --no-deps --entrypoint /bin/bash silverbullet -ec '
     IFS= read -rsp "Administrator password: " password
     echo
     /silverbullet setup /data --admin "admin:${password:?}" \
       --space Space --space-folder /space
     sed -i "s/\"managed\"/\"disabled\"/" /data/spaces.json
     grep -q "\"revisions\": \"disabled\"" /data/spaces.json
   '
   ```

3. Create `silverbullet` on Komodo server `Local` using `env_template` with
   Environment empty. Deploy `silverbullet/compose.yaml`. Startup refuses
   missing account or space files. Restore them if lost.
4. Restrict TCP 8448 to intended clients in tailnet policy, then run
   `tailscale serve --bg --https=8448 http://127.0.0.2:8093` on the NAS.
   Check `tailscale serve status`. Keep port 8093 inaccessible from the LAN
   and WAN. Do not enable Funnel or add public ingress.
5. Check that anonymous requests to `/index.md` return 401 and `/.setup`
   redirects to sign-in. Sign in as
   `admin`, save a page and verify it appears under `space`. Keep anonymous
   access set to None.

## External Git sync

Give the external process access to `space` only. Keep its credentials and
Git directory outside the mount. Use the same file ownership and coordinate
updates with editors to avoid overwriting concurrent changes. SilverBullet
seeds an empty space with starter pages on first launch. Review them before
the first sync. Only import trusted content because pages can contain scripts.

## Backup and restore

Pause external writes and stop the stack. Back up `data` and `space` together,
including hidden files, permissions and ownership. Encrypt the snapshot and
record the image digest.

To restore, stop all writers, preserve the current directories and restore
the matching pair to empty paths. Start the backed-up image, verify authentication and existing
pages, then resume sync after comparing the restored files with the remote.
