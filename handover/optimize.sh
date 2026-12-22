#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
#
# 完全版のコンパイラで、コンパイラ自身を最適化して作り直す。rattle/bootstrap.sh のステージ 3（dev ビルド）と
# ステージ 4・5（-O3）に当たる。handover/full.sh の rattle/build/dumppaths/rattle は最適化なし（--baseline）で、
# -O3 のものより、mir と interpret で 20〜50 倍、証明で 3〜4 倍遅い。時間を測る前と、人に渡す前に、これを通すこと
# （HANDOVER.md の 16）。
#
#   handover/optimize.sh COMPILER FOLDER [OBJECT-OPTION...]
#
#   handover/optimize.sh rattle/build/dumppaths/rattle build/opt-dev                                              # ステージ 3
#   handover/optimize.sh rattle/build/opt-dev/rattle build/opt-o3 -O3 --profile compiler/cli/rattle/profile.txt   # ステージ 4
#   handover/optimize.sh rattle/build/opt-o3/rattle build/opt-o3b -O3 --profile compiler/cli/rattle/profile.txt   # ステージ 5
#   cmp rattle/build/opt-o3/rattle rattle/build/opt-o3b/rattle                                                    # 同じはず
#
# COMPILER は完全版のコンパイラ（rattle/build/dumppaths/rattle か、これで作ったもの）。FOLDER は rattle フォルダからの
# 相対パスか絶対パスで、そこに全クレートの interface、codegen-interface、bodies、object を書き、FOLDER/rattle に
# リンクする。OBJECT-OPTION は object ステップに渡す（無ければ dev ビルド）。イメージ（antt を含む Rust 側）と、
# 生成されるソース（rattle/build/compiler の下）は、full.sh が作ったものをそのまま使う。
#
# - FOLDER は、1 つのコンパイラ・1 組のオプション・1 つのソースのためのもの。新しいフォルダか、空のフォルダか、
#   このスクリプトが作ったフォルダを渡す。できている出力は飛ばすので、途中で止まったら同じコマンドで続きから走る。
#   コンパイラ、オプション、ソースのどれかが違えば断る（FOLDER/made-with に書いてある。これが無くて、空でない
#   フォルダも断る）。ソースを直した後は、新しいフォルダに作るか、前のフォルダを消してから作る。
# - JOBS は同時に走らせるステップの数（既定 3）。1 ステップは 0.4 GiB まで。
# - 各ステップの秒数、最大 RSS（KiB）、終了コード（シグナルで止まった時は 128 + その番号）は、FOLDER/times.tsv に
#   足される。
# - 止める時は Ctrl-C。kill では、走っているコンパイラが JOBS 個まで残る。
#
# bootstrap.sh との違い:
# - コンパイルのコマンド（interface、codegen-interface、bodies、object）は、出力先（フォルダの名前と、.part を
#   付けて書いてから名前を変える所）を除いて、引数まで同じ。
# - 同時に走らせる数を絞る。$RUN_UNDER（未証明のコンパイラを入れるサンドボックス）は使わない。
# - できている出力は飛ばす（bootstrap.sh は毎回消してから作る）。ANTT_CACHE_DIR は設定しない。各ステップの
#   標準入力は /dev/null で、GNU time があればその下で走る。
# - リンクに渡すオブジェクトは、クレートの依存順（full.sh と同じ。FOLDER にほかの object があっても混ざらない）。
#   bootstrap.sh は名前順（FOLDER/*.object）で、**順が違うとバイナリのバイトが変わる**（中の関数の並びが変わる。
#   オブジェクトは同じ）。bootstrap.sh が作るものとバイト単位で比べる時は、LINK_ORDER=name を付ける。

