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

## Git on older Synology kernels

The bundled Git uses `getrandom(2)`, which is unavailable on Linux 3.10.
This stack mounts four matching Git executables read-only. They use Git's
supported `CSPRNG_METHOD=urandom` to read the kernel's `/dev/urandom`.
The image's Git subcommands and HTTPS helper follow symlinks to these files.

Before deploying or restoring, build on an amd64 Docker host from this
directory. The script checks the kernel.org source digest and the Git
version in the pinned image. Use a fresh output directory.

```sh
./build-git.sh /tmp/forgejo-git
```

Copy `bin/` and `SHA256SUMS` to a trusted staging directory on the NAS.
From there, as root, install the files outside the application data mounts.

```sh
set -e
(cd bin && sha256sum -c ../SHA256SUMS)
dest=/volume1/docker/forgejo/git-compat/2.54.1
mkdir -p "$(dirname "$dest")"
mkdir "$dest"
cp bin/git* "$dest/"
chown root:root "$dest" "$dest"/git*
chmod 755 "$dest" "$dest"/git*
(cd "$dest" && sha256sum -c -) < SHA256SUMS
```

Keep the parent directories root-owned and non-writable by the application.
Never overwrite a mounted executable. For upgrades, check the new image's
Git package revision, library dependencies and helper symlinks. Review
security patches, update the source version and checksum as needed, and
stage a fresh versioned directory before merging the new mount paths.
Test init, commit, push and HTTPS clone in a disposable container first.
Keep the previous directory for rollback. If the stock image passes these
checks on the target kernel, remove the overrides and Renovate exception.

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
