#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# Checks the calls of library/unproved/linux_calls that start other programs and wait for them. It builds the standard
# library and a program from their sources, and runs the program, so it needs a sandbox.
set -euo pipefail

rattle=$(realpath -s "$RATTLE")
here=$(realpath -s "$(dirname "$0")")
library=$(realpath -s "$here/../../library")
mkdir -p "$1"
cd "$1"

for level in --baseline ""; do
    rm -f app
    "$rattle" build --unproved ${level:+"$level"} --library-crates core,os,access,heap,global,alloc,std,linux_calls \
        --crate-name app --output app \
        core="$library/core/src/lib.rt" os="$library/os/src/lib.rt,core" \
        access="$library/access/src/lib.rt,core,os" heap="$library/heap/src/lib.rt,core,access,os" \
        global="$library/global/src/lib.rt,core" alloc="$library/alloc/src/lib.rt,core,global" \
        std="$library/std/src/lib.rt,core,access,alloc,global,heap,os" \
        linux_calls="$library/unproved/linux_calls/src/lib.rt,core" \
        app="$here/processes.rt,core,std,linux_calls"
    status=0
    timeout 60 ./app || status=$?
    [[ $status == 0 ]] || { echo "check $status went wrong ${level:-without --baseline}"; exit 1; }
done
