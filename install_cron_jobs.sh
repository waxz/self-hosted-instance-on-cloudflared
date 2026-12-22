#!/usr/bin/env bash
# Kept for compatibility: launch.sh installs the scripts and boot jobs.
# Arguments are passed through; with none, a menu is shown.
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/launch.sh" --no-start "$@"
