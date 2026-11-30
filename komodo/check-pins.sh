#!/usr/bin/env bash
set -euo pipefail

check_pair() {
  local core="$1" agent="$2" version
  local pattern='([0-9]+\.[0-9]+\.[0-9]+)@sha256:[0-9a-f]{64}'
  if [[ ! "$core" =~ ^ghcr\.io/moghtech/komodo-core:$pattern$ ]]; then
    echo 'Komodo Core requires one exact tag and digest' >&2
    return 1
  fi
  version="${BASH_REMATCH[1]}"
  if [[ ! "$agent" =~ ^"ghcr.io/moghtech/komodo-periphery:$version"@sha256:[0-9a-f]{64}$ ]]; then
    echo 'Periphery must have a digest and match the Core release' >&2
    return 1
  fi
  printf '%s\n' "$version"
}

if [[ "${1:-}" == --check ]]; then
  check_pair "${2:?Missing Core reference}" "${3:?Missing Periphery reference}"
  exit
fi

directory="${1:-komodo}"
read_image() {
  awk -v repository="$1" '$1 == "image:" && index($2, repository ":") == 1 {print $2}' "$2"
}

core_repository=ghcr.io/moghtech/komodo-core
agent_repository=ghcr.io/moghtech/komodo-periphery
core="$(read_image "$core_repository" "$directory/compose.synology.yaml")"
local_agent="$(read_image "$agent_repository" "$directory/compose.synology.yaml")"
remote_agent="$(read_image "$agent_repository" "$directory/compose.debian.yaml")"

version="$(check_pair "$core" "$local_agent")"
if [[ "$local_agent" != "$remote_agent" ]]; then
  echo 'Both Periphery pins must match each other' >&2
  exit 1
fi
if [[ "${2:-}" == --images ]]; then
  printf '%s %s %s\n' "$version" "$core" "$local_agent"
else
  printf '%s\n' "$version"
fi
