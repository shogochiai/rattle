#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# rattle/tools/wasm の mir_to_wasm を、Bazel を使わずにビルドする。
#
#   handover/wasm-tool.sh GIVEN
#
# GIVEN は rebuild.sh・full.sh に渡したのと同じコンパイラ。その 2 つのどちらかで rattle/build/dumppaths が
# できているのが前提で、コンパイラのクレートはそこのものをそのまま使い、足りないもの（encoder とツール自身、
# 変わったクレート）だけを作る。できるのは rattle/build/dumppaths/mir_to_wasm。

set -euo pipefail

given=$(realpath "$1")
here=$(cd "$(dirname "$0")" && pwd)
JOBS=${JOBS:-3} "$here/rebuild.sh" "$given" tools/wasm:mir_to_wasm

cd "$here/../rattle"
source bootstrap/steps.sh
folder=build/dumppaths
objects=()
for crate in $(crates tools/wasm:mir_to_wasm); do objects+=("$folder/$(name "$crate").object"); done
step "$given" "$folder" mir_to_wasm link --unproved "${objects[@]}"
require_plain_files "$folder/mir_to_wasm.link"
mv --no-target-directory "$folder/mir_to_wasm.link" "$folder/mir_to_wasm"
chmod +x "$folder/mir_to_wasm"
echo "built $PWD/$folder/mir_to_wasm"
