#!/bin/bash
# Copyright 2026 Anthropic PBC
# SPDX-License-Identifier: Apache-2.0

# Builds the canisters and checks them in four builds. The release build comes first, without a mark: the module of
# `canister`, which runs the compiler's MIR optimizer, after `wasm-opt -O3 --optimize-instructions`. Then the same
# module without wasm-opt, marked ` (no wasm-opt)`, and the module of `canister-plain`, without the MIR optimizer,
# before and after wasm-opt, marked ` (plain)` and ` (plain, wasm-opt)`. In each build every module is valid and every
# case of cases.txt passes in PocketIC; the hand-written modules are in each, after wasm-opt in the two builds that
# have it. Two runs of each command give the built bytes, the dumps start as they should, and the replies of the two
# paths are the same. The runner fails each case of wrong-cases.txt that is wrong, with the output of
# wrong-expected.txt. The kept modules, which `canister --kept` builds, are in each build too, and each has the parts
# of a kept module. Run it from `rattle/`, with `POCKET_IC_BIN` naming the PocketIC server. It runs outside Bazel's
# sandbox, so that it finds wasm-tools, wasm-opt, Cargo and the server. The runner's build output goes to
# `CARGO_TARGET_DIR`, which is outside the repository: `~/.cache/rattle-wasm-runner` if it isn't set.

set -uo pipefail

if [ -z "${POCKET_IC_BIN:-}" ]; then
  echo "FAILED: POCKET_IC_BIN is not set: it has to name the PocketIC server"
  exit 1
fi

if ! command -v wasm-opt > /dev/null; then
  echo "FAILED: wasm-opt is not on the PATH: it is part of Binaryen"
  exit 1
fi

here=tools/wasm/canisters
# The flags of `wasm-opt`: `-O3`, then `optimize-instructions` once more at that level, since `-O3` can end with a
# negated comparison that only that pass folds (`bench/README.md`, on `collatz`); the features that the modules use;
# and nothing that lets it assume that a trap never happens.
WASM_OPT_FLAGS=(-O3 --optimize-instructions --enable-memory64 --enable-bulk-memory)
# The canisters that the tool builds, in the order of cases.txt.
canisters=(hello echo counter library chain buffer journal buffer_heap journal_heap pool sorts context candid_demo upgrade_trap upgrade_mark upgrade_guard)
# The modules written by hand, as text: `handmade`, two that keep their memory across an upgrade, and one that
# reads and changes the memory that a kept module of the tool left.
handwritten=(handmade kept kept_b kept_peek)
# The kept modules (step 2 of the upgrades), each with its crate: two of the canisters above, and the three versions
# of `keeper`, which are one crate in four folders.
kept=(counter_kept journal_heap_kept keeper_one keeper_two keeper_three keeper_four)
kept_crate() {
  case $1 in
    keeper_*) echo "//$here/keeper/${1#keeper_}:keeper" ;;
    *) echo "//$here:${1%_kept}" ;;
  esac
}
export CARGO_TARGET_DIR=${CARGO_TARGET_DIR:-$HOME/.cache/rattle-wasm-runner}
bazel build //tools/wasm:mir_to_wasm //tools/wasm/canisters:all //tools/wasm/canisters/keeper/... || exit 1
cargo build --quiet --release --manifest-path "$here/runner/Cargo.toml" || exit 1
# The runner's own unit tests, in the profile just built, so that its dependencies are built once.
cargo test --quiet --release --manifest-path "$here/runner/Cargo.toml" > /dev/null || exit 1

out=bazel-bin/$here
tool=bazel-bin/tools/wasm/mir_to_wasm
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
failed=0

mkdir "$scratch/default" "$scratch/plain"
for name in "${canisters[@]}"; do
  for suffix in _wasm _plain_wasm; do
    dir=$([ $suffix = _wasm ] && echo default || echo plain)
    if ! cp "$out/${name}${suffix}.wasm" "$scratch/$dir/$name.wasm" 2> "$scratch/errors"; then
      echo "FAILED: can't stage ${name}${suffix}.wasm: $(head -n 1 "$scratch/errors")"
      failed=1
    fi
  done
