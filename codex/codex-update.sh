#!/bin/bash
# Update the Codex CLI and its app-server daemon together.
#
# Why this script exists: the Codex app-server daemon is a *separately
# managed* package from the CLI. Updating the CLI (e.g. via npm) does NOT
# update the daemon, and a stale daemon quietly gates the interactive TUI:
# the /model list falls back to an old "server's default models" set, so
# newer models that are already present in ~/.codex/models_cache.json
# (visibility: list) never appear, and forcing one with -m fails with
# `model_not_in_accessible_catalog` — while `codex exec -m <model>` works,
# which makes the failure look like a server-side account gate.
#
# Observed in the wild (2026-12): CLI 0.179.0 + daemon 0.164.0-alpha.9
# hid gpt-6.3-astra / gpt-6.2-astra from the TUI. Syncing the daemon to
# the CLI restored them. `codex --no-daemon` also bypasses the stale
# daemon (the driver in this repo starts Codex that way), but keeping
# the daemon current fixes the root cause.
#
# What it does:
#   1. Print CLI and daemon versions (before).
#   2. Update the CLI via npm, when the codex binary is an npm install
#      (skipped with --daemon-only, or when npm layout is not detected).
#   3. `codex app-server daemon update --from-cli -y` + `daemon restart`
#      so the daemon runs the same version as the CLI.
#   4. Print versions again and warn if they still differ.
#
# Note: `daemon update --from-cli` pins the daemon to the CLI package.
# Run plain `codex app-server daemon update` later to return to the
# production update channel.
#
# Usage:
#   codex-update.sh [--daemon-only]
set -eu

CODEX_BIN="${CODEX_BIN:-$HOME/.local/bin/codex}"
[ -x "$CODEX_BIN" ] || CODEX_BIN="$(command -v codex || true)"
if [ -z "${CODEX_BIN:-}" ] || [ ! -x "$CODEX_BIN" ]; then
  echo "codex binary not found (set CODEX_BIN)" >&2; exit 1
fi

daemon_version() {
  "$CODEX_BIN" app-server daemon version 2>/dev/null \
    | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
    print(d.get("appServerVersion") or d.get("managedCodexVersion") or "unknown")
except Exception:
    print("unknown")'
}

echo "== before =="
echo "cli:    $("$CODEX_BIN" --version 2>/dev/null || echo unknown)"
echo "daemon: $(daemon_version)"

if [ "${1:-}" != "--daemon-only" ]; then
  # Detect an npm prefix that owns this binary: <prefix>/bin/codex with
  # <prefix>/lib/node_modules/@openai/codex next to it.
  bin_dir="$(dirname "$CODEX_BIN")"
  prefix="$(dirname "$bin_dir")"
  if command -v npm >/dev/null 2>&1 && [ -d "$prefix/lib/node_modules/@openai/codex" ]; then
    echo "== updating CLI via npm (prefix: $prefix) =="
    npm install -g --prefix "$prefix" @openai/codex@latest
  elif command -v npm >/dev/null 2>&1 && [ -d "$(npm root -g)/@openai/codex" ]; then
    echo "== updating CLI via npm (global) =="
    npm install -g @openai/codex@latest
  else
    echo "== npm install not detected; skipping CLI update =="
    echo "   (update the CLI your usual way, then re-run with --daemon-only)"
  fi
fi

echo "== syncing daemon to the CLI package =="
"$CODEX_BIN" app-server daemon update --from-cli -y >/dev/null
"$CODEX_BIN" app-server daemon restart >/dev/null

echo "== after =="
cli_v="$("$CODEX_BIN" --version 2>/dev/null | awk '{print $NF}')"
daemon_v="$(daemon_version)"
echo "cli:    $cli_v"
echo "daemon: $daemon_v"
if [ "$cli_v" != "$daemon_v" ]; then
  echo "WARNING: CLI and daemon versions still differ." >&2
  echo "The TUI model list may stay gated; use 'codex --no-daemon' as a workaround." >&2
  exit 1
fi
echo "OK: daemon is in sync with the CLI."
