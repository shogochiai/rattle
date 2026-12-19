#!/bin/bash
# 変更の無い木（素の木）のステージ 1 の作業フォルダを写し、変更したクレートの分だけ参照フロントエンド
# （ステージ 0、antt）でやり直して、変更入りの木のステージ 1 = `--dump-paths` 付きの
# rattle/build/stage1/bootstrap を作る。./bootstrap.sh を最初からやり直すより数時間早い。
#
#   handover/delta-stage1.sh PRISTINE prepare   素の木の名前解決が、最初に変わるクレートの位置まで済んだら。作業フォルダとキャッシュを写す
#   handover/delta-stage1.sh PRISTINE front     変更したクレートの構文・名前解決・MIR だけを通す（受理されるかの確認）
#   handover/delta-stage1.sh PRISTINE redo      ソースを直したあと。変更したクレートの出力を消す（次に front）
#   handover/delta-stage1.sh PRISTINE finish    素の木の MIR が全部済んだら。それを取り込んで組み立てる
#
# PRISTINE は素の木の rattle フォルダ（その build/stage1/bootstrap.work を使う）。
# やり直すのは、素の木と違う最初のクレート（ソースか依存が違う、または新しい）から後ろの全部と、
# ソースハッシュだけ。項目の番号は並び順に振られるので、そこから後ろは全部ずれるため。
# それより前のクレートの出力は、素の木のものと同じになるので、そのまま使う。
# ずれを小さくするため、クレートの並びは素の木の順のままにして、新しいクレートだけを「それを最初に
# 使うクレート」の直前に入れる（./bootstrap.sh は BUILD ファイルの順だけで決める。どちらも依存の後に
# 並ぶので、できるコンパイラの意味は同じ）。

set -euo pipefail
shopt -s inherit_errexit

pristine=$(realpath "$1")
phase=$2
cd "$(dirname "$0")/../rattle"
source bootstrap/steps.sh

stage=$PWD/build/stage1
work=$stage/bootstrap.work
theirs=$pristine/build/stage1/bootstrap.work
export ANTT_CACHE_DIR=$stage/antt-cache

