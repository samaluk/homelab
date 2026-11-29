#!/usr/bin/env bash
set -euo pipefail
umask 077

host="${1:?Expected synology or debian}"
phase="${2:?Expected prepare or apply}"
manifest="${3:-${KOMODO_MANIFEST:?Missing Compose manifest}}"
[[ "$phase" == prepare || "$phase" == apply ]] || exit 2
[[ "$EUID" == 0 ]] || { echo 'Run the Komodo rollout as root' >&2; exit 1; }

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

case "$host" in
  synology)
    project=/volume1/docker/komodo
    docker=(/usr/local/bin/docker)
    compose=(/usr/local/bin/docker-compose -p komodo --project-directory "$project" --env-file "$project/compose.env" -f "$manifest")
    [[ -s "$project/compose.env" ]] || fail 'NAS compose.env is missing'
    services=(core periphery)
    for volume in komodo_keys komodo_postgres-data komodo_ferretdb-state; do
      "${docker[@]}" volume inspect "$volume" >/dev/null || fail 'Existing NAS Komodo volumes are required'
    done
    for service in core periphery postgres ferretdb; do
      [[ -n "$("${compose[@]}" ps -q "$service")" ]] || fail "Existing NAS $service is not running"
    done
    ;;
  debian)
    docker=(docker)
    compose=(docker compose -p komodo-periphery --project-directory /etc/komodo -f "$manifest")
    services=(periphery)
    if systemctl is-active --quiet periphery.service || systemctl is-enabled --quiet periphery.service; then
      fail 'Complete the one-time Debian systemd-to-Compose migration first'
    fi
    for file in /etc/komodo/periphery.config.toml /etc/komodo/keys/periphery.key /etc/komodo/keys/core.pub; do
      [[ -s "$file" ]] || fail "Required agent file is missing: $file"
    done
    [[ -d /srv/executor-v2 && -d /srv/backups/executor ]] || fail 'Executor bind directories are missing'
    [[ -n "$("${compose[@]}" ps -q periphery)" ]] || fail 'Existing Debian Periphery container is not running'
    ;;
  *) exit 2 ;;
esac

"${compose[@]}" config --quiet 2>/dev/null || fail "Compose validation failed on $host"
if [[ "$phase" == prepare ]]; then
  "${compose[@]}" pull "${services[@]}"
  exit
fi

while IFS= read -r image; do
  if [[ "$image" == ghcr.io/moghtech/komodo-* ]]; then
    "${docker[@]}" image inspect "$image" >/dev/null || fail 'Run the prepare phase before applying'
  fi
done < <("${compose[@]}" config --images)

backup_core() (
  core="$("${compose[@]}" ps -q core)"
  backup_root="$("${docker[@]}" inspect --format '{{range .Mounts}}{{if eq .Destination "/backups"}}{{println .Source}}{{end}}{{end}}' "$core")"
  [[ "$backup_root" == "$project/backups" && -d "$backup_root" ]] || fail 'The existing Core backup mount was not found'
  marker="$(mktemp)"
  trap 'rm -f -- "$marker"' EXIT
  "${compose[@]}" exec -T -e KOMODO_CLI_MAX_BACKUPS=0 core km database backup -y >/dev/null 2>&1 ||
    fail 'Komodo database backup failed; nothing was recreated'
  verified=false
  for dump in "$backup_root"/*/Stack.gz; do
    if [[ -s "$dump" && "$dump" -nt "$marker" ]] && gzip -t "$dump" "${dump%/*}/Server.gz"; then
      verified=true
      break
    fi
  done
  [[ "$verified" == true ]] || fail 'No new valid Komodo database backup was found'
)

if [[ "$host" == synology ]]; then
  backup_core
fi

state=/var/lib/komodo-upgrade
install -d -m 0700 "$state"
install -m 0600 "$manifest" "$state/compose.yaml.next"
mv -f "$state/compose.yaml.next" "$state/compose.yaml"
compose[${#compose[@]}-1]="$state/compose.yaml"
"${compose[@]}" up -d --no-deps --pull never "${services[@]}"
