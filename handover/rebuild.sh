#!/bin/bash
# 変更入りの木を、すでにあるコンパイラ（素の木のステージ 1 など）でクレートごとにコンパイルし、
# `--dump-paths` 付きの bootstrap コンパイラ rattle/build/dumppaths/bootstrap を作る。
#
#   handover/rebuild.sh GIVEN [CRATE]
#
# GIVEN は .../rattle/build/stage1/bootstrap のような既存のコンパイラ。その木の build/ から、
# 生成ソースのうち変更に関係しない 2 つを写す。CRATE を与えると、そのクレートまでだけをコンパイルして
# リンクはしない（例: compiler/mir/paths:mir_paths）。
#
# 入力（クレートのソース、依存のインターフェース、コンパイラ）のハッシュが前回と同じステップは飛ばす。
# OBJECTS=no でオブジェクトを作らない（型検査だけ早く見たいとき）。JOBS は同時に走らせるオブジェクトの数。

set -euo pipefail

given=$(realpath "$1")
target=${2:-compiler/cli/bootstrap}
pristine=$(dirname "$(dirname "$(dirname "$given")")")
cd "$(dirname "$0")/../rattle"
source bootstrap/steps.sh

folder=build/dumppaths
jobs_limit=${JOBS:-2}
mkdir -p "$folder"
# The link step would write over the compiler that is running it.
[ "$given" != "$(realpath -m "$folder/bootstrap")" ] ||
  { echo "error: $given is the file that this writes; give a copy of it" >&2; exit 2; }

for crate in compiler/backend/abi/tables/listings compiler/proving/logic-hashes; do
  [ -e "build/$crate/src/lib.rt" ] || install -D -m 644 "$pristine/build/$crate/src/lib.rt" "build/$crate/src/lib.rt"
done
mkdir -p build/compiler/cli/source-hash/src
hash_compiler | compiler/cli/source-hash/quote.sh > build/compiler/cli/source-hash/src/lib.rt.new
cmp -s build/compiler/cli/source-hash/src/lib.rt{.new,} || mv build/compiler/cli/source-hash/src/lib.rt{.new,}
rm -f build/compiler/cli/source-hash/src/lib.rt.new

# The hash of everything that a step of a crate reads.
inputs() {
  local dependency
  {
    echo "$given $2"
    sha256sum "$given" | cut -d ' ' -f 1
    find "$(dirname "$(root "$1")")" -name '*.rt' | sort | xargs sha256sum
    for dependency in $(dependencies "$1"); do
      sha256sum "$folder/$(name "$dependency")".{interface,codegen-interface}
    done
  } | sha256sum | cut -d ' ' -f 1
}

# run CRATE STEP. It leaves the output alone if nothing that it reads has changed.
run() {
  local output=$folder/$(name "$1").$2 now
  now=$(inputs "$1" "$2")
  if [ -s "$output" ] && [ "$(cat "$output.inputs" 2> /dev/null)" = "$now" ]; then return; fi
  rm -f "$output" "$output.inputs"
  source_step "$given" "$folder" "$1" "$2"
  echo "$now" > "$output.inputs"
}

jobs=()
failed=
for crate in $(crates "$target"); do
  echo "  $(name "$crate")"
  run "$crate" interface
  run "$crate" codegen-interface
  [ "${OBJECTS:-yes}" = yes ] || continue
  if [ ${#jobs[@]} -ge "$jobs_limit" ]; then
    wait "${jobs[0]}" || failed=yes
    jobs=("${jobs[@]:1}")
  fi
  run "$crate" object &
  jobs+=($!)
done
for job in "${jobs[@]}"; do wait "$job" || failed=yes; done
[ ! "$failed" ] || { echo "error: an object step failed" >&2; exit 1; }

if [ "$target" = compiler/cli/bootstrap ] && [ "${OBJECTS:-yes}" = yes ]; then
  link "$given" "$folder" bootstrap
  echo "built $PWD/$folder/bootstrap"
fi