set -euo pipefail
[ $# -ge 2 ] || { sed -n 4,38p "$0" >&2; exit 2; }

compiler=$(realpath "$1")
folder=$2
shift 2
object_options=("$@")
cd "$(dirname "$0")/../rattle"
source bootstrap/steps.sh

jobs_limit=${JOBS:-3}
[[ $jobs_limit =~ ^[1-9][0-9]*$ ]] || { echo "error: JOBS=$jobs_limit is not a number of steps" >&2; exit 2; }
link_order=${LINK_ORDER:-dependency}
[ "$link_order" = dependency ] || [ "$link_order" = name ] ||
  { echo "error: LINK_ORDER=$link_order is neither dependency nor name" >&2; exit 2; }
library=core,os,access,heap,global,alloc,std
target=compiler/cli/rattle
[ -e "$image" ] || { echo "error: no $image: build the whole compiler first (handover/full.sh)" >&2; exit 1; }
for crate in $(crates $target); do
  [ -n "$(root "$crate")" ] ||
    { echo "error: no source of $crate: build the whole compiler first (handover/full.sh)" >&2; exit 1; }
done
# The compiler carries the hash of its source, which full.sh writes into a generated crate.
source_hash=$(hash_compiler)
grep -q "\"$source_hash\"" build/compiler/cli/source-hash/src/lib.rt || {
  echo "error: the source has changed since the whole compiler was built: run handover/full.sh again first" >&2
  exit 1
}
mkdir -p "$folder"
folder=$(realpath "$folder")
log=$folder/times.tsv

# A folder holds what one compiler made of one source with one set of options. Outputs with no made-with are
# not this script's, and it must not take them for its own: it would skip them and link them.
made_with="compiler $(sha256sum "$compiler" | cut -c1-64), source $source_hash, options ${object_options[*]}"
if [ ! -e "$folder/made-with" ]; then
  [ -z "$(ls -A "$folder")" ] || {
    echo "error: $folder is not empty and has no made-with, so this script did not make it; name a new folder" >&2
    exit 1
  }
  echo "$made_with" > "$folder/made-with"
fi
[ "$(cat "$folder/made-with")" = "$made_with" ] || {
  echo "error: $folder holds the outputs of another compiler, another source or other options; name a new folder" >&2
  echo "  it has: $(cat "$folder/made-with")" >&2
  echo "  now:    $made_with" >&2
  exit 1
}

# timed NAME STEP COMMAND..: runs the command, and where GNU time is installed, puts its seconds, memory and
# status in the log. The shell writes the status, as GNU time's own says 0 for a command that a signal ended.
timed() {
  local label=$1 step=$2 status=0
  shift 2
  [ -x /usr/bin/time ] || { "$@"; return; }
  /usr/bin/time -q -o "$folder/$label.$step.time" -f '%e\t%M' "$@" || status=$?
  printf '%s\t%s\t%s\t%s\n' "$label" "$step" "$(tail -n 1 "$folder/$label.$step.time")" "$status" >> "$log"
  rm -f "$folder/$label.$step.time"
  return $status
}

# run CRATE STEP ARGUMENT..: the step into FOLDER, unless its output is there. A step that stops leaves no output.
run() {
  local own
  own=$folder/$(name "$1").$2
  [ ! -s "$own" ] || return 0
  rm -f "$own.part"
  timed "$(name "$1")" "$2" \
    "$compiler" "$2" --library-crates $library --crate-name "$(name "$1")" --output "$own.part" "${@:3}" < /dev/null
  require_plain_files "$own.part"
  [ -s "$own.part" ] || { echo "error: $own.part is empty" >&2; exit 1; }
  mv --no-target-directory "$own.part" "$own"
}

# from_source CRATE STEP: a step that reads the crate's source and the interfaces of the crates that it uses.
from_source() {
  local dependency options=()
  for dependency in $(dependencies "$1"); do
    dependency=$folder/$(name "$dependency")
    options+=(--interface "$dependency.interface" --codegen-interface "$dependency.codegen-interface")
  done
  run "$1" "$2" "${options[@]}" "$(root "$1")"
}

bodies_of() { from_source "$1" bodies; }

# object_of CRATE: a crate may inline any function below it, so it reads the bodies of all of them.
object_of() {
  local below inputs=()
  for below in $(crates "$1" | sed '$d'); do
    inputs+=("$folder/$(name "$below").bodies")
  done
  run "$1" object "${object_options[@]}" "$folder/$(name "$1").bodies" "${inputs[@]}" 2>&1 |
    sed -u '/no theorem covers it/d' >&2
}

# each FUNCTION: calls it for every crate, JOBS at a time. After a call fails it starts no more, and fails.
each() {
  local crate job jobs=() failed=
  for crate in $(crates $target); do
    if [ ${#jobs[@]} -ge "$jobs_limit" ]; then
      wait "${jobs[0]}" || failed=yes
      jobs=("${jobs[@]:1}")
    fi
    [ ! "$failed" ] || break
    "$1" "$crate" &
    jobs+=($!)
  done
  for job in "${jobs[@]}"; do wait "$job" || failed=yes; done
  [ ! "$failed" ] || { echo "error: a step failed; see the lines above and $log" >&2; exit 1; }
}

# A crate's interfaces wait for those of the crates before it, so these go in order.
echo "interfaces: $(date -u +%T)"
for crate in $(crates $target); do
  if [ "$jobs_limit" = 1 ]; then
    from_source "$crate" interface
    from_source "$crate" codegen-interface
  else
    from_source "$crate" interface &
    from_source "$crate" codegen-interface
    wait $!
  fi
done

echo "bodies: $(date -u +%T)"
each bodies_of
echo "objects: $(date -u +%T)"
each object_of

echo "link: $(date -u +%T)"
objects=()
for crate in $(crates $target); do
  objects+=("$folder/$(name "$crate").object")
done
# steps.sh exports LC_ALL=C, so this is the order of bootstrap's FOLDER/*.object.
[ "$link_order" = dependency ] || mapfile -t objects < <(printf '%s\n' "${objects[@]}" | sort)
require_plain_files "${objects[@]}"
rm -f "$folder/rattle.link"
timed rattle link \
  "$compiler" link --library-crates $library --crate-name rattle --output "$folder/rattle.link" --unproved \
  --image $image "${objects[@]}" < /dev/null
require_plain_files "$folder/rattle.link"
mv --no-target-directory "$folder/rattle.link" "$folder/rattle"
chmod +x "$folder/rattle"
echo "built $folder/rattle: $(sha256sum "$folder/rattle" | cut -c1-16) $(date -u +%T)"
