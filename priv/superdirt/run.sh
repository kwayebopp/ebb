#!/bin/sh
# This file is part of Ebb, an Elixir port of the Strudel / TidalCycles pattern language.
# Ported from Strudel <https://codeberg.org/uzu/strudel> (packages/pattern, packages/mini),
# (C) Strudel contributors, and TidalCycles <https://codeberg.org/uzu/tidal>, (C) Tidal contributors.
#
# Ebb is free software: you can redistribute it and/or modify it under the terms of the
# GNU Affero General Public License as published by the Free Software Foundation, either
# version 3 of the License, or (at your option) any later version. See LICENSE.
#
# Runs sclang for Ebb and guarantees cleanup.
#
# Usage: run.sh <sclang> [sclang args...]
#
# Ebb holds this script's stdin open. When stdin closes, because the
# Erlang VM stopped, crashed or was killed, this script kills sclang and
# everything it started (scsynth), so no audio server is left holding
# port 57120.

SCLANG="$1"
shift

# Keep sclang alive if Ebb's end of the output pipe goes away first;
# without this SIGPIPE could kill sclang and orphan scsynth.
trap '' PIPE

"$SCLANG" "$@" </dev/null 2>&1 &
SC=$!

descendants() {
  for child in $(pgrep -P "$1"); do
    descendants "$child"
    echo "$child"
  done
}

cleanup() {
  pids="$(descendants "$SC") $SC"
  kill -TERM $pids 2>/dev/null
  i=0
  while [ $i -lt 30 ]; do
    alive=""
    for p in $pids; do kill -0 "$p" 2>/dev/null && alive="$alive $p"; done
    [ -z "$alive" ] && exit 0
    sleep 0.1
    i=$((i + 1))
  done
  kill -KILL $alive 2>/dev/null
  exit 0
}

trap cleanup TERM INT HUP

# Background jobs get /dev/null as stdin, so hand the watcher a copy of ours.
exec 3<&0
( cat <&3 >/dev/null; kill -TERM $$ ) &
WATCH=$!
exec 3<&-

wait "$SC"
status=$?
# sclang exited by itself: stop the watcher and anything sclang left behind.
kill "$WATCH" 2>/dev/null
for p in $(pgrep -P "$SC" 2>/dev/null); do kill -TERM "$p" 2>/dev/null; done
exit $status
