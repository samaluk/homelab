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
    services=(periphery)
    "${docker[@]}" volume inspect komodo_keys >/dev/null || fail 'Existing NAS Komodo keys volume is required'
    [[ -n "$("${compose[@]}" ps -q periphery)" ]] || fail 'Existing NAS periphery is not running'
    ;;
  debian)
    project=/srv/komodo
    docker=(docker)
    compose=(docker compose -p komodo --project-directory "$project" --env-file "$project/compose.env" -f "$manifest")
    [[ -s "$project/compose.env" ]] || fail 'Debian compose.env is missing'
    services=(core periphery)
    if systemctl is-active --quiet periphery.service || systemctl is-enabled --quiet periphery.service; then
      fail 'Complete the one-time Debian systemd-to-Compose migration first'
    fi
    for file in /etc/komodo/periphery.config.toml /etc/komodo/keys/periphery.key /etc/komodo/keys/core.pub; do
      [[ -s "$file" ]] || fail "Required agent file is missing: $file"
    done
    for volume in komodo_keys komodo_postgres-data komodo_ferretdb-state; do
      "${docker[@]}" volume inspect "$volume" >/dev/null || fail 'Existing Debian Komodo volumes are required'
    done
    for service in core periphery postgres ferretdb; do
      [[ -n "$("${compose[@]}" ps -q "$service")" ]] || fail "Existing Debian $service is not running"
    done
    ;;
  *) exit 2 ;;
esac

"${compose[@]}" config --quiet 2>/dev/null || fail "Compose validation failed on $host"
if [[ "$phase" == prepare ]]; then
  "${compose[@]}" pull "${services[@]}"
  exit
fi

images="$("${compose[@]}" config --images)"
desired_core=
while IFS= read -r image; do
  if [[ "$image" == ghcr.io/moghtech/komodo-* ]]; then
    "${docker[@]}" image inspect "$image" >/dev/null || fail 'Run the prepare phase before applying'
  fi
  if [[ "$image" == ghcr.io/moghtech/komodo-core:* ]]; then
    desired_core="$image"
  fi
done <<< "$images"

require_recent_backup() {
  local LC_ALL=C now cutoff index folder stack_dump server_dump stack_time server_time
  local -a folders=( "$1"/????-??-??_??-??-?? )
  now="$(date +%s)"
  cutoff=$((now - 36 * 60 * 60))
  for ((index=${#folders[@]}-1; index>=0; index--)); do
    folder="${folders[index]}"
    [[ "${folder##*/}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{2}-[0-9]{2}-[0-9]{2}$ ]] || continue
    stack_dump="$folder/Stack.gz"
    server_dump="$folder/Server.gz"
    [[ -s "$stack_dump" && -s "$server_dump" ]] || continue
    stack_time="$(stat -c %Y "$stack_dump")" || continue
    server_time="$(stat -c %Y "$server_dump")" || continue
    if (( stack_time > cutoff && stack_time <= now && server_time > cutoff && server_time <= now )) &&
      gzip -t "$stack_dump" "$server_dump" 2>/dev/null; then
      printf 'Verified Core database backup: --restore-folder /backups/%s\n' "${folder##*/}"
      return
    fi
  done
  fail 'Core upgrade requires a readable database backup less than 36 hours old'
}

if [[ "$host" == debian ]]; then
  [[ -n "$desired_core" ]] || fail 'The desired Core image was not found'
  core="$("${compose[@]}" ps -q core)"
  running_core="$("${docker[@]}" inspect --format '{{.Config.Image}}' "$core")"
  if [[ "$desired_core" != "$running_core" ]]; then
    backup_root="$("${docker[@]}" inspect --format '{{range .Mounts}}{{if eq .Destination "/backups"}}{{println .Source}}{{end}}{{end}}' "$core")"
    [[ "$backup_root" == "$project/backups" && -d "$backup_root" ]] || fail 'The existing Core backup mount was not found'
    require_recent_backup "$backup_root"
  fi
fi

state=/var/lib/komodo-upgrade
install -d -m 0700 "$state"
install -m 0600 "$manifest" "$state/compose.yaml.next"
mv -f "$state/compose.yaml.next" "$state/compose.yaml"
compose[${#compose[@]}-1]="$state/compose.yaml"
"${compose[@]}" up -d --no-deps --pull never "${services[@]}"
