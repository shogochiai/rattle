#!/bin/bash
# Stage 0 of rattle/bootstrap.sh, alone: Cargo builds antt, and the three generated crates are written.
# About 25 minutes on 4 cores.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/rattle"
source bootstrap/steps.sh
mkdir -p build/stage1
export ANTT_CACHE_DIR=$PWD/build/stage1/antt-cache
echo "stage 0: antt, $(date)"
build_antt
echo "stage 0: generated sources, $(date)"
generate_sources
bootstrap/mounts/generate.sh
echo "stage 0 is done, $(date)"
