#!/usr/bin/env bash
set -euo pipefail
umask 077

directory="$(cd -- "$(dirname -- "$0")" && pwd)"
host="${1:?Expected synology or debian}"
phase="${2:?Expected prepare or apply}"
core="${3:?Missing Core reference}"
agent="${4:?Missing Periphery reference}"
[[ "$host" == synology || "$host" == debian ]] || exit 2
[[ "$phase" == prepare || "$phase" == apply ]] || exit 2
bash "$directory/check-pins.sh" --check "$core" "$agent" >/dev/null

manifest="$(mktemp)"
trap 'rm -f -- "$manifest"' EXIT
awk -v host="$host" -v core="$core" -v agent="$agent" '
  $1 == "image:" && index($2, "ghcr.io/moghtech/komodo-core:") == 1 {
    sub(/ghcr\.io\/moghtech\/komodo-core:[^[:space:]]+/, core)
    core_count++
  }
  $1 == "image:" && index($2, "ghcr.io/moghtech/komodo-periphery:") == 1 {
    sub(/ghcr\.io\/moghtech\/komodo-periphery:[^[:space:]]+/, agent)
    agent_count++
  }
  {print}
  END {if (agent_count != 1 || core_count != (host == "synology")) exit 1}
' "$directory/compose.$host.yaml" > "$manifest"
bash "$directory/rollout.sh" "$host" "$phase" "$manifest"
