# Forgejo

The rootless [Forgejo image](https://forgejo.org/docs/latest/admin/installation/docker/)
serves Git over HTTPS through Tailscale Serve. SQLite and repositories live in
`data`, and `config` holds `app.ini` and generated secrets. Sign-in is required,
registration and SSH are disabled, and new repositories default to private.
Owners can explicitly choose public visibility within the instance.

## First start

1. On the NAS, create `/volume1/docker/forgejo/data` and
   `/volume1/docker/forgejo/config` with owner `1000:1000` and mode `0700`.
2. In Infisical `prod/forgejo`, set `FORGEJO_ROOT_URL` to the full Serve URL
   (`https://<NAS tailnet DNS name>:8447/`, including the trailing slash).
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
   `tailscale serve --bg --https=8447 http://127.0.0.1:8092`.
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