done
for name in "${kept[@]}"; do
  for suffix in _wasm _plain_wasm; do
    dir=$([ $suffix = _wasm ] && echo default || echo plain)
    case $name in
      keeper_*) built=$out/keeper/${name#keeper_}/keeper$suffix.wasm ;;
      *) built=$out/$name$suffix.wasm ;;
    esac
    if ! cp "$built" "$scratch/$dir/$name.wasm" 2> "$scratch/errors"; then
      echo "FAILED: can't stage $built: $(head -n 1 "$scratch/errors")"
      failed=1
    fi
  done
done
for name in "${handwritten[@]}"; do
  if wasm-tools parse "$here/$name.wat" -o "$scratch/$name.wasm"; then
    cp "$scratch/$name.wasm" "$scratch/default/$name.wasm"
    cp "$scratch/$name.wasm" "$scratch/plain/$name.wasm"
  else
    echo "FAILED: can't make $name.wasm"
    failed=1
  fi
done

# optimise FROM TO MARK: each module of FROM after `wasm-opt`.
optimise() {
  local from=$1 to=$2 mark=$3
  mkdir "$to"
  for name in "${handwritten[@]}" "${canisters[@]}" "${kept[@]}"; do
    if ! wasm-opt "${WASM_OPT_FLAGS[@]}" "$from/$name.wasm" -o "$to/$name.wasm" \
      2> "$scratch/errors"; then
      echo "FAILED valid ($name$mark): wasm-opt refused it: $(head -n 1 "$scratch/errors")"
      failed=1
    elif [ ! -f "$to/$name.wasm" ]; then
      echo "FAILED valid ($name$mark): wasm-opt wrote no module"
      failed=1
    fi
  done
}
optimise "$scratch/default" "$scratch/release" ""
optimise "$scratch/plain" "$scratch/plain-opt" ", plain, wasm-opt"

# run_build DIR MARK CASES: each module of DIR is valid, and the cases pass on DIR. The runner's lines go to CASES,
# and are printed with ` (MARK)` at their ends.
run_build() {
  local dir=$1 mark=$2 cases=$3
  for name in "${handwritten[@]}" "${canisters[@]}" "${kept[@]}"; do
    if [ ! -f "$dir/$name.wasm" ]; then
      echo "FAILED valid ($name${mark:+, $mark}): the module $name.wasm is not there"
      failed=1
    elif wasm-tools validate "$dir/$name.wasm" 2> "$scratch/errors"; then
      echo "ok valid ($name${mark:+, $mark})"
    else
      echo "FAILED valid ($name${mark:+, $mark}): $(head -n 1 "$scratch/errors")"
      failed=1
    fi
  done
  "$CARGO_TARGET_DIR/release/runner" "$here/cases.txt" "$dir" > "$cases"
  local status=$?
  if [ -n "$mark" ]; then
    sed "s/\$/ ($mark)/" "$cases"
  else
    cat "$cases"
  fi
  if [ $status != 0 ] || grep -qv '^ok ' "$cases"; then
    failed=1
  fi
}

# A crate's MIR files, and then the page runtime's that are not among them, as the rules of `defs.bzl` pass them.
crate_mir_files() {
  bazel cquery --output=starlark --starlark:expr='" ".join([f.path for f in providers(target)["//bazel:rules.bzl%CrateInfo"].mir.to_list()])' "$1" 2> /dev/null
}
mir_of() {
  local own label=$1
  case $label in
    //*) ;;
    *) label=//$here:$label ;;
  esac
  own=$(crate_mir_files "$label")
  [ -n "$own" ] || return 0
  { echo "$own"; crate_mir_files //tools/wasm/runtime:wasm_runtime; } | tr ' ' '\n' | awk 'NF && !seen[$0]++' | tr '\n' ' '
}

