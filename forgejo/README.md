# Forgejo

The rootless [Forgejo image](https://forgejo.org/docs/latest/admin/installation/docker/)
serves Git over HTTPS through Tailscale Serve. SQLite and repositories live in
`data`, and `config` holds `app.ini` and generated secrets. Sign-in is required,
registration and SSH are disabled, and new repositories default to private.
Owners can explicitly choose public visibility within the instance.

Keep the Docker binding and Serve target on `127.0.0.2`. In userspace mode,
Tailscale can forward direct tailnet connections to listeners on `127.0.0.1`,
bypassing Serve HTTPS. Verify the backend port refuses direct connections
from both LAN and tailnet clients after network changes.

## Existing deployments

Komodo applies the Docker bind change after merge. Tailscale Serve keeps its
previous target on the NAS. As soon as the new listener responds, rerun the
Serve command on the NAS to restore HTTPS access.

```sh
curl -fsS http://127.0.0.2:8092/api/healthz && \
  tailscale serve --bg --https=8447 http://127.0.0.2:8092
tailscale serve status
```

Confirm the target is `127.0.0.2:8092` and verify sign-in over HTTPS from
a tailnet client.

## Runtime host

Forgejo runs on `debian-dev` (Linux 6.12) with persistent bind mounts at
`/srv/forgejo/data` and `/srv/forgejo/config`, served via Tailscale Serve at
`https://debian-dev.tailcb5930.ts.net:8447/`. Because Debian's kernel supports
`getrandom(2)`, the stock Forgejo image's bundled Git works natively without
Synology's older Linux 3.10 `git-compat` overrides.

## First start

1. On `debian-dev`, create `/srv/forgejo/data` and
   `/srv/forgejo/config` with owner `1000:1000` and mode `0700`.
2. In Infisical `prod/forgejo`, set `FORGEJO_ROOT_URL` to the full Serve URL
   (`https://debian-dev.tailcb5930.ts.net:8447/`, including the trailing slash).
   Set `FORGEJO_SECRET_KEY` once using the output of the following command
   from this directory. Keep the key stable across upgrades and restores.

   ```sh
   docker run --rm --network none --entrypoint forgejo \
     "$(docker compose config --no-interpolate --images)" generate secret SECRET_KEY
   ```

3. Create the Komodo stack `forgejo` on `Local` from `env_template`, leave
   Environment empty and deploy `forgejo/compose.yaml`. Wait for health.
   The installer is locked even on an empty database. Create the administrator
   once in a private terminal and save the generated password securely.

   ```sh
   docker exec forgejo forgejo admin user create --admin \
     --username "$ADMIN_USER" --email "$ADMIN_EMAIL" \
     --random-password --random-password-length 32 --must-change-password
   ```

4. Restrict TCP 8447 to intended clients in tailnet policy. On the NAS run
   `tailscale serve --bg --https=8447 http://127.0.0.2:8092`.
   Check `tailscale serve status`, sign in and change the temporary password.
   Verify anonymous access to `/explore/repos` redirects to login and
   `/user/sign_up` reports registration disabled. Keep port 8092 unreachable
   from the LAN and WAN. Do not enable Funnel or add a public route.

## Backup and restore

Stop the stack in Komodo before copying both directories as one snapshot.
Preserve ownership, permissions and hidden files. Encrypt the backup and
retain the corresponding Infisical key and image digest separately.

To restore, stop Forgejo, preserve the current directories and restore the
matched pair into empty paths. Start with the backed-up image and key.
Check health, sign in and clone a private repository before resuming writes.
