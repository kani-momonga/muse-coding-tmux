#!/bin/bash
# VM replacement recovery for agent-tmux sessions.
#
# Detection: the kernel boot_id changes when the VM is replaced. The last
# seen boot_id is kept in $AGENT_RUNS_DIR/boot-state.json.
#
# Behaviour:
#   - boot_id unchanged            -> prints "no-change", does nothing.
#   - boot_id changed, but no tmux agent sessions were recorded under the
#     previous boot_id             -> updates the recorded boot_id, prints
#                                     "replaced-no-sessions", does nothing else.
#   - boot_id changed and sessions were live under the previous boot_id
#                                  -> relaunches each via agent-tmux.sh
#                                     (claude and agy get --continue to resume
#                                     their conversation; codex starts fresh),
#                                     writes a report to
#                                     $AGENT_RUNS_DIR/last-recovery.md and
#                                     prints "recovered: <names>".
# Entries older than 7 days are treated as stale and dropped, not revived.
set -u
RUNS_DIR="${AGENT_RUNS_DIR:-$HOME/agent-runs}"
mkdir -p "$RUNS_DIR"
STATE="$RUNS_DIR/boot-state.json"
REPORT="$RUNS_DIR/last-recovery.md"
HERE="$(cd "$(dirname "$0")" && pwd)"
DRIVER="$HERE/agent-tmux.sh"
MANIFEST_PY="$HERE/agent-manifest.py"
CUR_BOOT="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)"

LAST_BOOT="$(python3 - "$STATE" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        print(json.load(f).get("last_boot_id", ""))
except Exception:
    print("")
PY
)"

write_state() {
  python3 - "$STATE" "$CUR_BOOT" <<'PY'
import json, sys
with open(sys.argv[1], "w", encoding="utf-8") as f:
    json.dump({"last_boot_id": sys.argv[2]}, f)
PY
}

# The test PostgreSQL bundle (/var/tmp/pgx) and the postgres system user
# live outside the persistent home directory, so a VM replacement wipes
# both. Restore them from the persistent copy so that
# `PATH=/var/tmp/pgx/bin:$PATH npm test` keeps working with no manual
# step. No-op when everything is already in place or the persistent
# bundle is absent (other machines). Root only.
restore_pg() {
  [ "$(id -u)" = "0" ] || return 0
  local src="${PGX_SRC:-$HOME/workspace/zephyrus-shots/tools/pgx}"
  local dest="${PGX_DEST:-/var/tmp/pgx}"
  [ -d "$src/bin" ] || return 0
  if ! id postgres >/dev/null 2>&1; then
    useradd -r -s /usr/sbin/nologin postgres >/dev/null 2>&1 || true
  fi
  if [ ! -x "$dest/bin/pg_ctl" ]; then
    rm -rf "$dest"
    cp -r "$src" "$dest" && chmod -R a+rX "$dest"
  fi
}

if [ "$CUR_BOOT" = "$LAST_BOOT" ]; then
  restore_pg
  echo "no-change"
  exit 0
fi

if [ -z "$LAST_BOOT" ]; then
  restore_pg
  write_state
  echo "initialized"
  exit 0
fi

# Sessions that were live under the previous boot.
ENTRIES="$(python3 "$MANIFEST_PY" entries-for-boot "$LAST_BOOT")"
if [ -z "$ENTRIES" ]; then
  restore_pg
  write_state
  echo "replaced-no-sessions"
  exit 0
fi

restore_pg

NOW_EPOCH="$(date +%s)"
RECOVERED=""
{
  echo "# VM replacement recovery"
  echo "- detected: $(date -Is)"
  echo "- previous boot: $LAST_BOOT"
  echo "- current boot: $CUR_BOOT"
  echo
} > "$REPORT"

while IFS=$'\037' read -r name agent workdir extra started_at chat_id; do
  [ -n "$name" ] || continue
  # Drop stale entries (older than 7 days): do not resurrect old work.
  start_epoch="$(date -d "$started_at" +%s 2>/dev/null || echo 0)"
  if [ "$start_epoch" -gt 0 ] && [ $((NOW_EPOCH - start_epoch)) -gt 604800 ]; then
    python3 "$MANIFEST_PY" remove "$name"
    echo "- $name: stale (started $started_at), dropped" >> "$REPORT"
    continue
  fi
  if tmux has-session -t "$name" 2>/dev/null; then
    python3 "$MANIFEST_PY" touch-boot "$name" "$CUR_BOOT"
    echo "- $name: already running, kept" >> "$REPORT"
    continue
  fi
  if [ ! -d "$workdir" ]; then
    echo "- $name: workdir $workdir no longer exists, skipped" >> "$REPORT"
    continue
  fi
  case "$agent" in
    claude)
      # --continue resumes the most recent conversation in that workdir.
      case " $extra " in
        *" --continue "*) ;;
        *) extra="$extra --continue" ;;
      esac
      # shellcheck disable=SC2086
      AGENT_CHAT_ID="$chat_id" "$DRIVER" start claude "$name" "$workdir" $extra >> "$REPORT" 2>&1
      ;;
    agy)
      # agy --continue resumes the most recent conversation in that workdir.
      case " $extra " in
        *" --continue "*) ;;
        *) extra="$extra --continue" ;;
      esac
      # shellcheck disable=SC2086
      AGENT_CHAT_ID="$chat_id" "$DRIVER" start agy "$name" "$workdir" $extra >> "$REPORT" 2>&1
      ;;
    codex)
      # Interactive Codex has no reliable per-workdir resume; start fresh.
      # shellcheck disable=SC2086
      AGENT_CHAT_ID="$chat_id" "$DRIVER" start codex "$name" "$workdir" $extra >> "$REPORT" 2>&1
      ;;
    *)
      echo "- $name: unknown agent '$agent', skipped" >> "$REPORT"
      continue
      ;;
  esac
  python3 "$MANIFEST_PY" touch-boot "$name" "$CUR_BOOT"
  RECOVERED="$RECOVERED $name"
  echo "- $name ($agent, $workdir, chat: ${chat_id:-none}): relaunched" >> "$REPORT"
done <<EOF
$ENTRIES
EOF

write_state
if [ -n "$RECOVERED" ]; then
  echo "recovered:$RECOVERED"
else
  echo "replaced-no-sessions"
fi
