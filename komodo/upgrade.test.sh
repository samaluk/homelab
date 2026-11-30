#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
export INSTALLED="$scratch/installed" DOWNLOADS="$scratch/downloads" TRACE="$scratch/trace"
export STATE_DIRECTORY="$scratch/state" CREDENTIALS_DIRECTORY="$scratch/credentials"
export KOMODO_SYNOLOGY_SSH=deploy@nas.test KOMODO_URL=https://komodo.test
export KOMODO_SYNOLOGY_SSH_PORT=33
mkdir -p "$INSTALLED" "$DOWNLOADS" "$STATE_DIRECTORY" "$CREDENTIALS_DIRECTORY" "$scratch/bin"
cp "$root"/komodo/{check-pins.sh,apply-pins.sh,nas-entrypoint.sh,compose.*.yaml} "$INSTALLED/"
cp "$root/hosts/debian-dev/komodo-upgrade/upgrade.sh" "$INSTALLED/"

old_version="$(bash "$INSTALLED/check-pins.sh" "$INSTALLED")"
target=2000.0.0
for host in synology debian; do
  sed -E "s#(ghcr.io/moghtech/komodo-(core|periphery):)[0-9.]+@#\1$target@#" \
    "$INSTALLED/compose.$host.yaml" > "$DOWNLOADS/compose.$host.yaml"
  printf '\nx-untrusted: DO_NOT_INSTALL\n' >> "$DOWNLOADS/compose.$host.yaml"
done
printf '%s\n' "$old_version" > "$STATE_DIRECTORY/core-version"
printf '%s\n' "$old_version" > "$STATE_DIRECTORY/agent-version"
: > "$TRACE"

cat > "$INSTALLED/rollout.sh" <<'MOCK'
set -euo pipefail
if grep -q DO_NOT_INSTALL "$3"; then
  exit 1
fi
version="$(sed -nE 's#.*ghcr.io/moghtech/komodo-periphery:([0-9.]+)@.*#\1#p' "$3")"
[[ "$version" == 2000.0.0 ]]
printf '%s %s\n' "$1" "$2" >> "$TRACE"
case "$1 $2" in
  'synology apply') printf '%s\n' "$version" > "$STATE_DIRECTORY/core-version" ;;
  'debian apply') printf '%s\n' "$version" > "$STATE_DIRECTORY/agent-version" ;;
esac
MOCK
cat > "$scratch/bin/git" <<'MOCK'
#!/usr/bin/env bash
printf '%040d\trefs/heads/main\n' 1
MOCK
cat > "$scratch/bin/ssh" <<'MOCK'
#!/usr/bin/env bash
[[ " $* " == *' -p 33 '* ]] || exit 1
exec bash "$INSTALLED/nas-entrypoint.sh"
MOCK
cat > "$scratch/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "${!#}" in
  https://raw.githubusercontent.com/*)
    file="${!#}"
    cat "$DOWNLOADS/${file##*/}"
    ;;
  https://komodo.test/read)
    core="$(< "$STATE_DIRECTORY/core-version")"
    agent="$(< "$STATE_DIRECTORY/agent-version")"
    case "$*" in
      *GetVersion*) printf '{"version":"%s"}\n' "$core" ;;
      *ListServers*)
        printf '[{"name":"Local","info":{"version":"%s","state":"Ok"}},{"name":"debian-dev","info":{"version":"%s","state":"Ok"}}]\n' "$core" "$agent"
        ;;
      *ListDockerContainers*) printf '[]\n' ;;
      *) exit 1 ;;
    esac
    ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$scratch/bin/"*
export PATH="$scratch/bin:$PATH"

run_upgrade() {
  bash "$INSTALLED/upgrade.sh"
}

run_upgrade
printf '%s\n' 'synology prepare' 'debian prepare' 'synology apply' 'debian apply' > "$scratch/expected"
cmp "$TRACE" "$scratch/expected"
test -s "$STATE_DIRECTORY/applied-pins"
run_upgrade
cmp "$TRACE" "$scratch/expected"
if KOMODO_SYNOLOGY_SSH_PORT=65536 run_upgrade >/dev/null 2>&1; then
  echo 'Invalid SSH port was accepted' >&2
  exit 1
fi

cp "$INSTALLED/compose.debian.yaml" "$DOWNLOADS/"
if run_upgrade >/dev/null 2>&1; then
  echo 'Mismatched pins were accepted' >&2
  exit 1
fi
cp "$INSTALLED/compose.synology.yaml" "$DOWNLOADS/"
if run_upgrade >/dev/null 2>&1; then
  echo 'An unattended downgrade was accepted' >&2
  exit 1
fi
cmp "$TRACE" "$scratch/expected"
echo 'Local rollout tests passed.'
