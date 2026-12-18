#!/usr/bin/env python3
"""Session manifest for agent-tmux.sh: records which tmux agent sessions
were started under which boot id, so vm-recover.sh can relaunch the ones
that died in a VM replacement.

Manifest: $AGENT_RUNS_DIR/sessions-manifest.json
  {"sessions": {"<name>": {"agent": "claude|codex", "workdir": "...",
                            "extra_args": "...", "boot_id": "...",
                            "started_at": "ISO8601"}}}

Subcommands:
  record <session> <agent> <workdir> <extra_args> <boot_id>
  remove <session>
  entries-for-boot <boot_id>   -> prints one TSV line per session:
                                   name <TAB> agent <TAB> workdir <TAB> extra_args <TAB> started_at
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
    if cmd == "record" and len(argv) == 7:
        _, _, name, agent, workdir, extra, boot_id = argv
        sessions[name] = {
            "agent": agent,
            "workdir": workdir,
            "extra_args": extra,
            "boot_id": boot_id,
            "started_at": datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds"),
        }
        save(data)
    elif cmd == "remove" and len(argv) == 3:
        sessions.pop(argv[2], None)
        save(data)
    elif cmd == "entries-for-boot" and len(argv) == 3:
        # Unit separator (\x1f): a non-whitespace delimiter, so empty
        # fields survive bash `read` with IFS set to it.
        for name, e in sessions.items():
            if e.get("boot_id") == argv[2]:
                print("\x1f".join([
                    name,
                    e.get("agent", ""),
                    e.get("workdir", ""),
                    e.get("extra_args", ""),
                    e.get("started_at", ""),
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
