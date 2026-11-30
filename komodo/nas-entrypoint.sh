#!/bin/bash
set -euo pipefail

directory="$(cd -- "$(dirname -- "$0")" && pwd)"
IFS= read -r -n 16 -t 10 phase
IFS= read -r -n 200 -t 10 core
IFS= read -r -n 200 -t 10 agent
exec /bin/bash "$directory/apply-pins.sh" synology "$phase" "$core" "$agent"
