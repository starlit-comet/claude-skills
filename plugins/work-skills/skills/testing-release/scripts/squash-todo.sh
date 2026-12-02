#!/usr/bin/env bash
# GIT_SEQUENCE_EDITOR for `git rebase -i`: keep the first `pick` line,
# turn every later `pick` into `squash`. Comment lines are left alone.
set -euo pipefail
todo="$1"
awk '
  /^pick / { if (seen) { sub(/^pick /, "squash ") } ; seen = 1 }
  { print }
' "$todo" > "$todo.tmp" && mv "$todo.tmp" "$todo"
