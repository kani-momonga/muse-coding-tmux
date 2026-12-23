#!/bin/bash
# Example local extension for vm-recover.sh.
#
# Copy this file to one of the following locations and make it executable:
#   - next to vm-recover.sh (same directory)
#   - ~/bin/vm-recover-local.sh
# vm-recover.sh runs it on every invocation, before deciding whether the
# boot changed. Use it for machine-specific fixups that do not belong in
# the shared scripts: anything a VM replacement or reboot wipes outside
# your persistent home directory.
#
# Rules of thumb:
#   - Keep it idempotent: it runs about once a minute, so every step must
#     be a no-op when everything is already in place.
#   - Always exit 0: a failing local fixup must not break session recovery.
#   - Guard privileged steps with an id -u check if you run it as root.
set -u

# --- Example 1: restore a tool bundle kept outside the home directory ---
# A self-contained tool (here: a PostgreSQL bundle used by tests) lives in
# /var/tmp, which a VM replacement wipes. Restore it from the persistent
# copy in the home directory, and recreate its system user if missing.
#
# dest_dir="/var/tmp/mytool"
# src_dir="$HOME/persistent/mytool"
# if [ "$(id -u)" = "0" ] && [ -d "$src_dir/bin" ] && [ ! -x "$dest_dir/bin/run" ]; then
#   id mytooluser >/dev/null 2>&1 || useradd -r -s /usr/sbin/nologin mytooluser
#   rm -rf "$dest_dir"
#   cp -r "$src_dir" "$dest_dir" && chmod -R a+rX "$dest_dir"
# fi

# --- Example 2: restart a local helper service if it is not running ---
#
# pgrep -x my-helper >/dev/null 2>&1 || systemctl start my-helper || true

exit 0