# The release build.
run_build "$scratch/release" "" "$scratch/cases-release"

# The default path without wasm-opt.
run_build "$scratch/default" "no wasm-opt" "$scratch/cases-default"

# The runner fails a case that is wrong, and says what came instead: the output for wrong-cases.txt is that of
# wrong-expected.txt, with HASH for each hash of a module, which changes with the tool that wrote the module.
"$CARGO_TARGET_DIR/release/runner" "$here/wrong-cases.txt" "$scratch/default" > "$scratch/wrong"
status=$?
sed -E -i 's/[0-9a-f]{64}/HASH/g' "$scratch/wrong"
if [ $status = 1 ] && diff "$here/wrong-expected.txt" "$scratch/wrong" > "$scratch/diff"; then
  echo "ok wrong cases fail"
else
  echo "FAILED wrong cases fail: status $status, $(head -n 4 "$scratch/diff" | tr '\n' '|')"
  failed=1
fi

# The same input gives the same bytes: on the default path for each canister, and on the plain path for counter.
for name in "${canisters[@]}"; do
  mir=$(mir_of "$name")
  if [ -n "$mir" ] && "$tool" canister "$scratch/first.wasm" $mir && "$tool" canister "$scratch/second.wasm" $mir \
    && cmp -s "$scratch/first.wasm" "$scratch/second.wasm" && cmp -s "$scratch/first.wasm" "$scratch/default/$name.wasm"; then
    echo "ok determinism ($name)"
  else
    echo "FAILED determinism ($name): two runs of canister didn't give the bytes of the built module"
    failed=1
  fi
done
mir=$(mir_of counter)
if [ -n "$mir" ] && "$tool" canister-plain "$scratch/first.wasm" $mir && "$tool" canister-plain "$scratch/second.wasm" $mir \
  && cmp -s "$scratch/first.wasm" "$scratch/second.wasm" && cmp -s "$scratch/first.wasm" "$scratch/plain/counter.wasm"; then
  echo "ok determinism (counter, plain)"
else
  echo "FAILED determinism (counter, plain): two runs of canister-plain didn't give the bytes of the built module"
  failed=1
fi

# A kept module: two runs of `canister --kept` give the built bytes, and of `canister-plain --kept` the plain path's.
# The module has the parts that the system and the tool's own start function go by: the custom section, which is
# empty and comes last, a start function, one passive data segment with its count, and a memory of 64 pages. wasm-opt
# keeps them.
for name in "${kept[@]}"; do
  mir=$(mir_of "$(kept_crate "$name")")
  if [ -n "$mir" ] && "$tool" canister --kept "$scratch/first.wasm" $mir \
    && "$tool" canister --kept "$scratch/second.wasm" $mir \
    && cmp -s "$scratch/first.wasm" "$scratch/second.wasm" \
    && cmp -s "$scratch/first.wasm" "$scratch/default/$name.wasm" \
    && "$tool" canister-plain --kept "$scratch/first.wasm" $mir \
    && "$tool" canister-plain --kept "$scratch/second.wasm" $mir \
    && cmp -s "$scratch/first.wasm" "$scratch/second.wasm" \
    && cmp -s "$scratch/first.wasm" "$scratch/plain/$name.wasm"; then
    echo "ok determinism ($name)"
  else
    echo "FAILED determinism ($name): two runs with --kept didn't give the bytes of the built modules"
    failed=1
  fi
  for build in default release plain plain-opt; do
    text=$(wasm-tools print "$scratch/$build/$name.wasm" 2> /dev/null)
    sections=$(wasm-tools objdump "$scratch/$build/$name.wasm" 2> /dev/null)
    if grep -qE '^ *\(memory \(;0;\) i64 64\)$' <<< "$text" && grep -qE '^ *\(start [0-9]+\)$' <<< "$text" \
      && [ "$(grep -cE '^ *\(data ' <<< "$text")" = 1 ] && grep -qE '^ *\(data \(;0;\) "' <<< "$text" \
      && grep -qE '^ *data count .* 1 count$' <<< "$sections" \
      && tail -n 1 <<< "$sections" \
      | grep -qE '^ *custom "icp:private enhanced-orthogonal-persistence" .* 0 bytes \| 1 count$'; then
      echo "ok kept parts ($name, $build)"
    else
      echo "FAILED kept parts ($name, $build): $(tr -s ' ' <<< "$sections" | tr '\n' '|')"
      failed=1
    fi
  done
