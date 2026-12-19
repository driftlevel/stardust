#!/usr/bin/env bash
# Regenerate README screenshots from the SSH admin TUI.
#
# 1. Builds stardust.
# 2. Grants cap_net_bind_service on the binary so port 67 binds without root.
# 3. Mints a fresh ed25519 host key + client key in $TMPDIR (never committed).
# 4. Renders fixtures/*.template.* with paths/ports substituted.
# 5. Launches stardust on 127.0.0.1 with the SSH admin enabled.
# 6. Runs each .tape via vhs to produce screenshots/<name>.png.
# 7. Tears down stardust and removes $TMPDIR.
#
# Usage:
#   ./screenshots/regen.sh                  # all tapes
#   ./screenshots/regen.sh leases pools     # specific tapes (no .tape suffix)
#
# Requires: zig, vhs, ssh, ssh-keygen, sudo (for setcap on each rebuild).

set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$(pwd)
SCREENSHOTS_DIR="$ROOT/screenshots"
FIXTURES_DIR="$SCREENSHOTS_DIR/fixtures"
TAPES_DIR="$SCREENSHOTS_DIR/tapes"

SSH_PORT=${SSH_PORT:-22670}

for cmd in zig vhs ssh ssh-keygen ssh-keyscan; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: $cmd not found in PATH" >&2
    exit 1
  fi
done

echo "==> Building stardust"
# shellcheck source=../.githooks/nix-env.sh
. "$ROOT/.githooks/nix-env.sh"
in_devshell zig build

BIN="$ROOT/zig-out/bin/stardust"
if [[ ! -x "$BIN" ]]; then
  echo "ERROR: $BIN not found after build" >&2
  exit 1
fi

# setcap is wiped on every rebuild, so reapply unconditionally.
echo "==> Granting cap_net_bind_service on $BIN (sudo prompt)"
sudo setcap 'cap_net_bind_service=+ep' "$BIN"

TMPDIR=$(mktemp -d -t stardust-screenshots-XXXXXX)
echo "==> Tmp deployment: $TMPDIR"

PID=""
cleanup() {
  if [[ -n "$PID" ]] && kill -0 "$PID" 2>/dev/null; then
    kill "$PID" 2>/dev/null || true
    wait "$PID" 2>/dev/null || true
  fi
  rm -rf "$TMPDIR"
}
trap cleanup EXIT INT TERM

HOST_KEY="$TMPDIR/host_key"
CLIENT_KEY="$TMPDIR/client_key"
AUTH_KEYS="$TMPDIR/authorized_keys"
ssh-keygen -t ed25519 -N '' -C 'screenshot-host'   -f "$HOST_KEY"   -q
ssh-keygen -t ed25519 -N '' -C 'screenshot-client' -f "$CLIENT_KEY" -q
cp "$CLIENT_KEY.pub" "$AUTH_KEYS"

STATE_DIR="$TMPDIR/state"
mkdir -p "$STATE_DIR"

NOW=$(date +%s)
EXPIRES_1H=$((NOW + 3600))
EXPIRES_2H=$((NOW + 7200))
EXPIRES_4H=$((NOW + 14400))
EXPIRES_12H=$((NOW + 43200))
EXPIRES_2D=$((NOW + 172800))

CONFIG="$TMPDIR/config.yaml"
sed -e "s|@STATE_DIR@|$STATE_DIR|g" \
    -e "s|@HOST_KEY@|$HOST_KEY|g" \
    -e "s|@AUTH_KEYS@|$AUTH_KEYS|g" \
    -e "s|@SSH_PORT@|$SSH_PORT|g" \
    "$FIXTURES_DIR/config.template.yaml" > "$CONFIG"

sed -e "s|@NOW@|$NOW|g" \
    -e "s|@EXPIRES_1H@|$EXPIRES_1H|g" \
    -e "s|@EXPIRES_2H@|$EXPIRES_2H|g" \
    -e "s|@EXPIRES_4H@|$EXPIRES_4H|g" \
    -e "s|@EXPIRES_12H@|$EXPIRES_12H|g" \
    -e "s|@EXPIRES_2D@|$EXPIRES_2D|g" \
    "$FIXTURES_DIR/leases.template.json" > "$STATE_DIR/leases.json"

echo "==> Launching stardust on SSH port $SSH_PORT"
"$BIN" -c "$CONFIG" >"$TMPDIR/stardust.log" 2>&1 &
PID=$!

# Wait up to 5s for the SSH listener.
ready=0
for _ in $(seq 1 50); do
  if timeout 0.2 bash -c "</dev/tcp/127.0.0.1/$SSH_PORT" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.1
done
if [[ $ready -ne 1 ]]; then
  echo "ERROR: stardust SSH admin did not start within 5s" >&2
  echo "--- stardust log ---" >&2
  cat "$TMPDIR/stardust.log" >&2
  exit 1
fi
echo "==> stardust ready"

KNOWN_HOSTS="$TMPDIR/known_hosts"
ssh-keyscan -p "$SSH_PORT" -t ed25519 127.0.0.1 > "$KNOWN_HOSTS" 2>/dev/null

# Tapes pull these out of the env.
export SSH_PORT CLIENT_KEY KNOWN_HOSTS

if [[ $# -gt 0 ]]; then
  TAPES=()
  for name in "$@"; do
    TAPES+=("$TAPES_DIR/$name.tape")
  done
else
  TAPES=("$TAPES_DIR"/*.tape)
fi

cd "$TAPES_DIR"
for tape in "${TAPES[@]}"; do
  if [[ ! -f "$tape" ]]; then
    echo "ERROR: tape not found: $tape" >&2
    exit 1
  fi
  echo "==> vhs $(basename "$tape")"
  # Run from TAPES_DIR so `Source _connect.tape` and `Output ../<name>.png`
  # resolve correctly relative to the tape file.
  vhs "$(basename "$tape")"
done

echo "==> Done. Screenshots in $SCREENSHOTS_DIR/"
