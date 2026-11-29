#!/usr/bin/env bash
set -euo pipefail

host="${1:?Expected synology or debian}"
phase="${2:?Expected prepare or apply}"
target="${3:?Missing SSH target}"
ssh_dir="${KOMODO_SSH_DIR:?Missing SSH credentials directory}"
[[ "$host" == synology || "$host" == debian ]] || exit 2
[[ "$phase" == prepare || "$phase" == apply ]] || exit 2
[[ "$target" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*@[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || { echo 'Expected SSH target user@host' >&2; exit 2; }

{
  cat <<'KOMODO_SETUP'
set -euo pipefail
umask 077
stage="$(mktemp -d)"
trap 'rm -rf -- "$stage"' EXIT
export KOMODO_MANIFEST="$stage/compose.yaml"
cat > "$KOMODO_MANIFEST" <<'KOMODO_COMPOSE'
KOMODO_SETUP
  cat "komodo/compose.$host.yaml"
  printf '\n%s\n' KOMODO_COMPOSE
  cat komodo/rollout.sh
} | ssh -T -i "$ssh_dir/key" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes \
  -o "UserKnownHostsFile=$ssh_dir/known_hosts" -o ConnectTimeout=10 -- "$target" \
  "sudo -n /bin/bash -s -- $host $phase"