done
# Without `--kept` the same crate gives a module with none of those parts: `keeper` is built that way only here.
mir=$(mir_of "$(kept_crate keeper_one)")
if [ -n "$mir" ] && "$tool" canister "$scratch/first.wasm" $mir && wasm-tools validate "$scratch/first.wasm" \
  && sections=$(wasm-tools objdump "$scratch/first.wasm") \
  && ! grep -qE '^ *(start|custom|data count) ' <<< "$sections"; then
  echo "ok kept parts (keeper_one without --kept has none)"
else
  echo "FAILED kept parts (keeper_one without --kept has none)"
  failed=1
fi
# The dump of a kept module. Its lines `kept: static` and `kept: thread local` are the kept area, each group in the
# order of its names. Versions one and two of keeper have one stamp. Version three, with one more static, has
# another, and so has version four, whose lines are those of version two: one static starts with another value.
for name in "${kept[@]}"; do
  "$tool" dump-canister --kept $(mir_of "$(kept_crate "$name")") 2> /dev/null | grep '^kept: ' > "$scratch/kept-$name"
  if [ "$(grep -c '^kept: static ' "$scratch/kept-$name")" -ge 1 ] \
    && sed -n 's/^kept: static \([^ ]*\) at .*/\1/p' "$scratch/kept-$name" | LC_ALL=C sort -c 2> /dev/null \
    && sed -n 's/^kept: thread local \([^ ]*\) at .*/\1/p' "$scratch/kept-$name" | LC_ALL=C sort -c 2> /dev/null; then
    echo "ok dump ($name, kept area by name)"
  else
    echo "FAILED dump ($name, kept area by name): $(head -n 8 "$scratch/kept-$name" | tr '\n' '|')"
    failed=1
  fi
done
stamp_of() {
  sed -n 's/^kept: the record at 2097152, 32 bytes, with the stamp \([0-9a-f]\{16\}\)$/\1/p' "$scratch/kept-$1"
}
area_of() {
  grep -e '^kept: static ' -e '^kept: thread local ' "$scratch/kept-$1"
}
one=$(stamp_of keeper_one)
two=$(stamp_of keeper_two)
three=$(stamp_of keeper_three)
four=$(stamp_of keeper_four)
if [ -n "$one" ] && [ "$one" = "$two" ] && [ -n "$three" ] && [ "$one" != "$three" ] \
  && [ -n "$four" ] && [ "$one" != "$four" ] && [ "$three" != "$four" ] \
  && [ "$(area_of keeper_two)" = "$(area_of keeper_four)" ] \
  && [ "$(area_of keeper_two)" != "$(area_of keeper_three)" ]; then
  echo "ok dump (keeper, stamps)"
else
  echo "FAILED dump (keeper, stamps): one $one, two $two, three $three, four $four"
  failed=1
fi
dump=$("$tool" dump-canister --kept $(mir_of "$(kept_crate keeper_one)") 2> /dev/null)
guard='export canister_post_upgrade = fn [0-9]+, the guard of a kept module'
if grep -qE "^  $guard, which calls fn 1 keeper::post_upgrade\$" <<< "$dump" \
  && grep -qE '^kept: fn [0-9]+ is the guard, fn [0-9]+ the start function$' <<< "$dump" \
  && grep -qE '^kept: static keeper::COUNT at [0-9]+, 8 bytes, aligned to 8$' <<< "$dump" \
  && grep -qE '^kept: thread local heap::HEAP at [0-9]+, 8 bytes, aligned to 8$' <<< "$dump"; then
  echo "ok dump (keeper_one, kept)"
