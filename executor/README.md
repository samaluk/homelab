# Executor

Executor v2 provides shared apps, service accounts, and an MCP endpoint. This
stack runs on Komodo server **`debian-dev`**, with the published self-host image
pinned by version and multi-architecture digest in [Compose](compose.yaml).
It uses one CPU and at most 1 GiB RAM, with PGlite and persistent state on
Debian's local disk.

## Access and sign-in

- Web UI: `https://debian-dev.tailcb5930.ts.net:8444`.
- MCP endpoint: `https://debian-dev.tailcb5930.ts.net:8444/mcp`.
- Docker publishes container port 4400 as host port 4788 on loopback only.
  Tailscale Serve terminates HTTPS and forwards to `http://127.0.0.1:4788`;
  Funnel is not enabled.
- Clients need Tailscale access to Debian. Cloud agents without tailnet
  connectivity cannot reach this deployment.
- Executor Desktop uses the Web UI URL for **Sign in**. It checks
  `/.well-known/executor` and then discovers desktop OAuth.

The dashboard and apps' MCP/API surfaces are available at this address, but
embedded app web pages are **not available**. `EXECUTOR_APP_UI_BASE_URL` is
intentionally unset: a non-localhost deployment needs a separate app origin with
wildcard DNS and TLS. Tailscale MagicDNS/Serve does not provide that wildcard
domain, and using the dashboard origin as the app base would produce
unresolvable subdomains. Apps that include a web page report `no_app_domain`;
their tools remain usable. Adding an app domain is separate infrastructure work.

A fresh database requires first-administrator and organization setup in the
Web UI. Invite additional users there. Use the UI's Connect instructions to
authorize MCP clients through browser sign-in. Do not put an administrator
password in agent configuration.

`EXECUTOR_APPS_ALLOW_PRIVATE_FETCH=true` allows all apps on this instance to
fetch from private addresses reachable by the container. Review app code and
restrict who can deploy apps. Host-side MCP import and OAuth requests retain
upstream's default public-network restrictions. No private-origin allowlist
is configured. Review any network capability change through a PR.

Compose disables outbound usage analytics with `EXECUTOR_DISABLE_ANALYTICS=1`.
Local telemetry uses `/app/motel-data`.

## Secrets and deployment

Infisical **prod /executor** must contain:

- `EXECUTOR_WEB_BASE_URL`: the exact HTTPS origin above, including port 8444.
- `BETTER_AUTH_SECRET`: a stable session secret of at least 32 characters.

Compose maps `EXECUTOR_WEB_BASE_URL` to v2's `BETTER_AUTH_URL`. On first boot v2
generates `/app/data/encryption.key` and reuses it on later boots. Keep it with
the database.

The Komodo stack uses the shared `homelab` linked repo, branch `main`, run
directory `executor`, and watches `compose.yaml`. Use the default Compose
command without a wrapper. Pull images before deploying and keep
`--wait --wait-timeout 180` so Komodo records a deploy as failed when the
container does not become healthy.

Keep independent Komodo image auto-updates disabled. Renovate uses SemVer to
order the numbered `2.0.0-beta.N` tags and automerges updates within that
series. Changing release series or leaving the beta channel requires review.
Stable digest, patch, and minor updates follow the repository defaults. The
workflow queues `DeployStackIfChanged` when the image pin reaches `main`.

Upstream publishes release images only to GHCR. Renovate has no release
timestamp for this registry, so the one-day release-age delay does not apply.
Keep both the release tag and digest pinned.

Use the shared [`env_template` pre-deploy hook](../README.md#secrets-infisical).
Enable shell mode for the multiline Bash hook and leave Komodo's stack
Environment field empty. The hook reads the shared
Infisical root and `/executor`; the two required values above are checked by
Compose. A failed fetch leaves the previous `.env` intact.

## Host setup

Read [`hosts/debian-dev/README.md`](../hosts/debian-dev/README.md) before host
maintenance. Provision both v2 bind mounts as UID/GID **1000:1000**, mode 0700:

- `/srv/executor-v2` → `/app/data`: PGlite, app source/builds/data, and encryption key.
- `/srv/executor-v2-motel` → `/app/motel-data`: telemetry, separate from product data.

Compose runs Executor as `1000:1000`. Preserve the data directories and their
ownership across deployments.

Tailscale Serve configuration is host state, separate from Compose. On Debian,
restore only Executor's endpoint with:

```bash
sudo tailscale serve --bg --https=8444 http://127.0.0.1:4788
```

Existing HTTPS handlers on ports 443 and 8443 belong to other services; preserve
them. Executor does not join the NAS's Docker networks or need a Traefik route.

## Health and upgrades

The native `executor-host health` check requests `/health`; Compose allows
120 seconds for startup and 30 seconds per probe to account for storage stalls.
Verify Komodo reports the stack running and the container healthy, then check
the HTTPS UI and MCP authentication. An unauthenticated MCP request should
receive an authentication challenge. For desktop sign-in, check that
`/.well-known/executor` returns `kind: self-host` and advertises the HTTPS origin
above. Use Komodo for lifecycle operations and stack logs.

Deploys use the existing data directories and do not create or require
backups. Startup migrations can make the existing database incompatible with
an older image, so reverting an image pin does not necessarily roll back the
data.
