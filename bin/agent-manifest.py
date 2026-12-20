#!/usr/bin/env python3
"""Session manifest for agent-tmux.sh: records which tmux agent sessions
were started under which boot id, so vm-recover.sh can relaunch the ones
that died in a VM replacement.

Manifest: $AGENT_RUNS_DIR/sessions-manifest.json
  {"sessions": {"<name>": {"agent": "claude|codex|agy", "workdir": "...",
                            "extra_args": "...", "boot_id": "...",
                            "started_at": "ISO8601"}}}

Subcommands:
  record <session> <agent> <workdir> <extra_args> <boot_id> [chat_id]
  remove <session>
  set-chat <session> <chat_id>
  done <session>               -> mark the session's work as completed:
                                   entries-for-boot skips it, so vm-recover.sh
                                   neither revives nor reports it. The entry
                                   itself (and the tmux session) is kept.
  undone <session>             -> clear the done mark (work resumed).
  entries-for-boot <boot_id>   -> prints one line per non-done session,
                                   fields joined by \x1f: name, agent,
                                   workdir, extra_args, started_at, chat_id
  touch-boot <session> <boot_id>
All operations are best-effort: a broken manifest never breaks the driver.
"""
import json
import os
import sys
from datetime import datetime, timezone

RUNS_DIR = os.environ.get("AGENT_RUNS_DIR") or os.path.expanduser("~/agent-runs")
MANIFEST = os.path.join(RUNS_DIR, "sessions-manifest.json")


def load():
    try:
        with open(MANIFEST, encoding="utf-8") as f:
            data = json.load(f)
        if isinstance(data, dict) and isinstance(data.get("sessions"), dict):
            return data
    except Exception:
        pass
    return {"sessions": {}}


def save(data):
    os.makedirs(RUNS_DIR, exist_ok=True)
    tmp = MANIFEST + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=1)
    os.replace(tmp, MANIFEST)


def main(argv):
    if len(argv) < 2:
        return 2
    cmd = argv[1]
    data = load()
    sessions = data["sessions"]
    if cmd == "record" and len(argv) in (7, 8):
        _, _, name, agent, workdir, extra, boot_id = argv[:7]
        chat_id = argv[7] if len(argv) == 8 else ""
        # Preserve a previously recorded chat_id when the new record has none
        # (e.g. vm-recover.sh relaunching without AGENT_CHAT_ID set).
        if not chat_id and name in sessions:
            chat_id = sessions[name].get("chat_id", "")
        sessions[name] = {
            "agent": agent,
            "workdir": workdir,
            "extra_args": extra,
            "boot_id": boot_id,
            "chat_id": chat_id,
            "started_at": datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds"),
        }
        save(data)
    elif cmd == "remove" and len(argv) == 3:
        sessions.pop(argv[2], None)
        save(data)
    elif cmd == "set-chat" and len(argv) == 4:
        if argv[2] in sessions:
            sessions[argv[2]]["chat_id"] = argv[3]
            save(data)
    elif cmd == "done" and len(argv) == 3:
        if argv[2] in sessions:
            sessions[argv[2]]["done"] = True
            sessions[argv[2]]["done_at"] = datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds")
            save(data)
    elif cmd == "undone" and len(argv) == 3:
        if argv[2] in sessions:
            sessions[argv[2]].pop("done", None)
            sessions[argv[2]].pop("done_at", None)
            save(data)
    elif cmd == "entries-for-boot" and len(argv) == 3:
        # Unit separator (\x1f): a non-whitespace delimiter, so empty
        # fields survive bash `read` with IFS set to it.
        for name, e in sessions.items():
            if e.get("boot_id") == argv[2] and not e.get("done"):
                print("\x1f".join([
                    name,
                    e.get("agent", ""),
                    e.get("workdir", ""),
                    e.get("extra_args", ""),
                    e.get("started_at", ""),
                    e.get("chat_id", ""),
                ]))
    elif cmd == "touch-boot" and len(argv) == 4:
        if argv[2] in sessions:
            sessions[argv[2]]["boot_id"] = argv[3]
            save(data)
    else:
        return 2
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv))
    except Exception:
        # best-effort: never fail the caller
        sys.exit(0)