else
  lines=$(grep -e '^kept' -e 'canister_post_upgrade' <<< "$dump" | head -n 6 | tr '\n' '|')
  echo "FAILED dump (keeper_one, kept): $lines"
  failed=1
fi
dump=$("$tool" dump-canister-plain --kept $(mir_of "$(kept_crate counter_kept)") 2> /dev/null)
if grep -qE "^  $guard\$" <<< "$dump" \
  && grep -qx 'exports: 9' <<< "$dump" \
  && grep -qE '^kept: static counter::COUNT at 2097184, 8 bytes, aligned to 8$' <<< "$dump"; then
  echo "ok dump (counter_kept, plain)"
else
  lines=$(grep -e '^kept' -e '^exports' -e 'canister_post_upgrade' <<< "$dump" | head -n 6 | tr '\n' '|')
  echo "FAILED dump (counter_kept, plain): $lines"
  failed=1
fi

# The dumps: on the default path, counter's imports and exports; on the plain path, hello's first lines.
dump=$("$tool" dump-canister $(mir_of counter) 2> /dev/null)
if grep -qx 'imports: 6' <<< "$dump" && grep -qx '  import 0 ic0.trap' <<< "$dump" && grep -qx 'exports: 8' <<< "$dump"; then
  echo "ok dump (counter)"
else
  echo "FAILED dump (counter): it starts with $(head -n 4 <<< "$dump" | tr '\n' '|')"
  failed=1
fi
# Step 7 (section 7.4 of `BRIEF-step-7.md`): a canister with `heap` names the page runtime's two functions.
dump=$("$tool" dump-canister $(mir_of journal_heap) 2> /dev/null)
if grep -qE '^page runtime: fn [0-9]+ wasm_runtime::map_pages$' <<< "$dump" \
  && grep -qE '^page runtime: fn [0-9]+ wasm_runtime::unmap_pages$' <<< "$dump"; then
  echo "ok dump (journal_heap)"
else
  echo "FAILED dump (journal_heap): $(grep '^page runtime' <<< "$dump" | tr '\n' '|')"
  failed=1
fi
# A canister with a heap: `ic0.trap` is still import 0 (task T4 of `SPEC-step-6.md`).
dump=$("$tool" dump-canister $(mir_of buffer) 2> /dev/null)
if grep -qx '  import 0 ic0.trap' <<< "$dump"; then
  echo "ok dump (buffer)"
else
  echo "FAILED dump (buffer): it starts with $(head -n 4 <<< "$dump" | tr '\n' '|')"
  failed=1
fi
expected=$'instances: 1 of 1 functions\nimports: 3\n  import 0 ic0.trap'
first=$("$tool" dump-canister-plain $(mir_of hello) 2> /dev/null | head -n 3)
if [ "$first" = "$expected" ]; then
  echo "ok dump (hello, plain)"
else
  echo "FAILED dump (hello, plain): it starts with $(printf '%s' "$first" | tr '\n' '|')"
  failed=1
fi

# The plain path, before and after wasm-opt.
run_build "$scratch/plain" "plain" "$scratch/cases-plain"
run_build "$scratch/plain-opt" "plain, wasm-opt" "$scratch/cases-plain-opt"

# A case that takes any reply prints it: the release build's are the plain path's, but for `cost`'s count and the
# memory sizes, which take in the size of the code.
if diff <(grep -v -e ' cost ' -e ': memory ' "$scratch/cases-plain") \
  <(grep -v -e ' cost ' -e ': memory ' "$scratch/cases-release") > "$scratch/diff"; then
  echo "ok same replies (release, plain)"
else
  echo "FAILED same replies (release, plain): $(head -n 4 "$scratch/diff" | tr '\n' '|')"
  failed=1
fi

exit $failed
