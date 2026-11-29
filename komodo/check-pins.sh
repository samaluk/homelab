#!/usr/bin/env bash
set -euo pipefail

directory="${1:-komodo}"
read_image() {
  awk -v repository="$1" '$1 == "image:" && index($2, repository ":") == 1 {print $2}' "$2"
}

core_repository=ghcr.io/moghtech/komodo-core
agent_repository=ghcr.io/moghtech/komodo-periphery
core="$(read_image "$core_repository" "$directory/compose.synology.yaml")"
local_agent="$(read_image "$agent_repository" "$directory/compose.synology.yaml")"
remote_agent="$(read_image "$agent_repository" "$directory/compose.debian.yaml")"

version_pattern='([0-9]+\.[0-9]+\.[0-9]+)@sha256:[0-9a-f]{64}'
if [[ ! "$core" =~ ^"$core_repository":$version_pattern$ ]]; then
  echo 'Komodo Core requires one exact tag and digest' >&2
  exit 1
fi
version="${BASH_REMATCH[1]}"
if [[ ! "$local_agent" =~ ^"$agent_repository:$version"@sha256:[0-9a-f]{64}$ || "$local_agent" != "$remote_agent" ]]; then
  echo 'Both Periphery pins must match each other and the Core release' >&2
  exit 1
fi
printf '%s\n' "$version"
