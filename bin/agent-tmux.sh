#!/bin/bash
# Drive an interactive coding agent (Claude Code / Codex / Antigravity CLI) inside tmux.
#
# Why: running agents with `-p` (print mode) hides approval prompts and
# progress. Inside tmux the session stays visible and controllable:
# you (or an orchestrating agent) can watch the pane, answer prompts with
# send-keys, and keep a full pane log.
#
# Usage:
#   agent-tmux.sh start <claude|codex|agy> <session> <workdir> [extra agent args...]
#       Start the agent in a detached tmux session rooted at <workdir>.
#       Pane output is logged to $AGENT_RUNS_DIR/<session>.pane.log
#       - claude: --permission-mode auto (plus user-level hooks, see claude/)
#       - codex:  --ask-for-approval on-request --sandbox workspace-write
#                 (turn completion is recorded via the `notify` config, see codex/)
#       - agy:    interactive launch with --dangerously-skip-permissions (2026-12-21 Ozaki decision: per-command approval prompts were the bottleneck; --mode auto does not skip them); extra args pass through
#                 (e.g. --model gemini-4-neon-high). First run in a workdir
#                 asks a folder-trust question (Enter = trust). Tool and
#                 command approvals are asked per command type in the pane;
#                 answer them with `keys`. There is no completion hook, so
#                 judge progress from the pane and the workdir's git state.
#   agent-tmux.sh send <session> <brief-file>
#       Paste the brief file into the session and submit it.
#   agent-tmux.sh peek <session> [lines]
#       Print the last N lines (default 60) of the pane.
#   agent-tmux.sh keys <session> <key> [key...]
#       Send raw keys (e.g. Enter, Down, Escape, C-c) to answer prompts.
#   agent-tmux.sh list
#   agent-tmux.sh kill <session>
#   agent-tmux.sh done <session>
#       Mark the session's work as completed: the session keeps running,
#       but vm-recover.sh will neither revive nor report it after a VM
#       replacement. `undone` clears the mark.
#
# Environment:
#   AGENT_RUNS_DIR  log directory (default: ~/agent-runs)
#   CLAUDE_BIN      Claude Code binary (default: ~/.local/bin/claude, else PATH)
#   CODEX_BIN       Codex binary       (default: ~/.local/bin/codex, else PATH)
#   AGY_BIN         Antigravity binary (default: ~/.local/bin/agy, else PATH)
set -u
RUNS_DIR="${AGENT_RUNS_DIR:-$HOME/agent-runs}"
CLAUDE_BIN="${CLAUDE_BIN:-$HOME/.local/bin/claude}"
CODEX_BIN="${CODEX_BIN:-$HOME/.local/bin/codex}"
AGY_BIN="${AGY_BIN:-$HOME/.local/bin/agy}"
[ -x "$CLAUDE_BIN" ] || CLAUDE_BIN="$(command -v claude || true)"
[ -x "$CODEX_BIN" ] || CODEX_BIN="$(command -v codex || true)"
[ -x "$AGY_BIN" ] || AGY_BIN="$(command -v agy || true)"
mkdir -p "$RUNS_DIR"

cmd="${1:-}"; shift || true
case "$cmd" in
  start)
    agent="${1:?agent (claude|codex|agy) required}"
    session="${2:?session name required}"
    workdir="${3:?workdir required}"
    shift 3
    if tmux has-session -t "$session" 2>/dev/null; then
      echo "session '$session' already exists" >&2; exit 1
    fi
    case "$agent" in
      claude) launch="$CLAUDE_BIN --permission-mode auto $*" ;;
      codex)  launch="$CODEX_BIN --no-daemon --ask-for-approval on-request --sandbox workspace-write $*" ;;
      agy)    launch="$AGY_BIN --dangerously-skip-permissions $*" ;;
      *) echo "unknown agent: $agent" >&2; exit 2 ;;
    esac
    tmux new-session -d -s "$session" -c "$workdir" -x 220 -y 60
    tmux pipe-pane -t "$session" -o "cat >> $RUNS_DIR/$session.pane.log"
    tmux send-keys -t "$session" "$launch" Enter
    # Record the session in the manifest so vm-recover.sh can relaunch it
    # after a VM replacement. Best-effort: never fails the start.
    boot_id="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown)"
    python3 "$(dirname "$0")/agent-manifest.py" record "$session" "$agent" "$workdir" "$*" "$boot_id" "${AGENT_CHAT_ID:-}" >/dev/null 2>&1 || true
    echo "started: $agent/$session (log: $RUNS_DIR/$session.pane.log)"
    ;;
  send)
    session="${1:?session required}"
    brief="${2:?brief file required}"
    tmux load-buffer -b brief "$brief"
    tmux paste-buffer -b brief -t "$session"
    sleep 1
    tmux send-keys -t "$session" Enter
    echo "sent brief: $brief -> $session"
    ;;
  peek)
    session="${1:?session required}"
    lines="${2:-60}"
    tmux capture-pane -t "$session" -p -S "-$lines"
    ;;
  keys)
    session="${1:?session required}"
    shift
    tmux send-keys -t "$session" "$@"
    ;;
  list)
    tmux list-sessions 2>/dev/null || echo "(no sessions)"
    ;;
  kill)
    session="${1:?session required}"
    tmux kill-session -t "$session"
    python3 "$(dirname "$0")/agent-manifest.py" remove "$session" >/dev/null 2>&1 || true
    echo "killed: $session"
    ;;
  done)
    session="${1:?session required}"
    python3 "$(dirname "$0")/agent-manifest.py" done "$session" >/dev/null 2>&1 || true
    echo "marked done: $session (left running; will not be revived or reported after a VM replacement)"
    ;;
  undone)
    session="${1:?session required}"
    python3 "$(dirname "$0")/agent-manifest.py" undone "$session" >/dev/null 2>&1 || true
    echo "marked not-done: $session"
    ;;
  *)
    echo "usage: $0 {start|send|peek|keys|list|kill|done|undone} ..." >&2
    exit 2
    ;;
esac
