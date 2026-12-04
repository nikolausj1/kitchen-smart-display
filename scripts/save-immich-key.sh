#!/usr/bin/env bash
# Save an Immich API key for Claude's art-album work (library scans, creating
# and filling albums).
#
# Usage: run this FIRST, then copy the key in Immich:
#   1. Run scripts/save-immich-key.sh. It prints the Immich steps and waits,
#      watching the clipboard.
#   2. In Immich, create the key and click Copy.
# The script sees the key arrive, checks it with Immich and saves it. If a key
# is already on the clipboard when you run it, it uses that straight away.
#
# It saves nothing Immich rejects. On success it writes IMMICH_WRITE_KEY=...
# into ~/.secrets/api-keys.env (replacing any earlier one), lists any
# permission the art work needs that the key lacks, and clears the clipboard.
# The key never appears on screen. It gives up after 10 minutes; Ctrl-C stops
# it sooner.
#
# Testing: --stdin reads the key from stdin instead; PASTE_CMD names a command
# that prints a stand-in clipboard (the real one is then never read or
# cleared); SECRETS_FILE points at a scratch file; WAIT_SECONDS changes the
# time limit.
set -euo pipefail

VAR="IMMICH_WRITE_KEY"
SECRETS_FILE="${SECRETS_FILE:-$HOME/.secrets/api-keys.env}"
NEEDED="asset.read album.read album.create album.update albumAsset.create albumAsset.delete library.read library.update"
WAIT_SECONDS="${WAIT_SECONDS:-600}"

repo="$(cd "$(dirname "$0")/.." && pwd)"
url="$(grep -E '^IMMICH_URL=' "$repo/code/.env" 2>/dev/null | head -1 | cut -d= -f2- | tr -d "\"' \r")"
[ -n "$url" ] || { echo "Could not read IMMICH_URL from code/.env."; exit 1; }
url="${url%/}"

# Ask Immich who a key is. Prints the key's name, then the permissions it
# lacks; fails if Immich rejects it. The header goes in on stdin so the key
# never shows up in the process list.
check_key() {
  local info
  info="$(printf 'x-api-key: %s\n' "$1" | curl -s --max-time 15 -H @- "$url/api/api-keys/me" || true)"
  printf '%s' "$info" | python3 -I -c '
import json, sys
needed = sys.argv[1].split()
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
name = d.get("name")
if not name:
    sys.exit(1)
perms = set(d.get("permissions") or [])
missing = [] if "all" in perms else [p for p in needed if p not in perms]
print(name)
print(" ".join(missing))
' "$NEEDED"
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# Only one-line, key-shaped text is sent to Immich; anything else copied
# while the script waits is ignored.
looks_like_key() {
  [[ "$1" =~ ^[A-Za-z0-9+/=_-]{20,128}$ ]]
}

read_clipboard() {
  local raw
  if [ -n "${PASTE_CMD:-}" ]; then
    raw="$(sh -c "$PASTE_CMD" 2>/dev/null || true)"
  else
    raw="$(pbpaste 2>/dev/null || true)"
  fi
  trim "$raw"
}

report=""
if [ "${1:-}" = "--stdin" ]; then
  from_clipboard=0
  key="$(trim "$(cat)")"
  [ -n "$key" ] || { echo "No key on stdin."; exit 1; }
  report="$(check_key "$key")" || { echo "Immich did not accept that as a key. Nothing was saved."; exit 1; }
else
  from_clipboard=1
  key="$(read_clipboard)"
  if looks_like_key "$key"; then
    report="$(check_key "$key")" || {
      report=""
      echo "The key on your clipboard is not one Immich accepts."
    }
  fi
  if [ -z "$report" ]; then
    last="$key"
    cat <<EOF
Waiting for you to copy the key in Immich:
  1. Open $url
  2. Profile picture (top right) > Account Settings > API Keys > New API Key
  3. Name it claude-art and tick these permissions:
     $NEEDED
  4. Click Create, then Copy. This window picks it up.
(Ctrl-C to stop. Gives up after $((WAIT_SECONDS / 60)) minutes.)
EOF
    deadline=$((SECONDS + WAIT_SECONDS))
    while [ -z "$report" ]; do
      if [ "$SECONDS" -ge "$deadline" ]; then
        echo "Stopped waiting: no key arrived. Nothing was saved. Run this again when ready."
        exit 1
      fi
      sleep 0.5
      key="$(read_clipboard)"
      [ "$key" != "$last" ] || continue
      last="$key"
      looks_like_key "$key" || continue
      report="$(check_key "$key")" || {
        report=""
        echo "Immich did not accept what you just copied. Still waiting."
      }
    done
    unset last
  fi
fi

name="$(printf '%s\n' "$report" | sed -n 1p)"
missing="$(printf '%s\n' "$report" | sed -n 2p)"

mkdir -p "$(dirname "$SECRETS_FILE")"
chmod 700 "$(dirname "$SECRETS_FILE")"
touch "$SECRETS_FILE"
chmod 600 "$SECRETS_FILE"
tmp="$(mktemp "$(dirname "$SECRETS_FILE")/.save-immich-key.XXXXXX")"
grep -v "^${VAR}=" "$SECRETS_FILE" > "$tmp" || true
printf '%s=%s\n' "$VAR" "$key" >> "$tmp"
cat "$tmp" > "$SECRETS_FILE"
rm -f "$tmp"
unset key

cleared=0
if [ "$from_clipboard" = 1 ] && [ -z "${PASTE_CMD:-}" ]; then
  printf '' | pbcopy
  cleared=1
fi

echo "Saved Immich key \"$name\" as $VAR in $SECRETS_FILE."
[ "$cleared" = 1 ] && echo "Clipboard cleared."
if [ -n "$missing" ]; then
  echo "Heads up: this key lacks: $missing"
  echo "Album work needs those. Edit the key in Immich to add them (no need to save it again)."
else
  echo "It has every permission the art work needs."
fi
