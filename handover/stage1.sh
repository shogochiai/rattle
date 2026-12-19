#!/bin/bash
# Stage 1 of rattle/bootstrap.sh, alone: antt runs the reference front end and the bootstrap backend over
# compiler/cli/bootstrap, and writes rattle/build/stage1/bootstrap. That is a slow compiler with no prover,
# which has the steps interface, codegen-interface, shims, mir, object, imports and link.
#
# It goes on from what rattle/build/stage1/bootstrap.work has, so empty that folder when the source changes.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root/rattle"
source bootstrap/steps.sh
mkdir -p build/stage1
export ANTT_CACHE_DIR=$PWD/build/stage1/antt-cache
# Each job takes up to 4 GiB, and naming std takes 17 GB whatever this is.
export JOBS=${JOBS:-3}
echo "stage 1: $(date), with $JOBS jobs"
compile_with_antt build/stage1/bootstrap
echo "stage 1 is done, $(date)"
sha256sum build/stage1/bootstrap