# The crates in the pristine tree's order, with a new one just before the first that needs it.
# If that puts a crate before one of its dependencies, the order is the one that the BUILD files give.
ordered=()
their_order=($(cd "$pristine" && crates compiler/cli/bootstrap))
order_crates() {
  local ours crate other index
  local -a new=()
  local -A before=()
  ours=$(crates compiler/cli/bootstrap | xargs)
  for crate in "${their_order[@]}"; do
    [[ " $ours " != *" $crate "* ]] || ordered+=("$crate")
  done
  # The last new crate goes in first, so that one that it needs lands before it.
  for crate in $ours; do
    [[ " ${their_order[*]} " == *" $crate "* ]] || new=("$crate" "${new[@]}")
  done
  for crate in "${new[@]}"; do
    index=0
    while ((index < ${#ordered[@]})) && [[ " $(dependencies "${ordered[index]}" | xargs) " != *" $crate "* ]]; do
      index=$((index + 1))
    done
    ordered=("${ordered[@]:0:index}" "$crate" "${ordered[@]:index}")
  done
  for crate in "${ordered[@]}"; do
    for other in $(dependencies "$crate"); do
      [ "${before[$other]:-}" ] || { ordered=($ours); return; }
    done
    before[$crate]=yes
  done
}
order_crates

# line CRATE: what the manifest says of it, but for where its root is.
line() { echo "$1 $(dependencies "$1" | xargs)"; }
# same_sources CRATE: a generated crate has no folder in either tree.
same_sources() {
  local folder=${1%:*}/src
  if [ -d "$folder" ] || [ -d "$pristine/$folder" ]; then diff -rq "$folder" "$pristine/$folder" > /dev/null 2>&1; fi
}

# The hash of the sources changes with any of them, and its crate keeps its items' numbers.
# The others are all the crates from the first that is not the pristine tree's. Of those, the ones
# whose own text is another are parsed again too.
changed=(compiler_source)
rewritten=(compiler_source)
first_theirs=
for index in "${!ordered[@]}"; do
  crate=${ordered[index]}
  if [ -z "$first_theirs" ]; then
    [ "$(name "$crate")" != compiler_source ] || continue
    if [ "$crate" = "${their_order[index]:-}" ] && [ "$(line "$crate")" = "$(cd "$pristine" && line "$crate")" ] &&
      same_sources "$crate"; then continue; fi
    [ "${their_order[index]:-}" ] || { echo "error: the first changed crate is after all of the pristine tree's" >&2; exit 1; }
    first_theirs=$(name "${their_order[index]}")
  fi
  changed+=("$(name "$crate")")
  same_sources "$crate" || rewritten+=("$(name "$crate")")
done
[ "$first_theirs" ] || { echo "error: no crate differs from the pristine tree's" >&2; exit 1; }

# The files of the work folder that belong to a changed crate, or to all crates at once.
own_files() {
  local names texts
  names=$(IFS='|'; echo "${changed[*]}")
  texts=$(IFS='|'; echo "${rewritten[*]}")
  (cd "$work" && find . -maxdepth 2 -type f | sed 's|^\./||' | grep -E \
    -e "^(src/)?(Step)?Syntax[0-9]+_($texts)(\.[a-z]+)?$" \
    -e "^(src/)?(Step)?(Part[0-9]+|Imported|Crate|Seen)_($names)(\.[a-z]+)?$" \
    -e "^pieces/($texts)\.[0-9]+\.[0-9]+$" \
    -e "^(src/)?(Step)?(Every|Ends|BuiltIn|Definers|Main|Whole|Uncompiled)(\.[a-z]+)?$" \
    -e "^(statics|stubs|skipped|skipped\.paths|uncompiled|made|calls|again|errors)$" || true)
}

# The number of a crate's first item, which names its first batch of MIR.
first_item() {
  head -c 200 "$1/Crate_$2" | sed -En '1s/^[^=]*= \[\]; count = ([0-9]+).*/\1/p'
}

# The number of the first changed crate's first item. The pristine run gave it to the crate that it has there.
first_changed() {
  [ -e "$theirs/Crate_$first_theirs" ] || { echo "error: $theirs has no Crate_$first_theirs yet" >&2; exit 1; }
  first_item "$theirs" "$first_theirs"
}

# stale_batches FIRST: the files of the batches of MIR that start at the item FIRST or after it.
stale_batches() {
  (cd "$work" && find . -maxdepth 2 -type f \( -name 'Mir[0-9]*' -o -name 'StepMir[0-9]*' \) | sed 's|^\./||' |
    awk -v first="$1" '{ number = $0; sub(/^(src\/)?(Step)?Mir/, "", number); sub(/[^0-9].*$/, "", number) }
      number + 0 >= first')
}

# The lines of src/Lib.antt whose modules are there.
trim_modules() {
  local module
  while read -r _ _ module; do
    [ ! -e "$work/src/$module.antt" ] || echo "pub mod $module"
  done < "$work/src/Lib.antt" > "$work/src/Lib.antt.new"
  mv "$work/src/Lib.antt.new" "$work/src/Lib.antt"
}

write_manifest() {
  local crate dependency
  for crate in "${ordered[@]}"; do
    echo "$(name "$crate") $PWD/$(root "$crate")" $(for dependency in $(dependencies "$crate"); do name "$dependency"; done)
  done > "$stage/bootstrap.crates"
}

generate() {
  local crate
  mkdir -p build/cargo/release build/compiler/cli/source-hash/src "$stage"
  ln -sfn "$pristine/build/cargo/release/antt" build/cargo/release/antt
  for crate in compiler/backend/abi/tables/listings compiler/proving/logic-hashes; do
    install -D -m 644 "$pristine/build/$crate/src/lib.rt" "build/$crate/src/lib.rt"
  done
  hash_compiler | compiler/cli/source-hash/quote.sh > build/compiler/cli/source-hash/src/lib.rt
  write_manifest
}

# run SCRIPT: the stage, as ../rattle/bootstrap/steps.sh runs it.
run() {
  JOBS=${JOBS:-2} WORK=$work SKIPPED=$PWD/bootstrap/skipped UNCOMPILED=$PWD/bootstrap/uncompiled \
    "$1" --unproved "$stage/bootstrap.crates" "$stage/bootstrap"
}

case $phase in
  prepare)
    first_changed > /dev/null
    generate
    rm -rf "$work" "$ANTT_CACHE_DIR"
    cp -a "$theirs" "$work"
    cp -a "$pristine/build/stage1/antt-cache" "$ANTT_CACHE_DIR"
    own_files | (cd "$work" && xargs -r rm -f)
    rm -f "$work"/Mir* "$work"/src/Mir* "$work"/src/StepMir* "$work"/*.out "$work"/*.new
    trim_modules
    ;;
  front)
    generate
    # The same script, but it translates only the changed crates, and stops before it assembles.
    sed -e "s|here=\$(dirname \"\$(realpath \"\$0\")\")|here=$PWD/reference/stage0|" \
      -e 's/^done | each translate$/done | awk -v only=" $ONLY " '"'"'index(only, " " $3 " ")'"'"' | tee delta.batches | each translate/' \
      -e 's/^# search LOW HIGH.*/exit 0\n&/' reference/stage0/stage0.sh > "$stage/front.sh"
    grep -q 'tee delta.batches' "$stage/front.sh" && grep -qx 'exit 0' "$stage/front.sh" && grep -q "^here=$PWD/reference/stage0 " "$stage/front.sh" ||
      { echo "error: reference/stage0/stage0.sh has changed, so this can't cut it" >&2; exit 1; }
    chmod +x "$stage/front.sh"
    export ONLY="${changed[*]}"
    run "$stage/front.sh"
    # None of them has an item that the lists allow the reference to skip. `skipped` lists the skips of every batch in
    # the folder, and after a `finish` those of the other run's batches too, so only the ones translated here count.
    [ -s "$work/delta.batches" ] || { echo "error: no batch of the changed crates was translated" >&2; exit 1; }
    here_skipped=$(awk 'FILENAME == ARGV[1] { start[FNR] = $1; end[FNR] = $2; n = FNR; next }
      { for (i = 1; i <= n; i++) if ($2 >= start[i] && $2 < end[i]) { print; next } }' "$work/delta.batches" "$work/skipped")
    [ -z "$here_skipped" ] || { echo "error: the reference front end skipped these items:" >&2; echo "$here_skipped" >&2; exit 1; }
    echo "front: the changed crates went through"
    ;;
  redo)
    # The items of the changed crates may have other numbers now, so every batch from the first of them goes.
    first=$(first_changed)
    stale_batches "$first" | (cd "$work" && xargs -r rm -f)
    if [ -e "$work/delta.batches" ]; then
      while read -r start _; do rm -f "$work/Mir$start"{,.log,.out} "$work/src/Mir$start.antt" "$work/src/StepMir$start.antt"; done < "$work/delta.batches"
      rm -f "$work/delta.batches"
    fi
    own_files | (cd "$work" && xargs -r rm -f)
    trim_modules
    ;;
  finish)
    [ -e "$theirs/Ends" ] && [ -e "$work/Ends" ] || { echo "error: a work folder has no Ends yet" >&2; exit 1; }
    first=$(first_changed)
    [ "$(first_item "$work" "${changed[1]}")" = "$first" ] ||
      { echo "error: ${changed[1]} doesn't start at the item $first; run redo and front again" >&2; exit 1; }
    hash_first=$(first_item "$work" compiler_source) hash_end=$(first_item "$work" sparse_file)
    # Up to the first changed crate, both have to cut the batches at the same items.
    below() { grep -oE '[0-9]+' "$1" | awk -v first="$first" '$1 <= first'; }
    diff <(below "$theirs/Ends") <(below "$work/Ends") > /dev/null ||
      { echo "error: the two work folders cut their batches at other items" >&2; exit 1; }
    for start in 0 $(below "$work/Ends"); do
      ((start < first)) || continue
      ((start < hash_first || start >= hash_end)) || continue
      [ -e "$work/Mir$start" ] && [ -e "$work/src/Mir$start.antt" ] && continue
      [ -e "$theirs/Mir$start" ] && [ -e "$theirs/src/Mir$start.antt" ] ||
        { echo "error: $theirs has no Mir$start yet" >&2; exit 1; }
      cp "$theirs/Mir$start" "$work/Mir$start"
      cp "$theirs/src/Mir$start.antt" "$work/src/Mir$start.antt"
      grep -qx "pub mod Mir$start" "$work/src/Lib.antt" || echo "pub mod Mir$start" >> "$work/src/Lib.antt"
    done
    # What the other run has checked of those batches saves checking them again.
    cp -an "$pristine/build/stage1/antt-cache/." "$ANTT_CACHE_DIR/" 2> /dev/null || true
    generate
    run reference/stage0/stage0.sh
    echo "built $stage/bootstrap"
    ;;
  *)
    echo "error: no phase $phase" >&2
    exit 2
    ;;
esac
