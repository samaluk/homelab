#!/usr/bin/env bash
set -euo pipefail
umask 077

directory="$(cd -- "$(dirname -- "$0")" && pwd)"
state="${STATE_DIRECTORY:?Missing systemd state directory}"
credentials="${CREDENTIALS_DIRECTORY:?Missing Komodo API credentials}"
nas="${KOMODO_SYNOLOGY_SSH:?Missing NAS SSH destination}"
port="${KOMODO_SYNOLOGY_SSH_PORT:-22}"
url="${KOMODO_URL:?Missing Komodo API origin}"
[[ "$nas" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || exit 2
if [[ ! "$port" =~ ^[1-9][0-9]{0,4}$ ]] || (( port > 65535 )); then
  echo 'Invalid NAS SSH port' >&2
  exit 2
fi
[[ "$url" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?$ ]] || exit 2

repo=https://github.com/samaluk/homelab.git
tip="$(GIT_TERMINAL_PROMPT=0 git ls-remote --exit-code "$repo" refs/heads/main)"
read -r revision ref <<< "$tip"
[[ "$revision" =~ ^[0-9a-f]{40}$ && "$ref" == refs/heads/main ]] || exit 1
stage="$(mktemp -d "$state/.poll.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT

http=(curl -q --proto '=https' --fail --silent --show-error --connect-timeout 5 --max-time 15)
for host in synology debian; do
  file="compose.$host.yaml"
  "${http[@]}" --max-filesize 65536 \
    "https://raw.githubusercontent.com/samaluk/homelab/$revision/komodo/$file" > "$stage/$file"
done
pins="$(bash "$directory/check-pins.sh" "$stage" --images)"
read -r version core agent <<< "$pins"
printf '%s\n' "$pins" > "$stage/applied-pins"
if cmp -s "$stage/applied-pins" "$state/applied-pins"; then
  echo "Komodo $version pins are already applied"
  exit 0
fi

komodo_read() {
  "${http[@]}" --header "@$credentials/api.headers" --header 'Content-Type: application/json' \
    --data-binary "$1" "$url/read"
}

running="$(komodo_read '{"type":"GetVersion","params":{}}' | jq -er '.version | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))')"
if [[ "$(printf '%s\n' "$running" "$version" | sort -V | tail -n 1)" != "$version" ]]; then
  echo "Refusing to downgrade Komodo from $running to $version" >&2
  exit 1
fi

nas_rollout() {
  printf '%s\n' "$1" "$core" "$agent" |
    ssh -F /dev/null -T -p "$port" -o BatchMode=yes -o IdentitiesOnly=yes -o ConnectTimeout=6 \
      -o StrictHostKeyChecking=yes -o GlobalKnownHostsFile=/dev/null \
      -o UserKnownHostsFile=/etc/komodo-upgrade/known_hosts \
      -i /etc/komodo-upgrade/nas_key -- "$nas" komodo-upgrade
}

wait_for_komodo() {
  local server attempt response query
  for ((attempt=0; attempt<36; attempt++)); do
    if komodo_read '{"type":"GetVersion","params":{}}' 2>/dev/null |
      jq -e --arg release "$version" '.version == $release' >/dev/null &&
      response="$(komodo_read '{"type":"ListServers","params":{}}' 2>/dev/null)"; then
      for server in "$@"; do
        jq -e --arg server "$server" --arg release "$version" \
          'any(.[]; .name == $server and .info.state == "Ok" and .info.version == $release)' \
          <<< "$response" >/dev/null || break
        query="$(jq -cn --arg server "$server" '{type:"ListDockerContainers",params:{server:$server}}')"
        komodo_read "$query" 2>/dev/null | jq -e 'type == "array"' >/dev/null || break
        if [[ "$server" == "${!#}" ]]; then
          return 0
        fi
      done
    fi
    sleep 5
  done
  echo "Komodo $version did not become healthy on $*" >&2
  return 1
}

bash "$directory/apply-pins.sh" debian prepare "$core" "$agent"
nas_rollout prepare
bash "$directory/apply-pins.sh" debian apply "$core" "$agent"
wait_for_komodo debian-dev
nas_rollout apply
wait_for_komodo debian-dev Local
mv -- "$stage/applied-pins" "$state/applied-pins"
echo "Applied Komodo $version from $revision on both hosts"
